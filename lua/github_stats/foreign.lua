---@module 'github_stats.foreign'
---@brief Text other people chose: referrers, paths and page titles
---@description
--- GitHub passes on what a visitor's browser sent. Every place that shows or writes such text gets it from here:
--- `text` for reading, `key` where two different originals must stay two entries.

local M = {}

---Longest text kept, in characters. Above every cap the readers apply themselves (the digest: 500).
M.MAX_CHARS = 1000

---One line without control characters, escape sequences, invisible or re-ordering characters (`lib.lua.strings.safe`).
---@param raw any
---@return string|nil # nil when `raw` is no string
function M.text(raw)
  if type(raw) ~= "string" then
    return nil
  end
  return require("lib.lua.strings.safe").clean(raw, M.MAX_CHARS)
end

---`text`, with a mark made from the original appended when cleaning changed it: "a\1" and "a\2" both read "a?".
---@param raw any
---@return string|nil
function M.key(raw)
  local text = M.text(raw)
  if text and text ~= raw then
    -- Neovim 0.11 cannot hand a NUL byte to a Vim function; the backslash is escaped too, so that no two originals meet.
    local safe = raw:gsub("[%z\\]", { ["\0"] = "\\0", ["\\"] = "\\\\" })
    text = text .. " #" .. vim.fn.sha256(safe):sub(1, 12)
  end
  return text
end

return M
