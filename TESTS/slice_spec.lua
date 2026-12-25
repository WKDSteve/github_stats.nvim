---@diagnostic disable: undefined-global

-- Specs for github_stats.slice -- long background work in short steps.

describe("slice", function()
  local slice

  before_each(function()
    package.loaded["github_stats.slice"] = nil
    slice = require("github_stats.slice")
  end)

  local function never(err)
    error("unexpected: " .. tostring(err))
  end

  ---@param done fun(): boolean
  local function wait_for(done)
    assert.is_true(vim.wait(3000, done, 1))
  end

  it("does nothing outside a job, also inside a foreign coroutine", function()
    slice.BUDGET_MS = 0
    slice.pause()
    slice.checkpoint()
    local co = coroutine.create(function()
      slice.pause()
      slice.checkpoint()
      return "through"
    end)
    assert.same({ true, "through" }, { coroutine.resume(co) })
  end)

  it("does not yield a foreign coroutine while a job is waiting", function()
    local finished = false
    slice.run(function()
      slice.pause()
      finished = true
    end, never)
    local co = coroutine.create(function()
      slice.pause()
      return "through"
    end)
    assert.same({ true, "through" }, { coroutine.resume(co) })
    wait_for(function()
      return finished
    end)
  end)

  -- An autocommand runs like this since Neovim 0.13. Before, it had a coroutine of its own; `gsub` calls its callback
  -- in the running one on every version.
  it("does nothing in a callback that a C function calls inside the job", function()
    slice.BUDGET_MS = 0
    local ok, err, finished
    slice.run(function()
      ok, err = pcall(string.gsub, "x", "x", function()
        slice.pause()
        slice.checkpoint()
      end)
      slice.pause()
      finished = true
    end, never)
    wait_for(function()
      return finished
    end)
    assert.is_true(ok, tostring(err))
  end)

  it("starts on a later turn, not inside the caller", function()
    local ran = false
    slice.run(function()
      ran = true
    end, never)
    assert.is_false(ran)
    wait_for(function()
      return ran
    end)
  end)

  it("keeps a step going within the budget and stops it after", function()
    local steps, stopped = 1, false
    local real = vim.defer_fn
    local finished = false
    slice.BUDGET_MS = 10000
    slice.run(function()
      vim.defer_fn = function(...)
        steps = steps + 1
        return real(...)
      end
      slice.checkpoint()
      assert.equals(1, steps)
      slice.BUDGET_MS = 5
      vim.uv.sleep(10)
      slice.checkpoint()
      stopped = steps == 2
      slice.BUDGET_MS = 10000
      slice.checkpoint()
      finished = steps == 2
    end, never)
    wait_for(function()
      return finished
    end)
    vim.defer_fn = real
    assert.is_true(stopped)
  end)

  it("gives timers a turn between two steps", function()
    local ticks, seen, finished = 0, {}, false
    local timer = assert(vim.uv.new_timer())
    timer:start(1, 1, function()
      ticks = ticks + 1
    end)
    slice.BUDGET_MS = 5
    slice.run(function()
      for _ = 1, 5 do
        vim.uv.sleep(20)
        slice.checkpoint()
        seen[#seen + 1] = ticks
      end
      finished = true
    end, never)
    wait_for(function()
      return finished
    end)
    timer:stop()
    timer:close()
    for i = 2, #seen do
      assert.is_true(seen[i] > seen[i - 1], vim.inspect(seen))
    end
  end)

  it("runs jobs one after another, in order, also after one raised", function()
    local log, errors = {}, {}
    slice.run(function()
      log[#log + 1] = "a1"
      slice.pause()
      log[#log + 1] = "a2"
      error("boom")
    end, function(err)
      errors[#errors + 1] = tostring(err)
    end)
    slice.run(function()
      log[#log + 1] = "b1"
      slice.pause()
      log[#log + 1] = "b2"
    end, never)
    wait_for(function()
      return log[#log] == "b2"
    end)
    assert.same({ "a1", "a2", "b1", "b2" }, log)
    assert.equals(1, #errors)
    assert.is_truthy(errors[1]:find("boom", 1, true))
  end)

  it("a pause survives a pcall around it", function()
    local result
    slice.run(function()
      result = {
        pcall(function()
          slice.pause()
          return "inside"
        end),
      }
    end, never)
    wait_for(function()
      return result ~= nil
    end)
    assert.same({ true, "inside" }, result)
  end)
end)
