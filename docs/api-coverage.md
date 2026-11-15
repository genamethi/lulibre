# API coverage and stability

The [Lua API guide](api.md) documents native modules and explains how to use
scripts in lulibre. The [generated reference](reference/index.html) documents
packaged Lua modules. Both describe the current 0.4 alpha; internal helpers
may change between builds. Installed `:help` searches the Markdown guides,
including the Lua API guide. Generated HTML is available in the website or
locally after `make api`.

## Modules for scripts

| Module | Contract |
|---|---|
| [expr](reference/library/expr.html), [lex](reference/library/lex.html) | pattern matching, text predicates and identifier patterns |
| [iter](reference/library/iter.html), [sql](reference/library/sql.html) | sequence operations and SQLite helpers |
| [exprman](reference/library/exprman.html) | registering grammars and capturing fields |
| [wit](reference/library/wit.html), [trust](reference/library/trust.html) | review candidates, review decisions and field history and journal-derived scores |
| [net](reference/library/net.html) | metadata requests, services, response caching and local datasets; submodules share one reference page |
| [cmd](reference/library/cmd.html) | packaged command functions, dispatched through their module table |
| [units](reference/library/units.html) | inspecting and applying systemd integration; `plan` and `describe` inspect, `apply` changes unit files |

## Native modules and globals

These APIs are implemented in C. Their maintained reference sections include
signatures, return values and waits. They are deliberately documented in the
manual rather than represented as empty Lua stubs in LDoc.

| Name | Access and reference |
|---|---|
| `setman` | global; [settings](api.md#settings-setman) |
| `evman` | global; [events and payloads](api.md#events-evman) |
| `keymap`, `cmdman` | globals; [keys and commands](api.md#keys-and-commands-keymap-cmdman) |
| `scrnman`, `uiman` | globals; [screens, panels and UI calls](api.md#the-interface-uiman), [panel updates](api.md#coordinated-panel-updates) |
| `taskman`, `utils` | globals; [tasks, processes and indexing](api.md#tasks-processes-indexing-taskman-utils) |
| `lulib` | global; [version, build, headless and settings](api.md#what-scripts-reach) |
| `bookman`, `store` | require; [library queries](api.md#the-library-bookman), [writes and undo](api.md#changing-it-store) |
| `txt` | require; [indexed text and resource lifetime](api.md#a-files-text-txt) |
| `mesr` | require; [comparison and canonical identifiers](api.md#grammars-and-wits-exprman-wit) |
| `curl` | require; [requests, errors and cancellation](api.md#requests-curl) |
| `expr.core` | internal native backend; use [expr](reference/library/expr.html) |
| `lsqlite3` | require; bundled SQLite binding used by [sql](api.md#databases-sql); its connection and statement methods retain the binding's interface |

`luv` is loaded by the runtime and available through `require`. Its event-loop
handles belong to the Lua state; tasks must close handles they create.
`expr` also exposes LPeg's pattern constructors. Neither third-party API is
redefined by the generated lulibre reference.

## Packaged internals and extension points

The reference includes every file under `lua/`; there are no implicit source
exclusions. `lulib._*` and `exprman._pages` implement packaged commands and
metadata processing. Inclusion documents current behavior and does not make
every helper a stable extension interface.

Use [function overrides](api.md#overriding-lulibres-own-behaviour), grammar
registration, `lulib._layouts.add`, rewrite definitions, metadata service
definitions, settings, events, commands and screen actions to extend lulibre.
Internal functions are conditionally exposed by `expose_modules`.
[`lulib._expose`](reference/library/lulib._expose.html) implements that lookup
policy; scripts do not need to call the helper to override a module function.

## Coverage checks

`make api` checks source inclusion, module navigation, exported Lua function
anchors, native function names, registered globals, event names, settings and
commands. Markdown rendering and local reference links are checked too.
`python3 tools/docs/check.py --site site` checks the complete generated site's
links and fragments, including links between guides and LDoc pages. These
checks catch missing entries and broken navigation; API contracts still need
review against their implementation when behavior changes.
