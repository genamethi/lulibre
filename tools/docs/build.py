#!/usr/bin/env python3
"""Generate into a fresh directory; publish only a validated reference."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from check import coverage, links


def main():
    output = Path(os.environ.get("DOC_OUTPUT", "build/api"))
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".ldoc-", dir=output.parent) as directory:
        staged = Path(directory)
        env = os.environ | {"DOC_OUTPUT": str(staged)}
        result = subprocess.run([sys.executable, str(Path(__file__).with_name("tool.py"))], env=env)
        if result.returncode:
            return result.returncode
        if not (staged / "index.html").is_file():
            print("LDoc did not generate an index; previous output was preserved", file=sys.stderr)
            return 1
        errors, sources, modules = coverage(staged)
        if env.get("DOC_SITE") != "1":
            more, _ = links(staged)
            errors += more
        if errors:
            print("\n".join(errors), file=sys.stderr)
            return 1
        files = [p.relative_to(staged).as_posix() for p in staged.rglob("*") if p.is_file()]
        output.mkdir(parents=True, exist_ok=True)
        manifest = output / ".lulibre-api-files.json"
        old = json.loads(manifest.read_text()) if manifest.is_file() else []
        # Remove only artifacts recorded by a previous successful generation.
        for name in old:
            if name not in files and re.fullmatch(r"(?:index\.html|ldoc\.css|library/[\w.]+\.html)", name):
                (output / name).unlink(missing_ok=True)
        for name in files:
            target = output / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(staged / name, target)
        manifest.write_text(json.dumps(files) + "\n")
    print(f"checked {sources} Lua sources, {modules} modules, native APIs, events, settings and commands")
    print(f"API reference: {output / 'index.html'}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError) as error:
        print(f"API build: {error}", file=sys.stderr)
        sys.exit(1)
