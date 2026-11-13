--- Review contributions and shared accepted choices for book fields.
-- Reviews retain their own suggestions and generation settings. Each field has
-- one accepted candidate across all reviews; no candidate means use the live
-- library value. Generating suggestions never changes an explicit choice.
-- Candidate ids and their values survive reranking and removal from a review.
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
local function joined(list) return type(list) == "table" and table.concat(list, ",") or list end
local function row(id) return run("SELECT * FROM wits WHERE id=?", id)[1] end

--- The live library value. An identifier field returns only its type's value.
function M.now(book, field)
  local kind = field:match("^identifier:(.+)")
  if not kind then return bookman.get(book, field) end
  local b = bookman.get(book)
  return b and b.idents and b.idents[kind] or ""
end

--- The current review, created on first use.
function M.current()
  local r = run("SELECT id FROM reviews ORDER BY opened DESC,id DESC LIMIT 1")[1]
  if r then return r.id end
  return M.new()
end
--- Makes a review current without redirecting operations already running.
function M.open(review)
  run("UPDATE reviews SET opened=(SELECT MAX(opened)+1 FROM reviews) WHERE id=?", review)
  evman.post("proposed", {})
end
--- Creates and selects an empty review; returns its id.
function M.new(name)
  run("INSERT INTO reviews(id,name,opened) VALUES ((SELECT MAX(n)+1 FROM (SELECT COALESCE(MAX(id),0) AS n FROM reviews UNION ALL SELECT COALESCE(MAX(review),0) FROM wits)),?,(SELECT COALESCE(MAX(opened),0)+1 FROM reviews))", name)
  return run("SELECT last_insert_rowid() AS id")[1].id
end
--- Changes a review's name.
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
end
local function notify(book) evman.post("proposed", { book = book }) end
local function archive(review, book, field)
  -- The rank is membership metadata; content and ids remain immutable.
  run("UPDATE wits SET active=0,alt=-id WHERE review=? AND book=? AND (? IS NULL OR field=?) AND active=1",
      review, book, field, field)
end
local function insert(review, book, w, alt, active)
  run("INSERT INTO wits(review,book,field,value,source,alt,score,agree,disagree,file,start,stop,ts,hidden,op,active)"
      .. " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,strftime('%s','now'),?,?,?)",
      review, book, w.field, w.value, w.source or "manual", alt, w.score, joined(w.agree), joined(w.disagree),
      w.file, w.start, w.stop, w.hidden and w.hidden ~= 0 and 1 or 0, w.op, active and 1 or 0)
  local id = run("SELECT last_insert_rowid() AS id")[1].id
  if not active then run("UPDATE wits SET alt=-id WHERE id=?", id) end
  return id
end

--- Saves or reads a review's captured generation settings as a detached table.
-- Passing settings replaces the snapshot. Returns nil when none was captured.
function M.exists(review) return run("SELECT id FROM reviews WHERE id=?", review)[1] ~= nil end
--- Registers a book in the captured generation scope.
function M.track(book, review)
  run("INSERT OR IGNORE INTO review_books VALUES (?,?)", review, book)
end
--- Review ids that requested generation or enrichment for a book.
function M.targets(book)
  return run("SELECT b.review AS id FROM review_books b JOIN reviews r ON r.id=b.review WHERE b.book=?", book)
end
--- Saves or reads generation choices.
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

--- Adds a rewrite contribution at the front of its field's suggestions.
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

--- The shared accepted candidate and revision; nil candidate follows live data.
function M.accepted(book, field)
  local c = choice(book, field)
  local w = c.candidate and row(c.candidate)
  return w, c.revision
end

--- Accepts a candidate everywhere. An edit creates a new manual candidate.
-- Empty text is an accepted blank field; it is distinct from following live data.
function M.accept(id, value, review)
  local w = row(id)
  if not w then return nil, "no proposal " .. tostring(id) end
  transaction(function()
    if value ~= nil and value ~= w.value then
      local manual = { field = w.field, value = value, source = "manual", op = "set" }
      id = insert(w.review, w.book, manual, -1 - run("SELECT COALESCE(MAX(id),0) AS id FROM wits")[1].id, false)
    end
    run("UPDATE wits SET decision=NULL WHERE id=?", id)
    select_candidate(w.book, w.field, id)
    baseline(review or w.review, w.book, w.field)
  end)
  notify(w.book)
  return true
end
--- Rejects this contribution. Other reviews' accepted choices remain selected.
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
function M.fields(review) return run("SELECT * FROM review_fields WHERE review=? ORDER BY book,field", review or M.current()) end

--- A book's fields and alternatives from every contributing review.
-- Each field has `proposed` (this review), `accepted` (shared), `stale`, and
-- `alts`. Other reviews' alternatives retain `review` and `review_name`.
function M.get(book, o)
  o = o or {}; local review = o.review or M.current()
  local out = {}
  for _, f in ipairs(run("SELECT * FROM review_fields WHERE review=? AND book=? ORDER BY field", review, book)) do
    if f.live == nil then baseline(review, book, f.field); f.live = M.now(book, f.field) or ""; f.revision = choice(book, f.field).revision end
    local accepted, revision = M.accepted(book, f.field)
    local alts = run("SELECT w.*,r.name AS review_name FROM wits w LEFT JOIN reviews r ON r.id=w.review"
        .. " WHERE w.book=? AND w.field=? AND ((w.active=1 AND (? OR w.hidden=0)) OR w.id=?)"
        .. " ORDER BY (w.review=?) DESC,w.review,w.alt,w.id", book, f.field, o.deep and 1 or 0, accepted and accepted.id, review)
    local own
    for _, a in ipairs(alts) do
      if a.active == 1 and a.review == review and not own then own = a end
      if accepted and a.id == accepted.id then a.decision = "accept" end
    end
    if own or accepted or o.deep then
      if #alts == 0 then alts[1] = { field = f.field, value = M.now(book, f.field) or "", source = "live", live = true } end
      out[#out + 1] = { field = f.field, alts = alts, proposed = own, accepted = accepted,
        revision = revision, stale = f.live ~= (M.now(book, f.field) or "") or f.revision ~= revision }
    end
  end
  return out
end
--- Every visible field in a review, grouped by book, plus the book order.
function M.all(o)
  o = o or {}; local out, books = {}, {}
  for _, b in ipairs(run("SELECT DISTINCT book FROM review_fields WHERE review=? ORDER BY book", o.review or M.current())) do
    local fields = M.get(b.book, o)
    if #fields > 0 then out[b.book] = fields; books[#books + 1] = b.book end
  end
  return out, books
end
--- The books with visible fields in a review.
function M.books(o)
  o = o or {}
  local books = {}
  for _, b in ipairs(run("SELECT DISTINCT f.book FROM review_fields f LEFT JOIN field_choices c ON c.book=f.book AND c.field=f.field"
      .. " WHERE f.review=? AND (? OR c.candidate IS NOT NULL OR EXISTS(SELECT 1 FROM wits w WHERE w.review=f.review"
      .. " AND w.book=f.book AND w.field=f.field AND w.active=1 AND w.hidden=0)) ORDER BY f.book", o.review or M.current(), o.deep and 1 or 0)) do
    books[#books + 1] = b.book
  end
  return books
end
--- Reviews with counts of visible books and shared accepted fields.
function M.reviews()
  M.current()
  local list = run("SELECT * FROM reviews ORDER BY opened DESC,id DESC")
  for _, r in ipairs(list) do
    r.books = #M.books { review = r.id }
    r.marked = run("SELECT COUNT(*) AS n FROM review_fields f JOIN field_choices c ON c.book=f.book AND c.field=f.field"
                  .. " WHERE f.review=? AND c.candidate IS NOT NULL", r.id)[1].n
  end
  return list
end
--- Discards a review's contributions without clearing shared accepted choices.
function M.discard(review)
  transaction(function()
    run("UPDATE wits SET active=0,alt=-id WHERE review=?", review)
    run("DELETE FROM review_fields WHERE review=?", review)
    run("DELETE FROM review_context WHERE review=?", review)
    run("DELETE FROM review_books WHERE review=?", review)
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
function M.changed(review)
  local out = {}
  for _, f in ipairs(M.fields(review)) do
    if f.live == nil then baseline(review, f.book, f.field)
    elseif f.live ~= (M.now(f.book, f.field) or "") or f.revision ~= choice(f.book, f.field).revision then out[#out + 1] = f end
  end
  return out
end
--- Drops stale contributions from this review; accepted references are retained.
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
  end)
  notify(to)
end
return M
