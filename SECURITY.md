# Security Policy

## Supported versions

Security fixes are provided only for the latest version of this repository.

| Version | Supported |
| --- | --- |
| Latest `main` | Yes |
| Older commits or forks | No |

## Reporting a vulnerability

Please do **not** open a public issue for a security problem.

Use GitHub private vulnerability reporting for this repository if it is available. If it is not, contact the maintainer privately through GitHub before sharing details publicly.

Include:

- what the issue is and its potential impact
- your OS and PowerShell version
- the exact command that triggered it
- a minimal reproduction, if possible

Never include your GitHub token.

## What is in scope

- the GitHub token being written to a file, shown on the screen, or sent anywhere other than `api.github.com`
- a repository name, description or other GitHub data that makes the script run code or open an unexpected address
- the script changing a repository
- `-Install` or `-Uninstall` changing files or settings other than the ones listed in the README

## What is out of scope

- a check that gives a wrong result without a security impact: open a normal issue
- problems in GitHub, the GitHub CLI, PowerShell or Windows
- tokens already exposed on the computer before the script runs

## Disclosure

Please allow reasonable time for a fix before public disclosure.
