#!/usr/bin/env python3
"""Bulk review state, bounded loading and late-field expansion; private fixtures."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

BIN = str(Path(sys.argv.pop(1)).resolve())
ROOT = Path(__file__).resolve().parents[1]
SCRIPT = r'''
local wit, sql, sqlite = require "wit", require "sql", require "lsqlite3"
local review, generation = require "lulib._review", require "lulib._generation"
utils.exec=function() error("external processes forbidden") end
require("curl").req=function() error("network forbidden") end
local function eq(a,b) assert(a==b,tostring(a).." ~= "..tostring(b)) end
local function same(a,b)
  eq(type(a),type(b))
  if type(a)~="table" then eq(a,b);return end
  for k,v in pairs(a) do if k~="current" then same(v,b[k]) end end
  for k,v in pairs(b) do if k~="current" then same(v,a[k]) end end
end
local a=wit.new("A")
wit.set(1,{{field="title",value="Alpha",source="local"},
  {field="authors",value="Hidden author",source="local",hidden=true}},a)
wit.set(2,{{field="title",value="Second",source="local"}},a)
local b=wit.new("B")
wit.set(1,{{field="title",value="Beta",source="online"}},b)
local accepted=wit.get(1,{review=b})[1].proposed.id
wit.accept(accepted)
wit.set(1,{{field="title",value="Gamma",source="online"}},b)
wit.manual(a,2,"publisher","")
local db=sql.open(setman.get("path.witdb"),sqlite.OPEN_READWRITE)
-- Bulk and single-book reads preserve review ownership and explicit alternatives.
local fa=wit.get(1,{review=a})[1]
local fb=wit.get(1,{review=b})[1]
eq(fa.proposed.value,"Alpha");assert(not fa.accepted and not fa.stale)
eq(fb.proposed.value,"Gamma");eq(fb.accepted.id,accepted);assert(not fb.stale)
local all,order=wit.all{review=a,books={2,1,2}}
eq(#order,2);eq(order[1],2);eq(order[2],1)
same(all[1],wit.get(1,{review=a}));same(all[2],wit.get(2,{review=a}))
eq(#select(2,wit.all{review=a,books={}}),0)
-- Migration remains lazy and captures the live value/revision exactly once.
sql.run(db,"UPDATE review_fields SET live=NULL WHERE review=? AND book=1 AND field='title'",a)
local migrated=wit.get(1,{review=a})[1]
assert(not migrated.stale)
local baseline=sql.run(db,"SELECT live,revision FROM review_fields WHERE review=? AND book=1 AND field='title'",a)[1]
eq(baseline.live,wit.now(1,"title"));eq(baseline.revision,migrated.revision)
-- Clearing or discarding another review never changes this review's decision.
wit.unmark(accepted);assert(not wit.get(1,{review=a})[1].accepted)
wit.accept(accepted);wit.discard(b)
eq(#wit.get(1,{review=a})[1].alts,1)
eq(wit.history(1,"title")[1].value,"Beta")
-- Query growth depends on book chunks, never on field count.
local ids={}
for book=1001,1501 do
  ids[#ids+1]=book
  local fields={}
  for _,field in ipairs{"title","authors","publisher","pubdate"} do
    fields[#fields+1]={field=field,value="Fixture "..book,source="fixture"}
  end
  wit.set(book,fields,a)
end
local run=sql.run;local queries=0
sql.run=function(...) queries=queries+1;return run(...) end
local bulk,books=wit.all{review=a,books=ids}
sql.run=run
eq(#books,501);eq(#bulk[1001],4)
assert(queries<=4,"per-field SQL regression: "..queries)
print("bulk queries "..queries.." for 2004 fields")

-- Capture the real review controller, leaving native keystrokes to screens.py.
local spec
uiman.list=function(o) spec=o end
local function open(which,policy)
  setman.set("review_batch",2);setman.set("review_expand",policy)
  review.open(nil,{review=which});return spec.items()
end
local function head(rows,book)
  for _,e in ipairs(rows) do if e.head and e.book==book then return e end end
end
local function field(rows,book,name)
  for _,e in ipairs(rows) do if e.book==book and e.field==name then return e end end
end
-- Drive the list publication path on a saved review with over 2,000 fields.
-- Simulate a late field, a changed value, and removal with another book selected.
setman.set("review_batch", 600)
review.open(nil,{review=a})
local controller=spec
local real_panel,headless=uiman.panel,lulib.headless
local updates, step, built, reads = {}, 0, 0, {}
local render=controller.row
controller.row=function(e) built=built+1;return render(e) end
local all=wit.all
wit.all=function(o) reads[#reads+1]=#o.books;return all(o) end
local fake={update=function(_,u)
  local n,removed=0,0
  for _,range in ipairs(u.ranges) do n=n+#range.rows;removed=removed+range.remove end
  updates[#updates+1]={sent=n,removed=removed}
end, detail=function() end}
fake.wait=function()
  step=step+1
  if step==1 then
    assert(built>=2004); built=0
    wit.extend(1200,{{field="series",value="Late field",source="fixture"}},a)
  elseif step==2 then
    assert(built<=6 and reads[#reads]==1 and updates[#updates].sent==2)
    assert(queries<=12, "late arrival queries: "..queries)
    sql.run=run
    built=0
    wit.manual(a,1200,"series","Replacement")
  elseif step==3 then
    assert(built<=6 and updates[#updates].sent==1)
    built=0
    wit.clear_books(a,{1200})
  else
    eq(built,0);eq(updates[#updates].sent,0);eq(updates[#updates].removed,6)
    return nil
  end
  if step==1 then
    queries=0;sql.run=function(...) queries=queries+1;return run(...) end
  end
  controller.refresh.proposed({book=1200})
  return "<Refresh>"
end
setmetatable(fake,{__close=function() end})
uiman.panel=function() return fake end
lulib.headless=false
controller.band=nil
require("lulib._uiman").list(controller)
lulib.headless=headless
uiman.panel=real_panel;wit.all=all
local c=wit.new("loaded view")
for _,book in ipairs{101,102,103} do wit.set(book,{{field="title",value="Local",source="local"}},c) end
wit.track(104,c) -- A finished saved view omits books without visible proposals.
eq(#wit.scope(c),4)
local rows=open(c,"proposals")
assert(head(rows,101) and head(rows,102) and not head(rows,103))
eq(head(rows,101).proposals,1);eq(head(rows,101).fields,1)
wit.extend(101,{{field="publisher",value="Late",source="offline"}},c)
rows=spec.items()
eq(head(rows,101).proposals,2);eq(head(rows,101).fields,2)
eq(head(rows,101).new_proposals,1);assert(field(rows,101,"publisher"))
spec.on_select(field(rows,101,"title"));eq(head(spec.items(),101).new_proposals,1)
assert(spec.on_select(field(rows,101,"publisher")))
eq(head(spec.items(),101).new_proposals,0)
spec.actions.expand_proposals(head(spec.items(),101))
wit.extend(101,{{field="authors",value="New author",source="offline"}},c)
rows=spec.items();eq(head(rows,101).mode,"closed");eq(head(rows,101).new_fields,1)
assert(not field(rows,101,"authors"))
assert(spec.on_select(rows[#rows],#rows,{near_end=true}))
rows=spec.items();assert(head(rows,103));assert(not head(rows,104))
assert(not spec.actions.more)
assert(not spec.on_select(rows[#rows],#rows,{near_end=true}))
eq(#spec.items(),#rows)

rows=open(c,"never");eq(head(rows,101).mode,"closed");assert(not field(rows,101,"title"))
spec.actions.expand_proposals(head(rows,101));rows=spec.items()
eq(head(rows,101).mode,"proposals");assert(field(rows,101,"publisher"));assert(not field(rows,101,"languages"))
spec.actions.expand(head(rows,101));rows=spec.items();assert(field(rows,101,"languages"))
spec.actions.expand_proposals_all(head(rows,101));rows=spec.items()
eq(head(rows,101).mode,"proposals");eq(head(rows,102).mode,"proposals")
spec.actions.expand_proposals_all(head(rows,101));rows=spec.items()
eq(head(rows,101).mode,"closed");eq(head(rows,102).mode,"closed")

rows=open(c,"all");assert(field(rows,101,"languages"))
rows=open(c,"arrival")
spec.actions.expand_proposals(head(rows,101));eq(head(spec.items(),101).mode,"closed")
wit.extend(101,{{field="tags",value="Late tag",source="offline"}},c)
rows=spec.items();eq(head(rows,101).mode,"proposals");assert(field(rows,101,"tags"))
eq(head(rows,101).new_fields,1)
spec.actions.expand_proposals(head(rows,101));spec.items()
-- Merely refreshing or improving a score is not another arrival.
wit.extend(101,{{field="tags",value="Late tag",source="offline",score=1}},c)
eq(head(spec.items(),101).mode,"closed")

local d=wit.new("background")
local operation=generation.new({201},{online=false},d)
rows=open(d,"never");eq(#rows,0)
eq(spec.status()[1],"background")
eq(wit.summary(d).submitted,1)
wit.extend(201,{{field="title",value="Arrived",source="fixture"}},d)
rows=spec.items();assert(head(rows,201).pending)
generation.cancel(d);assert(not head(spec.items(),201).pending)
eq(head(spec.items(),201).mode,"closed")
-- File metadata stays fresh even when only the index timestamp changes.
local bookman=require "bookman"
local files=bookman.files
local stamp=101
bookman.files=function() return {{id=1,indexed=stamp}} end
local e=wit.new("file revisions")
wit.set(1,{{field="title",value="Revision",source="local"}},e)
rows=open(e,"proposals");eq(field(rows,1,"title").stamp,"1:101")
stamp=102
eq(field(spec.items(),1,"title").stamp,"1:102")
bookman.files=files
-- Explicit additional sources also expose pending state across panel reopening.
local net,propose=require "net",require "lulib._propose"
local enrich_many,proposing=net.enrich_many,propose.propose
net.enrich_many=function() taskman.sleep(20) end
propose.propose=function(book,settings,destination)
  assert(settings.append)
  wit.extend(book,{{field="publisher",value="Additional",source="extra"}},destination)
end
local review_sources=require("lulib._dialogs").review_sources
require("lulib._dialogs").review_sources=function() return {online=true} end
rows=open(e,"proposals")
spec.actions.sources(rows[1]);assert(head(spec.items(),1).pending)
assert(not generation.enrich(e,{1}),"duplicate additional lookup was admitted")
rows=open(e,"proposals");assert(head(rows,1).pending)
local deadline=require("luv").hrtime()+2e9
repeat
  taskman.sleep(5);rows=spec.items()
  assert(require("luv").hrtime()<deadline,"additional sources still pending")
until not head(rows,1).pending
assert(field(rows,1,"publisher"),"additional publisher missing: " .. tostring(generation.book_status(e,1).failed))
spec.actions.sources(rows[1]);assert(head(spec.items(),1).pending)
spec.actions.stop(rows[1]);assert(not head(spec.items(),1).pending)
taskman.sleep(30)
assert(generation.enrich(d,{201}))
assert(not generation.source(d,201),"an explicitly requested lookup was blocked by a stopped operation")
generation.cancel(d)
net.enrich_many,propose.propose=enrich_many,proposing
require("lulib._dialogs").review_sources=review_sources
-- Expanded live identifiers and new identifier proposals share canonical rows.
local identifiers=wit.new("identifiers")
wit.set(2,{{field="identifier:isbn",value="9780000000002",source="fixture"}},identifiers)
rows=open(identifiers,"all")
local doi,isbn=field(rows,2,"identifier:doi"),field(rows,2,"identifier:isbn")
assert(doi and doi.plain);assert(isbn and not isbn.plain)
eq(review.cells(doi,wit.now(2,doi.field))[2],"id:doi")
eq(review.cells(isbn,wit.now(2,isbn.field))[2],"id:isbn")
eq(wit.now(2,doi.field),"10.1000/xyz")
assert(not field(rows,2,"identifiers"))
-- Arrival positions survive reranking, later lower ids and controller reopening.
local arrival=wit.new("Arrival order")
wit.track(9,arrival);wit.track(2,arrival);wit.track(7,arrival)
wit.set(7,{{field="title",value="First",source="fixture"}},arrival)
wit.set(2,{{field="title",value="Second",source="fixture"}},arrival)
rows=open(arrival,"proposals");eq(rows[1].book,7)
wit.set(9,{{field="title",value="Third",source="fixture"}},arrival)
wit.set(7,{{field="title",value="First replaced",source="fixture"}},arrival)
local books=wit.books{review=arrival};eq(table.concat(books,","),"7,2,9")
rows=open(arrival,"proposals");eq(rows[1].book,7)
local summary=wit.summary(arrival);eq(summary.books,3);eq(summary.submitted,3);eq(summary.fields,3);eq(summary.unresolved,3)
wit.accept(wit.get(7,{review=arrival})[1].proposed.id)
summary=wit.summary(arrival);eq(summary.accepted,1);eq(summary.unresolved,2)
spec.actions.from_review_all(rows[1]);eq(wit.summary(arrival).accepted,1)
spec.actions.accept_all(rows[1]);eq(wit.summary(arrival).accepted,3)
assert(spec.status()[2]:find("",1,true));assert(not rows[1].head:find("proposals over",1,true))
assert(not rows[1].head:find("▾ 7",1,true))
wit.name(arrival,"");eq(spec.status()[1],"Review "..arrival)
local current=wit.current();local sync=wit.sync();eq(wit.current(),current);eq(wit.sync(),sync)
wit.sync_scope({-91,-92});eq(#wit.scope(sync),2)
wit.set(-91,{{field="title",value="Staged",source="fixture"}},sync)
wit.sync_scope({-92});eq(#wit.scope(sync),1);eq(wit.summary(sync).books,0)
-- Header acceptance, bulk acceptance and removal use the full scope.
local flow=wit.new("Decision workflow")
wit.set(1,{{field="title",value="Flow title",source="fixture"},{field="title",value="Other flow title",source="fixture"},
  {field="authors",value="Flow author",source="fixture"}},flow)
wit.set(2,{{field="title",value="Flow second",source="fixture"}},flow)
wit.set(3,{{field="title",value="Flow third",source="fixture"}},flow)
rows=open(flow,"proposals")
spec.actions.accept(head(rows,1));eq(wit.accepted(1,"title").value,"Flow title")
eq(wit.accepted(1,"authors").value,"Flow author")
eq(spec.cursor(),flow..":2:head")
rows=spec.items();spec.actions.accept_all(head(rows,1));eq(wit.summary(flow).accepted,4)
wit.unmark(wit.accepted(3,"title").id)
spec.on_select(rows[#rows],#rows,{near_end=true})
rows=spec.items();spec.actions.reject(head(rows,3));rows=spec.items();assert(not head(rows,3))
spec.actions.reject(field(rows,1,"title"));rows=spec.items()
assert(not field(rows,1,"title"));eq(spec.cursor(),flow..":2:head")
-- Book 3 is synthetic; perform Store writes only for the two real fixture books.
review.open({1,2},{review=flow});rows=spec.items()
local input,calibre=uiman.input,require("store").calibre
uiman.input=function() return "y" end
require("store").calibre=function() return true end
assert(spec.actions.write(head(rows,1)))
eq(#spec.items(),0)
uiman.input=input;require("store").calibre=calibre
-- Source selection also filters cached records, not only outgoing requests.
local net,service=require "net",require "net.service"
local keys,kept=net.keys,service.kept
service.define("choice-a",{ident="test",request=function() error("network forbidden") end,
  record=function() return {title="Allowed"} end})
service.define("choice-b",{ident="test",request=function() error("network forbidden") end,
  record=function() return {publisher="Unselected noise"} end})
net.keys=function() return {{service="choice-a",key="one"},{service="choice-b",key="two"}} end
service.kept=function() return "cached record" end
local cached=net.records(1,nil,{services={["choice-a"]=true}})
eq(#cached,1);eq(cached[1].service,"choice-a")
local sources=require("lulib._sources").of(1,nil,nil,{["choice-a"]=true})
for _,source in ipairs(sources) do assert(source.name~="choice-b") end
setman.set("proposal_sources","none");assert(next(propose.settings().services)==nil)
setman.set("proposal_sources","choice-a");assert(propose.settings().services["choice-a"])
setman.set("proposal_sources","all");eq(propose.settings().services,nil)
local filtered=wit.new("Filtered sources")
wit.set(1,{{field="title",value="Keep suggestion",source="choice-a"},
  {field="publisher",value="Keep accepted",source="choice-b"},
  {field="series",value="Remove suggestion",source="choice-b"}},filtered)
local accepted=wit.get(1,{review=filtered})
for _,f in ipairs(accepted) do if f.field=="publisher" then wit.accept(f.proposed.id) end end
local unrelated=wit.new("Other sources")
wit.set(2,{{field="series",value="Other review untouched",source="choice-b"}},unrelated)
wit.filter_sources(filtered,{["choice-a"]=true})
eq(wit.accepted(1,"publisher",filtered).value,"Keep accepted")
local surviving=wit.get(1,{review=filtered});eq(#surviving,2)
eq(wit.get(2,{review=unrelated})[1].proposed.value,"Other review untouched")
net.keys,service.kept=keys,kept
-- Offline services without a covering network counterpart must still run.
local requested=0
service.define("offline-alone",{ident="test",offline=true,pace=0,
  request=function(keys) requested=requested+1;return {[keys[1]]="local result"} end,
  record=function() return {title="Offline result"} end})
local oldkeys=net.keys
net.keys=function() return {{service="offline-alone",key="local-only"}} end
net.enrich_many({1},{review=flow,offline=true,services={["offline-alone"]=true}})
eq(requested,1)
net.keys=oldkeys
-- An accepted alternate keeps its displayed identity after the origin is discarded.
local origin=wit.new("Cycle origin")
wit.set(7001,{{field="title",value="Origin title",source="fixture"}},origin)
local destination=wit.new("Cycle destination")
wit.set(7001,{{field="title",value="Destination title",source="fixture"}},destination)
rows=open(destination,"proposals")
local chosen=field(rows,7001,"title")
spec.actions.next(chosen);chosen=field(spec.items(),7001,"title")
eq(chosen.alts[chosen.i].value,"Origin title")
spec.actions.accept(chosen)
wit.discard(origin)
chosen=field(spec.items(),7001,"title")
eq(chosen.alts[chosen.i].value,"Origin title")
assert(review.cells(chosen,chosen.current)[1]:find("✓",1,true))
-- Page passages use indexed text, source spans and the indexing timestamp.
local index=sql.open(setman.get("path.indexdb"),sqlite.OPEN_READWRITE)
sql.run(index,"INSERT OR IGNORE INTO files(book,format,path,outcome,npages,indexed_at) VALUES(2,'TXT','fixture.txt',1,3,701)")
sql.run(index,"UPDATE files SET outcome=1,npages=3,indexed_at=701 WHERE book=2 AND format='TXT'")
local file=sql.run(index,"SELECT id FROM files WHERE book=2 AND format='TXT'")[1].id
sql.run(index,"DELETE FROM lines WHERE file=?",file)
for page,value in ipairs{"Unrelated introduction", "Needle Evidence Phrase by Paul Erdős, 1996", "Needle Evidence Phrase repeated"} do
  sql.run(index,"INSERT INTO lines(file,page,n,text,size,flags,x0,y0,x1,y1) VALUES(?,?,0,?,12,0,0,10,400,30)",file,page,value)
end
local evidence=require "lulib._evidence"
local result=evidence.find(2,"title","Needle Evidence Phrase")
eq(result.found,3);eq(result.words,3);eq(result.location.page,2);eq(result.location.stamp,701)
local text <close> = require("txt").load(file)
local at=text.text:find("Needle Evidence Phrase repeated",1,true)
result=evidence.find(2,"title","Needle Evidence Phrase",{file=file,start=at,stop=at+20})
eq(result.location.page,3)
eq(evidence.find(2,"authors","Paul Erdős").location.page,2)
eq(evidence.find(2,"pubdate","1996-05-01").location.page,2)
assert(not evidence.find(2,"title","").location)
assert(not evidence.find(2,"title","Missing words").location)
assert(not evidence.find(2,"title","Needle",{file=-987}).location)
-- Changing text and its index timestamp invalidates the detached passage cache.
sql.run(index,"UPDATE lines SET text='No matching value remains' WHERE file=?",file)
sql.run(index,"UPDATE files SET indexed_at=702 WHERE id=?",file)
assert(not evidence.find(2,"title","Needle Evidence Phrase").location)
print("review loading passed")
'''


class ReviewLoading(unittest.TestCase):
    def test_bulk_state_loading_policies_and_arrivals(self):
        with tempfile.TemporaryDirectory(prefix='lulibre-review-loading-') as tmp:
            root = Path(tmp)
            subprocess.run(['sh', str(ROOT/'test/mklib.sh'), str(root/'library')], check=True, capture_output=True)
            script = root/'review.lua'
            script.write_text(SCRIPT)
            env = os.environ | {'XDG_CONFIG_HOME':str(root/'config'), 'XDG_DATA_HOME':str(root/'data'),
                'XDG_STATE_HOME':str(root/'state'), 'LULIBRE_LOG':str(root/'app.log')}
            result = subprocess.run([BIN,'--clean','-L',str(root/'library'),'run',str(script)],
                                    env=env,cwd=root,capture_output=True,text=True,timeout=20)
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)
            self.assertIn('review loading passed',result.stdout)


class ArrivalPersistence(unittest.TestCase):
    def test_order_survives_reopen_and_legacy_backfill(self):
        with tempfile.TemporaryDirectory(prefix='lulibre-arrivals-') as tmp:
            root=Path(tmp)
            subprocess.run(['sh',str(ROOT/'test/mklib.sh'),str(root/'library')],check=True,capture_output=True)
            env=os.environ|{'XDG_CONFIG_HOME':str(root/'config'),'XDG_DATA_HOME':str(root/'data'),'XDG_STATE_HOME':str(root/'state')}
            scripts=[
                'local w=require "wit"; local r=w.new("persist"); w.track_many({1,2},r); w.set(2,{{field="title",value="first",source="fixture"}},r); w.set(1,{{field="title",value="second",source="fixture"}},r)',
                'local w=require "wit"; assert(table.concat(w.books(),",")=="2,1"); local s=require "sql"; local d=s.open(setman.get("path.witdb"),require("lsqlite3").OPEN_READWRITE); s.run(d,"DROP TABLE review_arrivals")',
                'local w=require "wit"; assert(table.concat(w.books(),",")=="2,1"); assert(w.summary(w.current()).submitted==2)'
            ]
            for i,body in enumerate(scripts):
                script=root/('phase'+str(i)+'.lua');script.write_text(body)
                result=subprocess.run([BIN,'--clean','-L',str(root/'library'),'run',str(script)],env=env,capture_output=True,text=True,timeout=15)
                self.assertEqual(result.returncode,0,result.stdout+result.stderr)

if __name__=='__main__': unittest.main()
