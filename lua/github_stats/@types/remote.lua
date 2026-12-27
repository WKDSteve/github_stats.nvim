---@module 'github_stats.@types.remote'
---@meta

-- github_stats/remote/init.lua
---@alias GHStats.StorageMode "remote"|"local"

---"interrupted": the folder holds a data repository whose creation did not finish.
---@alias GHStats.StorageStatus "local"|"ready"|"interrupted"|"clone"|"unset"

---What `setup()` takes as `storage`: the mode alone, or a table.
---@class GHStats.StorageOptions
---@field mode? GHStats.StorageMode
---@field repo? string "owner/name" of the data repository
---@field dir? string Where it is cloned (default: `stdpath("data")/github_stats.nvim-vault`)
---@field pull_interval_minutes? integer How often a running editor pulls (default 60)
---@field sync_on_start? boolean|integer Pull on start: true every start, false never, minutes = only when the last sync is at least that old (default: `pull_interval_minutes`)

---The resolved storage of this session.
---@class GHStats.Storage
---@field mode GHStats.StorageMode
---@field repo string|nil
---@field dir string
---@field pull_interval_minutes integer
---@field sync_on_start integer|false Least age in minutes of the last sync before a start pulls (0: every start), false: never
---@field explicit_mode boolean The mode came from `setup()`
---@field deferred boolean The user chose "later" in the guide: it does not open by itself again

---What the state file keeps for this machine.
---@class GHStats.StorageState
---@field mode? GHStats.StorageMode
---@field repo? string
---@field dir? string
---@field deferred? boolean

-- github_stats/remote/proc.lua
---@class GHStats.Remote.ProcResult
---@field ok boolean exit code 0 and not killed
---@field code integer
---@field stdout string
---@field stderr string

---@class GHStats.Remote.ProcOpts
---@field cwd? string
---@field input? string standard input (a secret goes here, never on the command line)
---@field env? table<string, string>
---@field timeout_ms? integer default 120000

-- github_stats/remote/create.lua
---@class GHStats.Remote.ScaffoldOpts
---@field repo string "owner/name"
---@field seed_dir? string A local history to take over (its config.json, data/ and the rest)
---@field seed_data_dir? string The history files when they are not below `seed_dir` (a `data_dir` of its own): copied into `data/`
---@field plugin_ref? string Tag or branch of github_stats.nvim the workflow uses (default `remote.COLLECT_REF`)
---@field lib_ref? string Tag or branch of lib.nvim (default `remote.COLLECT_REF`)
---@field config? table Values over the defaults when a fresh config.json is written (what to track); a config.json taken over from `seed_dir` is left as it is

---@class GHStats.Remote.CreateOpts : GHStats.Remote.ScaffoldOpts
---@field dir string Where the clone lives on this machine (must not exist yet, or be empty)
