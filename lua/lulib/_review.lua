--- Review contributions alongside the live record and shared accepted choice.
-- Space cycles alternatives from every review. Accepting or editing updates
-- the shared choice. Writing requires confirmation and preserves newer edits.
-- @library lulib._review
local bookman = require "bookman"
local check = require "lulib._check"
local kept = require "lulib._kept"
local propose = require "lulib._propose"
local wit = require "wit"

setman.create("review_changed", { default = "keep", choices = { "keep", "drop", "rerun" },
  help = "when opening a review whose field values changed: keep and flag, drop stale contributions, or rerun changed fields" })
local M = {}
local own, get = require "lulib._expose" (M) -- internal (expose_modules)

-- Proposal rows are replaced when ranking changes. Track an alternative by
-- its content and provenance, independently of its temporary database id.
local function alternative(a)
  local parts = {}
  for _, name in ipairs { "review", "value", "edited", "source", "file", "start", "stop", "op" } do
    local value = tostring(a[name])
    parts[#parts + 1] = #value .. ":" .. value
  end
  return table.concat(parts, "|")
end

--- Field order when a book is expanded; newly encountered fields append.
M.fields = { "title", "authors", "pubdate", "tags", "publisher", "series", "series_index", "languages" }

--- Page-evidence badges, independent of candidate confidence.
-- Full coverage, partial coverage, neither value, current value only, both, unknown.
M.marks = { better = "●", partly = "◐", neither = "○", against = "✗", both = "=", silent = "·" }

-- a score as a percentage
local function shown_score(s)
  return s and ("%d%%"):format(math.floor(s * 100 + 0.5)) or ""
end

-- The screen, and what each of its actions does to a field's row: e the
-- row, alt the alternative in view, view the review's own state. With
-- expose_modules, an action is added by adding it to both and making
-- the screen again:
--     local review = require "lulib._review"
--     table.insert(review.screen.actions, { "mine", "m", "what it does" })
--     review.actions.mine = function(e, alt, view) ... end
--     scrnman.create("review", review.screen)

--- Confirms the exact write snapshot before submitting it to the store.
function M.write(view, own_values)
  local snapshot = own_values and wit.prepare_from(view.review, view.filter, view.deep) or wit.prepare(view.review, view.filter)
  if #snapshot.fields == 0 then uiman.notify("No field decisions to write."); return true, nil, true end
  local answer = uiman.input { prompt = ("Write %s for %d fields? (y/N) "):format(
    own_values and "this review's suggestions" or "field decisions", #snapshot.fields) }
  if not answer or answer:lower() ~= "y" then return true, nil, false end
  local batch, n = wit.write(snapshot)
  if not batch then return nil, n end
  uiman.notify(("Written: %d fields."):format(n))
  return true, nil, true
end
own.screen = {
  actions = {
    { "accept", "a", "mark the alternative in view accepted" },
    { "edit", "e", "edit the alternative in view, and mark that accepted" },
    { "reject", "r", "mark the row rejected" },
    { "unmark", "u", "take the mark off the row" },
    { "next", "<Space>", "show the row's next alternative" },
    { "write", "w", "write accepted values after confirmation" },
    { "write_own", "W", "write this review's suggestions after confirmation" },
    { "from_review", "f", "select this review's suggestion for the field" },
    { "from_review_all", "F", "select this review's suggestions for all fields" },
    { "drop_changed", "c", "drop contributions whose current value changed" },
    { "rerun_changed", "C", "rerun changed fields with the original generation choices" },
    { "sync", "y", "write what is marked, and add the review's sync folder files to the library" },
    { "deep", "z", "show or hide what the review otherwise doesn't show" },
    { "name", "s", "name the review, which keeps it under that name" },
    { "recall", "o", "open another review" },
    { "fresh", "n", "start a new review" },
    { "discard", "d", "discard the review" },
    { "add", "A", "add books to the review, by a filter" },
    { "sources", "E", "ask the online services about the review's books" },
    { "prune", "p", "drop what the record now holds" },
    { "expand", "x", "expand or collapse this book's fields" },
    { "expand_all", "X", "expand or collapse all visible books" },
    { "more", "]", "add the next prepared group of books" },
    { "stop", "S", "stop proposal generation for this review" },
  },
  hint = { "accept", "edit", "next", "write", "expand", "more", "recall" },
  views = { about = { kind = "band", size = 0.3 } }, -- what is known of the row's value
}
-- those that are about the review and not a row
own.whole = { write = true, sync = true, deep = true, name = true, recall = true, fresh = true, discard = true, add = true,
              sources = true, prune = true, expand = true, expand_all = true, more = true, stop = true, write_own = true, from_review_all = true, drop_changed = true, rerun_changed = true }
own.actions = {
  expand = function(e, _, view)
    if not e.book then return true end
    if view.expanded[e.book] then
      view.expanded[e.book] = nil
      if e.field then view.last_field[e.book] = e.field end
      view.restore = e.plain and (view.review .. ":" .. e.book .. ":head") or e.key
    else
      view.expanded[e.book] = true
      view.restore = e.field and e.key or view.last_field[e.book]
        and (view.review .. ":" .. e.book .. ":" .. view.last_field[e.book]) or e.key
    end
    return true
  end,
  expand_all = function(e, _, view)
    local expand = not (e.book and view.expanded[e.book])
    for _, book in ipairs(view.order) do view.expanded[book] = expand or nil end
    if e.plain and not expand then view.restore = view.review .. ":" .. e.book .. ":head" end
    return true
  end,
  more = function(_, _, view)
    local n = require("lulib._generation").more(view.review)
    if n == 0 then uiman.notify("No further books to add.") end
    return true
  end,
  stop = function(_, _, view) require("lulib._generation").cancel(view.review); return true end,
  accept = function(_, alt, view) if alt.live then return true end return wit.accept(alt.id, alt.edited, view.review) end,
  edit = function(e, alt, view)
    local value = uiman.input { prompt = e.field .. ": ", default = e.accepted and (e.accepted.edited or e.accepted.value) or wit.now(e.book, e.field) or "" }
    if value then return wit.manual(view.review, e.book, e.field, value) end
    return true
  end,
  reject = function(_, alt, view) return alt.id and wit.reject(alt.id, view.review) or true end,
  unmark = function(e, alt, view) return alt.id and wit.unmark(alt.id, view.review) or true end,
  next = function(e, _, view)
    view.which[e.key] = alternative(e.alts[e.i % #e.alts + 1])
    return true
  end,
  from_review = function(e, _, view) wit.select_review(view.review, e.book, e.field, nil, view.deep); view.which[e.key] = nil; return true end,
  from_review_all = function(_, _, view) wit.select_review(view.review, nil, nil, view.filter, view.deep); view.which = {}; return true end,
  drop_changed = function(_, _, view) uiman.notify(("Dropped %d changed fields from this review."):format(wit.drop_changed(view.review))); return true end,
  rerun_changed = function(_, _, view)
    local n, err = propose.changed(view.review)
    if not n then return nil, err end
    uiman.notify(("Regenerated %d changed fields."):format(n)); return true
  end,
  write = function(_, _, view) return M.write(view, false) end,
  write_own = function(_, _, view) return M.write(view, true) end,
  sync = function(_, _, view)
    local ok, err, proceed = M.write(view, false)
    if not ok then return nil, err end
    if not proceed then return true end
    local files = {}
    for _, book in ipairs(view.filter or wit.books { review = view.review, deep = true }) do
      if book < 0 then files[#files + 1] = book end
    end
    if #files == 0 then
      uiman.notify("no file of the sync folder is in this review")
      return true
    end
    local sync = require "lulib._sync"
    local out = sync.add(files)
    uiman.notify(sync.summary(out), #out.failed > 0 and "error" or nil)
    view.filter = nil
    return true
  end,
  deep = function(_, _, view)
    view.deep = not view.deep
    return true
  end,
  name = function(_, _, view)
    local cur = view.review
    local was
    for _, r in ipairs(wit.reviews()) do
      if r.id == cur then was = r.name end
    end
    local name = uiman.input { prompt = "review's name: ", default = was or "" }
    if name and name ~= "" then wit.name(cur, name) end
    return true
  end,
  recall = function(_, _, view)
    local list, labels = wit.reviews(), {}
    for i, r in ipairs(list) do labels[i] = get("label")(r) end
    local _, i = uiman.pick(labels, { title = "reviews" })
    if i then
      wit.open(list[i].id)
      view.review = list[i].id
      view.filter = nil
      local policy = setman.get("review_changed")
      if policy == "drop" then wit.drop_changed(view.review)
      elseif policy == "rerun" then
        local n, err = propose.changed(view.review)
        if not n then uiman.notify(err, "warn") end
      end
    end
    return true
  end,
  fresh = function(_, _, view)
    view.review = wit.new()
    view.filter = nil
    return true
  end,
  discard = function(_, _, view)
    local answer = uiman.input { prompt = "discard this review's contributions? (y/N) " }
    if answer and answer:lower():sub(1, 1) == "y" then
      require("lulib._generation").cancel(view.review)
      wit.discard(view.review)
      view.review = wit.current()
      view.filter = nil
    end
    return true
  end,
  add = function(_, _, view)
    local filter = uiman.input { prompt = "add books by filter: " }
    if not filter or filter == "" then return true end
    local w <const> = wit.context(view.review) or propose.settings()
    for _, book in ipairs(bookman.ids(filter)) do
      propose.propose(book, w, view.review)
      if view.filter then view.filter[#view.filter + 1] = book end
    end
    return true
  end,
  sources = function(_, _, view)
    local books = view.filter or wit.books { review = view.review, deep = true }
    local review = view.review
    taskman.spawn(function()
      local net = require "net"
      for _, book in ipairs(books) do net.enrich(book, { review = review }) end
    end)
    uiman.notify(("asking the online services about %d book%s"):format(#books, #books == 1 and "" or "s"))
    return true
  end,
  prune = function(_, _, view)
    uiman.notify(("dropped %d"):format(wit.prune(view.review)))
    return true
  end,
}
scrnman.create("review", own.screen)

-- a review as the picker lists it
function own.label(r)
  return ("%s  (%d book%s, %d marked)"):format(r.name or ("review " .. r.id), r.books, r.books == 1 and "" or "s", r.marked)
end

-- how much of a value is on the book's file's pages, as words
function own.on_pages(book, field, value)
  local file = kept.file_of(book)
  if not file then return "no file" end
  if file.usable == false then return "its text can't be read" end
  local k <close> = kept.open(file.id, file.indexed)
  local text <close> = kept.reader(file)
  local found, words = check.count(field, value, k, text)
  if not found then return "no text" end
  return ("%d of %d word%s found"):format(found, words, words == 1 and "" or "s")
end

--- What the band under the list says of a row: the value in view, what the
-- record has, where it came from, what the pages say, and the other values.
-- @treturn {table,...} rows of `{ label, text, style= }`
function M.about(e)
  if not e.alts then return { { "", e.head or e.note or "" },
    { "badges", "✓ accepted; ● all words found; ◐ some words; ○ no words; = both values; ✗ current only; · unchecked; ! changed" } } end
  local alt = e.alts[e.i]
  local value = alt.edited or alt.value
  local rows = {
    { e.field .. ": " .. (value == "" and "(blank)" or value), style = "head" },
    { "live", wit.now(e.book, e.field) or "" },
    { "accepted", e.accepted and (e.accepted.edited or e.accepted.value) or "(live value)" },
    { "review", tostring(alt.review_name or alt.review or "manual") },
    { "from", ("%s   %s%s"):format(alt.source, shown_score(alt.score), alt.hidden == 1 and "   (a review doesn't show it)" or "") },
    { "the pages", get("on_pages")(e.book, e.field, value) },
  }
  if e.stale then rows[#rows + 1] = { "changed", "Current value changed since review.", style = "warn" } end
  if alt.agree then rows[#rows + 1] = { "agrees", alt.agree } end
  if alt.disagree then rows[#rows + 1] = { "differs", alt.disagree } end
  for i, other in ipairs(e.alts) do
    if i ~= e.i then rows[#rows + 1] = { i == 1 and "first" or "also", ("%s   %s   %s"):format(other.value, shown_score(other.score), other.source) } end
  end
  return rows
end

--- A row's cells: badge, field, live value, shared accepted value, displayed
-- proposal, alternative count, confidence and source with originating review.
function M.cells(entry, current)
  local alt = entry.alts[entry.i]
  local which = not alt.live and ("%d/%d"):format(entry.i, #entry.alts) or ""
  local mark = (entry.accepted and alt.id == entry.accepted.id or alt.decision == "accept") and "✓"
    or alt.decision == "reject" and "×" or " "
  mark = mark .. (entry.badge or M.marks.silent) .. (entry.stale and "!" or "")
  return { mark, entry.field, current or "", entry.accepted and (entry.accepted.edited or entry.accepted.value) or "",
    (alt.edited or alt.value) == "" and "(blank)" or alt.edited or alt.value, which, shown_score(alt.score),
    alt.source .. (alt.review and (" [review " .. alt.review .. "]") or "") }
end

--- Opens the view on the current review, and returns when it closes.
-- @tparam[opt] {integer,...} books only these books' proposals
-- @tparam[opt] table o `{ review=, deep=, changed=, operation=, on_open= }`:
-- captured review, hidden fields, changed-value policy (keep, drop, rerun),
-- optional local-first operation and callback after creating the panel.
function M.open(books, o)
  local generation = require "lulib._generation"
  local which = {} -- per book and field, the alternative in view
  local review = o and o.review or wit.current()
  local operation = o and o.operation or generation.get(review)
  local view = { which = which, filter = books or operation and operation.visible, deep = o and o.deep, review = review,
    expanded = {}, last_field = {}, order = {}, field_order = {}, alternatives = {}, operation = operation }
  local policy = o and o.changed or setman.get("review_changed")
  if policy == "drop" then wit.drop_changed(view.review)
  elseif policy == "rerun" then
    local n, err = propose.changed(view.review)
    if not n then uiman.notify(err, "warn") end
  end
  if setman.get("review_prune") then wit.prune(view.review) end
  local evidence_cache = {}
  local function badge(book, field, alt, file)
    if alt.live or not file or field == "tags" or field == "languages" then return M.marks.silent end
    local key = tostring(file.id) .. ":" .. tostring(file.indexed)
    local k = evidence_cache[key]
    if not k then k = kept.open(file.id, file.indexed); evidence_cache[key] = k end
    local proposed = k:get("check", field .. "\0" .. (alt.edited or alt.value))
    if not proposed or proposed[2] == 0 then return M.marks.silent end
    local live = wit.now(book, field) or ""
    local current = live ~= "" and k:get("check", field .. "\0" .. live)
    local full, now_full = proposed[1] == proposed[2], current and current[2] > 0 and current[1] == current[2]
    if full then return now_full and M.marks.both or M.marks.better end
    if proposed[1] > 0 then return M.marks.partly end
    return now_full and M.marks.against or M.marks.neither
  end
  local function entries()
    local out, review = {}, view.review
    evidence_cache = {}
    local run = generation.get(review)
    -- A recalled review has a different captured scope and ordering.
    if view.order_review ~= review or not books and view.operation ~= run then
      view.order_review, view.order, view.field_order, view.alternatives = review, {}, {}, {}
      view.expanded, view.last_field = {}, {}
      view.operation, view.initial = run, nil
    end
    if run and not books then view.filter = run.visible end
    local all, available = {}, view.filter
    if available then
      for _, book in ipairs(available) do all[book] = wit.get(book, { review = review, deep = view.deep }) end
    else all, available = wit.all { review = review, deep = view.deep } end
    local seen = {}; for _, book in ipairs(view.order) do seen[book] = true end
    for _, book in ipairs(view.filter or available) do
      if not seen[book] then view.order[#view.order + 1] = book; seen[book] = true end
    end
    out[1] = { key = review .. ":status", note = run and generation.summary(review) or "Review proposals and shared field decisions." }
    for _, book in ipairs(view.order) do
      local fields, byfield = all[book] or {}, {}
      for _, field in ipairs(fields) do byfield[field.field] = field end
      local state = run and run.books[book]
      if #fields > 0 or state or view.expanded[book] or view.filter then
        local file = kept.file_of(book)
        local stamp = file and (tostring(file.id) .. ":" .. tostring(file.indexed)) or ""
        local suffix = state and (state.local_error and " — local preparation failed" or not state.local_ready
          and " — preparing local proposals" or #fields == 0 and " — no local suggestions" or "") or ""
        out[#out + 1] = { key = review .. ":" .. book .. ":head", book = book,
          head = (view.expanded[book] and "▾ " or "▸ ") .. book .. "  " .. (bookman.get(book, "title") or "") .. suffix }
        local order = view.field_order[book] or {}; view.field_order[book] = order
        local known = {}; for _, field in ipairs(order) do known[field] = true end
        local function add(field)
          if not known[field] then known[field] = true; order[#order + 1] = field end
        end
        for _, field in ipairs(M.fields) do if byfield[field] or view.expanded[book] then add(field) end end
        for _, field in ipairs(fields) do add(field.field) end
        for _, field in ipairs(order) do
          local f = byfield[field]
          local plain = not f
          if f or view.expanded[book] then
            local key = review .. ":" .. book .. ":" .. field
            if not f then
              local accepted, revision = wit.accepted(book, field)
              f = { field = field, accepted = accepted, revision = revision,
                alts = { accepted or { field = field, value = wit.now(book, field) or "", source = "live", live = true } } }
            end
            -- Rank updates may change the source's order. The cycling order in
            -- this view keeps old identities and appends newly available ones.
            local identities, present = view.alternatives[key] or {}, {}
            for _, alt in ipairs(f.alts) do present[alternative(alt)] = alt end
            local ordered, nextids = {}, {}
            for _, identity in ipairs(identities) do
              if present[identity] then ordered[#ordered + 1] = present[identity]; nextids[#nextids + 1] = identity; present[identity] = nil end
            end
            for _, alt in ipairs(f.alts) do
              local identity = alternative(alt)
              if present[identity] then ordered[#ordered + 1] = alt; nextids[#nextids + 1] = identity; present[identity] = nil end
            end
            view.alternatives[key] = nextids
            local i
            for n, alt in ipairs(ordered) do if alternative(alt) == view.which[key] then i = n end end
            if not i then
              for n, alt in ipairs(ordered) do if f.proposed and alt.id == f.proposed.id then i = n; break end end
            end
            i = i or 1; view.which[key] = alternative(ordered[i])
            out[#out + 1] = { book = book, field = field, alts = ordered, i = i, key = key, stamp = stamp,
              accepted = f.accepted, stale = f.stale, accepted_revision = f.revision, plain = plain,
              badge = badge(book, field, ordered[i], file) }
          end
        end
      end
    end
    if not view.initial then
      for _, entry in ipairs(out) do
        if entry.alts then view.restore = entry.key; break end
      end
      view.restore = view.restore or out[2] and out[2].key
      view.initial = true
    end
    return out
  end
  -- an action as the module's actions say when it is taken: on a field's
  -- row, or anywhere if it is about the review
  local actions = {}
  for _, a in ipairs(get("screen").actions) do
    actions[a[1]] = function(e)
      local fn = get("actions")[a[1]]
      if fn and (e.alts or get("whole")[a[1]]) then return fn(e, e.alts and e.alts[e.i], view) end
    end
  end
  local function title()
    local cur = view.review
    for _, r in ipairs(wit.reviews()) do
      if r.id == cur then
        local name = r.name and ("review: " .. r.name) or "review"
        return view.deep and name .. "  (deep)" or name
      end
    end
    return "review"
  end
  uiman.list {
    title = title, screen = "review", follow = true, pass = "preview yank",
    columns = { { "", 3 }, { "Field", 12 }, "Live", "Accepted", "Proposed", { "Choice", 6 }, { "Score", 5 }, { "From", 14 } },
    items = entries,
    on_open = o and o.on_open,
    cursor = function() local key = view.restore; view.restore = nil; return key end,
    revision = function(e)
      if not e.alts then return "" end
      local parts = { e.stamp, tostring(e.accepted_revision), alternative(e.alts[e.i]) }
      for _, a in ipairs(e.alts) do
        parts[#parts + 1] = alternative(a) .. ":" .. tostring(a.agree) .. ":" .. tostring(a.disagree)
      end
      return table.concat(parts, "\0")
    end,
    row = function(e)
      if e.note then return { e.note, style = "note" } end
      if e.head then return { e.head, id = e.book, style = "head" } end
      local r = M.cells(e, wit.now(e.book, e.field))
      r.id = e.book
      return r
    end,
    actions = actions,
    band = { view = "about", title = "the row under the cursor", rows = function(e) return M.about(e) end },
    refresh = {
      proposed = false,
      records_changed = function()
        if setman.get("review_prune") then wit.prune(view.review) end
      end,
    },
  }
end

return M
