# Fetching, background cycle, and auto-discovery

> In remote mode (the default, [REMOTE.md](REMOTE.md)) this machine never
> fetches: `fetch_all` and `fetch_repo` pull the data repository instead (every
> way in, the background cycle and the dashboard's refresh keys included), and
> `:GithubStats fetch` starts the data repository's workflow. The workflow runs
> exactly the fetch described here, through `scripts/github_stats.lua collect`.

## Traffic data fetching

- **Module:** `fetcher.lua` (`fetch_all`, `fetch_repo`, `should_fetch`), `api.lua`
- **Usercmds:** `:GithubStats fetch [force]`
- **Config:** `opts.fetch_interval_hours` (default `24`), `opts.max_parallel_fetches` (default `4`), `opts.api_timeout_ms` (default `15000`: timeout of one GitHub API request, in ms), `opts.progress_style` (default `"auto"`), `opts.notify_fetch` (default `true`)

Fetches clones, views, referrers, and paths (4 GitHub API calls per repo,
run in parallel) for every configured repository. At most
`max_parallel_fetches` repositories are in flight at once (each one is four
`curl` processes); the rest wait in a queue and start as slots free up.
Starting a process is synchronous and costs roughly 10-15 ms on Windows,
much more where AV/EDR scans every spawn, so an uncapped fan-out over dozens
of repositories (for example via `watch_users`) blocked the UI for the whole
burst. A repository whose fetch fails to start (`curl` could not be spawned)
is recorded as that repository's error and the queue moves on, so the fetch
still completes. The dashboard's single-repository refresh is not queued. Without `force`, a fetch
is skipped if the last one ran within `fetch_interval_hours`; `force`
bypasses that check. `:GithubStats fetch` without `force` asks whether to
fetch anyway; `notify_fetch` decides whether a skipped call of
`fetcher.manual_fetch(false)` says so ("Fetch interval not elapsed") or stays
quiet.
Inside the interval, a repository **without any stored data** (just added to `repos`, or newly
found through `watch_users`) is still fetched at once, with one info line naming it ("Fetching 1 new
repository: owner/name"; shown in a background cycle too). Everything else keeps waiting for its
interval, and such a partial fetch leaves `last_fetch.json` alone, so it never pushes the regular
full fetch out.
A repository whose fetch had an error while others arrived is tried again **before** the interval is over, on its
own: after about one hour, then after two, four and eight more (55 minutes, doubled per failure, never more than the
interval). The ones that arrived are not fetched again for it. A repository that always fails (deleted, no push
access) thus costs four extra attempts on its first day and afterwards only its place in the regular fetch, also when
it never got any data; a success, also one of the dashboard's `f`, clears it. `last_fetch.json` holds the failures
(`failed`: start of the last attempt and number of failures per repository), so all open Neovims and the CLI share
them: an attempt is noted before it starts, and a second instance does not repeat it.
A fetch in which nothing at all arrived does not count as the last one when the reason may be an outage: no network, a
timeout, a rate limit, a 5xx, also a missing or rejected token (401). The next cycle tries everything again, so data flows
as soon as the network or the token is back. When GitHub answered clearly for **every** repository (404, 403 without a rate
limit, 410, 451, or a redirect because it was renamed), each counts as failed on its own and waits as described above. One
doubtful error among them makes the whole fetch an outage.
`fetcher.last_fetch_summary` records per-repo/metric
errors, surfaced by `:GithubStats debug`. Manual fetches report live
progress through [`lib.nvim.progress`](https://github.com/WKDSteve/lib.nvim)
(`progress_style`) — the
silent background cycle deliberately never uses it.

## Silent background fetch cycle

- **Module:** `background.lua` (`start`, `stop`)
- **Autocmds:** `VimEnter` in `bindings/autocmds.lua` starts it after a deferred first cycle
- **Config:** `opts.background.enabled` (default `true`), `opts.background.initial_delay_ms` (default `1000`)

Runs for the entire Neovim session rather than fetching only once at
`VimEnter`: a `vim.uv` timer periodically checks whether a fetch is due
(polling at `min(60, fetch_interval_hours * 60)` minutes — this only governs
how promptly a long session notices a due fetch, not the interval itself)
and, if `watch_users` is set, re-discovers repositories first. Success is
silent; real errors still notify, subject to `notification_level`.
`background = { enabled = false }` disables this entirely, leaving only
manual `:GithubStats fetch`.

The full walkthrough of the cycle — both guards, both intervals, and where
the silence actually lives — is in
[background-fetching.md](../background-fetching.md).

## Auto-discovery via `watch_users`

- **Module:** `repo_discovery.lua` (`discover`) over `api.lua`'s `list_user_repos`, merged into `config.get_repos()`
- **Config:** `opts.watch_users` (default `{}`), `opts.watch_exclude` (unset), `opts.watch_forks` (unset: `true`), `opts.max_user_repo_pages` (default `30`)

Lists every public repository of each configured GitHub username
(`api.list_user_repos`) and merges the result into the tracked repo list
alongside the explicit `repos` list (explicit entries first, deduplicated).
Re-resolved on every background cycle, so a newly created repo under a
watched user starts appearing without editing config. Only an entry GitHub
marks `"private": false` counts as found. `watch_exclude` and
`watch_forks = false` narrow what was found (`watch_filter.lua`) and never touch
`repos`. A repo without push
access never populates traffic data — GitHub's traffic API requires
it — and its failed fetch is reported like any other.

Listing pages at 100 repositories each, following at most
`max_user_repo_pages` pages. Past that cap later repositories are **silently
not tracked**, which is why the cap is a configuration key rather than a
constant.

## What the collector learns about the repositories: `data/repos.json`

- **Module:** `repo_manifest.lua` (`record`, `check_explicit`, `watched`, `previous_names`, `is_public`)
- **Written by:** whoever collects: the workflow (`collect`), or the background cycle in local mode

```json
{ "schema": 1, "repos": { "owner/name": { "id": 1, "public_at": 1766650000, "stars": 12, "archived": true, "previous": ["owner/old-name"] } } }
```

It lies in the history folder and travels with it, so a machine that only pulls knows

- **which repositories `watch_users` found.** Before this file existed, remote mode
  collected them but showed only the ones in `repos`.
- **which name a renamed repository had.** The same `id` under another name is a
  rename: the history below the old name is read along with the new one's. The old
  folder is only read, never changed or deleted; retention folds its days into the
  new archive. A `repos` entry with the old name keeps failing (GitHub answers with a
  redirect) until you change it.
- **whether a repository is public.** `public_at` is when GitHub last said so. It
  counts for 72 hours, and only as long as no later check failed: an outage, a
  missing field, a repository that vanished from its owner's listing all mean "not
  known to be public".

`stars` is the star count at `public_at`: the same answer holds it, so it costs no request.
Only the current number, no history and nobody's name; missing means unknown, not 0.

When a renamed repository turns private, or is missing from a whole listing, its entry goes
together with the old name. The files stay, but the time before the rename is no longer read
along, not even when the repository is public again later.

A repository GitHub calls private is never named in it, and one that becomes private is
taken out. A repository in `repos` that is in no listing costs one request a day for
this. A broken file is copied to `repos.json.corrupt` before a new one is written; one
of a newer plugin is left alone. An older plugin ignores the file.
