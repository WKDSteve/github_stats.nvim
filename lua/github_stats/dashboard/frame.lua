---@module 'github_stats.dashboard.frame'
--- Opens a float with the border the user configured. `nvim_open_win` raises for a title without a border and for a
--- border name it does not know; neither may keep the window from opening.

local M = {}

--- The border and title options for `border`.
---@param border string|string[]|nil  a border of `nvim_open_win`; "" follows 'winborder' (none before Neovim 0.11)
---@param title string
---@return { border: string|string[]|nil, title: string|nil }
local function frame(border, title)
  local shown = border
  if border == nil then
    border, shown = "rounded", "rounded"
  elseif border == "" then
    -- left out, so that Neovim reads 'winborder' itself (it may hold a list of characters)
    border = nil
    shown = vim.fn.exists("+winborder") == 1 and vim.o.winborder or ""
  end
  if shown == "" or shown == "none" then
    return { border = "none" }
  end
  return { border = border, title = title }
end

--- `nvim_open_win` with the configured border; one it refuses is reported and gives way to "rounded".
---@param buf integer
---@param enter boolean
---@param opts vim.api.keyset.win_config  without `border` and `title`
---@param border string|string[]|nil
---@param title string
---@param warn fun(message: string)
---@return integer win
function M.open(buf, enter, opts, border, title, warn)
  local ok, win = pcall(vim.api.nvim_open_win, buf, enter, vim.tbl_extend("force", opts, frame(border, title)))
  if ok then
    return win
  end
  local fallback = vim.tbl_extend("force", opts, frame("rounded", title))
  local opened = vim.api.nvim_open_win(buf, enter, fallback)
  warn(('border %s cannot be used, showing "rounded": %s'):format(vim.inspect(border), tostring(win)))
  return opened
end

return M
