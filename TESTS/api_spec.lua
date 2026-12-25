---@diagnostic disable: undefined-global

-- Specs for github_stats.api -- the only module in this plugin that talks to
-- github.com.
--
-- Nothing here goes near the network: `lib.nvim.net.curl` is replaced in
-- package.loaded before `lib.nvim.net.github` and the module under test are
-- (re-)required, so every request is answered by a scripted raw response
-- (status, headers, body) instead of by curl. The real lib.nvim.net.github
-- sits in between on purpose: api.lua's contract (the (data, err) pair, the
-- "HTTP 200 with a {message=...} body is still an error" rule, the
-- pagination loop) is what these specs pin, through the client it actually
-- uses, and none of it needs a real socket.

describe("api", function()
  local api
  local config
  local tmp_dir
  local real_curl
  local requests
  local responder
  local saved_token

  ---A raw curl response whose body is `data` as JSON.
  ---@param data any
  ---@param status integer|nil HTTP status, default 200
  ---@return boolean ok, Lib.Net.Curl.RawResponse response
  local function reply(data, status)
    return true, { status = status or 200, status_text = "", headers = {}, body = vim.json.encode(data) }
  end

  ---Run the event loop until `pred` holds (api.lua schedules every callback).
  ---@param pred fun(): boolean
  local function wait_for(pred)
    assert.is_true(vim.wait(2000, pred, 5), "what the case waits for did not happen")
  end

  before_each(function()
    requests = {}
    -- Default: an empty successful JSON body.
    responder = function()
      return reply({})
    end

    real_curl = package.loaded["lib.nvim.net.curl"]
    package.loaded["lib.nvim.net.curl"] = {
      fetch_raw = function(url, opts, cb)
        requests[#requests + 1] = { url = url, opts = opts }
        cb(responder(url, opts, #requests))
      end,
    }

    -- net.github captures net.curl at load, so it is loaded fresh on top of the fake.
    for _, name in ipairs({ "github_stats.config", "lib.nvim.net.github", "github_stats.api" }) do
      package.loaded[name] = nil
    end

    tmp_dir = vim.fn.tempname()
    vim.fn.delete(tmp_dir, "rf")

    config = require("github_stats.config")
    config.init({ config_dir = tmp_dir, repos = { "owner/repo" } })

    saved_token = vim.env.GITHUB_TOKEN
    vim.env.GITHUB_TOKEN = "ghp_pretend_this_is_a_token"

    api = require("github_stats.api")
  end)

  after_each(function()
    vim.env.GITHUB_TOKEN = saved_token
    package.loaded["lib.nvim.net.curl"] = real_curl
    package.loaded["lib.nvim.net.github"] = nil
    package.loaded["github_stats.api"] = nil
    if tmp_dir then
      vim.fn.delete(tmp_dir, "rf")
      tmp_dir = nil
    end
  end)

  describe("fetch_metric_async input validation", function()
    it("rejects an empty repository identifier before building a request", function()
      local err
      api.fetch_metric_async("", "clones", function(_, e)
        err = e
      end)

      wait_for(function()
        return err ~= nil
      end)
      assert.equals("Invalid repository identifier", err)
      assert.equals(0, #requests)
    end)

    it("rejects a metric with no endpoint", function()
      local err
      api.fetch_metric_async("owner/repo", "stargazers", function(_, e)
        err = e
      end)

      wait_for(function()
        return err ~= nil
      end)
      assert.equals("Invalid metric: stargazers", err)
      assert.equals(0, #requests)
    end)

    it("reports a missing token instead of issuing an unauthenticated request", function()
      vim.env.GITHUB_TOKEN = nil

      local err
      api.fetch_metric_async("owner/repo", "clones", function(_, e)
        err = e
      end)

      wait_for(function()
        return err ~= nil
      end)
      assert.is_truthy(err:find("Token error", 1, true))
      assert.equals(0, #requests)
    end)
  end)

  describe("fetch_metric_async request shape", function()
    it("builds the traffic endpoint for each known metric", function()
      local expected = {
        clones = "https://api.github.com/repos/owner/repo/traffic/clones",
        views = "https://api.github.com/repos/owner/repo/traffic/views",
        referrers = "https://api.github.com/repos/owner/repo/traffic/popular/referrers",
        paths = "https://api.github.com/repos/owner/repo/traffic/popular/paths",
      }

      for metric, url in pairs(expected) do
        requests = {}
        local done = false
        api.fetch_metric_async("owner/repo", metric, function()
          done = true
        end)
        wait_for(function()
          return done
        end)

        assert.equals(1, #requests)
        assert.equals(url, requests[1].url)
      end
    end)

    it("sends the token as a bearer token and never in the URL", function()
      local done = false
      api.fetch_metric_async("owner/repo", "clones", function()
        done = true
      end)
      wait_for(function()
        return done
      end)

      local opts = requests[1].opts
      assert.equals("ghp_pretend_this_is_a_token", opts.bearer_token)
      assert.equals("2022-11-28", opts.headers["X-GitHub-Api-Version"])
      assert.equals("application/vnd.github+json", opts.headers.Accept)
      assert.is_nil(requests[1].url:find("ghp_", 1, true))
    end)

    it("passes the configured timeout and response cap through to curl", function()
      package.loaded["github_stats.api"] = nil
      config.init({ config_dir = tmp_dir, api_timeout_ms = 1234, api_max_response_bytes = 4096 })
      api = require("github_stats.api")

      local done = false
      api.fetch_metric_async("owner/repo", "clones", function()
        done = true
      end)
      wait_for(function()
        return done
      end)

      assert.equals(1234, requests[1].opts.timeout_ms)
      assert.equals(4096, requests[1].opts.max_bytes)
      assert.is_nil(requests[1].opts.raw_args)
    end)

    it("makes the real curl command line carry --max-filesize <cap> and the timeout", function()
      -- The seam above only shows what is handed to lib.nvim.net.curl. This one lets the real
      -- client build the argv (vim.system is replaced, nothing is spawned) and checks the wire
      -- format: the cap must still reach curl as `--max-filesize <n>`.
      package.loaded["lib.nvim.net.curl"] = nil
      package.loaded["lib.nvim.net.github"] = nil
      package.loaded["github_stats.api"] = nil
      config.init({ config_dir = tmp_dir, api_timeout_ms = 1234, api_max_response_bytes = 4096 })
      api = require("github_stats.api")

      local captured
      local orig_system = vim.system
      vim.system = function(argv, sys_opts, on_exit)
        captured = { argv = argv, opts = sys_opts }
        on_exit({ code = 0, stdout = "HTTP/1.1 200 OK\r\n\r\n{}", stderr = "" })
        return {}
      end

      local done = false
      local ok_call, err_call = pcall(function()
        api.fetch_metric_async("owner/repo", "clones", function()
          done = true
        end)
        wait_for(function()
          return done
        end)
      end)
      vim.system = orig_system
      assert.is_true(ok_call, tostring(err_call))
      assert.is_true(done)

      -- assert.* does not stop the case here, so the two lookups below that the rest depends on
      -- stop it with their own message instead of a follow-up "index/arithmetic on nil" error.
      if not captured then
        error("vim.system was never called")
      end
      local pos
      for i, arg in ipairs(captured.argv) do
        if arg == "--max-filesize" then
          pos = i
        end
      end
      if not pos then
        error("no --max-filesize in " .. vim.inspect(captured.argv))
      end
      assert.equals("4096", captured.argv[pos + 1])
      assert.equals(1234, captured.opts.timeout)
    end)
  end)

  describe("response decoding", function()
    it("hands decoded data through untouched on success", function()
      responder = function()
        return reply({ count = 7, uniques = 3 })
      end

      local data, err
      api.fetch_metric_async("owner/repo", "clones", function(d, e)
        data, err = d, e
      end)
      wait_for(function()
        return data ~= nil or err ~= nil
      end)

      assert.is_nil(err)
      assert.equals(7, data.count)
    end)

    it("treats a 200 body carrying a GitHub 'message' as an error", function()
      responder = function()
        return reply({ message = "Not Found" })
      end

      local data, err
      api.fetch_metric_async("owner/repo", "clones", function(d, e)
        data, err = d, e
      end)
      wait_for(function()
        return err ~= nil
      end)

      assert.is_nil(data)
      assert.equals("GitHub API error: HTTP 200: Not Found", err)
    end)

    it("distinguishes a transport failure from an undecodable body", function()
      responder = function()
        return false, "connection refused"
      end

      local err
      api.fetch_metric_async("owner/repo", "clones", function(_, e)
        err = e
      end)
      wait_for(function()
        return err ~= nil
      end)
      assert.equals("GitHub request failed: connection refused", err)

      responder = function()
        return true, { status = 200, status_text = "OK", headers = {}, body = "{not json" }
      end

      err = nil
      api.fetch_metric_async("owner/repo", "clones", function(_, e)
        err = e
      end)
      wait_for(function()
        return err ~= nil
      end)
      assert.equals("GitHub API error: HTTP 200: invalid JSON response", err)
    end)

    it("treats an HTTP error status and an exhausted rate limit as errors", function()
      local cases = {
        -- A 404 carries GitHub's error object; its message is quoted.
        {
          { reply({ message = "Not Found", documentation_url = "https://docs.github.com" }, 404) },
          "^GitHub API error: HTTP 404: Not Found$",
        },
        -- A 502 from a proxy has no JSON body at all; the status alone is the error.
        { { true, { status = 502, status_text = "", headers = {}, body = "" } }, "^GitHub API error: HTTP 502$" },
        -- A 403 with no requests left is reported as the rate limit, not as a bare 403.
        {
          { true, { status = 403, status_text = "", headers = { ["x-ratelimit-remaining"] = "0" }, body = "{}" } },
          "^GitHub API rate limit exhausted %(HTTP 403%)",
        },
        -- A renamed repository answers 301 with a redirect object curl does not follow; it is an
        -- error, not empty statistics (a071ab5 returned the object as data).
        {
          {
            true,
            {
              status = 301,
              status_text = "",
              headers = { location = "https://api.github.com/repositories/42/traffic/clones" },
              body = vim.json.encode({
                message = "Moved Permanently",
                url = "https://api.github.com/repositories/42/traffic/clones",
                documentation_url = "https://docs.github.com",
              }),
            },
          },
          "^GitHub API error: HTTP 301: Moved Permanently %(location: https://api.github.com/repositories/42/",
        },
      }
      for _, case in ipairs(cases) do
        local response, pattern = case[1], case[2]
        responder = function()
          return response[1], response[2]
        end

        local data, err
        api.fetch_metric_async("owner/repo", "clones", function(d, e)
          data, err = d, e
        end)
        wait_for(function()
          return err ~= nil
        end)
        assert.is_nil(data)
        assert.is_truthy(tostring(err):match(pattern), tostring(err))
      end
    end)

    it("says beside the error text which status came, and whether the rate limit is the reason", function()
      local function status(code, headers)
        return { true, { status = code, status_text = "", headers = headers or {}, body = '{"message":"x"}' } }
      end
      for _, case in ipairs({
        { status(404), { status = 404, rate_limited = false } },
        { status(401), { status = 401, rate_limited = false } },
        { status(403, { ["x-ratelimit-remaining"] = "4999" }), { status = 403, rate_limited = false } },
        { status(403, { ["x-ratelimit-remaining"] = "0" }), { status = 403, rate_limited = true } },
        { status(403, { ["retry-after"] = "60" }), { status = 403, rate_limited = true } },
        { status(429), { status = 429, rate_limited = true } },
        { { false, "Could not resolve host" }, {} },
      }) do
        responder = function()
          return case[1][1], case[1][2]
        end
        local err, answer
        api.fetch_metric_async("owner/repo", "clones", function(_, e, a)
          err, answer = e, a
        end)
        wait_for(function()
          return err ~= nil
        end)
        assert.is_string(err)
        assert.same(case[2], answer)
      end
    end)

    it("reports a response without data as an error, never as a silent success", function()
      for name, response in pairs({
        ["empty body"] = { status = 200, body = "" },
        ["no content"] = { status = 204, body = "" },
        ["null body"] = { status = 200, body = "null" },
        ["bare value"] = { status = 200, body = '"ok"' },
        ["still computed"] = { status = 202, body = "{}" },
      }) do
        responder = function()
          return true, { status = response.status, status_text = "", headers = {}, body = response.body }
        end
        local answered, data, err
        api.fetch_metric_async("owner/repo", "referrers", function(d, e)
          answered, data, err = true, d, e
        end)
        wait_for(function()
          return answered
        end)

        assert.is_nil(data, name)
        assert.equals(("GitHub API error: HTTP %d: no data in the response"):format(response.status), err, name)
      end
    end)
  end)

  describe("fetch_all_metrics", function()
    it("reports every metric once, mixing successes and failures", function()
      responder = function(url)
        if url:match("views") then
          return reply({ message = "Forbidden" })
        end
        return reply({ ok = true })
      end

      local results
      api.fetch_all_metrics("owner/repo", function(r)
        results = r
      end)
      wait_for(function()
        return results ~= nil
      end)

      assert.equals(4, vim.tbl_count(results))
      assert.is_nil(results.clones.error)
      assert.is_true(results.clones.data.ok)
      assert.equals("GitHub API error: HTTP 200: Forbidden", results.views.error)
      assert.is_nil(results.views.data)
    end)
  end)

  describe("get_visibility", function()
    ---@return string state, table|nil found
    local function ask(repo)
      local state, found
      api.get_visibility(repo, function(s, f)
        state, found = s, f
      end)
      wait_for(function()
        return state ~= nil
      end)
      return state, found
    end

    it("says public only on a clear public answer about that very repository", function()
      local body
      responder = function()
        return reply(body)
      end
      body = { full_name = "Acme/One", id = 7, private = false }
      local state, found = ask("acme/one")
      assert.equals("public", state)
      assert.same({ name = "acme/one", id = 7, fork = false, archived = false }, found)
      assert.is_truthy(requests[1].url:find("/repos/acme/one$"))

      body = { full_name = "acme/one", id = 7, private = true }
      assert.equals("private", ask("acme/one"))
      body = { full_name = "acme/one", id = 7 }
      assert.equals("failed", ask("acme/one"))
      body = { full_name = "acme/other", id = 7, private = false }
      assert.equals("failed", ask("acme/one"))
    end)

    it("tells a clear refusal from an outage", function()
      responder = function()
        return reply({ message = "Not Found" }, 404)
      end
      assert.equals("refused", ask("acme/one"))
      responder = function()
        return reply({ message = "oops" }, 502)
      end
      assert.equals("failed", ask("acme/one"))
      responder = function()
        return false, "no network"
      end
      assert.equals("failed", ask("acme/one"))
    end)
  end)

  describe("list_user_repos", function()
    ---Build a page of `n` repositories named after `prefix`.
    local function page(prefix, n)
      local out = {}
      for i = 1, n do
        out[i] = { full_name = string.format("%s/repo%d", prefix, i), private = false }
      end
      return out
    end

    ---The requested page number. Matched against the end of the URL on
    ---purpose: a plain `url:match("page=1")` also matches the `per_page=100`
    ---that precedes it on every one of these URLs.
    ---@param url string
    ---@return integer
    local function page_number(url)
      return tonumber(url:match("&page=(%d+)$"))
    end

    it("rejects an empty username without issuing a request", function()
      local names, err
      api.list_user_repos("", function(n, e)
        names, err = n, e
      end)
      wait_for(function()
        return err ~= nil
      end)

      assert.is_nil(names)
      assert.equals("Invalid username", err)
      assert.equals(0, #requests)
    end)

    it("stops at the first short page", function()
      responder = function(url)
        if page_number(url) == 1 then
          return reply(page("acme", 100))
        end
        return reply(page("acme", 3))
      end

      local names, err
      api.list_user_repos("acme", function(n, e)
        names, err = n, e
      end)
      wait_for(function()
        return names ~= nil
      end)

      assert.is_nil(err)
      assert.equals(103, #names)
      assert.equals(2, #requests)
      assert.is_truthy(requests[1].url:find("per_page=100", 1, true))
    end)

    it("skips entries without a string full_name", function()
      responder = function()
        return reply({
          { full_name = "acme/one", private = false },
          { id = 5, private = false },
          "junk",
          { full_name = "acme/two", private = false },
        })
      end

      local names
      api.list_user_repos("acme", function(n)
        names = n
      end)
      wait_for(function()
        return names ~= nil
      end)

      assert.same({ "acme/one", "acme/two" }, names)
    end)

    it("keeps only what GitHub calls public: private and an answer without the field are left out", function()
      responder = function()
        return reply({
          { full_name = "acme/open", id = 7, private = false, fork = true, archived = true, stargazers_count = 12 },
          { full_name = "acme/secret", id = 8, private = true },
          { full_name = "acme/unclear", id = 9 },
          { full_name = "acme/odd", id = 10, private = "false" },
        })
      end

      local names, found, complete
      api.list_user_repos("acme", function(n, _, f, c)
        names, found, complete = n, f, c
      end)
      wait_for(function()
        return names ~= nil
      end)

      assert.same({ "acme/open" }, names)
      assert.same({ { name = "acme/open", id = 7, fork = true, archived = true, stars = 12 } }, found)
      assert.is_true(complete)
    end)

    it("propagates a first-page failure as an error with no partial list", function()
      responder = function()
        return reply({ message = "Bad credentials" })
      end

      local names, err
      api.list_user_repos("acme", function(n, e)
        names, err = n, e
      end)
      wait_for(function()
        return err ~= nil
      end)

      assert.is_nil(names)
      assert.equals("GitHub API error: HTTP 200: Bad credentials", err)
    end)

    it("returns what it already has when a later page fails", function()
      responder = function(url)
        if page_number(url) == 1 then
          return reply(page("acme", 100))
        end
        return false, "boom"
      end

      local names, err
      api.list_user_repos("acme", function(n, e)
        names, err = n, e
      end)
      wait_for(function()
        return names ~= nil
      end)

      assert.equals(100, #names)
      assert.is_truthy(err:find("boom", 1, true))
    end)

    it("reports an unexpected response shape rather than iterating it", function()
      responder = function()
        return reply("not an array")
      end

      local names, err
      api.list_user_repos("acme", function(n, e)
        names, err = n, e
      end)
      wait_for(function()
        return err ~= nil
      end)

      assert.is_nil(names)
      assert.equals("Unexpected response shape (expected array)", err)
    end)

    it("stops at max_user_repo_pages instead of following pagination forever", function()
      package.loaded["github_stats.api"] = nil
      config.init({ config_dir = tmp_dir, max_user_repo_pages = 2 })
      api = require("github_stats.api")

      responder = function()
        return reply(page("acme", 100))
      end

      local names
      api.list_user_repos("acme", function(n)
        names = n
      end)
      wait_for(function()
        return names ~= nil
      end)

      assert.equals(2, #requests)
      assert.equals(200, #names)
    end)
  end)

  describe("get_rate_limit", function()
    it("refuses to ask without a token", function()
      vim.env.GITHUB_TOKEN = nil

      local err
      api.get_rate_limit(function(_, e)
        err = e
      end)
      wait_for(function()
        return err ~= nil
      end)

      assert.is_not_nil(err)
      assert.equals(0, #requests)
    end)

    it("queries /rate_limit and passes the decoded payload on", function()
      responder = function()
        return reply({ rate = { remaining = 4999 } })
      end

      local data
      api.get_rate_limit(function(d)
        data = d
      end)
      wait_for(function()
        return data ~= nil
      end)

      assert.equals("https://api.github.com/rate_limit", requests[1].url)
      assert.equals(4999, data.rate.remaining)
    end)
  end)
end)
