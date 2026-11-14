--- Finds a matching page passage for a review value in indexed text.
-- Locations carry the file's indexing timestamp so navigation can reject stale
-- evidence. At most 64 detached results are retained; full texts are released.
-- @library lulib._evidence
local bookman = require "bookman"
local check = require "lulib._check"
local kept = require "lulib._kept"
local mesr = require "mesr"
local M = {}
local cache, order = {}, {}

--- Coverage and the strongest matching passage, or a reason without a location.
-- @tparam integer book
-- @tparam string field
-- @tparam string value
-- @tparam[opt] table alt contribution with optional file and text span
-- @treturn table found, words, passage, location, or reason
function M.find(book, field, value, alt)
  local file
  if alt and alt.file then
    for _, f in ipairs(bookman.files(book) or {}) do if f.id == alt.file then file = f; break end end
  else file = kept.file_of(book) end
  if not file then return { reason = "No indexed file." } end
  local key = table.concat({book, file.id, file.indexed or 0, field, #value, value,
    alt and alt.start or 0, alt and alt.stop or 0}, "\0")
  if cache[key] then return cache[key] end
  local k <close> = kept.open(file.id, file.indexed)
  local reader <close> = kept.reader(file)
  local found, words = check.count(field, value, k, reader)
  local result = { found = found, words = words }
  local text = reader.get()
  if not text then return { reason = "No indexed text." } end
  local query = check.looked_for(field, value)
  local best, score, passage
  -- A stored span is only a hint: re-check it against the current indexed text.
  local origin = alt and alt.start and text:at(alt.start)
  local function consider(i)
    local line = text:line(i)
    local lines = { line.text }
    for j = i + 1, math.min(i + 2, #text) do
      local nextline = text:line(j)
      if nextline.page ~= line.page then break end
      lines[#lines + 1] = nextline.text
    end
    local s = table.concat(lines, "\n")
    local n = mesr.found(query, s, check.minor)
    if n > (score or 0) then best, score, passage = line, n, s end
  end
  if found and found > 0 and words > 0 then
    if origin then consider(origin.index) end
    for i = 1, #text do
      if score == found then break end
      consider(i)
      if i % 128 == 0 then taskman.yield() end
    end
  end
  if best then
    local height = text:height(best.page)
    result.passage = passage
    result.location = { file = file.id, stamp = file.indexed or 0, page = best.page,
      text = best.text, y = height > 0 and best.y0 / height or nil }
  end
  cache[key] = result
  order[#order + 1] = key
  if #order > 64 then cache[table.remove(order, 1)] = nil end
  return result
end

return M
