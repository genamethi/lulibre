-- Deterministic local-first UI fixture; all records belong to test/mklib.sh.
-- No live metadata service is contacted. Shared by PTY and browser proof.
local propose, wit = require "lulib._propose", require "wit"
local generation, net, service = require "lulib._generation", require "net", require "net.service"
local local_allowed, sources_allowed, review, scans = false, false, nil, 0
local view = require "lulib._review"
for _, action in ipairs{"expand","expand_all","expand_proposals","expand_proposals_all"} do
  local fn = view.actions[action]
  view.actions[action] = function(e, alt, state)
    note("expansion action|" .. action .. "|" .. tostring(e.book) .. "|" .. tostring(state.expanded[e.book]))
    return fn(e, alt, state)
  end
end
local current_list, list = nil, uiman.list
uiman.list = function(o)
  if o.screen == "review" then current_list = o end
  return list(o)
end
table.insert(view.screen.actions, { "inspect_fixture", "v", "record the displayed field for the fixture" })
view.whole.inspect_fixture = true
view.actions.inspect_fixture = function(e, alt)
  if not alt then
    note(("header row|%d|%d|%d|%d|%s|%s"):format(e.book,e.proposals,e.fields,e.new_proposals,tostring(e.pending),e.mode))
    return true
  end
  note(("live row|%d|%s|%s|%d|%d"):format(e.book,e.field,alt.value,e.i,#e.alts))
  return true
end
scrnman.create("review", view.screen)
cmdman.create("allowlocal", function() local_allowed = true end)
cmdman.create("allowsources", function() sources_allowed = true end)
cmdman.create("reviewfixturestate", function()
  if not review then return end
  local run = generation.get(review)
  local choice = wit.accepted(1, "title")
  local heads = {}
  for _, e in ipairs(current_list.items()) do if e.head then heads[#heads+1]=e end end
  note(("local review|%d|%d|%d|%s"):format(#heads, run.prepared, scans, choice and choice.value or "live"))
  for _, e in ipairs(heads) do
    note(("header state|%d|%d|%d|%d|%s|%s"):format(e.book,e.proposals,e.fields,e.new_proposals,tostring(e.pending),e.mode))
  end
  note("local generation cancelled|" .. tostring(run.cancelled or false))
end)
cmdman.create("reviewfixture", function()
  local original, original_keys = propose.once, net.keys
  -- Earlier screen cases leave contributions in this private fixture library.
  for _, previous in ipairs(wit.reviews()) do wit.discard(previous.id) end
  review = wit.new("Local-first fixture")
  local_allowed, sources_allowed, scans = false, false, 0
  setman.set("propose_batch", 2)
  setman.set("review_batch", 2)
  setman.set("review_expand", "proposals")
  service.define("fixture-source", { ident="test", covers="fixture-network", pace=0, batch=100,
    request=function(keys)
      scans = scans + 1
      while not sources_allowed do taskman.sleep(10) end
      local out = {}; for _, key in ipairs(keys) do out[key] = "offline record" end; return out
    end })
  net.keys = function(book) return {{service="fixture-source",key=tostring(book),ident="test"}} end
  propose.once = function(book, w, destination)
    while not local_allowed do taskman.sleep(10) end
    local fields = {
      {field="title",value="Local Title "..book,source="local grammar",score=0.9},
      {field="authors",value="Local Author "..book,source="local grammar",score=0.85},
    }
    if w.append then
      fields = {{field="title",value="Later Title "..book,source="offline fixture",score=1},
        {field="publisher",value="Later Publisher",source="offline fixture",score=1}}
      wit.extend(book, fields, destination)
    else wit.set(book, fields, destination) end
    local kept = require "lulib._kept"
    local file = kept.file_of(book)
    local k <close> = kept.open(file and file.id, file and file.indexed)
    for _, field in ipairs(fields) do k:put("check", field.field.."\0"..field.value, {3,3}) end
    return 2
  end
  local cleanup <close> = setmetatable({}, { __close=function()
    generation.cancel(review)
    sources_allowed = true
    propose.once, net.keys = original, original_keys
  end })
  require("cmd").propose({1,2,3})
end)
