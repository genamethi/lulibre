--- Independent review proposals, decisions and accepted-value history.
-- Database operations are synchronous. Writes submit a confirmed snapshot to
-- the library and preserve decisions made while that submission waits.
-- @library wit
local bookman = require "bookman"
local mesr = require "mesr"
local sql = require "sql"
local sqlite3 = require "lsqlite3"
local store = require "store"
local trust = require "trust"
local json = require "dkjson"
local M = {}
local db
local writing = {}
setman.create("clear_on_stale_field", { default = true,
  help = "remove a book from a review when a selected field's live value changes" })
setman.create("clear_on_changed_identifier", { default = true,
  help = "remove a book from a review when any live identifier changes, including outside its selected fields" })
setman.create("field_history_limit", { default = 10,
  help = "accepted or manually entered values retained per book and field; FIFO, nonnegative integer" })
local function run(query, ...)
  if not db then
    -- Opening bookman's connection prepares and migrates the attached stores,
    -- including an explicitly configured pre-existing review database.
    bookman.get(0)
    db = sql.open(setman.get("path.witdb"), sqlite3.OPEN_READWRITE)
    evman.add("records_changed", function(ev)
      for _, review in ipairs(sql.run(db, "SELECT id FROM reviews")) do M.refresh(review.id, ev.ids and #ev.ids > 0 and ev.ids or nil) end
    end)
  end
  return sql.run(db, query, ...)
end
local function transaction(fn)
  run("BEGIN IMMEDIATE")
  local ok, err = pcall(fn)
  run(ok and "COMMIT" or "ROLLBACK")
  if not ok then error(err, 3) end
end
local function next_id(name)
  return run("UPDATE sequences SET value=value+1 WHERE name=? RETURNING value", name)[1].value
end
local function history_limit()
  local n = setman.get("field_history_limit")
  assert(math.tointeger(n) and n >= 0, "field_history_limit must be a nonnegative integer")
  return n
end
local function remember(book, field, value, source, review)
  run("INSERT OR IGNORE INTO field_history(book,field,value,source,review) VALUES(?,?,?,?,?)",
      book, field, value, source or "manual", review)
  run("DELETE FROM field_history WHERE book=? AND field=? AND id NOT IN"
      .. " (SELECT id FROM field_history WHERE book=? AND field=? ORDER BY id DESC LIMIT ?)",
      book, field, book, field, history_limit())
end

local function track_many(books, review)
  for first=1,#books,400 do
    local values,params={},{}
    for i=first,math.min(first+399,#books) do
      values[#values+1]="(?,?)";params[#params+1]=review;params[#params+1]=books[i]
    end
    run("INSERT OR IGNORE INTO review_books(review,book) VALUES "..table.concat(values,","),table.unpack(params))
  end
end

local function joined(list) return type(list) == "table" and table.concat(list, ",") or list end
local function row(id) return run("SELECT * FROM wits WHERE id=?", id)[1] end

--- The live library value. An identifier field returns only its type's value.
-- @tparam integer book book id
-- @tparam string field field name, including identifier:TYPE
function M.now(book, field)
  local kind = field:match("^identifier:(.+)")
  if field == "identifiers" then
    local b, values = bookman.get(book), {}
    for name, value in pairs(b and b.idents or {}) do values[#values + 1] = name .. ":" .. value end
    table.sort(values)
    return table.concat(values, "\n")
  end
  if not kind then return bookman.get(book, field) end
  local b = bookman.get(book)
  return b and b.idents and b.idents[kind] or ""
end

--- The current review, created on first use.
-- @treturn integer review id
function M.current()
  local r = run("SELECT id FROM reviews WHERE id NOT IN (SELECT review FROM review_roles) ORDER BY opened DESC,id DESC LIMIT 1")[1]
  if r then return r.id end
  return M.new()
end
--- Makes a review current without redirecting operations already running.
-- @tparam integer review review id
function M.open(review)
  run("UPDATE reviews SET opened=(SELECT MAX(opened)+1 FROM reviews) WHERE id=?", review)
  evman.post("proposed", {})
end
--- Creates and selects an empty review; returns its id.
-- @tparam[opt] string name display name
-- @treturn integer review id
function M.new(name)
  local id = next_id("review")
  run("INSERT INTO reviews(id,name,opened) VALUES (?,?,(SELECT COALESCE(MAX(opened),0)+1 FROM reviews))", id, name)
  return id
end
--- The persistent review used by the Sync workspace; does not select it as current.
function M.sync()
  local found = run("SELECT review FROM review_roles WHERE role='sync'")[1]
  if found and M.exists(found.review) then return found.review end
  local previous = M.current()
  local review = M.new("Sync")
  run("INSERT OR REPLACE INTO review_roles VALUES('sync',?)", review)
  M.open(previous)
  return review
end

--- Keeps Sync membership aligned with staged files; accepted values survive in history.
function M.sync_scope(books)
  local review = M.sync()
  local present, removed = {}, {}
  for _, book in ipairs(books) do present[book] = true end
  for _, book in ipairs(M.scope(review)) do if not present[book] then removed[#removed + 1] = book end end
  M.clear_books(review, removed)
  for _, book in ipairs(books) do M.track(book, review) end
  return review
end

--- Changes a review's name.
-- @tparam integer review review id
-- @tparam string name new display name
function M.name(review, name) run("UPDATE reviews SET name=? WHERE id=?", name, review) end

local function choice(book, field, review)
  return run("SELECT * FROM field_choices WHERE review=? AND book=? AND field=?",
      review or M.current(), book, field)[1] or { revision = 0 }
end
local function baseline(review, book, field, replace)
  local clause = replace and " ON CONFLICT(review,book,field) DO UPDATE SET live=excluded.live" or " ON CONFLICT(review,book,field) DO UPDATE SET live=COALESCE(review_fields.live,excluded.live)"
  run("INSERT INTO review_fields(review,book,field,live) VALUES (?,?,?,?)" .. clause,
      review, book, field, M.now(book, field) or "")
end
local function select_candidate(book, field, candidate, review)
  run("INSERT INTO field_choices(review,book,field,candidate,revision) VALUES (?,?,?,?,1)"
      .. " ON CONFLICT(review,book,field) DO UPDATE SET candidate=excluded.candidate,revision=revision+1",
      review, book, field, candidate)
  if candidate then
    run("INSERT OR IGNORE INTO review_arrivals SELECT ?,?,COALESCE(MAX(position),0)+1 FROM review_arrivals WHERE review=?",
        review, book, review)
    local w = row(candidate)
    remember(book, field, w.edited or w.value, w.source, w.origin_review or w.review)
  end
end
local function notify(book) evman.post("proposed", { book = book }) end
local function archive(review, book, field)
  -- The rank is membership metadata; content and ids remain immutable.
  run("UPDATE wits SET active=0,alt=-id WHERE review=? AND book=? AND (? IS NULL OR field=? OR (?='identifiers' AND field LIKE 'identifier:%')) AND active=1",
      review, book, field, field, field)
end
local function insert(review, book, w, alt, active)
  if not w.hidden then
    run("INSERT OR IGNORE INTO review_arrivals SELECT ?,?,COALESCE(MAX(position),0)+1 FROM review_arrivals WHERE review=?", review, book, review)
  end
  local id = next_id("candidate")
  if not active then alt = -id end
  run("INSERT INTO wits(id,review,book,field,value,source,alt,score,agree,disagree,file,start,stop,ts,hidden,op,active,origin_review,origin_candidate)"
      .. " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,strftime('%s','now'),?,?,?,?,?)",
      id, review, book, w.field, w.value, w.source or "manual", alt, w.score, joined(w.agree), joined(w.disagree),
      w.file, w.start, w.stop, w.hidden and w.hidden ~= 0 and 1 or 0, w.op, active and 1 or 0, w.origin_review, w.origin_candidate)
  return id
end

--- Returns whether the review exists.
-- @tparam integer review review id
-- @treturn boolean
function M.exists(review) return run("SELECT id FROM reviews WHERE id=?", review)[1] ~= nil end
--- Registers a book in the captured generation scope.
-- @tparam integer book book id
-- @tparam integer review destination review id
function M.track(book, review)
  if not M.available(review, book) then return end
  run("INSERT OR IGNORE INTO review_books VALUES (?,?)", review, book)
end
--- Registers a captured scope in one transaction, with bounded SQL parameter groups.
function M.track_many(books, review)
  transaction(function() track_many(books,review) end)
end

--- Review ids that requested generation or enrichment for a book.
-- @tparam integer book book id
-- @treturn table rows containing review ids as id
function M.targets(book)
  return run("SELECT b.review AS id FROM review_books b JOIN reviews r ON r.id=b.review WHERE b.book=?", book)
end
--- Saves or reads a review's captured generation settings as a detached table.
-- Passing settings replaces the snapshot. Returns nil when none was captured.
-- @tparam integer review review id
-- @tparam[opt] table settings replace saved generation choices; omitted to read
-- @treturn table|nil detached settings snapshot, or nil if none was saved
function M.context(review, settings)
  if settings then
    local encoded, err = json.encode(settings)
    assert(encoded, err)
    run("INSERT OR REPLACE INTO review_context VALUES (?,?)", review, encoded)
  end
  local r = run("SELECT settings FROM review_context WHERE review=?", review)[1]
  if r then
    local settings, _, err = json.decode(r.settings)
    assert(settings, err)
    if settings.decided then
      local decided = {}
      for book, fields in pairs(settings.decided) do decided[tonumber(book) or book] = fields end
      settings.decided = decided
    end
    return settings
  end
end

--- Replaces active contributions for a book. Accepted candidates are retained.
-- `only`, when supplied, restricts replacement to those field names.
-- @tparam integer book book id
-- @tparam table wits candidates in rank order, each with field, value and source
-- @tparam[opt] integer review destination review; defaults to current
-- @tparam[opt] table only set of field names to replace
function M.set(book, wits, review, only)
  review = review or M.current()
  if not M.exists(review) or not M.available(review, book) then return end
  M.refresh(review, {book})
  if not M.available(review, book) then return end
  M.track(book, review)
  transaction(function()
    local rewrites = run("SELECT * FROM wits WHERE review=? AND book=? AND active=1 AND op IS NOT NULL", review, book)
    local fields = {}
    if only then
      for field in pairs(only) do fields[field] = true; archive(review, book, field) end
    else
      for _, f in ipairs(run("SELECT field FROM review_fields WHERE review=? AND book=?", review, book)) do fields[f.field] = true end
      archive(review, book)
    end
    local ranks, taken = {}, {}
    local function add(w)
      if only and not only[w.field] and not (only.identifiers and w.field:match("^identifier:")) then return end
      fields[w.field] = true
      ranks[w.field] = (ranks[w.field] or 0) + 1
      insert(review, book, w, ranks[w.field], true)
      taken[w.field .. "\0" .. w.value] = true
    end
    for _, w in ipairs(rewrites) do add(w) end
    for _, w in ipairs(wits) do if not taken[w.field .. "\0" .. w.value] then add(w) end end
    for field in pairs(fields) do baseline(review, book, field) end
    run("DELETE FROM wits WHERE review=? AND book=? AND active=0 AND id NOT IN"
        .. " (SELECT candidate FROM field_choices WHERE candidate IS NOT NULL)", review, book)
  end)
  notify(book)
end

--- Adds later witnesses without reordering or retiring existing contributions.
-- Equal content/provenance reuses its candidate id and rank. Existing visibility,
-- decisions and field baselines survive; newly visible witnesses append.
-- @tparam integer book book id
-- @tparam table wits ranked candidates, as for set
-- @tparam[opt] integer review captured destination; defaults to current
function M.extend(book, wits, review)
  review = review or M.current()
  if not M.exists(review) or not M.available(review, book) then return end
  M.refresh(review, {book})
  if not M.available(review, book) then return end
  M.track(book, review)
  local function identity(w)
    local parts = {}
    for _, key in ipairs { "field", "value", "source", "file", "start", "stop", "op" } do
      local value = tostring(key == "source" and (w[key] or "manual") or w[key]); parts[#parts + 1] = #value .. ":" .. value
    end
    return table.concat(parts, "|")
  end
  transaction(function()
    local have, ranks, memberships = {}, {}, {}
    for _, f in ipairs(run("SELECT field FROM review_fields WHERE review=? AND book=?", review, book)) do memberships[f.field] = true end
    for _, w in ipairs(run("SELECT * FROM wits WHERE review=? AND book=? AND active=1 ORDER BY alt,id", review, book)) do
      have[identity(w)] = w
      ranks[w.field] = math.max(ranks[w.field] or 0, w.alt)
    end
    for _, w in ipairs(wits) do
      local previous = have[identity(w)]
      if previous then
        previous.hidden = (previous.hidden == 0 or not w.hidden or w.hidden == 0) and 0 or 1
        run("UPDATE wits SET score=?,agree=?,disagree=?,hidden=? WHERE id=?", w.score, joined(w.agree), joined(w.disagree),
          previous.hidden, previous.id)
      else
        ranks[w.field] = (ranks[w.field] or 0) + 1
        local id = insert(review, book, w, ranks[w.field], true)
        have[identity(w)] = { id = id, hidden = w.hidden and w.hidden ~= 0 and 1 or 0 }
      end
      if not memberships[w.field] then baseline(review, book, w.field); memberships[w.field] = true end
    end
  end)
  notify(book)
end

--- Adds a rewrite contribution at the front of its field's suggestions.
-- @tparam integer book book id
-- @tparam table w candidate with field, value and source
-- @tparam[opt] integer review destination review; defaults to current
function M.add(book, w, review)
  review = review or M.current()
  transaction(function()
    local previous = run("SELECT * FROM wits WHERE review=? AND book=? AND field=? AND active=1 ORDER BY alt", review, book, w.field)
    archive(review, book, w.field)
    local copy = {}; for k, v in pairs(w) do copy[k] = v end
    copy.op = copy.op or "set"
    copy.score = copy.score or 1
    insert(review, book, copy, 1, true)
    local n = 1
    for _, old in ipairs(previous) do
      if old.value ~= w.value then n = n + 1; insert(review, book, old, n, true) end
    end
    baseline(review, book, w.field)
  end)
  notify(book)
  return true
end

--- Retires unselected metadata sources in one review; accepted references remain valid.
function M.filter_sources(review, allowed)
  if not allowed then return end
  transaction(function()
    for name in pairs(require("net").services) do
      if not allowed[name] then
        run("UPDATE wits SET active=0,alt=-id WHERE review=? AND source=? AND active=1",review,name)
      end
    end
  end)
  notify()
end

--- The accepted candidate and decision revision within one review.
-- @tparam integer book
-- @tparam string field
-- @tparam[opt] integer review defaults to current
-- @treturn table|nil candidate
-- @treturn integer revision
function M.accepted(book, field, review)
  local c = choice(book, field, review)
  return c.candidate and row(c.candidate), c.revision
end

local function accept_candidate(w, value, review)
  review = review or w.review
  local id = w.id
  if review ~= w.review or value ~= nil and value ~= w.value then
    local copy
    if value ~= nil and value ~= w.value then
      copy = {field=w.field, value=value, source="manual", op="set"}
    else
      copy = {}; for k, v in pairs(w) do copy[k] = v end
      copy.value = w.edited or w.value
      copy.origin_review, copy.origin_candidate = w.origin_review or w.review, w.origin_candidate or w.id
    end
    id = insert(review, w.book, copy, -1, false)
  end
  run("UPDATE wits SET decision=NULL WHERE id=?", id)
  run("DELETE FROM review_rejections WHERE review=? AND candidate=?", review, w.id)
  select_candidate(w.book, w.field, id, review)
  baseline(review, w.book, w.field)
end

--- Accepts a candidate in the specified review, optionally with a manual value.
-- @tparam integer id candidate id
-- @tparam[opt] string value replacement value
-- @tparam[opt] integer review defaults to candidate's review
-- @treturn boolean|nil success
function M.accept(id, value, review)
  local w = row(id)
  if not w then return nil, "no proposal " .. tostring(id) end
  transaction(function() accept_candidate(w, value, review) end)
  notify(w.book)
  return true
end

--- Accepts captured displayed candidates together.
function M.accept_many(candidates, review)
  transaction(function()
    for _, candidate in ipairs(candidates) do
      accept_candidate(assert(row(candidate.id), "proposal disappeared before acceptance"), candidate.edited, review)
    end
  end)
  notify()
  return #candidates
end

--- Rejects candidates in this review without changing another review's decisions.
function M.reject_many(candidates, review)
  transaction(function()
    for _, candidate in ipairs(candidates) do
      local w = row(candidate.id)
      if w then
        local owner = review or w.review
        if owner == w.review then run("UPDATE wits SET decision='reject' WHERE id=?", w.id)
        else run("INSERT OR IGNORE INTO review_rejections VALUES(?,?)", owner, w.id) end
        local accepted = M.accepted(w.book, w.field, owner)
        if accepted and (accepted.id == w.id or accepted.origin_candidate == w.id) then
          select_candidate(w.book, w.field, nil, owner)
        end
      end
    end
  end)
  notify()
  return #candidates
end

--- Rejects one candidate in the specified review.
function M.reject(id, review)
  local w = row(id)
  if not w then return nil, "no proposal " .. tostring(id) end
  M.reject_many({w}, review)
  return true
end

--- Clears this review's acceptance and rejection for a field.
function M.unmark(id, review)
  local w = row(id)
  if not w then return nil, "no proposal " .. tostring(id) end
  review = review or w.review
  transaction(function()
    select_candidate(w.book, w.field, nil, review)
    run("UPDATE wits SET decision=NULL WHERE review=? AND book=? AND field=?", review, w.book, w.field)
    run("DELETE FROM review_rejections WHERE review=? AND candidate IN (SELECT id FROM wits WHERE book=? AND field=?)",
        review, w.book, w.field)
  end)
  notify(w.book)
  return true
end

--- Selected fields in a review, with captured live values.
-- @tparam[opt] integer review review id; defaults to current
-- @tparam[opt] table books restrict membership reads
-- @treturn table rows with review, book, field and live
function M.fields(review, books)
  if not books then return run("SELECT * FROM review_fields WHERE review=? ORDER BY book,field", review or M.current()) end
  local out = {}
  for first=1,#books,400 do
    local marks, args = {}, {review or M.current()}
    for i=first,math.min(first+399,#books) do marks[#marks+1]="?";args[#args+1]=books[i] end
    for _, field in ipairs(run("SELECT * FROM review_fields WHERE review=? AND book IN (" .. table.concat(marks,",")
        .. ") ORDER BY book,field", table.unpack(args))) do out[#out+1]=field end
  end
  return out
end

local function read(books, o)
  o = o or {}; local review = o.review or M.current()
  local out, order, selected = {}, {}, {}
  if books then
    for _, book in ipairs(books) do
      assert(math.tointeger(book), "review book ids must be integers")
      if not selected[book] then order[#order + 1] = book; selected[book] = true end
    end
    if #order == 0 then return out, {} end
  end
  local function chunk(ids)
    local where, args = "f.review=?", { review }
    if ids then
      local marks = {}; for _, book in ipairs(ids) do marks[#marks + 1] = "?"; args[#args + 1] = book end
      where = where .. " AND f.book IN (" .. table.concat(marks, ",") .. ")"
    end
    local members = run("SELECT f.*,c.candidate,COALESCE(c.revision,0) AS choice_revision FROM review_fields f"
      .. " LEFT JOIN field_choices c ON c.review=f.review AND c.book=f.book AND c.field=f.field WHERE " .. where .. " ORDER BY f.book,f.field",
      table.unpack(args))
    local grouped = {}
    for _, f in ipairs(members) do
      -- Older memberships acquire their baseline once, as get did before bulk reads.
      if f.live == nil then
        baseline(review, f.book, f.field)
        f.live = M.now(f.book, f.field) or ""
      end
      grouped[f.book] = grouped[f.book] or {}
      grouped[f.book][f.field] = { member = f, alts = {} }
    end
    local values = {}; for i, value in ipairs(args) do values[i] = value end
    values[#values + 1], values[#values + 2], values[#values + 3] = o.deep and 1 or 0, o.deep and 1 or 0, review
    local candidates = run("SELECT w.*,r.name AS review_name FROM review_fields f"
      .. " JOIN wits w ON w.book=f.book AND w.field=f.field LEFT JOIN reviews r ON r.id=w.review"
      .. " LEFT JOIN field_choices c ON c.review=f.review AND c.book=f.book AND c.field=f.field WHERE " .. where
      .. " AND NOT EXISTS(SELECT 1 FROM review_rejections x WHERE x.review=f.review AND x.candidate=w.id)"
      .. " AND ((w.active=1 AND (? OR w.hidden=0) AND (? OR COALESCE(w.decision,'')<>'reject')) OR w.id=c.candidate"
      .. " OR EXISTS(SELECT 1 FROM field_choices other WHERE other.candidate=w.id))"
      .. " AND (w.review=f.review OR EXISTS(SELECT 1 FROM wits own WHERE own.review=f.review AND own.book=f.book"
      .. " AND own.field=f.field AND own.active=1 AND own.hidden=0 AND COALESCE(own.decision,'')<>'reject'))"
      .. " ORDER BY f.book,f.field,(w.review=?) DESC,w.review,w.alt,w.id", table.unpack(values))
    for _, alt in ipairs(candidates) do
      local f = grouped[alt.book][alt.field]
      if alt.id == f.member.candidate then
        local accepted = {}; for key, value in pairs(alt) do if key ~= "review_name" then accepted[key] = value end end
        f.accepted, alt.decision = accepted, "accept"
      end
      if alt.active == 1 and alt.review == review and not f.proposed then f.proposed = alt end
      f.alts[#f.alts + 1] = alt
    end
    for _, f in ipairs(members) do
      local field = grouped[f.book][f.field]
      if field.proposed or field.accepted or o.deep then
        if field.accepted and field.accepted.origin_candidate then
          local origin_present = false
          for _, alt in ipairs(field.alts) do if alt.id == field.accepted.origin_candidate then origin_present = true end end
          if origin_present then
            for i = #field.alts, 1, -1 do if field.alts[i].id == field.accepted.id then table.remove(field.alts, i) end end
          end
        end
        local current = (o.now or M.now)(f.book, f.field) or ""
        if #field.alts == 0 then field.alts[1] = { field = f.field, value = current, source = "live", live = true } end
        if not out[f.book] then
          out[f.book] = {}
          if not books then order[#order + 1] = f.book end
        end
        out[f.book][#out[f.book] + 1] = { field = f.field, alts = field.alts, proposed = field.proposed,
          accepted = field.accepted, revision = f.choice_revision, current = current,
          stale = f.live ~= current }
      end
    end
  end
  if books then
    -- Keep below SQLite's parameter limit, including on older installations.
    for first = 1, #order, 400 do
      local ids = {}; for i = first, math.min(#order, first + 399) do ids[#ids + 1] = order[i] end
      chunk(ids)
    end
  else chunk() end
  local visible = {}; for _, book in ipairs(order) do if out[book] then visible[#visible + 1] = book end end
  return out, visible
end

--- A review’s fields, with other reviews’ alternatives only for its proposed fields.
-- Each field has proposed (this review), accepted (this review), current, stale and
-- alts. Other reviews' alternatives retain review and review_name.
-- @tparam integer book book id
-- @tparam[opt] table o review, deep and optional now(book, field) live reader
-- @treturn table fields containing alternatives, accepted choice and revision
function M.get(book, o)
  return (read({book}, o))[book] or {}
end

--- Every visible field in a review, grouped by book, plus the book order.
-- Uses bulk membership/candidate queries, in chunks of at most 400 requested books.
-- @tparam[opt] table o review, deep, optional books in captured order, and optional
-- now(book, field) live-value reader (defaults to wit.now); rows include current
-- @treturn table fields keyed by book id
-- @treturn table book ids in display order
function M.all(o) return read(o and o.books, o) end

--- Captured review membership, including books with no visible proposals.
-- @tparam[opt] integer review defaults to current
-- @treturn table book ids in stable numeric order
function M.scope(review)
  review = review or M.current()
  local out = {}
  for _, row in ipairs(run("SELECT book FROM review_books WHERE review=? UNION SELECT book FROM review_fields WHERE review=? ORDER BY book", review, review)) do
    out[#out + 1] = row.book
  end
  return out
end

--- One review's metadata without calculating every review's counts.
-- @tparam integer review
-- @treturn table|nil review row
function M.info(review) return run("SELECT * FROM reviews WHERE id=?", review)[1] end

--- The books with visible fields in a review.
-- @tparam[opt] table o options as for get
-- @treturn table book ids
function M.books(o)
  o = o or {}
  local books = {}
  for _, b in ipairs(run("SELECT DISTINCT f.book FROM review_fields f LEFT JOIN field_choices c ON c.review=f.review AND c.book=f.book AND c.field=f.field"
      .. " WHERE f.review=? AND (? OR c.candidate IS NOT NULL OR EXISTS(SELECT 1 FROM wits w WHERE w.review=f.review"
      .. " AND w.book=f.book AND w.field=f.field AND w.active=1 AND w.hidden=0 AND COALESCE(w.decision,'')<>'reject'))"
      .. " ORDER BY COALESCE((SELECT position FROM review_arrivals a WHERE a.review=f.review AND a.book=f.book),9223372036854775807),f.book", o.review or M.current(), o.deep and 1 or 0)) do
    books[#books + 1] = b.book
  end
  return books
end
--- Counts across the complete review, independently of displayed batches.
-- Unresolved fields have proposals but no review-local accepted candidate.
function M.summary(review)
  local out = run([[WITH visible AS (
    SELECT f.book,f.field,c.candidate,SUM(CASE WHEN w.active=1 THEN 1 ELSE 0 END) AS proposals
    FROM review_fields f LEFT JOIN field_choices c ON c.review=f.review AND c.book=f.book AND c.field=f.field
    LEFT JOIN wits w ON w.book=f.book AND w.field=f.field
      AND w.review=f.review AND ((w.active=1 AND w.hidden=0 AND COALESCE(w.decision,'')<>'reject') OR w.id=c.candidate)
    WHERE f.review=? AND (c.candidate IS NOT NULL OR EXISTS (
      SELECT 1 FROM wits own WHERE own.review=f.review AND own.book=f.book
        AND own.field=f.field AND own.active=1 AND own.hidden=0 AND COALESCE(own.decision,'')<>'reject'))
    GROUP BY f.book,f.field
  ) SELECT COUNT(DISTINCT book) AS books,COALESCE(SUM(proposals),0) AS proposals,
    COUNT(*) AS fields,COALESCE(SUM(candidate IS NOT NULL),0) AS accepted,
    COALESCE(SUM(candidate IS NULL),0) AS unresolved FROM visible]],review)[1]
  out.submitted = run("SELECT COUNT(*) AS n FROM (SELECT book FROM review_books WHERE review=? UNION SELECT book FROM review_fields WHERE review=?)",review,review)[1].n
  return out
end

--- Reviews with counts of visible books and review-local accepted fields.
-- @treturn table reviews with books and marked counts
function M.reviews()
  M.current()
  local list = run("SELECT * FROM reviews WHERE id NOT IN (SELECT review FROM review_roles) ORDER BY opened DESC,id DESC")
  for _, r in ipairs(list) do
    r.books = #M.books { review = r.id }
    r.marked = run("SELECT COUNT(*) AS n FROM review_fields f JOIN field_choices c ON c.review=f.review AND c.book=f.book AND c.field=f.field"
                  .. " WHERE f.review=? AND c.candidate IS NOT NULL", r.id)[1].n
  end
  return list
end
--- Discards a review and its decisions; accepted values remain in history.
-- @tparam integer review review id
function M.discard(review)
  transaction(function()
    run("DELETE FROM wits WHERE review=?", review)
    run("DELETE FROM field_choices WHERE review=?", review)
    run("DELETE FROM review_guards WHERE review=?", review)
    run("DELETE FROM review_rejections WHERE review=? OR candidate NOT IN (SELECT id FROM wits)", review)
    run("DELETE FROM review_fields WHERE review=?", review)
    run("DELETE FROM review_context WHERE review=?", review)
    run("DELETE FROM review_books WHERE review=?", review)
    run("DELETE FROM review_arrivals WHERE review=?", review)
    run("DELETE FROM review_roles WHERE review=?", review)
    run("DELETE FROM reviews WHERE id=?", review)
  end)
  notify()
end

local function change(w)
  local field, kind = trust.field(w.field), w.field:match("^identifier:(.+)")
  local function wire(v) return kind and v and kind .. ":" .. v or v end
  local value = w.edited or w.value
  if w.decision == "reject" then value = nil end
  return { book = w.book, field = field, value = wire(value), proposal = w.id, proposed = wire(w.value),
           source = w.source, op = w.op or (field == "identifiers" or field == "tags") and "add" or "set" }
end
--- Snapshots accepted values for this review's fields, optionally limited to books.
-- Pass the returned snapshot to write after confirming its exact field count.
-- @tparam[opt] integer review review id; defaults to current
-- @tparam[opt] table books book ids to include; omitted for all review fields
-- @treturn table snapshot; fields contains the exact submitted candidates
function M.prepare(review, books)
  review = review or M.current()
  local allowed; if books then allowed = {}; for _, b in ipairs(books) do allowed[b] = true end end
  M.refresh(review)
  local snapshot = { review = review, fields = {} }
  for _, f in ipairs(M.fields(review)) do
    if not allowed or allowed[f.book] then
      local w, revision = M.accepted(f.book, f.field, review)
      if not w then
        w = run("SELECT * FROM wits WHERE review=? AND book=? AND field=? AND active=1 AND decision='reject' ORDER BY alt LIMIT 1",
                review, f.book, f.field)[1]
      end
      if w then snapshot.fields[#snapshot.fields + 1] = { candidate = w, revision = revision, ceiling = run("SELECT COALESCE(MAX(id),0) AS id FROM wits")[1].id } end
    end
  end
  return snapshot
end
--- Writes a snapshot, or the accepted choices for a review. Waits for the store.
-- Completion clears only submitted revisions; newer choices survive. Returns
-- batch id and submitted field count, or nil and the store's error.
-- @tparam[opt] integer|table review review id or prepared snapshot; defaults to current review
-- @tparam[opt] table books book ids; only used when preparing from a review id
function M.write(review, books)
  local snapshot = type(review) == "table" and review or M.prepare(review, books)
  if #snapshot.fields == 0 then return 0, 0 end
  if writing[snapshot.review] then return nil, "A write is already running for this review." end
  local stale = {}
  for _, group in ipairs(M.stale(snapshot)) do
    stale[group.book] = group
    if not (snapshot.allow_stale and snapshot.allow_stale[group.book]) then
      return nil, "Stale books require confirmation before writing."
    end
  end
  for book, approved in pairs(snapshot.allow_stale or {}) do
    local group = stale[book]
    if not group or group.live ~= approved then
      return nil, "Live values changed. Review the write again for fresh confirmation."
    end
  end
  for _, f in ipairs(snapshot.fields) do
    local w = f.candidate
    if not M.available(snapshot.review, w.book) or
        not run("SELECT 1 FROM wits WHERE id=? AND review=? AND book=?", w.id, snapshot.review, w.book)[1] then
      return nil, "A selected proposal was removed from this review. Review the write again."
    end
  end
  if snapshot.from_review then
    transaction(function()
      for _, f in ipairs(snapshot.fields) do
        local w = f.candidate
        run("UPDATE wits SET decision=NULL WHERE id=?", w.id)
        w.decision, w.edited = nil, nil
        select_candidate(w.book, w.field, w.id, snapshot.review)
        f.revision = choice(w.book, w.field, snapshot.review).revision
        baseline(snapshot.review, w.book, w.field)
      end
    end)
  end
  local changes = {}
  for i, f in ipairs(snapshot.fields) do changes[i] = change(f.candidate) end
  writing[snapshot.review] = true
  local release <close> = setmetatable({}, { __close = function() writing[snapshot.review] = nil end })
  local batch, err = store.apply(changes, "review")
  if err then return nil, err end
  if M.exists(snapshot.review) then
    transaction(function()
      for _, f in ipairs(snapshot.fields) do
        local w = f.candidate
        local current = choice(w.book, w.field, snapshot.review)
        if M.available(snapshot.review, w.book) and current.revision == f.revision
            and (current.candidate == w.id or w.decision == "reject" and not current.candidate) then
          select_candidate(w.book, w.field, nil, snapshot.review)
          run("UPDATE wits SET active=0,alt=-id WHERE review=? AND book=? AND field=? AND active=1 AND id<=?",
              snapshot.review, w.book, w.field, f.ceiling)
          local newer = run("SELECT id FROM wits WHERE review=? AND book=? AND field=? AND active=1 LIMIT 1",
                            snapshot.review, w.book, w.field)[1]
          if not newer then baseline(snapshot.review, w.book, w.field, true) end
        end
      end
      for _, f in ipairs(snapshot.fields) do
        run("UPDATE review_guards SET identifiers=? WHERE review=? AND book=?",
            M.now(f.candidate.book,"identifiers"), snapshot.review, f.candidate.book)
      end
    end)
    local completed, seen = {}, {}
    for _, f in ipairs(snapshot.fields) do
      local book = f.candidate.book
      if not seen[book] then
        seen[book] = true
        local remaining = run("SELECT 1 FROM wits WHERE review=? AND book=? AND active=1 AND hidden=0"
            .. " AND COALESCE(decision,'')<>'reject' UNION ALL SELECT 1 FROM field_choices"
            .. " WHERE review=? AND book=? AND candidate IS NOT NULL LIMIT 1", snapshot.review, book, snapshot.review, book)[1]
        if not remaining then completed[#completed + 1] = book end
      end
    end
    M.clear_books(snapshot.review, completed)
  end
  for _, review in ipairs(run("SELECT id FROM reviews WHERE id<>?", snapshot.review)) do M.refresh(review.id) end
  notify()
  return batch, #snapshot.fields
end
--- Builds a write snapshot from this review's own suggestions, without selection.
-- @tparam integer review review id
-- @tparam[opt] table books book ids to include
-- @tparam[opt] boolean deep include hidden suggestions
-- @treturn table snapshot with from_review set; writing selects these candidates first
function M.prepare_from(review, books, deep)
  M.refresh(review)
  local allowed; if books then allowed = {}; for _, b in ipairs(books) do allowed[b] = true end end
  local snapshot = { review = review, fields = {}, from_review = true }
  for _, f in ipairs(M.fields(review)) do
    if not allowed or allowed[f.book] then
      local w = run("SELECT * FROM wits WHERE review=? AND book=? AND field=? AND active=1 AND (? OR hidden=0) ORDER BY alt LIMIT 1",
                    review, f.book, f.field, deep and 1 or 0)[1]
      if w then snapshot.fields[#snapshot.fields+1] = { candidate = w, ceiling = run("SELECT COALESCE(MAX(id),0) AS id FROM wits")[1].id } end
    end
  end
  return snapshot
end
--- Creates and accepts a manual value, including a blank string.
-- @tparam integer review review receiving the baseline
-- @tparam integer book book id
-- @tparam string field field name
-- @tparam string value manual text, including an intentional blank
-- @treturn boolean true
function M.manual(review, book, field, value)
  local id
  transaction(function()
    id = insert(review, book, { field=field, value=value, source="manual", op="set" },
      -1-run("SELECT COALESCE(MAX(id),0) AS id FROM wits")[1].id, false)
    select_candidate(book, field, id, review)
    baseline(review, book, field)
  end)
  notify(book)
  return true
end
--- Accepts this review's first active contribution for one field or all fields.
-- @tparam integer review review id
-- @tparam[opt] integer book restrict to one book
-- @tparam[opt] string field restrict to one field
-- @tparam[opt] table books restrict to these book ids
-- @tparam[opt] boolean deep include hidden suggestions
-- @treturn integer fields accepted
function M.select_review(review, book, field, books, deep)
  local n = 0
  local allowed; if books then allowed = {}; for _, b in ipairs(books) do allowed[b] = true end end
  for _, f in ipairs(M.fields(review)) do
    if (not allowed or allowed[f.book]) and (not book or book == f.book) and (not field or field == f.field) then
      local w = run("SELECT id FROM wits WHERE review=? AND book=? AND field=? AND active=1 AND (? OR hidden=0) ORDER BY alt LIMIT 1",
                    review, f.book, f.field, deep and 1 or 0)[1]
      if w then M.accept(w.id, nil, review); n = n + 1 end
    end
  end
  return n
end
local function live_change(review, field)
  local value = M.now(field.book, field.field) or ""
  if field.live == nil then baseline(review, field.book, field.field) end
  return field.live ~= nil and field.live ~= value, value
end

--- Lists selected fields whose live value changed since this review.
-- @tparam[opt] integer review review id; defaults to current
-- @tparam[opt] table books restrict checks to these books
-- @treturn table changed field memberships
function M.changed(review, books)
  local out = {}
  for _, f in ipairs(M.fields(review, books)) do
    if live_change(review, f) then out[#out + 1] = f end
  end
  return out
end
--- Clears books with stale fields; accepted values remain in history.
-- @tparam integer review review id
-- @treturn integer books removed
function M.drop_changed(review)
  local books, seen = {}, {}
  for _, f in ipairs(M.changed(review)) do
    if not seen[f.book] then books[#books + 1] = f.book; seen[f.book] = true end
  end
  M.clear_books(review, books)
  return #books
end
--- Removes contributions already equal to the live record, unless accepted.
-- @tparam[opt] integer review review id; defaults to current
-- @treturn integer contributions removed
function M.prune(review)
  review = review or M.current(); local n = 0
  transaction(function()
    for _, w in ipairs(run("SELECT * FROM wits WHERE review=? AND active=1", review)) do
      local accepted = choice(w.book, w.field, review).candidate
      if accepted ~= w.id and mesr.cmp(w.field, w.value, M.now(w.book, w.field) or "") == "equal" then
        run("UPDATE wits SET active=0,alt=-id WHERE id=?", w.id); n = n + 1
      end
    end
  end)
  return n
end
--- Moves staged fields and choices to their library book id.
-- @tparam integer from staged book id
-- @tparam integer to library book id
function M.move(from, to)
  transaction(function()
    for _, w in ipairs(run("SELECT * FROM wits WHERE book=? ORDER BY id", from)) do
      local rank = -w.id
      if w.active == 1 then
        rank = 1 + run("SELECT COALESCE(MAX(alt),0) AS n FROM wits WHERE review=? AND book=? AND field=? AND active=1",
                       w.review, to, w.field)[1].n
      end
      run("UPDATE wits SET book=?,alt=? WHERE id=?", to, rank, w.id)
    end
    run("INSERT OR IGNORE INTO review_fields SELECT review,?,field,live,revision FROM review_fields WHERE book=?", to, from)
    run("DELETE FROM review_fields WHERE book=?", from)
    run("INSERT OR IGNORE INTO field_choices SELECT review,?,field,candidate,revision FROM field_choices WHERE book=?", to, from)
    run("DELETE FROM field_choices WHERE book=?", from)
    run("INSERT OR IGNORE INTO review_books SELECT review,? FROM review_books WHERE book=?", to, from)
    run("DELETE FROM review_books WHERE book=?", from)
    run("INSERT OR IGNORE INTO review_guards SELECT review,?,identifiers,cleared FROM review_guards WHERE book=?", to, from)
    run("DELETE FROM review_guards WHERE book=?", from)
    run("UPDATE OR IGNORE field_history SET book=? WHERE book=?", to, from)
    run("DELETE FROM field_history WHERE book=?", from)
    run("DELETE FROM review_arrivals WHERE book=? AND review IN (SELECT review FROM review_arrivals WHERE book=?)",from,to)
    run("UPDATE review_arrivals SET book=? WHERE book=?",to,from)
  end)
  notify(to)
end
local function identifiers(book) return M.now(book, "identifiers") end

--- Whether generation may still contribute to this book in the review.
function M.available(review, book)
  local guard = run("SELECT cleared FROM review_guards WHERE review=? AND book=?", review, book)[1]
  return M.exists(review) and (not guard or guard.cleared == 0)
end

--- Captures selected fields before generation waits for files or sources.
function M.capture(review, book, only)
  if not M.available(review, book) then return false end
  run("INSERT OR IGNORE INTO review_guards(review,book,identifiers) VALUES(?,?,?)", review, book, identifiers(book))
  local fields = only or { title=true, authors=true, tags=true, publisher=true, series=true,
    series_index=true, pubdate=true, languages=true, identifiers=true }
  for field in pairs(fields) do baseline(review, book, field) end
  M.track(book, review)
  return true
end

--- Starts an explicit generation cycle, allowing previously cleared books again.
function M.begin(review, books, only)
  transaction(function()
    for _, book in ipairs(books) do
      run("DELETE FROM review_guards WHERE review=? AND book=? AND cleared=1", review, book)
      M.capture(review, book, only)
    end
  end)
end

--- Resets selected stale fields for an explicit rerun; history survives.
function M.rebase(review, book, fields)
  transaction(function()
    for field in pairs(fields) do
      baseline(review, book, field, true)
      select_candidate(book, field, nil, review)
      if field == "identifiers" then
        for _, f in ipairs(M.fields(review, {book})) do
          if f.field:match("^identifier:") then baseline(review, book, f.field, true); select_candidate(book, f.field, nil, review) end
        end
      end
    end
  end)
end

--- Removes whole books and prevents late results from restoring them.
function M.clear_books(review, books, candidates)
  local cleared = 0
  transaction(function()
    for _, book in ipairs(books) do
      -- Candidate ids are never reused and clearing a membership deletes its candidates.
      if not candidates or run("SELECT 1 FROM wits WHERE id=? AND review=? AND book=?",
          candidates[book], review, book)[1] then
        cleared = cleared + 1
        run("INSERT INTO review_guards(review,book,cleared) VALUES(?,?,1)"
            .. " ON CONFLICT(review,book) DO UPDATE SET cleared=1", review, book)
        for _, name in ipairs { "field_choices", "review_fields", "review_books", "review_arrivals", "wits" } do
          run("DELETE FROM " .. name .. " WHERE review=? AND book=?", review, book)
        end
      end
    end
    run("DELETE FROM review_rejections WHERE candidate NOT IN (SELECT id FROM wits)")
  end)
  if cleared > 0 then notify() end
  return cleared
end

--- Applies automatic stale-book removal after live metadata changes.
-- Returns the removed book ids. A pending write handles its own review on completion.
function M.refresh(review, books)
  if writing[review] then return {} end
  local allowed
  if books then allowed = {}; for _, book in ipairs(books) do allowed[book] = true end end
  for _, member in ipairs(run("SELECT b.book FROM review_books b LEFT JOIN review_guards g"
      .. " ON g.review=b.review AND g.book=b.book WHERE b.review=? AND g.book IS NULL", review)) do
    if not allowed or allowed[member.book] then
      local settings = M.context(review)
      M.capture(review, member.book, settings and settings.only or {})
    end
  end
  local removed = {}
  if setman.get("clear_on_stale_field") then
    for _, f in ipairs(M.changed(review, books)) do
      if not allowed or allowed[f.book] then removed[f.book] = true end
    end
  end
  if setman.get("clear_on_changed_identifier") then
    local guards = {}
    if books then
      for _, book in ipairs(books) do
        local guard = run("SELECT * FROM review_guards WHERE review=? AND book=? AND cleared=0", review, book)[1]
        if guard then guards[#guards + 1] = guard end
      end
    else guards = run("SELECT * FROM review_guards WHERE review=? AND cleared=0", review) end
    for _, guard in ipairs(guards) do
      if (not allowed or allowed[guard.book]) and guard.identifiers ~= identifiers(guard.book) then removed[guard.book] = true end
    end
  end
  local out = {}; for book in pairs(removed) do out[#out + 1] = book end
  table.sort(out)
  if #out > 0 then M.clear_books(review, out) end
  return out
end

--- Accepted/manual values for one book and field, oldest first.
function M.history(book, field)
  local limit = history_limit()
  run("DELETE FROM field_history WHERE book=? AND field=? AND id NOT IN"
      .. " (SELECT id FROM field_history WHERE book=? AND field=? ORDER BY id DESC LIMIT ?)", book, field, book, field, limit)
  return run("SELECT * FROM field_history WHERE book=? AND field=? ORDER BY id", book, field)
end

--- Records a submitted manual entry independently of any review.
function M.remember(book, field, value)
  remember(book, field, value, "manual")
end

--- Records a batch of submitted manual changes in one transaction.
function M.remember_many(changes)
  transaction(function()
    for _, change in ipairs(changes) do
      if change.op ~= "remove" then remember(change.book, change.field, change.value, "manual") end
    end
  end)
end

--- Explicit editing suggestions: history, active proposals and pending review entries.
function M.suggestions(book, field)
  local out = M.history(book, field)
  for _, w in ipairs(run("SELECT w.* FROM wits w JOIN reviews r ON r.id=w.review WHERE w.book=? AND w.field=?"
      .. " AND ((w.active=1 AND w.hidden=0 AND COALESCE(w.decision,'')<>'reject')"
      .. " OR EXISTS(SELECT 1 FROM field_choices c WHERE c.candidate=w.id)) ORDER BY w.review,w.alt,w.id", book, field)) do
    out[#out + 1] = w
  end
  return out
end

--- Stale decisions in a prepared write, grouped by book in submission order.
function M.stale(snapshot)
  local groups, books = {}, {}
  for _, f in ipairs(snapshot.fields) do
    local book = f.candidate.book
    if not groups[book] then
      groups[book] = { book = book, fields = {}, live = {} }
      books[#books + 1] = book
    end
    local fields = groups[book].fields
    fields[#fields + 1] = f
  end
  for _, f in ipairs(M.fields(snapshot.review, books)) do
    local group = groups[f.book]
    local changed, current = live_change(snapshot.review, f)
    group.changed = group.changed or changed
    group.live[#group.live + 1] = { f.field, current }
  end
  local out = {}
  for _, book in ipairs(books) do
    local group = groups[book]
    if group.changed then
      -- fields() orders each book's selected fields by name.
      group.live = assert(json.encode(group.live))
      out[#out + 1] = group
    end
  end
  return out
end

return M
