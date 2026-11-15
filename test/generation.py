#!/usr/bin/env python3
"""Local-first operations, independent review loading and late witnesses, with private fixtures."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

BIN = str(Path(sys.argv.pop(1)).resolve())
ROOT = Path(__file__).resolve().parents[1]
SCRIPT = r'''
local generation, propose, wit = require "lulib._generation", require "lulib._propose", require "wit"
local net, service, uv = require "net", require "net.service", require "luv"
utils.exec = function() error("external processes forbidden") end
require("curl").req = function() error("network forbidden") end
local function wait(fn)
  local until_at = uv.hrtime() + 3e9
  while not fn() do assert(uv.hrtime() < until_at, "fixture wait timed out"); taskman.sleep(5) end
end
local release, scans, remote, local_calls = false, 0, {}, {}
service.define("fixture-local", {ident="test",pace=0,batch=100,covers="fixture-remote",
 request=function(keys)
  scans=scans+1
  while not release do taskman.sleep(5) end
  return {["1"]="offline"}
 end})
service.define("fixture-remote", {ident="test",pace=0,batch=20,
 request=function(keys)
  local out={}
  for _, key in ipairs(keys) do remote[tonumber(key)]=true; out[key]="remote" end
  return out
 end})
net.keys=function(book)
 return {{service="fixture-local",key=tostring(book),ident="test"},{service="fixture-remote",key=tostring(book),ident="test"}}
end
propose.propose=function(book,w,review)
  local_calls[#local_calls+1]={book=book,append=w.append,review=review,setting=w.min}
  local candidate={field="title",value=(w.append and "Later " or "Local ")..book,source=w.append and "later" or "local",score=1}
  if w.append then wit.extend(book,{candidate},review) else wit.set(book,{candidate},review) end
  taskman.yield()
  return 1
end
setman.set("propose_batch",2)
local a=wit.new("run A")
local settings={min=0.4,online=true,only={title=true},decided={[3]={title={no=true}}}}
local run=generation.new({1,2,3,4,5,6,7},settings,a)
assert(run.settings.decided[3].title.no)
settings.min=0.9
assert(run.settings.min==0.4)
generation.start(run)
wait(function() return run.prepared==7 and scans==1 end)
assert(run.size==2 and #run.ids==7)
assert(not next(remote),"network ran before dataset scan completed")
local aid=wit.get(1,{review=a})[1].proposed.id
wit.accept(aid)
local b=wit.new("other review")
release=true
wait(function() return run.sources_done and remote[2] end)
wait(function() return #wit.get(1,{review=a})[1].alts==2 end)
assert(scans==1)
assert(not remote[1],"covered identifier was fetched online")
wait(function() return remote[7] end) -- request admission is independent of review loading
assert(#wit.get(5,{review=a})>0,"local preparation was blocked by review loading")
local field=wit.get(1,{review=a})[1]
assert(field.proposed.id==aid and field.alts[1].id==aid)
assert(field.accepted.id==aid)
assert(field.alts[2].value=="Later 1")
assert(#wit.get(1,{review=b})==0,"results were redirected to the displayed review")
setman.set("propose_batch",5)
assert(run.size==2,"captured proposal group size changed")
assert(scans==1,"dataset was scanned again")
local status=generation.status(a)
assert(status.total==7 and status.prepared==7)
status.books[1].local_ready=false
assert(run.books[1].local_ready,"status exposed mutable operation state")
-- A later pass keeps ids/ranks and the baseline from before a live-value change.
setman.set("clear_on_stale_field",false)
local old=wit.get(1,{review=a})[1]
local original=wit.now
wit.now=function(book,field) if book==1 and field=="title" then return "changed live" end return original(book,field) end
wit.extend(1,{{field="title",value="Third",source="third",score=1}},a)
local after=wit.get(1,{review=a})[1]
assert(after.stale and after.alts[1].id==aid and #after.alts==3)
assert(after.accepted.id==aid)
wit.now=original
-- Cancelled operations stop their own producers; a replacement captures new choices.
generation.cancel(a)
local next_run=generation.new({1,2},{min=0.7,online=false},a)
generation.start(next_run)
wait(function() return next_run.local_done and next_run.sources_done end)
assert(next_run.settings.min==0.7 and #next_run.ids==2)
generation.cancel(a)
print("local-first operation passed")
'''

FAILURES = r'''
local generation, propose, wit = require "lulib._generation", require "lulib._propose", require "wit"
local net, service, uv = require "net", require "net.service", require "luv"
utils.exec = function() error("external processes forbidden") end
require("curl").req = function() error("network forbidden") end
local function wait(fn)
  local until_at = uv.hrtime() + 3e9
  while not fn() do assert(uv.hrtime() < until_at, "fixture wait timed out"); taskman.sleep(5) end
end
setman.set("propose_batch",2)
net.keys=function() return {} end
local review=wit.new("cancel before readiness")
local untouched=generation.new({1},{online=false},review)
generation.cancel(review); generation.start(untouched)
assert(not untouched.started_tasks and untouched.prepared==0)
local entered=false
propose.propose=function() entered=true; taskman.sleep() end
local blocked=generation.new({1},{online=false},review)
generation.start(blocked); wait(function() return entered end)
generation.cancel(review)
local original_now=wit.now
wit.now=function(book,field) if field=="publisher" then return "" end return original_now(book,field) end
propose.propose=function(book,w,destination)
  if book==1 then error("fixture local failure") end
  wit.set(book,{{field="publisher",value="automatic",source="local",score=1}},destination)
  -- A human decision made while generation yields must win over auto-accept.
  wit.manual(destination,book,"publisher","human choice")
  taskman.yield()
end
local replacement=generation.new({1,2},{online=false},review,{accept=0.5})
generation.start(replacement)
wait(function() return replacement.local_done and replacement.sources_done end)
assert(replacement.books[1].local_error:find("fixture local failure",1,true))
assert(replacement.books[2].local_ready)
assert(wit.accepted(2,"publisher").value=="human choice")
assert(generation.summary(review):find("1 failed",1,true))
wit.now=original_now
-- Cached misses and failed requests settle differently and never refresh values.
service.define("fixture-missing",{ident="test",pace=0,request=function(keys)
  local out={}; for _,key in ipairs(keys) do out[key]=false end; return out
end})
service.define("fixture-failed",{ident="test",pace=0,request=function() return nil,"fixture source failure" end})
assert(service.ask("fixture-missing","cached")==false)
net.keys=function() return {{service="fixture-missing",key="cached"},{service="fixture-failed",key="broken"}} end
propose.propose=function() end
local outcomes=generation.new({1},{online=true},review)
generation.start(outcomes)
wait(function() return outcomes.books[1].sources["fixture-failed:broken"]=="failed" end)
assert(outcomes.books[1].sources["fixture-missing:cached"]=="missing")
assert(outcomes.books[1].source_errors["fixture-failed:broken"]=="fixture source failure")
assert(generation.summary(review):find("1 source lookup failed",1,true))
-- Repeated witnesses reuse one candidate, and unhidden choices stay visible.
wit.extend(1,{{field="publisher",value="duplicate",source="fixture",hidden=true},
  {field="publisher",value="duplicate",source="fixture",hidden=false},
  {field="publisher",value="duplicate",source="fixture",hidden=true}},review)
local duplicate=wit.get(1,{review=review})[1]
assert(#duplicate.alts==1 and duplicate.alts[1].hidden==0)
local duplicate_id=duplicate.alts[1].id
wit.extend(1,{{field="publisher",value="duplicate",source="fixture",hidden=0}},review)
assert(wit.get(1,{review=review})[1].alts[1].id==duplicate_id)
generation.cancel(review)
print("local-first operation passed")
'''


SELECTIONS = r'''
local generation, propose, wit = require "lulib._generation", require "lulib._propose", require "wit"
local net, uv = require "net", require "luv"
require("curl").req = function() error("network forbidden") end
local old = wit.new("Earlier choices")
wit.set(1, {{field="publisher",value="Earlier publisher",source="crossref",score=0.7}}, old)
local accepted = wit.get(1,{review=old})[1].proposed.id
wit.accept(accepted)
wit.discard(old)
net.keys = function() return {} end
propose.propose = function(book, settings, review)
  assert(settings.services.arxiv and settings.services.zbmath)
  assert(not settings.services.crossref and not settings.online)
  wit.set(book, {
    {field="publisher",value="New publisher",source="zbmath",score=0.96},
    {field="series",value="Below threshold",source="zbmath",score=0.94},
    {field="identifier:doi",value="10.1000/fixture",source="arxiv",score=0.96},
  }, review)
end
local function finish(run)
  generation.start(run)
  local deadline=uv.hrtime()+3e9
  while not run.local_done or not run.sources_done do
    assert(uv.hrtime()<deadline)
    taskman.sleep(5)
  end
end
local review=wit.new("Selected sources")
local settings={online=false,services={arxiv=true,zbmath=true},min=0.6,over=0.95}
finish(generation.new({1},settings,review,{accept=0}))
assert(not wit.accepted(1,"publisher"))
assert(wit.history(1,"publisher")[1].value=="Earlier publisher")
assert(not wit.accepted(1,"series"))
assert(not wit.accepted(1,"identifier:doi"))
finish(generation.new({1},settings,review,{accept=0.95}))
assert(wit.accepted(1,"publisher").value=="New publisher")
assert(not wit.accepted(1,"series"))
assert(wit.accepted(1,"identifier:doi").score==0.96)
local context=wit.context(review)
assert(context.services.arxiv and context.services.zbmath and not context.services.crossref)
print("local-first operation passed")
'''


class Generation(unittest.TestCase):
    def test_operation_scope_groups_sources_and_choices(self):
        self.run_fixture(SCRIPT)

    def test_cancellation_failures_cached_misses_and_manual_decisions(self):
        self.run_fixture(FAILURES)

    def test_source_selection_and_review_local_accept_threshold(self):
        self.run_fixture(SELECTIONS)

    def run_fixture(self, contents):
        with tempfile.TemporaryDirectory(prefix='lulibre-generation-') as tmp:
            root = Path(tmp)
            subprocess.run(['sh', str(ROOT/'test/mklib.sh'), str(root/'lib')], check=True, capture_output=True)
            script = root/'generation.lua'
            script.write_text(contents)
            env = os.environ | {'XDG_CONFIG_HOME':str(root/'config'), 'XDG_DATA_HOME':str(root/'data'),
                'XDG_STATE_HOME':str(root/'state'), 'LULIBRE_LOG':str(root/'app.log')}
            result = subprocess.run([BIN,'--clean','-L',str(root/'lib'),'run',str(script)],
                                    env=env,cwd=root,capture_output=True,text=True,timeout=12)
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)
            self.assertIn('local-first operation passed',result.stdout)


if __name__=='__main__': unittest.main()
