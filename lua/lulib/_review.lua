--- Review contributions alongside the live record and review-local accepted choice.
-- Space cycles alternatives from every review. Accepting or editing updates
-- this review's choice. Writing requires confirmation and preserves newer edits.
-- @library lulib._review
local bookman = require "bookman"
local check = require "lulib._check"
local completion = require "lulib._completion"
local evidence = require "lulib._evidence"
local kept = require "lulib._kept"
local propose = require "lulib._propose"
local wit = require "wit"

setman.create("review_changed", { default = "keep", choices = { "keep", "drop", "rerun" },
  help = "when opening a review whose field values changed: keep and flag, drop stale contributions, or rerun changed fields" })
setman.create("review_batch", { default = 25,
  help = "books loaded per automatic review fetch; positive integer" })
setman.create("review_expand", { default = "proposals", choices = { "never", "all", "proposals", "arrival" },
  help = "automatic expansion: never, all fields on load, proposed fields on load, or proposed fields on each arrival" })
local M = {}
local own, get = require "lulib._expose" (M) -- internal (expose_modules)

-- Proposal rows are replaced when ranking changes. Track an alternative by
-- its content and provenance, independently of its temporary database id.
local function alternative(a)
  local parts = {}
  for _, name in ipairs { "review", "value", "source", "file", "start", "stop", "op" } do
    local value = tostring(name == "review" and (a.origin_review or a.review) or name == "value" and (a.edited or a.value) or a[name])
    parts[#parts + 1] = #value .. ":" .. value
  end
  return table.concat(parts, "|")
end

--- Field order when a book is expanded; newly encountered fields append.
M.fields = { "title", "authors", "pubdate", "tags", "publisher", "series", "series_index", "identifiers", "languages" }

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

local function counted(n, noun) return ("%d %s%s"):format(n, noun, n == 1 and "" or "s") end

--- Confirms stale books and the exact write before submitting any changes.
function M.write(view, own_values)
  local snapshot = own_values and wit.prepare_from(view.review, view.filter, view.deep) or wit.prepare(view.review, view.filter)
  if #snapshot.fields == 0 then uiman.notify("No field decisions to write."); return true, nil, true end
  local stale, clears = wit.stale(snapshot), {}
  snapshot.allow_stale = {}
  local count = 0
  for _, book in ipairs(stale) do count = count + #book.fields end
  for i, book in ipairs(stale) do
    if not snapshot.allow_stale[book.book] and not clears[book.book] then
      local candidate = book.fields[1].candidate
      local metadata = bookman.get(book.book)
      local _, action = uiman.pick({ "Write", "Write all", "Clear", "Clear all", "Skip these", "Cancel" }, {
        title = ("%s in %s — %s — %s: %s"):format(counted(count, "stale decision"), counted(#stale, "book"),
          metadata and metadata.title or tostring(book.book), candidate.field, candidate.edited or candidate.value) })
      if not action or action >= 5 then return true, nil, false end
      local all = action == 2 or action == 4
      for j = all and 1 or i, all and #stale or i do
        snapshot.allow_stale[stale[j].book] = action <= 2 and stale[j].live or nil
        clears[stale[j].book] = action > 2 and stale[j].fields[1].candidate.id or nil
      end
    end
  end
  local fields, books = {}, {}
  for _, field in ipairs(snapshot.fields) do if not clears[field.candidate.book] then fields[#fields + 1] = field end end
  for book in pairs(clears) do books[#books + 1] = book end
  snapshot.fields = fields
  local prompt = #fields > 0 and "Write " .. counted(#fields, "field") or ""
  if #books > 0 then
    prompt = prompt .. (#fields > 0 and " and clear " or "Clear ") .. counted(#books, "book") .. " from this review"
  end
  local answer = uiman.input { prompt = prompt .. "? (y/N) " }
  if not answer or answer:lower() ~= "y" then return true, nil, false end
  local batch, n = wit.write(snapshot)
  if not batch then return nil, n end
  local cleared = wit.clear_books(snapshot.review, books, clears)
  local message = n > 0 and counted(n, "field") .. " written." or ""
  if cleared > 0 then message = message .. (n > 0 and " " or "") .. counted(cleared, "book") .. " cleared from this review." end
  if cleared < #books then
    message = message .. (message ~= "" and " " or "") .. counted(#books - cleared, "book") .. " skipped because the review changed."
  end
  uiman.notify(message)
  return true, nil, true
end
own.screen = {
  actions = {
    { "accept", "a", "accept the displayed value (book header: displayed book proposals), then advance" },
    { "accept_all", "A", "accept displayed/default proposals for all unresolved fields" },
    { "edit", "<CR> e", "edit the alternative in view, and mark that accepted" },
    { "reject", "r", "reject the displayed proposal" },
    { "clear", "c", "accept a blank value for this field" },
    { "unmark", "u", "take the mark off the row" },
    { "next", "<Space>", "show the row's next alternative" },
    { "write", "w", "write accepted values after confirmation" },
    { "write_own", "W", "write this review's suggestions after confirmation" },
    { "from_review", "f", "select this review's suggestion for the field" },
    { "from_review_all", "F", "select this review's suggestions for all fields" },
    { "drop_changed", "<M-c>", "drop contributions whose current value changed" },
    { "rerun_changed", "C", "rerun changed fields with the original generation choices" },
    { "sync", "y", "write what is marked, and add the review's sync folder files to the library" },
    { "deep", "z", "show or hide what the review otherwise doesn't show" },
    { "name", "s", "name the review, which keeps it under that name" },
    { "recall", "o", "open another review" },
    { "fresh", "n", "start a new review" },
    { "discard", "d", "discard the review" },
    { "add", "<M-a>", "add books to the review, by a filter" },
    { "sources", "E", "ask the online services about the review's books" },
    { "prune", "p", "drop what the record now holds" },
    { "expand", "x", "expand or collapse this book's fields" },
    { "expand_all", "X", "expand or collapse all visible books" },
    { "expand_proposals", "<M-x>", "expand or collapse this book's proposed fields" },
    { "expand_proposals_all", "<M-X>", "expand or collapse proposed fields for all loaded books" },
    { "evidence", "i", "show the selected value's evidence on its page" },
    { "stop", "S", "stop proposal generation for this review" },
  },
  hint = { "accept", "accept_all", "edit", "clear", "reject", "next", "write", "expand" },
  place = { kind = "band", size = 0.3 },
  views = { about = { kind = "over" } }, -- information and evidence beside the preview
}
-- those that are about the review and not a row
own.whole = { accept = true, accept_all = true, reject = true, edit = true, write = true, sync = true, deep = true, name = true, recall = true, fresh = true, discard = true, add = true,
              sources = true, prune = true, expand = true, expand_all = true, expand_proposals = true,
              expand_proposals_all = true, stop = true, write_own = true, from_review_all = true, drop_changed = true, rerun_changed = true }
local function expand(e, view, mode, all)
  local target = view.expanded[e.book] == mode and "closed" or mode
  for _, book in ipairs(all and view.order or {e.book}) do view.expanded[book] = target end
  if e.field then view.last_field[e.book] = e.field end
  if target == "closed" or target == "proposals" and e.plain then
    view.restore = view.review .. ":" .. e.book .. ":head"
  else
    view.restore = e.field and e.key or view.last_field[e.book]
      and (view.review .. ":" .. e.book .. ":" .. view.last_field[e.book]) or e.key
  end
  return true
end
own.actions = {
  evidence = function(e, alt)
    local result = evidence.find(e.book, e.field, alt.edited or alt.value, alt)
    if not result.location then uiman.notify(result.reason or "No matching passage in indexed text."); return true end
    return uiman.preview(e.book, result.location)
  end,
  expand = function(e, _, view)
    if not e.book then return true end
    return expand(e, view, "all")
  end,
  expand_all = function(e, _, view)
    return expand(e.book and e or {book=view.order[1],key=e.key}, view, "all", true)
  end,
  expand_proposals = function(e, _, view)
    if not e.book then return true end
    return expand(e, view, "proposals")
  end,
  expand_proposals_all = function(e, _, view)
    return expand(e.book and e or {book=view.order[1],key=e.key}, view, "proposals", true)
  end,
  stop = function(_, _, view) require("lulib._generation").cancel(view.review); return true end,
  accept = function(e, alt, view)
    local candidates=e.head and view.candidates(e.book) or not alt.live and {alt} or {}
    wit.accept_many(candidates,view.review)
    view.advance(e,e.head~=nil)
    return true
  end,
  accept_all = function(_,_,view)
    wit.accept_many(view.candidates(nil,true),view.review)
    return true
  end,
  clear = function(e, _, view)
    return wit.manual(view.review, e.book, e.field, "")
  end,
  edit = function(e, alt, view)
    if not e.field then return expand(e, view, "all") end
    local value = uiman.input {
      prompt = e.field .. ": ",
      default = e.accepted and (e.accepted.edited or e.accepted.value) or wit.now(e.book, e.field) or "",
      suggestions = completion.for_field(e.book, e.field, e.alts),
      separator = completion.separator(e.field),
    }
    if value then return wit.manual(view.review, e.book, e.field, value) end
    return true
  end,
  reject = function(e,alt,view)
    local candidates=view.rejectable(e.book,e.field,alt and alt.id)
    wit.reject_many(candidates,view.review)
    view.advance(e,true)
    return true
  end,
  unmark = function(e, alt, view) return alt.id and wit.unmark(alt.id, view.review) or true end,
  next = function(e, _, view)
    view.which[e.key] = alternative(e.alts[e.i % #e.alts + 1])
    return true
  end,
  from_review = function(e,_,view) view.select_origin(e.book,e.field);return true end,
  from_review_all = function(_,_,view) view.select_origin();return true end,
  drop_changed = function(_, _, view) uiman.notify(("Cleared %d stale books from this review."):format(wit.drop_changed(view.review))); return true end,
  rerun_changed = function(_, _, view)
    local n, err = propose.changed(view.review)
    if not n then return nil, err end
    uiman.notify(("Regenerated %d changed fields."):format(n)); return true
  end,
  write = function(e, _, view) view.advance(e,true);return M.write(view, false) end,
  write_own = function(e, _, view) view.advance(e,true);return M.write(view, true) end,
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
    view.explicit, view.filter = nil, {}
    return true
  end,
  deep = function(_, _, view)
    view.deep = not view.deep
    view.known = {}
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
    if view.workspace=="sync" then return nil,"Open saved reviews in the Review workspace." end
    local list, labels = wit.reviews(), {}
    for i, r in ipairs(list) do labels[i] = get("label")(r) end
    local _, i = uiman.pick(labels, { title = "reviews" })
    if i then
      wit.open(list[i].id)
      view.review = list[i].id
      view.explicit, view.filter = nil, {}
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
    if view.workspace=="sync" then wit.discard(view.review);view.review=wit.sync()
    else view.review=wit.new() end
    view.explicit, view.filter = nil, {}
    return true
  end,
  discard = function(_, _, view)
    local answer = uiman.input { prompt = "discard this review's contributions? (y/N) " }
    if answer and answer:lower():sub(1, 1) == "y" then
      require("lulib._generation").cancel(view.review)
      wit.discard(view.review)
      view.review = view.workspace=="sync" and wit.sync() or wit.current()
      view.explicit, view.filter = nil, {}
    end
    return true
  end,
  add = function(_, _, view)
    if view.workspace=="sync" then return nil,"Sync membership follows the sync folder." end
    local filter = uiman.input { prompt = "add books by filter: " }
    if not filter or filter == "" then return true end
    local w <const> = wit.context(view.review) or propose.settings()
    for _, book in ipairs(bookman.ids(filter)) do
      propose.propose(book, w, view.review)
      view.add(book)
    end
    return true
  end,
  sources = function(_, _, view)
    local books = view.filter or wit.books { review = view.review, deep = true }
    local options=require("lulib._dialogs").review_sources(view.review)
    if not options then return true end
    if require("lulib._generation").enrich(view.review, books, options) then
      uiman.notify(("Retrieving additional sources for %d book%s."):format(#books, #books == 1 and "" or "s"))
    else uiman.notify("Additional review sources are already being retrieved.") end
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
function own.on_pages(book, field, value, alt)
  local result = evidence.find(book, field, value, alt)
  if not result.found then return result.reason end
  return ("%d of %d word%s found"):format(result.found, result.words, result.words == 1 and "" or "s")
end

--- What the information pane says of a row: the value in view, what the
-- record has, where it came from, what the pages say, and the other values.
-- @treturn {table,...} rows of `{ label, text, style= }`
function M.about(e)
  if not e.alts then
    local book = e.book and bookman.get(e.book)
    local ids = {}
    for kind, value in pairs(book and book.idents or {}) do ids[#ids + 1] = kind .. ":" .. value end
    table.sort(ids)
    return { { "", e.head or e.note or "" },
    { "authors", book and (type(book.authors)=="table" and table.concat(book.authors," & ") or book.authors) or "" },
    { "identifiers", table.concat(ids, "; ") },
    { "background", "⟳ preparing or retrieving proposals; ✦ unvisited arrivals; ! failure" },
    { "badges", "✓ accepted; ● all words found; ◐ some words; ○ no words; = both values; ✗ current only; · unchecked; ! changed" } } end
  local alt = e.alts[e.i]
  local value = alt.edited or alt.value
  local rows = {
    { e.field .. ": " .. (value == "" and "(blank)" or value), style = "head" },
    { "live", wit.now(e.book, e.field) or "" },
    { "accepted", e.accepted and (e.accepted.edited or e.accepted.value) or "(live value)" },
    { "review", tostring(alt.review_name or alt.review or "manual") },
    { "from", ("%s   %s%s"):format(alt.source, shown_score(alt.score), alt.hidden == 1 and "   (a review doesn't show it)" or "") },
    { "the pages", get("on_pages")(e.book, e.field, value, alt) },
  }
  local result = evidence.find(e.book, e.field, value, alt)
  if result.location then
    local first = true
    for line in result.passage:gmatch("[^\n]+") do
      rows[#rows + 1] = { first and ("page " .. result.location.page) or "", line }
      first = false
    end
    rows[#rows + 1] = { "navigate", "Show this passage with the review’s evidence action." }
  end
  if e.stale then rows[#rows + 1] = { "changed", "Current value changed since review.", style = "warn" } end
  if alt.agree then rows[#rows + 1] = { "agrees", alt.agree } end
  if alt.disagree then rows[#rows + 1] = { "differs", alt.disagree } end
  for i, other in ipairs(e.alts) do
    if i ~= e.i then rows[#rows + 1] = { i == 1 and "first" or "also", ("%s   %s   %s"):format(other.value, shown_score(other.score), other.source) } end
  end
  return rows
end

--- A row's cells: badge, field, live value, review-local accepted value, displayed
-- proposal, alternative count, confidence and source with originating review.
function M.cells(entry, current)
  local alt = entry.alts[entry.i]
  local which = not alt.live and ("%d/%d"):format(entry.i, #entry.alts) or ""
  local mark = (entry.accepted and alt.id and (alt.id == entry.accepted.id or alt.id == entry.accepted.origin_candidate) or alt.decision == "accept") and "✓"
    or alt.decision == "reject" and "×" or " "
  mark = mark .. (entry.badge or M.marks.silent) .. (entry.stale and "!" or "")
  local label = entry.field:gsub("^identifier:", "id:")
  return { mark, label, current or "", entry.accepted and (entry.accepted.edited or entry.accepted.value) or "",
    entry.stale and "<value changed; proposal stale>" or alt.live and "" or
      ((alt.edited or alt.value) == "" and "(blank)" or alt.edited or alt.value), which, shown_score(alt.score),
    alt.source .. ((alt.origin_review or alt.review) and (" [review " .. (alt.origin_review or alt.review) .. "]") or "") }
end

--- Opens the view on the current review, and returns when it closes.
-- @tparam[opt] {integer,...} books only these books' proposals
-- @tparam[opt] table o `{ review=, deep=, changed=, operation=, on_open= }`:
-- captured review, hidden fields, changed-value policy (keep, drop, rerun),
-- optional local-first operation and callback after creating the panel.
function M.open(books, o)
  local generation = require "lulib._generation"
  local workspace = o and o.workspace or "review"
  if not lulib.headless then uiman.workspace(workspace) end
  local which = {} -- per book and field, the alternative in view
  local review = o and o.review or wit.current()
  local operation = o and o.operation or generation.get(review)
  local batch = setman.get("review_batch")
  assert(math.tointeger(batch) and batch > 0, "review_batch must be a positive integer")
  local view = { which = which, explicit = books, filter = {}, deep = o and o.deep, review = review,
    expanded = {}, last_field = {}, order = {}, field_order = {}, alternatives = {}, operation = operation,
    known = {}, unseen = {}, evidence = {}, limit = batch, scope = {}, loaded = {}, available = {}, workspace = workspace }
  local function load()
    local before = #view.loaded
    for i=before+1,math.min(#view.available,view.limit) do view.loaded[i]=view.available[i] end
    view.order=view.loaded
    return #view.loaded-before
  end
  view.add = function(book)
    for _, existing in ipairs(view.scope) do if existing==book then return end end
    view.scope[#view.scope+1]=book
  end
  local function selected(field,book)
    local key=view.review..":"..book..":"..field.field
    for _,alt in ipairs(field.alts) do if alternative(alt)==view.which[key] then return alt end end
    return field.accepted or field.proposed
  end
  view.candidates=function(only_book,unresolved)
    local out={}
    local all,order=wit.all{review=view.review,books=view.filter,deep=view.deep}
    for _,book in ipairs(order) do if not only_book or book==only_book then
      for _,field in ipairs(all[book]) do
        local alt=selected(field,book)
        if alt and alt.id and (not unresolved or not field.accepted) then out[#out+1]=alt end
      end
    end end
    return out
  end
  view.rejectable=function(book,field,displayed)
    local out={}
    for _,f in ipairs(wit.get(book,{review=view.review,deep=view.deep})) do
      if not field or f.field==field then for _,alt in ipairs(f.alts) do
        if alt.id and (not f.accepted or alt.id~=f.accepted.id or alt.id==displayed) then out[#out+1]=alt end
      end end
    end
    return out
  end
  view.select_origin=function(only_book,only_field)
    local all,order=wit.all{review=view.review,books=view.filter,deep=view.deep}
    for _,book in ipairs(order) do if not only_book or book==only_book then
      for _,f in ipairs(all[book]) do if not only_field or f.field==only_field then
        for _,alt in ipairs(f.alts) do if alt.review==view.review and alt.active==1 then
          view.which[view.review..":"..book..":"..f.field]=alternative(alt);break
        end end
      end end
    end end
  end
  view.advance=function(e,bookwise)
    if bookwise then
      local later,earlier={},{}
      local seen=false
      for _,book in ipairs(view.available) do
        if book==e.book then seen=true elseif seen then later[#later+1]=book else table.insert(earlier,1,book) end
      end
      for _,book in ipairs(earlier) do later[#later+1]=book end
      view.next_books=later
    end
    for i,row in ipairs(view.rows or {}) do if row.key==e.key then
      for j=i+1,#view.rows do
        local nextrow=view.rows[j]
        if not bookwise or nextrow.book~=e.book then
          view.restore=nextrow.book~=e.book and (view.review..":"..nextrow.book..":head") or nextrow.key
          return
        end
      end
      break
    end end
    for i,book in ipairs(view.available) do if book==e.book and view.available[i+1] then
      view.limit=math.max(view.limit,i+1);load()
      view.restore=view.review..":"..view.available[i+1]..":head";return
    end end
    view.restore=e.book and (view.review..":"..e.book..":head") or nil
  end
  wit.refresh(view.review)
  local policy = o and o.changed or setman.get("review_changed")
  if policy == "drop" then wit.drop_changed(view.review)
  elseif policy == "rerun" then
    local n, err = propose.changed(view.review)
    if not n then uiman.notify(err, "warn") end
  end
  if setman.get("review_prune") then wit.prune(view.review) end
  local function badge(book, field, alt, file, live)
    if alt.live or not file or field == "tags" or field == "languages" then return M.marks.silent end
    local cache = view.evidence[book]
    if not cache or cache.file ~= file.id or cache.stamp ~= file.indexed then
      cache = { file = file.id, stamp = file.indexed, kept = kept.open(file.id, file.indexed) }
      view.evidence[book] = cache
    end
    local proposed = cache.kept:get("check", field .. "\0" .. (alt.edited or alt.value))
    if not proposed or proposed[2] == 0 then return M.marks.silent end
    local current = live ~= "" and cache.kept:get("check", field .. "\0" .. live)
    local full, now_full = proposed[1] == proposed[2], current and current[2] > 0 and current[1] == current[2]
    if full then return now_full and M.marks.both or M.marks.better end
    if proposed[1] > 0 then return M.marks.partly end
    return now_full and M.marks.against or M.marks.neither
  end
  local groups, dirty = {}, {}
  local function entries(affected)
    local out, review = {}, view.review
    local run = generation.get(review)
    if view.order_review ~= review then
      groups, affected = {}, nil
      view.order_review, view.field_order, view.alternatives = review, {}, {}
      view.expanded, view.last_field, view.known, view.unseen = {}, {}, {}, {}
      view.evidence, view.scope, view.filter, view.limit = {}, {}, {}, batch
      view.loaded, view.available = {}, {}
      view.operation, view.initial = run, nil
    end
    local scope = workspace=="sync" and bookman.ids("in:sync") or view.explicit or wit.scope(review)
    if workspace=="sync" then
      table.sort(scope,function(a,b) return a>b end)
      local stamp=table.concat(scope,",")
      if stamp~=view.sync_stamp then wit.sync_scope(scope);view.sync_stamp=stamp end
    end
    local known_scope = {}; for _, book in ipairs(view.scope) do known_scope[book] = true end
    for _, book in ipairs(scope) do
      if not known_scope[book] then view.scope[#view.scope + 1] = book; known_scope[book] = true end
    end
    if workspace=="sync" then
      local present={};for _,book in ipairs(scope) do present[book]=true end
      local function retain(list) local out={};for _,book in ipairs(list) do if present[book] then out[#out+1]=book end end;return out end
      view.scope=retain(view.scope); view.loaded=retain(view.loaded);view.available=retain(view.available)
    end
    view.filter=view.scope
    local pending=wit.books {review=review,deep=view.deep}
    if workspace~="sync" then
      local eligible={};for _,book in ipairs(pending) do eligible[book]=true end
      local function remaining(list) local out={};for _,book in ipairs(list) do if eligible[book] then out[#out+1]=book end end;return out end
      view.loaded=remaining(view.loaded);view.available=remaining(view.available)
    end
    local known_available={}
    for _,book in ipairs(view.available) do known_available[book]=true end
    for _,book in ipairs(pending) do
      if (known_scope[book] or not view.explicit and not run) and not known_available[book] then
        view.available[#view.available+1]=book; known_available[book]=true
      end
    end
    if workspace=="sync" then
      table.sort(scope,function(a,b) return a>b end)
      for _,book in ipairs(scope) do
        if not known_available[book] then view.available[#view.available+1]=book;known_available[book]=true end
      end
    end
    load()
    local live = {}
    local function current(book, field)
      live[book] = live[book] or {}
      if live[book][field] == nil then live[book][field] = wit.now(book, field) or "" end
      return live[book][field]
    end
    local rebuild = {}
    for _, book in ipairs(view.order) do
      if not affected or affected[book] or not groups[book] then rebuild[#rebuild + 1] = book end
    end
    local all = wit.all { review = review, deep = true, books = rebuild, now = current }
    local auto = setman.get("review_expand")
    local function book_rows(book)
      local out = {}
      local fields, byfield, present = all[book] or {}, {}, {}
      local metadata = bookman.get(book)
      local nproposals, nfields = 0, 0
      local known = view.known[book]
      local unseen = view.unseen[book] or {}; view.unseen[book] = unseen
      for _, f in ipairs(fields) do
        local visible,rejected={},false
        for _,alt in ipairs(f.alts) do
          rejected=rejected or alt.decision=="reject"
          if view.deep or (alt.hidden~=1 and alt.decision~="reject") or f.accepted and alt.id==f.accepted.id then visible[#visible+1]=alt end
        end
        f.rejected=rejected and #visible==0
        f.alts=visible
        if #visible==0 then f.alts={{field=f.field,value=current(book,f.field),source="live",live=true}};f.proposed=nil end
        byfield[f.field] = f
        local count = 0
        for _, alt in ipairs(f.alts) do
          if not alt.live and alt.review == review and alt.active == 1 then
            count = count + 1
            local identity = f.field .. "\0" .. alternative(alt)
            present[identity] = true
            if known and not known[identity] then
              unseen[f.field] = unseen[f.field] or {}; unseen[f.field][identity] = true
              if auto == "arrival" and view.expanded[book] == "closed" then view.expanded[book] = "proposals" end
            end
          end
        end
        f.count = count
        if count > 0 then nproposals, nfields = nproposals + count, nfields + 1 end
      end
      local new, new_fields = 0, 0
      for field, identities in pairs(unseen) do
        local count = 0
        for identity in pairs(identities) do
          if present[identity] then count = count + 1 else identities[identity] = nil end
        end
        if count > 0 then new, new_fields = new + count, new_fields + 1 else unseen[field] = nil end
      end
      view.known[book] = present
      if not view.expanded[book] then view.expanded[book] = auto == "never" and "closed" or auto == "all" and "all" or "proposals" end
      local mode = view.expanded[book]
      local state = generation.book_status(review, book)
      local symbols = (state and state.pending and "⟳ " or "") .. (state and state.failed and "! " or "")
      local news = new > 0 and ("✦ %d new in %d field%s  "):format(new, new_fields, new_fields == 1 and "" or "s") or ""
      out[#out + 1] = { key = review .. ":" .. book .. ":head", book = book, mode = mode,
        proposals = nproposals, fields = nfields, new_proposals = new, new_fields = new_fields,
        pending = state and state.pending or false,
        head = (mode == "closed" and "▸ " or "▾ ") .. symbols .. news
          .. (metadata and (type(metadata.authors)=="table" and table.concat(metadata.authors," & ") or metadata.authors) or "Unknown") .. " - " .. (metadata and metadata.title or "") .. (state and state.cancelled and " — stopped" or "") }
      local order = view.field_order[book] or {}; view.field_order[book] = order
      local known_fields = {}; for _, field in ipairs(order) do known_fields[field] = true end
      local function add(field)
        if not known_fields[field] then known_fields[field] = true; order[#order + 1] = field end
      end
      for _, field in ipairs(M.fields) do
        if field == "identifiers" then
          local kinds = {}
          if mode == "all" then for kind in pairs(metadata and metadata.idents or {}) do kinds[#kinds + 1] = kind end end
          table.sort(kinds)
          for _, kind in ipairs(kinds) do add("identifier:" .. kind) end
          for _, f in ipairs(fields) do if f.field:match("^identifier:") then add(f.field) end end
        elseif byfield[field] or mode == "all" then add(field) end
      end
      for _, field in ipairs(fields) do if field.field ~= "identifiers" then add(field.field) end end
      local file
      if mode ~= "closed" then
        file = kept.file_of(book)
      end
      local stamp = file and (tostring(file.id) .. ":" .. tostring(file.indexed)) or ""
      for _, field in ipairs(order) do
        local f = byfield[field]
        local plain = not f or f.count == 0 and not f.accepted
        if (mode == "all" or mode == "proposals" and not plain) and not (f and f.rejected and not view.deep) then
          local key = review .. ":" .. book .. ":" .. field
          if not f then
            local accepted, revision = wit.accepted(book, field, review)
            f = { field = field, accepted = accepted, revision = revision,
              alts = { accepted or { field = field, value = current(book, field), source = "live", live = true } } }
          end
          local identities, available = view.alternatives[key] or {}, {}
          for _, alt in ipairs(f.alts) do available[alternative(alt)] = alt end
          local ordered, nextids = {}, {}
          for _, identity in ipairs(identities) do
            if available[identity] then ordered[#ordered + 1] = available[identity]; nextids[#nextids + 1] = identity; available[identity] = nil end
          end
          for _, alt in ipairs(f.alts) do
            local identity = alternative(alt)
            if available[identity] then ordered[#ordered + 1] = alt; nextids[#nextids + 1] = identity; available[identity] = nil end
          end
          local grouped, groupids = {}, {}
          for _, own in ipairs {true, false} do
            for n, alt in ipairs(ordered) do
              if (alt.review == review or alt.live == true) == own then
                grouped[#grouped + 1] = alt; groupids[#groupids + 1] = nextids[n]
              end
            end
          end
          ordered, nextids = grouped, groupids
          view.alternatives[key] = nextids
          local i
          for n, alt in ipairs(ordered) do if alternative(alt) == view.which[key] then i = n end end
          if not i then for n, alt in ipairs(ordered) do if f.proposed and alt.id == f.proposed.id then i = n; break end end end
          if not i and f.accepted then
            for n, alt in ipairs(ordered) do if alt.id == f.accepted.id then i = n; break end end
          end
          i = i or 1; view.which[key] = alternative(ordered[i])
          local value = current(book, field)
          out[#out + 1] = { book = book, field = field, alts = ordered, i = i, key = key, stamp = stamp,
            accepted = f.accepted, stale = f.stale, accepted_revision = f.revision, plain = plain, current = value,
            badge = badge(book, field, ordered[i], file, value) }
        end
      end
      return out
    end
    for _, book in ipairs(rebuild) do groups[book] = book_rows(book) end
    local visible = {}
    for _, book in ipairs(view.order) do
      visible[book] = groups[book]
      for _, entry in ipairs(groups[book]) do out[#out + 1] = entry end
    end
    groups = visible
    if not view.initial then
      for _, entry in ipairs(out) do if entry.alts then view.restore = entry.key; break end end
      view.restore = view.restore or out[1] and out[1].key
      view.initial = true
    end
    if view.next_books then
      local heads={};for _,entry in ipairs(out) do if entry.head then heads[entry.book]=entry.key end end
      for _,book in ipairs(view.next_books) do if heads[book] then view.restore=heads[book];break end end
      view.next_books=nil
    end
    view.rows=out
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
    local r = wit.info(cur)
    if r then
      local name = r.name and ("review: " .. r.name) or "review"
      return view.deep and name .. "  (deep)" or name
    end
    return "review"
  end
  local function status()
    local r=wit.info(view.review)
    local counts=wit.summary(view.review)
    local operation=generation.status(view.review)
    if operation then counts.submitted=math.max(counts.submitted,operation.total) end
    return {r and r.name and r.name~="" and r.name or ("Review "..view.review),
      ("%d/%d books  %d accepted  %d unresolved   %d  ⫶☰ %d%s"):format(
        counts.books,counts.submitted,counts.accepted,counts.unresolved,counts.proposals,counts.fields,
        operation and not (operation.local_done and operation.sources_done) and "  ⟳" or "")}
  end
  local closed = uiman.list {
    title = title, screen = "review", workspace = workspace, follow = true,
    status = status,
    columns = { { "", 3 }, { "Field", 12 }, "Live", "Accepted", "Proposed", { "Choice", 6 }, { "Score", 5 }, { "From", 14 } },
    items = entries,
    refresh_items = function()
      local changed = dirty
      dirty = {}
      return entries(changed)
    end,
    validate_items = function(entry) return entries(entry and { [entry.book] = true } or nil) end,
    on_open = o and o.on_open,
    on_select = function(e,i,displayed)
      local more=displayed and displayed.near_end and #view.loaded<#view.available
      if more then view.limit=view.limit+batch; load() end
      if not e.field then return more end
      local unseen = view.unseen[e.book]
      if unseen and unseen[e.field] then
        unseen[e.field] = nil
        if dirty then dirty[e.book] = true end
        return true
      end
      return more
    end,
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
      local r = M.cells(e, e.current)
      r.id = e.book
      return r
    end,
    actions = actions,
    band = { view = "about", title = "review information and evidence", rows = function(e) return M.about(e) end },
    refresh = {
      proposed = function(ev)
        if ev.book then
          if dirty then dirty[ev.book] = true end
          view.evidence[ev.book] = nil
        else dirty, view.evidence = nil, {} end
      end,
      records_changed = function(ev)
        local books = ev.ids and #ev.ids > 0 and ev.ids or nil
        wit.refresh(view.review, books)
        if books and not setman.get("review_prune") then
          for _, book in ipairs(books) do
            if dirty then dirty[book] = true end
            view.evidence[book] = nil
          end
        else
          dirty, view.evidence = nil, {}
          if setman.get("review_prune") then wit.prune(view.review) end
        end
      end,
    },
  }
  if closed and not lulib.headless and uiman.workspace()==workspace then uiman.workspace("library") end
end

return M
