# Date range presets

- **Module:** `date_presets.lua` (`list`, `resolve`, `is_preset`)
- **Config:** `opts.date_presets.enabled` (default `true`), `opts.date_presets.builtins` (default: `today`, `yesterday`, `last_week`, `last_month`, `last_quarter`, `last_year`, `this_week`, `this_month`, `this_quarter`, `this_year`), `opts.date_presets.custom` (default `{}`)
- **User guide:** [configurations/USER-DEFINED-DATE-PRESETS.md](../configurations/USER-DEFINED-DATE-PRESETS.md)

Named shortcuts for date ranges. Built-ins are implemented as pure functions
returning `(start_date, end_date)`; custom presets are user-supplied
functions in `opts.date_presets.custom` and are validated at resolve time —
a non-function, a non-string return, or a malformed date string returns a
clear error rather than propagating a bad value.

Where preset names resolve:

| Call site | Resolves presets? |
|---|---|
| Dashboard `T` prompt (`actions.prompt_custom_time_range`) | yes, through `analytics.parse_time_range` |
| `chart.lua`, arg 3 without an end date | yes, through `analytics.parse_time_range` |
| `show.lua`, arg 3 | yes, through `date_presets.resolve` (sets both ends) |
| `diff.lua` | no — `parse_period` accepts `YYYY-MM`/`YYYY` only |

A name that is none of these is rejected with an error. The `diff` period
slots complete only `YYYY-MM` and `YYYY`.

`M.list()`/`M.resolve()` fall back to `config/DEFAULTS.lua` when
`config.init()` has not run yet, the way `config.get_retention()` and
`config.get_notification_level()` do; treating "not initialised" as
"disabled" would make completion silently empty in exactly the situation
where a user is still setting the plugin up.
