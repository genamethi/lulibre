"""uiman.list and uiman.form, in the interface: a key's action on the item
under the cursor, the items read again after it, an action's error shown,
a refresh on an event, a field edited through the form, the edit form, review, a key
bound to a function, a pick cancelled late, on_change let go, one task
per panel, uiman.jump's answer, sleepers gone with their state, and the
sync folder read again by :source sync, and completion of arguments.

  python3 -I test/screens.py BIN

Starts BIN on a pseudo-terminal with a library of its own (test/mklib.sh)
and an init.lua of its own that makes the commands :demolist and
:demoform, types keys, and reads what the actions wrote to a file."""
import fcntl, os, pty, select, shutil, struct, subprocess, sys, tempfile, termios, time

bin_ = os.path.abspath(sys.argv[1])
here = os.path.dirname(os.path.abspath(__file__))
t = tempfile.mkdtemp()
log, out = os.path.join(t, "log"), os.path.join(t, "out")
subprocess.run(["sh", os.path.join(here, "mklib.sh"), os.path.join(t, "lib")], capture_output=True, check=True)
os.makedirs(os.path.join(t, "config", "lulibre"))
with open(os.path.join(t, "config", "lulibre", "init.lua"), "w") as f:
    f.write(r'''
function note(s) local f = io.open(os.getenv("SCREENS_OUT"), "a") f:write(s, "\n") f:close() end -- :lua too
keymap.set("n", "gx", function(o) note("key|" .. o.name .. "|" .. tostring(o.book)) end, { desc = "note the book" })
local items = { "a", "b", "c" }
scrnman.create("demolist", {
  actions = { { "drop", "x", "drop the item" }, { "refuse", "y", "refuse, saying why" } },
  hint = { "drop" },
})
keymap.set("demolist", "z", "drop") -- rebound beside x
cmdman.create("demolist", function()
  uiman.list {
    title = "demo", screen = "demolist", items = function() return items end,
    actions = {
      drop = function(item, i) note("x|" .. item .. "|" .. i) table.remove(items, i) end,
      refuse = function() return nil, "not this one" end,
    },
    refresh = { records_changed = function() note("refreshed") end },
  }
  note("list closed|" .. table.concat(items, ","))
end)
local rec = { pages = "6", ocr = "never" }
cmdman.create("demoform", function()
  uiman.form {
    title = "form", record = function() return rec end, fields = { "pages", { "ocr", "OCR" } },
    edit = function(field, value) note("edit|" .. field .. "|" .. value) rec[field] = value end,
  }
  note("form closed|" .. rec.pages .. "|" .. rec.ocr)
end)
-- a task waiting on a pick, cancelled after a picker of lulibre's took the
-- pick's place but before the task heard so: the other picker stays open
cmdman.create("demopick", function()
  local a = taskman.spawn(function() uiman.pick({ "one", "two" }, { title = "demo pick" }) end)
  taskman.sleep(300)
  uiman.exec("pick books")
  taskman.cancel(a)
end)
-- a question with on_change, answered: nothing holds on_change afterwards
local held = setmetatable({}, { __mode = "v" })
cmdman.create("demoinput", function()
  local function ask()
    local f = function() end
    held[1] = f
    uiman.input { prompt = "say: ", on_change = f }
  end
  ask()
  collectgarbage()
  collectgarbage()
  note("on_change let go|" .. tostring(held[1] == nil))
end)
-- Stable selection after rows arrive, and action delivery beyond the old buffer.
cmdman.create("demoupdate", function()
  local rows = {}
  for i = 1, 30 do rows[i] = { "row " .. i, key = "item:" .. i, revision = 1 } end
  local p <close> = uiman.panel { rows = rows, columns = { "Item" }, height = 0.5 }
  p:cursor(20)
  table.insert(rows, 1, { "inserted", key = "new", revision = 1 })
  p:update { rows = rows, title = "updated" }
  note("stable cursor|" .. p:cursor())
  local _, _, _, displayed = p:wait()
  note("stable key|" .. tostring(displayed.key))
  p:update { ranges={{ first=1, remove=1, rows={} }} }
  local _, _, _, removed = p:wait()
  note("splice remove|"..p:cursor().."|"..removed.key)
  p:update { ranges={{ first=20, remove=1, rows={{"changed",key="item:20",revision=2}} }} }
  local _, _, _, changed = p:wait()
  note("splice revision|"..changed.key.."|"..changed.revision)
  p:update { ranges={{ first=1, remove=0, rows={{"returned",key="new",revision=2}} }} }
  local _, _, _, inserted = p:wait()
  note("splice insert|"..p:cursor().."|"..inserted.key)
  for i = 1, 40 do p:send("take", i) p:send("<Refresh>") end
  local n = 0
  for i = 1, 41 do
    local action = p:wait()
    if action == "take" then n = n + 1 end
  end
  note("queued actions|" .. n)
end)
cmdman.create("demoevidence", function()
  uiman.list {
    title = "slow evidence", items = { "first", "second" }, keys = { "a" },
    actions = { a = function(item) note("during evidence|" .. item) end },
    band = { rows = function(item)
      note("evidence start|" .. item)
      taskman.sleep(1800)
      note("evidence end|" .. item)
      return { { item } }
    end },
  }
end)
-- A panel permits complete commands, not every binding sharing their prefixes.
cmdman.create("keyallowed", function(o) note("allowed|" .. o.args) end)
cmdman.create("keyblocked", function(o) note("blocked|" .. o.args) end)
local service = require "net.service"
service.define("screen-hold", { pace = 0, hold = 60, request = function()
  note("screen service asked")
  return nil, "fixture server pause", 60
end })
cmdman.create("screenhold", function(o)
  local _, why = service.ask("screen-hold", o.args)
  note("screen hold|" .. tostring(why))
end)
service.define("screen-active", { pace = 0, request = function(keys)
  if keys[1] == "active" then note("screen active started"); taskman.sleep(60000) end
  return { [keys[1]] = "ok" }
end })
cmdman.create("screenactive", function(o)
  local value = service.ask("screen-active", o.args)
  note("screen active|" .. tostring(value))
end)
keymap.set("n", "ux", "keyallowed pair")
keymap.set("n", "uy", "keyblocked pair")
keymap.set("n", "t", "keyallowed short")
keymap.set("n", "tt", "keyblocked longer")
keymap.set("n", "v~", "console")
keymap.set("n", "vb", "keyblocked utility")
keymap.set("n", "<C-w>x", "keyblocked window")
keymap.set("n", "<Leader>a", "keyallowed leader")
keymap.set("n", "<Leader>b", "keyblocked leader")
keymap.set("n", "<Leader>c", function() note("blocked|callback") end)
scrnman.create("keyproof", { actions = { { "own", "o", "note the panel action" },
                                         { "edit", "e", "type text" } } })
cmdman.create("demokeys", function()
  local p <close> = uiman.panel { title = "key routing", screen = "keyproof",
    pass = "keyallowed", rows = { { "first" }, { "second" }, { "third" } } }
  cmdman.create("keycursor", function() note("panel cursor|" .. tostring(p:cursor())) end)
  while p:is_open() do
    local action = p:wait()
    if action == "own" then note("panel own") end
    if action == "edit" then note("key text|" .. tostring(uiman.input { prompt = "text: " })) end
  end
end)
-- a second task waiting on a panel is refused; the first still hears it close
cmdman.create("demowait", function()
  local p <close> = uiman.panel { title = "two waits", rows = { { "a" } }, focus = false }
  taskman.spawn(function() note("first|" .. tostring(p:wait())) end)
  taskman.sleep(200)
  note("second|" .. tostring((pcall(p.wait, p))))
  p:close()
end)
-- completion of a command's arguments: a list of words, a kind of
-- lulibre's, a function asked when the arguments reach a word
cmdman.create("compwords", function(o) note("compwords|" .. o.args) end, { complete = { "alpha", "beta" } })
cmdman.create("compkind", function(o) note("compkind|" .. o.args) end, { complete = "filter" })
cmdman.create("compfn", function(o) note("compfn|" .. o.args) end, {
  complete = function(lead, line) taskman.sleep(100) return { "gamma", { text = "delta", detail = "the fourth" } } end,
})
-- an action of your own added to review (expose_modules, on by default)
local review = require "lulib._review"
table.insert(review.screen.actions, { "mine", "m", "note the row" })
review.actions.mine = function(e, alt) note("mine|" .. e.field .. "|" .. alt.value) return true end
scrnman.create("review", review.screen)
-- two wits for book 1's title, and a store in calibredb's place: review
-- writes nothing to the library
cmdman.create("demowits", function()
  require("store").calibre = function(book, fields)
    note("stored|" .. book .. "|" .. tostring(fields.title) .. (fields.authors and "|authors" or "")) return true
  end
  require("wit").set(1, { { field = "title", value = "First Title", source = "front" },
                          { field = "title", value = "Second Title", source = "crossref" } })
  note("wits")
end)


cmdman.create("workspacefixture",function()
  local wit=require "wit"
  local previous=wit.current()
  local id=wit.new("Workspace fixture")
  wit.set(2,{{field="title",value="Workspace proposal",source="fixture"},{field="title",value="Workspace alternative",source="other fixture"}},id)
  require("lulib._review").open(nil,{review=id})
  wit.discard(id);wit.open(previous)
  note("workspace fixture closed")
end)
cmdman.create("completionfixture",function()
  local wit=require "wit"
  local previous=wit.current()
  local id=wit.new("Completion fixture")
  local sql,sqlite=require "sql",require "lsqlite3"
  local index=sql.open(setman.get("path.indexdb"),sqlite.OPEN_READWRITE)
  local old=wit.now(1,"publisher")
  sql.run(index,"UPDATE books SET publisher='Z Library Press' WHERE id=1")
  for i=1,12 do wit.remember(2,"publisher","Fixture publisher "..i) end
  wit.set(2,{{field="title",value="Completion Proposal",source="fixture"}},id)
  local store = require "store"
  local calibre = store.calibre
  store.calibre = function(book, fields) note("live edit|" .. book .. "|" .. tostring(fields.title)); return true end
  require("lulib._review").open({2},{review=id})
  store.calibre = calibre
  sql.run(index,"UPDATE books SET publisher=? WHERE id=1",old);index:close()
  local accepted = wit.accepted(2, "title")
  if accepted then wit.unmark(accepted.id) end
  wit.discard(id);wit.open(previous)
end)
local decision_review
cmdman.create("decisionfixture",function()
  local wit=require "wit"
  local store=require "store"
  local calibre=store.calibre;store.calibre=function() return true end
  local previous=wit.current()
  decision_review=wit.new("Decision fixture")
  wit.set(1,{{field="title",value="Decision title",source="fixture"},
    {field="authors",value="Decision author",source="fixture"}},decision_review)
  wit.set(2,{{field="title",value="Reject this book",source="fixture"}},decision_review)
  require("lulib._review").open(nil,{review=decision_review})
  store.calibre=calibre
  wit.discard(decision_review);wit.open(previous)
end)
cmdman.create("decisionstate",function(o)
  local wit=require "wit"
  local summary=wit.summary(decision_review)
  note("decision|"..o.args.."|"..summary.books.."|"..summary.accepted.."|"..summary.unresolved)
end)
cmdman.create("workspacestate",function(o)
  local p=uiman.preview()
  note("workspace|"..o.args.."|"..tostring(uiman.workspace()).."|"..tostring(p and p.book))
end)
keymap.set("n","g%",function(o)
  note("workspace context|"..tostring(o.book).."|"..table.concat(o.selection,","))
end)
-- One preview, a review book outside the main cursor, and three indexed pages.
local proof_location
cmdman.create("evidencereview", function()
  local sql, sqlite = require "sql", require "lsqlite3"
  local db = sql.open(setman.get("path.indexdb"), sqlite.OPEN_READWRITE)
  local file = require("bookman").files(2)[1]
  sql.run(db, "UPDATE files SET npages=3,indexed_at=900001 WHERE id=?", file.id)
  for page=2,3 do
    sql.run(db, "INSERT OR REPLACE INTO lines(file,page,n,text,size,flags,x0,y0,x1,y1) VALUES(?,?,0,?,12,0,0,0,400,20)",
      file.id, page, page==3 and "Needle Evidence Phrase on the final page" or "A different middle page without the proposed title")
  end
  local wit = require "wit"
  local previous = wit.current()
  local id = wit.new("evidence fixture")
  wit.set(2, {{field="title",value="Needle Evidence Phrase",source="fixture",file=file.id},
    {field="identifier:isbn",value="9780000000002",source="fixture"}}, id)
  proof_location = require("lulib._evidence").find(2,"title","Needle Evidence Phrase").location
  local old = setman.get("review_expand"); setman.set("review_expand","all")
  require("lulib._review").open({2},{review=id})
  setman.set("review_expand",old)
  wit.discard(id); wit.open(previous)
  note("evidence review closed")
end)
cmdman.create("previewproof", function(o)
  local p=uiman.preview()
  note("preview|"..o.args.."|"..tostring(p and p.book).."|"..tostring(p and p.page))
end)
cmdman.create("staleevidence", function()
  local changed={};for k,v in pairs(proof_location) do changed[k]=v end
  changed.stamp=changed.stamp+1
  local ok,err=uiman.preview(2,changed)
  note("stale evidence|"..tostring(ok).."|"..tostring(err))
  ok,err=uiman.preview(1,proof_location)
  note("wrong book evidence|"..tostring(ok).."|"..tostring(err))
end)
keymap.set("n","g~",function(o) note("view callback|"..tostring(o.book)) end)
cmdman.create("viewcommand",function(o) note("view command|"..tostring(o.book)) end)
keymap.set("n","g!","viewcommand")
-- A panel that doesn't supply the preview must not steal its Review actions.
cmdman.create("previewcompanion", function()
  local p <close> = uiman.panel { title = "Unrelated panel", side = "bottom", rows = { { "fixture" } } }
  taskman.sleep(4000)
end)
keymap.set("n", "g;", function() note("eligible short binding") end)
keymap.set("n", "g;f", "filter title:missing")
keymap.set("preview", "g!", function(o) note("preview override|"..tostring(o.book)) end)
cmdman.create("onlypanelfixture", function()
  local p <close> = uiman.panel { title = "Commands with no preview", rows = { { "fixture" } } }
  p:wait()
end)
keymap.set("n", "g=", function() note("no-preview short binding") end)
keymap.set("n", "g=]", "preview page +1")
keymap.set("n", "g+", function() note("no-book short binding") end)
keymap.set("n", "g+e", "edit")
-- a dialog: a box ticked, a choice stepped through, a value typed, an action
cmdman.create("demodialog", function()
  local did, v = uiman.form {
    title = "demo dialog",
    sections = {
      { title = "Things", items = {
        { id = "box", kind = "check", label = "a box", value = false },
        { id = "pick", kind = "choice", label = "a choice", value = 1, choices = { "one", "two" } },
        { id = "typed", kind = "text", label = "a value", value = "" },
        { id = "barred", kind = "check", label = "barred", value = true, off = "not now" },
        { kind = "note", label = "a note" },
      } },
      { title = "", items = { { id = "go", kind = "action", label = "Go" } } },
    },
  }
  note(("dialog|%s|%s|%s|%s|%s"):format(tostring(did), tostring(v.box), tostring(v.pick), tostring(v.typed), tostring(v.barred)))
end)
cmdman.create("demoverify", function()
  uiman.notify("verify")
  require("lulib._verify").open(require("bookman").ids(""))
  note("verify closed")
end)
cmdman.create("demoshared", function()
  local wit = require "wit"
  local a = wit.new("shared A")
  wit.set(1, {{field="title",value="Shared Alpha",source="A",score=1}}, a)
  local aid = wit.get(1,{review=a})[1].proposed.id
  local b = wit.new("shared B")
  wit.set(1, {{field="title",value="Shared Beta",source="B",score=1}}, b)
  wit.accept(aid)
  local f=wit.get(1,{review=b})[1]
  note("shared columns|" .. f.proposed.value .. "|" .. (f.accepted and f.accepted.value or "live"))
  require("lulib._review").open({1})
end)
cmdman.create("stalewritefixture", function()
  local wit, store = require "wit", require "store"
  local sql, sqlite = require "sql", require "lsqlite3"
  local previous = wit.current()
  local review = wit.new("Stale batch")
  local original, apply = {}, store.apply
  local db = sql.open(setman.get("path.indexdb"),sqlite.OPEN_READWRITE)
  setman.set("clear_on_stale_field",false)
  for _, book in ipairs{1,2} do
    original[book] = wit.now(book,"title")
    wit.set(book,{{field="title",value="Stale choice "..book,source="fixture"}},review)
    wit.accept(wit.get(book,{review=review})[1].proposed.id)
    sql.run(db,"UPDATE books SET title=title||' changed' WHERE id=?",book)
  end
  -- Change the second book during the first real confirmation.
  local input = uiman.input
  uiman.input=function(opts)
    local answer=input(opts)
    uiman.input=input
    sql.run(db,"UPDATE books SET title=title||' again' WHERE id=2")
    return answer
  end
  store.apply=function(changes)
    local ids={};for _, change in ipairs(changes) do ids[#ids+1]=change.book end
    table.sort(ids);note("stale batch written|"..table.concat(ids,","));return 903
  end
  require("lulib._review").open(nil,{review=review})
  store.apply=apply
  for book,value in pairs(original) do sql.run(db,"UPDATE books SET title=? WHERE id=?",value,book) end
  db:close();setman.set("clear_on_stale_field",true)
  wit.discard(review);wit.open(previous)
end)
cmdman.create("sharedcheck", function()
  local accepted=require("wit").accepted(1,"title")
  note("shared accepted|" .. (accepted and accepted.value or "live"))
end)
cmdman.create("demoreview", function() note("review named|" .. tostring(require("wit").reviews()[1].name)) end)
''')
    f.write('dofile(' + repr(os.path.join(here, 'review_fixture.lua')) + ')\n')
    f.write(r'''cmdman.create("demofilterrefresh", function()
  local reads = 0
  uiman.list { screen = "demolist", title = "filtered refresh",
    items = function() reads = reads + 1; return { "one" } end,
    refresh = { proposed = function() note("refresh skipped|" .. reads); return false end },
    on_open = function() evman.post("proposed", {}) end,
  }
  note("filtered reads|" .. reads)
end)
''')
env = dict(os.environ, TERM="xterm-256color", LULIBRE_LOG=log, XDG_CONFIG_HOME=t + "/config",
           XDG_DATA_HOME=t + "/data", XDG_STATE_HOME=t + "/state", SCREENS_OUT=out)
os.makedirs(os.path.join(t, "sync"))
pid, fd = pty.fork()
if pid == 0:
    fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 120, 0, 0))
    os.execve(bin_, [bin_, "-L", os.path.join(t, "lib"), "-o", "path.sync=" + os.path.join(t, "sync")], env)


terminal = bytearray()


def pump(secs):
    end = time.time() + secs
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.05)
        if not r:
            continue
        try:
            data = os.read(fd, 65536)
        except OSError:
            return
        terminal.extend(data)
        if b"\x1b[c" in data:  # notcurses asks what the terminal is; the answer ends its questions
            os.write(fd, b"\x1b[?62;22c")


def keys(s, then=0.4):
    os.write(fd, s.encode())
    pump(then)


pump(3)
keys("gx", 1)        # a key bound to a function: a task with the book under the cursor
keys(":demolist\r", 1)
keys("j")            # b
keys("x")            # b goes; c is under the cursor
keys("y")            # refused: shown as an error
keys(":lua evman.post('records_changed', { ids = {}, fields = {} })\r", 1)
keys("z")            # c goes: z was bound to drop too
keys("q", 0.6)
keys(":demoupdate\r", 1)
keys(":demoevidence\r", 0.5)
keys("ja", 0.5)
keys("q", 0.5)
keys(":demokeys\r", 0.7)
keys("uy", 0.3)
keys("ux", 0.3)
keys("t", 0.3)
short_ran = "allowed|short" in open(out).read()
keys("vb", 0.3)
keys("\x17x", 0.3)   # a disallowed command sharing the window prefix
keys("\\a\\b\\c", 0.4)
keys("uj", 0.3)      # a dead prefix must give j back to panel movement
keys(":keycursor\r", 0.4)
keys("/third\r", 0.4)
keys(":keycursor\r", 0.4)
console_at = len(terminal)
keys("v~", 0.4)
console_opened = b"console" in terminal[console_at:]
keys("v~", 0.4)      # close the console while focus stays on the panel
keys("e", 0.3)
keys("uy\\b\r", 0.4) # typing cannot invoke global mappings
keys(":lua keymap.set('n', 'ux', 'keyallowed rebound')\r", 0.4)
keys("ux", 0.3)
keys(":lua keymap.set('keyproof', 'u', 'own')\r", 0.4)
keys("ux", 0.3)      # a newly bound screen action owns the prefix
keys(":lua keymap.set('keyproof', '`', 'own')\r", 0.4)
keys("`", 0.3)       # screen actions also take precedence over utilities
keys("q", 0.4)


# Core tabs retain their own views, selections and preview context.
keys(":lua uiman.mark(1,true)\r",0.3)
keys(":workspacefixture\r",0.6)
keys("g%",0.3)
keys(" ",0.3)
keys("v",0.3)
keys(":enter\r",0.3)  # a Library command cannot use its hidden cursor
keys(":filter title:missing\r",0.3)
keys(":prompt filter\r",0.3)
keys(":pick books\r",0.3)
keys(":lua note('ownership filter|'..uiman.filter())\r",0.3)
keys(":workspacestate first\r",0.3)
keys("1",0.3)
keys(":workspacestate library\r",0.3)
keys("2",0.3)
keys(":workspacestate resumed\r",0.3)
keys("4",0.5)
keys(":workspacestate config\r",0.3)
keys("2",0.3)
keys(":workspacestate afterconfig\r",0.3)
keys("v",0.3)
keys("\r",0.3)          # Enter edits the Review field
keys("\x15Edited via Enter\r",0.4)
keys(":lua note('enter edit|'..require('wit').accepted(2,'title').value)\r",0.3)
keys("c",0.3)
keys(":lua note('clear edit|'..#require('wit').accepted(2,'title').value)\r",0.3)
keys(":lua require('wit').unmark(require('wit').accepted(2,'title').id)\r",0.3)
keys("q",0.5)
keys(":completionfixture\r",0.6)
keys("\r",0.3)
keys("\x15\t\r",0.4)
keys(":lua note('review completion|'..require('wit').accepted(2,'title').value)\r",0.3)
keys(":edit\r",0.4)
keys("\r",0.3)
keys("\x15Completion\t\r",0.3)
keys("\r",0.3)
keys("\x15Live edit from Review\r",0.3)
keys(":lua local h=require('wit').history(2,'title'); note('native history|'..h[#h].value)\r",0.3)
keys("jj\r",0.3)
keys("\x15+kept, -math.num\t\r",0.3)
keys(":lua local h=require('wit').history(2,'tags'); note('native tags|'..h[#h].value)\r",0.3)
keys("x",0.2)
keys("jjj\r",0.3)
keys("\x15Z Library\t\r",0.3)
keys(":lua local w=require('wit');local h=w.history(2,'publisher'); note('native publisher|'..h[#h].value..'|'..tostring(w.accepted(2,'publisher')))\r",0.3)
keys("x",0.2)
keys("w",0.8)
keys(":lua note('accepted after live edit|'..require('wit').accepted(2,'title').value)\r",0.3)
keys("q",0.4)
keys(":lua uiman.mark(1,false)\r",0.3)
keys(":decisionfixture\r",0.6)
keys("E",0.5)
source_dialog_shown = b"arxiv-snapshot" in terminal and b"Local datasets" in terminal
keys("\x1b",0.4)      # cancelling source selection leaves the review unchanged
keys(":move top\r",0.3) # typed/rebound movement belongs to the focused panel
keys("a",0.4)          # header accepts the book's displayed proposals
keys("v",0.3)          # the next book's header owns the cursor
keys(":decisionstate accepted\r",0.3)
keys("r",0.4)          # reject that book; cursor returns to a surviving header
keys("v",0.3)
keys(":decisionstate rejected\r",0.3)
keys("w",0.4)
keys("y\r",0.6)
keys(":decisionstate written\r",0.3)
keys("q",0.4)
# Default global bindings and owning review actions work across the whole view.
keys(":evidencereview\r", 1)
keys("g~g!", 0.5)        # title; shared g prefix; callback and command use book 2
keys("g;", 0.3)           # the unavailable Library sequence must not delay the short key
scoped_short_ran = "eligible short binding" in open(out).read()
keys("i", 0.5)
keys(":previewproof jump\r", 0.3)
keys("[", 0.3)
keys(":previewproof back\r", 0.3)
keys("]", 0.3)
keys(":previewproof forward\r", 0.3)
keys(":staleevidence\r", 0.3)
keys("\t", 0.3)  # cycle from Review to its information panel
keys("g~g!", 0.3)
keys(":focus l\r", 0.3)  # the single preview
keys("g~g!", 0.3)
keys(":previewcompanion\r", 0.4)
keys(":focus back\r", 0.4)  # return from the unrelated panel to the same preview
keys("[i", 0.4)           # review evidence action inherited by the preview
keys(":previewproof inherited\r", 0.3)
keys("q", 0.5)            # close the compound review from its preview
keys(":demoform\r", 1)

keys("e", 0.6)       # pages, its value 6 to edit
keys("\x7f9\r", 0.6)
keys("q", 0.6)
keys(":demowits\r", 1)
keys(":review\r", 1.5)
review_console_at = len(terminal)
keys("`", 0.4)
review_console_opened = b"console" in terminal[review_console_at:]
keys("`", 0.4)
keys("j")            # the title's row, under the book's heading
keys(" ")            # its second alternative
keys("m")            # an action added to review
keys("a", 0.8)       # marked; nothing written yet
keys("s", 0.4)       # names the review
keys("kept\r", 0.6)
keys("w", 0.4)
keys("y\r", 1.5)     # confirm the review write through store.calibre
keys("q", 0.6)
keys(":demoreview\r", 0.6)
keys(":demodialog\r", 1)
keys(" ", 0.3)        # the box
keys("j", 0.2)
keys("l", 0.3)        # the choice's next
keys("j", 0.2)
keys("\r", 0.4)       # types the value
keys("filled\r", 0.5)
keys("w", 0.8)        # the first action
keys(":demoverify\r", 1.5)
keys("z", 0.4)
keys("q", 0.6)
keys(":review\r", 1)
keys(":review\r", 0.8)     # open already: the cursor goes there
keys(":new review\r", 1)   # another
keys("q", 0.5)             # closes it: the cursor goes back to the list
keys(":review\r", 0.8)     # the first is still open: to it
keys("q", 0.5)
keys(":browse author\r", 1)
keys("j", 0.5)        # narrows the list to the author
keys("f", 0.5)
keys("q", 0.6)
keys(":lua uiman.filter('')\r", 0.4)
keys(":offline\r", 0.6)
keys("q", 0.4)
keys(":history\r", 0.8)
keys("\r", 0.4)        # a batch's rows
keys("a", 0.4)
keys("q", 0.5)
keys(":snapshot\r", 1)
keys("n", 0.3)
keys("first\r", 0.8)
keys("q", 0.6)
keys(":lua note('snapshots|' .. #require('lulib._snapshots').list())\r", 0.5)
keys(":verify written\r", 1)
keys("q", 0.5)
keys(":datasets\r", 1)
keys("q", 0.5)
keys(":propose -i\r", 1)
keys("q", 0.5)
keys(":enrich -i\r", 1)
keys("q", 0.5)
keys(":lua note('after dialogs|' .. tostring(#taskman.tasks() >= 0))\r", 0.4)
keys(":orphans\r", 1)  # none here: it says so and opens nothing
keys(":dupes\r", 1)
keys(":lua uiman.jump(1)\r", 0.6)
keys(":edit\r", 1)  # the edit form on book 1, a form that writes on w
keys("e", 0.4)       # the title
keys("\x15Edited Title\r", 0.4)
keys("je", 0.4)      # the authors
keys("\x15Someone Else\r", 0.4)
keys("x", 0.3)       # and that change taken back
keys("w", 0.4)
keys("y\r", 1.5)     # confirm the review write through store.calibre: the title alone
with open(os.path.join(t, "sync", "arrived.txt"), "w") as f:
    f.write("a file put in the sync folder while lulibre runs\n")
keys(":source sync\r", 1.5)  # the folder read again
keys(":lua note('in sync|' .. #require('bookman').ids('in:sync'))\r", 0.6)
keys(":workspacestate sync\r",0.3)
keys(":lua note('sync membership|'..#require('wit').scope(require('wit').sync()))\r",0.3)
keys(":source library\r", 0.6)
keys("q",0.3) # close the still-open Library edit form before Library commands
keys(":lua note('jump|' .. tostring(uiman.jump(999999)))\r", 0.6)
keys(":compwords b", 0.3)
keys("\t\r", 0.6)
keys(":compkind titl", 0.3)
keys("\t\r", 0.6)
keys(":compfn ", 0.8)         # the function answers after a moment
keys("d\t\r", 0.6)
keys(":sort tit", 0.3)        # one of lulibre's own, from the command table
keys("\t\r", 0.6)
keys(":lua note('sorted|' .. uiman.filter())\r", 0.6)
keys(":sort\r", 0.4)
keys(":demoshared\r", 1)
keys("jf", 0.5)
keys(":sharedcheck\r", 0.4)
keys("a", 0.4)
keys(":sharedcheck\r", 0.4)
keys("W", 0.4)
keys("n\r", 0.4)         # declining does not submit the review's values
keys("W", 0.4)
keys("y\r", 1.2)
keys(":sharedcheck\r", 0.4)
keys("q", 0.4)
keys(":stalewritefixture\r",0.6)
keys("w",0.4)
stale_picker_shown = b"2 stale decisions in 2 books" in terminal
keys("\x0e\r",0.3)
keys("y\r",0.5)
stale_write_refused = b"fresh confirmation" in terminal
keys("w",0.4)
keys("\x0e\r",0.3)
keys("y\r",0.5)
keys("q",0.3)
keys("`",0.3)
keys(":focus j\r",0.3)
keys(":filter title:missing\r",0.3)
keys(":lua note('console ownership|'..uiman.filter())\r",0.3)
keys("`",0.3)
keys(":demowait\r", 1)
keys(":demoinput\r", 0.6)
keys("hi\r", 0.8)
keys(":demopick\r", 1.5)
keys(":lua note('typed')\r", 0.6)   # into the books picker, which is still open
keys("\x1b", 0.3)
keys(":lua note('after')\r", 0.6)
keys(":screenhold first\r", 0.5)
keys(":screenactive active\r", 0.4)
keys(":lua note('asleep|' .. taskman.spawn(function() taskman.sleep(60000) end))\r", 0.6)
keys(":restart-scripts\r", 2.5)
asleep = [l for l in open(out).read().splitlines() if l.startswith("asleep|")] if os.path.exists(out) else []
keys(":lua note('stale|' .. tostring(taskman.wake(%s)))\r" % (asleep[0].split("|")[1] if asleep else "0"), 0.6)
keys(":screenhold second\r", 0.5)
keys(":screenactive retry\r", 0.5)
# Unrelated background traffic does not reread a list.
keys(":demofilterrefresh\r", 0.5)
keys("q", 0.4)
# A real :propose path opens review before a deliberately blocked local pass.
keys(":reviewfixture\r", 0.8)
keys(":reviewfixturestate\r", 0.4)
keys(":allowlocal\r", 0.8)
keys(":reviewfixturestate\r", 0.4)
keys("j", 0.3)             # first book's title, below its heading
keys("a", 0.4)
keys("k", 0.3)             # accept advanced; return to title for the expansion test
keys("x", 0.4)             # expanding retains the title cursor
keys("v", 0.3)
# Collapse to the header before a first publisher proposal arrives.
keys("\x1bx", 0.4)
keys("\x1bx", 0.4)
keys(":allowsources\r", 0.8)
keys("v", 0.3)
keys("\x1bx", 0.4)
keys("v", 0.3)             # a later witness increments the count, not selection
keys(" ", 0.4)
keys("v", 0.3)
keys("x", 0.4)             # show all first-book fields
keys("G", 0.3)             # second book's publisher
keys("x", 0.4)
keys("G", 0.3)             # expanded second book's last live field
keys("v", 0.3)
keys("x", 0.4)             # collapse to the book heading
keys("x", 0.4)             # expand and restore the last field
keys("v", 0.3)
keys("\x1bX", 0.4)        # proposed fields for every loaded book
keys("v", 0.3)
keys("\x1bX", 0.4)        # collapse every loaded book
keys("v", 0.3)
keys("\x1bX", 0.4)
pump(0.5)                 # scrolling has automatically loaded further books
keys(":reviewfixturestate\r", 0.4)
keys("d", 0.4)
keys("y\r", 0.4)
keys(":reviewfixturestate\r", 0.4)
keys("q", 0.4)
keys(":onlypanelfixture\r", 0.4)
keys(":only\r", 0.5)
keys("g=g+", 0.3)
keys("q", 0.4)
keys(":q\r", 0)
end = time.time() + 5
while time.time() < end:
    pump(0.1)
    done, _ = os.waitpid(pid, os.WNOHANG)
    if done:
        break
else:
    os.kill(pid, 9)
    os.waitpid(pid, 0)

got = open(out).read() if os.path.exists(out) else ""
text = open(log, errors="replace").read() if os.path.exists(log) else ""
shutil.rmtree(t)
fails = 0


def check(what, ok):
    global fails
    print(("ok    " if ok else "FAIL  ") + what)
    fails += not ok


check("row splices preserve the selected key and deliver its current revision",
      "splice remove|20|item:20" in got and "splice revision|item:20|2" in got and "splice insert|21|item:20" in got)
check("a delivered row update preserves selection by key", "stable cursor|21" in got and "stable key|item:20" in got)
check("refresh traffic cannot evict queued actions", "queued actions|40" in got)
check("evidence reads do not block panel actions", "during evidence|second" in got and "evidence start|first" in got
      and ("evidence end|first" not in got or got.index("during evidence|second") < got.index("evidence end|first")))
check("only complete permitted bindings pass a panel", "allowed|pair" in got and "allowed|leader" in got
      and "blocked|" not in got)
check("a disallowed longer binding cannot delay an allowed exact binding", short_ran)
check("a dead global prefix returns movement to the focused panel", "panel cursor|2" in got)
check("panel search keeps its rows as the search target", "panel cursor|3" in got)
check("the console opens from a panel through a rebound multi-key binding", console_opened)
check("the console stays reachable during proposal review", review_console_opened)
check("typing in a prompt does not run global bindings", "key text|uy\\b" in got)
check("rebinding takes effect while a panel stays open", "allowed|rebound" in got)
check("explicit screen actions take precedence over global prefixes and utilities", got.count("panel own") == 2
      and got.count("allowed|rebound") == 1)
check("a key bound to a function runs it, with the book under the cursor", "key|gx|1" in got)
check("a key acts on the item under the cursor", "x|b|2" in got)
check("and the items are read again after it; keymap.set rebinds a screen's action", "x|c|2" in got)
check("an action's refusal is shown as an error", "not this one" in text)
check("an event in refresh runs its function, and the list reads its items again", "refreshed" in got)
check("the list returns when it closes", "list closed|a" in got)
check("Review Enter edits and c accepts a blank", "enter edit|Edited via Enter" in got and "clear edit|0" in got)
check("Review Tab inserts a proposal into the accepted field", "review completion|Completion Proposal" in got)
check("direct editing from Review targets its book without making a review decision",
      "live edit|2|Live edit from Review" in got and "live edit|1|" not in got
      and "accepted after live edit|Completion Proposal" in got)
check("review source picker exposes individual local sources",source_dialog_shown)
check("header acceptance advances to the next book header", "decision|accepted|2|2|1" in got and "header row|2|1|1|0|false|proposals" in got)
check("reject removes the book and write removes completed decisions", "decision|rejected|1|2|0" in got and "decision|written|0|0|0" in got)
check("Library commands and prompts cannot mutate the hidden list", "ownership filter|\n" in got
      and "enter belongs to Library" in text and "pick belongs to Library" in text)
check("Review workspace preserves its book across Library and Configuration switches",
      all(value in got for value in ["workspace|first|review|2","workspace|resumed|review|2",
        "workspace|afterconfig|review|2","workspace|library|library|1","workspace|config|config|"]))
check("Library marks do not become Review command selections", "workspace context|2|2" in got)
check("Review preserves its displayed alternative across workspace switches",
      got.count("live row|2|title|Workspace alternative|2|2")==2)
check("Sync automatically uses staged files in its own review", "workspace|sync|sync|-" in got and "sync membership|1" in got)
check("closing Review returns to Library", "workspace fixture closed" in got)
check("review globals share local prefixes and receive the owning book in every pane", got.count("view callback|2") == 3
      and got.count("view command|2") == 2 and "preview override|2" in got)
check("an unavailable Library sequence cannot hold a global binding open", scoped_short_ran)
check("preview and edit prefixes are skipped when their targets are absent",
      "no-preview short binding" in got and "no-book short binding" in got)
check("evidence jumps to its page and bracket keys page from review", "preview|jump|2|3" in got
      and "preview|back|2|2" in got and "preview|forward|2|3" in got)
check("preview inherits review actions and closes the compound view", "preview|inherited|2|3" in got
      and "evidence review closed" in got)
check("evidence navigation rejects a stale index and a changed book", "stale evidence|nil|The indexed file changed" in got
      and "wrong book evidence|nil|The selected book changed" in got)
check("e edits a form's field, through edit", "edit|pages|9" in got)
check("and the form returns when it closes", "form closed|9|never" in got)
check("review, a list: space shows the next alternative, a marks it, w writes it", "stored|1|Second Title" in got)
check("s names the review", "review named|kept" in got)
check("a dialog: a box, a choice, a typed value, what can't be changed, an action",
      "dialog|go|true|2|filled|false" in got)
check(":verify opens, and closes", "verify closed" in got)
check(":propose -i and :enrich -i open their dialogs, and q closes them", "after dialogs|true" in got)
check("a screen opened again goes to the open one", "review is already open" in text)
check(":snapshot alone opens the list, and n takes one", "snapshots|1" in got)
check("an action added to review through its module runs on the row", "mine|title|Second Title" in got)
check("the edit form: e edits a field, x takes a change back, w writes the rest",
      "stored|1|Edited Title" in got and "stored|1|Edited Title|authors" not in got)
check(":source sync reads the sync folder again", "in sync|1" in got)
check("uiman.jump answers false for a book not in the list", "jump|false" in got)
check("Tab completes a command's arguments from its list of words", "compwords|beta" in got)
check("from a kind of lulibre's: the filter language", "compkind|title:" in got)
check("from a Lua function, whose answer comes when it comes", "compfn|delta" in got)
check("lulibre's own commands complete from the same table", "sorted|sort:title" in got)
check("a second task's p:wait is refused, and the first hears the panel close",
      "second|false" in got and "first|nil" in got)
check("after :restart-scripts, wake finds no sleeper of the old state", "stale|false" in got)
check("service-requested pauses survive :restart-scripts", got.count("screen service asked") == 1
      and "screen hold|held back:" in got)
check("restarting scripts cancels active service work and releases its request slot", "screen active started" in got
      and "screen active|ok" in got)
check("uiman.input lets go of on_change once answered", "on_change let go|true" in got)
check("a task's pick cancelled late leaves the picker that took its place open",
      "after" in got and "typed" not in got)
check("Library console commands cannot mutate the list behind the console", "console ownership|\n" in got)
check("stale batch picker writes all stale books after confirmation", stale_picker_shown and stale_write_refused and got.count("stale batch written|1,2") == 1)
check("native list completion retains the preceding item and remove operator", "native tags|+kept, -math.number-theory.additive" in got)
check("native scalar completion finds a library value beyond the first page without accepting it",
      "native publisher|Z Library Press|nil" in got)
check("native edit records manual entries before writing", "native history|Live edit from Review" in got)
check("review does not inherit another review's acceptance", "shared columns|Shared Beta|live" in got)
check("f only displays this review's contribution; a accepts it", "shared accepted|live\nshared accepted|Shared Beta" in got)
check("W requires confirmation and writes this review's suggestion once", got.count("stored|1|Shared Beta") == 1)
check("write completion clears only the written review decision", "shared accepted|live" in got)
check("refresh callbacks can suppress unrelated list rebuilds", "refresh skipped|1" in got and "filtered reads|1" in got)
check("local-first review opens while local preparation is blocked", "local review|0|0|0|live" in got)
check("proposal work completes independently of review loading", "local review|3|3|1|live" in got)
check("expanding retains the selected title", "live row|1|title|Local Title 1|1|1" in got)
check("late witnesses append without changing the displayed choice", "live row|1|title|Local Title 1|1|2" in got)
check("Space reaches the appended offline witness", "live row|1|title|Later Title 1|2|2" in got)
check("collapse and expansion remember the live field cursor", got.count("live row|3|languages||1|1") == 2)
check("further groups load automatically without another dataset scan", "local review|3|3|1|Local Title 1" in got)
check("a collapsed header exposes late proposal counts and unseen fields", "header row|1|4|3|2|false|closed" in got)
check("Alt-X switches all loaded books between proposed fields and collapsed headers", "header row|3|4|3|1|false|proposals" in got
      and "header row|3|4|3|1|false|closed" in got)
check("book headers expose pending background work", "header state|1|2|2|0|true|proposals" in got)
check("discarding a review cancels its proposal operation", "local generation cancelled|true" in got)

if fails:
    print(got)
    print(text[-3000:])
    sys.exit(1)
print("all passed")
