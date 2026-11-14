# Task diagnostics validation

Build: 0.4.0-pre-alpha, task-diagnostics feature branch.

- `make -j24 unit`: passed (113 C checks, 143 core checks).
- `make check`: passed without skips; includes the two task diagnostics API tests and the existing runtime/PTy suites.
- `make e2e`: passed without skips, including isolated write and quit checks.
- `python3 tools/docs/build.py`: generated the API reference (56 Lua sources, 53 modules); generated pages contain no `design` mentions.
- `python3 tools/docs/check.py`: reports existing reference gaps for `wit.filter_sources`, `wit.accept_many`, `wit.reject_many`, and `lulib._dialogs.review_sources`.
- `python3 tools/docs/build.py --strict`: could not complete because the configured Markdown renderer is unavailable; it fell back to text for one page. This is an existing documentation-toolchain issue.
- `luac5.4 -p` on changed Lua sources: passed; `make check` also compiled all Lua files with the installed Lua 5.5 runtime.
- ASan/UBSan `make check` and `make e2e`: reached the TUI suites, which each fail the same two tab-bar assertions (`four core workspaces have fixed tab numbers`, `the bar has a tab for a tab screen`). Diagnostics API, task PTY, screens, and write subsets passed; no sanitizer memory/UB report appeared.
- TSan `make check`: passed. TSan `make e2e` reaches the existing non-yielding-task watchdog/quit PTY assertions and fails those two timing checks. The new diagnostics API and task PTY cases pass; no race report appeared.

The task API test uses a temporary library and private XDG directories. The task PTY tests use their existing private fixtures.
