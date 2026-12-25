# Glossary

The words this repository uses, explained as far as they matter here. It is not
a manual: each entry says what the term means in github_stats.nvim and where to
read more. How to use the commands is in [commands.md](commands.md).

- [Traffic data](#traffic-data)
- [Where the history lives](#where-the-history-lives)
- [Collecting and showing](#collecting-and-showing)
- [Family plugins](#family-plugins)

## Traffic data

| Term | Meaning here | More |
| --- | --- | --- |
| **Traffic** | The four things GitHub reports per repository: clones, views, referrers and paths. | [architecture.md](architecture.md#api-endpoints) |
| **14-day window** | GitHub keeps traffic for fourteen days only. A day nobody collects is lost, which is why this plugin keeps a history. | [REMOTE.md](FEATURES/REMOTE.md) |
| **Count, uniques** | All events, and GitHub's unique figure per day. A total of uniques adds up the days; it is not the number of different visitors. | [DIGEST.md](FEATURES/DIGEST.md#digestowner_repojson) |
| **Referrers, paths** | Where visitors came from, and which pages they opened. The commands show the newest snapshot; when a name was first and last seen is kept. | [commands.md](commands.md#githubstats-referrers) |
| **Tracked repository** | A repository that is collected: listed in `repos`, or found as a public repository of a user in `watch_users` and not left out by `watch_exclude`/`watch_forks`. | [FETCHING.md](FEATURES/FETCHING.md#auto-discovery-via-watch_users) |
| **Token** | What GitHub asks for before it shows traffic. It needs access to the repository; on this machine it is read from `GITHUB_TOKEN` by default. | [PREPARATION.md](configurations/PREPARATION.md) |

## Where the history lives

| Term | Meaning here | More |
| --- | --- | --- |
| **Remote / local mode** | `storage`: in remote mode (default) a GitHub Actions workflow collects and each machine pulls; in local mode this Neovim fetches. | [REMOTE.md](FEATURES/REMOTE.md) |
| **Data repository** | The private repository that holds the history in remote mode, cloned on each machine. | [REMOTE.md](FEATURES/REMOTE.md#the-setup-guide) |
| **`GH_STATS_TOKEN`** | The secret of the data repository with the token the workflow uses. | [REMOTE.md](FEATURES/REMOTE.md#the-setup-guide) |
| **Collect pin** | The fixed tag (`collect-<date>`) of the plugin and lib.nvim that the workflow runs, not the newest `main`. | [REMOTE.md](FEATURES/REMOTE.md#pinned-code) |
| **Retention, archive** | Days older than the window are folded into `_archive.json` and their raw files deleted (`:GithubStats compact`). | [RETENTION.md](FEATURES/RETENTION.md) |
| **Digest** | A small read-only JSON file per repository, so that other programs can show the traffic without a token. | [DIGEST.md](FEATURES/DIGEST.md) |

## Collecting and showing

| Term | Meaning here | More |
| --- | --- | --- |
| **Background fetch** | The silent cycle of a running Neovim: it fetches when due in local mode and pulls in remote mode. | [background-fetching.md](background-fetching.md) |
| **Dashboard** | The full-buffer overview of all tracked repositories. | [dashboard.md](dashboard.md) |
| **Trend** | The last seven complete days compared with the seven before, whatever range is shown. | [dashboard.md](dashboard.md) |
| **Date preset** | A named range such as `last_month`; you can define your own. Not every command accepts them. | [USER-DEFINED-DATE-PRESETS.md](configurations/USER-DEFINED-DATE-PRESETS.md) |
| **Statusline component** | This week's view count of the repository you are in, as a string for a statusline. | [statusline.md](statusline.md) |

## Family plugins

| Term | Meaning here | More |
| --- | --- | --- |
| **lib.nvim** | Shared base of the plugins of this family: command layer, notifications, file writes, progress. | [lib.nvim](https://github.com/WKDSteve/lib.nvim) |
| **ui.nvim** | Required. It draws the note popups with command results (`ui.kit.note`), the dashboard's right-click menu (`ui.contextmenu`) and the plugin's questions. | [ui.nvim](https://github.com/WKDSteve/ui.nvim) |
| **testing.nvim** | Test runner of this family; runs the specs headless. | [testing.nvim](https://github.com/WKDSteve/testing.nvim) |
| **pdfport.nvim** | Optional. With it, `:GithubStats export` can write a PDF. | [EXPORT.md](FEATURES/EXPORT.md) |
