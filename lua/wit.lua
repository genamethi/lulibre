--- Review contributions and shared accepted choices for book fields.
-- Reviews retain their own suggestions and generation settings. Each field has
-- one accepted candidate across all reviews; no candidate means use the live
-- library value. Generating suggestions never changes an explicit choice.
-- Candidate ids and their values survive reranking and removal from a review.
-- Database operations run synchronously and raise on SQL errors. Only `write`
-- waits for an external store operation; it does not ask for confirmation.
-- Callers should confirm a prepared snapshot before submitting it.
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
local function run(query, ...)
  if not db then
    -- Opening bookman's connection prepares and migrates the attached stores,
    -- including an explicitly configured pre-existing review database.
    bookman.get(0)
    db = sql.open(setman.get("path.witdb"), sqlite3.OPEN_READWRITE)
  end
  return sql.run(db, query, ...)
end
local function transaction(fn)
  run("BEGIN IMMEDIATE")
  local ok, err = pcall(fn)
  run(ok and "COMMIT" or "ROLLBACK")
  if not ok then error(err, 3) end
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
  run("INSERT INTO reviews(id,name,opened) VALUES ((SELECT MAX(n)+1 FROM (SELECT COALESCE(MAX(id),0) AS n FROM reviews UNION ALL SELECT COALESCE(MAX(review),0) FROM wits)),?,(SELECT COALESCE(MAX(opened),0)+1 FROM reviews))", name)
  return run("SELECT last_insert_rowid() AS id")[1].id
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

--- Keeps Sync membership aligned with the staged files; accepted references survive removal.
function M.sync_scope(books)
  local review=M.sync()
  local present={};for _,book in ipairs(books) do present[book]=true end
  transaction(function()
    for _,book in ipairs(M.scope(review)) do
      if not present[book] then
        run("UPDATE wits SET active=0,alt=-id WHERE review=? AND book=? AND active=1",review,book)
        run("DELETE FROM review_fields WHERE review=? AND book=?",review,book)
        run("DELETE FROM review_books WHERE review=? AND book=?",review,book)
      end
    end
    track_many(books,review)
  end)
  return review
end

--- Changes a review's name.
-- @tparam integer review review id
-- @tparam string name new display name
function M.name(review, name) run("UPDATE reviews SET name=? WHERE id=?", name, review) end

local function choice(book, field)
  return run("SELECT * FROM field_choices WHERE book=? AND field=?", book, field)[1] or { revision = 0 }
end
local function baseline(review, book, field)
  local c = choice(book, field)
  run("INSERT INTO review_fields(review,book,field,live,revision) VALUES (?,?,?,?,?)"
      .. " ON CONFLICT(review,book,field) DO UPDATE SET live=excluded.live,revision=excluded.revision",
      review, book, field, M.now(book, field) or "", c.revision)
end
local function select_candidate(book, field, candidate)
  run("INSERT INTO field_choices(book,field,candidate,revision) VALUES (?,?,?,1)"
      .. " ON CONFLICT(book,field) DO UPDATE SET candidate=excluded.candidate,revision=revision+1", book, field, candidate)
  if candidate then
    run("INSERT OR IGNORE INTO review_arrivals SELECT f.review,f.book,"
      .."(SELECT COALESCE(MAX(position),0)+1 FROM review_arrivals a WHERE a.review=f.review)"
      .." FROM review_fields f WHERE f.book=? AND f.field=?",book,field)
  end
end
local function notify(book) evman.post("proposed", { book = book }) end
local function archive(review, book, field)
  -- The rank is membership metadata; content and ids remain immutable.
  run("UPDATE wits SET active=0,alt=-id WHERE review=? AND book=? AND (? IS NULL OR field=?) AND active=1",
      review, book, field, field)
end
local function insert(review, book, w, alt, active)
  if not w.hidden then
    run("INSERT OR IGNORE INTO review_arrivals SELECT ?,?,COALESCE(MAX(position),0)+1 FROM review_arrivals WHERE review=?", review, book, review)
  end
  run("INSERT INTO wits(review,book,field,value,source,alt,score,agree,disagree,file,start,stop,ts,hidden,op,active)"
      .. " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,strftime('%s','now'),?,?,?)",
      review, book, w.field, w.value, w.source or "manual", alt, w.score, joined(w.agree), joined(w.disagree),
      w.file, w.start, w.stop, w.hidden and w.hidden ~= 0 and 1 or 0, w.op, active and 1 or 0)
  local id = run("SELECT last_insert_rowid() AS id")[1].id
  if not active then run("UPDATE wits SET alt=-id WHERE id=?", id) end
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
  if not M.exists(review) then return end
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
      if only and not only[w.field] then return end
      fields[w.field] = true
      ranks[w.field] = (ranks[w.field] or 0) + 1
      insert(review, book, w, ranks[w.field], true)
      taken[w.field .. "\0" .. w.value] = true
    end
    for _, w in ipairs(rewrites) do add(w) end
    for _, w in ipairs(wits) do if not taken[w.field .. "\0" .. w.value] then add(w) end end
    for field in pairs(fields) do baseline(review, book, field) end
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
  if not M.exists(review) then return end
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

--- The shared accepted candidate and revision; nil candidate follows live data.
-- @tparam integer book book id
-- @tparam string field field name
-- @treturn table|nil candidate, or nil to follow live data
-- @treturn integer accepted-choice revision
function M.accepted(book, field)
  local c = choice(book, field)
  local w = c.candidate and row(c.candidate)
  return w, c.revision
end

local function accept_candidate(w, value, review)
  local id=w.id
  if value~=nil and value~=w.value then
    id=insert(w.review,w.book,{field=w.field,value=value,source="manual",op="set"},
      -1-run("SELECT COALESCE(MAX(id),0) AS id FROM wits")[1].id,false)
  end
  run("UPDATE wits SET decision=NULL WHERE id=?",id)
  select_candidate(w.book,w.field,id)
  baseline(review or w.review,w.book,w.field)
end

--- Accepts a candidate everywhere. An edit creates a new manual candidate.
-- Empty text is an accepted blank field; it is distinct from following live data.
-- @tparam integer id candidate id
-- @tparam[opt] string value edited text, including an intentional blank; omitted to select unchanged
-- @tparam[opt] integer review review whose baseline to update; defaults to the candidate origin
-- @treturn boolean|nil true, or nil and an explanation when the candidate does not exist
function M.accept(id, value, review)
  local w=row(id)
  if not w then return nil,"no proposal "..tostring(id) end
  transaction(function() accept_candidate(w,value,review) end)
  notify(w.book);return true
end

--- Accepts captured displayed candidates together, in one transaction.
-- @tparam table candidates list of candidate tables with id and optional edited text
-- @tparam[opt] integer review review whose baseline to update
-- @treturn integer number accepted
function M.accept_many(candidates, review)
  transaction(function()
    for _,candidate in ipairs(candidates) do
      local w=assert(row(candidate.id),"proposal disappeared before acceptance")
      accept_candidate(w,candidate.edited,review)
    end
  end)
  notify();return #candidates
end

--- Rejects captured alternatives together, preserving other accepted choices.
-- @tparam table candidates list of candidate tables with id
-- @tparam[opt] integer review review whose baseline to update
-- @treturn integer number considered
function M.reject_many(candidates, review)
  transaction(function()
    for _,candidate in ipairs(candidates) do
      local w=row(candidate.id)
      if w then
        run("UPDATE wits SET decision='reject' WHERE id=?",w.id)
        local current=choice(w.book,w.field).candidate
        if current==w.id then select_candidate(w.book,w.field,nil) end
        baseline(review or w.review,w.book,w.field)
      end
    end
  end)
  notify();return #candidates
end

--- Rejects this contribution. Other reviews' accepted choices remain selected.
-- @tparam integer id candidate id
-- @tparam[opt] integer review baseline review; defaults to candidate origin
-- @treturn boolean|nil true, or nil and an explanation when the candidate does not exist
function M.reject(id, review)
  local w = row(id)
  if not w then return nil, "no proposal " .. tostring(id) end
  transaction(function()
    run("UPDATE wits SET decision='reject' WHERE id=?", id)
    local current = choice(w.book, w.field).candidate
    select_candidate(w.book, w.field, current ~= id and current or nil)
    baseline(review or w.review, w.book, w.field)
  end)
  notify(w.book)
  return true
end
--- Clears a field's shared accepted choice, so it follows the live value.
-- @tparam integer id candidate identifying the book and field
-- @tparam[opt] integer review baseline review; defaults to candidate origin
-- @treturn boolean|nil true, or nil and an explanation when the candidate does not exist
function M.unmark(id, review)
  local w = row(id)
  if not w then return nil, "no proposal " .. tostring(id) end
  transaction(function()
    select_candidate(w.book, w.field, nil)
    run("UPDATE wits SET decision=NULL WHERE book=? AND field=?", w.book, w.field)
    baseline(review or w.review, w.book, w.field)
  end)
  notify(w.book)
  return true
end

--- Field memberships in a review, with captured live and accepted revisions.
-- @tparam[opt] integer review review id; defaults to current
-- @treturn table rows with review, book, field, live and revision
function M.fields(review) return run("SELECT * FROM review_fields WHERE review=? ORDER BY book,field", review or M.current()) end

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
      .. " LEFT JOIN field_choices c ON c.book=f.book AND c.field=f.field WHERE " .. where .. " ORDER BY f.book,f.field",
      table.unpack(args))
    local grouped = {}
    for _, f in ipairs(members) do
      -- Older memberships acquire their baseline once, as get did before bulk reads.
      if f.live == nil then
        baseline(review, f.book, f.field)
        f.live, f.revision = M.now(f.book, f.field) or "", f.choice_revision
      end
      grouped[f.book] = grouped[f.book] or {}
      grouped[f.book][f.field] = { member = f, alts = {} }
    end
    local values = {}; for i, value in ipairs(args) do values[i] = value end
    values[#values + 1], values[#values + 2], values[#values + 3] = o.deep and 1 or 0, o.deep and 1 or 0, review
    local candidates = run("SELECT w.*,r.name AS review_name FROM review_fields f"
      .. " JOIN wits w ON w.book=f.book AND w.field=f.field LEFT JOIN reviews r ON r.id=w.review"
      .. " LEFT JOIN field_choices c ON c.book=f.book AND c.field=f.field WHERE " .. where
      .. " AND ((w.active=1 AND (? OR w.hidden=0) AND (? OR COALESCE(w.decision,'')<>'reject')) OR w.id=c.candidate)"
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
        local current = (o.now or M.now)(f.book, f.field) or ""
        if #field.alts == 0 then field.alts[1] = { field = f.field, value = current, source = "live", live = true } end
        if not out[f.book] then
          out[f.book] = {}
          if not books then order[#order + 1] = f.book end
        end
        out[f.book][#out[f.book] + 1] = { field = f.field, alts = field.alts, proposed = field.proposed,
          accepted = field.accepted, revision = f.choice_revision, current = current,
          stale = f.live ~= current or f.revision ~= f.choice_revision }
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

--- A book's fields and alternatives from every contributing review.
-- Each field has proposed (this review), accepted (shared), current, stale and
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
  for _, b in ipairs(run("SELECT DISTINCT f.book FROM review_fields f LEFT JOIN field_choices c ON c.book=f.book AND c.field=f.field"
      .. " WHERE f.review=? AND (? OR c.candidate IS NOT NULL OR EXISTS(SELECT 1 FROM wits w WHERE w.review=f.review"
      .. " AND w.book=f.book AND w.field=f.field AND w.active=1 AND w.hidden=0 AND COALESCE(w.decision,'')<>'reject'))"
      .. " ORDER BY COALESCE((SELECT position FROM review_arrivals a WHERE a.review=f.review AND a.book=f.book),9223372036854775807),f.book", o.review or M.current(), o.deep and 1 or 0)) do
    books[#books + 1] = b.book
  end
  return books
end
--- Counts across the complete review, independently of displayed batches.
-- Unresolved fields have proposals but no shared accepted candidate.
function M.summary(review)
  local out = run([[WITH visible AS (
    SELECT f.book,f.field,c.candidate,COUNT(w.id) AS proposals
    FROM review_fields f LEFT JOIN field_choices c ON c.book=f.book AND c.field=f.field
    LEFT JOIN wits w ON w.book=f.book AND w.field=f.field
      AND ((w.active=1 AND w.hidden=0 AND COALESCE(w.decision,'')<>'reject') OR w.id=c.candidate)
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

--- Reviews with counts of visible books and shared accepted fields.
-- @treturn table reviews with books and marked counts
function M.reviews()
  M.current()
  local list = run("SELECT * FROM reviews WHERE id NOT IN (SELECT review FROM review_roles) ORDER BY opened DESC,id DESC")
  for _, r in ipairs(list) do
    r.books = #M.books { review = r.id }
    r.marked = run("SELECT COUNT(*) AS n FROM review_fields f JOIN field_choices c ON c.book=f.book AND c.field=f.field"
                  .. " WHERE f.review=? AND c.candidate IS NOT NULL", r.id)[1].n
  end
  return list
end
--- Discards a review's contributions without clearing shared accepted choices.
-- @tparam integer review review id
function M.discard(review)
  transaction(function()
    run("UPDATE wits SET active=0,alt=-id WHERE review=?", review)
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
  local snapshot = { review = review, fields = {} }
  for _, f in ipairs(M.fields(review)) do
    if not allowed or allowed[f.book] then
      local w, revision = M.accepted(f.book, f.field)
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
  if snapshot.from_review then
    transaction(function()
      for _, f in ipairs(snapshot.fields) do
        local w = f.candidate
        run("UPDATE wits SET decision=NULL WHERE id=?", w.id)
        w.decision, w.edited = nil, nil
        select_candidate(w.book, w.field, w.id)
        f.revision = choice(w.book, w.field).revision
        baseline(snapshot.review, w.book, w.field)
      end
    end)
  end
  local changes = {}
  for i, f in ipairs(snapshot.fields) do changes[i] = change(f.candidate) end
  local batch, err = store.apply(changes, "review")
  if err then return nil, err end
  transaction(function()
    for _, f in ipairs(snapshot.fields) do
      local w = f.candidate
      if choice(w.book, w.field).revision == f.revision then
        select_candidate(w.book, w.field, nil)
        run("UPDATE wits SET active=0,alt=-id WHERE review=? AND book=? AND field=? AND active=1 AND id<=?",
            snapshot.review, w.book, w.field, f.ceiling)
        local newer = run("SELECT id FROM wits WHERE review=? AND book=? AND field=? AND active=1 LIMIT 1",
                          snapshot.review, w.book, w.field)[1]
        if not newer then baseline(snapshot.review, w.book, w.field) end
      end
    end
  end)
  notify()
  return batch, #snapshot.fields
end
--- Builds a write snapshot from this review's own suggestions, without selection.
-- @tparam integer review review id
-- @tparam[opt] table books book ids to include
-- @tparam[opt] boolean deep include hidden suggestions
-- @treturn table snapshot with from_review set; writing selects these candidates first
function M.prepare_from(review, books, deep)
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
    select_candidate(book, field, id)
    baseline(review, book, field)
  end)
  notify(book)
  return true
end
--- Selects this review's first active contribution for one field or all fields.
-- @tparam integer review review id
-- @tparam[opt] integer book restrict to one book
-- @tparam[opt] string field restrict to one field
-- @tparam[opt] table books restrict to these book ids
-- @tparam[opt] boolean deep include hidden suggestions
-- @treturn integer fields selected
function M.select_review(review, book, field, books, deep)
  local n = 0
  local allowed; if books then allowed = {}; for _, b in ipairs(books) do allowed[b] = true end end
  for _, f in ipairs(M.fields(review)) do
    if (not allowed or allowed[f.book]) and (not book or book == f.book) and (not field or field == f.field) then
      local w = run("SELECT id FROM wits WHERE review=? AND book=? AND field=? AND active=1 AND (? OR hidden=0) ORDER BY alt LIMIT 1",
                    review, f.book, f.field, deep and 1 or 0)[1]
      if w then M.accept(w.id); n = n + 1 end
    end
  end
  return n
end
--- Lists fields whose live value or accepted choice changed since this review.
-- @tparam[opt] integer review review id; defaults to current
-- @treturn table changed field memberships
function M.changed(review)
  local out = {}
  for _, f in ipairs(M.fields(review)) do
    if f.live == nil then baseline(review, f.book, f.field)
    elseif f.live ~= (M.now(f.book, f.field) or "") or f.revision ~= choice(f.book, f.field).revision then out[#out + 1] = f end
  end
  return out
end
--- Drops stale contributions from this review; accepted references are retained.
-- @tparam integer review review id
-- @treturn integer field memberships removed
function M.drop_changed(review)
  local fields = M.changed(review)
  transaction(function()
    for _, f in ipairs(fields) do
      archive(review, f.book, f.field)
      run("DELETE FROM review_fields WHERE review=? AND book=? AND field=?", review, f.book, f.field)
    end
  end)
  notify()
  return #fields
end
--- Removes contributions already equal to the live record, unless accepted.
-- @tparam[opt] integer review review id; defaults to current
-- @treturn integer contributions removed
function M.prune(review)
  review = review or M.current(); local n = 0
  transaction(function()
    for _, w in ipairs(run("SELECT * FROM wits WHERE review=? AND active=1", review)) do
      local accepted = choice(w.book, w.field).candidate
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
    run("INSERT OR IGNORE INTO field_choices SELECT ?,field,candidate,revision FROM field_choices WHERE book=?", to, from)
    run("DELETE FROM field_choices WHERE book=?", from)
    run("INSERT OR IGNORE INTO review_books SELECT review,? FROM review_books WHERE book=?", to, from)
    run("DELETE FROM review_books WHERE book=?", from)
    run("DELETE FROM review_arrivals WHERE book=? AND review IN (SELECT review FROM review_arrivals WHERE book=?)",from,to)
    run("UPDATE review_arrivals SET book=? WHERE book=?",to,from)
  end)
  notify(to)
end
return M
