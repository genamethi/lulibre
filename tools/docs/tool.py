#!/usr/bin/env python3
"""Run LDoc with recipe-local LuaRocks paths; never modify shell configuration."""
import os
import re
import shlex
import shutil
import subprocess
import sys


def main():
    env = os.environ.copy()
    rocks = env.get("DOC_ROCKS", "luarocks")
    executable = shutil.which(rocks)
    version = env.get("DOC_VERSION", "")
    tree = env.get("DOC_TREE", "")
    args = ([executable] if executable else [])
    if version:
        args += ["--lua-version", version]
    if tree:
        args += ["--tree", tree]
    if sys.argv[1:] == ["--install"]:
        if not executable:
            print("LuaRocks not found: set LUAROCKS to its executable", file=sys.stderr)
            return 1
        for package, release in [("ldoc", "1.5.0-1"), ("markdown", "0.32-2")]:
            result = subprocess.run(args + ["install", package, release])
            if result.returncode:
                return result.returncode
        return 0
    if executable:
        # Raw path options avoid evaluating shell code returned by LuaRocks.
        for flag, name, separator in [("--lr-path", "LUA_PATH", ";"),
                                      ("--lr-cpath", "LUA_CPATH", ";"),
                                      ("--lr-bin", "PATH", os.pathsep)]:
            result = subprocess.run(args + ["path", flag], text=True, capture_output=True)
            if result.returncode:
                print(f"LuaRocks path setup failed ({rocks}): {result.stderr.strip() or result.stdout.strip()}", file=sys.stderr)
                return 1
            value = result.stdout.strip()
            if value:
                old = env.get(name, ";" if name != "PATH" else "")
                if version and name != "PATH":
                    old = env.get(name + "_" + version.replace(".", "_"), old)
                env[name] = value + separator + old
                if version and name != "PATH":
                    env[name + "_" + version.replace(".", "_")] = env[name]
    command = env.get("DOC_COMMAND", "ldoc")
    # Accept executable paths containing spaces, or quoted commands with args.
    # No shell runs: quotes, substitutions and metacharacters remain data.
    argv = [command] if shutil.which(command, path=env.get("PATH")) else shlex.split(command)
    if not argv or not shutil.which(argv[0], path=env.get("PATH")):
        extra = " LuaRocks was also not found; set LUAROCKS to its executable." if not executable else ""
        print("Documentation tool not found: " + command + ". Run make doc-tools, or set LDOC to a working command." + extra, file=sys.stderr)
        return 1
    forwarded = sys.argv[1:]
    if forwarded[:1] == ["--"]:
        forwarded = forwarded[1:]
    if not forwarded:
        forwarded = ["--fatalwarnings", "-d", env.get("DOC_OUTPUT", "build/api")]
        if env.get("DOC_SITE") == "1":
            forwarded += ["-D", "site"]
        forwarded += ["."]
    result = subprocess.run(argv + forwarded, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    print(result.stdout, end="")
    # LDoc can return zero after a config error or renderer fallback.
    if re.search(r"falling back to text|error loading config file|format: .*not found", result.stdout, re.I):
        print("API build failed: check config.ld and the Markdown renderer. Run make doc-tools for the supported toolchain.", file=sys.stderr)
        return 1
    return result.returncode


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError) as error:
        print(f"Documentation tool: {error}", file=sys.stderr)
        sys.exit(1)
