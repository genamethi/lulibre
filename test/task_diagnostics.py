"""Owner-published task metadata on private libraries; no network or real index.

Checks runnable versus running/waiting, names/arguments, parentage, deadlines,
wake/cancel, detached snapshots, bounded terminal outcomes, and error summaries.
"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
BIN = str(Path(sys.argv.pop(1)).resolve())

SCRIPT = r'''
local function find(id,history)
  for _,t in ipairs(taskman.tasks(history)) do if t.id==id then return t end end
end
local parent=taskman.self()
local nested=coroutine.wrap(function()
  assert(taskman.name())
  return taskman.spawn_named('nested child',function() end)
end)()
assert(find(nested).parent==parent)
local cleanup_child
local closing=taskman.spawn_named('closing task',function()
  local guard <close> = setmetatable({}, {__close=function()
    assert(taskman.name()=='closing task')
    cleanup_child=taskman.spawn(function() end)
  end})
end)
taskman.sleep(10)
assert(find(cleanup_child,true).parent==closing)
assert(find(parent).state=='running')
local value
local a=taskman.spawn_named('diagnostic worker',function(x,y)
  assert(taskman.name()=='diagnostic worker')
  value=x+y
  taskman.sleep(60000,'fixture gate')
end,12,30)
local queued=find(a)
assert(queued.state=='runnable' and queued.name=='diagnostic worker' and queued.parent==parent)
queued.name='detached mutation'
assert(find(a).name=='diagnostic worker')
taskman.sleep(10)
local waiting=find(a)
assert(value==42 and waiting.state=='waiting' and waiting.reason=='fixture gate')
assert(waiting.deadline_ms>waiting.changed_ms and waiting.created_ms<=waiting.changed_ms)
assert(taskman.wake(a))
assert(find(a).state=='runnable' and find(a).reason=='' and find(a).deadline_ms==0)
taskman.sleep(10)
assert(not find(a))
local done=find(a,true)
assert(done.state=='completed' and done.finished_ms>=done.created_ms and done.age_ms>=0)
local b=taskman.spawn(function() taskman.name('renamed task');taskman.sleep(nil,'explicit test wake') end)
taskman.sleep(10)
assert(find(b).name=='renamed task' and find(b).deadline_ms==0)
assert(taskman.cancel(b))
taskman.sleep(10)
assert(not find(b) and find(b,true).state=='cancelled')
for i=1,140 do taskman.spawn(function() end) end
taskman.sleep(10)
local finished=0
for _,t in ipairs(taskman.tasks(true)) do if t.finished_ms>0 then finished=finished+1 end end
assert(finished==128 and not find(a,true))
assert(not pcall(taskman.spawn_named,'',function() end))
assert(not pcall(taskman.spawn_named,'bad',42))
print('task diagnostics passed')
'''


class Diagnostics(unittest.TestCase):
    def run_script(self, script, code=0):
        with tempfile.TemporaryDirectory(prefix='lulibre-taskdiag-') as tmp:
            root=Path(tmp)
            subprocess.run(['sh',str(ROOT/'test/mklib.sh'),str(root/'lib')],check=True,capture_output=True)
            (root/'test.lua').write_text(script)
            env=os.environ | {'XDG_CONFIG_HOME':str(root/'config'),'XDG_DATA_HOME':str(root/'data'),
                'XDG_STATE_HOME':str(root/'state'),'LULIBRE_LOG':str(root/'log')}
            result=subprocess.run([BIN,'--clean','-L',str(root/'lib'),'run',str(root/'test.lua')],
                env=env,capture_output=True,text=True,timeout=20)
            self.assertEqual(result.returncode,code,result.stdout+result.stderr)
            return result.stdout,(root/'log').read_text() if (root/'log').exists() else ''

    def test_states_parentage_deadlines_and_history(self):
        out,log=self.run_script(SCRIPT)
        self.assertIn('task diagnostics passed',out)
        self.assertIn('(diagnostic worker): started',log)
        self.assertIn('(diagnostic worker): completed',log)
        self.assertIn('(renamed task): cancelled',log)

    def test_failure_history_is_bounded_and_distinct_from_cancellation(self):
        out,_=self.run_script(r'''
local id=taskman.spawn_named('failed fixture',function() error('fixture failure\nprivate detail',0) end)
taskman.sleep(10)
for _,t in ipairs(taskman.tasks(true)) do if t.id==id then
  assert(t.state=='failed' and t.error=='fixture failure' and t.finished_ms>0)
  print('failure history passed')
end end
''',1)
        self.assertIn('failure history passed',out)


if __name__=='__main__': unittest.main()
