# Workflows

lulibre reads calibre's `metadata.db` and the book files, and never writes
to either itself. Every change goes to calibre through `calibredb`, and the
journal records it with the value it replaced and where the new value came
from. `u` puts the last change back.

Most actions apply to the **selection**: the range selected with `V`, or
else the marked books, or else (in a grouped list, with the cursor on a
heading) every book under that heading, or else the book under the cursor.
A command given a filter (`:propose author:unknown`) applies to the books
the filter finds instead.

## The list as a tree: `gh`

The list can be grouped under headings and browsed as a hierarchy, without
leaving it:

| Grouping | Headings |
|---|---|
| `author` | each author; a book by two authors appears under both |
| `subject` | the tags as a tree, split at calibre's ".": `math`, inside it `number-theory`, inside that `additive` (`math.number-theory.additive`); a tree only when calibre shows tags as one (Preferences → Look & feel → "Categories with hierarchical items"), each tag as it is otherwise |
| `series` `publisher` `year` `format` | each value; years newest first |
| `folder` | the folders of the calibre library, as it is filed on disk |
| `none` | the plain list |

`gh` chooses the grouping (`:group subject`), and `gH` goes back to the
plain list. A heading shows how many books are under it, and `◐` or `●`
if some or all of them are marked.

| Key | |
|---|---|
| Enter, `l`, `→`, `zo` | open a heading |
| `h`, `←`, `zc` | close a heading. On a book, close the heading the book is under; on a closed heading, move to the heading that contains it |
| `za` | open or close |
| `zR` `zM` | open or close all headings |
| a click on a heading | open or close it |
| `Space` | on a heading: mark every book under it (or unmark them, if all are marked) |
| `e` | open the edit form for the book, or for every book under the heading |
| `r` | review the proposals waiting for the book, or for the books under the heading |
| Enter on a book | open the edit form |
| `s` | choose the order of the books (`:sort title`, `-year`, `-added` ...) |

`:group count` puts the largest headings first, and `:group name` sorts
them by name again. Books with nothing to group by appear last, under
`(none)`. Filters and searches work as usual: a filter keeps the headings
that still hold a book, with counts of the matches, and a search opens the
headings that hold a match. A list of forty books or fewer starts with its
headings open, and a longer list starts with them closed. lulibre remembers
the grouping between sessions.

## Reading the files

lulibre reads the first `pages` pages of every book's file into its index,
as lines: each line's text, size, place on the page, and whether it is
bold, italic or starts a paragraph. Reading runs in the background when the
interface starts (`auto_index`), and `:index` runs it now; a file is read
again only when it changes.

A file's text is judged as it is read: enough letters, few characters no
font could map, enough words that look like words. With `ocr = "auto"`,
tesseract reads the first `ocr_pages` pages of a file whose text is not
usable; with `ocr = "always"`, every file's. OCR's lines come with their
place and size too, and its text replaces the file's own when it is usable
or the file's is not. Turning OCR on later reads again the files that
wanted it.

Each file has one outcome, and each is a filter:

| Filter | |
|---|---|
| `is:read` | usable text |
| `is:ocr` | the text layer was not usable; OCR's is |
| `is:ocrfailed` | not usable after OCR either |
| `is:noocr` | not usable, and OCR is off or tesseract is not installed |
| `is:unreadable` | the file did not open (`lulibre show ID` says why) |
| `is:missing` | no file at the recorded path, or no file at all |
| `is:unread` | not read yet |

`lulibre stats` counts each. `text:` searches the text by paragraph.

## Editing: `e`

The edit form has one row per field for the selected books, with the
value each has now (the first book's, for several) and the value it is to
get.

| Key | |
|---|---|
| `Enter` `e` | type a value |
| `x` | drop the field's change |
| `w` | write every change, to every book in the form, as one change |
| `q` | close without writing |

These are the keys of the place `form`, which `keymap.set("form", key,
action)` rebinds ([keys](keys.md)).

In a list field (authors, tags, identifiers, languages), `+x, -y` adds
and removes values and leaves the rest alone. That is how you add one tag
to two hundred books. An empty value blanks the field.

### Selecting text with the keys

`v` puts a cursor in the preview's text. `h` `j` `k` `l` and the arrows
move it, `w` and `b` move by words, `0` and `$` go to the ends of the line,
and `gg` and `G` to the ends of the page. `v` starts a selection at the
cursor (and cancels it if pressed again), and `V` selects the line. `y` or
Enter copies the selection (or the line, if nothing is selected) and gives
the keys back. `Esc` or `q` leaves without copying. `]` and `[` still turn
pages.

### Copying from the page

The preview usually shows the title page, with the title and authors on
it. Drag over them with the mouse (or double-click a word, triple-click a
line) to copy them. In a field, `<C-v>` or a middle click pastes them as
one line. This works while the field is open, and `<PageUp>` / `<PageDown>`
or the wheel scroll the preview meanwhile.

Inside tmux, the copy also goes to a tmux paste buffer, so text copied in
another pane pastes the same way.

## Proposals and review: `gp`, `gr`

`gp` (`:propose`) opens review immediately, then reads the selected files for
local proposals. Review initially loads up to `review_batch` books (25 by
default). Scrolling toward the end loads the next group automatically. This
also applies when reopening saved results with `gr` (`:review`). Saved reviews
keep the existing filter to books with visible proposals; an active operation
counts submitted books while waiting for their first proposals. Proposal work
continues independently of which groups are loaded, yielding between books.
Closing review lets generation continue; press `S` in review to stop it.
Actions over the review, including selecting or writing its suggestions, apply
to its complete scope, independently of loaded groups. Books appear when their
first visible proposals arrive and append at the end. Later witnesses, reranking
and reopening keep that order. Older reviews recover order from their earliest
retained visible candidates; erased history cannot be reconstructed.

After the first local work group (`propose_batch`, also 25 by default), cached
answers and datasets on this machine contribute more choices. Each dataset is
scanned once for the captured selection, rather than once per review group.
Online services, when enabled, use their own request batching and pacing.
Late suggestions append to Space's alternatives without changing the displayed
or accepted choice. Generation retains the original scope, review and settings
when another review is opened. Operation progress lasts for the current script
session; saved contributions and decisions persist.

The status bar’s proposal and field totals count the candidate
choices across the complete review. `⟳` means local preparation, source
lookups or reranking are pending; `!` signals a failure. `✦ n new in m fields`
identifies arrivals in fields not yet visited, including collapsed or offscreen
fields. Visiting a field acknowledges its currently available arrivals. Initial
saved suggestions are not marked new; markers belong to the open view. Arrival and readiness indicators precede the author and title; aggregate counts
remain in the status bar.
The same readiness indicator covers `E` (additional sources), including after
closing and reopening review. `S` stops that work as well as proposal generation.

A proposal comes from a **parse**: a grammar's reading of the file, or an
online record. A grammar is a pattern over the text that knows where a
kind of book states its title, authors, publisher or year: the largest
lines at the top of the first page, the bold line after the series name.
lulibre comes with one, `pages`, which reads cover sheets, cataloguing blocks,
copyright lines, series and journal headings, and the title page by its lines' roles;
grammars written for an author, a publisher or a series are added in Lua (see [the
Lua API](api.md)).

A value is scored on its own, from how sure the reading that gave it is, whether
the book's sources (the record, the file's own metadata, the online answers kept for
it) agree with that value, and the record of review decisions on where it came from,
once the journal holds a hundred of them. The settings `rank_coverage`, `rank_agreement`
and `rank_track` weigh the three, and the last two count only where they have something
to say. Review's From column names the reading: title page, by-line, cover sheet,
cataloguing data, copyright line.

What is worked out from a file is kept: what each grammar finds, the file's
identifiers, how much of a value is on its pages. A new online answer or a
changed setting only ranks again; nothing is read again until the file is.

An identifier is taken as the file's own if its metadata says so, or, before
any references or bibliography (those words alone on a line, from `id_refs_from`
of the way through the document on), if an ISBN has its label, or a DOI or arXiv
number is near the top (`id_top`), or a DOI begins a line with its label, or
an arXiv number has its margin stamp. An online record is compared with the
pages before it counts: its title scores `min(1, check_title_k * found / words
+ check_title_base)`, without small words; its authors found add up to
`check_authors`; a page count further from the file's than `check_pages` means
it is another book, and no page count means nothing. At `check_same` it is
this book. When such a record comes by the file's own identifier, and all of
them agree (several ISBNs of one work do), the book's match is clear: its
values score from `score_identified` up to 1 by how much of them is on the
pages, and the other parses' values for those fields are kept but not shown.

A field's proposal is the best-scoring value, and the others its alternatives.
A value the record already has is not proposed, nor one a decision has already
gone against. The initial pass shows up to `propose_values` values per field, none
scoring under `propose_min` or, where the field has a value, under
`propose_over`. `:review deep`, or `z` in review, shows the rest too, with
records the pages did not bear out. Later sources may append further qualifying
values without removing earlier alternatives to enforce that initial limit.

The four workspaces are **1 Library**, **2 Review**, **3 Sync** and
**4 Configuration**. Switching tabs retains their windows, cursor, viewport and
preview. Library marks remain in Library; Review commands receive its selected
book. Sync uses the same field-review controls and follows staged files from
the configured sync folder, including later folder scans. Its contributions
belong to a separate persistent review. Saved-review selection and manual book
membership belong to Review; Sync membership follows the folder.

The bottom bar names the active review (or `Review N`) on the left. Review
counts cover the complete review: books with proposals versus submitted books,
accepted fields, unresolved fields, `` proposals and `⫶☰` fields. An unresolved
field has visible proposals without a accepted candidate in this review. The counts
include books beyond the currently loaded rows. Global `⏳︎` tasks, `` unseen
errors and `` unseen warnings remain visible across tabs. Icons are monochrome. Global counter sections reserve at least five digits,
keep zero counts visible and retain any larger width reached during the session
so changing counts do not shift neighbouring icons. Book headings
show author and title, without database ids or repeated proposal counts.

Review puts information and page evidence in the upper left, with the preview
in the upper right (60/40 by default), and the field list across the bottom
(about 30% of the height). The information pane shows the selected value,
live and accepted values, its source and a matching passage with a page number.
Press `i` on a field to jump to that passage. Evidence comes from indexed text;
a changed file or selected book requires choosing the evidence again. `[` and
`]` turn preview pages from any review pane.

Expanding all fields includes live identifiers as separate `id:doi`, `id:isbn`,
and other identifier rows. Proposed identifiers use those same field identities.

In review, one row per field:

| Key | |
|---|---|
| `a` | accept the displayed field and advance; on a book header, accept the book’s displayed proposals and advance to the next book header |
| `A` | accept the displayed/default choices for all unresolved fields in the complete review |
| `Enter` (`e` also works) | edit this review’s accepted value (or live value), then accept the manual entry |
| `c` | accept a manual blank for this field; write still requires confirmation |
| `r` | reject the displayed proposal |
| `u` | take the mark off |
| `Space` | show the next alternative |
| `w` | confirm and write this review’s field decisions |
| `W` | confirm and write this review's own suggestions |
| `f` / `F` | display this review’s suggestion for the field / all fields in scope, without accepting it |
| `Alt+c` | clear books with stale selected fields |
| `C` | regenerate changed fields using the original generation choices |
| `z` | show or hide what the review otherwise doesn't |
| `s` | name the review |
| `o` | open another review |
| `n` | start a new review |
| `d` | discard the review |
| `Alt+a` | add books to it, by a filter |
| `E` | ask the online services about its books |
| `p` | drop the proposals whose value the record now holds (`review_prune` does so by itself) |
| `x` / `X` | expand or collapse all fields for this book / all loaded books |
| `Alt+x` / `Alt+X` | expand or collapse only proposed fields for this book / all loaded books |
| `i` | show the selected value’s matching passage in the preview |
| `S` | stop this review's proposal generation |
| `q` | close |

Each review owns its proposals, pending manual entries and accepted decisions.
Live shows the library value; Accepted shows this review's pending decision;
Proposed initially shows this review's suggestion. Accepting in another review
does not change these columns or mark this review stale.

On a field with a proposal from this review, Space cycles its alternatives first,
then alternatives from other reviews, labelled with their review ids. Accepting
one of those values creates a decision in this review and preserves its origin.
A field without this review's proposal cannot acquire another review's proposal
by default. Editing explicitly offers saved accepted values, active proposals
and pending manual entries from other reviews.

Rows keep their book and field identities as sources arrive. Expanding preserves
the selected field and scroll position; collapsing selects its
book heading, and expanding restores that field when available. `review_expand`
selects automatic behavior: `never`, `all`, `proposals` (default), or `arrival`. The Choice column shows the
displayed alternative's position and total. Badges describe cached page evidence:
`●` all proposed words found, `◐` some words, `○` no words, `=` full coverage for
both proposed and live values, `✗` full coverage only for the live value, and `·`
unchecked. Confidence remains a separate score; page coverage alone does not
establish that a record identifies the book. `✓` marks acceptance and `!` flags
a changed baseline.

Rejecting a field rejects its currently offered alternatives; rejecting a book
header rejects its pending proposals while preserving already accepted choices.
Rejected fields and books leave the ordinary pending view. `z` can show rejected
and hidden contributions for inspection. Completed written items leave Review;
remaining books keep their arrival order, and removal selects the next book’s
header. Sync continues to show files awaiting addition or removal from its folder.
Bulk acceptance uses one database transaction and does not write library values.

Writing asks `(y/N)`; only `y` submits the captured values. A newer choice made
while a write waits remains pending. A manual edit outside review changes the
live value without accepting a proposal in a review.

A live change to a field selected for proposal generation makes the book stale,
even when that field received no proposal. By default, `clear_on_stale_field`
removes the entire book from the review. `clear_on_changed_identifier` also
removes a book when an identifier changes outside the selected fields. Unrelated
field changes do not remove the book. Late source results cannot restore a
removed book; explicitly proposing the book again can.

With automatic clearing disabled, affected fields show
`<value changed; proposal stale>`. Before writing, a picker counts stale decisions
and books and shows the first affected decision:

| Action | Effect |
|---|---|
| Write | Authorize the displayed stale book, then continue checking the batch. |
| Write all | Authorize all stale books in the pending batch. |
| Clear | Remove the displayed book from this review when the write is confirmed. |
| Clear all | Remove all stale books in the pending batch when confirmed. |
| Skip these | Retain the books and abort all pending writes. |
| Cancel | Abort without writing or clearing books. |

If a selected live value changes again before submission, start the write again
to confirm the updated batch. A clear skips a book whose reviewed proposal
disappeared while confirmation or another book’s write was pending. A book
removed and added back keeps its new proposals and decisions.

In the Library edit form, Tab takes the highlighted field suggestion. Authors,
tags, publishers and series also offer values from related books and the library.
When editing a list, Tab completes the last item and keeps earlier items and
any leading `+` or `-` operator. Review decisions are independent of these edits.

Acceptance, including automatic acceptance, and submitted manual entries enter a
separate history for each book and field. `field_history_limit` defaults to 10
and is available in Configuration. Values are distinct and retained FIFO;
selecting an existing value does not move it to the back. History survives clearing
or discarding reviews. Unaccepted proposals do not: discarding a review deletes
its proposals and pending decisions. Metadata source caches are separate.

`Alt+c` clears stale books; `C` regenerates changed fields with the review's
captured choices. Older reviews without captured choices cannot rerun them.

Writing is an operation like any other, and `u` in the list puts it back.
Every decision, rejections too, goes into the journal with the parse that made
the proposal: that is what a parse's record is measured from, against each
field's value as it stands now.

## Holding the records against the files: `:verify`

`:verify` lists the books whose pages leave something of the record unborne: a
title scoring under `check_same`, authors none of whose names are there, an
identifier that stands only among the file's references, or a file that can't be read.
An identifier not found says nothing: only the first pages are read. It goes by
what was kept and reads only files not read before. It changes nothing, but
`r` proposes for the book under the cursor, adding it to the current review, and
`R` for every book listed. `z` lists the rest too.

`:verify written [ls] [since SNAP] [filter]` goes back over what lulibre itself wrote, with
each book's file deciding: a title or authors the pages don't show, where what was
there before is shown, go back; a DOI, ISBN or arXiv number it added that stands in
the file only as a cited work's, or whose kept record is plainly another work's,
comes off; one it took off that the file's own metadata names goes back on. Values
typed by hand are left alone, as are changes made outside lulibre and files that
can't be read. It asks nobody, and changes nothing until `p` proposes them into the
current review or `w` writes them, after a snapshot.

## The sync folder

The files in `path.sync` are shown by `gS` or `:source sync` as books, and
everything that works on a book works on them: filters, the preview, `:propose`,
review. What you change stays in lulibre until the file is added.

| | |
|---|---|
| `:sync` | a dialog on the selected files: add, add and take out, or drop; propose first if you like |
| `:sync add [filter]` | add them to the library, with what lulibre knows of them |
| `:sync move [filter]` | add them, and take them out of the folder |
| `:sync drop [filter]` | take them out of the folder without adding them |
| `:sync beside`, `gb` | the waiting files in a column; the library's list follows the file under the cursor |
| `:sync DIR` | take a folder as the sync folder for now |

In a review, `y` does what `w` does, then adds the review's files to the library:
the same review, ending in sync instead of write. Proposals still waiting go with
a file into the library. A file taken out of the folder goes to `dropped/` beside
the index. `:undo` takes what was added back out of the library, and brings a
file taken out back into the folder with what lulibre knew of it.

## Rewriting values

These propose a value worked out from the value a field has, adding it to the
current review, first among the field's values; they change nothing until the
review writes them. With no filter, each works on the selection.

| | |
|---|---|
| `:rewrite titlecase [all] [filter]` | titles in CAPITALS, or with `all` any title, in title case |
| `:rewrite notation [filter]` | titles with their mathematics in Unicode: SL₂(ℤ), read from the title page where it has them |
| `:rewrite authors [filter]` | one "author" that is several people, by default every such book |
| `:rewrite tags [filter]` | tags under their canonical names, by default every book |
| `:rewrite levels [ls \| write]` | tags whose levels are split with "/", as calibre writes levels, with "." |
| `:rewrite clear FIELDS [filter]` | blank fields: title authors tags identifiers pubdate publisher series, or t a s i d p e |
| `:capture [pattern]` | pull fields out of the selected books with a pattern, `%author% - %title% (%year%)`, and propose them |

`:verify junk [filter]` marks and lists the books whose title or author is plainly not one.
`lulib._rewrites.list` holds the rewrites: yours is a field and a function from
value to value.

## Looking books up: `:enrich`

`:enrich` asks the online services about the selected books, by their
identifiers: Crossref and OpenAlex by DOI, zbMATH by DOI or arXiv number, Open
Library by ISBN, arXiv by arXiv number. `:enrich titles` also searches Crossref
by title for books with no identifier to ask by; such a record has to agree with
the book's title and authors as well as its pages, and never counts as a clear match.

Databases kept on this machine answer without asking anybody, and what one of them
has isn't asked of the service: arXiv's snapshot, Open Library's dumps, zbMATH's
links to arXiv. `:datasets` is a dialog that says what is here and fetches what you
tick; `:datasets list`, `:datasets fetch NAME... [force]`, and `:datasets add FILE...`,
for a file fetched some other way, are the same by hand. `:enrich offline` asks
nobody. `:enrich titles` looks for the titles in arXiv's snapshot as well, when it's
here, and asks Crossref only about those it doesn't have.

From a shell, `lulibre datasets` (or `make datasets` in the source tree) lists
datasets and asks which to fetch. Enter names or numbers, or `all`; blank input
or EOF fetches nothing. This command needs no calibre library.

    lulibre datasets list
    lulibre datasets fetch arxiv zbmath
    lulibre datasets fetch openlibrary --force
    lulibre datasets add "/path with spaces/arxiv.json"

`fetch` validates every name before starting downloads and skips fresh files.
`--with PROGRAM` selects a Kaggle executable. `add` links files into the folder
beside `path.netdb`; it does not copy the data. Failed downloads or adoptions
return a nonzero status, including when other requested operations succeeded.

### Reuse existing datasets

Run `lulibre datasets add` with the files you already downloaded, including dated
Open Library dumps. Adoption recognizes the source file's name and links the
file under the standard name beside `path.netdb`. No download or copy is needed:

    lulibre datasets add "/srv/metadata/arxiv-metadata-oai-snapshot.json"
    lulibre datasets add "/srv/metadata/ol_dump_editions_2026-11-01.txt.gz" "/srv/metadata/ol_dump_authors_2026-11-01.txt.gz"
    lulibre datasets list

Use the same `path.netdb` setting for adoption and lookups. For a different cache
location, set it in configuration or pass `-o path.netdb=/path/to/net.db` before
`datasets`. Files elsewhere are used after explicit adoption; lulibre does not
search neighbouring directories or choose among dated copies. If the source is
moved or removed, adopt its new path again. An existing link remains available
until its replacement succeeds; a failed adoption preserves the previous file
or link. Directories and other non-regular files are rejected.

For arXiv, prefer `arxiv-metadata-oai-snapshot.json` when available: the snapshot
includes DOI and submission dates. Derived `arxiv.json` or `arxiv.zip` files are
also supported, with fewer fields. For Open Library, adopt both the editions and
authors dumps to resolve author names. Availability and age come from the linked
files and their modification times, rather than inspection of the source's
publication date. Adoption does not refresh a dataset. Downloads happen only
through an explicit fetch; `--force` requests a refresh even when a file is fresh.

### Cached answers and service limits

Each answer is kept in `path.netdb`, and a kept answer is not asked for
again. An answer is a source of agreement for the parses, and a parse of
its own: it proposes, ranked beside the grammars'.

Each service is asked no sooner than its pace (arXiv every 5 seconds,
Open Library and Crossref title searches every 2, Crossref DOI every second).
Crossref DOI and Open Library
lookups send up to twenty identifiers per request, and arXiv sends up to forty.
DOIs containing commas or whitespace go directly to Crossref’s single-record
endpoint. Each returned record is cached under its own identifier,
and a service that says it is asked too much is left alone for a while.
Pacing and requested pauses survive quitting or restarting scripts. Processes
sharing `path.netdb` coordinate one request at a time per service rate group;
Crossref's DOI and title paths share a group. A paused service reports the pause
instead of retrying automatically. Cached answers remain available during a pause.
Malformed JSON/XML replies, arXiv error feeds, unexpected identifiers and
incomplete batch lists are reported as failures and are not cached as missing
records. arXiv checks Atom namespaces and result counts before caching any entry;
only a complete feed can establish that an identifier was not found.
Online arXiv lookups need the `luaexpat` rock (`lxp`) for the Lua version used by
lulibre. Install runtime rocks with `make rocks` and configure `mod_tree` for a
user-level tree. A missing parser is reported before sending a request.
A valid no-match response is kept for thirty days. An explicit enrichment action
can ask again after a failed reply; no fallback requests are sent automatically.
Nothing is asked but on command. `contact_email`, when set, goes with each
request; some services answer faster for it.

## History and snapshots

Every change goes into the journal with its old value, and lulibre also logs what
changed in calibre by other means, each time it reads calibre's records, in batches
labelled "outside". `:history` lists the batches, newest first: Enter shows a batch's
rows, `u` puts it back, `a` hides what changed outside.

A snapshot is a position in the journal, not a copy of the library. `:snapshot NAME`
takes one, `:snapshot` alone (`gz`) shows what going back to each would do, and
`:rollback SNAP` goes back to it, after showing that and asking. It takes a snapshot
of its own first, and going back to that rolls forward.

| | |
|---|---|
| `exact` | put back changes made outside lulibre too |
| `unsync` | books added from the sync folder leave the library, their files to `unsynced/` in the folder; otherwise they go back to how they came |
| `fields` | fields only: no book is brought back, removed or taken out |

`:snapshot import FILE [NAME]` makes a snapshot from a copy of calibre's `metadata.db`,
such as one kept from before lulibre.

## Looking after the library

| | |
|---|---|
| `:remove [filter]` | remove the selected books from calibre, to its recycle bin; `:undo` puts them back, under new ids |
| `:dupes`, `gd` | books whose files hold the same bytes: keep one of each (`Space`), skip a group (`s`), remove the rest (`D`). What the others knew is proposed for the one kept |
| `:orphans`, `go` | records with no file, files with no record, broken links in your own folders, empty folders. `Space` says what to do about a row, `w` does it; `:orphans write` does what is suggested. Files taken out go to `orphans/` beside the index |
| `:embed [filter]` | write calibre's metadata into the selected books' own files |
| `:columns [push \| remove]` | calibre columns for `#partof`, `#part` and `#parts`; `push` copies lulibre's values into them |
| `:offline [cancel JOB \| retry \| restart]` | what waits for nothing to hold the library. `restart` stops the content server, by `server_stop` and `server_start` or else its systemd unit, and starts it again once they're done |

## Changes, and who has the library

calibre lets one program at a time have a library open. lulibre watches
for it: when calibre's content server has the library, changes go through
the server (the settings `server`, `user`, `path.password`); when nothing
has it, straight to the folder; while calibre's own program has it,
changes wait, and run once it closes. calibre's lock is one for all of a
user's libraries: while a calibre program has another library open (a
copy of this one, say), changes wait too. Changes that wait are in the
journal, and run at the next start if lulibre is closed first.

With `embed`, each change is also written into the books' files
(`calibredb embed_metadata`, once per change), so other programs see it.

## calibre's server and lulibre's systemd units

When calibre's content server runs as a systemd unit, three settings say
which units of lulibre's go with it:

| Setting | |
|---|---|
| `server_hook = true` | `lulibre.service`, run before each start of the server's unit: `lulibre offline` reads calibre's records and makes the changes that wait for nothing to hold the library |
| `opf_writer = "server"` | a drop-in on the server's unit (`lulibre-opf-writer.conf`) that starts it through `contrib/calibre-server-opf.py`, so calibre's own opf writer runs in the server; not made on a unit with sandboxing or hardening settings, where the change is shown instead |
| `server_restart_at = "HH:MM"` | `lulibre-restart.timer`, which restarts the server every day at that time |

`:units` shows what would change and why not where it cannot; `:units
apply` makes it: a user unit's files directly, a system unit's with sudo,
in the terminal, after asking, and a restart of the server, asked. When
one of the three has been set (init.lua, the command line, the saved
state), the interface keeps a user unit as they say when it starts;
left at their defaults, nothing is touched. Changing one in the
Configuration tab applies it at once.

## When something goes wrong

`` ` `` opens the log console. The status line counts errors until the
console has shown them. If lulibre itself crashes,
`~/.local/state/lulibre/crash.log` has the backtrace.

The proposal dialog and Review’s `E` action offer individual source checkboxes.
Local sources show readiness and their configured directory; “not linked” means
the application has no configured file there, not that the file does not exist
elsewhere on the machine. `proposal_sources` can be `all`, `none`, or a comma
separated list of service names. This selection controls cached records as well
as new requests. Applying a new source selection retires unselected suggestions
from this review while retaining accepted references. Online requests still
require explicit permission in the dialog; local dataset services run offline.

Article, chapter and preprint venues are not imported as book publishers or
series. Crossref supplies publisher/series for whole-book record types;
OpenAlex contributes a recognized publisher only for a book hosted outside a
repository. Source provenance remains attached to every contribution.


### Proposal source and score controls

In `:propose -i`, **Fetch missing records from selected online sources** permits
network requests. With this off, selected online sources can still contribute
records already in the cache. Source checkboxes control both cached records and
new requests. Local dataset checkboxes control dataset lookups; they do not
disable parsing the books’ files or reading embedded metadata.

`propose_min` is the minimum score for displaying a new proposal.
`propose_over` is the minimum score for displaying a proposal over a populated
field; its default is 0.95. Neither setting accepts proposals. The separate
auto-accept control applies only to empty fields and defaults to 0 (disabled).

Accepted choices belong to an exact review. Repeating proposal generation in
that review preserves its pending decisions, including choices below the current
score thresholds or from sources no longer selected. A separate review starts
without those decisions. Other reviews contribute alternatives only through
explicit cycling or editing; `w` writes this review's decisions only.
