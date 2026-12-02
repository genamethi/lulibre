#!/usr/bin/env python3
"""Restart/concurrent-process service limits, with canned requests and private caches."""
from datetime import datetime, timezone
from email.utils import format_datetime
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest

BIN = str(Path(sys.argv.pop(1)).resolve())
SCRIPT = r'''
local service, uv = require "net.service", require "luv"
local json = require "dkjson"
local function clock() local s, u = uv.gettimeofday(); return s + u / 1e6 end
local function log(event, key)
  local f = assert(io.open(os.getenv("LIMIT_LOG"), "a"))
  f:write(json.encode {event=event, key=key, id=os.getenv("LIMIT_ID"), time=clock()}, "\n")
  f:close()
end
utils.exec = function() error("external processes forbidden") end
require("curl").req = function() error("network forbidden") end
local name = os.getenv("SERVICE") or "fixture"
local mode = os.getenv("MODE") or "ok"
service.define(name, { ident="test", pace=tonumber(os.getenv("PACE")) or 0,
  hold=tonumber(os.getenv("HOLD_MIN")) or 0.2, rate_group=os.getenv("RATE_GROUP"),
  request=function(keys)
    log("start", keys[1])
    while os.getenv("WAIT_FILE") and not uv.fs_stat(os.getenv("WAIT_FILE")) do taskman.sleep(5) end
    taskman.sleep(tonumber(os.getenv("DELAY_MS")) or 0)
    log("end", keys[1])
    if mode == "throw" then error("fixture request exception") end
    if mode == "hold" then return nil, "fixture pause", os.getenv("RETRY_AFTER") or true end
    if mode == "fail" then return nil, "fixture failure" end
    if mode == "invalid" then return "invalid map" end
    local got = {}
    for _, key in ipairs(keys) do
      if mode == "missing" then got[key] = false
      elseif mode == "empty" then got[key] = ""
      else got[key] = "answer:" .. key end
    end
    return got
  end })
local key = os.getenv("KEY") or "one"
local answer, extra = service.ask(name, key)
print(json.encode {answer=answer, extra=extra})
'''


class Limits(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="lulibre-limits-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.cache = self.root / "cache/net.db"
        self.log = self.root / "requests.jsonl"
        self.script = self.root / "request.lua"
        self.script.write_text(SCRIPT)
        self.env = os.environ | {"XDG_CONFIG_HOME": str(self.root / "config"),
            "XDG_DATA_HOME": str(self.root / "data"), "XDG_STATE_HOME": str(self.root / "state"),
            "LULIBRE_LOG": str(self.root / "app.log"), "LIMIT_LOG": str(self.log)}

    def command(self, cache=None, script=None):
        return [BIN, "--clean", "-L", str(self.root / "absent-library"), "-o",
                "path.netdb=" + str(cache or self.cache), "run", str(script or self.script)]

    def run_request(self, **env):
        return subprocess.run(self.command(), env=self.env | env, cwd=self.root,
                              capture_output=True, text=True, timeout=5)

    def start(self, **env):
        p = subprocess.Popen(self.command(), env=self.env | env, cwd=self.root,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.addCleanup(self.stop, p)
        return p

    @staticmethod
    def stop(p):
        if p.poll() is None:
            p.kill()
        p.communicate(timeout=3)

    def finish(self, p):
        out, err = p.communicate(timeout=5)
        self.assertEqual(p.returncode, 0, err)
        return json.loads(out.strip().splitlines()[-1])

    def events(self):
        if not self.log.exists():
            return []
        events = []
        for line in self.log.read_text().splitlines():
            try:
                events.append(json.loads(line))
            except json.JSONDecodeError:
                pass  # another process may still be appending this line
        return events

    def wait_started(self, id):
        end = time.monotonic() + 3
        while time.monotonic() < end:
            if any(e.get("id") == id and e["event"] == "start" for e in self.events()):
                return
            time.sleep(0.01)
        self.fail("request did not start: " + id)

    def result(self, response):
        self.assertEqual(response.returncode, 0, response.stderr)
        return json.loads(response.stdout.strip().splitlines()[-1])

    def test_hold_survives_restart_and_is_not_cached_as_missing(self):
        self.result(self.run_request(MODE="hold", RETRY_AFTER="2"))
        result = self.result(self.run_request(KEY="two"))
        self.assertIsNone(result.get("answer"))
        self.assertIn("pause", result["extra"])
        self.assertEqual(len(self.events()), 2)
        with sqlite3.connect(self.cache) as db:
            self.assertEqual(db.execute("select count(*) from answers").fetchone()[0], 0)
            self.assertGreater(db.execute("select held_until from service_limits").fetchone()[0], time.time())

    def test_group_hold_applies_to_other_lookup_paths_and_cached_answers_remain_usable(self):
        self.result(self.run_request(MODE="missing", KEY="cached", SERVICE="first", RATE_GROUP="shared"))
        self.result(self.run_request(MODE="hold", SERVICE="first", RATE_GROUP="shared", RETRY_AFTER="2"))
        result = self.result(self.run_request(SERVICE="second", RATE_GROUP="shared"))
        self.assertIn("pause", result["extra"])
        result = self.result(self.run_request(SERVICE="first", RATE_GROUP="shared", KEY="cached"))
        self.assertIs(result["answer"], False)
        self.assertFalse(result["extra"])
        self.assertEqual(len(self.events()), 4)

    def test_expired_hold_allows_a_new_explicit_request(self):
        self.result(self.run_request(MODE="hold", HOLD_MIN="0.15"))
        time.sleep(0.2)
        result = self.result(self.run_request(KEY="two"))
        self.assertEqual(result["answer"], "answer:two")
        self.assertEqual(len(self.events()), 4)

    def test_http_date_retry_after_and_native_parser(self):
        date = format_datetime(datetime(2035, 1, 1, tzinfo=timezone.utc), usegmt=True)
        self.result(self.run_request(MODE="hold", RETRY_AFTER=date))
        with sqlite3.connect(self.cache) as db:
            until = db.execute("select held_until from service_limits").fetchone()[0]
        self.assertGreaterEqual(until, datetime(2035, 1, 1, tzinfo=timezone.utc).timestamp())
        self.assertIn("pause", self.result(self.run_request(KEY="two"))["extra"])
        self.assertEqual(len(self.events()), 2)
        script = self.root / "dates.lua"
        script.write_text('local c=require "curl"; assert(c.getdate("Sun, 06 Nov 1994 08:49:37 GMT")==784111777); assert(c.getdate("bad date")==nil)')
        r = subprocess.run(self.command(script=script), env=self.env, cwd=self.root, capture_output=True, text=True, timeout=3)
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_pace_survives_restart_with_fractional_seconds(self):
        self.result(self.run_request(PACE="0.3", LIMIT_ID="a"))
        self.result(self.run_request(PACE="0.3", KEY="two", LIMIT_ID="b"))
        a, b = self.events()[1:3]
        self.assertGreaterEqual(b["time"] - a["time"], 0.28)

    def test_slow_response_cooldown_survives_restart(self):
        self.result(self.run_request(DELAY_MS="250", LIMIT_ID="a"))
        self.result(self.run_request(KEY="two", LIMIT_ID="b"))
        a, b = self.events()[1:3]
        self.assertGreaterEqual(b["time"] - a["time"], 0.23)

    def test_processes_share_one_inflight_request_per_group(self):
        a = self.start(DELAY_MS="300", LIMIT_ID="a", SERVICE="first", RATE_GROUP="same")
        self.wait_started("a")
        b = self.start(KEY="two", LIMIT_ID="b", SERVICE="second", RATE_GROUP="same")
        self.finish(a); self.finish(b)
        self.assertEqual([(e["id"], e["event"]) for e in self.events()],
                         [("a", "start"), ("a", "end"), ("b", "start"), ("b", "end")])

    def test_simultaneous_first_open_of_a_fresh_cache(self):
        a = self.start(DELAY_MS="100", LIMIT_ID="a")
        b = self.start(KEY="two", DELAY_MS="100", LIMIT_ID="b")
        self.finish(a); self.finish(b)
        self.assertEqual([e["event"] for e in self.events()], ["start", "end", "start", "end"])

    def test_first_open_waits_for_readers_before_enabling_wal(self):
        self.cache.parent.mkdir()
        with sqlite3.connect(self.cache) as db:
            db.execute("CREATE TABLE preexisting (id INTEGER)")
            db.execute("BEGIN")
            db.execute("SELECT * FROM sqlite_schema").fetchall()
            a = self.start(LIMIT_ID="a")
            b = self.start(KEY="two", LIMIT_ID="b")
            # In rollback mode a reader can prevent the journal-mode change.
            # Before releasing it, neither process should fail or start a request.
            time.sleep(0.15)
            self.assertEqual(self.events(), [])
            self.assertIsNone(a.poll())
            self.assertIsNone(b.poll())
        self.assertEqual(self.finish(a)["answer"], "answer:one")
        self.assertEqual(self.finish(b)["answer"], "answer:two")
        self.assertEqual([e["event"] for e in self.events()], ["start", "end", "start", "end"])
        with sqlite3.connect(self.cache) as db:
            self.assertEqual(db.execute("PRAGMA journal_mode").fetchone()[0], "wal")

    def test_different_groups_can_run_and_write_cache_independently(self):
        a = self.start(DELAY_MS="400", LIMIT_ID="a", RATE_GROUP="first")
        self.wait_started("a")
        b = self.start(KEY="two", LIMIT_ID="b", RATE_GROUP="second")
        self.finish(b)
        self.assertIsNone(a.poll())
        self.finish(a)

    def test_cache_is_rechecked_after_waiting_for_another_process(self):
        a = self.start(DELAY_MS="250", LIMIT_ID="a")
        self.wait_started("a")
        b = self.start(LIMIT_ID="b")
        self.finish(a)
        result = self.finish(b)
        self.assertEqual(result["answer"], "answer:one")
        self.assertFalse(result["extra"])
        self.assertEqual(len(self.events()), 2)

    def test_killed_process_releases_slot_without_expiring_a_live_lease(self):
        a = self.start(DELAY_MS="60000", LIMIT_ID="a", PACE="0.1")
        self.wait_started("a")
        a.kill(); a.communicate(timeout=3)
        result = self.result(self.run_request(KEY="two", LIMIT_ID="b"))
        self.assertEqual(result["answer"], "answer:two")

    def test_cancelling_a_worker_waiting_for_a_slot_releases_its_connection(self):
        barrier = self.root / "release"
        a = self.start(LIMIT_ID="a", WAIT_FILE=str(barrier))
        self.wait_started("a")
        script = self.root / "cancel-waiting.lua"
        script.write_text(r'''
local s=require "net.service"
local asked=false
s.define("fixture", {pace=0,request=function() asked=true; error("a waiting worker sent a request") end})
taskman.spawn(function()
  taskman.sleep(50)
  local worker=0
  for _, t in ipairs(taskman.tasks()) do worker=math.max(worker,t.id) end
  assert(taskman.cancel(worker))
end)
local value,why=s.ask("fixture","waiting")
assert(value==nil and why and not asked)
''')
        result = subprocess.run(self.command(script=script), env=self.env, cwd=self.root,
                                capture_output=True, text=True, timeout=3)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([e["event"] for e in self.events()], ["start"])
        barrier.write_text("release")
        self.finish(a)
        self.assertEqual(self.result(self.run_request(KEY="retry"))["answer"], "answer:retry")

    def test_failure_and_invalid_answers_are_not_negative_cache_entries(self):
        for mode in ("fail", "throw", "invalid", "empty"):
            with self.subTest(mode=mode):
                result = self.result(self.run_request(MODE=mode, KEY=mode))
                self.assertIsNone(result.get("answer"))
                self.assertTrue(result.get("extra"))
        with sqlite3.connect(self.cache) as db:
            self.assertEqual(db.execute("select count(*) from answers").fetchone()[0], 0)

    def test_missing_record_is_cached(self):
        result = self.result(self.run_request(MODE="missing"))
        self.assertIs(result["answer"], False)
        result = self.result(self.run_request())
        self.assertIs(result["answer"], False)
        self.assertFalse(result["extra"])
        self.assertEqual(len(self.events()), 2)

    def test_unreadable_limits_fail_closed_without_requesting(self):
        self.cache.parent.mkdir()
        self.cache.write_text("not a SQLite database")
        result = self.run_request()
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.events())

    def test_lock_setup_failure_settles_waiters(self):
        self.cache.parent.mkdir()
        Path(str(self.cache) + ".requests").write_text("not a directory")
        result = self.run_request()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("service", result.stdout + result.stderr)
        self.assertFalse(self.events())

    def test_cancellation_before_worker_start_does_not_strand_callers(self):
        script = self.root / "cancel.lua"
        script.write_text(r'''
local s=require "net.service"
local count, done, value, why = 0, false
s.define("cancel", {pace=0, request=function(keys) count=count+1; return {[keys[1]]="ok"} end})
taskman.spawn(function() value,why=s.ask("cancel","one"); done=true end)
taskman.spawn(function()
  local worker=0
  for _, t in ipairs(taskman.tasks()) do worker=math.max(worker,t.id) end
  assert(taskman.cancel(worker))
end)
local end_at=require("luv").hrtime()+1e9
while not done and require("luv").hrtime()<end_at do taskman.sleep(20) end
assert(done and value==nil and why and count==0, "cancelled worker stranded its caller")
assert(s.ask("cancel","two")=="ok" and count==1)
''')
        result = subprocess.run(self.command(script=script), env=self.env, cwd=self.root,
                                capture_output=True, text=True, timeout=3)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_worker_cancellation_releases_its_slot_and_settles_all_queued_keys(self):
        script = self.root / "cancel-active.lua"
        script.write_text(r'''
local s=require "net.service"
local count, started, callbacks, errors = 0, false, 0, 0
s.define("cancel", {pace=0.01, request=function(keys)
  count=count+1
  if count==1 then started=true; taskman.sleep(60000) end
  return {[keys[1]]="ok"}
end})
taskman.spawn(function()
  while not started do taskman.sleep(5) end
  local worker=0
  for _, t in ipairs(taskman.tasks()) do worker=math.max(worker,t.id) end
  assert(taskman.cancel(worker))
end)
s.ask_all("cancel", {"one","two"}, function(key,answer,why)
  callbacks=callbacks+1; if answer==nil and why then errors=errors+1 end
end)
assert(callbacks==2 and errors==2, "cancelled worker stranded queued keys")
assert(s.kept("cancel","one")==nil and s.ask("cancel","retry")=="ok" and count==2)
''')
        result = subprocess.run(self.command(script=script), env=self.env, cwd=self.root,
                                capture_output=True, text=True, timeout=3)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_reasking_a_failed_key_cannot_replace_an_older_callers_result(self):
        script = self.root / "waiters.lua"
        script.write_text(r'''
local s=require "net.service"
local count, done = 0, 0
s.define("race", {pace=0, request=function(keys)
  count=count+1
  if count==1 then return nil,"first failure" end
  return {[keys[1]]="second answer"}
end})
taskman.spawn(function()
  local a,e=s.ask("race","one"); assert(a==nil and e=="first failure")
  assert(s.ask("race","one")=="second answer"); done=done+1
end)
taskman.spawn(function()
  local a,e=s.ask("race","one"); assert(a==nil and e=="first failure"); done=done+1
end)
local until_at=require("luv").hrtime()+1e9
while done<2 and require("luv").hrtime()<until_at do taskman.sleep(10) end
assert(done==2 and count==2, "a newer request replaced a waiting failure")
''')
        result = subprocess.run(self.command(script=script), env=self.env, cwd=self.root,
                                capture_output=True, text=True, timeout=3)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_symlink_cache_paths_use_the_same_request_slot(self):
        a = self.start(DELAY_MS="200", LIMIT_ID="a")
        self.wait_started("a")
        alias = self.root / "cache-alias.db"
        alias.symlink_to(self.cache)
        b = subprocess.Popen(self.command(cache=alias), env=self.env | {"KEY":"two", "LIMIT_ID":"b"},
                             cwd=self.root, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.addCleanup(self.stop, b)
        self.finish(a); self.finish(b)
        self.assertEqual([e["event"] for e in self.events()], ["start", "end", "start", "end"])

    def test_memory_cache_uses_no_disk_request_locks(self):
        result = subprocess.run(self.command(cache=":memory:"), env=self.env, cwd=self.root,
                                capture_output=True, text=True, timeout=3)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(list(self.root.glob("*.requests")))

    def test_crossref_lookup_paths_share_limits(self):
        script = self.root / "groups.lua"
        script.write_text('local n=require "net"; assert(n.services["crossref-title"].how.rate_group=="crossref")')
        result = subprocess.run(self.command(script=script), env=self.env, cwd=self.root,
                                capture_output=True, text=True, timeout=3)
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
