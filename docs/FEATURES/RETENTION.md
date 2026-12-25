# Data retention (archive and prune)

- **Module:** `retention.lua` (`compact_metric`, `prune_metric`, `run_all`, `maybe_run_all`)
- **Usercmds:** `:GithubStats compact [dry-run]`
- **Config:** `opts.retention.enabled` (default `true`), `opts.retention.cutoff_days` (default `15`), `opts.retention.prune_days` (default `15`)

Bounds on-disk growth. For `clones`/`views`: once a calendar day falls
`cutoff_days` (minimum enforced `14`, matching GitHub's rolling 14-day
traffic window) in the past, its deduplicated `{count, uniques}` is folded
into a per-repo/metric `_archive.json` file, and the now-redundant raw fetch
files are deleted. For `referrers`/`paths`: what the snapshots say about when a
name was seen is written into the history below first, then files older than
`prune_days` are deleted, always keeping the newest.

The `14` floor is not a suggestion — `math.max(opts.cutoff_days or 15, 14)`
enforces it, so a configured `cutoff_days = 5` behaves like `14`. A day
cannot be considered final until it has aged out of GitHub's own rolling
window.

`maybe_run_all` gates itself to at most once per 24h independent of
`fetch_interval_hours`, driven opportunistically after a fetch rather than
by its own timer. `:GithubStats compact dry-run` reports would-be
archived/deleted counts and freed bytes without touching disk, which is the
fast way to see what a changed `cutoff_days`/`prune_days` would actually do.

## Corrupt or unreadable `_archive.json`

`_archive.json` is the only remaining copy of every already-archived day —
once archived, the raw fetch files behind those days are deleted. If it
cannot be read or decoded, or a raw fetch file in the same directory can't
be, `compact_metric` refuses to compact that repo/metric (no archiving, no
deletion) and returns an error instead of silently starting over from an
empty archive. The original bytes are preserved as `_archive.json.corrupt` (a later, different one as `.corrupt.2`, ...)
next to it. Compaction resumes on its own once the file is fixed or removed.

## Referrers and paths: `_referrers.json`, `_paths.json`

- **Module:** `popular_history.lua` (`read`, `fold`, `merge`, `new_names`)

GitHub reports the ten most popular referrers and paths as sums over the last 14 days,
without daily values. Two snapshots overlap, so their numbers must never be added; unique
visitors cannot be added at all. What is kept per repository, in `data/<repo>/`:

```json
{
  "schema": 1,
  "since": "2026-11-15",
  "seen": { "news.example": { "first": "2026-12-01", "last": "2026-12-09", "count": 40, "uniques": 21 } },
  "snapshots": { "1467": { "at": "2026-12-09T04:00:00Z", "items": [{ "name": "news.example", "count": 40, "uniques": 21 }] } }
}
```

- `seen`: first and last day in a snapshot, and the largest 14-day sums. A name outside the top 10 is not reported by GitHub: "last" is not the last visit.
- `snapshots`: the last whole snapshot of each fixed 14-day span. With daily collecting they are 14 days apart; after a gap two of them can overlap, `at` says so.
- `since`: the first snapshot there was. What it held is not new, only known from then on.

A name counts as **new** for 7 days after its first day, unless it was in the very first
snapshot. The dashboard and `:GithubStats referrers`/`paths` mark it; there is no message.

Every run takes in all snapshots, also those that stay for now, and merging does not depend
on their order. **Nothing is deleted** while the history file or one of the snapshots cannot
be read, or while the history could not be written; `:GithubStats compact` says why. A broken
history file is left as it is: repair or remove it.

The files lie beside the metric folders, where an older version of the plugin does not look:
it neither reads nor deletes them. It does delete old snapshots without taking them in, so
in **remote mode** the history begins once the workflow runs a `collect-*` tag that writes it
([Pinned code](REMOTE.md#pinned-code)). Until then a name that comes back after `prune_days`
looks new.
