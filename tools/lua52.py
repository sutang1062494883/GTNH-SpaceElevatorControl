#!/usr/bin/env python3
"""Headless Lua 5.2 runner for SpaceElevatorControl-v2 (matches OpenComputers Lua).

Usage:  python tools/lua52.py <script.lua> [args...]

Sets package.path so flat require() works across backend/, frontend/, mock/,
tests/ and the project root, then executes the script. Exit code mirrors the
Lua result (non-zero on error). Used by the mock test harness on the dev PC.
"""
import os
import sys

from lupa.lua52 import LuaRuntime


def main():
    if len(sys.argv) < 2:
        print("usage: python tools/lua52.py <script.lua> [args...]", file=sys.stderr)
        return 2
    script = os.path.abspath(sys.argv[1])
    if not os.path.isfile(script):
        print("no such file: %s" % script, file=sys.stderr)
        return 2
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    script_dir = os.path.dirname(script)

    # Windows Lua fopen is ANSI: absolute paths with CJK chars fail. Run from the
    # project root with ASCII-relative package.path so require() resolves fine.
    os.chdir(root)
    subs = [".", "backend", "frontend", "mock", "tests"]
    rel = os.path.relpath(script_dir, root).replace("\\", "/")
    if rel not in subs and not rel.startswith(".."):
        subs.insert(0, rel)
    package_path = ";".join(d + "/?.lua;" + d + "/?/init.lua" for d in subs)

    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.globals()["package"]["path"] = package_path

    argv = sys.argv[1:]
    arg_tbl = lua.table_from({i - 1: a for i, a in enumerate(argv)})
    lua.globals()["arg"] = arg_tbl

    with open(script, encoding="utf-8") as f:
        code = f.read()
    g = lua.globals()
    g["_SRC"] = code
    g["_NAME"] = "@" + os.path.relpath(script, root).replace("\\", "/")
    runner = (
        "local f, e = load(_SRC, _NAME)\n"
        "if not f then return false, e end\n"
        "local ok, err = xpcall(f, debug.traceback)\n"
        "if ok then return true, '' else return false, tostring(err) end\n"
    )
    ok, err = lua.execute(runner)
    if not ok:
        print(err, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
