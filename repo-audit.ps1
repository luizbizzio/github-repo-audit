<#
.SYNOPSIS
  See what's missing across all your GitHub repos, with a link to fix each one.
.DESCRIPTION
  Read-only. Compares every repository you own with the settings you want and
  lists the ones that differ. Needs the GitHub CLI (gh), already logged in.
  Works on Windows PowerShell 5.1 and PowerShell 7+.
.PARAMETER Owner
  User or organization to check. Default: the account logged in to gh.
.PARAMETER Repo
  Check only these repositories (names, without the owner).
.PARAMETER Only
  Run only these checks (ids, for example README,CodeQL).
.PARAMETER Skip
  Run everything you selected except these checks.
.PARAMETER Menu
  Open the menu to change what is checked.
.PARAMETER List
  Print the full list instead of opening the results screen.
.PARAMETER PublicOnly
  Audit only public repositories (overrides the saved visibility filter).
.PARAMETER PrivateOnly
  Audit only private repositories.
.PARAMETER IncludeForks
  Also check forks.
.PARAMETER IncludeArchived
  Also check archived repositories.
.PARAMETER Threads
  Simultaneous requests to GitHub (1 to 50).
.PARAMETER Install
  Install the repo-audit command for the current user (Windows).
.PARAMETER Uninstall
  Remove the repo-audit command.
.EXAMPLE
  .\repo-audit.ps1
.EXAMPLE
  .\repo-audit.ps1 -Repo my-app -Only README,License
#>
param(
  [string]$Owner,
  [string[]]$Repo,
  [string[]]$Only,
  [string[]]$Skip,
  [switch]$Menu,
  [switch]$List,
  [Alias("p")][switch]$PublicOnly,
  [switch]$PrivateOnly,
  [switch]$IncludeForks,
  [switch]$IncludeArchived,
  [ValidateRange(1, 50)][int]$Threads = 32,
  [switch]$Install,
  [switch]$Uninstall
)

# Explicit command-line switches override preferences for this run, not the saved menu.
$CommandFilters = @{}
foreach ($key in "PublicOnly", "PrivateOnly", "IncludeForks", "IncludeArchived") {
  if ($PSBoundParameters.ContainsKey($key)) { $CommandFilters[$key] = [bool]$PSBoundParameters[$key] }
}

# ---------- Reading API answers ----------
# A check returns $true (on), $false (off) or a text saying why it is unknown.

$NoAccess  = "not available on this plan, or no access"
$NeedAdmin = "needs admin access"
$NeedPublic = "public repositories only"

function Read-Answer($Answer, [scriptblock]$OnOk, $On404 = $NoAccess) {
  if ($null -eq $Answer)       { return $NeedAdmin }
  if ($Answer.Status -eq 200)  { return (& $OnOk $Answer.Body) }
  if ($Answer.Status -eq 404)  { return $On404 }
  if ($Answer.Status -eq 0)    { return "network error" }
  if ($Answer.RateLimited)     { return "rate limit reached, try again later" }
  if ($Answer.Status -eq 403)  { return $NoAccess }
  return "GitHub answered HTTP $($Answer.Status)"
}

function Read-SecuritySetting($Answer, [string]$Name) {
  Read-Answer $Answer {
    param($b)
    $setting = $b.security_and_analysis.$Name
    if ($setting) { $setting.status -eq "enabled" } else { $NoAccess }
  }
}

# ---------- New check helpers ----------

function Get-FilterDefaults {
  @{ Public = $true; Private = $true; Active = $true; Archived = $false; Source = $true; Forked = $false }
}

$FilterLabels = [ordered]@{
  Public = "Public repositories"; Private = "Private repositories"
  Active = "Active repositories"; Archived = "Archived repositories"
  Source = "Source repositories"; Forked = "Forked repositories"
}

function Get-EffectiveFilters($Saved, [bool]$PublicView, [bool]$ExplicitRepos) {
  $result = $Saved.Clone()
  # A named -Repo keeps the original ability to explicitly inspect an archive or fork.
  if ($ExplicitRepos) { $result.Public = $true; $result.Private = $true; $result.Active = $true; $result.Archived = $true; $result.Source = $true; $result.Forked = $true }
  if ($CommandFilters.ContainsKey("IncludeArchived")) { $result.Archived = $CommandFilters.IncludeArchived }
  if ($CommandFilters.ContainsKey("IncludeForks")) { $result.Forked = $CommandFilters.IncludeForks }
  if ($CommandFilters.PrivateOnly) { $result.Public = $false; $result.Private = $true }
  if ($PublicView) { $result.Public = $true; $result.Private = $false }
  $result
}

function Test-RepositoryFilter($Repository, $Filters) {
  $visibility = if ($Repository.isPrivate) { "Private" } else { "Public" }
  $lifecycle = if ($Repository.isArchived) { "Archived" } else { "Active" }
  $origin = if ($Repository.isFork) { "Forked" } else { "Source" }
  $Filters[$visibility] -and $Filters[$lifecycle] -and $Filters[$origin]
}

function Test-BranchName([string]$Name) {
  # Git reference restrictions; names are literal, not shell expressions.
  -not [string]::IsNullOrWhiteSpace($Name) -and $Name -notmatch '[\x00-\x20\x7f~^:?*\[\\]' -and
    $Name -notmatch '(^[-/]|/$|\.$|\.\.|//|@\{|(^|/)\.|\.lock($|/))' -and $Name -cne "@"
}

function New-CheckResult($Value, [string]$Detail = "", [string]$Why = "") {
  @{ Value = $Value; Detail = $Detail; Why = $Why }
}

function Get-BlobNames($Tree) {
  @($Tree.entries | Where-Object { $_ -and $_.type -eq "blob" } | ForEach-Object { $_.name })
}

function Test-LocalTemplate($Repository, [string]$Kind) {
  if (-not $Repository.defaultBranchRef) { return $false }
  switch ($Kind) {
    "Issue" {
      $names = @(Get-BlobNames $Repository.issueForms)
      if (@($names | Where-Object { $_ -match '\.(md|ya?ml)$' -and $_ -notmatch '^config\.ya?ml$' }).Count) { return $true }
      return @($Repository.Files -match '^issue_template\.md$').Count -gt 0
    }
    "Discussion" { return @(Get-BlobNames $Repository.discussionForms | Where-Object { $_ -match '\.ya?ml$' }).Count -gt 0 }
    "PullRequest" {
      if (@($Repository.Files -match '^pull_request_template\.md$').Count) { return $true }
      $names = @(@(Get-BlobNames $Repository.prRoot) + @(Get-BlobNames $Repository.prGitHub) + @(Get-BlobNames $Repository.prDocs))
      return @($names -match '\.md$').Count -gt 0
    }
  }
}

function Read-Template($Repository, [string]$Kind) {
  if ($Kind -eq "Issue" -and -not $Repository.hasIssuesEnabled) { return "not applicable: Issues disabled" }
  if ($Kind -eq "Discussion" -and -not $Repository.hasDiscussionsEnabled) { return "not applicable: Discussions disabled" }
  if ($Kind -eq "PullRequest" -and -not $Repository.hasPullRequestsEnabled) { return "not applicable: pull requests disabled" }
  if (Test-LocalTemplate $Repository $Kind) { return $true }
  # Local issue configuration or local template directories can override account defaults.
  # A config.yml by itself is not a template.
  if ($Kind -eq "Issue" -and $Repository.issueForms) { return $false }
  if ($Repository.name -eq ".github") { return $false }
  if ($script:SharedTemplatesUnknown) { return "account templates could not be verified" }
  if ($script:SharedTemplates -and (Test-LocalTemplate $script:SharedTemplates $Kind)) {
    return New-CheckResult $true "Inherited from the public .github repository"
  }
  $false
}

function Read-CodeQLHealth($Repository, $Answer, $Setup, $WorkflowHealth) {
  if (-not $Repository.defaultBranchRef) { return "empty repository" }
  $failure = Read-Answer $Answer { param($b) $true }
  if ($failure -is [string]) {
    if ($WorkflowHealth -and $WorkflowHealth.Failures.Count) { return New-CheckResult $false ($WorkflowHealth.Failures -join "; ") }
    return $failure
  }
  $analyses = @($Answer.Body | Where-Object { $_ })
  $configured = $Setup.Status -eq 200 -and $Setup.Body.state -eq "configured"
  $languages = if ($configured) { @($Setup.Body.languages) } else { @() }
  $problems = @()
  $uncertain = @()
  $seen = @()
  # GitHub orders analyses newest first. Check each category, not merely the last run.
  foreach ($group in ($analyses | Group-Object { if ($_.category) { $_.category } else { "$($_.analysis_key) $($_.environment)" } })) {
    $latest = $group.Group | Sort-Object created_at, id -Descending | Select-Object -First 1
    $category = if ($latest.category) { $latest.category } else { "uncategorized" }
    $lang = $null
    if ($category -match '(^|/)language:([^/]+)$') { $lang = $Matches[2] }
    $isDefault = $category -match '^/?language:[^/]+$'
    if ($isDefault -and $lang) { $seen += $lang }
    if ($latest.error) { $problems += "${category}: $($latest.error)" }
    if ($latest.warning) { $problems += "${category}: $($latest.warning)" }
    if ($configured -and $isDefault -and $lang -and $lang -notin $languages) {
      $problems += "${category}: no longer in default setup (possibly stale)"
    }
  }
  if ($WorkflowHealth -and $WorkflowHealth.Failures.Count) { $problems += $WorkflowHealth.Failures }
  if ($configured -and -not $Answer.Truncated) {
    foreach ($lang in $languages) { if ($lang -notin $seen) { $uncertain += "no reported default analysis for $lang" } }
  }
  if ($Answer.Truncated) { $uncertain += "analysis history incomplete" }
  if ($WorkflowHealth -and $WorkflowHealth.Unknown.Count) { $uncertain += $WorkflowHealth.Unknown }
  if ($Setup.Status -ne 200) { $uncertain += "default setup not verified" }
  if ($problems.Count) { return New-CheckResult $false (($problems | Select-Object -Unique) -join "; ") }
  if (-not $analyses.Count) {
    if ($uncertain.Count) { return ($uncertain -join "; ") }
    if ($configured) { return New-CheckResult $false "CodeQL configured but no analysis reported" }
    return "no CodeQL analysis reported"
  }
  if ($uncertain.Count) { return (($uncertain | Select-Object -Unique) -join "; ") }
  $true
}

function Read-WorkflowHealth($Health) {
  if (-not $Health) { return "workflow status not available" }
  if ($Health.Failures.Count) { return New-CheckResult $false ($Health.Failures -join "; ") }
  if ($Health.Unknown.Count) { return ($Health.Unknown -join "; ") }
  if (-not $Health.WorkflowCount) { return "no active workflows" }
  $true
}

# ---------- Checks ----------
# Id      name used in -Only, -Skip and the config file
# Default on = should be there, off = should not be there, ignore = not checked
# On/Off  title when the check finds it on / off
# Fix     page where it is changed ({b} = default branch)
# Need    extra API request, made only when the check is selected
# Test    $r = repository (GraphQL), $a = answer to Need

$Checks = @(
  # About
  @{ Group = "About"; Id = "Description"; Label = "Description"; Default = "on"
     On = "Has description"; Off = "No description"; Fix = ""
     Test = { param($r, $a) -not [string]::IsNullOrWhiteSpace($r.description) } }
  @{ Group = "About"; Id = "Topics"; Label = "Topics"; Default = "on"
     On = "Has topics"; Off = "No topics"; Fix = ""
     Test = { param($r, $a) $r.repositoryTopics.totalCount -gt 0 } }
  @{ Group = "About"; Id = "Website"; Label = "Website link"; Default = "on"
     On = "Has website link"; Off = "No website link"; Fix = ""
     Test = { param($r, $a) -not [string]::IsNullOrWhiteSpace($r.homepageUrl) } }
  @{ Group = "About"; Id = "Template"; Label = "Template repository"; Default = "ignore"
     On = "Is a template repository"; Off = "Is not a template repository"; Fix = "/settings"
     Test = { param($r, $a) $r.isTemplate } }

  @{ Group = "About"; Id = "DefaultBranch"; Label = "Default branch"; Default = "on"
     On = "Default branch matches preference"; Off = "Default branch differs from preference"; Fix = "/settings"
     Test = { param($r, $a)
       if (-not $r.defaultBranchRef) { return "empty repository" }
       New-CheckResult ($r.defaultBranchRef.name -ceq $Settings.ExpectedDefaultBranch) ("Actual: {0}; expected: {1}" -f $r.defaultBranchRef.name, $Settings.ExpectedDefaultBranch) } }

  # Files
  @{ Group = "Files"; Id = "README"; Label = "README"; Default = "on"
     On = "Has README"; Off = "No README"; Fix = "/new/{b}?filename=README.md"
     Test = { param($r, $a) @($r.Files -match '^readme(\.|$)').Count -gt 0 } }
  @{ Group = "Files"; Id = "License"; Label = "LICENSE"; Default = "on"
     On = "Has LICENSE"; Off = "No LICENSE"; Fix = "/community/license/new?branch={b}"
     Test = { param($r, $a) $null -ne $r.licenseInfo } }
  @{ Group = "Files"; Id = "CodeOfConduct"; Label = "CODE_OF_CONDUCT"; Default = "on"
     On = "Has CODE_OF_CONDUCT"; Off = "No CODE_OF_CONDUCT"; Fix = "/new/{b}?filename=CODE_OF_CONDUCT.md"
     Test = { param($r, $a) $null -ne $r.codeOfConduct } }
  @{ Group = "Files"; Id = "Contributing"; Label = "CONTRIBUTING"; Default = "on"
     On = "Has CONTRIBUTING"; Off = "No CONTRIBUTING"; Fix = "/new/{b}?filename=CONTRIBUTING.md"
     Test = { param($r, $a) $null -ne $r.contributingGuidelines } }
  @{ Group = "Files"; Id = "SecurityPolicy"; Label = "SECURITY.md"; Default = "on"
     On = "Has SECURITY.md"; Off = "No SECURITY.md"; Fix = "/new/{b}?filename=SECURITY.md"
     Test = { param($r, $a) $r.isSecurityPolicyEnabled } }
  @{ Group = "Files"; Id = "Funding"; Label = "FUNDING.yml"; Default = "on"
     On = "Has FUNDING.yml"; Off = "No FUNDING.yml"; Fix = "/new/{b}?filename=.github/FUNDING.yml"
     Test = { param($r, $a) @($r.fundingLinks | Where-Object { $_ }).Count -gt 0 } }

  @{ Group = "Files"; Id = "Citation"; Label = "CITATION.cff"; Default = "ignore"
     On = "Has CITATION.cff"; Off = "No CITATION.cff"; Fix = "/new/{b}?filename=CITATION.cff"
     Test = { param($r, $a) "CITATION.cff" -cin (Get-BlobNames $r.root) } }
  @{ Group = "Files"; Id = "IssueTemplates"; Label = "Issue templates"; Default = "on"
     On = "Has issue templates"; Off = "No issue templates"; Fix = "/issues/templates/edit"
     Test = { param($r, $a) Read-Template $r "Issue" } }
  @{ Group = "Files"; Id = "DiscussionTemplates"; Label = "Discussion templates"; Default = "ignore"
     On = "Has discussion templates"; Off = "No discussion templates"; Fix = "/new/{b}?filename=.github/DISCUSSION_TEMPLATE/general.yml"
     Test = { param($r, $a) Read-Template $r "Discussion" } }
  @{ Group = "Files"; Id = "PullRequestTemplate"; Label = "Pull request template"; Default = "on"
     On = "Has pull request template"; Off = "No pull request template"; Fix = "/new/{b}?filename=.github/PULL_REQUEST_TEMPLATE.md"
     Test = { param($r, $a) Read-Template $r "PullRequest" } }
  @{ Group = "Files"; Id = "Changelog"; Label = "CHANGELOG.md"; Default = "ignore"
     On = "Has changelog"; Off = "No changelog"; Fix = "/new/{b}?filename=CHANGELOG.md"
     Test = { param($r, $a) "CHANGELOG.md" -in (Get-BlobNames $r.root) } }
  @{ Group = "Files"; Id = "Gitignore"; Label = ".gitignore"; Default = "ignore"
     On = "Has .gitignore"; Off = "No .gitignore"; Fix = "/new/{b}?filename=.gitignore"
     Test = { param($r, $a) ".gitignore" -cin (Get-BlobNames $r.root) } }
  @{ Group = "Files"; Id = "EditorConfig"; Label = ".editorconfig"; Default = "ignore"
     On = "Has .editorconfig"; Off = "No .editorconfig"; Fix = "/new/{b}?filename=.editorconfig"
     Test = { param($r, $a) ".editorconfig" -cin (Get-BlobNames $r.root) } }
  @{ Group = "Files"; Id = "DependabotConfig"; Label = "Dependabot configuration"; Default = "ignore"
     On = "Has Dependabot configuration"; Off = "No Dependabot configuration"; Fix = "/new/{b}?filename=.github/dependabot.yml"
     Test = { param($r, $a) "dependabot.yml" -cin (Get-BlobNames $r.github) } }

  # Features
  @{ Group = "Features"; Id = "HasActions"; Label = "GitHub Actions"; Default = "ignore"
     On = "GitHub Actions is ON"; Off = "GitHub Actions is OFF"; Fix = "/settings/actions"
     Need = "/actions/permissions"; Admin = $true
     Test = { param($r, $a) Read-Answer $a { param($b) $b.enabled } } }
  @{ Group = "Features"; Id = "Issues"; Label = "Issues"; Default = "on"
     On = "Issues is ON"; Off = "Issues is OFF"; Fix = "/settings#features"
     Test = { param($r, $a) $r.hasIssuesEnabled } }
  @{ Group = "Features"; Id = "PullRequests"; Label = "Pull requests"; Default = "ignore"
     On = "Pull requests is ON"; Off = "Pull requests is OFF"; Fix = "/settings#features"
     Test = { param($r, $a) $r.hasPullRequestsEnabled } }
  @{ Group = "Features"; Id = "Discussions"; Label = "Discussions"; Default = "on"
     On = "Discussions is ON"; Off = "Discussions is OFF"; Fix = "/settings#features"
     Test = { param($r, $a) $r.hasDiscussionsEnabled } }
  @{ Group = "Features"; Id = "Sponsorships"; Label = "Sponsorships"; Default = "on"
     On = "Sponsorships is ON"; Off = "Sponsorships is OFF"; Fix = "/settings#features"
     Test = { param($r, $a) $r.hasSponsorshipsEnabled } }
  @{ Group = "Features"; Id = "Wiki"; Label = "Wiki"; Default = "off"
     On = "Wiki is ON"; Off = "Wiki is OFF"; Fix = "/settings#features"
     Test = { param($r, $a) $r.hasWikiEnabled } }
  @{ Group = "Features"; Id = "Projects"; Label = "Projects"; Default = "off"
     On = "Projects is ON"; Off = "Projects is OFF"; Fix = "/settings#features"
     Test = { param($r, $a) $r.hasProjectsEnabled } }

  # Releases
  @{ Group = "Releases"; Id = "Release"; Label = "Release"; Default = "on"
     On = "Has a release"; Off = "No release"; Fix = "/releases/new"
     Test = { param($r, $a) $null -ne $r.latestRelease } }
  @{ Group = "Releases"; Id = "ImmutableReleases"; Label = "Release immutability"; Default = "on"
     On = "Release immutability is ON"; Off = "Release immutability is OFF"; Fix = "/settings"
     Need = "/immutable-releases"; Admin = $true
     Test = { param($r, $a) Read-Answer $a { param($b) $b.enabled } $false } }

  # Security
  @{ Group = "Security"; Id = "CodeQL"; Label = "CodeQL"; Default = "on"
     On = "CodeQL is ON"; Off = "CodeQL is OFF"; Fix = "/settings/security_analysis"
     Need = "/code-scanning/default-setup"; Admin = $true
     Test = { param($r, $a)
       # Default setup, or a workflow of its own (advanced setup)
       if (@($r.Workflows -match 'codeql').Count) { return $true }
       Read-Answer $a { param($b) $b.state -eq "configured" } } }
  @{ Group = "Security"; Id = "CodeQLHealth"; Label = "CodeQL analysis health"; Default = "on"; OnOnly = $true
     On = "CodeQL analyses healthy"; Off = "CodeQL analysis needs attention"; Fix = "/security/code-scanning/tools"
     Need = "/code-scanning/analyses?tool_name=CodeQL&ref=refs%2Fheads%2F{q}&per_page=100"
     Test = { param($r, $a, $context) Read-CodeQLHealth $r $a $context.Answers[(Get-ApiPath $r "/code-scanning/default-setup")] $context.CodeQL[$r.nameWithOwner] } }
  @{ Group = "Security"; Id = "ActionsHealth"; Label = "Actions workflow health"; Default = "on"; OnOnly = $true
     On = "Latest workflows healthy"; Off = "Latest workflows need attention"; Fix = "/actions"
     Test = { param($r, $a, $context) Read-WorkflowHealth $context.Actions[$r.nameWithOwner] } }
  @{ Group = "Security"; Id = "PrivateReporting"; Label = "Private vulnerability reporting"; Default = "on"
     On = "Private vulnerability reporting is ON"; Off = "Private vulnerability reporting is OFF"; Fix = "/settings/security_analysis"
     Need = "/private-vulnerability-reporting"; Public = $true
     Test = { param($r, $a) Read-Answer $a { param($b) $b.enabled } } }
  @{ Group = "Security"; Id = "DependabotAlerts"; Label = "Dependabot alerts"; Default = "on"
     On = "Dependabot alerts is ON"; Off = "Dependabot alerts is OFF"; Fix = "/settings/security_analysis"
     Admin = $true
     Test = { param($r, $a) $r.hasVulnerabilityAlertsEnabled } }
  @{ Group = "Security"; Id = "DependabotUpdates"; Label = "Dependabot security updates"; Default = "on"
     On = "Dependabot security updates is ON"; Off = "Dependabot security updates is OFF"; Fix = "/settings/security_analysis"
     Need = "/automated-security-fixes"; Admin = $true
     Test = { param($r, $a) Read-Answer $a { param($b) $b.enabled } $false } }
  @{ Group = "Security"; Id = "SecretScanning"; Label = "Secret scanning"; Default = "on"
     On = "Secret scanning is ON"; Off = "Secret scanning is OFF"; Fix = "/settings/security_analysis"
     Need = ""; Admin = $true
     Test = { param($r, $a) Read-SecuritySetting $a "secret_scanning" } }
  @{ Group = "Security"; Id = "PushProtection"; Label = "Push protection"; Default = "on"
     On = "Push protection is ON"; Off = "Push protection is OFF"; Fix = "/settings/security_analysis"
     Need = ""; Admin = $true
     Test = { param($r, $a) Read-SecuritySetting $a "secret_scanning_push_protection" } }
  @{ Group = "Security"; Id = "BranchProtection"; Label = "Default branch protection"; Default = "on"
     On = "Default branch is protected"; Off = "Default branch is not protected"; Fix = "/settings/rules"
     Need = "/rules/branches/{b}"
     Test = { param($r, $a)
       if (-not $r.defaultBranchRef) { return "empty repository" }
       # Classic branch protection, or a ruleset
       if ($r.defaultBranchRef.branchProtectionRule) { return $true }
       Read-Answer $a { param($b) @($b | Where-Object { $_ }).Count -gt 0 } } }
  @{ Group = "Security"; Id = "ActionsReadOnly"; Label = "Read-only Actions token"; Default = "on"
     On = "Actions token is read-only"; Off = "Actions token can write"; Fix = "/settings/actions"
     Need = "/actions/permissions/workflow"; Admin = $true
     Test = { param($r, $a) Read-Answer $a { param($b) $b.default_workflow_permissions -eq "read" } } }
  # Not on/off: a count of open alerts, printed first
  @{ Group = "Security"; Id = "OpenAlerts"; Label = "Count open alerts"; Default = "on"; IsCount = $true }
)

$CodeAlerts   = "/code-scanning/alerts?state=open&per_page=100"
$SecretAlerts = "/secret-scanning/alerts?state=open&per_page=100&hide_secret=true"

# ---------- Helpers ----------

function Stop-Audit([string]$Message) {
  Write-Host $Message -ForegroundColor Red
  exit 1
}

# "powershell -File" passes a,b as one text, so lists are split here
function Split-List($Values) {
  @($Values | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Confirm-CheckId($Ids) {
  $unknown = @($Ids | Where-Object { $_ -and $_ -notin $Checks.Id })
  if ($unknown.Count) {
    Stop-Audit ("Unknown check: {0}`nAvailable: {1}" -f ($unknown -join ", "), ($Checks.Id -join ", "))
  }
}

function Test-Interactive {
  try { return -not ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) -and [Console]::WindowHeight -gt 5 }
  catch { return $false }
}

# ---------- Screen ----------

# Runs $Body on a separate screen, so what was in the terminal comes back after it
function Use-Screen([scriptblock]$Body) {
  $esc = [char]27
  $alternate = [bool]$Host.UI.SupportsVirtualTerminal
  if ($alternate) { [Console]::Write("$esc[?1049h") }
  # PowerShell 7 removes colors from the text when this is not Ansi
  $rendering = if ($PSStyle) { $PSStyle.OutputRendering }
  if ($PSStyle) { $PSStyle.OutputRendering = "Ansi" }
  [Console]::Clear()
  try {
    [Console]::CursorVisible = $false
    & $Body
  } finally {
    if ($PSStyle) { $PSStyle.OutputRendering = $rendering }
    [Console]::CursorVisible = $true
    [Console]::Clear()
    if ($alternate) { [Console]::Write("$esc[?1049l") }
  }
}

$ColorCodes = @{ Red = 91; Green = 92; Yellow = 93; Cyan = 96; White = 97; Gray = 37; DarkGray = 90; DarkCyan = 36 }

# Colors go inside the text: -ForegroundColor is lost on the separate screen
function Write-Part([string]$Text, [string]$Color, [bool]$EndLine) {
  if ($Host.UI.SupportsVirtualTerminal) {
    $esc = [char]27
    Write-Host "$esc[$($ColorCodes[$Color])m$Text$esc[0m" -NoNewline:(-not $EndLine)
  } else {
    Write-Host $Text -ForegroundColor $Color -NoNewline:(-not $EndLine)
  }
}

# Parts is a list of text, color, text, color... for a row with more than one color
function Write-Row($Row, [bool]$Selected, [int]$Width) {
  $room = $Width - 2
  $color = if ($Row.Color) { $Row.Color } else { "Gray" }
  $parts = if ($Row.Parts) { $Row.Parts } else { "$($Row.Text)", $color }
  if ($Row.Note) { $parts = @($parts) + "  $($Row.Note)", "DarkGray" }
  Write-Part $(if ($Selected) { "> " } else { "  " }) "Cyan" $false
  for ($i = 0; $i -lt $parts.Count; $i += 2) {
    $text = $parts[$i]
    if ($text.Length -gt $room) { $text = $text.Substring(0, $room) }
    $room -= $text.Length
    # A clickable link that keeps the whole address even when the text is cut
    if ($i -eq 0 -and $Row.Url -and $Host.UI.SupportsVirtualTerminal) {
      $esc = [char]27
      $text = "$esc]8;;$($Row.Url)$esc\$text$esc]8;;$esc\"
    }
    Write-Part $text $parts[$i + 1] $false
  }
  Write-Part (" " * $room) "Gray" $true
}

# Puts the key hints in as many lines as the window needs
function Format-Keys([string[]]$Keys) {
  $line = ""
  foreach ($k in $Keys) {
    if ($line -and $line.Length + $k.Length + 3 -gt [Console]::WindowWidth - 3) { @{ Text = $line; Color = "DarkGray" }; $line = $k }
    elseif ($line) { $line += "   $k" }
    else { $line = $k }
  }
  @{ Text = $line; Color = "DarkGray" }
}

# Draws a list and moves in it. Returns the first key that is not a movement.
# Rows: Text, Color, Note, Item, Url. A row with Fixed = $true cannot be selected.
# $State.Pos and $State.Top keep the position between calls.
function Read-List($Header, $Rows, $State) {
  $Rows = @($Rows)
  $can = @(for ($i = 0; $i -lt $Rows.Count; $i++) { if (-not $Rows[$i].Fixed) { $i } })
  $size = ""; $painted = -1; $all = $true
  while ($true) {
    $width = [Math]::Max([Console]::WindowWidth - 1, 20)
    $height = [Math]::Max([Console]::WindowHeight - $Header.Count - 1, 1)
    if ($size -ne "$width x $height") {
      if ($size) { [Console]::Clear() }
      $size = "$width x $height"; $all = $true
    }
    if ($can.Count -and $State.Pos -notin $can) {
      $before = @($can | Where-Object { $_ -lt $State.Pos })
      $State.Pos = if ($before.Count) { $before[-1] } else { $can[0] }
    }
    $top = $State.Top
    if ($State.Pos -lt $top) { $top = $State.Pos }
    # The link under a row has to be visible too
    $end = $State.Pos + [int]($height -gt 1 -and $State.Pos + 1 -lt $Rows.Count -and $Rows[$State.Pos + 1].Url -and $Rows[$State.Pos + 1].Fixed)
    if ($end -ge $top + $height) { $top = $end - $height + 1 }
    if ($can.Count -and $State.Pos -eq $can[0] -and $State.Pos -lt $height) { $top = 0 }
    $top = [Math]::Max([Math]::Min($top, $Rows.Count - $height), 0)
    if ($top -ne $State.Top) { $State.Top = $top; $all = $true }

    if ($all) {
      [Console]::SetCursorPosition(0, 0)
      foreach ($h in $Header) {
        $row = $h.Clone()
        if ($h -eq $Header[0] -and $Rows.Count -gt $height) { $row.Note = "lines {0}-{1} of {2}" -f ($top + 1), ($top + $height), $Rows.Count }
        Write-Row $row $false $width
      }
      for ($i = $top; $i -lt $top + $height; $i++) {
        if ($i -lt $Rows.Count) { Write-Row $Rows[$i] ($i -eq $State.Pos -and $can.Count) $width }
        else { Write-Row @{} $false $width }
      }
      $all = $false
    } elseif ($painted -ne $State.Pos) {
      foreach ($i in $painted, $State.Pos) {
        [Console]::SetCursorPosition(0, $Header.Count + $i - $top)
        Write-Row $Rows[$i] ($i -eq $State.Pos) $width
      }
    }
    $painted = $State.Pos

    $key = "$([Console]::ReadKey($true).Key)"
    $at = [Array]::IndexOf($can, $State.Pos)
    $last = $can.Count - 1
    if ($key -notin "UpArrow", "DownArrow", "PageUp", "PageDown", "Home", "End") { return $key }
    if (-not $can.Count) { continue }
    $at = switch ($key) {
      "UpArrow"   { if ($at -gt 0) { $at - 1 } else { $last } }
      "DownArrow" { if ($at -lt $last) { $at + 1 } else { 0 } }
      "PageUp"    { [Math]::Max($at - $height, 0) }
      "PageDown"  { [Math]::Min($at + $height, $last) }
      "Home"      { 0 }
      "End"       { $last }
    }
    $State.Pos = $can[$at]
  }
}

# ---------- Menu ----------

function Get-NextState([string]$State, $Check) {
  if ($State -eq "ignore") { return "on" }
  if ($State -eq "on" -and -not ($Check.IsCount -or $Check.OnOnly)) { return "off" }
  return "ignore"
}

# The check mark. Consoles before Windows 11 may not have it in their font, so they get a similar one.
function Get-CheckMark {
  $modern = $env:OS -ne "Windows_NT" -or $env:WT_SESSION -or [Environment]::OSVersion.Version.Build -ge 22000
  if ($modern) { [char]0x2713 } else { [char]0x221A }
}

# Returns the new choices, or nothing when cancelled with Esc
function Show-Menu($Current) {
  $Wanted = $Current.Checks.Clone()
  $filters = $Current.Filters.Clone()
  $expected = $Current.ExpectedDefaultBranch
  $message = ""
  $marks = @{ on = "[$(Get-CheckMark)]", "Green"; off = "[X]", "Red"; ignore = "[ ]", "DarkGray" }
  $state = @{ Pos = 0; Top = 0 }
  while ($true) {
    $header = @(
      @{ Parts = $marks.on + " should be on   ", "Gray" + $marks.off + " should be off   ", "Gray" + $marks.ignore + " ignore", "Gray" }
      Format-Keys "up/down = move", "space = change", "E = edit branch", "D = defaults", "enter = save and run", "esc = cancel"
      @{ Text = $message; Color = "Yellow" }
    )
    $rows = @(
      @{ Text = "Repository filters (include/exclude)"; Color = "Cyan"; Fixed = $true }
      foreach ($key in $FilterLabels.Keys) {
        $mark, $color = if ($filters[$key]) { $marks.on } else { $marks.ignore }
        @{ Parts = "  $mark ", $color, $FilterLabels[$key], "Gray"; Filter = $key }
      }
      @{ Text = "Expected default branch: $expected"; Color = "Cyan"; EditBranch = $true }
      foreach ($g in ($Checks.Group | Select-Object -Unique)) {
        @{ Text = $g; Color = "Cyan"; Item = @($Checks | Where-Object { $_.Group -eq $g }) }
        foreach ($c in $Checks) {
          if ($c.Group -ne $g) { continue }
          $mark, $color = $marks[$Wanted[$c.Id]]
          $labelColor = if ($mark -eq "[ ]") { "DarkGray" } else { "Gray" }
          @{ Parts = "  $mark ", $color, $c.Label, $labelColor; Item = @($c) }
        }
      }
    )
    $keyPressed = Read-List $header $rows $state
    $row = $rows[$state.Pos]
    $message = ""
    if ($keyPressed -eq "E" -or ($keyPressed -eq "Spacebar" -and $row.EditBranch)) {
      [Console]::Clear()
      [Console]::CursorVisible = $true
      try { $inputBranch = Read-Host "Expected branch (current: $expected; empty keeps current)" }
      finally { [Console]::CursorVisible = $false }
      if ($inputBranch) {
        if (Test-BranchName $inputBranch) { $expected = $inputBranch }
        else { $message = "Invalid Git branch name; previous value kept." }
      }
      continue
    }
    switch ($keyPressed) {
      "D" {
        foreach ($c in $Checks) { $Wanted[$c.Id] = $c.Default }
        $filters = Get-FilterDefaults
        $expected = "main"
      }
      "Spacebar" {
        if ($row.Filter) { $filters[$row.Filter] = -not $filters[$row.Filter]; continue }
        $members = $row.Item
        if (-not $members) { continue }
        $next = Get-NextState $Wanted[$members[0].Id] $members[0]
        foreach ($c in $members) {
          $Wanted[$c.Id] = if (($c.IsCount -or $c.OnOnly) -and $next -eq "off") { "ignore" } else { $next }
        }
      }
      "Enter" {
        if (-not ($filters.Public -or $filters.Private) -or -not ($filters.Active -or $filters.Archived) -or -not ($filters.Source -or $filters.Forked)) {
          $message = "Select at least one option in each filter pair."
          continue
        }
        return @{ Checks = $Wanted; Filters = $filters; ExpectedDefaultBranch = $expected }
      }
      "Escape" { return }
    }
  }
}

# ---------- Install ----------

# Adds a folder to the user PATH, keeping %VARIABLES% already in it as they are
function Add-ToUserPath([string]$Folder, [string]$KeyName = "Environment") {
  $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($KeyName, $true)
  try {
    $current = "$($key.GetValue('Path', '', 'DoNotExpandEnvironmentNames'))"
    $folders = $current -split ';' | ForEach-Object { [Environment]::ExpandEnvironmentVariables($_).TrimEnd('\') }
    if ($Folder.TrimEnd('\') -in $folders) { return $false }
    $new = if ($current) { $current.TrimEnd(';') + ";$Folder" } else { $Folder }
    $key.SetValue("Path", $new, "ExpandString")
  } finally { $key.Close() }
  # Changing any variable this way tells Windows to reload them for new terminals
  [Environment]::SetEnvironmentVariable("REPO_AUDIT_REFRESH", $null, "User")
  return $true
}

function Invoke-Setup([bool]$Remove) {
  if ($env:OS -ne "Windows_NT") { Stop-Audit "-Install and -Uninstall work only on Windows." }
  if (-not $PSCommandPath) { Stop-Audit "Download repo-audit.ps1 and run it from the file." }
  $target = Join-Path $env:LOCALAPPDATA "Programs\github-repo-audit"
  $bin = Join-Path $env:USERPROFILE "bin"
  $script = Join-Path $target "repo-audit.ps1"
  $config = Join-Path $target "repo-audit.json"
  $command = Join-Path $bin "repo-audit.cmd"

  if ($Remove) {
    foreach ($file in $command, $script, $config) {
      if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file; Write-Host "Removed $file" }
    }
    if ((Test-Path -LiteralPath $target) -and -not (Get-ChildItem -LiteralPath $target -Force)) { Remove-Item -LiteralPath $target }
    Write-Host "Your PATH was not changed, because other tools may use $bin." -ForegroundColor DarkGray
    return
  }

  [void](New-Item -ItemType Directory -Force -Path $target, $bin)
  if ($PSCommandPath -ne $script) {
    Copy-Item -LiteralPath $PSCommandPath -Destination $script -Force
    if ((Test-Path -LiteralPath $configPath) -and -not (Test-Path -LiteralPath $config)) { Copy-Item -LiteralPath $configPath -Destination $config }
  }
  Set-Content -LiteralPath $command -Encoding ASCII -Value @(
    '@echo off'
    'powershell -NoProfile -ExecutionPolicy Bypass -File "%LOCALAPPDATA%\Programs\github-repo-audit\repo-audit.ps1" %*'
  )
  [void](Add-ToUserPath $bin)
  Write-Host "Installed. Run: repo-audit" -ForegroundColor Green
  if ($bin -notin ($env:Path -split ';').TrimEnd('\')) { Write-Host "Open a new terminal first, so it finds the command." -ForegroundColor Yellow }
}

# ---------- GitHub API ----------

function ConvertFrom-Response($Response) {
  $text = $Response.Content.ReadAsStringAsync().Result
  $body = $null
  if ($text) { try { $body = $text | ConvertFrom-Json } catch { $body = $null } }
  $status = [int]$Response.StatusCode
  $wait = 0
  if ($Response.Headers.RetryAfter -and $Response.Headers.RetryAfter.Delta) {
    $wait = [int]$Response.Headers.RetryAfter.Delta.TotalSeconds
  }
  $limited = $status -eq 429 -or ($status -eq 403 -and ($wait -gt 0 -or "$($body.message)" -match "rate limit"))
  @{ Status = $status; Body = $body; RateLimited = $limited; Wait = $wait }
}

# Runs many requests at the same time. Returns a table: path -> answer.
# GET by default. A path found in $Bodies is a GraphQL query with that body.
function Invoke-All([string[]]$Paths, $Bodies = @{}) {
  $answers = @{}
  $todo = $Paths
  foreach ($attempt in 1..3) {
    $queue = New-Object System.Collections.Queue (, $todo)
    $running = New-Object System.Collections.ArrayList
    while ($queue.Count -or $running.Count) {
      while ($queue.Count -and $running.Count -lt $Threads) {
        $path = $queue.Dequeue()
        $task = if ($Bodies[$path]) {
          $Http.PostAsync("graphql", (New-Object System.Net.Http.StringContent($Bodies[$path], [Text.Encoding]::UTF8, "application/json")))
        } else { $Http.GetAsync($path) }
        [void]$running.Add(@{ Path = $path; Task = $task })
      }
      # Short waits keep Ctrl+C working
      $done = [Threading.Tasks.Task]::WaitAny([Threading.Tasks.Task[]]@($running | ForEach-Object { $_.Task }), 250)
      if ($done -lt 0) { continue }
      $job = $running[$done]
      $running.RemoveAt($done)
      if ($job.Task.Status -eq "RanToCompletion") {
        $answers[$job.Path] = ConvertFrom-Response $job.Task.Result
        $job.Task.Result.Dispose()
      } else {
        $answers[$job.Path] = @{ Status = 0; Body = $null; RateLimited = $false; Wait = 0 }
      }
      if ($answers.Count % 20 -eq 0) {
        Write-Progress -Activity "Reading settings" -PercentComplete ([Math]::Min(100 * $answers.Count / $Paths.Count, 100))
      }
    }
    $todo = @($Paths | Where-Object { $answers[$_].RateLimited -or $answers[$_].Status -eq 0 -or $answers[$_].Status -ge 500 })
    if (-not $todo.Count -or $attempt -eq 3) { break }
    $wait = ($todo | ForEach-Object { $answers[$_].Wait } | Measure-Object -Maximum).Maximum
    if ($wait -gt 60) { break }   # Too long: report as not verified instead
    Start-Sleep -Seconds ([Math]::Max($wait, 2 * $attempt))
  }
  Write-Progress -Activity "Reading settings" -Completed
  $answers
}

# One GraphQL query per item of $Variables, at the same time. Returns the data of each.
function Invoke-GraphQL([string]$Query, $Variables) {
  $bodies = @{}
  $keys = @(foreach ($v in $Variables) {
    $key = "graphql-$($bodies.Count)"
    $bodies[$key] = @{ query = $Query; variables = $v } | ConvertTo-Json -Depth 5 -Compress
    $key
  })
  $results = Invoke-All $keys $bodies
  foreach ($key in $keys) {
    $answer = $results[$key]
    if ($answer.Status -eq 0) { Stop-Audit "Could not reach api.github.com. Check your connection." }
    if ($answer.Status -ne 200 -or -not $answer.Body.data) {
      $why = if ($answer.Body.errors) { $answer.Body.errors[0].message } else { $answer.Body.message }
      Stop-Audit "GitHub answered HTTP $($answer.Status): $why"
    }
    $answer.Body.data
  }
}

$ListQuery = @'
query($owner: String!, $after: String) {
  repositoryOwner(login: $owner) {
    repositories(first: 100, after: $after, ownerAffiliations: OWNER, orderBy: {field: NAME, direction: ASC}) {
      pageInfo { hasNextPage endCursor }
      nodes { id name isFork isArchived isPrivate }
    }
  }
}
'@

$DetailQuery = @'
query($ids: [ID!]!) {
  nodes(ids: $ids) {
    ... on Repository {
      name nameWithOwner description homepageUrl isPrivate isFork isArchived isTemplate viewerCanAdminister
      hasIssuesEnabled hasPullRequestsEnabled hasDiscussionsEnabled hasSponsorshipsEnabled hasWikiEnabled hasProjectsEnabled
      hasVulnerabilityAlertsEnabled isSecurityPolicyEnabled
      repositoryTopics { totalCount }
      licenseInfo { key }
      codeOfConduct { key }
      contributingGuidelines { url }
      fundingLinks { url }
      latestRelease { tagName }
      defaultBranchRef { name branchProtectionRule { id } }
      vulnerabilityAlerts(states: OPEN) { totalCount }
      root: object(expression: "HEAD:") { ... on Tree { entries { name type } } }
      github: object(expression: "HEAD:.github") { ... on Tree { entries { name type } } }
      docs: object(expression: "HEAD:docs") { ... on Tree { entries { name type } } }
      issueForms: object(expression: "HEAD:.github/ISSUE_TEMPLATE") { ... on Tree { entries { name type } } }
      discussionForms: object(expression: "HEAD:.github/DISCUSSION_TEMPLATE") { ... on Tree { entries { name type } } }
      prRoot: object(expression: "HEAD:PULL_REQUEST_TEMPLATE") { ... on Tree { entries { name type } } }
      prGitHub: object(expression: "HEAD:.github/PULL_REQUEST_TEMPLATE") { ... on Tree { entries { name type } } }
      prDocs: object(expression: "HEAD:docs/PULL_REQUEST_TEMPLATE") { ... on Tree { entries { name type } } }
      flows: object(expression: "HEAD:.github/workflows") { ... on Tree { entries { name } } }
    }
  }
}
'@

function Get-RepositoryList([string]$Login) {
  $after = $null
  do {
    $data = Invoke-GraphQL $ListQuery @{ owner = $Login; after = $after }
    if (-not $data.repositoryOwner) { Stop-Audit "User or organization not found: $Login" }
    $page = $data.repositoryOwner.repositories
    $page.nodes | Where-Object { $_ }
    $after = $page.pageInfo.endCursor
  } while ($page.pageInfo.hasNextPage)
}

# Small batches: GitHub times out when one query asks for too much
function Get-RepositoryDetail([string[]]$Ids) {
  $batches = @(for ($i = 0; $i -lt $Ids.Count; $i += 10) {
    @{ ids = @($Ids[$i..([Math]::Min($i + 9, $Ids.Count - 1))]) }
  })
  foreach ($r in (Invoke-GraphQL $DetailQuery $batches | ForEach-Object { $_.nodes })) {
    if (-not $r) { continue }
    $branch = if ($r.defaultBranchRef) { $r.defaultBranchRef.name } else { "main" }
    $files = @(@(Get-BlobNames $r.root) + @(Get-BlobNames $r.github) + @(Get-BlobNames $r.docs))
    $flows = @($r.flows.entries | Where-Object { $_ } | ForEach-Object { $_.name })
    $r | Add-Member -NotePropertyMembers @{
      Branch = [Uri]::EscapeDataString($branch).Replace("%2F", "/"); QueryBranch = [Uri]::EscapeDataString($branch); Files = $files; Workflows = $flows
    } -PassThru
  }
}

function Get-ApiPath($Repository, [string]$Need) {
  "repos/" + $Repository.nameWithOwner + $Need.Replace("{b}", $Repository.Branch).Replace("{q}", $Repository.QueryBranch)
}

# Why a check cannot apply to a repository, or nothing if it can
function Get-Blocker($Check, $Repository) {
  if ($Check.Id -eq "CodeQLHealth" -and -not $Repository.defaultBranchRef) { return "empty repository" }
  if ($Check.Public -and $Repository.isPrivate) { return $NeedPublic }
  if ($Check.Admin -and -not $Repository.viewerCanAdminister) { return $NeedAdmin }
}

# ---------- Health requests ----------

function Complete-HealthPages($Answers, [string[]]$Paths, [string]$Collection = "") {
  # The most recent CodeQL analysis for an obsolete language can be several pages back.
  # Request further pages in batches and do not silently claim complete coverage at the cap.
  $pending = @($Paths | Where-Object { $Answers[$_].Status -eq 200 })
  foreach ($page in 1..20) {
    $next = @()
    foreach ($path in $pending) {
      $answer = $Answers[$path]
      $current = @(if ($Collection) { $answer.Body.$Collection | Where-Object { $_ } } else { $answer.Body | Where-Object { $_ } })
      if ($page -eq 1) { $answer.Items = $current }
      $needMore = if ($Collection) { $answer.Items.Count -lt $answer.Body.total_count } else { $current.Count -ge 100 }
      if ($needMore) {
        if ($page -eq 20) { $answer.Truncated = $true }
        else { $next += $path }
      }
    }
    if (-not $next.Count) { break }
    $requests = @($next | ForEach-Object { "$_&page=$($page + 1)" })
    $more = Invoke-All $requests
    foreach ($path in $next) {
      $original = $Answers[$path]
      $result = $more["$path&page=$($page + 1)"]
      if ($result.Status -ne 200) { $original.Truncated = $true; continue }
      $items = @(if ($Collection) { $result.Body.$Collection | Where-Object { $_ } } else { $result.Body | Where-Object { $_ } })
      $original.Items = @($original.Items) + $items
      $original.Body = $result.Body
    }
    $pending = @($next | Where-Object { -not $Answers[$_].Truncated })
  }
  foreach ($path in $Paths) {
    $answer = $Answers[$path]
    if ($answer.Status -eq 200) {
      if ($Collection) { $answer.Body.$Collection = @($answer.Items) }
      else { $answer.Body = @($answer.Items) }
    }
  }
}

function Read-WorkflowResults($Repositories, $Answers, [bool]$AllWorkflows) {
  $result = @{}; $codeql = @{}; $jobs = @()
  foreach ($r in $Repositories) {
    $all = @{ Failures = @(); Unknown = @(); WorkflowCount = 0 }
    $code = @{ Failures = @(); Unknown = @(); WorkflowCount = 0 }
    $result[$r.nameWithOwner] = $all; $codeql[$r.nameWithOwner] = $code
    if (-not $r.defaultBranchRef) { $all.Unknown += "empty repository"; continue }
    $path = Get-ApiPath $r "/actions/workflows?per_page=100"
    $answer = $Answers[$path]
    if ($answer.Status -ne 200) { $all.Unknown += "workflows not verified"; $code.Unknown += "CodeQL workflows not verified"; continue }
    if ($answer.Truncated) { $all.Unknown += "workflow list incomplete"; $code.Unknown += "workflow list incomplete" }
    foreach ($workflow in @($answer.Body.workflows | Where-Object { $_ -and $_.state -eq "active" })) {
      $isCodeQL = "$($workflow.name) $($workflow.path)" -match "codeql|github-code-scanning"
      if (-not ($AllWorkflows -or $isCodeQL)) { continue }
      $jobPath = Get-ApiPath $r "/actions/workflows/$($workflow.id)/runs?branch={q}&per_page=1"
      $jobs += @{ Repo = $r.nameWithOwner; Name = $workflow.name; CodeQL = $isCodeQL; Path = $jobPath }
      $all.WorkflowCount++
      if ($isCodeQL) { $code.WorkflowCount++ }
    }
  }
  $runs = if ($jobs.Count) { Invoke-All @($jobs.Path | Select-Object -Unique) } else { @{} }
  foreach ($job in $jobs) {
    $all = $result[$job.Repo]; $code = $codeql[$job.Repo]
    $answer = $runs[$job.Path]
    $run = if ($answer.Status -eq 200) { @($answer.Body.workflow_runs | Where-Object { $_ }) | Select-Object -First 1 }
    if (-not $run) { $note = "$($job.Name): no run reported on default branch" }
    elseif ($run.status -ne "completed") { $note = "$($job.Name): latest run $($run.status)" }
    elseif ($run.conclusion -in "failure", "timed_out", "action_required", "startup_failure") {
      $problem = "$($job.Name): $($run.conclusion)"
      $all.Failures += $problem
      if ($job.CodeQL) { $code.Failures += $problem }
      continue
    } elseif ($run.conclusion -notin "success", "neutral", "skipped") { $note = "$($job.Name): $($run.conclusion)" }
    else { continue }
    $all.Unknown += $note
    if ($job.CodeQL) { $code.Unknown += $note }
  }
  @{ All = $result; CodeQL = $codeql }
}

# ---------- Audit ----------

# Reads GitHub and compares it with $Wanted.
# Findings with Why are unknown; the others are different from what was chosen.
function Read-Audit($Wanted, $Filters) {
  $active = @($Checks | Where-Object { $Wanted[$_.Id] -ne "ignore" })
  $countAlerts = "OpenAlerts" -in $active.Id
  $active = @($active | Where-Object { -not $_.IsCount })

  if (-not $script:Owner) { $script:Owner = (Invoke-GraphQL "query { viewer { login } }" @{}).viewer.login }
  $allRepos = @(Get-RepositoryList $Owner)
  $repos = $allRepos
  $script:SharedTemplates = $null; $script:SharedTemplatesUnknown = $false
  if (@($active.Id | Where-Object { $_ -in "IssueTemplates", "DiscussionTemplates", "PullRequestTemplate" }).Count) {
    $shared = $allRepos | Where-Object { $_.name -eq ".github" -and -not $_.isPrivate } | Select-Object -First 1
    if ($shared) {
      $script:SharedTemplates = Get-RepositoryDetail @($shared.id) | Select-Object -First 1
      if (-not $script:SharedTemplates) { $script:SharedTemplatesUnknown = $true }
    }
  }
  if ($Repo.Count) {
    $missing = @($Repo | Where-Object { $_ -notin $repos.name })
    if ($missing.Count) { Stop-Audit "Repository not found in ${Owner}: $($missing -join ', ')" }
    $repos = @($repos | Where-Object { $_.name -in $Repo })
  }
  $repos = @($repos | Where-Object { Test-RepositoryFilter $_ $Filters })
  if (-not $repos.Count) { return @{ Repos = @(); Findings = @(); Titles = [ordered]@{} } }
  Write-Host "Reading $($repos.Count) repositories..." -ForegroundColor DarkGray
  $found = $repos.Count
  $repos = @(Get-RepositoryDetail $repos.id)
  if ($repos.Count -lt $found) { Write-Warning "$($found - $repos.Count) repositories could not be read." }

  $wantCodeQLHealth = "CodeQLHealth" -in $active.Id
  $wantActionsHealth = "ActionsHealth" -in $active.Id
  $paths = @(foreach ($r in $repos) {
    if ($wantCodeQLHealth -and $r.defaultBranchRef) { Get-ApiPath $r "/code-scanning/default-setup" }
    if (($wantCodeQLHealth -or $wantActionsHealth) -and $r.defaultBranchRef) { Get-ApiPath $r "/actions/workflows?per_page=100" }
    foreach ($c in $active) {
      if ($null -ne $c.Need -and -not (Get-Blocker $c $r)) { Get-ApiPath $r $c.Need }
    }
    if ($countAlerts -and $r.viewerCanAdminister) { Get-ApiPath $r $CodeAlerts; Get-ApiPath $r $SecretAlerts }
  }) | Select-Object -Unique
  $answers = if ($paths) { Invoke-All $paths } else { @{} }
  $context = @{ Answers = $answers; Actions = @{}; CodeQL = @{} }
  if ($wantCodeQLHealth) {
    Complete-HealthPages $answers @($paths | Where-Object { $_ -like "*/code-scanning/analyses?*" })
  }
  if ($wantCodeQLHealth -or $wantActionsHealth) {
    Complete-HealthPages $answers @($paths | Where-Object { $_ -like "*/actions/workflows?*" }) "workflows"
    $health = Read-WorkflowResults $repos $answers $wantActionsHealth
    $context.Actions = $health.All; $context.CodeQL = $health.CodeQL
  }

  $titles = [ordered]@{}
  $findings = @(foreach ($r in $repos) {
    $base = @{ Repo = $r.nameWithOwner; Name = $r.name; Private = $r.isPrivate; Why = $null; Detail = $null }
    $url = "https://github.com/" + $r.nameWithOwner

    if ($countAlerts) {
      $counts = @(
        if ($r.viewerCanAdminister -and $r.hasVulnerabilityAlertsEnabled -and $r.vulnerabilityAlerts) { $r.vulnerabilityAlerts.totalCount } else { -1 }
        foreach ($path in $CodeAlerts, $SecretAlerts) {
          $answer = $answers[(Get-ApiPath $r $path)]
          if ($answer.Status -eq 200) { @($answer.Body | Where-Object { $_ }).Count } else { -1 }
        }
      )
      $shown = @($counts | ForEach-Object { if ($_ -lt 0) { "-" } elseif ($_ -ge 100) { "100+" } else { "$_" } })
      $total = ($counts | Where-Object { $_ -gt 0 } | Measure-Object -Sum).Sum
      if ($total) {
        [pscustomobject]($base + @{ Id = "OpenAlerts"; Url = "$url/security"; Order = -$total; Rank = -1 }) | ForEach-Object {
          $_.Detail = "Dependabot {0}, code scanning {1}, secrets {2}" -f $shown; $_ }
      }
      $kinds = "Dependabot", "code scanning", "secrets"
      $off = @(0..2 | Where-Object { $counts[$_] -lt 0 } | ForEach-Object { $kinds[$_] })
      if ($off) {
        [pscustomobject]($base + @{ Id = "OpenAlerts"; Url = "$url/security"; Order = 0; Rank = -1 }) | ForEach-Object {
          $_.Why = "off or not accessible: " + ($off -join ", "); $_ }
      }
    }

    foreach ($c in $active) {
      $want = $Wanted[$c.Id] -eq "on"
      $value = Get-Blocker $c $r
      if (-not $value) {
        $answer = if ($null -ne $c.Need) { $answers[(Get-ApiPath $r $c.Need)] }
        $value = & $c.Test $r $answer $context
      }
      $detail = $null
      $why = $null
      if ($value -is [hashtable]) {
        $detail = $value.Detail
        $why = $value.Why
        $value = $value.Value
      } elseif ($value -is [string]) { $why = $value }
      if (-not $why -and [bool]$value -eq $want) { continue }
      # "new file" pages only make sense when the file is missing
      $fix = if (-not $want -and $c.Group -eq "Files") { "" } else { $c.Fix.Replace("{b}", $r.Branch) }
      $finding = [pscustomobject]($base + @{ Id = $c.Id; Url = $url + $fix; Order = 0; Rank = [Array]::IndexOf($Checks, $c) })
      $finding.Why = if ($why) { $why -replace '[\x00-\x1f\x7f-\x9f]', " " }
      $finding.Detail = if ($detail) { $detail -replace '[\x00-\x1f\x7f-\x9f]', " " }
      $finding
    }
  })
  if ($countAlerts) { $titles["OpenAlerts"] = @{ Group = "Alerts"; Title = "Open alerts"; Label = "Open alerts" } }
  foreach ($c in $active) {
    $titles[$c.Id] = @{ Group = $c.Group; Label = $c.Label; Title = $(if ($Wanted[$c.Id] -eq "on") { $c.Off } else { $c.On }) }
  }
  @{ Repos = $repos; Findings = $findings; Titles = $titles }
}

# What is left after the ignored repositories and the "public only" filter
function Select-Visible($Data, [bool]$Public) {
  $show = { param($name, $private) ($Repo.Count -or $name -notin $Settings.IgnoreRepos) -and -not ($Public -and $private) }
  $findings = @($Data.Findings | Where-Object { & $show $_.Repo $_.Private })
  $gaps = @($findings | Where-Object { -not $_.Why } | Sort-Object Order, Name, Rank)
  $unknown = @($findings | Where-Object { $_.Why } | Sort-Object Name)
  $repos = @($Data.Repos | Where-Object { & $show $_.nameWithOwner $_.isPrivate })
  $byCheck = @{}; $unknownBy = @{}
  foreach ($id in $Data.Titles.Keys) { $byCheck[$id] = @(); $unknownBy[$id] = @() }
  foreach ($g in ($gaps | Group-Object Id)) { $byCheck[$g.Name] = @($g.Group) }
  foreach ($g in ($unknown | Group-Object Id)) { $unknownBy[$g.Name] = @($g.Group) }
  @{
    Titles = $Data.Titles; Repos = $repos; Gaps = $gaps; Unknown = $unknown; ByCheck = $byCheck; UnknownBy = $unknownBy
    ToReview = @($Data.Titles.Keys | Where-Object { $byCheck[$_].Count })
    # Only call a check good when at least one repository was inspected and none is unknown.
    Good = @($Data.Titles.Keys | Where-Object { $repos.Count -gt 0 -and -not $byCheck[$_].Count -and -not $unknownBy[$_].Count })
  }
}

function Get-Summary($Visible) {
  $alerts = if ($Visible.Titles.Contains("OpenAlerts")) { "   $($Visible.ByCheck['OpenAlerts'].Count) with open alerts" }
  $checksLeft = @($Visible.ToReview | Where-Object { $_ -ne "OpenAlerts" }).Count
  $plural = { param($n, $word) if ($n -eq 1) { "1 $word" } else { "$n ${word}s" } }
  (& $plural $Visible.Repos.Count "repo") + $alerts + "   " + (& $plural $checksLeft "check") + " to review"
}

# Breaks "a, b, c" in lines
function Split-Line([string]$Text, [int]$Width) {
  $line = ""
  foreach ($word in $Text -split ' ') {
    if ($line -and $line.Length + $word.Length + 1 -gt $Width) { $line; $line = "  $word" }
    elseif ($line) { $line += " $word" }
    else { $line = $word }
  }
  if ($line) { $line }
}

# ---------- Full list ----------

function Write-Report($Visible) {
  $names = { param($items) "  " + ((@($items) | ForEach-Object { $_.Name }) -join ", ") }
  $write = { param($id)
    $title = $Visible.Titles[$id]
    $skipped = $Visible.UnknownBy[$id].Count
    $note = if ($skipped) { ", $skipped not verified" }
    Write-Host ("`n{0} ({1}{2})" -f $title.Title, $Visible.ByCheck[$id].Count, $note) -ForegroundColor $(if ($id -eq "OpenAlerts") { "Red" } else { "Yellow" })
    foreach ($f in $Visible.ByCheck[$id]) {
      Write-Host "  $($f.Url)"
      if ($f.Detail) { Write-Host "    $($f.Detail)" -ForegroundColor DarkGray }
    }
  }
  $group = ""
  foreach ($id in $Visible.ToReview) {
    if ($id -eq "OpenAlerts") { continue }
    $current = $Visible.Titles[$id].Group
    if ($current -ne $group) { $group = $current; Write-Host "`n== $group ==" -ForegroundColor Cyan }
    & $write $id
  }
  if ($Visible.Unknown.Count) {
    Write-Host "`n== Not verified ==" -ForegroundColor Cyan
    foreach ($id in $Visible.Titles.Keys) {
      foreach ($g in ($Visible.UnknownBy[$id] | Group-Object Why | Sort-Object Name)) {
        Write-Host ("`n{0} ({1}): {2}" -f $Visible.Titles[$id].Label, $g.Count, $g.Name) -ForegroundColor DarkGray
        Write-Host (& $names $g.Group) -ForegroundColor DarkGray
      }
    }
  }
  if ($Visible.Good.Count) {
    Write-Host ("`nAll good: " + (($Visible.Good | ForEach-Object { $Visible.Titles[$_].Label }) -join ", ")) -ForegroundColor Green
  }
  # Last, so it is what stays on the screen
  if ("OpenAlerts" -in $Visible.ToReview) { & $write "OpenAlerts" }
  Write-Host ("`n" + (Get-Summary $Visible)) -ForegroundColor Cyan
}

# ---------- Results screen ----------

function Switch-Ignored([string]$Name) {
  $Settings.IgnoreRepos = @(
    if ($Name -in $Settings.IgnoreRepos) { $Settings.IgnoreRepos | Where-Object { $_ -ne $Name } }
    else { $Settings.IgnoreRepos; $Name }
  )
  Save-Settings
}

function Open-Page([string]$Url, $View) {
  try { Start-Process $Url -ErrorAction Stop; $View.Opened[$Url] = $true; "Opened $Url" }
  catch { "Could not open the browser: $Url" }
}

# One check, one repository, what was not verified, or the ignored repositories
function Show-Detail($Data, $View, [string]$Kind, [string]$Key) {
  $state = @{ Pos = 0; Top = 0 }
  $message = ""
  while ($true) {
    $visible = Select-Visible $Data $View.Public
    $keys = "ctrl+click a link, or enter = open", "I = ignore this repo", "esc = back"
    switch ($Kind) {
      "check"   { $items = $visible.ByCheck[$Key]; $title = $visible.Titles[$Key].Title }
      "repo"    { $items = @($visible.Gaps | Where-Object { $_.Repo -eq $Key }); $title = $Key }
      "unknown" { $items = $visible.Unknown; $title = "Not verified" }
      "ignored" {
        $items = @($Settings.IgnoreRepos | Sort-Object | ForEach-Object { [pscustomobject]@{ Repo = $_; Name = $_; Url = "https://github.com/$_" } })
        $title = "Ignored repositories"; $keys = "I = stop ignoring", "ctrl+click a link, or enter = open", "esc = back"
      }
    }
    $items = @($items)
    if (-not $items.Count) { return }
    $pad = ($items | ForEach-Object { $_.Name.Length } | Measure-Object -Maximum).Maximum
    $linkPad = ($items | ForEach-Object { $_.Url.Length } | Measure-Object -Maximum).Maximum
    $rows = @(foreach ($f in $items) {
      $text = switch ($Kind) {
        "repo"    { $visible.Titles[$f.Id].Title }
        "unknown" { $f.Name.PadRight($pad) + "  " + $visible.Titles[$f.Id].Label }
        default   { $f.Url }
      }
      $note = @(
        if ($Kind -eq "check" -and $f.Private) { "private" }
        if ($f.Detail) { $f.Detail }
        if ($f.Why) { $f.Why }
        if ($View.Opened[$f.Url] -and $Kind -ne "ignored") { "opened" }
      ) -join "   "
      if ($Kind -in "repo", "unknown") {
        @{ Text = $text; Note = $note; Item = $f }
        @{ Text = "  $($f.Url)"; Url = $f.Url; Color = "DarkCyan"; Fixed = $true }
      } else {
        if ($note) { $note = " " * ($linkPad - $text.Length) + $note }
        @{ Text = $text; Url = $f.Url; Note = $note; Item = $f }
      }
    })
    $header = @(
      @{ Text = "$title ($($items.Count))"; Color = "Yellow" }
      Format-Keys $keys
      @{ Text = $message; Color = "Green" }
    )
    $pressed = Read-List $header $rows $state
    $selected = $rows[$state.Pos].Item
    $message = ""
    if ($pressed -in "Escape", "Backspace", "LeftArrow", "Q") { return }
    elseif ($pressed -in "Enter", "RightArrow") { $message = Open-Page $selected.Url $View }
    elseif ($pressed -eq "I") {
      Switch-Ignored $selected.Repo
      $message = if ($Kind -eq "ignored") { "$($selected.Name) is back" } else { "$($selected.Name) is now ignored" }
      if ($Kind -eq "repo") { return }
    }
  }
}

# Returns "quit", "update" or "menu"
function Show-Results($Data, $View) {
  while ($true) {
    $visible = Select-Visible $Data $View.Public
    $width = [Math]::Max([Console]::WindowWidth - 4, 20)
    $rows = @(
      if ($View.ByRepo) {
        $groups = @($visible.Gaps | Group-Object Repo | Sort-Object @{ Expression = "Count"; Descending = $true }, Name)
        $pad = ($groups | ForEach-Object { $_.Group[0].Name.Length } | Measure-Object -Maximum).Maximum
        foreach ($g in $groups) {
          $alerts = @($g.Group | Where-Object { $_.Id -eq "OpenAlerts" }).Count
          $note = @(if ($g.Group[0].Private) { "private" }; if ($alerts) { "open alerts" }) -join "   "
          @{ Text = $g.Group[0].Name.PadRight($pad) + "$($g.Count)".PadLeft(5); Note = $note
             Color = $(if ($alerts) { "Red" } else { "Yellow" }); Item = @{ Kind = "repo"; Key = $g.Name } }
        }
      } else {
        $pad = ($visible.ToReview | ForEach-Object { $visible.Titles[$_].Title.Length } | Measure-Object -Maximum).Maximum
        # Alerts first, then the groups and checks with more repositories
        $groups = $visible.ToReview | Group-Object { $visible.Titles[$_].Group } | Sort-Object `
          @{ Expression = { $_.Name -ne "Alerts" } },
          @{ Expression = { ($_.Group | ForEach-Object { $visible.ByCheck[$_].Count } | Measure-Object -Maximum).Maximum }; Descending = $true }, Name
        foreach ($g in $groups) {
          @{ Text = $g.Name; Color = "Cyan"; Fixed = $true }
          foreach ($id in ($g.Group | Sort-Object @{ Expression = { $visible.ByCheck[$_].Count }; Descending = $true }, { $_ })) {
            $skipped = $visible.UnknownBy[$id].Count
            @{ Text = "  " + $visible.Titles[$id].Title.PadRight($pad) + "$($visible.ByCheck[$id].Count)".PadLeft(5)
               Color = $(if ($id -eq "OpenAlerts") { "Red" } else { "Yellow" })
               Note = $(if ($skipped) { "$skipped not verified" }); Item = @{ Kind = "check"; Key = $id } }
          }
        }
      }
      if (-not $visible.Repos.Count) { @{ Text = "No repositories match the current filters."; Color = "Yellow"; Fixed = $true } }
      elseif (-not $visible.Gaps.Count) { @{ Text = "Nothing to review."; Color = "Green"; Fixed = $true } }
      @{ Fixed = $true }
      if ($visible.Good.Count -and -not $View.ByRepo) {
        $good = "All good: " + (($visible.Good | ForEach-Object { $visible.Titles[$_].Label }) -join ", ")
        foreach ($l in (Split-Line $good $width)) { @{ Text = $l; Color = "Green"; Fixed = $true } }
      }
      if ($visible.Unknown.Count) { @{ Text = "Not verified ($($visible.Unknown.Count))"; Color = "DarkGray"; Item = @{ Kind = "unknown" } } }
      if ($Settings.IgnoreRepos.Count) { @{ Text = "Ignored repositories ($($Settings.IgnoreRepos.Count))"; Color = "DarkGray"; Item = @{ Kind = "ignored" } } }
    )
    $keys = @(
      "enter = open"
      if ($View.ByRepo) { "R = by check" } else { "R = by repo" }
      if ($View.Public) { "P = saved filters" } else { "P = public only" }
      "U = update"
      if ($View.CanMenu) { "M = menu" }
      "esc = quit"
    )
    $header = @(
      @{ Text = (Get-Summary $visible) + $(if ($View.Public) { "   (public only)" }); Color = "White" }
      Format-Keys $keys
      @{}
    )
    $pressed = Read-List $header $rows $View.Main
    if ($pressed -in "Escape", "Q") { return "quit" }
    elseif ($pressed -eq "U") { return "update" }
    elseif ($pressed -eq "M" -and $View.CanMenu) { return "menu" }
    elseif ($pressed -eq "R") { $View.ByRepo = -not $View.ByRepo; $View.Main = @{ Pos = 0; Top = 0 } }
    elseif ($pressed -eq "P") { $View.Public = -not $View.Public; $View.Main = @{ Pos = 0; Top = 0 }; return "update" }
    elseif ($pressed -in "Enter", "RightArrow") {
      $item = $rows[$View.Main.Pos].Item
      if ($item) { Show-Detail $Data $View $item.Kind $item.Key }
    }
  }
}

# ---------- Settings ----------

$folder = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$configPath = Join-Path $folder "repo-audit.json"

function Read-Settings {
  $settings = @{ Checks = @{}; IgnoreRepos = @(); Filters = (Get-FilterDefaults); ExpectedDefaultBranch = "main" }
  foreach ($c in $Checks) { $settings.Checks[$c.Id] = $c.Default }
  if (Test-Path -LiteralPath $configPath) {
    try { $saved = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json }
    catch { Stop-Audit "Invalid JSON in $configPath" }
    foreach ($p in $saved.PSObject.Properties) {
      if ($p.Name -eq "IgnoreRepos") { $settings.IgnoreRepos = @($p.Value | Where-Object { $_ }); continue }
      if ($p.Name -eq "Filters") {
        foreach ($key in $FilterLabels.Keys) {
          $property = $p.Value.PSObject.Properties[$key]
          if ($null -ne $property) {
            if ($property.Value -isnot [bool]) { Stop-Audit "repo-audit.json: Filters.$key must be true or false" }
            $settings.Filters[$key] = $property.Value
          }
        }
        continue
      }
      if ($p.Name -eq "ExpectedDefaultBranch") {
        if (-not (Test-BranchName $p.Value)) { Stop-Audit "repo-audit.json: invalid ExpectedDefaultBranch" }
        $settings.ExpectedDefaultBranch = $p.Value
        continue
      }
      if ($p.Name -notin $Checks.Id) { Write-Warning "Unknown check in repo-audit.json: $($p.Name)"; continue }
      if ($p.Value -notin "on", "off", "ignore") { Stop-Audit "repo-audit.json: $($p.Name) must be on, off or ignore" }
      $check = $Checks | Where-Object { $_.Id -eq $p.Name } | Select-Object -First 1
      $settings.Checks[$p.Name] = if (($check.OnOnly -or $check.IsCount) -and $p.Value -eq "off") { "ignore" } else { "$($p.Value)".ToLower() }
    }
  }
  $settings
}

function Save-Settings {
  $save = [ordered]@{}
  foreach ($c in $Checks) { $save[$c.Id] = $Settings.Checks[$c.Id] }
  $save["IgnoreRepos"] = @($Settings.IgnoreRepos)
  $save["Filters"] = $Settings.Filters
  $save["ExpectedDefaultBranch"] = $Settings.ExpectedDefaultBranch
  $save | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $configPath -Encoding UTF8
}

# ---------- Start ----------

# PowerShell accepts shortened options, and -U looks like "update"
if ($Uninstall -and "$($MyInvocation.Line) $([Environment]::GetCommandLineArgs())" -notmatch '-Uninstall\b') {
  Stop-Audit "To remove repo-audit, type -Uninstall in full. To update the results, press U in the results screen."
}
if ($Install -or $Uninstall) { Invoke-Setup $Uninstall; return }

if ($PublicOnly -and $PrivateOnly) { Stop-Audit "Choose either -PublicOnly or -PrivateOnly, not both." }
$Only = Split-List $Only
$Skip = Split-List $Skip
$Repo = Split-List $Repo
Confirm-CheckId ($Only + $Skip)
$hasConfig = Test-Path -LiteralPath $configPath
$Settings = Read-Settings
$interactive = Test-Interactive

if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
  Stop-Audit "GitHub CLI (gh) not found. Install it from https://cli.github.com"
}
$token = gh auth token --hostname github.com 2>$null
if (-not $token) { Stop-Audit "Not logged in to GitHub. Run: gh auth login" }

if ($Menu -and -not $interactive) { Stop-Audit "The menu needs an interactive terminal. Use -Only or -Skip instead." }
$filtered = $Only.Count -or $Skip.Count
$askFirst = $Menu -or ($interactive -and -not $hasConfig -and -not $filtered)

# The token stays in memory and is only sent to api.github.com
Add-Type -AssemblyName System.Net.Http
if ($PSVersionTable.PSVersion.Major -lt 6) {
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  [Net.ServicePointManager]::DefaultConnectionLimit = [Math]::Max([Net.ServicePointManager]::DefaultConnectionLimit, $Threads)
}
$Http = New-Object System.Net.Http.HttpClient
$Http.BaseAddress = [Uri]"https://api.github.com/"
$Http.Timeout = [TimeSpan]::FromSeconds(30)
$Http.DefaultRequestHeaders.Authorization = New-Object System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", $token)
$Http.DefaultRequestHeaders.Add("User-Agent", "github-repo-audit")
$Http.DefaultRequestHeaders.Add("Accept", "application/vnd.github+json")
$Http.DefaultRequestHeaders.Add("X-GitHub-Api-Version", "2022-11-28")

try {
  $view = @{ ByRepo = $false; Public = [bool]$PublicOnly; Main = @{ Pos = 0; Top = 0 }; Opened = @{}; CanMenu = -not $filtered }
  $data = $null
  while ($true) {
    if ($askFirst) {
      $chosen = Use-Screen { Show-Menu $Settings }
      if ($chosen) {
        $Settings.Checks = $chosen.Checks
        $Settings.Filters = $chosen.Filters
        $Settings.ExpectedDefaultBranch = $chosen.ExpectedDefaultBranch
        Save-Settings
        $view.Public = [bool]$PublicOnly
        $data = $null
      }
      elseif (-not $data) { Write-Host "Cancelled."; return }
      $askFirst = $false
    }
    if (-not $data) {
      $wanted = $Settings.Checks.Clone()
      foreach ($c in $Checks) {
        if ($Only.Count) {
          if ($c.Id -notin $Only) { $wanted[$c.Id] = "ignore" }
          elseif ($wanted[$c.Id] -eq "ignore") { $wanted[$c.Id] = "on" }
        }
        if ($c.Id -in $Skip) { $wanted[$c.Id] = "ignore" }
      }
      if (-not @($wanted.Values | Where-Object { $_ -ne "ignore" }).Count) { Stop-Audit "Nothing selected. Use -Menu to choose what to check." }
      $effective = Get-EffectiveFilters $Settings.Filters $view.Public ([bool]$Repo.Count)
      $data = Read-Audit $wanted $effective
    }
    if ($List -or -not $interactive) { Write-Report (Select-Visible $data $view.Public); return }

    $next = Use-Screen { Show-Results $data $view }
    if ($next -eq "quit") { Write-Host (Get-Summary (Select-Visible $data $view.Public)) -ForegroundColor Cyan; return }
    if ($next -eq "update") { $data = $null }
    if ($next -eq "menu") { $askFirst = $true }
  }
} finally {
  $Http.Dispose()
}
