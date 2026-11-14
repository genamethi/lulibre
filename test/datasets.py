#!/usr/bin/env python3
"""Dataset CLI with no library, downloads or user configuration."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

BIN = str(Path(sys.argv.pop(1)).resolve())
ROOT = Path(__file__).resolve().parents[1]


class Datasets(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="lulibre-datasets-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.config = self.root / "config"
        self.config.mkdir()
        self.cache = self.root / "cache with spaces/nested/net.db"
        self.calls = self.root / "fetches"
        self.env = os.environ | {"XDG_CONFIG_HOME": str(self.root / "xdg-config"),
                                 "XDG_DATA_HOME": str(self.root / "data"),
                                 "XDG_STATE_HOME": str(self.root / "state"),
                                 "LULIBRE_CONFIG_DIR": str(self.config),
                                 "LULIBRE_LIBRARY": str(self.root / "absent-library"),
                                 "LULIBRE_LOG": str(self.root / "app.log"),
                                 "DATASETS_OUT": str(self.calls)}

    def run_cli(self, *args, input="", mock=False, **env):
        command = [BIN, "-C", str(self.config), "-L", str(self.root / "absent-library"),
                   "-o", "path.netdb=" + str(self.cache)]
        if not mock:
            command += ["--clean"]
        return subprocess.run(command + ["datasets", *args], input=input, text=True,
                              capture_output=True, env=self.env | env, cwd=self.root, timeout=10)

    def mock_fetch(self):
        (self.config / "init.lua").write_text('''
utils.exec = function() error("external processes forbidden in this fixture") end
require("curl").req = function() error("network forbidden in this fixture") end
require("lulib._datasets").fetch = function(ds, o)
  local f = assert(io.open(os.getenv("DATASETS_OUT"), "a"))
  f:write(ds.name, "|", tostring(o.force), "|", tostring(o.with), "\\n")
  f:close()
  if ds.name == os.getenv("FAIL_DATASET") then return nil, "fixture fetch failure" end
  return true
end
''')

    def test_list_needs_no_library_or_database(self):
        result = self.run_cli("list")
        self.assertEqual(result.returncode, 0, result.stderr)
        for name in ("arxiv", "openlibrary", "zbmath"):
            self.assertIn(name, result.stdout)
        self.assertIn(str(self.cache.parent), result.stdout)
        self.assertFalse(list(self.root.rglob("*.db")))

    def test_no_selection_or_eof_fetches_nothing(self):
        self.mock_fetch()
        for answer in ("", "\n"):
            result = self.run_cli(input=answer, mock=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("Nothing fetched", result.stdout)
        self.assertFalse(self.calls.exists())

    def test_make_entry_point_asks_without_fetching(self):
        result = subprocess.run(["make", "--no-print-directory", "datasets"], cwd=ROOT,
                                env=self.env, input="\n", text=True, capture_output=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Nothing fetched", result.stdout)
        self.assertFalse(list(self.root.rglob("*.db")))

    def test_number_selection_and_explicit_fetch(self):
        self.mock_fetch()
        result = self.run_cli(input="3\n", mock=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls.read_text(), "zbmath|false|nil\n")
        result = self.run_cli("fetch", "arxiv", "arxiv", "--force", "--with", "program with spaces", mock=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls.read_text().splitlines()[-1], "arxiv|true|program with spaces")
        self.assertEqual(len(self.calls.read_text().splitlines()), 2)

    def test_validate_every_name_before_fetching(self):
        self.mock_fetch()
        result = self.run_cli("fetch", "arxiv", "unknown", mock=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unknown", result.stderr)
        self.assertFalse(self.calls.exists())

    def test_all_is_explicit_and_each_failure_is_reported(self):
        self.mock_fetch()
        result = self.run_cli("fetch", "all", mock=True, FAIL_DATASET="arxiv")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("fixture fetch failure", result.stdout + result.stderr)
        self.assertEqual(len(self.calls.read_text().splitlines()), 3)

    def test_add_preserves_spaces_and_makes_the_dataset_directory(self):
        source = self.root / "supplied files/arxiv.json"
        source.parent.mkdir()
        source.write_text("{}\n")
        result = self.run_cli("add", str(source))
        self.assertEqual(result.returncode, 0, result.stderr)
        link = self.cache.parent / "arxiv.json"
        self.assertTrue(link.is_symlink())
        self.assertEqual(link.resolve(), source)
        self.assertEqual(source.read_text(), "{}\n")
        self.assertEqual(self.run_cli("add", str(source)).returncode, 0)
        self.assertFalse(self.cache.exists())

    def test_add_failure_is_not_success(self):
        result = self.run_cli("add", str(self.root / "missing.json"))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing.json", result.stdout + result.stderr)

    def test_replacement_failures_preserve_existing_files_and_links(self):
        old = self.root / 'old/arxiv.json'
        source = self.root / 'replacement/arxiv.json'
        old.parent.mkdir()
        source.parent.mkdir()
        old.write_text('previous source\n')
        source.write_text('new source\n')
        self.cache.parent.mkdir(parents=True)
        target = self.cache.parent / 'arxiv.json'
        for kind in ('file', 'link'):
            for operation in ('fs_mkdtemp', 'fs_symlink', 'fs_rename'):
                with self.subTest(kind=kind, operation=operation):
                    if target.exists() or target.is_symlink(): target.unlink()
                    if kind == 'link': target.symlink_to(old)
                    else: target.write_text('previous dataset\n')
                    (self.config / 'init.lua').write_text(
                        'utils.exec=function() error("external processes forbidden") end\n'
                        'require("curl").req=function() error("network forbidden") end\n'
                        'require("luv").' + operation + '=function() return nil,"fixture adoption failure" end\n')
                    r = self.run_cli('add', str(source), mock=True)
                    self.assertNotEqual(r.returncode, 0, r.stdout + r.stderr)
                    self.assertIn('fixture adoption failure', r.stdout + r.stderr)
                    if kind == 'link':
                        self.assertTrue(target.is_symlink())
                        self.assertEqual(target.resolve(), old)
                    else:
                        self.assertFalse(target.is_symlink())
                        self.assertEqual(target.read_text(), 'previous dataset\n')
                    self.assertEqual(old.read_text(), 'previous source\n')
                    self.assertEqual(source.read_text(), 'new source\n')
                    self.assertEqual(list(self.cache.parent.glob('.lulibre-adopt-*')), [])

    def test_successful_replacement_changes_only_the_link(self):
        old = self.root / 'old/arxiv.json'
        source = self.root / 'new/arxiv.json'
        old.parent.mkdir()
        source.parent.mkdir()
        old.write_text('old data\n')
        source.write_text('new data\n')
        self.assertEqual(self.run_cli('add', str(old)).returncode, 0)
        self.assertEqual(self.run_cli('add', str(source)).returncode, 0)
        target = self.cache.parent / 'arxiv.json'
        self.assertEqual(target.resolve(), source)
        self.assertEqual(old.read_text(), 'old data\n')
        self.assertEqual(source.read_text(), 'new data\n')
        self.assertEqual(list(self.cache.parent.glob('.lulibre-adopt-*')), [])

    def test_existing_link_stays_available_until_replacement_commits(self):
        old = self.root / 'old/arxiv.json'
        source = self.root / 'new/arxiv.json'
        old.parent.mkdir()
        source.parent.mkdir()
        old.write_text('old data\n')
        source.write_text('new data\n')
        self.assertEqual(self.run_cli('add', str(old)).returncode, 0)
        ready, release = self.root / 'ready', self.root / 'release'
        (self.config / 'init.lua').write_text(r'''
local uv = require "luv"
local symlink = uv.fs_symlink
uv.fs_symlink = function(...)
  local ok, why = symlink(...)
  local f = assert(io.open(os.getenv("ADOPT_READY"), "w")); f:close()
  while not uv.fs_stat(os.getenv("ADOPT_RELEASE")) do taskman.sleep(5) end
  return ok, why
end
utils.exec = function() error("external processes forbidden") end
require("curl").req = function() error("network forbidden") end
''')
        command = [BIN, '-C', str(self.config), '-L', str(self.root / 'absent-library'),
                   '-o', 'path.netdb=' + str(self.cache), 'datasets', 'add', str(source)]
        process = subprocess.Popen(command, cwd=self.root, env=self.env | {
            'ADOPT_READY':str(ready), 'ADOPT_RELEASE':str(release)}, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            deadline = time.monotonic() + 3
            while not ready.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            self.assertTrue(ready.exists(), 'adoption did not stage its link')
            target = self.cache.parent / 'arxiv.json'
            self.assertEqual(target.resolve(), old)
            self.assertEqual(target.read_text(), 'old data\n')
        finally:
            release.touch()
            try:
                out, err = process.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.communicate()
                raise
        self.assertEqual(process.returncode, 0, out + err)
        self.assertEqual(target.resolve(), source)
        self.assertEqual(list(self.cache.parent.glob('.lulibre-adopt-*')), [])

    def test_directory_with_a_known_filename_is_rejected(self):
        source = self.root / 'arxiv.json'
        source.mkdir()
        r = self.run_cli('add', str(source))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('not a regular file', r.stdout + r.stderr)
        self.assertFalse((self.cache.parent / 'arxiv.json').is_symlink())

    def test_dated_downloads_link_under_canonical_names_without_fetching(self):
        source = self.root / 'existing downloads'
        source.mkdir()
        names = {'ol_dump_editions_2026-11-01.txt.gz':'ol_dump_editions_latest.txt.gz',
                 'ol_dump_authors_2026-11-01.txt.gz':'ol_dump_authors_latest.txt.gz',
                 'arxiv-metadata-2026-11-01.json':'arxiv-metadata-oai-snapshot.json'}
        for name in names: (source / name).write_text('fixture ' + name)
        r = self.run_cli('add', *(str(source / name) for name in names))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        for name, canonical in names.items():
            self.assertEqual((self.cache.parent / canonical).resolve(), source / name)
            self.assertEqual((source / name).read_text(), 'fixture ' + name)
        r = self.run_cli('list')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn('partly on this machine', r.stdout)
        self.assertFalse(self.cache.exists())

    def test_relative_cache_paths_use_their_parent_directory(self):
        source = self.root / "arxiv.json"
        source.write_text("{}\n")
        self.cache = Path("relative cache/net.db")
        result = self.run_cli("add", str(source))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.root / "relative cache/arxiv.json").resolve(), source)
        self.cache = Path("net.db")
        result = self.run_cli("list")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Kept in .", result.stdout)

    def test_help_and_bad_arguments_do_not_fetch(self):
        result = self.run_cli("--help")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("usage: lulibre datasets", result.stdout)
        for args in [("fetch",), ("add",), ("list", "extra"), ("bad",), ("fetch", "arxiv", "--with")]:
            with self.subTest(args=args):
                self.assertNotEqual(self.run_cli(*args).returncode, 0)
        self.assertFalse(self.calls.exists())


if __name__ == "__main__":
    unittest.main()
