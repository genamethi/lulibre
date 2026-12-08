--- Values offered when editing Review fields.
-- @library lulib._completion
local bookman = require "bookman"
local expr = require "expr"
local M = {}

local lists = { authors = " & ", tags = ", ", identifiers = ", ", languages = ", " }

--- The separator used when completing one item of a list field.
-- @tparam string field
-- @treturn string|nil
function M.separator(field) return lists[field] end

--- Proposal values, related-book values, then library values, without duplicates.
-- @tparam integer book
-- @tparam string field
-- @tparam[opt] table alternatives displayed review candidates
-- @treturn {table,...} `{text=, detail=}` rows; lists offer individual items
function M.for_field(book, field, alternatives)
  local out, seen = {}, {}
  local function add(value, detail)
    local at, separator = 1, lists[field]
    repeat
      local stop = separator and value:find(separator, at, true)
      local item = value:sub(at, stop and stop - 1):match("^%s*(.-)%s*$")
      local key = expr.fold(item)
      if item ~= "" and not seen[key] then
        seen[key] = true
        out[#out + 1] = { text = item, detail = detail }
      end
      at = stop and stop + #separator
    until not at
  end
  for _, alt in ipairs(alternatives or {}) do add(alt.edited or alt.value or "", alt.source) end
  for _, candidate in ipairs(require("wit").suggestions(book, field)) do
    add(candidate.edited or candidate.value or "", candidate.review and ("review " .. candidate.review) or "previous entry")
  end
  for _, row in ipairs(bookman.field_values(book, field)) do add(row.text or "", row.detail) end
  return out
end

return M
