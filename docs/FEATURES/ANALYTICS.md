# Query engine, report views, charts, and diffs

## Query and analytics engine

- **Module:** `analytics.lua` (`query_metric`, `query_all_repos`, `get_top_referrers`, `get_top_paths`, `rollup_weekly`, `rollup_monthly`, `compute_highlights`, `parse_time_range`, `trend_over`, `count_days`, `get_history_span`)

Underlies `show`, `summary`, `chart`, `export`, and the dashboard. Two
correctness rules apply everywhere: only the latest fetch per calendar day
is used (`deduplicate_by_date`, so a repeated same-day fetch never
double-counts), and today's data is excluded from aggregation as
structurally incomplete (`exclude_today`). `compute_highlights` derives the
"most cloned/viewed repository", "best month", and "best single day" figures
used in export summaries.

## Detailed stats and summary views

- **Module:** `bindings/usrcmds/show.lua`, `bindings/usrcmds/summary.lua`, `bindings/usrcmds/referrers.lua`, `bindings/usrcmds/paths.lua`
- **Usercmds:** `:GithubStats show {repo} {metric} [start] [end]`, `:GithubStats summary {clones\|views}`, `:GithubStats referrers {repo} [limit]`, `:GithubStats paths {repo} [limit]`

Floating-window reports: `show` gives one repo/metric's total count,
uniques, and daily breakdown over an optional date range (defaulting to all
available data, end defaulting to today); `summary` aggregates one metric
across every configured repo over its full history; `referrers`/`paths`
list the top sources/pages from GitHub's latest traffic snapshot (GitHub
itself only retains 14 days of this data), default limit `10`.

## ASCII charts and sparklines

- **Module:** `visualization.lua` (`generate_sparkline`, `create_daily_sparkline`, `create_comparison_chart`)
- **Usercmds:** `:GithubStats chart {repo} {clones\|views\|both} [start\|range] [end]`

Renders a Unicode-block sparkline (`▁▂▃▄▅▆▇█`, 8 levels, normalized to the
data's own min/max) for a single metric, or two stacked sparklines
(count + uniques of **clones**) for `both`. Shows max/avg/min/total alongside the chart.
Without `vim.g.have_nerd_font` the ramp falls back to ASCII (`.,-=+*#@`),
resolved once per call so one row cannot mix the two sets.

Without a fourth argument the third is a *time range*, resolved by
`analytics.parse_time_range` (`30d`, `6m`, `since:YYYY-MM-DD`, a date preset
name, or a single date meaning "from that day on"). With a fourth argument
both are the start and end date and must be `YYYY-MM-DD`. Anything else is
rejected with an error.

## Period-over-period diff

- **Module:** `diff.lua`
- **Usercmds:** `:GithubStats diff {repo} {clones\|views} {period1} {period2}`

Compares two periods, each given as `YYYY-MM` (calendar month) or `YYYY`
(calendar year), reporting total count/uniques, days with data, per-day
averages, and percentage change. The percentages compare the totals, so for
periods of different length read the per-day averages; a zero-traffic
period1 reports `+∞` rather than dividing by zero.
