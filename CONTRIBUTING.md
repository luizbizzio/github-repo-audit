# Contributing to GitHub Repo Audit

Everything is in [`repo-audit.ps1`](repo-audit.ps1). Check the [README](README.md) for the supported options.

## Before opening a pull request

- Run `.\tests\repo-audit.tests.ps1` in both Windows PowerShell 5.1 and PowerShell 7. The tests use offline fixtures and do not require a GitHub token. The script must work on both.
- Keep the script ASCII only. Windows PowerShell 5.1 misreads other characters in files without a BOM.
- Keep it read-only. It must never change a repository.
- Test the results screen in a small window too, and the full list with `-List`.

In the pull request, include the PowerShell versions you used and what you tested. Remove the names of private repositories from any output or screenshot.

## Adding a check

A check fits when it is on/off or present/missing, can be read from the GitHub API, and has a page where it can be fixed.

Add it to the `$Checks` table. The comment above the table explains each field. A check returns `$true` when the setting is on or the file is present, `$false` when it is off or missing, or a string explaining why it could not be verified. Use `New-CheckResult` when a check needs to return a value with additional diagnostic detail (for example, a CodeQL analysis error). The returned hashtable contains `Value`, `Detail`, and `Why`. Use `OnOnly` for checks that can be enabled or ignored, but cannot sensibly be required to fail. Never report a missing or failed check solely because GitHub did not give a definitive answer.

Add offline regression tests for new checks or changed behavior, including unavailable or incomplete API responses. Update the list of checks and relevant defaults in the README as well.
