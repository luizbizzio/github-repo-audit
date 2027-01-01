# Standalone offline tests; no GitHub credentials or Pester required.
$ErrorActionPreference = 'Stop'
$sourcePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'repo-audit.ps1'
$tokens = $null
$parseErrors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($sourcePath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }

# Load the functions and check definitions without running the interactive entry point.
$source = Get-Content -LiteralPath $sourcePath -Raw
$prefix = ($source -split '(?m)^# ---------- Start ----------\s*$', 2)[0]
. ([scriptblock]::Create($prefix))

function Assert-Equal($Actual, $Expected, [string]$Case) {
  if ($Actual -cne $Expected) { throw "${Case}: expected '$Expected', got '$Actual'" }
}

$filters = Get-FilterDefaults
$sample = [pscustomobject]@{ isPrivate = $true; isArchived = $false; isFork = $false }
Assert-Equal (Test-RepositoryFilter $sample $filters) $true 'private source included by default'
$filters.Private = $false
Assert-Equal (Test-RepositoryFilter $sample $filters) $false 'private excluded'
$sample.isPrivate = $false
$sample.isFork = $true
Assert-Equal (Test-RepositoryFilter $sample $filters) $false 'fork excluded'
$filters.Forked = $true
Assert-Equal (Test-RepositoryFilter $sample $filters) $true 'fork enabled'
$sample.isArchived = $true
Assert-Equal (Test-RepositoryFilter $sample $filters) $false 'archive excluded'
Assert-Equal (Test-RepositoryFilter $sample (Get-EffectiveFilters $filters $false $true)) $true 'explicit repo'
Assert-Equal (Test-BranchName 'release/stable') $true 'valid branch'
Assert-Equal (Test-BranchName 'bad..branch') $false 'invalid branch'

$configPath = Join-Path ([System.IO.Path]::GetTempPath()) ("repo-audit-test-" + [guid]::NewGuid() + ".json")
try {
  '{"README":"off","IgnoreRepos":["example/repo"]}' | Set-Content -LiteralPath $configPath
  $Settings = Read-Settings
  Assert-Equal $Settings.Checks.README 'off' 'old check preserved'
  Assert-Equal $Settings.IgnoreRepos[0] 'example/repo' 'ignored repo preserved'
  Assert-Equal $Settings.ExpectedDefaultBranch 'main' 'new default branch'
  $Settings.ExpectedDefaultBranch = 'develop'
  $Settings.Filters.Private = $false
  Save-Settings
  $Settings = Read-Settings
  Assert-Equal $Settings.ExpectedDefaultBranch 'develop' 'saved branch'
  Assert-Equal $Settings.Filters.Private $false 'saved filter'

  $repository = [pscustomobject]@{
    name = 'example'; defaultBranchRef = @{ name = 'main' }
    hasIssuesEnabled = $true; hasDiscussionsEnabled = $true; hasPullRequestsEnabled = $true
    root = @{ entries = @(@{ name = 'CITATION.cff'; type = 'blob' }) }
    Files = @(); issueForms = $null; discussionForms = $null
  }
  $check = $Checks | Where-Object { $_.Id -eq 'DefaultBranch' }
  Assert-Equal (& $check.Test $repository $null).Value $false 'different branch'
  $repository.defaultBranchRef.name = 'develop'
  Assert-Equal (& $check.Test $repository $null).Value $true 'matching branch'
  $check = $Checks | Where-Object { $_.Id -eq 'Citation' }
  Assert-Equal (& $check.Test $repository $null) $true 'citation present'

  $script:SharedTemplates = $null
  $script:SharedTemplatesUnknown = $false
  $repository.issueForms = @{ entries = @(@{ name = 'config.yml'; type = 'blob' }) }
  Assert-Equal (Read-Template $repository 'Issue') $false 'config is not a template'
  $repository.issueForms.entries += @{ name = 'bug.yml'; type = 'blob' }
  Assert-Equal (Read-Template $repository 'Issue') $true 'issue form'
  $repository.discussionForms = @{ entries = @(@{ name = 'general.yml'; type = 'blob' }) }
  Assert-Equal (Read-Template $repository 'Discussion') $true 'discussion form'
  $repository.hasDiscussionsEnabled = $false
  Assert-Equal (Read-Template $repository 'Discussion') 'not applicable: Discussions disabled' 'disabled discussion'
  $script:SharedTemplates = [pscustomobject]@{ defaultBranchRef = @{ name = 'main' }; Files = @('PULL_REQUEST_TEMPLATE.md') }
  Assert-Equal (Read-Template $repository 'PullRequest').Value $true 'inherited PR template'

  $setup = @{ Status = 200; Body = @{ state = 'configured'; languages = @('javascript-typescript', 'actions') } }
  $flows = @{ Failures = @(); Unknown = @(); WorkflowCount = 1 }
  $analyses = @(
    [pscustomobject]@{ category = '/language:javascript-typescript'; id = 2; created_at = '2026-12-27'; error = ''; warning = '' }
    [pscustomobject]@{ category = '/language:actions'; id = 3; created_at = '2026-12-27'; error = ''; warning = '' }
    [pscustomobject]@{ category = '/language:python'; id = 1; created_at = '2026-11-15'; error = 'No Python code found'; warning = '' }
  )
  $answer = @{ Status = 200; Body = $analyses }
  $health = Read-CodeQLHealth $repository $answer $setup $flows
  Assert-Equal $health.Value $false 'stale Python analysis'
  Assert-Equal ($health.Detail -match 'No Python code found') $true 'error detail'
  $answer.Body = @($analyses[0..1])
  Assert-Equal (Read-CodeQLHealth $repository $answer $setup $flows) $true 'healthy analyses'
  $answer.Body += [pscustomobject]@{ category = '/language:actions'; id = 1; created_at = '2026-11-01'; error = 'old failure' }
  Assert-Equal (Read-CodeQLHealth $repository $answer $setup $flows) $true 'old failure superseded'
  $answer.Truncated = $true
  Assert-Equal ((Read-CodeQLHealth $repository $answer $setup $flows) -is [string]) $true 'incomplete data unknown'
  Assert-Equal ((Read-CodeQLHealth $repository @{ Status = 403 } $setup $flows) -is [string]) $true 'no permission unknown'
  $flows.Failures += 'Lint: failure'
  Assert-Equal (Read-WorkflowHealth $flows).Value $false 'workflow failure'

  $summaryData = @{
    Repos = @(
      [pscustomobject]@{ nameWithOwner = 'example/one'; isPrivate = $false }
      [pscustomobject]@{ nameWithOwner = 'example/two'; isPrivate = $false }
    )
    Findings = @([pscustomobject]@{ Id = 'CodeQLHealth'; Repo = 'example/two'; Name = 'two'; Private = $false; Why = 'no access' })
    Titles = [ordered]@{ CodeQLHealth = @{ Label = 'CodeQL health' } }
  }
  Assert-Equal (Select-Visible $summaryData $false).Good.Count 0 'partially unverified is not all good'
  $summaryData.Findings = @()
  Assert-Equal (Select-Visible $summaryData $false).Good.Count 1 'all verified is good'
  $summaryData.Repos = @()
  Assert-Equal (Select-Visible $summaryData $false).Good.Count 0 'no repositories is not all good'

} finally {
  Remove-Item -LiteralPath $configPath -ErrorAction SilentlyContinue
}
'All offline tests passed.'
