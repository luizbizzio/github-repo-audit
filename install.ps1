# Installs or updates repo-audit for the current user (Windows):
#   irm https://raw.githubusercontent.com/luizbizzio/github-repo-audit/main/install.ps1 | iex
& {
  $ErrorActionPreference = "Stop"
  $ProgressPreference = "SilentlyContinue"   # Downloads are much slower with it on 5.1
  if ($env:OS -ne "Windows_NT") { throw "This installer works only on Windows. On other systems, download repo-audit.ps1 and run it with pwsh." }

  $url = "https://raw.githubusercontent.com/luizbizzio/github-repo-audit/main/repo-audit.ps1"
  $folder = Join-Path ([IO.Path]::GetTempPath()) ("repo-audit-" + [Guid]::NewGuid().ToString("N"))
  $file = Join-Path $folder "repo-audit.ps1"
  [void](New-Item -ItemType Directory -Path $folder)
  try {
    Invoke-WebRequest -Uri $url -OutFile $file -UseBasicParsing
    # Makes the command work in this terminal too, without opening a new one
    $bin = Join-Path $env:USERPROFILE "bin"
    if ($bin -notin ($env:Path -split ';').TrimEnd('\')) { $env:Path = $env:Path.TrimEnd(';') + ";$bin" }
    powershell -NoProfile -ExecutionPolicy Bypass -File $file -Install
  } finally {
    Remove-Item -LiteralPath $folder -Recurse -Force
  }
  if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    Write-Host "It needs the GitHub CLI: winget install GitHub.cli, then gh auth login" -ForegroundColor Yellow
  }
}
