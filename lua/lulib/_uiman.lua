--- uiman.list and uiman.form, written in Lua on uiman.panel: a sequence
-- shown one item to a row, and a record one field to a row. Each waits
-- until it closes, and reads its items again after each key it handles
-- and each event it refreshes on.
--
--     scrnman.create("review", { actions = { { "accept", "a", "accept the proposal" } }, hint = { "accept" } })
--     uiman.list {
--       title = "review", screen = "review", columns = { "Field", "Record", "Proposed" }, follow = true,
--       items = function() return entries(books) end,
--       row = function(e) return { e.field, e.now, e.value, id = e.book } end,
--       actions = { accept = function(e) return require("wit").accept(e.candidate_id) end },
--       refresh = { "records_changed" },
--     }
--
--     uiman.form {
--       title = "settings",
--       record = function() return { pages = setman.get("pages"), ocr = setman.get("ocr") } end,
--       fields = { "pages", { "ocr", "OCR" } },
--       edit = function(field, value) setman.set(field, value) end,
--     }
--
-- @library lulib._uiman
local M = {}
local own, get = require "lulib._expose" (M) -- internal functions (expose_modules)

-- One of each screen at a time. A screen opened again while it is open goes to the
-- open one, so nothing it holds is lost and two of them are never up by chance. `:new
-- COMMAND` opens another all the same.
local newest = setmetatable({}, { __mode = "v" }) -- the screen's name -> the last one opened
local again = {} -- task id -> true: this task may open one that is open
local panel = uiman.panel

local function alive(q)
  local ok, open = pcall(q.is_open, q)
  return ok and open
end

--- uiman.panel, but for a screen open already (not one of its views, nor a dialog),
-- when it moves the cursor to the open one, says so, and returns nil.
function uiman.panel(spec)
  local name = not spec.view and not spec.dialog and spec.screen
  local key = name and ((spec.workspace or "") .. ":" .. name)
  local open = key and newest[key]
  if open and alive(open) and not again[taskman.self()] then
    open:focus()
    uiman.notify(("%s is already open, and the cursor is in it (:new %s opens another)"):format(name, name))
    return nil
  end
  local p = panel(spec)
  if key then newest[key] = p end
  return p
end

-- what the commands made in Lua do, by name, for :new
local commands, create = {}, cmdman.create
function cmdman.create(name, fn, o)
  commands[name] = fn
  return create(name, fn, o)
end

--- Runs a command made in Lua so that it may open a second copy of a screen that
-- is already open. Returns true, or nil and why.
-- @tparam string name
-- @tparam table o what the command is given: `{ args=, selection= }`
function uiman.again(name, o)
  local fn = commands[name]
  if not fn then return nil, "no command " .. name .. " to open another of" end
  local task = taskman.self()
  again[task] = true
  local ok, err = pcall(fn, o)
  again[task] = nil
  if not ok then return nil, err end
  return true
end

-- the options uiman.panel takes as they are
local passed = { "title", "help", "columns", "follow", "preview", "height", "side", "focus", "dialog", "pass", "screen", "form", "view", "keys", "workspace" }

-- items: a list, an iter, or a function giving either, read again each time
function own.read(items)
  if type(items) == "function" then items = items() end
  if type(items) == "table" and items.totable then items = items:totable() end
  return items or {}
end

-- a key's action, its error shown: it raised, or returned nil and why
function own.act(fn, ...)
  local ok, r, why = pcall(fn, ...)
  if not ok then uiman.notify(tostring(r), "error")
  elseif r == nil and why then uiman.notify(tostring(why), "error")
  else return r end
end

--- Shows a sequence, one item to a row, and waits until it is closed.
-- @tparam table o `{ items=, row=, screen=, actions=, refresh= }` and
-- uiman.panel's title (or a function giving it, read again with the items),
-- help, columns, follow, preview, height, side, focus, dialog and pass. items: a list, an iter, or a function giving one, read again after
-- each key and each refresh; row(item): its cells, with `id=` (the book)
-- and `style=` as a panel's rows have them (by default the item, a row
-- already, or the item as text);
-- screen: the screen it is (scrnman.create), whose actions its keys mean;
-- actions: `{ [action] = function(item, i) }`, what one of the screen's
-- actions does to the item under the cursor, whose error (raised, or nil
-- and why) is shown;
-- band: `{ view=, title=, columns=, rows = function(item, i) }`, a view of the
-- screen (scrnman.create's views) that says more of the item under the cursor;
-- refresh: event kinds that read the items again, as a list, or
-- `{ [kind] = function(ev) }` to run first; returning false suppresses an
-- unrelated refresh. Without the interface
-- (lulibre run), the rows are printed, their cells two spaces apart.
-- @tparam[opt] function o.key stable unique string key for an item
-- @tparam[opt] function o.revision semantic content stamp in addition to cells
-- @tparam[opt] function o.cursor after each publication, return a logical item key
-- to select; nil preserves the current selection and viewport
-- @tparam[opt] function o.on_open called once after initial publication and band
-- setup, before waiting for actions; also called when focusing an existing panel
-- @tparam[opt] function o.on_select called with the selected item and row on a
-- move/update; return true to republish changes such as acknowledged arrivals
-- Evidence reads run separately; changed displayed content invalidates queued
-- actions. Selection and viewport are preserved on the UI thread at delivery.
-- Normal application bindings remain available unless claimed by the panel.
-- Explicit `pass` restricts commands beyond common utilities; shared prefixes
-- do not admit unlisted commands or functions. Open panels observe keymap changes without reopening.
function M.list(o)
  local items, bykey, versions = {}, {}, {}
  local sequence = 0
  local rendered = setmetatable({}, { __mode = "k" })
  local function rows()
    local out, nextkeys, nextversions, occurrences = {}, {}, {}, {}
    for i, item in ipairs(items) do
      local cached = o.refresh_items and rendered[item]
      local version = cached and versions[cached.key]
      if not version or version.revision ~= cached.revision then cached = nil end
      if cached then
        assert(not nextkeys[cached.key], "duplicate list item key: " .. cached.key)
        nextkeys[cached.key] = { item = item, row = i, revision = cached.revision }
        nextversions[cached.key] = versions[cached.key]
        out[i] = cached
      else
        local source = o.row and o.row(item) or type(item) == "table" and item or { tostring(item) }
        local row = {}
        for k, v in pairs(source) do row[k] = v end
        local key = o.key and o.key(item) or row.key or type(item) == "table" and item.key
        if not key then
          if type(item) ~= "table" then
            local value = tostring(item)
            occurrences[value] = (occurrences[value] or 0) + 1
            key = "value:" .. #value .. ":" .. value .. ":" .. occurrences[value]
          else key = "row:" .. i end
        end
        assert(type(key) == "string" and not key:find("%z"), "a list item key must be a string without zero bytes")
        assert(not nextkeys[key], "duplicate list item key: " .. key)
        -- Display changes invalidate an action; callers also describe semantic
        -- changes that aren't visible in a cell (for example a proposal's span).
        local parts = {}
        local function part(v)
          local value = tostring(v)
          parts[#parts + 1] = #value .. ":" .. value
        end
        for _, cell in ipairs(row) do part(cell) end
        part(row.style) part(row.id)
        if o.revision then part(o.revision(item)) end
        local content = table.concat(parts, "|")
        local previous = versions[key]
        if not previous or previous.content ~= content then
          sequence = sequence + 1
          previous = { content = content, revision = sequence }
        end
        row.key, row.revision = key, previous.revision
        nextversions[key] = previous
        nextkeys[key] = { item = item, row = i, revision = row.revision }
        out[i] = row
        if o.refresh_items then rendered[item] = row end
      end
    end
    bykey, versions = nextkeys, nextversions
    return out
  end
  items = get("read")(o.items)
  local initial = rows()
  if lulib.headless then
    for _, r in ipairs(initial) do print(table.concat(r, "  ")) end
    return
  end
  local spec = { rows = initial }
  for _, k in ipairs(passed) do spec[k] = o[k] end
  if not o.screen and not spec.keys then
    spec.keys = {}
    for key in pairs(o.actions or {}) do spec.keys[#spec.keys + 1] = key end
  end
  local title = spec.title
  if type(title) == "function" then spec.title = title() end
  if not spec.columns then
    local n = 1
    for _, r in ipairs(initial) do n = math.max(n, #r) end
    spec.columns = {}
    for c = 1, n do spec.columns[c] = "" end
  end
  if o.band then spec.moves = true end
  local p <close> = uiman.panel(spec)
  if not p then if o.on_open then o.on_open() end; return false end
  local band <close> = o.band and uiman.panel {
    title = o.band.title or "", screen = o.screen, view = o.band.view, focus = false, workspace = o.workspace,
    columns = o.band.columns or { { "", 12 }, { "", 0 } }, rows = {},
  } or nil
  local wanted, worker
  local ids = {}
  local _ <close> = setmetatable({}, { __close = function()
    for _, id in ipairs(ids) do evman.rm(id) end
    if worker then taskman.cancel(worker) end
  end })
  local function about(entry, key)
    if not band or not entry then return end
    if wanted and wanted.key == key and wanted.revision == entry.revision then return end
    wanted = { item = entry.item, row = entry.row, key = key, revision = entry.revision }
    if worker then return end
    -- One reader per view. Navigation replaces its requested destination;
    -- it does not start a native extraction job for every intervening row.
    worker = taskman.spawn(function()
      while wanted do
        local request = wanted
        local ok, result = pcall(o.band.rows, request.item, request.row)
        if wanted == request then
          p:detail(request.key, request.revision, ok and result or { { "", tostring(result), style = "error" } })
          break
        end
      end
      worker = nil
    end)
  end
  local published = initial
  local function publish(display)
    local key = o.cursor and o.cursor()
    local update = { rows = display, title = type(title) == "function" and title() or title, detail = band,
      cursor = key and bykey[key] and key or nil, status = o.status and o.status() or nil }
    if o.refresh_items then
      update.rows, update.ranges = nil, {}
      local positions = {}
      for i, row in ipairs(published) do positions[row.key] = i end
      local old, new = 1, 1
      local function gap(before_old, before_new)
        if old == before_old and new == before_new then return end
        local range = { first = old, remove = before_old - old, rows = {} }
        for i = new, before_new - 1 do range.rows[#range.rows + 1] = display[i] end
        update.ranges[#update.ranges + 1] = range
      end
      -- Keep unchanged rows in their original order. A moved row outside
      -- that order is represented by an insertion and a removal.
      for i, row in ipairs(display) do
        local pos = positions[row.key]
        if pos and pos >= old and published[pos].revision == row.revision then
          gap(pos, i)
          old, new = pos + 1, i + 1
        end
      end
      gap(#published + 1, #display + 1)
    end
    published = display
    p:update(update)
  end
  for k, v in pairs(o.refresh or {}) do
    local kind, fn = k, v
    if type(k) == "number" then kind, fn = v, nil end
    ids[#ids + 1] = evman.add(kind, function(ev)
      if fn and get("act")(fn, ev) == false then return end
      p:send("<Refresh>")
    end)
  end
  publish(initial)
  if o.on_open then o.on_open() end
  while true do
    local action, i, value, displayed = p:wait()
    if not action then break end
    local entry = displayed and displayed.key and bykey[displayed.key]
    local current = entry and entry.revision == displayed.revision
    if action == "<Move>" or action == "<Update>" then
      if current then
        if o.on_select and o.on_select(entry.item, entry.row, displayed) then
          items = get("read")(o.refresh_items or o.items)
          publish(rows())
        end
        about(entry, displayed.key)
      end
    else
      local fn = (o.actions or {})[action]
      if fn then
        -- A background task may have replaced proposals before its refresh
        -- notification reaches this waiter. Resolve against authoritative
        -- items now, so a reused proposal id cannot redirect the action.
        items = o.validate_items and o.validate_items(entry and entry.item) or get("read")(o.items)
        rows()
        entry = displayed and displayed.key and bykey[displayed.key]
        current = entry and entry.revision == displayed.revision
        if current then get("act")(fn, entry.item, entry.row, value)
        else uiman.notify("The displayed row changed. Choose the row again before acting.", "warn") end
      end
      items = get("read")(action == "<Refresh>" and o.refresh_items or o.items)
      publish(rows())
    end
  end
  return true
end

-- a value as one line: a list joined by commas
function own.shown(v)
  if type(v) == "table" then return table.concat(v, ", ") end
  return v == nil and "" or tostring(v)
end

scrnman.create("dialog", {
  actions = {
    { "toggle", "<Space>", "tick or untick a box; step through a choice" },
    { "change", "<CR>", "tick a box, step through a choice, type a value, or do what the line says" },
    { "next", "l", "the next of a choice" },
    { "prev", "h", "the one before" },
    { "go", "w", "do the first thing the dialog offers, with things as they are set" },
  },
  hint = { "toggle", "change", "go" },
})

-- uiman.form with sections: boxes, choices, typed values and actions under
-- headings; returns the action chosen and the values, nil if it is closed
function own.dialog(spec)
  local at -- row -> item
  local function build()
    local rows = {}
    at = {}
    for _, section in ipairs(spec.sections) do
      if section.title and section.title ~= "" then
        rows[#rows + 1] = { "── " .. section.title .. " " .. ("─"):rep(math.max(4, 60 - #section.title)), style = "head" }
      end
      for _, item in ipairs(section.items) do
        local mark, value = "", ""
        if item.kind == "check" then mark = item.value and not item.off and "[x]" or "[ ]"
        elseif item.kind == "choice" then mark, value = " ‹›", tostring(item.choices[item.value] or "")
        elseif item.kind == "number" or item.kind == "text" then mark, value = "  =", tostring(item.value or "")
        elseif item.kind == "action" then mark = "  ▶" end
        if item.kind == "note" then
          rows[#rows + 1] = { "      " .. item.label, style = "note" }
        else
          rows[#rows + 1] = { mark, item.label, item.off and ("(%s)"):format(item.off) or value ~= "" and value or (item.hint or ""),
                              style = item.off and "dim" or item.kind == "action" and "accent" or nil }
        end
        at[#rows] = item
      end
    end
    return rows
  end
  local p <close> = uiman.panel {
    title = spec.title or "", help = spec.help, screen = spec.screen or "dialog", height = spec.height or 0.7, dialog = true,
    columns = { { "", 4 }, { "", spec.label_width or 44 }, { "", -1 } }, rows = build(),
  }
  -- start on the first thing that can be changed
  local rows = 0
  for i in pairs(at) do rows = math.max(rows, i) end
  for i = 1, rows do
    if at[i] and at[i].kind ~= "note" and not at[i].off then
      p:cursor(i)
      break
    end
  end
  local function values()
    local v = {}
    for _, section in ipairs(spec.sections) do
      for _, item in ipairs(section.items) do
        if item.id and item.kind ~= "action" and item.kind ~= "note" then
          if item.off and item.kind == "check" then v[item.id] = false
          else v[item.id] = item.value end
        end
      end
    end
    return v
  end
  local function redraw(row)
    p:rows(build())
    if row then p:cursor(row) end
  end
  while true do
    local act, row = p:wait()
    if not act then return nil end
    local item = at[row]
    if act == "go" then
      for _, section in ipairs(spec.sections) do
        for _, it in ipairs(section.items) do
          if it.kind == "action" and not it.off then return it.id, values() end
        end
      end
    elseif item and item.off then
      uiman.notify(item.off)
    elseif item and (act == "toggle" or act == "change" or act == "next" or act == "prev") then
      if item.kind == "check" and act ~= "next" and act ~= "prev" then
        item.value = not item.value
        redraw(row)
      elseif item.kind == "choice" then
        item.value = ((item.value or 1) - 1 + (act == "prev" and -1 or 1)) % #item.choices + 1
        redraw(row)
      elseif (item.kind == "number" or item.kind == "text") and act == "change" then
        local typed = uiman.input { prompt = item.label .. ": ", default = tostring(item.value or "") }
        if typed then
          if item.kind == "number" then
            local n = tonumber(typed)
            if n then item.value = n else uiman.notify(("'%s' is not a number"):format(typed), "error") end
          else
            item.value = typed
          end
          redraw(row)
        end
      elseif item.kind == "action" and act == "change" then
        return item.id, values()
      end
    end
  end
end

--- Shows a record, one field to a row, and waits until it is closed: a
-- form of lulibre's (uiman.panel's form), whose keys are the place form's:
-- edit (e or Enter) asks for the field's value on the line.
-- @tparam table o `{ record=, fields=, edit=, screen=, actions=, refresh= }` and the
-- options uiman.list passes to the panel. record: a table, or a function
-- giving it, read again as list's items are; fields: the fields shown, in
-- order, each a name or `{ name, label }` (by default every field, by
-- name); edit(field, value, record): takes an edited value (nil and why
-- refuses it); screen: a screen whose actions it has too, `actions`
-- saying what they do: `{ [action] = function(field, record) }`.
-- With `sections` it is a dialog: `{ title=, sections = { {title=, items = {
-- {id=, kind=, label=, value=, choices=, hint=, off=}, ... }}, ... }, height=,
-- label_width= }`, kind check, choice, number, text, action or note; off says
-- why an item can't be changed. It returns the id of the action chosen and each
-- item's value by id, or nil when closed.
function M.form(o)
  if o.sections then return get("dialog")(o) end
  local function record() return (type(o.record) == "function" and o.record() or o.record) or {} end
  local function fields()
    local rec, out = record(), {}
    local list = o.fields
    if not list then
      list = {}
      for name in pairs(rec) do list[#list + 1] = name end
      table.sort(list)
    end
    for _, f in ipairs(list) do
      local name, label = f, f
      if type(f) == "table" then name, label = f[1], f[2] or f[1] end
      out[#out + 1] = { key = name, name = name, label = label, value = rec[name], record = rec }
    end
    return out
  end
  local actions = {}
  for name, fn in pairs(o.actions or {}) do actions[name] = function(f) return fn(f.name, f.record) end end
  if o.edit and not actions.edit then
    actions.edit = function(f, _, value) return o.edit(f.name, value, f.record) end
  end
  local spec = {}
  for k, v in pairs(o) do spec[k] = v end
  spec.form = true
  spec.items, spec.row, spec.actions = fields, function(f) return { f.label, get("shown")(f.value) } end, actions
  return M.list(spec)
end

uiman.list, uiman.form = M.list, M.form

return M
