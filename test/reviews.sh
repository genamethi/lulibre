#!/bin/sh
# Independent reviews, acceptance history, stale books and delayed writes.
# All state is confined to a throwaway fixture; the store is a Lua stand-in.
set -eu
bin=$(realpath "$1")
src=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
cleanup() {
  python3 - "$t" <<'PY_CLEAN'
import shutil, sys
shutil.rmtree(sys.argv[1])
PY_CLEAN
}
trap cleanup EXIT
sh "$src/mklib.sh" "$t/lib"
export XDG_CONFIG_HOME=$t/config XDG_DATA_HOME=$t/data XDG_STATE_HOME=$t/state
cat > "$t/reviews.lua" <<'LUA'
local wit, store = require "wit", require "store"
local sql, sqlite = require "sql", require "lsqlite3"
local function eq(a,b) assert(a==b, tostring(a).." ~= "..tostring(b)) end
local function proposal(review, book, value)
  wit.set(book, {{field="title",value=value,source="test",score=1}}, review)
  for _, f in ipairs(wit.get(book,{review=review})) do if f.field=="title" then return f.proposed.id end end
end
local a=wit.new("A")
local aid=proposal(a,1,"Alpha")
local b=wit.new("B")
local bid=proposal(b,1,"Beta")
wit.accept(aid)
eq(wit.accepted(1,"title",a).value,"Alpha")
eq(wit.accepted(1,"title",b),nil)
local f=wit.get(1,{review=b})[1]
eq(f.proposed.value,"Beta");eq(#f.alts,2);assert(not f.stale)
wit.accept(aid,nil,b)
local borrowed=wit.accepted(1,"title",b)
assert(borrowed.id~=aid);eq(borrowed.review,b);eq(borrowed.origin_review,a);eq(borrowed.origin_candidate,aid)
eq(#wit.get(1,{review=b})[1].alts,2)
wit.reject(aid,b)
eq(wit.accepted(1,"title",a).id,aid)
assert(not wit.accepted(1,"title",b))
proposal(b,1,"Beta reranked")
wit.accept(aid,nil,b)
wit.manual(b,1,"title","Manual B")
eq(wit.accepted(1,"title",a).value,"Alpha")
-- A selected field with no proposal cannot acquire another review's proposals.
local empty=wit.new("No matching proposal")
wit.begin(empty,{1},{title=true,publisher=true})
eq(#wit.get(1,{review=empty}),0)
for _, field in ipairs(wit.get(1,{review=empty,deep=true})) do
  assert(not field.accepted and not field.proposed)
  eq(#field.alts,1);assert(field.alts[1].live)
end
local suggestions=wit.suggestions(1,"title")
local found=false;for _, w in ipairs(suggestions) do if w.value=="Manual B" then found=true end end;assert(found)
-- Discard destroys proposals and decisions; accepted values survive only in history.
wit.discard(b)
eq(wit.accepted(1,"title",b),nil)
local db=sql.open(setman.get("path.witdb"),sqlite.OPEN_READWRITE)
eq(sql.run(db,"SELECT count(*) AS n FROM wits WHERE review=?",b)[1].n,0)
found=false;for _, w in ipairs(wit.history(1,"title")) do if w.value=="Manual B" then found=true end end;assert(found)
for _, w in ipairs(wit.suggestions(1,"title")) do assert(w.value~="Beta" and w.value~="Beta reranked") end
local c=wit.new("C");assert(c>b)
local cid=proposal(c,1,"Gamma");assert(cid>bid)
-- Borrowed acceptance survives discarding its origin, without retaining its proposals.
local source=wit.new("Origin")
local source_id=proposal(source,2,"Borrowed value")
local destination=wit.new("Destination");proposal(destination,2,"Own value")
wit.accept(source_id,nil,destination);wit.discard(source)
eq(wit.accepted(2,"title",destination).value,"Borrowed value")
eq(wit.accepted(2,"title",destination).origin_review,source)
wit.accept(wit.accepted(2,"title",destination).id,"",destination)
eq(wit.accepted(2,"title",destination).value,"")
eq(wit.accepted(2,"title",destination).source,"manual")
eq(wit.accepted(2,"title",destination).origin_review,nil)
-- History is distinct FIFO, per book/field, and independent of review lifetime.
setman.set("field_history_limit",3)
for _,value in ipairs{"one","two","three","two","four"} do wit.remember(2,"publisher",value) end
local history=wit.history(2,"publisher")
eq(#history,3);eq(history[1].value,"two");eq(history[3].value,"four")
eq(#wit.history(1,"publisher"),0)
local settings=require("lulib._config").settings(false)
found=false;for _, setting in ipairs(settings) do if setting.name=="field_history_limit" then found=true end end;assert(found)
-- Failed writes and decisions made while a write waits retain their ownership.
wit.accept(cid)
store.apply=function() return nil,"failed" end
local batch,err=wit.write(c);eq(batch,nil);eq(err,"failed")
eq(wit.accepted(1,"title",c).id,cid)
store.apply=function(changes)
  eq(changes[1].value,"Gamma")
  wit.manual(c,1,"title","Newer entry")
  taskman.sleep(1)
  return 71
end
eq(wit.write(c),71);eq(wit.accepted(1,"title",c).value,"Newer entry")
eq(wit.accepted(1,"title",a).value,"Alpha")
-- Removing/restarting a book while a write waits cannot erase its new decision.
local restarted=wit.new("Restarted while writing")
local submitted=proposal(restarted,1,"Submitted")
wit.accept(submitted)
store.apply=function()
  wit.clear_books(restarted,{1});wit.begin(restarted,{1},{title=true})
  wit.manual(restarted,1,"title","New cycle decision")
  return 76
end
eq(wit.write(restarted),76)
eq(wit.accepted(1,"title",restarted).value,"New cycle decision")
store.apply=function() wit.discard(restarted);return 77 end
eq(wit.write(restarted),77)
for _, name in ipairs{"field_choices","review_fields","review_guards","wits"} do
  eq(sql.run(db,"SELECT count(*) n FROM "..name.." WHERE review=?",restarted)[1].n,0)
end
-- Scope is captured before results: even a selected field with no proposal invalidates the book.
local index=sql.open(setman.get("path.indexdb"),sqlite.OPEN_READWRITE)
local title=wit.now(1,"title")
sql.run(index,"UPDATE books SET title='Changed live' WHERE id=1")
wit.refresh(empty)
eq(#wit.scope(empty),0);assert(not wit.available(empty,1))
wit.extend(1,{{field="title",value="Late result",source="test"}},empty)
eq(#wit.scope(empty),0);eq(#wit.get(1,{review=empty}),0)
sql.run(index,"UPDATE books SET title=? WHERE id=1",title)
-- Unrelated fields do not invalidate a selected-title review.
local d=wit.new("D");wit.begin(d,{1},{title=true});proposal(d,1,"D title")
local publisher=wit.now(1,"publisher")
sql.run(index,"UPDATE books SET publisher='Unrelated' WHERE id=1")
eq(#wit.refresh(d),0)
sql.run(index,"UPDATE books SET publisher=? WHERE id=1",publisher)
-- Identifiers invalidate an unrelated selected field by default; the option disables that rule.
local idsreview=wit.new("Identifier change")
wit.begin(idsreview,{2},{title=true});proposal(idsreview,2,"Identifier proposal")
local saved_ids=sql.run(index,"SELECT idents FROM books WHERE id=2")[1].idents
sql.run(index,"UPDATE books SET idents='test-id:original' WHERE id=2")
eq(#wit.refresh(idsreview),1);assert(not wit.available(idsreview,2))
local keepids=wit.new("Keep identifier changes")
wit.begin(keepids,{2},{title=true});proposal(keepids,2,"Keep proposal")
setman.set("clear_on_changed_identifier",false)
sql.run(index,"UPDATE books SET idents='test-id:corrected' WHERE id=2")
eq(#wit.refresh(keepids),0)
local selectedids=wit.new("Selected identifiers")
wit.begin(selectedids,{2},{identifiers=true});proposal(selectedids,2,"Selected identifier proposal")
sql.run(index,"UPDATE books SET idents='test-id:again' WHERE id=2")
eq(#wit.refresh(selectedids),1)
setman.set("clear_on_changed_identifier",true)
sql.run(index,"UPDATE books SET idents=? WHERE id=2",saved_ids)
-- With automatic clearing off, only live changes are stale; acceptance elsewhere is harmless.
setman.set("clear_on_stale_field",false)
wit.accept(aid);eq(#wit.changed(d),0)
sql.run(index,"UPDATE books SET title='Stale title' WHERE id=1")
wit.manual(d,1,"title","D decision")
assert(#wit.changed(d)>0)
batch,err=wit.write(d);eq(batch,nil);assert(err:find("Stale"))
-- Stale actions operate on books across the batch, and cancellation writes nothing.
wit.begin(d,{2},{title=true});local did=proposal(d,2,"Second decision");wit.accept(did)
local title2=wit.now(2,"title")
sql.run(index,"UPDATE books SET title='Stale second' WHERE id=2")
local review=require "lulib._review"
local input,pick=uiman.input,uiman.pick
local calls,submitted=0,{}
uiman.input=function() return "y" end
uiman.pick=function(items) eq(#items,6);calls=calls+1;return items[5],5 end
store.apply=function() error("skip submitted writes") end
local done,_,proceed=review.write({review=d});assert(done and not proceed);eq(calls,1);eq(#wit.scope(d),2)
uiman.pick=function(items) calls=calls+1;return items[6],6 end
review.write({review=d});eq(#wit.scope(d),2)
calls=0
uiman.pick=function(items) calls=calls+1;local n=calls==1 and 3 or 1;return items[n],n end
store.apply=function(changes) for _, ch in ipairs(changes) do submitted[#submitted+1]=ch.book end;return 72 end
assert(review.write({review=d}));eq(calls,2);eq(#submitted,1);eq(submitted[1],2);assert(not wit.available(d,1))
-- Write all authorizes every stale book, once; clear all removes every stale book, without writing.
local function stale_pair()
  local r=wit.new()
  wit.begin(r,{1,2},{title=true})
  wit.manual(r,1,"title","First");wit.manual(r,2,"title","Second")
  sql.run(index,"UPDATE books SET title=title||'!' WHERE id IN (1,2)")
  return r
end
local all=stale_pair();calls=0
uiman.pick=function(items) calls=calls+1;return items[2],2 end
submitted={};assert(review.write({review=all}));eq(calls,1);eq(#submitted,2)
local clear=stale_pair();calls=0
uiman.pick=function(items) calls=calls+1;return items[4],4 end
store.apply=function() error("cleared books submitted") end
assert(review.write({review=clear}));eq(calls,1);eq(#wit.scope(clear),0)
-- Write all covers the live values at the picker, including the other books.
local changed=stale_pair()
uiman.pick=function(items) return items[2],2 end
uiman.input=function()
  sql.run(index,"UPDATE books SET title='Changed again' WHERE id=2")
  return "y"
end
store.apply=function() error("changed book submitted") end
done,err=review.write({review=changed})
assert(not done and err:find("confirmation"));eq(#wit.scope(changed),2)
uiman.input=function() return "y" end
store.apply=function(changes) eq(#changes,2);return 73 end
assert(review.write({review=changed}))
-- A clear chosen for the first book must not remove its replacement membership.
local replaced=stale_pair();calls=0
uiman.pick=function(items) calls=calls+1;local n=calls==1 and 3 or 1;return items[n],n end
store.apply=function(changes)
  eq(#changes,1);eq(changes[1].book,2)
  wit.clear_books(replaced,{1});wit.begin(replaced,{1},{title=true})
  wit.manual(replaced,1,"title","Replacement decision")
  return 74
end
assert(review.write({review=replaced}))
eq(wit.accepted(1,"title",replaced).value,"Replacement decision")
uiman.input,uiman.pick=input,pick
sql.run(index,"UPDATE books SET title=? WHERE id=1",title)
sql.run(index,"UPDATE books SET title=? WHERE id=2",title2)
index:close();db:close()
-- Generation settings remain detached, and discarding a suspended destination cannot resurrect it.
local propose=require "lulib._propose"
local original=propose.once
local entered, discarded = false, false
local delayed = wit.new("Suspended generation")
propose.once=function(book,w,r)
  entered = true
  while not discarded do taskman.sleep(1) end
  wit.set(book,{{field="title",value="Delayed",source="test"}},r,w.only)
end
taskman.spawn(function() while not entered do taskman.sleep(1) end;wit.discard(delayed);discarded=true end)
propose.propose(1,{only={title=true}},delayed)
assert(not wit.exists(delayed))
propose.once=original
local net=require "net"
local spawn=taskman.spawn
taskman.spawn=function(fn) local id=spawn(fn);taskman.cancel(id);return id end
local ok,why=pcall(net.enrich_many,{2},{services={crossref=true}})
taskman.spawn=spawn
assert(not ok and tostring(why):find("ended without completing",1,true))
print("independent reviews: all passed")
LUA
"$bin" --clean -L "$t/lib" run "$t/reviews.lua"

# History and review-local decisions survive reopening.
cat > "$t/reopen.lua" <<'LUA'
local wit=require "wit"
local a
for _,r in ipairs(wit.reviews()) do assert(r.name~="B");if r.name=="A" then a=r.id end end
assert(a and wit.accepted(1,"title",a).value=="Alpha")
assert(#wit.history(2,"publisher")==3)
print("independent reviews: reopened history preserved")
LUA
"$bin" --clean -L "$t/lib" run "$t/reopen.lua"
# Legacy acceptance is assigned to its own review.
sqlite3 "$t/legacy.db" <<'SQL'
CREATE TABLE reviews(id INTEGER PRIMARY KEY,name TEXT,opened INTEGER NOT NULL DEFAULT 0);
INSERT INTO reviews VALUES(1,'old A',1),(2,'old B',2);
CREATE TABLE wits(id INTEGER PRIMARY KEY,review INTEGER NOT NULL DEFAULT 1,book INTEGER NOT NULL,field TEXT NOT NULL,
 value TEXT,source TEXT NOT NULL,alt INTEGER NOT NULL,score REAL,agree TEXT,disagree TEXT,file INTEGER,start INTEGER,stop INTEGER,ts INTEGER,
 hidden INTEGER NOT NULL DEFAULT 0,decision TEXT,edited TEXT,op TEXT,UNIQUE(review,book,field,alt));
INSERT INTO wits(id,review,book,field,value,source,alt,score,decision) VALUES(1,1,1,'title','Old A','test',1,1,'accept');
INSERT INTO wits(id,review,book,field,value,source,alt,score,decision,edited) VALUES(2,2,1,'title','Old B','test',1,1,'accept','Edited B');
SQL
cat > "$t/legacy.lua" <<'LUA'
local wit,store=require "wit",require "store"
local w=wit.accepted(1,"title",2)
assert(w.id==2 and w.edited=="Edited B")
assert(#wit.get(1,{review=1})[1].alts==2)
local destination=wit.new("Borrow legacy edit")
wit.accept(w.id,nil,destination)
assert(wit.accepted(1,"title",destination).value=="Edited B")
store.apply=function(changes) assert(changes[1].value=="Edited B");return 91 end
assert(wit.write(2)==91)
assert(wit.accepted(1,"title",2)==nil)
assert(wit.accepted(1,"title",1).value=="Old A")
print("independent reviews: legacy choices migrated")
LUA
"$bin" --clean -L "$t/lib" -o "path.witdb=$t/legacy.db" run "$t/legacy.lua"
