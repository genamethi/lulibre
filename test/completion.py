"""Review completion values on a private two-book calibre library."""
import os
import sqlite3
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
BIN = str(Path(sys.argv.pop(1)).resolve())

SCRIPT = r'''
local completion=require "lulib._completion"
local function has(rows,text)
  for _,row in ipairs(rows) do if row.text==text then return true end end
end
local tags=completion.for_field(1,"tags",{{value="math.number-theory.additive",source="fixture"}})
assert(tags[1].text=="math.number-theory.additive")
local count=0
for _,row in ipairs(tags) do if row.text=="math.number-theory.additive" then count=count+1 end end
assert(count==1)
local items=completion.for_field(1,"tags",{{value="alpha, beta",source="fixture"}})
assert(items[1].text=="alpha" and items[2].text=="beta")
assert(not has(items,"alpha, beta"))
local publishers=completion.for_field(2,"publisher",{})
assert(has(publishers,"Z Rare Press"))
assert(publishers[1].text=="Press 000" and publishers[1].detail=="1 related book")
local authors=completion.for_field(1,"authors",{})
assert(has(authors,"Paul Erdős") and not has(authors,"Unknown"))
local publisher=completion.for_field(1,"publisher",{{value="Fixture Press"}})
assert(publisher[1].text=="Fixture Press")
assert(completion.separator("authors")==" & ")
assert(completion.separator("tags")==", ")
assert(completion.separator("title")==nil)
print("review completion passed")
'''


class Completion(unittest.TestCase):
    def test_read_only_candidates_and_separators(self):
        with tempfile.TemporaryDirectory(prefix="lulibre-completion-") as tmp:
            root=Path(tmp)
            subprocess.run(["sh",str(ROOT/"test/mklib.sh"),str(root/"lib")],check=True,capture_output=True)
            with sqlite3.connect(root/"lib/metadata.db") as db:
                for i in range(140):
                    book = i + 100
                    publisher = "Z Rare Press" if i == 139 else f"Press {i:03d}"
                    db.execute("INSERT INTO books(id,title,sort,path,last_modified) VALUES(?,?,?,?,?)",
                               (book, f"Fixture {i}", f"Fixture {i}", "fixture", "2024-01-01"))
                    db.execute("INSERT INTO publishers(id,name) VALUES(?,?)", (book,publisher))
                    db.execute("INSERT INTO books_publishers_link(book,publisher) VALUES(?,?)", (book,book))
                    if i == 0:
                        db.execute("INSERT INTO books_authors_link(book,author) VALUES(?,2)", (book,))
            (root/"completion.lua").write_text(SCRIPT)
            env=os.environ | {"XDG_CONFIG_HOME":str(root/"config"),"XDG_DATA_HOME":str(root/"data"),
                "XDG_STATE_HOME":str(root/"state")}
            result=subprocess.run([BIN,"--clean","-L",str(root/"lib"),"run",str(root/"completion.lua")],
                env=env,capture_output=True,text=True,timeout=20)
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)
            self.assertIn("review completion passed",result.stdout)


if __name__=="__main__": unittest.main()
