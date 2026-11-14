--- Reads arXiv Atom feeds and cached entries with namespace-aware XML parsing.
-- Internal to the packaged arXiv service. LuaExpat is loaded only when needed;
-- parsing never waits, and each parser closes before returning or raising.
-- @library net._arxiv
local M = {}
local ATOM = "http://www.w3.org/2005/Atom"
local ARXIV = "http://arxiv.org/schemas/atom"
local SEARCH = "http://a9.com/-/spec/opensearch/1.1/"
local SEP = "|"

local function fail(reason) error("unreadable reply from arXiv: " .. reason, 0) end
local function strip(value) return (value:gsub("%s+", " "):match("^%s*(.-)%s*$")) end

-- https://lunarmodules.github.io/luaexpat/manual.html
-- Namespace expansion handles default namespaces and arbitrary prefixes alike.
local function dependency()
  local loaded, lxp = pcall(require, "lxp")
  if not loaded then
    return nil, "arXiv XML parsing needs LuaExpat (lxp); install luaexpat with LuaRocks for " .. _VERSION
  end
  return lxp
end

--- Checks for the XML parser before sending an HTTP request.
-- @treturn boolean|nil true when LuaExpat can load, or nil and an installation hint
-- @treturn[opt] string missing dependency message
function M.available()
  local lxp, why = dependency()
  return lxp and true or nil, why
end

local function parse(xml)
  local lxp, why = dependency()
  if not lxp then error(why, 0) end
  local root, stack = nil, {}
  local parser = lxp.new({
    StartElement = function(_, name, attrs)
      if #stack >= 64 then fail("XML nesting is too deep") end
      local node = { tag = name, attr = attrs }
      if #stack == 0 then root = node else table.insert(stack[#stack], node) end
      stack[#stack + 1] = node
    end,
    EndElement = function() stack[#stack] = nil end,
    CharacterData = function(_, value)
      if #stack > 0 then table.insert(stack[#stack], value) end
    end,
    -- Atom metadata does not need document types, custom entities or external IO.
    StartDoctypeDecl = function() fail("unexpected document type") end,
    ExternalEntityRef = function() fail("unexpected external entity") end,
  }, SEP)
  local cleanup <close> = setmetatable({}, { __close = function(_, err)
    if err then parser:stop() end
    -- close frees the parser but may repeat an XML error; keep its original cause.
    local ok, why = pcall(parser.close, parser)
    if not ok and not err then error(why, 0) end
  end })
  local ok, why = parser:parse(xml)
  if not ok then fail(tostring(why)) end
  ok, why = parser:parse() -- finalization detects truncated documents
  if not ok then fail(tostring(why)) end
  return root
end

local function children(node, name)
  local out = {}
  for _, child in ipairs(node) do
    if type(child) == "table" and child.tag == name then out[#out + 1] = child end
  end
  return out
end

local function one(node, name, required)
  local found = children(node, name)
  if #found > 1 or required and #found ~= 1 then fail("missing or duplicate " .. name) end
  return found[1]
end

local function content(node)
  if not node then return nil end
  local out = {}
  for _, child in ipairs(node) do
    if type(child) ~= "string" then fail("unexpected markup in " .. node.tag) end
    out[#out + 1] = child
  end
  return strip(table.concat(out))
end

local function value(node, name, required) return content(one(node, name, required)) end

local function fields(entry)
  local detex = require "lulib._detex"
  local authors = {}
  for _, author in ipairs(children(entry, ATOM .. SEP .. "author")) do
    local name = value(author, ATOM .. SEP .. "name", true)
    if name ~= "" then authors[#authors + 1] = detex.plain(name) end
  end
  local category = one(entry, ARXIV .. SEP .. "primary_category")
  local published = value(entry, ATOM .. SEP .. "published")
  local comment = value(entry, ARXIV .. SEP .. "comment")
  local title = value(entry, ATOM .. SEP .. "title")
  return {
    title = title and detex.plain(title) or nil,
    authors = #authors > 0 and table.concat(authors, " & ") or nil,
    pubdate = published and (published:match("^(%d%d%d%d%-%d%d%-%d%d)") or published:match("^%d%d%d%d$")) or nil,
    tags = category and category.attr.term and require("lulib._taxonomy").from_arxiv(category.attr.term) or nil,
    pages = comment and tonumber(comment:match("(%d+)%s+pages")) or nil,
  }
end

local function escape(value)
  return (value:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

-- A cached entry must carry namespaces inherited from the original feed.
-- Keep all entry metadata, including extensions the current reader ignores.
local function serialize(entry)
  local namespaces, next_prefix = { [ATOM] = "atom", [ARXIV] = "arxiv",
    ["http://www.w3.org/XML/1998/namespace"] = "xml" }, 0
  local function name(expanded)
    local uri, localname = expanded:match("^(.-)|(.+)$")
    if not uri then return expanded end
    if not namespaces[uri] then next_prefix = next_prefix + 1; namespaces[uri] = "ns" .. next_prefix end
    return namespaces[uri] .. ":" .. localname
  end
  local function element(node)
    local tag, attrs, body = name(node.tag), {}, {}
    for key, val in pairs(node.attr) do
      if type(key) == "string" then attrs[#attrs + 1] = " " .. name(key) .. '="' .. escape(val) .. '"' end
    end
    table.sort(attrs)
    for _, child in ipairs(node) do
      body[#body + 1] = type(child) == "string" and escape(child) or element(child)
    end
    return "<" .. tag .. table.concat(attrs) .. ">" .. table.concat(body) .. "</" .. tag .. ">"
  end
  local xml, declarations = element(entry), {}
  for uri, prefix in pairs(namespaces) do
    if prefix ~= "xml" then declarations[#declarations + 1] = ' xmlns:' .. prefix .. '="' .. escape(uri) .. '"' end
  end
  table.sort(declarations)
  return (xml:gsub("^<atom:entry", function(tag) return tag .. table.concat(declarations) end, 1))
end

local function count(feed, name)
  local raw = value(feed, SEARCH .. SEP .. name, true)
  if not raw:match("^%d+$") then fail("invalid " .. name) end
  local number = math.tointeger(tonumber(raw))
  if not number then fail("result count is too large") end
  return number
end

local function lookup(body, keys)
  local feed = parse(body)
  if not feed or feed.tag ~= ATOM .. SEP .. "feed" then fail("expected an Atom feed") end
  local entries = children(feed, ATOM .. SEP .. "entry")
  if count(feed, "totalResults") ~= #entries or count(feed, "startIndex") ~= 0
      or count(feed, "itemsPerPage") < #entries then fail("incomplete result list") end
  local wanted, out, seen = {}, {}, {}
  for _, key in ipairs(keys) do
    local base = require("mesr").canonical("arxiv", key)
    wanted[base] = wanted[base] or {}
    table.insert(wanted[base], key)
    out[key] = false
  end
  for _, entry in ipairs(entries) do
    local uri = value(entry, ATOM .. SEP .. "id", true)
    if uri:match("^https?://arxiv%.org/api/errors#") then fail("API error feed") end
    local id = uri:match("^https?://arxiv%.org/abs/([^%s?#]+)$")
    local base = id and require("mesr").canonical("arxiv", id)
    if not base or not wanted[base] or seen[id:lower()] then fail("unexpected or duplicate identifier") end
    seen[id:lower()] = true
    local record = fields(entry)
    local published = value(entry, ATOM .. SEP .. "published", true)
    if not record.title or record.title == "" or not record.authors
        or not published:match("^%d%d%d%d%-%d%d%-%d%dT") then fail("incomplete entry") end
    local cached, matched = serialize(entry), false
    for _, key in ipairs(wanted[base]) do
      if not key:lower():match("v%d+$") or key:lower() == id:lower() then
        if out[key] ~= false then fail("ambiguous identifier") end
        out[key], matched = cached, true
      end
    end
    if not matched then fail("unexpected article version") end
  end
  return out
end

--- Validates an id-list response and returns one self-contained XML entry per key.
-- https://info.arxiv.org/help/api/user-manual.html (id_list, paging and error feeds)
-- https://info.arxiv.org/help/api/tou.html (one connection; at least three seconds)
-- @tparam string body complete Atom response
-- @tparam {string,...} keys requested identifiers
-- @treturn table|nil answer map; false marks a missing record only in a complete feed
-- @treturn[opt] string failure; failures must not be cached as missing records
function M.lookup(body, keys)
  local ok, result = pcall(lookup, body, keys)
  if not ok then return nil, tostring(result) end
  return result
end

--- Reads a cached entry, including legacy unprefixed fragments.
-- @tparam string answer XML entry
-- @treturn table metadata fields; raises for malformed XML or an invalid entry root
function M.record(answer)
  local wrapper = '<cache xmlns="' .. ATOM .. '" xmlns:arxiv="' .. ARXIV .. '">' .. answer .. '</cache>'
  return fields(one(parse(wrapper), ATOM .. SEP .. "entry", true))
end

return M
