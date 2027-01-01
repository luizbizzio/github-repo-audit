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

Your choices are saved in `repo-audit.json`, next to the script. Press `M` in the results to change them. Existing 1.0 settings and ignored repositories are preserved.

The menu also lets you independently include or exclude public, private, active, archived, source and forked repositories. By default, public/private and active/source repositories are included; archived repositories and forks are excluded. At least one choice from each pair is needed.

Select **Expected default branch** and press Space (or press `E`) to edit the branch name. The default is `main`; repositories with another default branch are listed by the `DefaultBranch` check with the actual and expected names. Press `D` to restore defaults.

The menu and results screenshots reflect version 1.1.0; the detailed links screenshot is from the previous version.

## Results 📋

Open a check to see the link that fixes it in each repository:

<p align="center">
  <img src="assets/links.png" alt="Repositories of one check, each with its link" width="800"/>
</p>

| Key | What it does |
|---|---|
| `Enter` | Open a check and see the link for each repository. `Ctrl`+click a link, or press `Enter` on it, to open the page |
| `R` | Switch between by check and by repository |
| `P` | Show only public repositories, or restore the saved filters |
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
| `-PublicOnly` | Start with only public repositories (overrides the saved visibility filter) |
| `-PrivateOnly` | Audit only private repositories (overrides the saved visibility filter) |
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
| About | `Description` `Topics` `Website` `Template`* `DefaultBranch` |
| Files | `README` `License` `CodeOfConduct` `Contributing` `SecurityPolicy` `Funding` `Citation`* `IssueTemplates` `DiscussionTemplates`* `PullRequestTemplate` `Changelog`* `Gitignore`* `EditorConfig`* `DependabotConfig`* |
| Features | `Issues` `PullRequests`* `Discussions` `Sponsorships` `Wiki`† `Projects`† `HasActions`* |
| Releases | `Release` `ImmutableReleases` |
| Security | `CodeQL` `CodeQLHealth` `ActionsHealth` `PrivateReporting` `DependabotAlerts` `DependabotUpdates` `SecretScanning` `PushProtection` `BranchProtection` `ActionsReadOnly` `OpenAlerts` |

By default everything should be on, except * (ignored) and † (should be off).

The health checks can be enabled or ignored. Template checks consider supported local locations and inherited templates from a public account-level `.github` repository. A configuration file alone is not an issue template. Templates for disabled features are not applicable. File checks test presence, not the contents or schema of the file.

`-Repo` can explicitly select archived repositories or forks even when excluded by the saved menu; command-line filters still take precedence.

## Not verified ❔

When GitHub does not give an answer, the repository goes to **Not verified** instead of being reported as missing. Usual reasons:

- the feature is not available for that repository, such as CodeQL on private repositories without a paid plan
- you are not an admin of the repository

## Good to know 💡

- **Read-only:** it never changes a repository.
- **Your token:** it is read from `gh`, kept in memory and sent only to `api.github.com`.
- **CodeQL:** the existing check detects configuration; `CodeQLHealth` separately inspects the latest reported analyses per category on the default branch, warnings/errors, obsolete default-setup languages and recognizable CodeQL workflow failures. GitHub may not expose every diagnostic from its tools status page. Missing permission, incomplete data and pending runs can be shown as Not verified.
- **Actions health:** checks the most recent reported run on the default branch for each active workflow. This can add API requests for repositories with many workflows.
- **GitHub Enterprise Server** is not supported.

## Testing

Run the offline regression tests in either Windows PowerShell 5.1 or PowerShell 7:

```powershell
.\tests\repo-audit.tests.ps1
```

## License 📄

This project is licensed under the Apache License 2.0 - see the [LICENSE](LICENSE) file for details.
