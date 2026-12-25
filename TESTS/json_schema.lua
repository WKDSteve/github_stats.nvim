-- A small JSON Schema checker for the specs: exactly the keywords our schemas use. One it does not know is an error, not
-- a silent yes.

local M = {}

local KNOWN = {}
for _, word in ipairs({
  "$schema",
  "$id",
  "$ref",
  "$defs",
  "title",
  "description",
  "const",
  "type",
  "required",
  "properties",
  "additionalProperties",
  "items",
  "pattern",
  "minimum",
}) do
  KNOWN[word] = true
end

---@type table<string, fun(value: any): boolean>
local TYPES = {
  -- vim.json: {} is vim.empty_dict(), [] a plain empty table
  object = function(v)
    return type(v) == "table" and not vim.islist(v)
  end,
  array = function(v)
    return type(v) == "table" and vim.islist(v)
  end,
  string = function(v)
    return type(v) == "string"
  end,
  integer = function(v)
    return type(v) == "number" and v % 1 == 0
  end,
  number = function(v)
    return type(v) == "number"
  end,
  boolean = function(v)
    return type(v) == "boolean"
  end,
  null = function(v)
    return v == vim.NIL
  end,
}

---What is wrong with `value`, one line each; empty: it fits.
---@param schema table
---@param value any a document decoded with vim.json.decode
---@param root? table
---@param at? string
---@param out? string[]
---@return string[]
function M.violations(schema, value, root, at, out)
  root, at, out = root or schema, at or "$", out or {}
  local function bad(what)
    out[#out + 1] = at .. ": " .. what
  end
  for word in pairs(schema) do
    assert(KNOWN[word], "json_schema.lua does not know the keyword " .. word)
  end

  if schema["$ref"] then
    local name = assert(schema["$ref"]:match("^#/%$defs/([^/]+)$"), "only #/$defs/<name> is known")
    M.violations(assert(root["$defs"][name], "no $defs/" .. name), value, root, at, out)
  end
  if schema.const ~= nil and value ~= schema.const then
    bad("is not " .. tostring(schema.const))
  end
  if schema.type then
    local kinds = type(schema.type) == "table" and schema.type or { schema.type }
    local fits = false
    for _, kind in ipairs(kinds) do
      fits = fits or assert(TYPES[kind], "unknown type " .. kind)(value)
    end
    if not fits then
      bad("is no " .. table.concat(kinds, " or "))
      return out
    end
  end
  if schema.pattern and type(value) == "string" and vim.fn.match(value, "\\v\\C" .. schema.pattern) < 0 then
    bad("does not match " .. schema.pattern)
  end
  if schema.minimum and type(value) == "number" and value < schema.minimum then
    bad("is below " .. schema.minimum)
  end
  if TYPES.object(value) then
    for _, key in ipairs(schema.required or {}) do
      if value[key] == nil then
        bad("lacks " .. key)
      end
    end
    for key, item in pairs(value) do
      local sub = (schema.properties or {})[key]
      if sub then
        M.violations(sub, item, root, at .. "." .. key, out)
      elseif schema.additionalProperties == false then
        bad("has the unknown field " .. key)
      end
    end
  elseif TYPES.array(value) and schema.items then
    for i, item in ipairs(value) do
      M.violations(schema.items, item, root, ("%s[%d]"):format(at, i), out)
    end
  end
  return out
end

return M
