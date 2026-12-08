# Changelog

Versions follow [semantic versioning](https://semver.org). The version is set in `src/version.h`.

## In development

- Review actions follow the panel supplying the preview. Library and preview shortcuts only match when their destination is available.
- The generated Lua reference covers public modules and links to the native API guide.

- Review rechecks selected live values before submitting an approved stale write. Pending clears preserve books removed and added back during confirmation or writing.
- Library field completion offers related-book and library values. Completing a list item preserves preceding items and add/remove operators.
- Review refreshes rebuild the books affected by a proposal or record change and send changed row ranges to the panel.
- Fixed a pager diagnostic that corrupted the tab bar under UBSan.
- Restored watchdog reporting and cancellation in ThreadSanitizer builds.

## 0.4.0

**0.4.0-pre-alpha**

- Made review acceptance independent. Other reviews supply explicit alternatives without populating empty proposal fields or inheriting decisions. Writes submit only the current review's decisions.
- Added selected-field and identifier stale-book clearing, both enabled by default, and book-level stale write/clear choices across a pending batch. Cleared and completed books reject late results.
- Added configurable FIFO history of accepted and manual values per book and field, including native edit completion. Discarding reviews deletes proposals while preserving bounded acceptance history.

- Clarified proposal controls for network access, cached sources, display scores and automatic acceptance. Documented how earlier accepted choices persist across proposal runs.

- Restored Review field completion from proposals, related books and library values. List fields complete individual items, and uncommon library values remain available.
- Direct `:edit` writes target the focused panel book.
- Added task names, parent ids, wait reasons, deadlines and recent results to `:tasks`. Inspection works while Lua is busy. Named tasks log their start and result; proposal phases and metadata workers identify their work.

- Restored Review Enter editing, c clearing and reject hints. Enforced Library command ownership at execution and prompt entry, including rebound commands and Library pickers.
- Restored focus to the dialog's opening pane after closing a docked dialog; navigation and inherited Review actions no longer diverge after choosing sources.
- Added advancing field/book acceptance and transactional A bulk acceptance; f/F now select displayed provenance without making decisions. Rejected and completed written items leave pending Review, restoring selection to the next book header.
- Added individual metadata source selection and readiness to proposal/additional-source dialogs, filtering cached records as well as requests. Fixed local services without a network counterpart being skipped offline. Article/chapters and repository venues no longer become book publisher/series proposals.
- Reserved stable, divided task/error/warning counter sections with five-digit minimum widths that grow without shrinking.

- Added persistent Library, Review, Sync and Configuration workspaces with independent navigation and preview state. Sync follows staged files through the shared review workflow. Library marks do not leak into review command selections.
- Persisted first-visible-proposal arrival order, appended new books without reordering existing books, and loaded subsequent batches automatically near the viewport end. Whole-review actions include unloaded books; captured membership is written in bulk.
- Moved review identity and complete-scope book/decision/proposal/field counts into the contextual status bar. Added monochrome proposal/field and global task/error/warning icons. Removed the review’s loading explanation row and database ids/count prose from author-title headers.

- Restored review information and page passages above the field list, beside a single preview (60/40 above, about 30% below). Added evidence-page navigation on `i` and expanded live identifier rows. Moved next-group loading to Alt+n so brackets always page the preview.
- Unified normal key sequence matching across panels, forms, preview, console and pager. Normal bindings are available across a view, auxiliary panes inherit screen actions and the selected book, and local navigation, prompt input and explicit custom-panel restrictions retain precedence.

- Bulk-loaded review memberships, candidates and shared choices instead of querying each field separately. Saved and active reviews load configurable groups (`review_batch`, default 25); proposal work and provider request batches proceed independently. Reused evidence caches and live values while constructing rows.
- Fixed Alt bindings with legacy terminal escape codes and preserved shifted Alt letter case.
- Added book-heading proposal/field counts, pending-source indicators and unvisited-arrival counts. Added Alt+x/Alt+X for proposed-field expansion and `review_expand` policies `never`, `all`, `proposals` and `arrival`, preserving selection and manual expansion choices.

- Opened interactive proposal review before local preparation. Dataset scans cover the captured selection once. Review progress reports local and source readiness, with cancellation independent of closing the panel.
- Kept book/field rows and displayed alternatives stable as sources arrive. Late witnesses append without replacing accepted choices; expansion includes live fields and remembers the cursor. Restored page-evidence badges and added a separate alternative counter alongside confidence and review provenance.

- Made dataset adoption replace its canonical link atomically. Staging, symlink or rename failures leave the existing dataset intact, and non-regular sources are rejected. Documented reuse of existing and dated downloads, cache locations and freshness behavior without automatic directory discovery.

- Validated arXiv Atom responses with LuaExpat before caching: malformed XML, error feeds, incomplete result lists and unexpected identifiers remain retryable failures. Cached entries carry their namespaces, and versioned/unversioned identifiers, numeric entities and CDATA are read consistently. Legacy cached fragments remain readable.
- Added the `luaexpat` runtime rock for online arXiv parsing. Its absence is reported before sending a request; other metadata services remain available.

- Restored Crossref DOI and Open Library requests in batches of up to 20 identifiers, with separate cache records for each key. Crossref DOIs containing commas or whitespace use the single-record endpoint directly; incomplete or inconsistent batch replies are rejected without fallback requests.
- Validated JSON metadata replies before caching them. Broken Crossref title and zbMATH responses no longer become missing records, and mismatched identities, invalid envelopes and unreadable records remain retryable failures. Genuine missing-record responses and provider pauses retain their existing behavior.

- Fixed concurrent first opens of the metadata cache by retrying SQLite lock contention while enabling WAL.
- Persisted service pacing and requested pauses across process/script restarts, including HTTP-date Retry-After. Processes sharing a cache coordinate requests by rate group; Crossref DOI and title paths share a group. Waiting requests recheck cached answers before sending.
- Fixed service-worker cancellation and setup failures stranding queued callers, and a new request replacing a failed result before older callers resumed. Invalid callback result maps and empty answer strings are rejected without caching them as missing records.

- Restored `lulibre datasets` and `make datasets`: list, choose downloads, fetch named datasets or adopt existing files without opening a library. Blank input fetches nothing; invalid names are checked before downloading and failed operations return failure. Fresh and relative dataset directories are supported.

- Fixed panel key routing so shared prefixes cannot execute unlisted commands or function bindings. Help, console and window utilities remain reachable, screen actions retain precedence, and dead prefixes return movement to the focused panel. Review permits preview and yank commands through the same policy.

- Restored Lua API coverage for systemd integration, module exposure, iterator operations and case conversion. Added a native API inventory, panel method contracts and missing setting descriptions.
- Made API builds discover tools through recipe-local LuaRocks paths, with an explicit isolated documentation toolchain and preserved LDoc overrides. Builds now fail on warnings, unrendered Markdown, missing API entries and broken local links; the documentation site runs the same checks.

- Changed reviews to share one accepted choice per book and field while retaining each review's contributions and provenance. Manual edits in review create shared pending candidates; edits elsewhere affect the live record.
- Added confirmed writes, selecting and writing this review's suggestions, changed-value indicators, and dropping or regenerating stale contributions using saved generation choices.
- Fixed pending choices and newly generated contributions being removed by completion of an older write. Captured review destinations survive switching views; cancelled enrichment children settle their parent.
- Migrated saved marks to shared choices without deleting alternatives. Conflicting old marks select the most recently opened review, then newest candidate, because old databases did not record acceptance order.

- Removed internal design-document references from the generated Lua API documentation.

- Added a tmux guide covering image-enabled builds and notcurses startup parsing.

- Fixed review selection and viewport movement when proposal rows arrive. Panel actions identify the displayed item and content; refreshes no longer evict queued actions. Evidence reads run separately and obsolete answers are discarded.
- Fixed cycling alternatives losing the chosen value after reranking, and accepting an edited alternative clearing the edit.

\* 0.4.0-pre-alpha includes every change made for 0.3.0, which was not released.

- Added saved reviews. A review keeps its own proposals and marks, and can be named, reopened, discarded and added to. `a`, `e` and `r` only mark; `w` writes what is marked as one batch; `:review deep` shows what a review otherwise hides.
- Changed `:propose` to keep what it works out from a file, so a new online answer or a changed setting only ranks again. Each value is scored on its own, and review names the reading it came from.
- Changed `:propose` to compare an online record with the file's pages before trusting it, and to tell a file's own identifiers from those it cites. The thresholds are settings.
- Added the `pages` grammar, which reads cover sheets, cataloguing blocks, copyright lines, series and journal headings, and made `front` an example.
- Changed a grammar with a group to run only for books of that group.
- Added zbMATH and OpenAlex as sources, and `:enrich titles`, which looks by title for books with no identifier.
- Added datasets on this machine: `:datasets`, `:enrich offline`. What a dataset has isn't asked of the service.
- Added `:verify` (with `written` and `junk`), `:rewrite` (`titlecase`, `notation`, `authors`, `tags`, `levels`, `clear`) and `:capture`.
- Added `:sync` (with `beside` and a folder), `:change`, `:enrich -i` and `:propose -i`. `y` in a review writes and adds its sync folder files.
- Added `:remove`, with undo from calibre's recycle bin; `:embed`; `:columns`; and `:offline`, which lists, cancels, retries and restarts for what waits for the library.
- Changed `:dupes` and `:orphans` to screens that can act. `ls` still prints.
- Changed the journal to log what changes in calibre outside lulibre. Added `:history`, `:snapshot` and `:rollback`.
- Added `yb` and `yk`, `:browse`, and the Configuration tab with `:config`, `:units` and `server_stop` and `server_start`.
- Added `:new`: one of each screen is open at a time, and `:new COMMAND` opens another.
- Added `store.add` and `store.remove`: one call for many books, the journal and undo inside it. Added `store.drop` and `store.set_aside`. `store.command` says when it may run and gives back what the command printed. `uiman.form` takes `sections` for a dialog.
- Fixed `store.command` crashing lulibre when the command had run.
- Changed the command line to take precedence over settings in init.lua. A setting changed while lulibre runs replaces the command line's value.
- Changed a start with no library set to ask on a terminal, for that run. Answers are not kept unless written with `w` in the Configuration tab.
- Added `lulib.opt`, the settings as a table: assigning a setting sets it, reading one gets its value.
- Changed lulibre-setup to write settings to `lua/config/options.lua` instead of init.lua, and added **Write options.lua** to its screen, which installs nothing.
- Added `w` and `a` to the Configuration tab, and `:config write [all]`: the settings go to options.lua, and init.lua is created with `require "config.options"`, or gets that line.
- Fixed quitting during indexing waiting for every OCR already started, for minutes on a frozen screen. The terminal comes back first, and OCR stops.
- Fixed the list, the preview and `:sync DIR` waiting behind OCR. Each tesseract now uses one thread, and the indexer leaves workers free.
- Fixed the indexer holding the database's write lock while no file finished, which could make reading calibre's records fail.
- Fixed files brought in during indexing, such as a sync folder's, not being read until the next change.

## 0.2.1

- Fixed scanned cataloguing blocks whose hyphens read as middle dots or other dashes. Previously the author's heading, with its dates, was taken as the start of the title. Now the heading is read as the author.
- Fixed an edition statement under a title being proposed as an author.

**0.2.1-beta.1**
- Added `lulibre-dev-1.rockspec` and `make rocks`, which installs lulibre's Lua dependencies into the user-level luarocks tree.
- Added `pixi.toml`, which provides lulibre's run-time dependencies through pixi.
- Added `lulibre-setup`, a setup screen built beside lulibre. Basic: user or system level, pixi or not, the library, the content server; the password file is picked from a file browser and checked for its owner and mode. Advanced: the install prefix, luv, and the rest of lulibre's options. The choices are kept in `setup.conf` between runs. Install now runs `setup/install.sh` in the terminal, each command shown first, with sudo only for a system-level install; init.lua gets the chosen values, and the file as it was stays in init.lua.bak.
- Changed an installed lulibre to read its files from beside the binary (`<prefix>/share/lulibre`), so one build installs under any prefix.
- Changed lulibre's search path to leave Lua's own places as Lua and the environment set them. Previously `~/.luarocks` was searched ahead of `LUA_PATH_5_5` and `LUA_CPATH_5_5`, so a module there was used in place of the one the environment named, pixi's environment included. Now a prefix of modules is searched first when the option `mod_tree` names it, for luv too.
- Changed the option `rocks_tree` to `mod_tree`, a prefix of Lua modules, searched before any other place and ignored in a pixi environment. `rocks_install` installs into it with `luarocks --tree`.
- Changed the `?` help heading over edit, change, propose, enrich, review and the commands beside them from "Changing what a book says" to "Editing metadata, proposing and reviewing".
- Fixed a value set in the configuration window having no effect when init.lua sets that option on two lines. Previously the value was written to the first line and the later line kept setting the option. Now the value is written to the last line, the one that takes effect.

## 0.2.0

**0.2.0**
- Changed the Keith Conrad, Stacks project and Handbook of Algebra grammars from built-in grammars to examples in `examples/grammars/`, installed under `share/lulibre/examples/grammars/`. They're no longer loaded by default. To use one, copy it to `~/.config/lulibre/lua/grammars/` and add `require "grammars.keith-conrad"` (or the example's name) to init.lua. The numbered-chapter grammar stays built in.
- Fixed background work being abandoned at exit. Previously, quitting while a script waited on a database copy, a file checksum or document metadata stopped that work after 1.5 seconds. Now lulibre exits once the work finishes: a database copy being restored completes, and the script's temporary files are deleted.
- Fixed the interface freezing for up to 5 seconds per statement while another connection held the index's write lock. The indexer now keeps extracted text in memory until the lock is free, and re-reading calibre's database (`:reload`, the 2-second check, `lulibre.reload()`) runs on the script thread.
- Added `close()` to `lulibre.counter()`, also usable as `local c <close> = ...`, to free its memory immediately; Lua's garbage collector does not count that memory. `learn.work` closes the census it creates.
- Removed the C module probe added in 0.2.0-alpha.2. `require` loads C modules as standard Lua does: a module built for another Lua version fails with Lua's error ("version mismatch", "undefined symbol") or crashes lulibre. `cmodules.cache` and `cprobe.lua` in the data folder are no longer used and can be deleted.
- Added experimental title-page parsing by line role. A line matching a known series name, built in or already used in the library, is proposed as the series instead of the title. Lines below it are assigned by position: a name at the start or end of the title block becomes the author, a title split over two lines is joined, and on a page set in one type size the name may be larger than the title ("Classics in Mathematics / Roger C. Lyndon • Paul E. Schupp / Combinatorial Group Theory"). A series' own page (editors, list of titles) yields no title or authors. These rules may be replaced in 0.3.
- Changed catalogue titles (Open Library, zbMATH, CrossRef, ...) for books in English or with no language set to title case, keeping the title page's spelling of each word: "The analysis of linear partial differential operators" is proposed as "The Analysis of Linear Partial Differential Operators". Words printed in capitals on the page follow title case's rules for capitals, so SL2 and PDE are kept.
- Changed interface text containing "here" to name the place: "local sources" in the propose-review and lookup dialogs, "on this machine" for datasets (`:datasets`, `lulibre datasets`), "in this view" in review, "in the library". The first help heading is "Getting started".
- Changed mark and unmark messages to give the number of books affected. Previously `\ Space` displayed "0 marked"; now it displays "12 unmarked". Unmarking some of the marked books gives the number unmarked and the number still marked; marking, or unmarking one book, gives the total now marked.
- Changed confidence for values parsed from a book's pages. A plain title-page reading (largest lines, names below them) is 0.75, up from 0.55, so it appears in review under the default `propose_min` and fills empty fields. It replaces an existing value only with a by-line (now 0.9), a first-line title (0.8), or a name repeated in the front pages. Agreement between sources raises a plain reading to at most 0.79. Thesis covers, a DOI on the page, series lines, received and dated lines, and publishers from copyright lines or journal headers are each 0.05 higher. Dates from received and dated lines and from copyright lines stay under 0.8, so they only fill an empty date.
- Changed the API reference and guides to plain wording. Each function description begins with what the function does, lists and code examples render correctly, the reference groups its modules into seven sections, and every page links back to the manual.

**0.2.0-beta.1**
- Added `propose_min` (default 60%). Proposals below it are kept, but hidden from review, left out of the pending count, and not matched by `is:proposed`; each summary gives the number hidden. Lowering it displays them. When a new value is proposed for the same field, hidden proposals are dropped (`propose_held = "keep"` retains them).
- Changed learned subjects to off by default, with lower confidence. `subject_learned` is renamed `learned_tags` (default `off`, was `suggest`), with its own threshold, `learned_tags_min` (20%). A learned subject's confidence is halved and capped at 0.3 from phrases and 0.35 from shared references, down from 0.6 and 0.7.
- Changed `:enrich` to discard a record whose year or publisher contradicts the book's pages, as parsed from a cataloguing block, copyright line, series page, cover sheet, journal header or grammar. A record for another edition or work proposes nothing, and an ISBN not printed in the book is proposed for removal. The latest year on a copyright line, including one on a series page, is taken as the edition's year.
- Added DOI, year and publisher for Handbook of Algebra chapters with no DOI in the example Handbook of Algebra grammar, taken from the PII in the file's title or in the first page's footer.
- Added parsing of cover sheets with one label per line (university repositories, eScholarship): title, authors, publisher or journal, date, DOI.
- Fixed JSTOR cover sheets headed with the journal's name having that name prepended to the title.
- Fixed a cataloguing block's series being taken from the binding note after an ISBN ("(paperback : alkaline paper)", "(hardback)") or from a subject heading's qualifier ("Rings (Algebra)").
- Added word movement in text fields, the `:` and `/` prompts and pickers: Ctrl or Alt with Left or Right moves one word, like `b` and `w`.
- Changed screens to one instance each. Opening review, duplicates, orphans, the edit form, help or any other screen while it is open switches to it and displays a message, instead of opening a second copy with a second context panel. `:new review` opens another.
- Fixed `3` (or `gC`) followed quickly by `q` reopening the configuration window after it closed. The open check ran when the script reached it, after the `q`; it now runs when the key is pressed (`source config`).
- Fixed a crash on `:split` with a panel focused. A message now states that a panel can't be split.
- Changed options with two values to `true` and `false`, read in Lua as booleans: `server_hook`, `backup_metadata`, `weigh_sources`, `pixi_deps`, `rocks_install`. `"on"` and `"off"` are still accepted, so existing init.lua settings keep working.
- Fixed `server_hook = "on"` writing a lulibre.service with no `[Install]` section, so enabling it had no effect and it never ran before the server.
- Fixed every command creating or removing lulibre's systemd units according to its own options: `lulibre units` (meant only to display them), `lulibre run`, and `lulibre offline` as run by lulibre.service. A command started with different options (another init.lua, `-C`) could remove the units the interface had created. Only the interface manages them now.
- Fixed truncation on the bottom line and in the pager. Questions were cut at half the screen width, along with their "[y/N]" choices; messages were cut to one line; the pager (help, `lulibre.show` output) cut each line at the window's width. The bottom line now grows to fit, up to a third of the screen, and the pager wraps lines.
- Added `/` search, with `n` and `N`, in every panel (configuration, review, duplicates, ...).
- Added `Space` on an orphans heading to set the action of every row under it, for example removing all records with no file.
- Changed duplicates, orphans and the edit form to display context beside the list, as review does (`i` hides it): copies side by side, a record next to the book that holds its file, page evidence for each field, or for several books the values they share and where they differ.
- Fixed the edit form, opened from duplicates or orphans, previewing the book under the list's cursor instead of the book being edited. The preview pane now stays on the panel's book, including while the cursor is in the preview pane; for several books it displays the number selected. `i` in the edit form toggles the context panel; Enter and `e` still edit a field.
- Fixed the edit form for several books displaying "(N different values)", with N the number of books, for every field they didn't all share. It now lists the values, most common first, with a count for each ("Sam Poe (2) · Ann Lee (1)"), or the number of values when there are more than three.
- Changed systemd unit management to three options, applied automatically: `server_hook = "on"` installs and enables `lulibre.service`; `opf_writer = "server"` adds the launcher's drop-in, now `lulibre-opf-writer.conf` (replacing `lulibre-opf.conf`); `server_restart_at = "HH:MM"` restarts the server daily. User units are updated when the interface starts and when an option changes in the configuration window; system units through sudo in the terminal, after a prompt. `lulibre server-unit` is renamed `lulibre units [apply]` (`:units`).
- Added `lulibre.in_terminal(argv)`.
- Fixed "Restart now" (`:offline restart`) with `lulibre.service` installed making two copies of calibre's database per restart, one by the restart and one by the service the restart started. The extra copy pushed an older one out of `backup_keep`, and calibre wrote the opf files twice. The service now leaves both to the restart.
- Fixed the kitty keyboard protocol's flags (kitty, foot, ghostty, alacritty, WezTerm; not in tmux) staying set on the alternate screen when lulibre handed over the terminal. The next program there (the editor `E` opens, or `less`, `vi` or `nano` after lulibre exits) could receive every key as an escape code. The flags are now reset before the handover.
- Fixed two tasks verifying the same book at once using a half-built cache entry. The second task could report a title's phrase as missing from the pages (`verify.phrase`) or an identifier as belonging to another work (`verify.ident`). Each entry is now complete before it is stored.
- Fixed books with several files being parsed from different files. Verification used the best file (a PDF first), while the line data (`verify.headline`), `lulibre.text`, OCR and the preview pane used the file with the lowest id. All now use the same file (`DB_BOOK_FILE_ORDER`), and `lulibre.files` lists it first.
- Changed `lulibre.doc_metadata`, when called from a task, to open the file on a worker thread instead of with MuPDF on the Lua thread.
- Fixed the tab keys `1`, `2` and `3` doing nothing in review and other panel screens. They now switch to the library, the sync folder or the configuration, and the open screen is restored on return.
- Changed the summaries of proposing scripts to sentences that give the next step: "No new proposals for the selected book. 300 proposals wait. Press gr to review." (`proposals.to_review`, replaceable). Previously: "0 proposals for 0 of 1 book; gr goes through them".
- Changed the configuration window to stop prompting, when it opens, for options missing from init.lua; `a` adds them (`config_add_core` and `config_add_scripts` default to `never`).
- Added `config_add_as`: options are added to init.lua commented out with their defaults (the default), or set to them.
- Fixed shifted symbols under the kitty keyboard protocol (ghostty, kitty; not in tmux): `:` arrived as `;`, `?` as `/`, `&` as `7`, so the command line wouldn't open and typed text lost its symbols. Each key now produces the character typed.
- Changed arXiv's cs.CL (Computation and Language) to map to `linguistics/computational` instead of `cs/nlp`. The phrase "computational linguistics" in a book maps there too. Existing tags and proposals are unchanged.
- Added a console message at start, with a pointer on the message line, when a file of yours replaces a bundled one (a module in `~/.config/lulibre/lua/` or a script in `scripts/` with the same name). It appears once per file, and again when the bundled file changes, since an update may fix something your copy lacks.

**0.2.0-alpha.3**
- Added `:backup check` (and `lulibre backup check`): a read-only SQLite integrity check of calibre's database, safe while the server runs. Each new copy is checked, the list marks copies that fail, and pruning keeps the newest copy that passed.
- Added `:backup restore N`. It first lists how the copy differs from the current database: books removed and added since, books changed (with a count per field), and folders calibre renamed since. After confirmation, the copy is restored once nothing has the library open (`:offline`), and after a copy of the current database is made. Records point to the folders as they are now, each book that differs is marked to have its metadata.opf rewritten, and no ID of a book added since is reused. `:backup compare N` lists the differences only.
- Changed startup with a damaged calibre database: lulibre warns and continues with the library as last mirrored, so a copy can be restored. Previously it didn't start.
- Changed `:backup` into a bundled script, so it also runs without the interface (`lulibre backup`).
- Changed options set to nil (`lulibre.o.pages = nil`, or a script's `lulibre.cfg.NS.NAME = nil`) to reset to their defaults instead of raising an error.
- Changed module and script loading to skip the current directory. A build run from its source tree no longer falls back on the installed lulibre's files, where a module renamed in the tree was loaded out of date.
- Fixed undefined behaviour when the list was regrouped with a filter that matched nothing.
- Fixed publication dates being written at midnight UTC, which calibre displays as the previous day west of Greenwich. Dates are now written at noon UTC. Dates written before are unchanged.
- Added `contrib/calibre-server-opf.py`, a launcher that runs calibre's content server together with calibre's own metadata backup, keeping each book's metadata.opf current as calibre's desktop app does. `lulibre server-unit` locates the systemd unit that runs calibre-server and modifies it with a drop-in (`apply`, `remove`); for a system unit or a hardened one it displays the change instead. calibre's example unit, with the change, is installed under `share/lulibre/systemd/`. `:backup` reports what keeps the opf files current and how many are behind. The launcher depends on calibre's internals: after a calibre update, check its log to confirm the backup runs.
- Added opf file writes with a plain content server: each time the server stops (`lulibre offline`, which `lulibre.service` runs before each start), and right after lulibre changes the library folder directly (`backup_metadata`).
- Added waiting while calibre's desktop app is open. Direct changes to the library folder, moving a stray file aside, and changes queued for a stopped server are held until the app closes. The status line displays the wait.
- Fixed concurrent tasks sending two requests to one online service at once, key hints in long messages displaying another command's key, and shared caches being read half-built.
- Added `lulibre.claim(t, key)`, an atomic test-and-set for scripts.
- Fixed adding a calibre column without a content server reporting a wait for the server to stop. The column is now added immediately when nothing has the library open; with calibre's desktop app open, the message names the app (`lulibre.calibre` reports which program is running).
- Fixed an error in a luv callback leaving `lulibre run` exiting with status 0.
- Added a start timeout to `lulibre.service`, so a script that never ends can't block the content server from starting.

**0.2.0-alpha.2**
- Added calibre columns for custom fields. `:custom column add NAME` creates the column in calibre; from then on every change to the field is also written to calibre, and `:custom push NAME` copies the existing values. `:custom column remove NAME` removes any calibre column, while lulibre keeps its own values. The preview pane lists a book's custom fields that calibre lacks or holds differently, and `:custom` reports the same for each field. `:run columns` does this for #partof, #part and #parts.
- Added copies of calibre's database in lulibre's data folder (`~/.local/share/lulibre/backups/`), made before the content server starts according to `backup_restart`: `always` (the default), `next` (once, until set to `next` again), `never`, or a number of days. `backup_keep` copies are kept (5). The first change of a session prompts for a copy when the newest is older than `backup_max_age` days (7; `backup_too_old = false` turns the prompt off). Before a column is added or removed, each changed book's metadata.opf is written (`backup_metadata`), since otherwise only calibre's desktop app writes them. `:backup` lists the copies, `:backup now` makes one, and `:backup next` (or `always`, `never`, DAYS) sets the schedule.
- Added a queue for changes calibre only makes with the content server stopped: adding a column, and calibredb's add_custom_column, remove_custom_column, restore_database, check_library, backup_metadata and catalog. A prompt offers to restart now or later. Queued changes run before the next server start through `lulibre.service`, a systemd user unit installed under `share/lulibre/systemd/`; immediately through `server_stop` and `server_start`; or by hand with `lulibre offline`. `:offline` lists the queue.
- Changed the keys for panels and windows. `Tab` moves to the panels (review, the edit form, the browse column, ...): from the list or a preview pane to the last panel used, and from a panel to the next; `<S-Tab>` moves back. `<C-w>w` (and the new `<C-w>W`) and `<C-w>h` `j` `k` `l` move between windows only: the list, the preview panes and the console. `Esc` in a panel returns to the window it was entered from and leaves the panel open; `q` closes it; in dialogs (the edit form, prompts) `Esc` still closes. The commands are `:focus panel [prev]` and `:focus back`; the panel action `back` can be rebound.
- Added Unicode mathematics in proposed titles: SL₂(ℤ), GLₙ(ℚₚ), 𝔽ₚ[T], ℤ/pᵃℤ, X³ − 5. The PDF parser marks each line's mathematics from its fonts and from smaller raised or lowered type, restoring scripts lost from the plain text; arXiv's TeX is converted; a glossary converts plain titles (SL2(Z), GLn(Qp), over Q) where they have only one reading. `:notation [filter]` proposes converted titles for the selected books. Title case leaves formulas alone (p-adic is kept). Search matches plain letters: `SL2` matches SL₂(ℤ). The option `math_notation` is `unicode` or `off`.
- Added page-evidence marks for each proposal in review, compared with the current value: `●` the pages contain it and not the current value (or it adds to the current value), `=` both, `◐` part of it, `·` undetermined, `○` neither, `✗` the current value and not this one. Dates (the year), publishers and series are now matched against the pages too, besides titles, authors and identifiers. The context panel states the result in words. Books whose proposals have the strongest page support are listed first: `review_sort` defaults to `evidence`, and `s` cycles to confidence, most disputed, and id. With one row per field, the alternative with the strongest page support is listed first.
- Changed the configuration window into a tab: `3 Configuration` in the bar along the top, which is now always displayed (`2 Sync folder` appears once a sync folder is set). `3`, `gC`, `:config` or a click opens it full-screen in place of the list and preview; `1`, `2` or their tabs return. The description of the option under the cursor is displayed below it.
- Changed `r` in review to reject only that proposal, so a later run can propose the value again. `N` rejects permanently: that value is not proposed again for that book and field unless `--over` is given. `review_reject = "always"` restores the old `r`. Earlier rejections no longer block anything, so a value they excluded, such as an author a grammar parses from the title page, can be proposed again.
- Fixed Open Library records with the series after a blank line below the title ("Local Fields", blank lines, "Graduate Texts in Mathematics") being proposed whole as the title. Text after the blank line is now the series, and only comments keep line breaks.
- Fixed OCR replacing a page's text regardless of its quality, so a readable title page could come back empty. OCR now runs only on pages with little or garbled text, and replaces the text only with a better reading. In a garbled file every indexed page is OCRed, not only the first `ocr_pages`.
- Changed text measurement to record each file's garbled share (characters no font could map; a run of them counts once), and `is:needsocr` now uses it: little text, more than 4% unreadable, or almost no words (quality below 0.2). The share of words alone misclassified files: mathematics has few long words, so short typeset handouts were classed as scans. `:run reread` measures every file again (`lulibre.text_measure`).
- Fixed Roman numerals that a catalogue put in title case ("Lectures in Abstract Algebra: Ii. Linear Algebra", from Open Library). They are restored to capitals in titles.
- Added LPeg patterns in grammars, per line (`peg = ...`) or over the opening lines, when LPeg is installed (`lulibre.features` lists it).
- Added a C module probe: each C module is loaded once in a child process before use, and refused with a message if that process crashes, because a module built for another Lua version crashed lulibre when a script required it. `rocks_tree` is searched before the default paths. (The probe is removed in 0.2.0.)
- Added grammars of publications (`lulibre.grammars`): rules for how a type of document lays out its opening lines and what follows them. Example grammars are included for expository handouts (Keith Conrad's), Stacks project chapters (in the order of its Makefile), Elsevier's Handbook of Algebra (volume and position by DOI), and chapters numbered in very large type. `:run grammars [--apply]` runs them, and `:propose` proposes their titles and authors. Define your own in init.lua.
- Added custom fields (`:custom`): your own metadata, stored in lulibre's database next to the index without modifying calibre's, and named like calibre's custom columns (`#partof`). They are edited, proposed, reviewed, journaled, undone and rolled back like any other field, displayed in the preview pane, and usable in filters (`#partof:handbook`, `has:#partof`).
- Added parts of a whole as the custom fields `#partof`, `#part` and `#parts`: the filter `is:part`, and `:parts`, which lists each whole with its parts in order and the missing ones.
- Added the configuration window (`gC`, `:config`): every option with its value, its default, the init.lua line that sets it, and its description. Changing a value there writes init.lua, after saving `init.lua.bak`. `E` opens init.lua in `$EDITOR` (vim, vi) and reloads it on exit. Options missing from init.lua can be added, commented out with their defaults (`config_add_core`, `config_add_scripts`), with full help, values only, or no comment (`config_comments`).
- Added options for scripts: `lulibre.option(ns, {...})`, set in init.lua as `lulibre.cfg.ns.name`. init.lua's value overrides the script's default.
- Added `:run reread`: it extracts garbled pages again with poppler's pdftotext, or shifts back shifted characters ("zkdw" for "what"), and lists the files that still need OCR (`text_fallback`). Garbled text now lowers a file's quality score, so `is:needsocr` matches it.
- Added OCR text layers written into the PDF (`ocr_write = replace | keep`, using ocrmypdf), with the original kept in `ocr_originals` outside the library; undo restores it. `:ocr --write`.
- Added `:features`, which lists the programs each feature needs. With `pixi_deps = "on"`, lulibre can install them into a pixi environment of its own after a prompt; `rocks_tree` and `rocks_install` do the same for Lua modules. All are off by default.
- Added one row per field in review, showing the highest-confidence proposal, with `2/3` when there are others: `o` steps to the next source, `O` switches to the next type of source for that field across the view, and `m` toggles a row per proposal (`review_rows`).
- Added a context panel in the list's place while review is open, for the proposal under the cursor: the source record (for an identifier, the record it resolves to), the page evidence for the value, and other sources' values. `i` hides it; the option is `review_context`; the function can be replaced as `require("lulibre.ui.review").context`.
- Added the snapshot browser (`gz`, `:snapshots`), which displays in the list's place what restoring each snapshot would change; restore, take, retire.
- Added `:run arxiv-titles`, which matches titles to arXiv numbers in the local arXiv snapshot, accepting a paper only when its title and authors appear in the pages.
- Added panels in the list's window (`side = "main"`).
- Added verification of every record `:enrich` retrieves against the book's pages (`lulibre.verify`). A record whose title and authors are both absent from the pages belongs to another work and is discarded. A record for a larger work the file belongs to (a 40-page chapter against a 404-page edition) contributes no title, authors or identifiers. A title absent from the pages is not proposed; a title or authors partly present are proposed at 0.6. A title search's result must have its title in the pages. Where the file couldn't be parsed, records are proposed 0.2 lower.
- Added `:verify [filter]`, which checks the library against its files and changes nothing, and `:run recheck`, which goes through lulibre's earlier writes and, using the pages, restores titles and authors a record replaced and removes identifiers of cited or other works (`--propose` for review, `--apply` after a snapshot). Values typed by hand are never changed.
- Added identifiers from a file's embedded metadata (PDF XMP and Info, an EPUB's package), proposed at 0.9. `lulibre.doc_metadata` returns them.
- Added CrossRef subtitles ("MATLAB Deep Learning: With Machine Learning, ...") and page ranges, and Open Library page counts, used to distinguish a chapter from its book. Records cached earlier have no subtitle until they are queried again.
- Fixed DOIs containing parentheses (Elsevier's "10.1016/S1570-7954(96)80014-3") being cut at the first one.
- Added snapshots. `:snapshot NAME` marks a point in the change journal, and `:rollback SNAP` returns the library to it: lulibre's changes since are undone, changes made outside lulibre are kept (unless `--exact`), books added from the sync folder since go back to how they arrived (or out of the library into the sync folder's `unsynced/` with `--unsync`), and removed books are restored from calibre's recycle bin. A rollback first takes its own snapshot, so rolling back to that one rolls forward. `:snapshot plan SNAP` previews a rollback, `:snapshots` lists the snapshots, `:snapshot retire` removes one from the list, and `:snapshot import FILE` creates one from an older calibre `metadata.db`. From the shell: `lulibre snapshot ...`.
- Changed the change journal to a separate file next to the index (`<index>.history.db`), moved there the first time this version opens the index; rebuilding or deleting the index no longer affects it. Changes made to calibre outside lulibre are logged in it (as `outside` batches), and so are books added to the library (by `:sync add`, `:orphans`, `:onboard`).
- Added sync folder subfolders: a file added from `non-catalog/` is marked non-catalog, and one from `good/` is marked good. `unsynced/` holds books a rollback removed, and is skipped when adding files.
- Added `:noncatalog add`, which marks the selection as works with no catalogue record (a handout, course notes, a chapter of the Stacks project). Such a book is not queried by DOI, ISBN or title, a DOI or ISBN in its pages is not proposed as its own, and having no identifiers doesn't lower its score. Marking withdraws pending catalogue proposals for it and proposes removing any DOI or ISBN it has. `is:noncatalog` filters by the mark, and `:noncatalog remove` removes it. The mark is stored in lulibre's index, not in calibre.
- Added `:run holdout`, which tests learned subjects on books they weren't learned from: each fifth of the confirmed records is held out in turn, and the subject predicted for each book is compared with its tags. Nothing is changed. `lulibre.learn` gained `census`, `work` and `model`, for learning without storing the result.
- Fixed `:learn` taking a publisher's front-matter phrases as subject markers ("editorial board" for geometry, "graduate texts" for algebra). They are now excluded (`learn.FURNITURE`); run `:learn` again to remove ones already learned.
- Fixed records being accepted whenever the library held the identifier that retrieved them. A DOI or ISBN in the library can belong to a cited work (from a reference list, then accepted), a chapter, a review, or the whole book a chapter comes from; the record then proposed another work's title and authors at 0.95. Every record is now checked against the book (`net.fits`): the same title, the record's title in the file's opening, or the book's title with a subtitle; a looser match only when the authors don't differ. A record that fails is discarded and listed (`:messages`, or the terminal), proposals made from it earlier are withdrawn, and when both its title and its authors belong to another work, removing the identifier is proposed.
- Changed weaker record values to a confidence of 0.6 or less, so they only fill empty fields (or replace values with `--over`): a title missing words from the book's, authors with none of the book's names, authors that are a subset of the book's (a catalogue's first author alone), and the title of a record matched to the book by its authors alone (the volume a chapter comes from).
- Changed author comparison to treat slightly different spellings of a name as equal ("Bugrii" and "Bugrij"), and to parse Open Library's "Cohen, Henri." as Henri Cohen.
- Changed DOI detection in a file's pages. A DOI is taken as the file's own only near the top, or on a line of its own with its label. A DOI after other text further down, or among the references, is proposed at 0.5 as a possible cited work.

**0.2.0-alpha.1**
- Added `<Leader>pr` (`:propose-review`): a dialog for a whole round: which books, which sources (files, cached records, services, bibliographies, learned subjects), which fields, how existing values are treated, and what review then displays. Lines that can't be used are greyed out, with the reason.
- Added source agreement (`lulibre.consensus`): review displays how many sources agree on each proposal (`[2/3]`), and `s` can sort the books with the most disagreement first.
- Added `:weigh`, which measures, field by field, how often each type of source agrees with the library's records. `:weights` (`<Leader>w`) displays the table and allows setting any weight by hand. With `weigh_sources = "on"`, confidences are computed from the weights. Off by default.
- Added dialogs: `<Leader>e` queries online services for the selection, with a checkbox per service and the requests listed first; `<Leader>c` applies one change to every selected book; `<Leader>d` lists the datasets with checkboxes for downloading; `<Leader>s` adds, moves or drops the selected staged files. `<Leader><Space>` unmarks every book.
- Changed arXiv stamp dates. The stamp on a paper's first page gives a date only for a first version, since a later version's stamp carries the revision date (about half of stamped papers have one). arXiv's own record now outranks the stamp, and when a record gives the date, proposals from the stamp or the arXiv number are withdrawn.
- Added `lulibre.ui.form`, the dialog pane, for scripts.
- Added runs (`lulibre.runs`): each pass of proposing is a run. While one is active, the status line displays a badge next to the mode (`⟳ PROPOSING  280 books: records, step 2 of 2`). Review displays the runs as tabs, one per run with pending proposals plus "all waiting"; `l` and `h` (or a click) switch tabs, and `D` drops the proposals of the run in view, stopping it first if it is still active. `gr` opens on the latest proposals.
- Fixed "propose, then review" from the dialog prompting for `gr` after its first step while later steps were still running. Pressing it opened review on every pending proposal, and the run's own review then opened on top. The steps now keep their final lines for the log, and the run's proposals appear in the open review, if there is one.
- Fixed a round stopped with `:cancel` leaving the options the dialog had set for it (`weigh_sources`, `subject_learned`).
- Fixed title search (`:enrich --titles`, "CrossRef by title" in the dialog) accepting a record when two words in three of a short title matched, and proposing it at 0.95: "An introduction to the ipaddress module" became "An Introduction to Module Theory". Titles must now match: the same significant words, or one title followed by more words. A short title counts only with an author in common, conflicting authors rule the record out, and proposals get 0.7 to 0.9 depending on the fit.
- Added `:run unmatch`, which checks title-search matches made under the earlier rule, using cached responses. It lists the matches that no longer pass, and with `--fix` withdraws their pending proposals and proposes restoring the previous values, for review.
- Added status-line badges for scripts (`lulibre.status(name, text, style)`); `tabs` and `p:tabs(names, current)` for panels; and `p:send(key)`, which wakes a panel from another task. The run badge (`runs.badge`) and the header line of a run's view (`review.banner`) are replaceable functions.

**0.2.0-alpha.0**
- Added parsing of thesis and dissertation cover pages (title above "by", the author after it, degree, program, institution, year, advisor), following Choudhury et al., JCDL 2020. It needs no font information, so it also works on OCRed pages.
- Added `D` (`:sync drop`), which removes staged files from the sync folder without adding them. They are kept aside, and `u` restores them.
- Added a tab line when a sync folder is set: `1 Library` and `2 Sync folder`, with counts and the active one highlighted. `1`, `2` or a click switches, and the keys for staged files are listed beside it.
- Added command-line completion: command names, option names and values for `:set`, scripts for `:run`, other commands' arguments, and the filter language at `&` and `/`. `Tab` accepts the highlighted completion; `<C-n>` and `<C-p>` move through them.
- Added history for the command, filter and search lines, kept between sessions. `Up` and `Down` recall entries that begin with the typed text.
- Added `lulibre.index{filter=, force=}`, which runs the indexer from a script and waits for it to finish.
- Added rebinding of every panel key: `lulibre.map("review", "y", "accept")`. The title bar lists a panel's main keys and `?` lists them all, both generated from the current bindings.
- Added rebinding of the remaining fixed keys. Moving inside a panel and closing it, editing the input line, the picker, overlays and the console have named actions, bound with `lulibre.map("panel", "n", "down")`. `?` lists them with their keys.
- Added `c` to clear a field in the edit form and in review.
- Changed the name of `x` in the edit form, which drops the pending change, to revert.
- Added `<Leader>` in key bindings, set by the option `leader` (default `\`).
- Added `:reload-cfg` (`<Leader>R`), which reloads `init.lua`.
- Changed hints and messages to name keys as currently bound, not as shipped. `lulibre.key`, `lulibre.hint` and `lulibre.maps` give scripts the same.
- Added title case after the APA manual. `gT` (`:titlecase`) converts the selected titles that are in capitals; `t` converts a field in the edit form and in review; titles proposed from files and `.bib` records that were in capitals arrive in title case (option `title_case`). `is:capstitle` filters for titles in capitals. For scripts: `lulibre.titlecase`, and `lulibre.lower` and `lulibre.upper`, which handle accented, Greek and Cyrillic letters.
- Added mouse text selection everywhere, not only in the preview pane: dragging in the list, a panel, the input line, the status line or an overlay copies the text covered; a double click copies a word; a triple click copies the row, or in a panel the whole cell including text its column truncated. `<C-y>` copies the input line.
- Added window resizing with the mouse, by dragging the border between two windows or a window's bar up or down, and from the keyboard with Alt and an arrow, or `<Leader>` and an arrow (`:resize left|right|up|down`). These keys, like any Alt combination and the leader, work inside panels.
- Changed `:propose` to continue past fields that have a value. When the file gives a confident value that differs from the book's, that value is proposed too, so a mistyped value is corrected by the next run. The option `propose_over` (`gaps`, `sure`, `any`) sets the threshold; `:propose --over` and `--gaps` set it for one run. A rejected proposal is not repeated unless `--over` is given, and accepting everything above a confidence prompts before replacing existing values.
- Added `a` on a book's line in review, which accepts all of that book's proposals (pressed again, it undoes them), and `r` there, which rejects the pending ones.
- Added by-line parsing under the title ("By A. Name", "BY A. NAME*", "by NAME, A. B.", or "by" alone above the names). The names are proposed as the authors with confidence 0.85.
- Fixed text selection in the preview pane (a drag, a double click) moving the cursor out of its window, so in review the next key still goes to review.
- Changed author parsing on title pages: ranks and roles ("Professor Emeritus") are never proposed, and the option `never_authors` adds terms of your own; a page that starts with the author's name alone on the first line is parsed that way (author 0.7, title from the next largest line); a name repeated in the front pages gets 0.15 more confidence.
- Added record quality: every record gets a score for completeness and cleanliness. `gk` (`:good`) lists records by it, and the ones you confirm are marked (`is:good`). `lulibre.quality` for scripts.
- Added `:learn`, which extracts from the confirmed records the two- and three-word phrases that mark each subject, and `:terms`, which lists them for review: drop what doesn't belong, add your own. The edit form suggests the subject a book's phrases point to, listing the phrases, at no more than 0.6 confidence; the option `subject_learned` turns this into proposals, or off. `lulibre.phrases`, `lulibre.counter` and `lulibre.learn` for scripts.
- Changed the order of subjects in the edit form: specific subjects come before catch-alls such as `math/general` (option `subject_catchall`).
- Added `:enrich`, which queries five services, none needing an account: arXiv, CrossRef, zbMATH Open (subjects from MSC codes for mathematics papers), Open Library (books by ISBN, subjects from the shelf class) and OpenAlex. Every response is cached, so each work is queried once, and `--offline` proposes from the cache. Options `enrich_services` and `contact_email`.
- Added rate limits to `:enrich`, following each service's terms, arXiv's first (one request every three seconds, one connection): one request at a time, five seconds apart for arXiv and one second for the others, across every running lulibre; forty arXiv papers, twenty DOIs or twenty ISBNs per request. A service that returns "too many requests" is paused for half an hour, with no retries and no fallback to single requests. `:enrich --plan` lists the requests a run would make before making any. Old-style arXiv numbers with a subject class (`math.AG/0601001`) are queried in arXiv's own format.
- Added arXiv records from a local file. With a file of arXiv's records in the data folder (`~/.local/share/lulibre/arxiv.json`, or the option `arxiv_snapshot`), `:enrich` takes papers from it and queries arXiv only for papers newer than the file. Both arXiv's own snapshot and an arXiv hypergraph are supported; from the hypergraph, authors are ordered as on the paper's first page. The snapshot takes precedence where both exist, and improves records taken from a hypergraph.
- Changed `:enrich` to discard the record of a work the file only cites (an identifier in the pages whose record has another title), to convert TeX in arXiv's titles and names to plain text (`lulibre.detex`), and to skip proposing the same authors with less complete names.
- Fixed hyphen and dash variants (`Vanden‐Eijnden`, `Erdős–Kac`) making two equal values compare as different.
- Added a layout for series named explicitly: a line with a series name and a volume number, editors, an ISSN or a publisher beside it; the line above "Series Editors"; a "Series:" label. Names split over two lines are joined, and names in capitals are put in title case. "Fourier Series" and similar phrases are excluded (`layouts.not_series`).
- Fixed parsing of the cataloguing block in the form the Library of Congress has used since 2015 (`Names: ... | Title: ... | Description: ...`). It was parsed as the old form and produced titles such as "Names: Miyagawa, Shigeru, author". Blocks that only state that a record exists are no longer parsed, and a title from a block printed in a scanned book is proposed at 0.8, not 0.9.
- Added the German national library's form of the cataloguing block.
- Fixed embedded metadata in Latin-1 being passed on as broken UTF-8.
- Added finer computing subjects: machine learning, AI, language processing, vision, complexity, algorithms, programming languages, information theory, systems and security, where there was one `cs`. Thirty more arXiv classes have a subject of their own, and a finer subject under one a book already has (`cs/ml` under `cs`) is proposed. `stat.*` maps to statistics, not computing.
- Added searchable help. `?` lists the keys under headings that expand and collapse (all but "Start here" collapsed at first), each key with its action; `/` searches every key and command while typing; `K` on a key, or `:help TOPIC` anywhere, displays the guides' section on it. The guides are installed with lulibre. `:help-plain` is the old single page.
- Added `gp`, which proposes metadata for the selection.
- Added `a`, which indexes a file up to the page being previewed when that page is past the indexed pages (`:addpages`); `lulibre.index { pages = N }`.
- Added a man page, `lulibre(1)`. `propose`, `enrich` and `refs` are also shell commands, and every script-backed command accepts `-h`.
- Added the list as a tree. `gh` groups it by author, subject (subjects nest), series, publisher, year, format, or the calibre library's folders. Headings expand and collapse (Enter, `l`/`h`, `za` `zo` `zc` `zR` `zM`, a click), display counts, and act for their books: `Space` marks them, `e` edits them, `r` reviews their proposals. `s` sets the order of the books. Enter on a book opens the edit form. `:group`, `:fold`.
- Added `r`, which reviews the selection's proposals (`:review selection`).
- Added keyboard selection in the preview pane: `v` places a cursor there, vim's movements move it, `v` and `V` select, `y` copies. Keys for it are bound with `lulibre.map("select", key, action)`.
- Added `gb`: the sync folder in a column beside the library. The list moves to the book that is the same file as the one under the cursor, or to books that resemble it; files can be added, moved, dropped, edited and reviewed from there.
- Added `lulibre datasets`: local databases for offline lookups (arXiv's records, Open Library's editions and authors, zbMATH's links to arXiv), each listed with who it is for, and a prompt for which to download. It can be run again at any time; `datasets add FILE` imports files downloaded by other means. `:datasets` in the interface.
- Added offline lookups to `:enrich`: books by ISBN from Open Library's dumps when they are present, and an arXiv paper's zbMATH number from zbMATH's table of links, before either service is queried.
- Changed an article's publisher to its journal, after the publishing house where known: `Elsevier: Journal of Algebra`. It is taken from a journal's header and from CrossRef and OpenAlex records; houses are written one way (`layouts.house`), and archives such as JSTOR are omitted.
- Added `:arxiv-fetch`, which downloads arXiv's snapshot from Kaggle into the data folder, running Kaggle's tool through pixi; it doesn't download again within a week unless forced.
- Changed `:enrich` pacing to each service's published policy, linked in `net.lua` (two seconds for Open Library and zbMATH), with longer waits after slow responses. `contact_email` is no longer sent to OpenAlex, which doesn't use it.
- Added the publisher from the copyright line ("© Springer-Verlag Berlin Heidelberg 1999", "Copyright © 1984 by McGraw-Hill, Inc."), written one way per house (`layouts.houses`). An author's own copyright gives no publisher.
- Added four layouts for dates, for books with none: the date a journal received an article, a date alone on a line of the first page, the year in a journal's header, and the year on a copyright line. `layouts.date(text)` and `layouts.journal(text)` for scripts.
- Added a series-page layout covering about thirty series from several publishers (extend it with `layouts.series`), with the volume, the publisher and the year. An author from a title page who also leads entries in the book's own references gets more confidence, and a book with no author gets the authors of books that share its references as proposals.
- Added `:refs`, which extracts the bibliography from each book's last pages: it locates the heading, splits the entries by numbering or hanging indent, and gives each entry a key (DOI, arXiv number, or author, year and first page) so the same work matches across books. Books that share references suggest each other's subject in the edit form. `lulibre.extract` accepts `tail = true` for a file's last pages.
- Changed `:learn` to weight each confirmed record by its score.
- Added the option `never_titles`, which adds terms that mark a title as junk.
- Added layouts: rules for pages that state facts in fixed places. A cataloguing block gives author, title, series and number, year, and the subject from its class number; a Springer series page gives the series and volume; the arXiv stamp gives the submission date. Your own take a few lines (`require("lulibre.layouts").add{...}`): markers that identify the page and, for each field, a constant, a pattern or a function. Series and series number can now be proposed.
- Added single-field proposing. `:propose --only title,ids` limits a run to the named fields; `--fresh` proposes the file's value regardless of the record, for a field that went wrong across many books; in review, `f` and a letter display only that field's proposals, and accepting all then applies to that field alone. `:clear FIELDS` empties fields.
- Changed one-word titles to no longer count as junk: "Algebra" and "Topology" are titles, while "infinite" and "E807en", left over from file names, still count as junk. The option `one_word_titles` (`check`, `ok`, `junk`) sets the rule, `good_titles` lists titles to keep, and nothing in a confirmed record counts as junk. Previously every one-word title counted as empty, so a bulk accept could replace it, the edit form's "fill gaps" could overwrite it, and it scored as junk.
- Added placeholder detection when proposing: a title that is a number, a file name or a heading, or an author that is a program, a website or a rank, counts as empty. `:junk` marks and lists such records.
- Fixed title-page parsing. A title beginning with "Introduction" was taken for the heading that ends the front matter, so no title was parsed from such pages. A smaller line leading into the largest is now part of the title ("Introduction to" above "Commutative Algebra"), a page set in one type size has its title taken from its first lines, and "Professor A. Name" becomes A. Name.
- Added a description argument to `lulibre.map` for the help overlay, or `false` to leave the binding out of it.
- Added a warning when the password file is readable by other users.
- Changed review's order to highest confidence first: the book whose best proposal has the highest confidence is at the top, with the number of pending proposals for each. `s` switches to id order; `review_sort` sets the default.
- Changed review, duplicates and orphans to refresh when the library changes (`reloads = true` gives a script's panel the same, as `"<Reload>"`). Proposals for a removed book are no longer listed or counted.
- Added `e` (the edit form) and `r` (review) for the row's book in duplicates and orphans. The panel steps aside meanwhile and returns refreshed. `:review FILTER` reviews only the matching books.
- Added `t` in duplicates and orphans, which takes values from the row under the cursor: values in its record that the kept copy (or the book with the file) lacks are proposed for that book, and review opens on those proposals.
- Changed the preview keys (`P`, `]`, `[`, `J`, `K`), the copying keys and the console's keys to work with the cursor in review, duplicates, orphans or capture. `p` shrinks the panel to enlarge the preview pane.
- Fixed the preview pane of a panel's row going blank when the list's filter excluded that row's book.
- Added panel features for scripts: `keys` and `pass`, `p:hide()`, `p:show()`, `p:height()`. `lulibre.ui.edit` and `lulibre.ui.review` accept `{ ids = }`.
- Changed the message after duplicates or orphan records are removed to list what was kept from them and where it went.

## 0.1.0

**0.1.0**
- Initial release: a Neovim-style terminal interface for labelling and fixing metadata in a calibre library. It provides an index of the first pages of every file, a filter language, an edit form with suggestions parsed from the files, proposals and their review, capture by pattern, duplicates by content, orphans, a sync folder, BibTeX import and export, OCR, undo, and a Lua API. Changes are written through `calibredb`, by the content server or directly.
- Fixed the smoke test leaving its private tmux server, and the lulibre inside it, running after a failed run.

**0.1.0-beta.2**
- Fixed a build run from its tree (`./build/lulibre`) failing with misleading errors ("unknown option 'propose_over'") when the tree was switched to another version while it ran. Lua files are loaded from the tree as needed, and those no longer matched the binary. At start and with any script error, lulibre now prints the binary's version, the tree's version, and what to do.
- Fixed `test/forms.sh` exiting with failure after every check had passed.

**0.1.0-beta**
- Fixed blanking a field: empty it and press `Enter`. Backspace in an emptied field no longer cancels the edit, review accepts an empty value, and both forms display `(blank)` where a value is about to be removed.
- Fixed commands typed with the cursor in review, duplicates or orphans acting on the list's book instead of the row's. `:remove` repeated on a row whose book had just been removed took the list's next book; it is now refused.
- Fixed the orphans verdict running off the right edge. The column holds a short version; `x` expands a row (`X` all rows) to the full verdict, the whole path, and a link's target.
- Added a label for the active filter in the status line, with the number of matches and the key to clear it: `filter id:526   1 of 1999   <BS> shows all`.
- Changed panels to follow files staged from the sync folder too.
- Fixed a use-after-free: closing the console (`` ` ``) with only one other window open left the focus on a freed window.
- Fixed a panel made the only window (`:only`) being impossible to close. The list now takes its place.
- Fixed a script waiting on `lulibre.input` hanging when another prompt or a picker took over the bottom line. It now receives a cancel.
- Fixed a mouse drag continuing after its preview pane closed. The target is now checked to be a preview pane before use.
- Fixed messages on their way to the Lua thread at exit being dropped along with what they carried; they are now run.
- Fixed the indexer's progress report keeping pointers into a finished job, and `lulibre.extract` leaking memory when called outside a task.
- Added `test/forms.sh` (`make check-forms`, part of `make e2e`): the edit form, review, removal and orphans tested by keystroke against a throwaway library.

**0.1.0-alpha.2**
- Fixed a crash from a lifecycle issue with luv running callbacks on finished tasks.
- Added restoring removed books with `u`, from calibre's recycle bin.
- Changed the confidence for cover sheets that label their fields ("Author(s): ...", as JSTOR's do) to 0.95, from 0.55.
- Changed the page preview pane to open at the first page that contains text. Descriptive text gives the reason for a page with no text: a blank page, a page past the indexed ones, or a scan that needs OCR.
- Fixed a missing password file being reported only once a write was under way. It is now reported before anything is written.
- Fixed pasted text: a line break no longer submits a field, and a paste outside a field no longer runs as keystrokes.
- Changed the tests to skip what needs the luv rock when it isn't installed (Lua 5.4).
- Added a crash log with a backtrace, `~/.local/state/lulibre/crash.log`. Release builds keep their symbols.
- Added `lulibre.settings` (get, set, reset, names, info, paths), the option `config_dir`, `lulibre -C DIR`, and `$LULIBRE_CONFIG_DIR`.
- Added mouse selection in the text preview pane: drag to select and copy, double click for a word, triple click for a line. `<C-v>`, middle click or right click pastes into a field.

**0.1.0-alpha**
- Initial version.
