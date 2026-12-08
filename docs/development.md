# Development

## Building

    ./configure [--prefix=DIR] [--debug] [--sanitize=LIST] [--lua=5.4|5.5] [--lua-inc=DIR]
    make
    make help

configure finds the dependencies with pkgconf. It checks that the Lua
headers the compiler picks match the Lua library it links. If an old set of
headers comes earlier on the include path, configure pins the right ones;
if it can't tell where they are, `--lua-inc` says.

| Build | |
|---|---|
| release (default) | `-O2 -g`: optimised, with symbols so a crash log resolves to source lines |
| `--debug` | `-O0 -g3`, and the log's trace level |
| `--sanitize=address,undefined` · `--sanitize=thread` | a debug build with that sanitizer |

`make clean` removes what make built and keeps the configuration.
`make distclean` also removes what configure wrote. `make install` honours
`DESTDIR`, `BINDIR` and `DATADIR`, and building never needs root. An
installed lulibre reads its files from `share/lulibre` beside its `bin`, so
one build installs under any prefix.

Setup is separate from the build. `build/lulibre-setup` (src/setup/) keeps
the choices in `setup.conf`, and `setup/install.sh` carries them out;
`sh setup/install.sh -n` prints the commands without running them and `-s`
does the settings alone. The settings chosen go to `lua/config/options.lua`
in the configuration folder, through `setup/options.lua`, which calls the
writer the Configuration tab calls too, `lua/lulib/_options.lua`: it also has
init.lua load the file, creating one if needed.

After building, `make` prints the version and md5 of the new binary next to
those of the `lulibre` on PATH. `make status` prints the same on its own.

## Version

lulibre uses semantic versioning. The version is written once, in
`src/version.h`:

```c
#define LULIBRE_VERSION_MAJOR 0
#define LULIBRE_VERSION_MINOR 1
#define LULIBRE_VERSION_PATCH 0
#define LULIBRE_VERSION_PRE ""           /* "-alpha", "-beta", "-rc.1" before a release */
```

configure reads the version, refuses anything that is not a semantic
version, and passes it to make. After you edit the header, the next `make`
runs configure again with its last arguments. To release: change the
header, run `make check e2e`, commit, and tag `vX.Y.Z[-pre]`.

## Builds

While a version is in progress, its builds are numbered 001, 002, ... in
the order they are made. Each full version string has its own count:
`0.2.0-alpha.0` starts again at 001, and so will `0.2.0-alpha.1`. `make`
gives the binary the next number whenever it links it, which happens
whenever any part of it has changed, including the Lua runtime and the
bundled scripts. The number tells one build from another in a report; it is
not part of the version.

    lulibre -V          lulibre 0.2.0-alpha.0 (debug build 007, Lua 5.5)
    make builds         the log: number, time, version, commit, branch, checkout

```
007  2026-10-13 05:10  0.2.0-alpha.0  3b3ddb3+  0.2.0-dev  /media/servd/staging/lulibre-0.2.0
```

A `+` after the commit means the tree had uncommitted changes. Those
changes are saved beside the log as `007.diff`, so you can trace a build to
exactly what it was made from: `git diff 3b3ddb3 <other commit>` between two
builds, plus each build's `.diff`.

The log is kept in the repository's own directory
(`.git/lulibre-builds/VERSION/`), which every worktree shares, so builds in
different checkouts share one sequence of numbers. The log is not
committed. In Lua, the build's number and commit are `lulib.build.number`
and `lulib.build.commit`, and a crash log names both.

## Tests

| | |
|---|---|
| `make unit` | `test/unit.c` (the C core) and `test/core.c` (the runtime: settings, events, the registry) |
| `make check` | the unit tests, `test/lint.sh` (rules the sources can be searched for: no `strerror`), `test/runtime.sh` (settings, init.lua, where modules are found, the sync folder read), `test/net.sh` (online lookups with canned answers, no network), `test/reviews.sh` (independent review decisions, FIFO acceptance history, stale-book batch choices, delayed writes, migration and child cancellation, using throwaway databases and a mock store), `test/curl.sh` (the curl module against a server of its own in a private network namespace), `test/first.sh` (the questions asked on a terminal when no library is set, with a calibre-server of its own in private process and network namespaces), `test/setup.sh` (setup/install.sh under a temporary prefix, the settings it writes, and the setup screen in a private tmux server) and `test/places.sh` (where a screen's views go, the pager and the picker above the windows, and a tab screen's tab, in a private tmux server) |
| `make e2e` | every end-to-end test: those six, `test/write.sh` (the write path against throwaway libraries, straight to the folder and through a content server) `test/tasks.py` (tasks that never wait, in the interface on a pseudo-terminal: reported, cancelled, and quitting past one) and `test/screens.py` (`uiman.list`, `uiman.form`, review, a key bound to a function, a pick cancelled late, `:source sync` reading the folder again, on a pseudo-terminal) |

Previously the end-to-end tests drove the 0.2 Lua runtime. Now they are
written again as each part of 0.4 is.

Tests that write need calibre and `unshare`. They run inside a private
network namespace against throwaway libraries, because calibre refuses
direct access to any library while one of its servers runs on the machine.
If a test can't run (a missing tool, no namespace, no luv), it prints
`skipping` and the reason. Any other failure to start is a failure, not a
skip, so read `make e2e`'s output for both. No test touches a real library.

The C unit suite checks keymap candidate filtering, including shared prefixes,
blocked longer sequences, leader keys and rebinding during a pending sequence.
`test/screens.py` also checks the terminal input path: permitted and blocked
commands sharing a prefix, console access during review, screen-action
precedence, panel-search scope, movement after a dead prefix and prompt text.
The keyboard fixture logs command invocations in a temporary directory and
does not copy to the system clipboard. It also checks application commands and
callbacks from every review pane, owning-book context, bracket paging, evidence
jumps, stale file/book rejection and compound-view close. `test/places.sh`
asserts the review’s upper 60/40 split, bottom 30% list, matching page passages,
live/proposed identifiers and restoration of the library list. Initial row
selection and evidence publication are checked together.

`test/datasets.py` checks the shell and Make dataset entry points without a
library: listing, blank/EOF selection, argument validation, paths with spaces,
relative cache paths, adoption into a fresh directory and failed operations.
Adoption checks include dated filenames, non-regular sources, staged replacement
failures preserving old files/links, cleanup and an existing link remaining
readable while its replacement is staged.
Fetch operations are mocked and external process/network calls are forbidden
by the fixture. The test uses temporary XDG/config paths and requires no downloads.

`test/service_limits.py` uses canned callbacks and private caches to check
persistent holds/pacing, HTTP-date Retry-After, simultaneous first opens, WAL
initialization under contention, cross-process serialization and independent
groups, cache rechecks, killed
processes, cancelled workers and failure-versus-missing cache entries. No real
service is contacted. `test/screens.py` also checks requested pauses and active
worker cleanup across `:restart-scripts`.

`test/generation.py` checks local-first operations with private libraries and
canned sources: work independent of review loading, one dataset scan per captured
scope, covered identifiers avoiding online requests, preserved candidate ids and
decisions, captured choices/destinations, cancellation, failures and cached misses.
It also checks that source selection does not import another review’s decisions, automatic
acceptance is off by default, and an enabled threshold applies only to new choices.
The C unit suite covers legacy and extended Alt modifiers, shifted Alt case
and legacy Ctrl/Shift+Tab input. External processes and network requests are
forbidden. `test/review_loading.py`
compares bulk and single-book state, including independent decisions, manual
blanks, hidden fields, stale/migrated baselines and cleared revisions. A synthetic 2,004-field review checks that membership/candidate query counts grow
with book chunks. The saved review initially renders 2,510 rows. A late field
reads one book in eight Lua SQL calls, renders six rows, and sends two (the
heading and the new field). An accepted-value
change publishes one row. Removal sends only the deleted range. Live values still use the native field reader,
with one read per displayed field in each build. It also exercises saved-review loading, unseen
arrivals, acknowledgements, pending status, live/proposed identifier rows and all four expansion policies.
`test/completion.py` checks proposal ordering, item deduplication, related values,
library values beyond the first 128 entries and list separators on a private library.
Indexed evidence fixtures check page passages, explicit source spans, author/year
normalization, empty/missing values and cache invalidation after a changed index
timestamp. File timestamps are refreshed after reindexing; explicit additional-source
requests retain progress across panel reopening, reject duplicate starts and
settle on completion or cancellation, including cancellation before a first slice.
`test/screens.py` drives the real proposal command and Alt expansion bindings:
review opens before blocked work, headers expose late hidden-field arrivals,
Space reaches appended alternatives, and expansion restores the live-field
cursor while subsequent groups load automatically near the viewport end. All state is temporary.

`test/providers.py` replays cut-down public Crossref, zbMATH, OpenAlex and
Open Library responses from `test/fixtures/providers/`. It checks malformed
JSON and response envelopes, record identity, failures leaving the cache empty,
explicit recovery, missing records and pauses without retries. Crossref DOI
and Open Library queue tests cover batches of 20, duplicate keys, per-key cache
records, incomplete lists and DOIs that must use the single-record endpoint.
The fixture forbids network calls and external processes and uses temporary XDG
paths and a private cache without a library. Fixture provenance is documented
beside the fixture files. arXiv Atom tests check namespaces, CDATA and numeric
entities, complete empty feeds, API error entries, malformed XML, counts,
versioned identifiers, self-contained cached entries and legacy fragments.
Parser availability is checked before requests, and parser cleanup is checked
on success, XML errors and callback errors. LuaExpat (`luaexpat`, module `lxp`)
must be on the configured Lua's C-module path. For user-level rocks, run tests
with LuaRocks' environment paths or an appropriate `LUA_CPATH_5_5`/`LUA_CPATH_5_4`;
`--clean` fixtures intentionally do not read the user's `mod_tree` setting.

tmux sends keys plainly, so the tests driven through tmux never see what a
terminal with the kitty keyboard protocol sends (ghostty, kitty). There, a
shifted key arrives as the key plus Shift along with the text it types, and
":" arrives as ";" with Shift. `test/terminal.py` runs lulibre on its own
pseudo-terminal and types the way ghostty does, byte for byte (captured
from ghostty with notcurses' flags), and also plainly, the way tmux does.
`test/terminal.sh` runs the same checks on both. A key that works in tmux
but not in a terminal is tested there.

A sanitizer build should pass all of them cleanly:

    ./configure --sanitize=address,undefined && make e2e    # ASAN_OPTIONS=use_sigaltstack=0
    ./configure --sanitize=thread && make check

(`use_sigaltstack=0` is needed because notcurses installs its own alternate
signal stack. Without it, the interface exits with status 1 and ASan reports
"failed to deallocate 0x34c0 (13504) bytes ... (error code: 22)": ASan
cannot free its own stack once notcurses has replaced it. The 0.2 code does
the same, and with the option set the report is gone.)

## calibre's server and the opf files

`contrib/calibre-server-opf.py` runs calibre's content server with
calibre's own `MetadataBackup` thread, which the calibre program starts for
its library (`gui2/library/models.py`, `start_metadata_backup`). The
launcher runs calibre's code in calibre's process, but it reaches into
calibre's internals, which change without notice:

- `calibre.srv.standalone`: `Server` and `main`. The launcher wraps
  `Server.__init__` and calls `main` with calibre-server's arguments.
- `Server.handler.router.ctx.library_broker`, and the broker's `lmap` and
  `get(library_id)`: the libraries the server has open.
- `Server.serve_forever`, which the launcher wraps to stop the threads once
  the server has stopped.
- `calibre.db.backup.MetadataBackup`: `start()`, `stop()`, `join()`.

The launcher was written against calibre 9.15. Its reference is calibre's
source: `src/calibre/srv/standalone.py`, `srv/library_broker.py`,
`db/backup.py`. After a calibre update, read those files in the new
calibre and update the launcher to match.

At run time the launcher fails soft: the server runs without the thread,
and the reason goes to its log and its status file. With
`LULIBRE_OPF_REQUIRED=1` it fails hard.

## The API reference

The supported toolchain is Lua 5.4, LDoc 1.5.0-1 and markdown 0.32-2.
Documentation Lua is independent of the application's Lua ABI. Install Lua 5.4,
its headers and LuaRocks, then run:

    make doc-tools     # explicit installation into build/docs-tools
    make api           # generate and validate build/api/index.html
    make doc-test      # discovery and link regression tests; no rocks/network needed

`api` never installs packages. It asks LuaRocks for its Lua, C and executable
paths before looking for LDoc, and applies those paths only to the subprocess.
Existing Lua paths and interpreter defaults remain available. Missing tools,
path errors, LDoc warnings, renderer fallback and incomplete coverage fail the
build. `make check` includes the documentation regression tests.
Generation uses a fresh temporary directory and validates it before publishing,
so a failed or empty invocation cannot pass against output from an older build.

| Override | Default and use |
|---|---|
| `LUAROCKS` | `luarocks`; an executable name or path, including spaces |
| `DOC_LUA_VERSION` | `5.4`; selects the documentation rocks paths and installer interpreter |
| `DOC_ROCKS_TREE` | absolute `build/docs-tools` under this checkout; empty uses LuaRocks' configured trees |
| `LDOC` | `ldoc`; an executable path or quoted command, e.g. `LDOC='lua5.4 /path/to/ldoc.lua'` |
| `DOC_PYTHON` | `python3`; Python 3.11 or later, for launch and validation tools |
| `API_DIR` | `build/api`; generated reference directory |
| `API_SITE` | `0`; `1` makes manual links relative for embedding at `docs/reference` |

A working explicit `LDOC` command can run without LuaRocks. When LuaRocks is
available, its selected version/tree must be valid even with an override.
The override's executable selects its own interpreter; `DOC_LUA_VERSION` does
not change a wrapper's shebang. Use matching paths, or supply a standalone
command with `LUAROCKS` set to an unavailable name to omit rocks setup. No
shell configuration or LuaRocks user configuration is edited. Some older
Markdown rocks do not load on Lua 5.5; the supported toolchain avoids that
combination and checks that markup renders.

Every file under `lua/` is listed in `config.ld`, including internal helpers.
The [API inventory](api-coverage.md) describes visibility and native API
coverage. A module's opening comment starts with `---` and names the module
with `@library` (or `@submodule` for files sharing a module page). Each exported
function needs its own comment; a comment covering two functions documents
only the first. State parameters, returns, errors, waits, cancellation and
resource ownership where applicable. Optional parameters use `[opt]`; alternate
returns use `[1]` and `[2]`. Document exported settings and tables too.

Write contracts that stand alone. Internal planning references do not belong
in API prose. A literal double hyphen in a comment can confuse LDoc's parser;
check the rendered entry after editing a command example.

`tools/docs/check.py` checks all source entries and exported function anchors,
native registrations, settings, commands and events. The checks establish
coverage and navigation, not the correctness of every contract. Native APIs
are maintained in `docs/api.md`; LDoc's Manual menu links to their sections.
Standalone builds link to the published manual; embedded builds use local
links from both the index and module pages.

## The documentation site

The site uses [Zensical](https://zensical.org), pinned in `.readthedocs.yaml`.
Use a virtual environment so documentation packages stay separate from system
Python:

    python3 -m venv build/docs-venv
    build/docs-venv/bin/pip install zensical==0.0.71
    make doc-tools
    make api API_DIR=docs/reference API_SITE=1
    build/docs-venv/bin/zensical build --strict
    python3 tools/docs/check.py --site site
    build/docs-venv/bin/zensical serve   # preview on http://localhost:8000

Read the Docs runs the same generation and validation steps. The alternate
configuration at `tools/readthedocs-ldoc/.readthedocs.yaml` publishes LDoc alone.
Choose the configuration in the project's Read the Docs settings. Generated
`docs/reference` and `site` files are not committed.

Add guide pages to `nav` in `zensical.toml`. Guide links use relative Markdown
paths, such as `[Keys](keys.md)`. Links into LDoc use `reference/library/NAME.html`
and must be checked after building the full site. Installed `:help` reads the
Markdown guides; it does not install or render the generated LDoc reference.

## Crashes

A fatal signal appends the version and a backtrace to
`~/.local/state/lulibre/crash.log`, before the terminal is restored and the
core is dumped. Frames read `lulibre(+0xOFFSET)`, and
`addr2line -fe $(command -v lulibre) 0xOFFSET` gives the function and line.
Where systemd keeps cores, `coredumpctl info lulibre` has the same stack.

## Layout

    src/version.h   the version
    src/main.c      argument parsing, command dispatch
    src/app.c       what every part shares: the settings, the index, the library
    src/work.c      the background thread: the library and the indexer
    src/core/       the settings store, the message queue, shared events, the registry, requests (libcurl), strings, the log
    src/db/         schema, calibre mirror, staged files, SQL functions, the filter language
    src/doc/        text extraction and rendering (mupdf, djvulibre, plain text); a file's reading
    src/index/      the parallel indexer, OCR, what reading a file came to
    src/library/    calibre's library as a resource: its holder, operations, the journal, the write core's values
    src/match/      text folding, fuzzy matching, the similarity measure
    src/tui/        the interface: windows, views, keymap, commands, pickers, console, the edit form, Markdown laid out (md4c)
    src/setup/      lulibre-setup (setup/ holds install.sh and what runs the settings writer)
    src/lua/        Lua state, task scheduler, the threads, calls into the interface, the libraries (one l_*.c each)
    src/cmd/        command-line front ends
    lua/            the modules written in Lua: expr, lex, iter, sql, wit, net, trust, exprman, cmd
    lua/lulib/      lulibre's internal modules (lulib._name): propose, ranking, sources, review, :lua, the prelude
    vendor/         libraries carried as their authors wrote them, built in (lsqlite3)
    test/  tools/

Workspaces park their complete window trees and preview state on the UI thread.
Only the active workspace is drawn. Background panel updates are allowed, but
following the cursor is confined to the active workspace. Closing an offscreen
panel temporarily accesses its owned tree without changing the input mode.
Shutdown releases every parked tree. Workspace switching does not repurpose the
Library list or its marks as Review selection.

Review membership and immutable first-visible-proposal positions are separate.
Migration derives missing positions from earliest retained candidate ids; later
reranking never overwrites positions. Submitted scopes are registered in bulk.
Tests check automatic loading, actions over unloaded books, arrival order across
reopening/migration, Sync membership and per-workspace cursor/choice retention.
Private tmux assertions check contextual status and fixed core tab numbers.
They also hold twelve tasks open and compare counter icon columns before and
during the run. PTY checks cover Enter editing, intentional blank values,
Library command rejection from Review, source-picker cancellation, book-header
acceptance and advancement, rejection removal, and removal after writing.
Headless checks cover bulk acceptance beyond loaded rows, display-only source
selection, cached-source exclusion, accepted-value preservation when retiring
a source, and offline services without a network counterpart.
Dialogs retain their opening pane's state and class, then resolve that pane
again after closing; they never retain a window node across tree removal.

## Threads

Task diagnostics belong to the Lua scheduler. Each update carries one task
record; id 0 resets the UI cache. The UI keeps active records separately from
a ring of 128 completed records. It never requests Lua state synchronously
for `:tasks`.
Running id/time are read through the existing atomic observer. The scheduler
keeps its own bounded history for `taskman.tasks(true)`. Restart publishes a
reset before new task records, so reused task ids cannot retain old history.
Wait resources and cancellation remain owned by their existing callbacks;
diagnostic records hold no coroutine, document or request payload references.
Explicitly named tasks log lifecycle ids/labels/duration at info level; waits
do not log on every transition. Full failures retain the existing log path.

`test/task_diagnostics.py` uses private libraries to check names, arguments,
parentage, queued/running/waiting states, deadlines, wake/cancel outcomes,
detached snapshots, bounded history and first-line error summaries.
`test/tasks.py` checks the native task pages over a PTY, including inspection
while Lua cannot yield. TSan can defer an asynchronous signal while an
uninstrumented Lua interpreter spins. TSan builds also check the watchdog
deadline and cancellation flag from a Lua instruction-count hook. The PTY test
checks the resulting notification for each loop and the exit status on quit.

- **The interface thread** (the main thread) owns the terminal, the
  windows, the list, the settings store and its own libuv loop.
- **The background thread** (`src/work.c`, while the interface is up) owns
  calibre's library (its holder, the calibredb runs, the journal, reading
  the records again) and the indexer, with a loop and a connection to the
  index of its own, and a copy of the settings. It runs no Lua: a reader or
  a store of Lua's is asked on the Lua thread by message. An operation
  carries the settings it was made with, so a change made after
  `setman.set("embed", true)` embeds.
- **The Lua thread** (while the interface is up) owns the Lua state, the
  task scheduler, a second loop and its own database connection.
- **The libuv pool** does extraction, OCR, rendering, readings, hashing,
  reading calibre's records into the index, and the list's queries. A job touches only what it was given and what it
  opens itself. Its result arrives on the loop that queued it.

The threads talk by messages (`src/core/queue.h`): each loop has an inbox,
a message is a function and the value it owns, and it runs on the inbox's
loop, never in the sender's stack. Neither thread waits for the other. A
`uiman.x` that touches the interface is a one-line wrapper around `x_ui`:
`SEND` copies the arguments into a message and returns; `ASK` yields the
task until the answer comes back as a message (`src/lua/uicall.c`). The
interface runs `x_ui` on a lua_State of its own that holds only the copied
values. C never calls Lua and waits: where Lua may take a part's place
(`src/core/registry.h`), C asks by message and goes on when the answer
comes. A handler of Lua's is a field of a library table (`utils.ocr_eng`,
`store.calibre`); `src/lua/handler.c` keeps it, runs it as a task once
per call the part lists, and hands the results to the part's answer, a
C function beside the part (`src/lua/l_ocr.c`, `src/lua/l_library.c`).

## Reentrancy

Code here runs on several threads (see above) and, within the Lua thread,
in tasks that take turns where they wait.

**C**

- No hidden shared state. A function that returns text writes into its
  caller's buffer. `key_hint(c)` and `ctx_hint(p, a)` are macros that give
  each call its own buffer (`key_hint_in(buf, n, c)` for a buffer you keep).
  Use `errstr(err)` instead of `strerror`, and `strtok_r`: workers run at
  once. A message built for a caller is allocated and freed by that caller.
- State belongs to one thread. Another thread reaches it by message, or
  reads a copy: the lua_State keeps a copy of the settings in its registry,
  which the store keeps current by message.
- A worker job (`uv_queue_work`) touches only what it was given and what it
  opens itself, including its own SQLite connections. Its result is
  delivered in the after-callback, on the loop that queued it, and the
  waiting task is woken from there (`sched_end_wait`, `sched_wake`).

**Lua**

- Tasks give way only where they wait (`src/lua/sched.h`): between two
  waits, a task's reads and writes of shared state are one step for the
  others. A task that waits in the middle of an update (a test, then a
  wait, then a write) owns what it updates across the wait, by a flag it
  sets before waiting.
- A task that runs 2 s without waiting gets a hook, installed by a signal:
  each run arms a timer that sends it to the thread running Lua, and a run
  that waits sooner disarms it (`src/lua/sched.c`), with the interface or
  without. The hook reports the task, and stops it once cancelled, by
  yielding, which no pcall catches. No hook runs otherwise: a count hook
  makes every Lua instruction about twice as slow. `:cancel` reaches a
  running task by the same signal, sent by the interface thread
  (`src/lua/bridge.c`), since a task that runs reads no message. `coroutine.resume` and `coroutine.wrap` are the
  scheduler's own (as Lua's otherwise), so the hook goes on a coroutine the
  task resumed, and a cancelled task yields up through each resume.
  `:tasks` shows the list the scheduler sent at its last change, and the
  running task's time, without asking the Lua thread.
- Code that may run again while it waits takes its values once, at its
  start, in `<const>` locals (`setman.get`), and passes them down: the
  functions it calls take them as arguments.
- A resource lives on the stack of the task that opened it, in a `<close>`
  variable. A request C hands a task to answer (`src/lua/reply.c`) is one:
  closed unanswered, it fails the request, so C never waits for an answer
  that cannot come.

**Testing it**

A test for a race between threads must hold the window open: otherwise
the test passes whether or not the fix is in. `./configure
--sanitize=thread` builds with ThreadSanitizer for the C side. TSan holds
a signal back until the thread calls into the C library (allocating
counts), so under TSan a task that computes without allocating is neither
reported nor stopped, and `test/tasks.py` fails.

## The index

The index is one SQLite file per library (WAL). Most of it either mirrors
calibre's `metadata.db` or holds what was read from the files. When
`metadata.db` changes, only the books calibre marked changed (its
`last_modified`) are copied again, along with the books it added or
removed, and the tables of names are replaced. Every book is copied again
when the copy's SQL changes (`MIRROR_VERSION`, `src/db/mirror.c`), when the
library moves, when calibre's custom columns change, or on `:reload`. From
the files, the index holds their outcomes and their lines (the only
stored text), and a contentless full-text row per paragraph. A new version
of its tables (`SCHEMA_VERSION`, `src/db/db.c`) drops all that and reads
again; `staged` and `kv` stay.

Three files beside the index hold what must outlive it (`src/db/db.c`;
each can be put elsewhere with its `path.*` setting):
`<index>.journal.db` holds every operation on the library through its
lifecycle, with where each value came from, `<index>.custom.db` holds
your own fields, and `<index>.wit.db` the wits waiting for review, which
`lua/wit.lua` writes through `sql`. Online answers are kept for every
library in `net.db` (`lua/net/service.lua`). Staged files get rows in the mirror tables under negative
ids (`src/db/stage.c`), which lets the list, the filters and the API treat
them as books.

lulibre opens `metadata.db` read-only. Every change to a book goes through
`calibredb`, or a store of Lua's in its place.
