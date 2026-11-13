#!/bin/sh
# Shared review choices, immutable candidates, stale baselines and delayed writes.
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
local function proposal(review, value)
  wit.set(1, { { field="title",value=value,source="test",score=1 } },review)
  return wit.get(1,{review=review})[1].proposed.id
end
local a=wit.new("A")
local aid=proposal(a,"Alpha")
local b=wit.new("B")
local bid=proposal(b,"Beta")
wit.accept(aid)
eq(wit.accepted(1,"title").value,"Alpha")
local f=wit.get(1,{review=b})[1]
eq(f.proposed.value,"Beta");eq(f.accepted.value,"Alpha");eq(#f.alts,2);assert(f.stale)
wit.accept(bid)
eq(wit.get(1,{review=a})[1].accepted.value,"Beta")
-- Reranking retires contributions, but cannot replace an accepted reference.
local newer=proposal(b,"Gamma")
eq(wit.accepted(1,"title").id,bid)
eq(wit.accepted(1,"title").value,"Beta")
wit.accept(newer,"")
eq(wit.accepted(1,"title").value,"")
assert(wit.accepted(1,"title").id~=newer)
wit.unmark(newer);eq(wit.accepted(1,"title"),nil)
wit.manual(a,1,"title","Hand entry")
eq(wit.get(1,{review=b})[1].accepted.value,"Hand entry")
-- Failed stores leave pending choices intact.
store.apply=function() return nil,"failed" end
local batch,err=wit.write(a);eq(batch,nil);eq(err,"failed")
eq(wit.accepted(1,"title").value,"Hand entry")
-- A newer explicit choice survives completion of an older submitted snapshot.
store.apply=function(changes)
  eq(changes[1].value,"Hand entry")
  wit.accept(newer)
  taskman.sleep(1)
  return 71
end
batch=wit.write(a);eq(batch,71);eq(wit.accepted(1,"title").value,"Gamma")
-- New background suggestions are also retained while a write waits.
store.apply=function()
  proposal(a,"Arrived while writing")
  taskman.sleep(1)
  return 72
end
wit.write(a)
eq(wit.accepted(1,"title"),nil)
eq(wit.get(1,{review=a})[1].proposed.value,"Arrived while writing")
-- Discarding a review doesn't leave dangling accepted references or reuse ids.
wit.accept(newer)
wit.discard(b)
eq(wit.accepted(1,"title").value,"Gamma")
local c=wit.new("C");assert(c>b)
local cid=proposal(c,"Delta")
wit.accept(cid);assert(#wit.changed(a)>0)
wit.drop_changed(a)
eq(wit.accepted(1,"title").id,cid)
eq(#wit.fields(a),0)
-- Direct edits affect only live data, and flag stale contributions.
local db=sql.open(setman.get("path.indexdb"),sqlite.OPEN_READWRITE)
local title=wit.now(1,"title")
sql.run(db,"UPDATE books SET title='Outside edit' WHERE id=1")
eq(wit.now(1,"title"),"Outside edit")
eq(wit.accepted(1,"title").id,cid);assert(#wit.changed(c)>0)
sql.run(db,"UPDATE books SET title=? WHERE id=1",title);db:close()
-- A staged book merging into an existing book retains both contributions.
wit.set(-1,{{field="title",value="Staged",source="staged"}},c)
wit.move(-1,1)
eq(wit.accepted(1,"title").id,cid)
local has_staged=false
for _,alt in ipairs(wit.get(1,{review=c})[1].alts) do if alt.value=="Staged" then has_staged=true end end
assert(has_staged)
-- Preparing this review's values does not change acceptance until submitted.
local snap=wit.prepare_from(c)
eq(wit.accepted(1,"title").id,cid)
store.apply=function(changes) assert(changes[1].value=="Delta");return 75 end
wit.reject(cid)
wit.write(snap)
eq(wit.accepted(1,"title"),nil)
wit.accept(cid)
-- Generation settings are saved by value, and survive changes to the caller.
local settings={min=0.3,only={title=true},decided={[1200]={title={["old value"]=true}}}}
wit.context(c,settings);settings.min=0.8
eq(wit.context(c).min,0.3)
assert(wit.context(c).decided[1200].title["old value"])
proposal(c,"Delta")
-- Declining a write also tells a combined sync action to stop.
local review=require "lulib._review"
local input,apply=uiman.input,store.apply
uiman.input=function() return "n" end
store.apply=function() error("declined write submitted") end
local done,_,proceed=review.write({review=c},false)
assert(done and not proceed)
uiman.input,store.apply=input,apply
-- Switching the displayed review cannot redirect a suspended proposer.
local propose=require "lulib._propose"
local original=propose.once
local observed
propose.once=function(book,w,review)
  taskman.sleep(20)
  observed={review=review,min=w.min,only=w.only}
  wit.set(book,{{field="title",value="Delayed",source="test"}},review,w.only)
  return 1
end
taskman.spawn(function() taskman.sleep(5);wit.open(c) end)
propose.propose(1,{min=0.33,only={title=true}},a)
eq(observed.review,a)
eq(wit.get(1,{review=a})[1].proposed.value,"Delayed")
eq(wit.get(1,{review=c})[1].proposed.value,"Delta")
-- Changed fields rerun with the captured settings, even after live settings change.
wit.accept(cid)
setman.set("propose_min",0.99)
eq(propose.changed(a),1);eq(observed.min,0.33);assert(observed.only.title)
-- Discarding the destination during a wait cannot resurrect that review.
taskman.spawn(function() taskman.sleep(5);wit.discard(a) end)
propose.propose(1,{min=0.33,only={title=true}},a)
assert(not wit.exists(a));eq(wit.accepted(1,"title").id,cid)
propose.once=original
-- A child cancelled before its first slice still settles its parent.
local net = require "net"
local spawn = taskman.spawn
taskman.spawn = function(fn) local id=spawn(fn); taskman.cancel(id); return id end
local ok, why = pcall(net.enrich_many, {2}, { services={crossref=true} })
taskman.spawn = spawn
assert(not ok and tostring(why):find("ended without completing",1,true))
print("shared reviews: all passed")
LUA
"$bin" --clean -L "$t/lib" run "$t/reviews.lua"

# Reopening preserves accepted references and does not resurrect discarded views.
cat > "$t/reopen.lua" <<'LUA'
local wit=require "wit"
assert(wit.accepted(1,"title").value=="Delta")
for _,r in ipairs(wit.reviews()) do assert(r.name~="B") end
print("shared reviews: reopened choices preserved")
LUA
"$bin" --clean -L "$t/lib" run "$t/reopen.lua"
# Legacy review databases retain both alternatives and migrate one shared choice.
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
local w=wit.accepted(1,"title")
assert(w.id==2 and w.edited=="Edited B")
assert(#wit.get(1,{review=1})[1].alts==2)
store.apply=function(changes) assert(changes[1].value=="Edited B");return 91 end
assert(wit.write(2)==91)
assert(wit.accepted(1,"title")==nil)
print("shared reviews: legacy choices migrated")
LUA
"$bin" --clean -L "$t/lib" -o "path.witdb=$t/legacy.db" run "$t/legacy.lua"
