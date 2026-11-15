--- Values offered when editing Review fields.
-- @library lulib._completion
local bookman = require "bookman"
local expr = require "expr"
local sql = require "sql"
local sqlite3 = require "lsqlite3"
local M = {}

local columns = { authors = "authors", tags = "tags", publisher = "publisher", series = "series" }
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
  local column = columns[field]
  if not column then return out end

  local b = bookman.get(book)
  local first, second = ((b and b.title) or ""):match("^(%S+)%s+(%S+)")
  local prefix = first and #first + #second >= 6 and first .. " " .. second or ""
  local db = sql.open(setman.get("path.indexdb"), sqlite3.OPEN_READONLY)
  local ok, err = pcall(function()
    local related = sql.run(db, ([=[
      SELECT %s AS value, count(*) AS n FROM books
      WHERE id IN (
        SELECT id FROM books WHERE id > 0 AND id <> ? AND (
          id IN (SELECT book FROM book_authors WHERE author IN
            (SELECT ba.author FROM book_authors ba JOIN authors a ON a.id = ba.author
             WHERE ba.book = ? AND a.name NOT IN ('Unknown','()')))
          OR (? <> '' AND substr(title, 1, length(?)) = ? COLLATE NOCASE))
        ORDER BY id LIMIT 200)
      GROUP BY 1 ORDER BY n DESC, value LIMIT 6
    ]=]):format(column), book, book, prefix, prefix, prefix)
    for _, row in ipairs(related) do
      add(row.value or "", ("%d related book%s"):format(row.n, row.n == 1 and "" or "s"))
    end
    local query = field == "authors" and
      "SELECT name AS value, n_books AS n FROM authors WHERE n_books > 0 AND name NOT IN ('Unknown','()') AND instr(name,';') = 0 ORDER BY n DESC, name"
      or field == "tags" and
      "SELECT name AS value, n_books AS n FROM tags WHERE n_books > 0 ORDER BY n DESC, name"
      or ("SELECT %s AS value, count(*) AS n FROM books WHERE id > 0 GROUP BY 1 ORDER BY n DESC, value"):format(column)
    for _, row in ipairs(sql.run(db, query)) do add(row.value or "", ("%d books"):format(row.n)) end
  end)
  db:close()
  if not ok then error(err, 0) end
  return out
end

return M
