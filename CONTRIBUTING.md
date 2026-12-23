# Contributing to GitHub Repo Audit

Everything is in [`repo-audit.ps1`](repo-audit.ps1). Check the [README](README.md) for the supported options.

## Before opening a pull request

- Test on both Windows PowerShell 5.1 and PowerShell 7. The script has to work on both.
- Keep the script ASCII only. Windows PowerShell 5.1 misreads other characters in files without a BOM.
- Keep it read-only. It must never change a repository.
- Test the results screen in a small window too, and the full list with `-List`.

In the pull request, include the PowerShell versions you used and what you tested. Remove the names of private repositories from any output or screenshot.

## Adding a check

A check fits when it is on/off or present/missing, can be read from the GitHub API, and has a page where it can be fixed.

Add it to the `$Checks` table. The comment above the table explains each field. A check returns `$true`, `$false`, or a text saying why it could not be verified. Never report something as off when GitHub did not give an answer.

Update the list of checks in the README as well.
