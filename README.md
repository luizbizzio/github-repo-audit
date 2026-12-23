<h1 align="center">GitHub Repo Audit 🔎</h1>

<p align="center">See what's missing across all your GitHub repos, with a link to fix each one.</p>

<p align="center">
  <img src="assets/results.png" alt="GitHub Repo Audit results" width="1000"/>
</p>

You choose what every repository should have, and it shows the ones that are different.

- **All repos at once:** description, topics, community files, features, releases, security settings and open alerts
- **Straight to the fix:** every result has the link of the page where you change it
- **Your rules:** for example, Issues should be on, Wiki should be off, and ignore Topics
- **Read-only:** it never changes a repository

## Requirements 🧰

- Windows PowerShell 5.1 (already in Windows) or PowerShell 7+
- [GitHub CLI](https://cli.github.com), logged in with `gh auth login`

## Install or update 🚀

Run this in PowerShell:

```powershell
irm https://raw.githubusercontent.com/luizbizzio/github-repo-audit/main/install.ps1 | iex
```

Then, from any folder:

```powershell
repo-audit
```

It is installed only for your user: the script goes to `%LOCALAPPDATA%\Programs\github-repo-audit` and the command to `%USERPROFILE%\bin`, which is added to your PATH. Updating keeps your choices.

To remove it:

```powershell
repo-audit -Uninstall
```

You can also download [`repo-audit.ps1`](repo-audit.ps1) and run it without installing.

## Choose what to check 🎛️

The first run opens a menu:

<p align="center">
  <img src="assets/menu.png" alt="Menu to choose what to check" width="800"/>
</p>

| Mark | Meaning | The result shows repos where it is |
|---|---|---|
| `[✓]` | should be on or present | off or missing |
| `[X]` | should be off or absent | on or present |
| `[ ]` | ignore | not checked |

Your choice is saved in `repo-audit.json`, next to the script. Press `M` in the results to change it.

## Results 📋

Open a check to see the link that fixes it in each repository:

<p align="center">
  <img src="assets/links.png" alt="Repositories of one check, each with its link" width="800"/>
</p>

| Key | What it does |
|---|---|
| `Enter` | Open a check and see the link for each repository. `Ctrl`+click a link, or press `Enter` on it, to open the page |
| `R` | Switch between by check and by repository |
| `P` | Show only public repositories, or all |
| `I` | Ignore a repository (inside a check). Undo it in *Ignored repositories* |
| `U` | Read GitHub again, after you fix something |
| `M` | Change what is checked |
| `Esc` | Go back or quit |

## Options ⚙️

| Option | What it does |
|---|---|
| `-Repo my-app,my-site` | Check only these repositories |
| `-Only README,CodeQL` | Run only these checks |
| `-Skip Sponsorships` | Skip these checks |
| `-PublicOnly` | Start with only public repositories |
| `-List` | Print the full list with links instead of the screen |
| `-Menu` | Open the menu first |
| `-Owner my-org` | Check another user or organization |
| `-IncludeForks` | Include forks |
| `-IncludeArchived` | Include archived repositories |
| `-Threads 8` | Fewer simultaneous requests (default 32) |

Options can be shortened: `-m` (menu), `-l` (list), `-p` (public only), `-r` (repo), `-s` (skip) and `-t` (threads). `-Uninstall` has to be typed in full.

When the output is not an interactive terminal, the full list is printed automatically.

## Checks ✅

| Group | Ids |
|---|---|
| About | `Description` `Topics` `Website` `Template`* |
| Files | `README` `License` `CodeOfConduct` `Contributing` `SecurityPolicy` `Funding` |
| Features | `Issues` `PullRequests`* `Discussions` `Sponsorships` `Wiki`† `Projects`† |
| Releases | `Release` `ImmutableReleases` |
| Security | `CodeQL` `PrivateReporting` `DependabotAlerts` `DependabotUpdates` `SecretScanning` `PushProtection` `BranchProtection` `ActionsReadOnly` `OpenAlerts` |

By default everything should be on, except * (ignored) and † (should be off).

A new check is accepted when it is on/off or present/missing, can be read from the GitHub API, and has a page where it can be fixed.

## Not verified ❔

When GitHub does not give an answer, the repository goes to **Not verified** instead of being reported as missing. Usual reasons:

- the feature is not available for that repository, such as CodeQL on private repositories without a paid plan
- you are not an admin of the repository

## Good to know 💡

- **Read-only:** it never changes a repository.
- **Your token:** it is read from `gh`, kept in memory and sent only to `api.github.com`.
- **CodeQL:** counts as on with the default setup, or with a workflow file that has `codeql` in its name.
- **GitHub Enterprise Server** is not supported.

## License 📄

This project is licensed under the Apache License 2.0 - see the [LICENSE](LICENSE) file for details.
