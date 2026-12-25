---@module 'github_stats.slice'
---@brief Long background work in short steps
---@description
--- Runs a job as a coroutine that gives the editor thread back whenever it has held it for `BUDGET_MS`. The code
--- of the job stays ordinary, straight-line code: it calls `checkpoint()` where stopping is safe, and outside a
--- job that call does nothing, so the same functions serve synchronous callers unchanged.
---
--- The break is a timer, not `vim.schedule`. Keys get their turn between two scheduled callbacks as well, but
--- inside a `vim.wait` a chain of them runs to its end without a turn for timers.
---
--- Jobs run one after another, never interleaved: two at once would share the thread for twice the budget and
--- write the same digest files.

local async = require("lib.nvim.async")

local M = {}

local uv = vim.uv or vim.loop

---How long a job may hold the editor thread before the next `checkpoint()` gives it back. A step can overrun this
---by what lies between two checkpoints (one file read and decoded), and a key can wait for two steps: 10 ms keep the
---longest wait near 40 ms (measured 2026-12-24 with typed keys, files not in the system's cache).
M.BUDGET_MS = 10

---The break between two steps.
M.PAUSE_MS = 1

---@internal
---@type { body: fun(), on_error: fun(err: any) }[]
local queue = {}
local busy = false
---The coroutine of the running job; `checkpoint()` must not yield any other one.
---@type thread?
local job = nil
local step_started = 0

---False in a callback that runs in the job's coroutine through a C call, where a yield raises: since Neovim 0.13 an
---autocommand the job triggers is one. LuaJIT only; PUC Lua 5.1 does not have it.
---@type (fun(): boolean)?
local isyieldable = rawget(coroutine, "isyieldable")

---Give the editor thread back now, whatever the budget says. Does nothing outside a job.
---@return nil
function M.pause()
  if not job or coroutine.running() ~= job or (isyieldable and not isyieldable()) then
    return
  end
  async.await(function(resume)
    vim.defer_fn(resume, M.PAUSE_MS)
  end)
  step_started = uv.hrtime()
end

---Give the editor thread back if this step used up its budget. Does nothing outside a job.
---
---Anything may have happened when it returns (a fetch wrote a file, the cache was dropped): call it only where
---the job does not rely on two reads belonging together.
---@return nil
function M.checkpoint()
  if job and coroutine.running() == job and (uv.hrtime() - step_started) / 1e6 >= M.BUDGET_MS then
    M.pause()
  end
end

---@internal
---Start the next job of the queue, if none is running.
---@return nil
local function start_next()
  if busy or #queue == 0 then
    return
  end
  busy = true
  local entry = table.remove(queue, 1)

  local function finish()
    job, busy = nil, false
    start_next()
  end

  async.run(
    function()
      job = coroutine.running()
      M.pause() -- the first step is not the caller's either
      entry.body()
    end,
    finish,
    {
      on_error = function(err)
        -- Free the queue first: a handler that raises must not block every later job.
        vim.schedule(finish)
        entry.on_error(err)
      end,
    }
  )
end

---Run `body` on later turns of the event loop, in steps of about `BUDGET_MS`, after the jobs already waiting.
---@param body fun()
---@param on_error fun(err: any) Called when `body` raised; the next job runs all the same
---@return nil
function M.run(body, on_error)
  queue[#queue + 1] = { body = body, on_error = on_error }
  start_next()
end

return M
