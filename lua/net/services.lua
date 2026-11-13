--- Defines packaged metadata services and their request intervals.
-- Crossref supports DOI and title lookups; zbMATH supports DOI and arXiv
-- identifiers; OpenAlex uses DOI, Open Library ISBN and arXiv its own ids.
--
-- Default request intervals are 1 second for Crossref DOI and OpenAlex,
-- 2 seconds for Crossref title, zbMATH and Open Library, and 5 seconds for
-- arXiv. Crossref DOI and Open Library send batches of up to 20 identifiers;
-- arXiv sends batches of up to 40 ids.
-- Each service uses one connection at a time.
-- Rate-limit responses pause its queue rather than triggering retries.
--
-- @submodule net
local service = require "net.service"
local json = require "dkjson"
local stringx = require "pl.stringx"

local function net() return require "net" end
local M_openlibrary_fields

local function encode(s)
  return (s:gsub("[^%w%-%._~/]", function(c) return ("%%%02X"):format(c:byte()) end))
end

-- an HTTP status as request's answer: the body, no record, or a hold
local function status(body, code, retry)
  if code == 200 then return body end
  if code == 404 then return false end
  if code == 429 or code == 503 then return nil, ("the service asked to be left alone (%d)"):format(code), retry or true end
  return nil, ("HTTP %s"):format(tostring(code))
end

-- Preserve JSON object/array/null distinctions, and reject trailing payloads.
-- A broken reply must never become a cached negative result.
local function object(v)
  return type(v) == "table" and getmetatable(v) and getmetatable(v).__jsontype == "object"
end

local function array(v)
  return type(v) == "table" and getmetatable(v) and getmetatable(v).__jsontype == "array"
end

local function text(v) return type(v) == "string" and v:find("%S") end

local function decode(body)
  if type(body) ~= "string" then return nil end
  local value, pos, err = json.decode(body, 1, json.null)
  if err or not object(value) or not body:sub(pos):match("^%s*$") then return nil end
  return value
end

local function unreadable(name) return nil, "unreadable reply from " .. name end

-- Check the fields consumed by the reader before storing a successful answer.
-- Unknown provider fields remain untouched; sparse records are legitimate.
local function readable(reader, value)
  local ok, fields = pcall(reader, value)
  if not ok then return false end
  for _, v in pairs(fields) do
    if type(v) ~= "string" and type(v) ~= "number" then return false end
  end
  return true
end

-- "123-145" as 23 pages
local function pages_of(range)
  local from, to = tostring(range or ""):match("^(%d+)%s*%-%s*(%d+)$")
  if from and tonumber(to) >= tonumber(from) then return tonumber(to) - tonumber(from) + 1 end
end

local function people(list, given, family)
  local names = {}
  for _, p in ipairs(list or {}) do
    local name = stringx.strip((p[given] or "") .. " " .. (p[family] or ""))
    if name ~= "" then names[#names + 1] = name end
  end
  return #names > 0 and table.concat(names, " & ") or nil
end

-- what Crossref registers as a book's
local BOOKISH = { book = true, monograph = true, ["edited-book"] = true, ["reference-book"] = true, ["book-chapter"] = true,
                  ["book-section"] = true, ["book-series"] = true, ["book-set"] = true }

-- a Crossref item as fields. The member that registered a DOI is the publisher
-- of a book, but often an archive for an article: an article's is its journal,
-- after a house that's known.
local function crossref_fields(m)
  local issued = m.issued and m.issued["date-parts"] and m.issued["date-parts"][1]
  local title = m.title and m.title[1]
  local sub = type(m.subtitle) == "table" and m.subtitle[1]
  local expr = require "expr"
  if title and sub and sub ~= "" and not expr.fold(title):find(expr.fold(sub), 1, true) then
    title = title .. ": " .. sub
  end
  local container = m["container-title"] and m["container-title"][1]
  local bookish = m.type == nil or BOOKISH[m.type]
  local layouts = require "lulib._layouts"
  return {
    title = title and require("lulib._titlecase").numerals((title:gsub("%s+", " "))),
    authors = people(m.author, "given", "family"),
    publisher = bookish and m.publisher or layouts.with_journal(layouts.known_house(m.publisher), container),
    series = bookish and container or nil,
    pubdate = issued and issued[1] and tostring(issued[1]),
    pages = pages_of(m.page),
  }
end

-- Provider contracts and request etiquette:
-- https://www.crossref.org/documentation/retrieve-metadata/rest-api/rest-api-filters/
-- https://www.crossref.org/documentation/retrieve-metadata/rest-api/access-and-authentication
local function crossref_item(item)
  if not object(item) or not text(item.DOI) then return false end
  for _, field in ipairs { "title", "subtitle", "container-title" } do
    if item[field] ~= nil then
      if not array(item[field]) then return false end
      for _, value in ipairs(item[field]) do if type(value) ~= "string" then return false end end
    end
  end
  return readable(crossref_fields, item)
end

-- Commas delimit filters even when URL-escaped. Such DOIs use the singleton
-- endpoint, selected by the queue before requesting, never by a retry/fallback.
local function crossref_batchable(key) return not key:find("[,%s]") end

service.define("crossref", {
  ident = "doi", pace = 1, hold = 300, batch = 20, batchable = crossref_batchable,
  request = function(keys, mail)
    local url, wanted, out = "https://api.crossref.org/works/" .. encode(keys[1]), {}, {}
    if #keys > 1 then
      local filters = {}
      for _, key in ipairs(keys) do
        if not crossref_batchable(key) then return nil, "DOI cannot be expressed in a Crossref batch filter" end
        filters[#filters + 1] = "doi:" .. encode(key)
        local canonical = key:lower()
        wanted[canonical] = wanted[canonical] or {}
        table.insert(wanted[canonical], key)
        out[key] = false
      end
      -- Repeated DOI filters are ORed; rows covers every requested identifier.
      -- https://api.crossref.org/ (GET /works, filter and select parameters)
      url = "https://api.crossref.org/works?filter=" .. table.concat(filters, ",") .. "&rows=" .. #keys
        .. "&select=DOI,type,title,subtitle,author,issued,publisher,container-title,page"
    end
    local body, code, retry = net().get(url, mail)
    if not body then return nil, code end
    if code == 404 and #keys > 1 then return nil, "HTTP 404 from Crossref works list" end
    local answer, err, hold = status(body, code, retry)
    if answer == nil then return nil, err, hold end
    if answer == false then return { [keys[1]] = false } end
    local data = decode(answer)
    if not data or data.status ~= "ok" then return unreadable("Crossref") end
    if #keys == 1 then
      if data["message-type"] ~= "work" or not crossref_item(data.message)
          or data.message.DOI:lower() ~= keys[1]:lower() then return unreadable("Crossref") end
      return { [keys[1]] = answer }
    end
    if data["message-type"] ~= "work-list" or not object(data.message) or not array(data.message.items)
        or data.message["total-results"] ~= #data.message.items then return unreadable("Crossref") end
    local seen = {}
    for _, item in ipairs(data.message.items) do
      if not crossref_item(item) then return unreadable("Crossref") end
      local canonical = item.DOI:lower()
      if not wanted[canonical] or seen[canonical] then return unreadable("Crossref") end
      seen[canonical] = true
      local record = json.encode { status = "ok", ["message-type"] = "work", message = item }
      for _, key in ipairs(wanted[canonical]) do out[key] = record end
    end
    return out
  end,
  record = function(answer)
    return crossref_fields((json.decode(answer) or {}).message or {})
  end,
})

-- Crossref by title, for a book with no identifier to ask by (:enrich titles).
-- A search always returns something: what's kept is the first of its answers whose
-- title agrees (lulib._check.titles_agree), or no record. Whether it is the book
-- is for proposing to say, which has the book's authors and pages.
service.define("crossref-title", {
  -- Both paths use Crossref's same API pool and must share pauses/requests.
  -- https://www.crossref.org/documentation/retrieve-metadata/rest-api/access-and-authentication
  ident = "title", pace = 2, hold = 300, batch = 1, rate_group = "crossref",
  request = function(keys, mail)
    local key = keys[1]
    local body, code, retry = net().get("https://api.crossref.org/works?rows=3&query.bibliographic=" .. encode(key), mail)
    if not body then return nil, code end
    if code == 404 then return nil, "HTTP 404 from Crossref works list" end
    local answer, err, hold = status(body, code, retry)
    if answer == nil then return nil, err, hold end
    local data = decode(answer)
    if not data or data.status ~= "ok" or data["message-type"] ~= "work-list"
        or not object(data.message) or not array(data.message.items) then return unreadable("Crossref") end
    for _, item in ipairs(data.message.items) do
      if not crossref_item(item) then return unreadable("Crossref") end
    end
    local check = require "lulib._check"
    for _, item in ipairs(data.message.items) do
      local fields = crossref_fields(item)
      if fields.title and check.titles_agree(key, fields.title) then return { [key] = json.encode(item) } end
    end
    return { [key] = false }
  end,
  record = function(answer)
    return crossref_fields(json.decode(answer) or {})
  end,
})

-- "Family, Given" as "Given Family"
local function forename_first(name)
  local family, given = name:match("^([^,]+),%s*(.+)$")
  return family and (stringx.strip(given) .. " " .. stringx.strip(family)) or name
end

local zbmath_fields

-- https://api.zbmath.org/v1/openapi.json
-- zbMATH Open classifies each work by hand: its MSC codes are the best source of
-- a mathematics work's subject. Asked by DOI or arXiv number.
service.define("zbmath", {
  ident = { "doi", "arxiv" }, pace = 2, hold = 300, batch = 1,
  request = function(keys, mail)
    local key = keys[1]
    local param = key:find("^10%.") and "DOI=" or "arXiv%20ID="
    local body, code, retry = net().get("https://api.zbmath.org/v1/document/_structured_search?page=0&results_per_page=1&"
                                        .. param .. encode(key), mail)
    if not body then return nil, code end
    local answer, err, hold = status(body, code, retry)
    if answer == nil then return nil, err, hold end
    local data = decode(body)
    if answer == false then
      if data and data.result == json.null and object(data.status)
          and data.status.status_code == 404 and data.status.execution_bool == false then
        return { [key] = false }
      end
      return unreadable("zbMATH")
    end
    if not data or not object(data.status) or data.status.status_code ~= 200
        or data.status.execution_bool ~= true or not array(data.result) then return unreadable("zbMATH") end
    for _, doc in ipairs(data.result) do
      if not object(doc) or type(doc.id) ~= "number" or not object(doc.title)
          or not text(doc.title.title) or not readable(zbmath_fields, doc) then return unreadable("zbMATH") end
    end
    return { [key] = data.result[1] and json.encode(data.result[1]) or false }
  end,
  record = function(answer) return zbmath_fields(json.decode(answer) or {}) end,
})

zbmath_fields = function(doc)
  local names = {}
  for _, a in ipairs(type(doc.contributors) == "table" and doc.contributors.authors or {}) do
    if type(a.name) == "string" then names[#names + 1] = forename_first(a.name) end
  end
  local title = type(doc.title) == "table" and type(doc.title.title) == "string" and doc.title.title or nil
  local taxonomy = require "lulib._taxonomy"
  local tags, seen = {}, {}
  for _, m in ipairs(type(doc.msc) == "table" and doc.msc or {}) do
    local area = type(m.code) == "string" and m.code:match("^(%d%d)")
    local tag = area and taxonomy.msc[area]
    if tag and not seen[tag] and tag ~= "math/general" then
      seen[tag] = true
      tags[#tags + 1] = tag
    end
  end
  return {
    title = title and (title:gsub("%s+", " "):gsub("%s*%.$", "")),
    authors = #names > 0 and table.concat(names, " & ") or nil,
    pubdate = (type(doc.year) == "number" or type(doc.year) == "string") and tostring(doc.year) or nil,
    tags = #tags > 0 and table.concat(tags, ", ") or nil,
  }
end

local openalex_fields

-- https://docs.openalex.org/api-entities/works/get-a-single-work
-- OpenAlex: works Crossref doesn't have. (No subject is taken from it: it sorts
-- works into topics by machine.)
service.define("openalex", {
  ident = "doi", pace = 1, hold = 300, batch = 1,
  request = function(keys, mail)
    local key = keys[1]
    local body, code, retry = net().get("https://api.openalex.org/works/doi:" .. encode(key), mail)
    if not body then return nil, code end
    local answer, err, hold = status(body, code, retry)
    if answer == nil then return nil, err, hold end
    if answer ~= false then
      local w = decode(answer)
      if not w or not text(w.id) or not text(w.doi)
          or w.doi:lower():gsub("^https?://doi.org/", "") ~= key:lower()
          or not readable(openalex_fields, w) then return unreadable("OpenAlex") end
    end
    return { [key] = answer }
  end,
  record = function(answer) return openalex_fields(json.decode(answer) or {}) end,
})

openalex_fields = function(w)
  local names = {}
  for _, a in ipairs(type(w.authorships) == "table" and w.authorships or {}) do
    if type(a.author) == "table" and type(a.author.display_name) == "string" then names[#names + 1] = a.author.display_name end
  end
  local place = type(w.primary_location) == "table" and type(w.primary_location.source) == "table" and w.primary_location.source
  local layouts = require "lulib._layouts"
  return {
    title = type(w.title) == "string" and (w.title:gsub("%s+", " ")) or nil,
    authors = #names > 0 and table.concat(names, " & ") or nil,
    pubdate = w.publication_date or (w.publication_year and tostring(w.publication_year)),
    publisher = place and type(place.display_name) == "string"
      and layouts.with_journal(layouts.known_house(place.host_organization_name), place.display_name) or nil,
  }
end

local MONTHS = { january = 1, february = 2, march = 3, april = 4, may = 5, june = 6, july = 7, august = 8,
                 september = 9, october = 10, november = 11, december = 12 }

-- An Open Library book, from its API's answer or a dump's, as fields. A title with
-- the series under it after a blank line, or in a bracket after it, has the series
-- taken out; a catalogue's "Cohen, Henri." is Henri Cohen.
M_openlibrary_fields = function(b)
  local series, series_index
  local title = type(b.title) == "string" and stringx.strip(b.title) or nil
  local under
  if title then
    local head, rest = title:match("^(.-)%s*\r?\n%s*\r?\n%s*(.+)$")
    if head and head:find("%a") then title, under = head, rest:gsub("%s+", " ") end
    title = title:gsub("%s+", " ")
    local shorter, bracket = title:match("^(.-)%s*%(([^()]+)%)$")
    if shorter and #shorter >= 3 and bracket:find("%a") then
      title = shorter
      local name, number = bracket:match("^(.-)%s*[;,]?%s*[vVnNoO.#]*%s*(%d+)$")
      series, series_index = name and #name > 3 and name or bracket, name and #name > 3 and number or nil
    end
    if type(b.subtitle) == "string" and b.subtitle:find("%S") then title = title .. ": " .. stringx.strip((b.subtitle:gsub("%s+", " "))) end
    title = require("lulib._titlecase").numerals(title)
  end
  local noted = type(b.series) == "table" and b.series[1]
  local apart = type(noted) == "string" and type(b.series[2]) == "string" and b.series[2]:match("^%s*[vVnN]%a*%.?%s*%d+%s*$")
  if apart then noted = noted .. " " .. apart end
  if type(noted) ~= "string" and under and under:find("%a") then noted = under end
  if not series and type(noted) == "string" and noted:find("%a") then
    local name, number = noted:match("^(.-)%s*[;,:]?%s*%-*%s*[vVnNoO.#]*%s*(%d+)%s*$")
    if not (name and #name > 3) then name, number = noted:gsub("[%s;,:%-]+$", ""), nil end
    series, series_index = require("lulib._titlecase").apply(stringx.strip(name)), number
  end
  local names = {}
  for _, a in ipairs(type(b.authors) == "table" and b.authors or {}) do
    if type(a.name) == "string" then names[#names + 1] = forename_first((a.name:gsub("(%l%l)%.$", "%1"))) end
  end
  -- an edition with no authors of its own often says so in words: "[by] J.-P. Serre."
  if #names == 0 and type(b.by_statement) == "string" then
    local said = b.by_statement:gsub("^%s*%[?[Bb]y%]?%s+", ""):gsub("[%.,;%s]+$", "")
    local nm = require "lulib._names"
    for _, person in ipairs(nm.split(said)) do
      if not nm.never(person) then names[#names + 1] = nm.titlecase(person) end
    end
  end
  local pub = type(b.publishers) == "table" and b.publishers[1]
  local date
  if type(b.publish_date) == "string" then
    local year = b.publish_date:match("%f[%d](%d%d%d%d)%f[%D]")
    local month, day = b.publish_date:match("^(%a+)%s+(%d+),")
    date = year
    if year and month and MONTHS[month:lower()] then date = ("%s-%02d-%02d"):format(year, MONTHS[month:lower()], tonumber(day)) end
  end
  local class, tag = type(b.classifications) == "table" and b.classifications or {}, nil
  local taxonomy = require "lulib._taxonomy"
  for _, lcc in ipairs(type(class.lc_classifications) == "table" and class.lc_classifications or {}) do
    tag = tag or taxonomy.from_lcc(lcc)
  end
  for _, dewey in ipairs(type(class.dewey_decimal_class) == "table" and class.dewey_decimal_class or {}) do
    tag = tag or taxonomy.from_dewey(dewey)
  end
  return {
    title = title, authors = #names > 0 and table.concat(names, " & ") or nil,
    publisher = type(pub) == "table" and pub.name or nil, pubdate = date, series = series, series_index = series_index,
    tags = tag, pages = tonumber(b.number_of_pages),
  }
end

-- The Books API accepts comma-separated bibkeys and omits unknown keys.
-- https://openlibrary.org/dev/docs/api/books
-- https://openlibrary.org/developers/api (cache, identify, use dumps for bulk access)
service.define("openlibrary", {
  ident = "isbn", pace = 2, hold = 300, batch = 20,
  request = function(keys, mail)
    local bibkeys, wanted = {}, {}
    for i, key in ipairs(keys) do
      bibkeys[i] = "ISBN:" .. encode(key)
      wanted["ISBN:" .. key] = key
    end
    local body, code, retry = net().get("https://openlibrary.org/api/books?bibkeys="
      .. table.concat(bibkeys, ",") .. "&format=json&jscmd=data", mail)
    if not body then return nil, code end
    -- This is a collection endpoint: a missing route is not a missing ISBN.
    if code == 404 then return nil, "HTTP 404 from Open Library Books API" end
    local answer, err, hold = status(body, code, retry)
    if answer == nil then return nil, err, hold end
    local data = decode(answer)
    if not data then return unreadable("Open Library") end
    for bibkey, book in pairs(data) do
      if not wanted[bibkey] or not object(book) or not text(book.title)
          or not readable(M_openlibrary_fields, book) then return unreadable("Open Library") end
    end
    local out = {}
    for _, key in ipairs(keys) do
      local bibkey = "ISBN:" .. key
      out[key] = data[bibkey] and json.encode { [bibkey] = data[bibkey] } or false
    end
    return out
  end,
  record = function(answer)
    local _, b = next(json.decode(answer) or {})
    return M_openlibrary_fields(b or {})
  end,
})

local function xml_text(s)
  return stringx.strip((s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&apos;", "'"):gsub("&amp;", "&")
    :gsub("%s+", " ")))
end

--- What a dump's reader needs of the readers here.
service.openlibrary_fields = function(b) return M_openlibrary_fields(b) end

service.define("arxiv", {
  ident = "arxiv", pace = 5, hold = 1800, batch = 40,
  request = function(keys, mail)
    local url = "https://export.arxiv.org/api/query?max_results=" .. #keys .. "&id_list=" .. table.concat(keys, ",")
    local body, code, retry = net().get(url, mail)
    if not body then return nil, code end
    local answer, err, hold = status(body, code, retry)
    if answer == nil then return nil, err, hold end
    local out = {}
    for entry in (answer or ""):gmatch("<entry>(.-)</entry>") do
      local id = entry:match("<id>[^<]*/abs/([^<]-)v?%d*</id>")
      if id then out[id] = "<entry>" .. entry .. "</entry>" end
    end
    return out
  end,
  record = function(answer)
    local authors = {}
    for name in answer:gmatch("<author>%s*<name>(.-)</name>") do authors[#authors + 1] = xml_text(name) end
    local detex = require "lulib._detex"
    for i, name in ipairs(authors) do authors[i] = detex.plain(name) end
    local class = answer:match('<arxiv:primary_category[^>]-term="([^"]+)"')
    return {
      title = (detex.plain(xml_text(answer:match("<title>(.-)</title>") or ""))),
      authors = #authors > 0 and table.concat(authors, " & ") or nil,
      pubdate = answer:match("<published>(%d%d%d%d%-%d%d%-%d%d)") or answer:match("<published>(%d%d%d%d)"),
      tags = class and require("lulib._taxonomy").from_arxiv(class) or nil,
      pages = tonumber(answer:match("<arxiv:comment[^>]*>.-(%d+)%s+pages")),
    }
  end,
})
