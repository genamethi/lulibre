--- Values offered while a Review field is edited: the displayed review
-- alternatives first, then values from related books, then common library
-- values. This is deliberately a read-only lookup; editing does not start a
-- proposal run or reread a book's files.
-- @submodule lulib._review
local bookman = require "bookman"
local expr = require "expr"
local M = {}

local function quote(s)
  return '"' .. tostring(s):gsub('"', '\\"') .. '"'
end

local function prefix(title)
  local a, b = (title or ""):match("^(%S+)%s+(%S+)")
  if a and #a + #b >= 6 then return a .. " " .. b end
end

local function related(book)
  local b, seen, out = bookman.get(book), { [book] = true }, {}
  if not b then return out end
  local filters = {}
  local p = prefix(b.title)
  if p then filters[#filters + 1] = 'title:^' .. quote(p) end
  if b.author and b.author ~= "" and b.author ~= "Unknown" and b.author ~= "()" then
    for _, author in ipairs(b.authors or {}) do filters[#filters + 1] = 'author:=' .. quote(author) end
  end
  for _, filter in ipairs(filters) do
    local ok, ids = pcall(bookman.ids, filter)
    if ok then
      for _, id in ipairs(ids) do
        if not seen[id] then
          seen[id] = true
          out[#out + 1] = id
          if #out == 200 then return out end
        end
      end
    end
  end
  return out
end

local function library_values(field)
  local queries = {
    authors = "SELECT name, n_books AS n FROM authors WHERE n_books > 0 AND name NOT IN ('Unknown','()') AND instr(name,';') = 0 ORDER BY n_books DESC, name LIMIT 128",
    tags = "SELECT name, n_books AS n FROM tags WHERE n_books > 0 ORDER BY n_books DESC, name LIMIT 128",
    series = "SELECT series AS name, count(*) AS n FROM books WHERE id > 0 AND series IS NOT NULL AND series <> '' GROUP BY series ORDER BY n DESC, series LIMIT 128",
    publisher = "SELECT publisher AS name, count(*) AS n FROM books WHERE id > 0 AND publisher IS NOT NULL AND publisher <> '' GROUP BY publisher ORDER BY n DESC, publisher LIMIT 128",
  }
  local query = queries[field]
  if not query then return {} end
  local sql, sqlite3 = require "sql", require "lsqlite3"
  local db = sql.open(setman.get("path.indexdb"), sqlite3.OPEN_READONLY)
  local ok, rows = pcall(sql.run, db, query)
  db:close()
  if not ok then return {} end
  return rows
end

--- The ordered values shown while editing a Review field. Internal to the review screen.
-- @function for_field
-- @tparam integer book
-- @tparam string field
-- @tparam[opt] table alternatives displayed review candidates
-- @treturn {table,...} `{text=, detail=}` rows
function M.for_field(book, field, alternatives)
  local out, seen = {}, {}
  local function add(value, detail)
    if type(value) ~= "string" or value == "" or #out >= 128 then return end
    local folded = expr.fold(value)
    if seen[folded] then return end
    seen[folded] = true
    out[#out + 1] = { text = value, detail = detail or "" }
  end

  -- The proposals already fetched for this review are the freshest and most
  -- relevant choices, and retain their source beside the value.
  for _, alt in ipairs(alternatives or {}) do
    local value = alt.edited or alt.value
    if value and value ~= "" then
      local detail = alt.source or "review"
      if alt.confidence then detail = ("%s %.2f"):format(detail, alt.confidence) end
      add(value, detail)
    end
  end

  if field == "authors" or field == "tags" or field == "publisher" or field == "series" then
    local counts, order = {}, {}
    for _, id in ipairs(related(book)) do
      local value = bookman.get(id, field) or ""
      if value ~= "" then
        if not counts[value] then order[#order + 1] = value end
        counts[value] = (counts[value] or 0) + 1
      end
    end
    table.sort(order, function(a, b)
      if counts[a] ~= counts[b] then return counts[a] > counts[b] end
      return a < b
    end)
    for i = 1, math.min(#order, 6) do
      local n = counts[order[i]]
      add(order[i], ("in %d related book%s"):format(n, n == 1 and "" or "s"))
    end
  end

  for _, row in ipairs(library_values(field)) do add(row.name, tostring(row.n)) end
  return out
end

--- The list separator used by an editable Review field. Internal to the review screen.
-- @function separator
-- @tparam string field
-- @treturn string|nil
function M.separator(field)
  if field == "authors" then return " & " end
  if field == "tags" or field == "identifiers" or field == "languages" then return ", " end
end

return M
