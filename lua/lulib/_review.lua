--- The review view (design 16, 18, 33, 34), a uiman.list on a review (wit).
--
-- One field's wits per row, under a heading per book; space cycles a row
-- through its alternatives. Accepting and rejecting only mark a row, and w
-- writes what is marked. A review keeps its proposals and marks until then,
-- however long, as what the record holds is read afresh; with the setting
-- review_prune it drops a proposal when the record comes to hold its value.
--
-- The screen "review": a accepts the alternative in view, e edits it
-- first, r rejects the row, u takes the mark off, space shows the next
-- alternative, w writes what is marked, y also adds its files of the sync folder
-- to the library, z shows what the review otherwise doesn't; s names the review, o opens another, n starts a new one, d
-- discards it, A adds books to it, E asks the online services about its
-- books, p drops what the record now holds; q closes.
-- keymap.set("review", key, action) rebinds them.
--
-- @library lulib._review
local bookman = require "bookman"
local check = require "lulib._check"
local kept = require "lulib._kept"
local propose = require "lulib._propose"
local wit = require "wit"

local M = {}
local own, get = require "lulib._expose" (M) -- internal (expose_modules)

-- Proposal rows are replaced when ranking changes. Track an alternative by
-- its content and provenance, independently of its temporary database id.
local function alternative(a)
  local parts = {}
  for _, name in ipairs { "value", "edited", "source", "file", "start", "stop", "op" } do
    local value = tostring(a[name])
    parts[#parts + 1] = #value .. ":" .. value
  end
  return table.concat(parts, "|")
end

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
own.screen = {
  actions = {
    { "accept", "a", "mark the alternative in view accepted" },
    { "edit", "e", "edit the alternative in view, and mark that accepted" },
    { "reject", "r", "mark the row rejected" },
    { "unmark", "u", "take the mark off the row" },
    { "next", "<Space>", "show the row's next alternative" },
    { "write", "w", "write what is marked" },
    { "sync", "y", "write what is marked, and add the review's sync folder files to the library" },
    { "deep", "z", "show or hide what the review otherwise doesn't show" },
    { "name", "s", "name the review, which keeps it under that name" },
    { "recall", "o", "open another review" },
    { "fresh", "n", "start a new review" },
    { "discard", "d", "discard the review" },
    { "add", "A", "add books to the review, by a filter" },
    { "sources", "E", "ask the online services about the review's books" },
    { "prune", "p", "drop what the record now holds" },
  },
  hint = { "accept", "edit", "reject", "next", "write", "deep", "recall" },
  views = { about = { kind = "band", size = 0.3 } }, -- what is known of the row's value
}
-- those that are about the review and not a row
own.whole = { write = true, sync = true, deep = true, name = true, recall = true, fresh = true, discard = true, add = true,
              sources = true, prune = true }
own.actions = {
  accept = function(_, alt) return wit.accept(alt.id, alt.edited) end,
  edit = function(e, alt)
    local value = uiman.input { prompt = e.field .. ": ", default = alt.edited or alt.value }
    if value then return wit.accept(alt.id, value) end
    return true
  end,
  reject = function(_, alt) return wit.reject(alt.id) end,
  unmark = function(_, alt) return wit.unmark(alt.id) end,
  next = function(e, _, view)
    view.which[e.key] = alternative(e.alts[e.i % #e.alts + 1])
    return true
  end,
  write = function()
    local batch, n = wit.write()
    if batch == nil then return nil, n end
    uiman.notify(n == 0 and "nothing is marked" or ("written: %d field%s"):format(n, n == 1 and "" or "s"))
    return true
  end,
  sync = function(_, _, view)
    local batch, n = wit.write()
    if batch == nil then return nil, n end
    local files = {}
    for _, book in ipairs(view.filter or wit.books { deep = true }) do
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
  name = function()
    local cur = wit.current()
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
      view.filter = nil
    end
    return true
  end,
  fresh = function(_, _, view)
    wit.new()
    view.filter = nil
    return true
  end,
  discard = function(_, _, view)
    local answer = uiman.input { prompt = "discard this review and its marks? (y/N) " }
    if answer and answer:lower():sub(1, 1) == "y" then
      wit.discard(wit.current())
      view.filter = nil
    end
    return true
  end,
  add = function(_, _, view)
    local filter = uiman.input { prompt = "add books by filter: " }
    if not filter or filter == "" then return true end
    local w <const> = propose.settings()
    for _, book in ipairs(bookman.ids(filter)) do
      propose.propose(book, w)
      if view.filter then view.filter[#view.filter + 1] = book end
    end
    return true
  end,
  sources = function(_, _, view)
    local books = view.filter or wit.books { deep = true }
    taskman.spawn(function()
      local net = require "net"
      for _, book in ipairs(books) do net.enrich(book) end
    end)
    uiman.notify(("asking the online services about %d book%s"):format(#books, #books == 1 and "" or "s"))
    return true
  end,
  prune = function()
    uiman.notify(("dropped %d"):format(wit.prune()))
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
  if not e.alts then return { { "", e.head or e.note or "" } } end
  local alt = e.alts[e.i]
  local value = alt.edited or alt.value
  local rows = {
    { e.field, value == "" and "(blank)" or value, style = "head" },
    { "now", wit.now(e.book, e.field) or "" },
    { "from", ("%s   %s%s"):format(alt.source, shown_score(alt.score), alt.hidden == 1 and "   (a review doesn't show it)" or "") },
    { "the pages", get("on_pages")(e.book, e.field, value) },
  }
  if alt.agree then rows[#rows + 1] = { "agrees", alt.agree } end
  if alt.disagree then rows[#rows + 1] = { "differs", alt.disagree } end
  for i, other in ipairs(e.alts) do
    if i ~= e.i then rows[#rows + 1] = { i == 1 and "first" or "also", ("%s   %s   %s"):format(other.value, shown_score(other.score), other.source) } end
  end
  return rows
end

--- A row's cells: the mark, field, the record's value, the alternative in
-- view (and which of how many), its score, where it came from and what
-- agrees.
function M.cells(entry, current)
  local alt = entry.alts[entry.i]
  local which = #entry.alts > 1 and (" (%d/%d)"):format(entry.i, #entry.alts) or ""
  local agree = alt.agree and ("agrees: " .. alt.agree) or (alt.disagree and ("differs: " .. alt.disagree) or "")
  local mark = alt.decision == "accept" and "+" or alt.decision == "reject" and "-" or ""
  return { mark, entry.field, current or "", ((alt.edited or alt.value) == "" and "(blank)" or alt.edited or alt.value) .. which, shown_score(alt.score), alt.source, agree }
end

--- Opens the view on the current review, and returns when it closes.
-- @tparam[opt] {integer,...} books only these books' proposals
-- @tparam[opt] table o `{ deep= }`: show what a review otherwise doesn't
function M.open(books, o)
  local which = {} -- per book and field, the alternative in view
  local view = { which = which, filter = books, deep = o and o.deep }
  if setman.get("review_prune") then wit.prune() end
  -- per book with wits, a heading and a row per field
  local function entries()
    local out = {}
    local review = wit.current()
    local all, books = wit.all { review = review, deep = view.deep }
    for _, book in ipairs(view.filter or books) do
      local fields = all[book] or {}
      local file = kept.file_of(book)
      local stamp = file and (tostring(file.id) .. ":" .. tostring(file.indexed)) or ""
      if #fields > 0 then
        local title = bookman.get(book, "title")
        out[#out + 1] = { key = review .. ":" .. book .. ":head", book = book, head = title and title ~= "" and title or ("book " .. book) }
        for _, f in ipairs(fields) do
          local key = review .. ":" .. book .. ":" .. f.field
          local i
          for n, a in ipairs(f.alts) do
            if alternative(a) == which[key] then i = n break end
          end
          if not i then
            for n, a in ipairs(f.alts) do
              if a.decision then i = n end
            end
          end
          i = math.min(i or 1, #f.alts)
          which[key] = alternative(f.alts[i])
          out[#out + 1] = { book = book, field = f.field, alts = f.alts, i = i, key = key, stamp = stamp }
        end
      end
    end
    if #out == 0 then out[1] = { note = "no proposals for these books: :propose makes them" } end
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
    local cur = wit.current()
    for _, r in ipairs(wit.reviews()) do
      if r.id == cur then
        local name = r.name and ("review: " .. r.name) or "review"
        return view.deep and name .. "  (deep)" or name
      end
    end
    return "review"
  end
  uiman.list {
    title = title, screen = "review", follow = true,
    columns = { { "", 1 }, { "Field", 16 }, "Record", "Proposed", { "Score", 5 }, { "From", 12 }, { "Sources", 20 } },
    items = entries,
    revision = function(e)
      if not e.alts then return "" end
      local parts = { e.stamp, alternative(e.alts[e.i]) }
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
        if setman.get("review_prune") then wit.prune() end
      end,
    },
  }
end

return M
