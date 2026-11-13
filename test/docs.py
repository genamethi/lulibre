#!/usr/bin/env python3
"""Documentation tool discovery and link regressions; no rocks or network needed."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("doc_check", ROOT / "tools/docs/check.py")
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


class Tools(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="lulibre docs ")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.bin = self.root / "rocks bin"
        self.bin.mkdir()
        self.ldoc = self.script(self.bin / "ldoc", '''
import json, os, sys
print(json.dumps({"args":sys.argv[1:], "lua":os.getenv("LUA_PATH"),
 "versioned":os.getenv("LUA_PATH_5_4"), "cpath":os.getenv("LUA_CPATH"),
 "path":os.getenv("PATH")}))
''')
        self.rocks = self.script(self.root / "rocks executable", '''
import json, os, sys
from pathlib import Path
with open(os.environ["FAKE_LOG"], "a") as f: f.write(json.dumps(sys.argv[1:])+"\\n")
if "--lr-bin" in sys.argv: print(os.environ["FAKE_BIN"])
elif "--lr-path" in sys.argv: print("/rocks/?.lua")
elif "--lr-cpath" in sys.argv: print("/rocks/?.so")
''')
        self.env = {k:v for k,v in os.environ.items() if not k.startswith(("DOC_", "LUA_"))}
        self.env.update(PATH="", DOC_ROCKS=str(self.rocks), DOC_VERSION="5.4",
                        DOC_TREE=str(self.root / "tree with spaces"),
                        FAKE_BIN=str(self.bin), FAKE_LOG=str(self.root / "calls"))

    def script(self, path, text):
        path.write_text("#!" + sys.executable + "\n" + text)
        path.chmod(0o755)
        return path

    def run_tool(self, **env):
        return subprocess.run([sys.executable, str(ROOT / "tools/docs/tool.py")],
                              env=self.env | env, cwd=ROOT, capture_output=True, text=True)

    def test_discover_after_rocks_paths_and_preserve_defaults(self):
        result = self.run_tool(LUA_PATH="/existing/?.lua", LUA_CPATH="/existing/?.so")
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data["lua"], "/rocks/?.lua;/existing/?.lua")
        self.assertEqual(data["versioned"], data["lua"])
        self.assertEqual(data["cpath"], "/rocks/?.so;/existing/?.so")
        calls = [json.loads(line) for line in (self.root / "calls").read_text().splitlines()]
        self.assertEqual(calls, [["--lua-version", "5.4", "--tree", self.env["DOC_TREE"], "path", flag]
                                 for flag in ("--lr-path", "--lr-cpath", "--lr-bin")])
        self.assertEqual(data["args"], ["--fatalwarnings", "-d", "build/api", "."])
        self.assertEqual(self.run_tool().returncode, 0)
        self.assertTrue(json.loads(self.run_tool().stdout)["lua"].endswith(";;"))

    def test_explicit_standalone_with_no_rocks(self):
        result = self.run_tool(DOC_ROCKS="missing-rocks", DOC_COMMAND=str(self.ldoc))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNone(json.loads(result.stdout)["lua"])

    def test_selected_version_paths_take_precedence(self):
        result = self.run_tool(LUA_PATH="/generic/?.lua", LUA_PATH_5_4="/selected/?.lua")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["lua"], "/rocks/?.lua;/selected/?.lua")

    def test_quoted_command_output_and_site_flag(self):
        result = self.run_tool(DOC_COMMAND=f'"{self.ldoc}" "literal $(touch sentinel)"',
                               DOC_OUTPUT="output with spaces", DOC_SITE="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["args"], ["literal $(touch sentinel)",
                         "--fatalwarnings", "-d", "output with spaces", "-D", "site", "."])
        self.assertFalse((ROOT / "sentinel").exists())

    def test_missing_tools_are_errors(self):
        result = self.run_tool(DOC_ROCKS="missing-rocks", DOC_COMMAND="missing-ldoc")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("make doc-tools", result.stderr)
        self.assertIn("LUAROCKS", result.stderr)

    def test_failed_path_setup_does_not_run_override(self):
        self.script(self.rocks, 'import sys\nprint("bad tree", file=sys.stderr)\nsys.exit(2)\n')
        result = self.run_tool(DOC_COMMAND=str(self.ldoc))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("bad tree", result.stderr)
        self.assertNotIn('"args"', result.stdout)

    def test_fallback_and_config_error_fail_even_with_zero_exit(self):
        for message in ("format: markdown not found, falling back to text", "error loading config file: bad config"):
            with self.subTest(message=message):
                self.script(self.ldoc, f'print({message!r})\n')
                result = self.run_tool()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("API build failed", result.stderr)

    def test_tool_failure_is_preserved(self):
        self.script(self.ldoc, 'import sys\nsys.exit(7)\n')
        self.assertEqual(self.run_tool().returncode, 7)

    def test_noop_tool_cannot_validate_old_output(self):
        output = self.root / "previous output"
        output.mkdir()
        (output / "index.html").write_text("previous reference")
        result = subprocess.run([sys.executable, str(ROOT / "tools/docs/build.py")],
                                env=self.env | {"DOC_OUTPUT": str(output)}, cwd=ROOT,
                                capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("did not generate an index", result.stderr)
        self.assertEqual((output / "index.html").read_text(), "previous reference")


class Links(unittest.TestCase):
    def test_fragments_directories_and_escaped_paths(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            (root / "guide").mkdir()
            (root / "guide/index.html").write_text('<h1 id="topic">Topic</h1><a href="../index.html">Home</a>')
            (root / "space page.html").write_text('<a name="old-anchor"></a>')
            index = root / "index.html"
            index.write_text('<a href="guide/#topic">Guide</a><a href="space%20page.html#old-anchor">Other</a><a href="https://example.com/">External</a>')
            self.assertEqual(check.links(root), ([], 3))
            index.write_text('<a href="guide/#missing">Bad</a><a href="absent.html">Bad</a>')
            errors, count = check.links(root)
            self.assertEqual(len(errors), 2)
            self.assertIn("missing anchor", errors[0])
            self.assertIn("broken link", errors[1])


if __name__ == "__main__":
    unittest.main()
