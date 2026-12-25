# Traffic export (`github-traffic/1`)

- **Module:** `traffic_export.lua` (`build`, `write`, `write_later`, `path`)
- **Usercmds:** `:GithubStats digest`
- **Schema:** [`schemas/github-traffic/1`](../../schemas/github-traffic/1/github-traffic.schema.json), example: [`TESTS/golden/github-traffic-1`](../../TESTS/golden/github-traffic-1/github-traffic.json)

All **public** repositories in one file, for a program that shows the whole fleet:
`<digest_dir>/export/github-traffic.json`. The [digests](DIGEST.md) stay as they are; they are
per repository and hold private ones too, and their `root.json` names folders of this machine.
This is the part that can be shown elsewhere.

## Who is in it

Only a tracked repository GitHub called public within the last 72 hours, according to
[`data/repos.json`](FETCHING.md#what-the-collector-learns-about-the-repositories-datareposjson).
Every doubt means no: no entry, too old, the last check failed, the file is broken. Of the ones
left out there is the number (`excluded`), never a name.

The file is built from nothing at every write. A repository that turned private is gone with the
next write after the collector noticed. If the file cannot be replaced, it is **deleted**: an old
one could name a repository that is private by now. Everything in it can be built again.

In remote mode the workflow writes `data/repos.json`, once it runs a `collect-*` tag that knows
it ([Pinned code](REMOTE.md#pinned-code)). Until then no repository is confirmed and no export
appears; `:checkhealth github_stats` says so.

## Fields

| Field | Meaning |
|---|---|
| `schema`, `plugin`, `kind`, `form` | `github-traffic/1`, `github_stats.nvim`, `fleet`, `export` |
| `generated_at` | when it was built (UTC) |
| `valid_until` | past this time it is no longer proven that every repository in it is public |
| `capabilities` | what this version adds: `referrers_first_seen` |
| `excluded` | number of tracked repositories left out |
| `notes` | `clones: may_include_ci` (GitHub does not tell a build server from a person), `uniques: sum_of_days` (not distinct visitors) |
| `repos[]` | most views in 30 days first |
| `repos[].repo`, `archived`, `fork` | |
| `repos[].stars`, `stars_at` | star count and when GitHub said so; both `null` when unknown. The current number only |
| `repos[].fetched`, `span` | newest fetch, first and last day with data |
| `repos[].views`, `clones` | sums over the last 7, 30 and 90 complete days, `trend` in percent |
| `repos[].referrers`, `paths` | GitHub's top 10 of the newest snapshot; `first_seen` and `new` (7 days) for a referrer that came after the first snapshot |

## Rules for readers

- A missing or `null` value is unknown, never 0.
- Ignore fields you do not know; refuse a higher schema (`github-traffic/2`).
- Do not show the file past `valid_until`.
- Referrers, paths and titles are other people's text: cleaned of control, bidirectional and
  invisible characters, but still text, never markup.

## When it is written

After every digest write, at the start of every background cycle (also when nothing was fetched
or pulled: "public" runs out by time), after the collector asked about the repositories, and by
`:GithubStats digest`. Only when something changed, atomically. The headless `collect` writes it
only where it also writes `root.json`, so not with `--config-dir`, `--data-dir` or `--digest-dir`.
