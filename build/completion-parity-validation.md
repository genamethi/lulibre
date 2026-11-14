# Review completion parity validation

Build: 0.4.0-pre-alpha, completion-parity feature branch.

- `make -j24 check`: passed without skips, including the completion API fixture and PTY Review input/ownership assertions.
- `make -j24 e2e`: passed without skips, including private write, task, screen and quit fixtures.
- `make api`: passed; 57 Lua sources and 53 modules generated.
- `python3 tools/docs/check.py`: passed; all native APIs, events, settings, commands and Lua source coverage checked.
- Generated API pages contain no `design` mentions. `luac5.4 -p` passed for the changed Review and completion modules.
- ASan/UBSan `make check` and `make e2e` reached the TUI suites and each reported only the same two tab-bar assertions (`four core workspaces have fixed tab numbers`, `the bar has a tab for a tab screen`). The new completion and `:edit` ownership assertions passed; no memory or undefined-behavior report appeared.
- TSan `make check`: passed. TSan `make e2e` stopped at the existing simultaneous fresh-service-cache test: one process reported `database is locked`. No TSan race report appeared; later e2e cases were not reached in that run.

The completion and screen fixtures use temporary libraries, private XDG paths, canned sources and pseudo-terminals. No user library or index was changed.
