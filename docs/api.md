# Lua API

lulibre runs Lua 5.4 or 5.5. `~/.config/lulibre/init.lua` runs at start, as
the first task. An empty or missing init.lua leaves the packaged commands and APIs available.

    :lua CODE                   Lua, as a task (dofile runs a file)
    lulibre run FILE [args]     a Lua file with no interface; print goes to stdout
    :restart-scripts            a new Lua state; init.lua runs first, as at start
    :tasks   :cancel ID|all

lulibre comes with these commands, which show what they find in a list
(`ls` prints it). Each is a function of the module `cmd`, whose `{ ls = true }`
returns what it found and shows nothing: `require("cmd").dupes { ls = true }`.

| | |
|---|---|
| `dupes [ls]` | books whose files hold the same bytes: files of the same size hashed, grouped by hash. Changes nothing |
| `orphans [ls]` | files a record names that are not on disk, files in the books' folders no record names, empty folders. Changes nothing |
| `tags [ls \| write]` | tags whose levels are split with "/", and each as calibre writes levels, with "."; with `write`, rewrites them, one operation `:undo` puts back |

## How scripts run

There is one Lua state. With the interface up it lives on a thread of its
own, with its own event loop and its own connection to the index;
headless, there is one thread. The interface and Lua talk by messages, and
neither waits for the other: a call that answers nothing is sent and
returns at once, and a call that answers (marked *waits* below) pauses its
task until the answer comes.

Scripts run as **tasks** that take turns: a script, a command's function,
a key's function, a callback, init.lua. A task gives the others their turn
where it waits, and only there (or at `taskman.yield()`): what it does
between two waits, no other task sees half done. A task that computes for
long holds the other tasks up, not the interface; after 2 s without
waiting it is reported, and `:cancel` stops it. A function that waits
must be called from a task.

A resource lives on the stack of the task that opened it: hold it in a
`<close>` variable, and it is released at the end of its scope, or when
the task fails or is cancelled.

    local txt = require "txt"
    local t <close> = txt.of(book)

`:restart-scripts` tears the state down and makes it again. The commands,
keys and callbacks Lua made go with the old state; the settings stay.

## Overriding lulibre's own behaviour

Redefine the function, from init.lua or a module of yours. lulibre calls
every function meant to be overridden through its module's table, at the
time of the call, so the redefinition takes effect from the next call.

    local propose = require "lulib._propose"
    local normalize = propose.normalize
    function propose.normalize(field, value)
      if field == "publisher" then value = value:gsub("^The ", "") end
      return normalize(field, value)
    end

A packaged module's internal functions (`lulib._review.actions`,
`lulib._propose.once` ...) are in its table too while the setting
`expose_modules` is true, the default, and redefining one changes what
lulibre does; with it false, they are not, and lulibre calls its own
whatever you redefine. The setting is read each time, so the command
line, options.lua and `:set` all reach it.

No file of yours replaces a packaged module: lulibre's own modules are
found first, then `lua/` in the configuration folder, then the module
prefix `path.modtree` names. A module of yours is required under a name
of its own.

OCR and calibre writes use native implementations unless a script assigns
`utils.ocr_eng` or `store.calibre`. Assign nil to restore the native handler.
Handlers run as tasks and may wait. `setman` and `lulib.opt` also access these
handlers by the names `ocr_eng` and `store.calibre`; handlers are not persisted
settings and cannot be supplied through the command line.

    utils.ocr_eng = function(path, page, lang) return utils.exec({ "my-ocr", path, tostring(page) }).stdout end

| | |
|---|---|
| `utils.ocr_eng = function(path, page, lang)` | reads a page for OCR in tesseract's place, for each page the indexer reads: the page's text, or a list of lines `{text=, size=, x0=, y0=, x1=, y1=, block=}`, or nil when it cannot |
| `store.calibre = function(book, fields)` | writes a book's changes in calibredb's place, for each book of a write; `fields` as `{title=, authors = "A & B", tags = "a, b", ...}`: true, or nil and why; it takes its own route to calibre |

## Settings: setman

    local pages <const>, ocr <const> = setman.get("pages", "ocr")
    setman.set("ocr", "auto")
    setman.set("ocr", nil)       -- back to what the saved state or the default says
    setman.save()                -- write the saved state now (with persistent = true)
    lulib.opt.ocr = "auto"       -- the same set, through the settings as a table
    lulib.opt.path.library       -- the same get

`get` returns the values in effect, in order. Code that may run again
while it waits (a callback, a command) takes its values once, at its
start, in `<const>` locals: they do not change under it. A `get` later in
the code returns the value at that moment. A set in init.lua, as lulibre
starts, lies under the command line; a set after that replaces the command
line's value. [Configuration](configuration.md) lists the settings and
their precedence.

    setman.create("mine.colour", { default = "red", choices = { "red", "blue" }, help = "a colour of mine" })
    setman.info("mine.colour")   -- {name=, type=, default=, choices=, help=, value=, from=, made=}
    setman.ls()                  -- every setting's name, lulibre's first

`create` makes a setting of the script's own, which `get`, `set`,
`lulib.opt`, `:set`, its completion and the saved state know as they know
lulibre's (`-o help` lists lulibre's alone). `type` is `string`, `path`,
`integer`, `number` or `boolean`, by default as the default is.
`lulibre -o mine.colour=blue` gives it a value before it is made: one
made in init.lua or a packaged module, as lulibre starts, takes it, and a
value for a name nothing has made by then is said and dropped. Made again
under its name (`:restart-scripts`), its definition is replaced and its
value stays when it is still one. `info` says where the value comes from:
`default`, `saved`, `set` (init.lua, a script, `:set`) or `command line`.

## Events: evman

    local id = evman.add("records_changed", function(ev, ...) ... end, ...)
    evman.rm(id)

| Event | Payload |
|---|---|
| `cursor` | `{book=}`: the cursor came to rest on a book |
| `marks` | `{selection = {id, ...}}`: the marks changed |
| `records_changed` | `{ids=, fields=}`: the books' records changed; `fields` lists those lulibre changed, and is empty when the change was made in calibre |
| `holder` | `{holder = "none" \| "server" \| "program" \| "other"}`: who has the library open; `other`, a calibre program with another library open |
| `source_arrived` | `{book=, service=}`: an online answer came |
| `proposed` | `{book=}`: a book's proposals were made anew |

The callback runs as a task with the payload, then the values after the
function. A value given there is taken when `add` is called; a function
given there is called each time the event comes, before any callback
runs, and its results are passed in its place (all of them when it is
last, else the first). So when a value is taken is up to how the call is
written:

    local mode = setman.get("ocr")
    evman.add("cursor", function(ev, m) end, mode)                         -- when added
    evman.add("cursor", function(ev) local m <const> = setman.get("ocr") end) -- when the callback starts
    evman.add("cursor", function(ev, m) end, function() return setman.get("ocr") end) -- as the event comes

`evman.post("source_arrived", {book=, service=})` posts an event as lulibre
does.

## Keys and commands: keymap, cmdman

    keymap.set("n", "<Leader>t", "filter tag:none", { desc = "books with no tags" })
    keymap.set({"n", "v"}, "gx", function(o) print(#o.selection) end)
    keymap.del("n", "<Leader>t")
    keymap.set("review", "y", "accept", { desc = "take it" })   -- a place's or screen's action (keys.md)

    cmdman.create("hello", function(o) print(o.args, o.book, #o.selection) end, { desc = "say hello" })
    cmdman.create("greet", function(o) print("hello " .. o.args) end, {
      desc = "NAME  say hello to NAME",
      complete = { "world", "you" },          -- or "filter", "setting", "command", "help", or
      -- complete = function(lead, line) return { "world", { text = "you", detail = "the reader" } } end,
    })
    cmdman.del("hello")
    cmdman.ls()                 -- waits: every command, { {name=, help=}, ... }, lulibre's and yours
    cmdman.get("hello")         -- waits: one, {name=, help=}, or nil

Modes are `n` (normal) and `v` (selecting). A key's right side is a
command line or a function. A function runs as a task with what the
interface was at when it was invoked: `{name=, args=, book=, selection =
{id, ...}}`, where `name` is the command's name, or a key's keys as
typed. `complete` says what completes the command's arguments at the `:` prompt:
a list of words, the filter language, settings, command names, or a
function. The function runs as a task, asked once each time the
arguments reach a new word, with the word typed so far and the whole
line; its list (words, or `{text=, detail=}`) fills the popup when it
comes, and the prompt narrows it as you type. `cmdman.create` with a name in use replaces that command; in
front of one of lulibre's own, `cmdman.del` and `:restart-scripts` bring
lulibre's back. [Keys and commands](keys.md) has the key notation.

## What scripts reach

| | |
|---|---|
| `taskman` `uiman` `setman` `evman` `keymap` `cmdman` `scrnman` | globals: tasks, the interface, settings, events, keys, commands, screens |
| `lulib` | a global: `version`, `build`, `headless`, `opt` (the settings as a table) |
| `utils` | a global: `exec`, `md5`, `index` (below), and the handler `ocr_eng` (above) |
| `bookman` `store` `wit` `net` `txt` `expr` `lex` `iter` `mesr` `trust` `curl` `sql` `lsqlite3` | modules, by `require` |

## The library: bookman

    local bookman = require "bookman"

| | |
|---|---|
| `bookman.ids(filter)` | `{ id, ... }` |
| `bookman.books(filter)` | `{ book, ... }` |
| `bookman.get(id)` | a book, or nil |
| `bookman.get(id, field)` | the field's value as a string, `""` when it has none (an unknown author too); `identifier:TYPE` one identifier's value; nil when there is no such book |
| `bookman.count(filter)` | number |
| `bookman.field_values(book, field)` | Ranked related-book and library values for authors, tags, publisher or series. Each row contains `text` and `detail`. |
| `bookman.authors()` `bookman.tags()` `bookman.series()` | `{ {name=, books=}, ... }`, most used first |
| `bookman.files(id)` | what the index holds of the book's files: `{ {path=, format=, outcome=, pages=, ...}, ... }` |

A **book** is `{ id, title, authors = {...}, author = "A & B", tags =
{...}, year, pubdate, publisher, series, series_index, lang, idents =
{doi=, isbn=, ...}, formats = {...}, dir }`. Filters are [the filter
language](filters.md).

The index itself is the file `setman.get("path.indexdb")`, and the journal
`setman.get("path.journaldb")`: SQLite files a script reads with `sql`
(below).

### Changing it: store

    local store = require "store"
    local batch, err = store.apply({
      { book = 12, field = "title", value = "Topics in Additive Combinatorics" },
      { book = 12, field = "tags", value = "math", op = "add" },
    }, "a label")                      -- waits
    store.undo(batch)                  -- waits
    store.command({ "add_custom_column", "partof", "Part of", "text" })  -- waits
    local batch, printed = store.command({ "add", "file.pdf" }, { when = "any", label = "add" })
    store.add({ { path = "file.pdf", title = "A Title", authors = "A & B" } })   -- waits: the ids, why if any failed, the batch; :undo takes them back out
    store.remove({ 12, 13 })                               -- waits: to calibre's recycle bin, one process; :undo brings them back
    store.drop(-3, "/somewhere/held.pdf")                  -- a sync folder's file out of the folder; undo brings it back
    store.set_aside(path, to)                              -- a file moved, which undo puts back
    store.cancel(batch)                                    -- a queued batch out of the queue
    store.holder()                     -- "none" | "server" | "program" | "other"
    store.reload()                     -- waits: calibre's records read again, when calibre has changed them

One call is one operation, one batch of the journal. Each change goes to
the store that holds its field, named in the journal: `calibre` for
calibre's records, written by calibredb (or `store.calibre`, above);
`custom` for a field of lulibre's own (`"#name"`); `stage` for a file in
the sync folder (a book id below 0). calibredb runs through calibre's
content server when the server holds the library, on the library's
folder itself when nothing does, and waits while calibre's program has it
open, or a calibre program has another library open. `op` is `set` (the default), `add` or `remove`; add and remove apply
to lists (authors, tags, identifiers, languages) and keep the other items.
Several changes to one field apply in order. A field of lulibre's own is
`"#name"`. A change with `proposal=`, `proposed=` and `source=` keeps where
its value came from; with no `value` it keeps the field as it is, which
records a rejected proposal. `apply` returns nil when nothing was to
change, and nil and why when the operation failed. With the setting
`embed`, each operation also writes the records into the books' files.

## A file's text: txt

    local txt = require "txt"
    local t <close>, err = txt.of(book)   -- waits: the book's file, as lines
    local t <close> = txt.load(file)      -- waits: a file by its id in the index
    local meta = txt.metadata(file)       -- waits: its XMP and Info dictionary, or an EPUB's package document, as text

| | |
|---|---|
| `t.text` | the lines joined: a line break between lines, a blank line before a paragraph, a form feed between pages |
| `#t`, `t:line(i)` | the lines: `{text=, page=, n=, start=, stop=, size=, x0=, y0=, x1=, y1=, math=, bold=, italic=, super=, rotated=, mono=, block=, index=}`; `start` and `stop` as `string.sub` takes them |
| `t:at(pos)` | the line at a position of `t.text`, or nil on a page break |
| `t:largest(page)` `t:height(page)` | the largest line size on a page, and how far down its lines reach |
| `t.meta` | the file's own metadata: `{title=, author=, subject=, keywords=, creator=, producer=}` |
| `t.file` `t.pages` | |

## Patterns: expr

    local expr = require "expr"
    expr.find(s, patt [, init])     -- as string.find
    expr.match(s, patt [, init])    -- as string.match
    expr.gmatch(s, patt)            -- as string.gmatch
    expr.gsub(s, patt, repl [, n])  -- as string.gsub: repl a string, a table or a function

`s` is a string or a txt; `patt` a Lua pattern, or an LPeg pattern made
with LPeg's constructors, which `expr` reaches (`expr.P`, `expr.C`,
`expr.Cmt`, ...). An LPeg pattern is searched for from `init`, as a Lua
pattern is; `-expr.B(1) * patt` matches only at the start. A gsub over a
txt returns a string.

| | |
|---|---|
| `expr.where(test)` | matches, consuming nothing, where the line at the position passes `test(line, t)`; never over a string |
| `expr.largest` `expr.bold` `expr.block` `expr.page(n)` `expr.near_top(share)` | the same, where the line is the largest on its page, bold, a paragraph's first, on page n, in the top share of its page |
| `expr.line` `expr.eol` | a line's text up to its line or page break; the breaks after it |
| `expr.upto(p)` | whole lines up to the first where `p` matches |
| `expr.list(words)` | any of the words or phrases, as whole words, the longest first |
| `expr.chain(step, ...)` | a function applying its steps in order: a function, or `{patt, repl}` for gsub |
| `expr.fold(s)` `expr.lower(s)` `expr.upper(s)` | without case, accents or styled letters (as filters compare); case beyond ASCII |

### Ready-made patterns: lex

    local lex = require "lex"
    expr.match("ISBN 0-387-90040-3", lex.isbn)          --> "9780387900407"
    for doi in expr.gmatch(t, lex.doi) do ... end
    expr.match("arXiv:1012.6008v1 [math.CO]", lex.arxiv) --> "1012.6008", "math.CO"

| | |
|---|---|
| `lex.isbn` | an ISBN, 10 or 13 digits, captured as 13; hyphens between the digits, or spaces after the label ISBN |
| `lex.issn` | an ISSN after its label, captured as `0012-7094` |
| `lex.doi` | a DOI, with or without `doi:` or `https://doi.org/`, captured in lower case without them |
| `lex.labelled` | `{isbn=, doi=, arxiv=}`: the patterns that match only with the label before the number |
| `lex.arxiv` | an arXiv number after `arXiv:`, captured without its version; then the class, when the margin stamp gives one |

An identifier's pattern matches only where its check digit is right, and
captures the canonical form `mesr.canonical` gives.

## Sequences: iter

    local iter = require "iter"
    iter(books):filter(function(b) return b.year end):map(function(b) return b.title end):totable()
    for size, files in iter(files):group(function(f) return f.size end) do ... end

As Neovim's `vim.iter`: over a list (its values), a table (its keys and
values) or an iterator function, and itself a `for` loop's iterator.
`filter`, `map` (an item made nil is dropped), `each`, `fold(acc, f)`,
`totable`, `find`, `any`, `all`, `take(n)`, `skip(n)`, `enumerate`,
`join(sep)`, `next`. And:

| | |
|---|---|
| `it:group(key)` | key and the list of its items, the keys in the order first met |
| `it:diff(other, key)` | the items whose key no item of `other` has |

## Grammars and wits: exprman, wit

    local expr, exprman = require "expr", require "exprman"
    local here = expr.page(1) * expr.bold
    exprman.add("my-series", expr.Ct(expr.upto(here) * exprman.field("title", expr.line) * expr.eol
                                    * exprman.field("authors", expr.line)), "My Series")

A grammar is a pattern matched from the start of a book's text, kept by
name in `exprman`: `exprman.add(name, pattern [, group [, version]])`,
`exprman.remove(name)`, `exprman.names()`, and `exprman.parse(t [, book [,
names]])`, every grammar's parse of a text, or the named ones'. What a grammar
finds in a file is kept until the file is read again or the grammar's
`version` changes: change it when you change the pattern. A grammar with a
`group` runs only for a book that is of it: the record, an online record or another
grammar has that publisher, series or author, or its words are on the pages. What it
finds there is surer, by `rank_group`. Leave the group out when the pattern itself is
the test and the books may not name what they belong to. `exprman.field(name, patt)` captures a field's value with its
positions: what `patt` captures, or what it matches when it captures
nothing (`expr.P "KEITH CONRAD" / "Keith Conrad"`). A grammar's pattern
gets the text and the book as LPeg's extra arguments (`expr.Carg(1)`,
`expr.Carg(2)`), so a match-time capture can read what the text does not
hold, the book's record; a field made so is `{ value= }`. A field of
lulibre's own is `"#name"`. `examples/grammars/` has three grammars
written for groups of books. expr's line predicates test the line at the current position:
`expr.largest`, `expr.bold`, `expr.block` (a paragraph's first line),
`expr.page(n)`, `expr.near_top(share)`, and `expr.where(test)` for one of
yours. The packaged grammar is `pages` (`exprman._pages`), a file's first pages
read by their layouts: cover sheets,
cataloguing blocks, copyright lines, series, journals, the title page. A grammar
can also be a function, `fn(t, book)`, returning fields.

A **wit** is an immutable candidate for a book's field, with its source and
originating review. Each review has its own accepted reference for a book and field. An empty reference follows the live library value.
An accepted empty string instead means an intentional blank. Editing in review
creates a manual candidate; editing elsewhere changes only the live record.
Reranking replaces active contributions without replacing an accepted candidate.
A field uses calibre's name (`title`, `authors`, `publisher`, `series`, `pubdate`,
`tags`) or `identifier:TYPE` for one identifier.

    local wit = require "wit"

| | |
|---|---|
| `wit.set(book, wits [, review])` | replaces active contributions, preserving accepted references: each `{field=, value=, source=, score=, agree=, disagree=, file=, start=, stop=, hidden=}`, a field's in rank order |
| `wit.extend(book, wits [, review])` | append late contributions, deduplicating by value and provenance; existing candidate ids, ranks, accepted choices and baselines remain intact |
| `wit.get(book [, {review=, deep=}])` | `{ {field=, alts = { {id=, value=, source=, score=, agree=, disagree=, start=, stop=, hidden=, decision=, edited=}, ... } }, ... }`; hidden ones only if deep; fields also include `proposed`, review-local `accepted`, `current`, and `stale`; alternatives include `review` and `review_name` |
| `wit.accept(id [, value])` `wit.reject(id)` `wit.unmark(id)` | accept a candidate in its own or a specified review, reject a contribution, or follow the live value |
| `wit.accept_many(candidates [, review])` `wit.reject_many(candidates [, review])` | accept or reject a captured group of candidate rows in one transaction; neither writes to calibre |
| `wit.filter_sources(review, allowed)` | retire contributions from unselected metadata sources while preserving accepted references |
| `wit.write([review])` | waits: writes a snapshot for the review's fields; returns batch and field count; clears only submitted revisions, preserving newer choices |
| `wit.current()` `wit.open(review)` `wit.new([name])` `wit.name(review, name)` `wit.discard(review)` `wit.reviews()` `wit.books([{review=, deep=}])` | the reviews |
| `wit.all([{review=, deep=, books=, now=}])` | bulk field state keyed by book plus book order; books restricts reads in captured order, in chunks of at most 400; now(book, field) optionally supplies a live-value reader |
| `wit.scope([review])` / `wit.info(review)` | captured membership including books with no visible proposals / review metadata without aggregate counts |
| `wit.accepted(book, field [, review])` | the review’s accepted candidate (or nil) and monotonic revision |
| `wit.manual(review, book, field, value)` | create and accept a manual candidate |
| `wit.prepare(review [, books])` / `wit.prepare_from(review [, books])` | snapshot this review’s decisions / this review's own suggestions without writing; pass the snapshot to `wit.write` after confirmation |
| `wit.select_review(review [, book, field, books])` | accept this review's first contribution for one field or all matching fields |
| `wit.changed(review)` / `wit.drop_changed(review)` | inspect changed live fields / remove their whole books from this review; history survives |
| `wit.history(book, field)` / `wit.remember(book, field, value)` | read the distinct FIFO / record a submitted manual value; bounded by `field_history_limit` |
| `wit.remember_many(changes)` | cache a batch of submitted manual values in one transaction; removed list items are excluded |
| `wit.suggestions(book, field)` | explicit editing choices from history, active proposals and pending review entries |
| `wit.begin(review, books, only)` / `wit.capture(review, book, only)` | begin explicit generation / capture selected-field and identifier baselines before waiting |
| `wit.available(review, book)` / `wit.clear_books(review, books [, candidates])` | check whether late results may contribute / remove books and block late results. An optional map of book IDs to candidate IDs limits clearing to books that still own the candidate. Returns the number cleared |
| `wit.refresh(review [, books])` | apply automatic stale-book removal; returns removed book ids |
| `wit.stale(snapshot)` | group stale pending decisions by book before confirming a write. For each approved group, set `snapshot.allow_stale[group.book]` to the returned `group.live` token before passing the snapshot to `wit.write` |
| `wit.context(review [, settings])` | read or replace captured generation choices as a detached table |
| `lulib._propose.changed(review)` | regenerate only changed fields using captured choices; returns count or nil and reason if choices are unavailable |
| `wit.prune([review])` | drops the proposals whose value the record now holds |
| `lulib._propose.propose(book, w [, review])` | waits: rank the book's values, reading only what was not kept, and keep them in the captured review; `w` is `lulib._propose.settings()` |
| `lulib._generation.new(ids, settings, review [, {accept=}])` / `start(operation)` | capture scope and settings, then start after creating the review panel; accept is a guarded empty-field threshold; work admission is independent of review loading |
| `lulib._generation.cancel(review)` | cancel the operation's own producers, leaving shared service workers available |
| `lulib._generation.enrich(review, ids)` | start additional sources for captured books without replacing review scope or choices; false when already running; readiness survives panel closure and cancel stops this work too |
| `lulib._generation.book_status(review, book)` | detached pending/failed/cancelled flags for a book, including local work, lookups and reranking |
| `lulib._generation.status(review)` / `summary(review)` | detached per-book readiness snapshot / lightweight progress sentence; nil without a session operation |
| `lulib._generation.get(review)` / `source(review, book)` | internal live operation / route a source update using its captured settings; get returns mutable Lua-owned state |
| `lulib._dialogs.review_sources(review)` | choose metadata sources; returns `{services=, online=, titles=}` or nil on cancellation |
| `lulib._ids` | a file's identifiers, and which are its own: `in_text`, `in_metadata`, `in_name`, `of`, `book`; `finders`, what finds them, each kept apart: add yours and only it runs |
| `lulib._check` | how much of a value is on a file's pages, and whether a record is this book: `count`, `share`, `title`, `length`, `record`, `title_match`, `titles_agree`, `phrase`, `headline`, `minor` |
| `lulib._kept` | what was worked out from a file, kept while the file is as it was read |
| `net.enrich_many(ids [, {titles=, offline=, services=, review=, keys=, skip_datasets=, on_keys=, on_result=}])` | waits: ask about many books at once; keys reuses captured lookups by book, skip_datasets avoids repeat scans; callbacks receive `(book, keys)` and `(service, key, answer, error, cached)` including missing/failed outcomes |
| `net.service.ask_all(name, keys [, fn])` | waits: a service asked about many works at once |
| `net.service.define` `how.available` `how.covers` `how.identifies` | a service that can be absent; one answering for another, asked first; one that gives only an identifier |
| `lulib._datasets`, `net.datasets` | the databases on this machine: `list`, `status`, `fetch`, `adopt`, `lines_with`, `arxiv_titles` |
| `uiman.again(command, {args=, selection=})` | runs a command made in Lua so that it may open a second copy of a screen already open (`:new`) |
| `lulib._rank`, `trust`, `lulib._sources` | what each value scores: how sure its reading is, agreement with the sources, and the record of review decisions on where it came from |
| `mesr.found(value, text [, skip])` | how many of value's words the text holds as whole words, then how many there are; skip, a table of folded words not to count |
| `mesr.cmp(kind, a, b)` | `"equal"`, `"contains"`, `"contained"`, `"near"` or `"differs"`, then both scores; kind `text`, `people`, `tags`, `date`, `ident`, or a field's name, compared as its kind (`pubdate` as a date, `identifier:isbn` as an identifier) |

`mesr.score(kind, a, b)` returns the directional similarity score from a to b.
`mesr.fuzzy(query, candidate)` returns a fuzzy-match score (higher is better),
or nil when no match exists. `mesr.canonical(kind, value)` normalizes an
identifier, or returns nil when it is invalid.

## Online lookups

    local net = require "net"
    net.ask("crossref", "10.1000/xyz")   -- waits: the answer, false when there is no record, or nil and why
    net.enrich(book)                     -- waits: asks every service the book's identifiers allow
    net.records(book)                    -- the kept answers, as fields

A service is defined with `require("net.service").define(name,
{ident=, pace=, hold=, batch=, rate_group=, request=, record=})`; Crossref, Open
Library and arXiv come with lulibre. Every answer is kept, for every
library, in the file `path.netdb`, and a kept one is not
asked for again. A service is asked no
sooner than its pace, as many works at once as its batch, and is left
alone for its hold when it says it is asked too much.

Pacing and requested pauses persist in `path.netdb` across process and script
restarts. `rate_group` defaults to the service name. Lookup paths using one
provider pool can share a group; Crossref DOI and title lookups share `crossref`.
Processes using the same cache coordinate one active request per group, while
unrelated groups remain independent. A worker rechecks cached answers after
waiting for another process. Existing cached answers remain usable during a hold.

`pace` and `hold` are nonnegative seconds and may be fractional; `batch` is a
positive integer. The delay after a request is at least its pace or elapsed
duration, whichever is greater. The request callback's third failure result
may be true, delay-seconds or an HTTP-date string; the greater of the configured
hold and the requested delay is retained. A held request fails with a reason;
it is not automatically retried. An explicit false answer is a cached missing
record; request failures, invalid maps and empty answer strings are not.

Request slots use separate SQLite lock files beside the cache, under
`<net.db>.requests/`; no cache transaction spans a request or task wait. Closing
or cancelling the worker releases the slot, and process exit releases its OS
lock. An interrupted request retains its saved cooldown. `:memory:` caches
coordinate within their own Lua state and do not persist across restarts.

Worker failure/cancellation settles queued callers too. Each caller keeps its
own completed result, so a new request for a failed key cannot replace an older
caller's error before that caller resumes.

## Databases: sql

    local sql = require "sql"
    local db = sql.open(path)                 -- raises when it cannot
    for _, row in ipairs(sql.run(db, "SELECT name FROM t WHERE instr(fold(name), ?) > 0", "erdos")) do ... end
    db:close()

| Call | Does |
|---|---|
| `sql.open(path [, flags])` | an lsqlite3 connection, waiting up to 5 seconds for a write another holds; by default read and write, the file and its folders made when not there; `flags` as lsqlite3's (`sqlite3.OPEN_READONLY`) |
| `sql.run(db, query, ...)` | the rows, each a table by column name, with the values bound to the `?`s; raises the error |

The connection is
[lsqlite3](https://lua.sqlite.org/home/doc/tip/doc/lsqlite3.wiki)'s, built
into lulibre, with everything else it does. Every connection it opens has lulibre's two SQL functions:
`fold(s)`, s without case, accents or styled letters, the key filters
compare by; and `find(s, pattern)`, a Lua pattern match. Queries
run synchronously on the Lua thread rather than yielding to the task scheduler: a long one
holds the other tasks up. Close connections explicitly with `db:close()`;
this binding does not provide a `<close>` metamethod.

## Requests: curl

    local curl = require "curl"
    local r, err = curl.req(url, { method = "PUT", headers = { ["User-Agent"] = "me" },
                                      body = "...", timeout = 5000 })
    -- waits: { status=, headers=, body=, url= }, or nil and why

libcurl on lulibre's own loop: a task waits for its answer while the
others run, any number of requests run at once, and a cancelled task's
request is cancelled with it. Every status is an answer; an error is a
request that got none (refused, timed out, cancelled). Redirects are
followed, and `url` is where the answer came from. `headers` are by
lower-case name, repeated ones joined by ", ". The method is GET, or POST
with a body; `timeout` is in milliseconds.

`curl.getdate(text)` parses a date using libcurl and returns its Unix timestamp,
or nil when it cannot be parsed. It does not wait. Service pacing uses it for
Retry-After's HTTP-date form.

## The interface: uiman

| | |
|---|---|
| `uiman.notify(msg [, "error"])` `print(...)` | the message line, and the log |
| `uiman.exec(line)` | run a command line |
| `uiman.mark(id [, on])` | set or clear a book's mark; omitted `on` toggles it |
| `uiman.jump(id)` | waits: the list's cursor to a book; false if the book is not in the list |
| `uiman.workspace([name])` | waits: select or read the active workspace: `library`, `review`, `sync` or `config`; custom tab workspaces read as `custom`. Parked views keep their windows, selection, viewport and preview; only foreground commands switch focus |
| `uiman.preview()` | waits: current preview `{book=, page=, indexed=}`, or nil without a preview |
| `uiman.preview(book, location)` | waits: show indexed evidence `{file=, stamp=, page=, text=, y=}`; stamp is the file’s indexing timestamp, text an optional exact line to highlight/scroll to, y an optional normalized image position. Returns true or nil and a reason when the selected book, indexed file or page changed |
| `uiman.filter([text])` | waits: the filter, or set it |
| `uiman.pick(items [, {title=}])` | waits: the item picked and its index, or nil |
| `uiman.input{prompt=, default=, suggestions=, separator=, on_change=}` | waits: the text, or nil; `suggestions` is an ordered list of strings or `{text=, detail=}` rows, `separator` joins completed list items, and `on_change(text)` observes edits |
| `uiman.key(command [, mode])` | waits: the keys bound to a command line, or nil |
| `uiman.pager(title, text [, {markdown = true}])` | the text in the pager, as `?` and the guides are shown: in a plain text, a line that does not begin with a space is a heading; Markdown is laid out, and its links lead into the guides |
| `uiman.maps()` | waits: every global binding, `{modes=, keys=, command=, about=, hidden=}`; a key bound to a function has `callback`, the function, in place of `command` |
| `scrnman.create(name, {title=, actions=, hint=, place=, tab=, views=})` | a screen: its actions (`{name, keys, what it does}`) and those its hint shows; where its views go, `place = {kind=, size=}` with kind `band` (along the bottom), `column` (down the left), `over` (in the list's place), `tiled` (beside the focused window), `float` (a box above the windows) or `overlay` (over all of them), unless the one opening a view says otherwise; `tab = true` gives it a tab in the bar, which runs the command named as the screen, and its view stands in the list's place while it is open. `views = { about = {kind=, size=} }` names windows beside the main one: `uiman.panel{screen = name, view = "about"}` opens one, and it closes with the screen's main panel. Made again under its name, it replaces the one before |
| `scrnman.set(name, {hint=, title=, place=})` | a screen's, or one of lulibre's places' (`console`, `pager`, `picker`, `select`, `panel`, `line`), hint and title; `hint = {}` shows none. `place = {kind=, size=}` moves a screen's views, the console (the next time it opens) or `preview` (`band`, `column` or `tiled`, at once). Until `:restart-scripts` |
| `uiman.panel{...}` | a panel of rows the task that opened it steers; with `screen=`, a key bound to one of the screen's actions comes back from `p:wait()` as the action's name; with `form = true`, its rows (`{label, value}`) are a form's fields, and the place `form`'s `edit` asks for a field's value on the line, `p:wait()` returning `"edit"`, the row and the value; `p:wait()` waits for its keys; one task at a time waits on a panel, and a second one's `p:wait()` raises |
| `uiman.clipboard([text])` | waits: read text (or nil), or copy text and return whether copying succeeded |
| `uiman.edit_file(path)` `uiman.in_terminal(argv)` | wait: hand over the terminal until the editor or process exits; return its status, or nil and why it could not start |
| `uiman.progress(text)` | replace the progress message; nil clears it |
| `uiman.status(name, text [, style])` | set a named status badge; nil text removes it; style is `accent`, `ok`, `warn`, `error` or `dim` |
| `uiman.log(text [, level])` | append to the log at `info` by default; levels are `error`, `warn`, `info`, `debug` |
| `uiman.theme.<name> = colour` | the interface's colours |

Keep a panel in a `<close>` variable to close it on return, error or task
cancellation. A closed panel's `p:wait()` returns nil. Setters send UI
messages and return immediately; the cursor getter waits for the UI response.

| Panel method | Contract |
|---|---|
| `p:title(text)` `p:help(text)` `p:columns(columns)` | replace the title, hint or column definitions; a column is a title or `{title, width}` |
| `p:status(left, right)` | replace contextual status text for this panel’s workspace; remains separate from global task/error/warning indicators |
| `p:cursor([row])` | waits: optionally select a one-based row, then return the current row, or nil for an empty/closed panel |
| `p:is_open()` | whether the Lua handle has observed the panel as open; does not wait for UI messages |
| `p:close()` | close the panel; subsequent closes are harmless |
| `p:hide()` `p:show()` `p:focus()` | hide without closing, show again, or show and focus |
| `p:preview(book_or_text)` | pin the preview to a book id or explanatory text; nil resumes following rows |
| `p:height(share)` | resize to a fraction of the screen, from 0.1 to 0.9 |
| `p:keys(keys)` | replace the list of keys handled by the panel |
| `p:tabs(names, current)` | replace tab labels and the selected one-based tab; a click reports `"<Tab>"` and its index through `p:wait()` |
| `p:send(action [, row])` | queue an event for this panel from another task; it does not invoke an action handler itself |

`uiman.list` shows a sequence, one item to a row, and `uiman.form` a
record, one field to a row. Each waits until it is closed, and reads its
items again after each key it handles and each event it refreshes on.
Without the interface (`lulibre run`) a list prints its rows.
Both take `uiman.panel`'s `title`, `help`, `columns`, `follow`, `preview`,
`height`, `side`, `focus`, `dialog`, `pass`, `screen`, `keys` and `workspace`.

A list's keys are a screen's actions: `scrnman.create` names the screen
and its actions, with the keys each is on by default and what it does;
`keymap.set(screen, key, action)` rebinds them as it rebinds a place's
(keys.md), and the list's bar shows the hint's actions with the keys they
are on now. Panel movement, form editing, screen actions and explicit `keys`
take precedence over normal bindings; otherwise commands and Lua function
bindings are available. Auxiliary information panes and the preview inherit
the owning screen’s actions and command book. Focused preview bindings take
precedence over inherited actions, and navigation stays in the focused pane.

An explicit `pass = "preview yank"` restricts other normal commands by their
complete first word. Common utility commands remain available: `help`,
`console`, `messages`, `prompt`, `focus`, `split`, `close`, `only`, `resize`,
`preview`, `yank`, `source` and `config`. The restriction filters every candidate,
including longer sequences and retries after an invalid prefix. Unlisted
commands and functions cannot pass through a shared prefix. Without `pass`,
normal bindings have no such restriction. A dead prefix retries its last key
in all scopes. Focus and input-mode changes clear the pending sequence;
keymap changes apply immediately. Prompts, pickers and text selection keep
their own keys. For lists without a named screen, `keys` explicitly claims
single keys; otherwise the keys of `actions` are claimed automatically.

    scrnman.create("todo", {
      actions = { { "mark", "t", "tag the book todo" } },     -- name, keys, what it does
      hint = { "mark" },                                     -- shown in the bar
    })
    uiman.list {
      title = "books", screen = "todo", columns = { "Title", "Authors" }, follow = true,
      items = function() return bookman.books("tag:none") end,   -- a list, an iter, or a function giving one
      row = function(b) return { b.title, b.author, id = b.id } end,
      actions = { mark = function(b) return store.apply({ { book = b.id, field = "tags", value = "todo", op = "add" } }) end },
      refresh = { "records_changed" },     -- or { records_changed = function(ev) ... end }, run first
    }

    uiman.form {
      title = "pages", record = function() return { pages = setman.get("pages") } end,
      fields = { { "pages", "Pages read" } },                  -- names, or { name, label }
      edit = function(field, value) setman.set(field, value) end,
    }

| | |
|---|---|
| `items` | a list, an iter, or a function giving one |
| `row(item)` | the item's cells, with `id=` (a book) and `style=` as a panel's rows; by default the item itself when it is a table, else the item as text |
| `screen` | the screen it is (`scrnman.create`); a form's keys are the place `form`'s (`edit`, on e and Enter), and a screen given to it adds its actions |
| `actions` | `{ [action] = function(item, i) }`: what one of the screen's actions does to the item under the cursor; its error, raised or nil and why, is shown |
| `refresh` | event kinds that read the items again |
| `record` | a form's record: a table, or a function giving it |
| `fields` | the fields a form shows, in order; by default every one, by name |
| `edit(field, value, record)` | takes a field edited by the screen's action `edit`; nil and why refuses it |

In Review, editing a field offers its displayed proposal alternatives. For
authors, tags, publisher and series, related-book and library values follow,
most used first. `Tab` inserts the highlighted value; lists complete one item
after their separator (` & ` for authors, `, ` for tags, identifiers and
languages). Suggestions read the current index and already loaded proposals;
opening the editor does not extract files or start proposal requests. The direct
`:edit` form edits the focused book’s live fields, including when opened from
Review. These edits change live data; the stale-book settings govern affected reviews.

## Tasks, processes, indexing: taskman, utils

| | |
|---|---|
| `taskman.spawn(fn, ...)` | a task running `fn(...)`; its id |
| `taskman.spawn_named(name, fn, ...)` | a named child task running `fn(...)`; its id; logs start and outcome at info level |
| `taskman.name([name])` | the calling task's name; with a nonempty name, renames the task and enables outcome logging |
| `taskman.sleep([ms [, reason]])` | waits: ms milliseconds, or with none until `taskman.wake`; optional diagnostic wait reason |
| `taskman.wake(id)` | ends task id's sleep now, timed or not: true if it slept |
| `taskman.self()` | the running task's id; nil outside a task |
| `taskman.yield()` | waits: the other tasks take a turn |
| `taskman.tasks([history])` | detached active-task snapshots; true also includes up to 128 recent terminal outcomes |
| `taskman.cancel(id)` | requests cancellation; returns whether the task was found; resources close as the task stops |
| `utils.exec(argv [, {stdin=, cwd=, timeout=}])` | waits: `{code=, signal=, stdout=, stderr=, timed_out=}`; nil and a message if startup failed; timeout is milliseconds |
| `utils.index{pages=, force=, retry=, filter=}` | waits: index files; returns `{files=, queued=, ok=, failed=, missing=, seconds=}`, or nil and a message; joins an active indexing run |
| `utils.md5(path)` | waits for an uncached hash: 32 hexadecimal digits, or nil and a message; cached until file size or modification time changes |

Each task snapshot contains `id`, `parent` (0 for a root), `name`, `state`,
`reason`, `error`, `created_ms`, `changed_ms`, `finished_ms`, `deadline_ms` and
`age_ms`. States are `runnable`, `running`, `waiting`, `cancelling`, `completed`,
`failed` or `cancelled`. Terminal tasks appear only when history is requested.
Clock fields use the process's monotonic millisecond clock; 0 means no finish
or deadline. `age_ms` stops at completion. Names and reasons are bounded in
diagnostic snapshots; an error summary retains only the first line, at most
159 bytes. Full errors continue to use the normal log. Parent ids identify the
spawning task and can outlive the parent; they are not cancellation groups.
History is session-local and resets with `:restart-scripts`. Returned tables
are copies and changing them does not modify scheduler state.

`:tasks` reads the interface's incremental task snapshots, without asking the
Lua thread. It therefore remains available while a Lua task is busy. The page
shows current names, states, parent ids, age, wait reasons and timer deadlines.
`:tasks history` includes recent completed, failed and cancelled tasks. These
pages are snapshots; reopen the page to update it. A bounded recent history
does not replace file logging. Named-task start/outcome records include ids,
labels and duration, without arguments, request identifiers or document text;
choose labels accordingly. Review readiness remains in Review's progress and
status rather than generic task state.

The [API inventory](api-coverage.md) maps native modules to their reference
sections and distinguishes public extension points from internal helpers.
The generated reference documents Lua modules; `:help` reads the installed
Markdown guides rather than generated HTML.

## Coordinated panel updates

Rows may supply a unique string `key` and integer `revision`. The key identifies
an item independently of its book `id`; the revision identifies its displayed
content. Keys cannot contain zero bytes. `p:rows(rows)` preserves the selected
key and its viewport offset. If that key disappears, selection falls back to
the nearest remaining numeric position.

`p:update { rows=rows, title=title, detail=band, cursor=key, status={left,right} }` sends a single UI operation. List panels can also receive `ranges={{first=..., remove=..., rows=...}, ...}`.
Ranges use ascending, one-based positions in the previous list. A zero removal count inserts rows,
and an empty row list deletes the range. Selection follows the displayed key.
It preserves the selection the UI has when the message arrives, including
navigation performed while delivery was pending. It reports `<Update>` through
`p:wait()` after application. `detail` optionally attaches an evidence panel. `cursor` optionally selects a
logical row key in that same operation, so the update notification and initial
evidence read refer to the requested row. A missing key preserves selection.

`p:wait()` returns `action, row, value, displayed`, where `displayed` contains
`key`, `revision` and `near_end` captured on the UI thread. `near_end` reports
that the selected row is within a viewport plus two rows of the loaded end. Existing callers may continue
using the first two or three results. Actions are queued without eviction;
movement, refresh, reload and update notifications are coalesced.

`p:detail(key, revision, rows)` updates the attached evidence panel only while
that key and revision remain selected. A selection change clears obsolete
evidence on the UI thread. Closing either panel makes later delivery harmless.

`uiman.list` accepts `key(item)` and `revision(item)` callbacks. Supply stable
keys for mutable lists. Revisions are generated from displayed cells and the
optional semantic revision callback. A queued action for changed content is
refused with a message. Evidence callbacks run in a separate task, with one
reader per view; navigation replaces the requested destination while a read
waits. Closing the view cancels its reader.

`on_open()` runs after the initial list and evidence band are created, before
waiting for actions; it also runs when focusing an already open list. Use it to
start work that must follow panel creation. `cursor()` may return a logical item
key after publication to select it and refresh its evidence. Returning nil keeps
the current selection and viewport.

`uiman.list` also accepts `status()` returning `{left,right}` for publication, and
`on_select(item, row, displayed)`, called for delivered selection
moves and updates. Returning true republishes state changed by acknowledging
arrivals. The callback receives the actual item, and must not assume a row is
visible merely because it is present in the list's data.

A list's refresh callback may return false to suppress publication for an
unrelated event. Review uses this for proposals outside its loaded book groups;
operation-wide progress is published at work-group boundaries.

A list’s `workspace` selects its workspace when opening; auxiliary views inherit
that placement. `uiman.list` returns true after closing, false when focusing an
already open panel, and nil in headless mode. Offscreen updates and closure do
not activate a parked workspace.

`wit.track_many(books, review)` records captured membership in one transaction
with bounded parameter groups. `wit.summary(review)` returns `books`,
`submitted`, `proposals`, `fields`, `accepted` and `unresolved` across the complete
review. `wit.books` uses persisted first-visible-proposal arrival order.
`wit.sync()` obtains Sync’s separate persistent review without selecting it as
current; `wit.sync_scope(books)` aligns its membership with staged files while
preserving accepted values in field history.

`wit.accept_many(candidates, review)` accepts captured displayed candidates in a
single transaction; each candidate supplies `id` and optional `edited`.
`wit.reject_many(candidates, review)` rejects captured alternatives together.
Neither operation writes to calibre. Ordinary candidate reads exclude rejected
alternatives; `deep=true` includes them. `wit.filter_sources(review, allowed)`
retires unselected metadata contributions while preserving accepted references.
`net.records(book, found, {services=...})` and
`lulib._sources.of(book, file, found, services)` apply the same selected service
set to cached records. A service’s `offline=true` puts it in local preparation
even when it does not cover a network counterpart.
