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
-- The old per-field reader is a semantic reference, not a timing benchmark.
local function legacy(book,which,deep)
  local out={}
  for _,f in ipairs(sql.run(db,"SELECT * FROM review_fields WHERE review=? AND book=? ORDER BY field",which,book)) do
    local chosen,revision=wit.accepted(book,f.field)
    local alts=sql.run(db,"SELECT w.*,r.name AS review_name FROM wits w LEFT JOIN reviews r ON r.id=w.review"
      .." WHERE w.book=? AND w.field=? AND ((w.active=1 AND (? OR w.hidden=0)) OR w.id=?)"
      .." ORDER BY (w.review=?) DESC,w.review,w.alt,w.id",book,f.field,deep and 1 or 0,chosen and chosen.id,which)
    local own
    for _,alt in ipairs(alts) do
      if alt.active==1 and alt.review==which and not own then own=alt end
      if chosen and alt.id==chosen.id then alt.decision="accept" end
    end
    if own or chosen or deep then
      if #alts==0 then alts[1]={field=f.field,value=wit.now(book,f.field) or "",source="live",live=true} end
      out[#out+1]={field=f.field,alts=alts,proposed=own,accepted=chosen,revision=revision,
        stale=f.live~=(wit.now(book,f.field) or "") or f.revision~=revision}
    end
  end
  return out
end
for _,which in ipairs{a,b} do
  for _,deep in ipairs{false,true} do
    for _,book in ipairs{1,2} do same(legacy(book,which,deep),wit.get(book,{review=which,deep=deep})) end
  end
end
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
-- A cleared choice still has a revision; discarded origins retain accepted values.
wit.unmark(accepted);same(legacy(1,a,false),wit.get(1,{review=a}))
wit.accept(accepted);wit.discard(b)
same(legacy(1,a,false),wit.get(1,{review=a}))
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
spec.actions.more(rows[1]);rows=spec.items();assert(head(rows,103));assert(not head(rows,104))
spec.actions.more(rows[1]);eq(#spec.items(),#rows)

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
rows=open(d,"never");assert(head(rows,201).pending)
assert(head(rows,201).head:find("No proposals",1,true))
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


if __name__=='__main__': unittest.main()
