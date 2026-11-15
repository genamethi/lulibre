# Configuration

lulibre needs no configuration beyond where the library is. Settings come
from four places, each laid over the one below where it sets a value:

1. the command line: `-o name=value`, `-L DIR`;
2. what Lua sets: `setman.set` in init.lua or a script, and `:set` in the
   interface;
3. the saved state, `~/.local/state/lulibre/settings`, read only while the
   setting `persistent` is true;
4. the default.

What init.lua sets as lulibre starts (up to its first wait) lies under the
command line. A change made after that, by `:set`, a command, a key or a
script, replaces the command line's value.

    lulibre -o help           the settings, their values and what they do
    lulibre -o name=value     a setting for this run
    :set                      every setting, its value and where it is set
    :config                   the same as a form, in the bar's Configuration tab
    :set name                 a setting's value; :set name=value changes it
    lulibre --clean           start without init.lua
    lulibre -C DIR            another configuration folder (or $LULIBRE_CONFIG_DIR)

A name no setting has, given with `-o` or in the saved state, is held
while init.lua starts, for a setting a script makes (`setman.create`,
[the API](api.md)); an unknown name is reported after startup.

`~/.config/lulibre/init.lua` is plain Lua, so you can keep your settings in any
file, or in several ([below](#keeping-settings-elsewhere)). The standard layout,
and the only one the Configuration tab and lulibre-setup work with, is
`lua/config/options.lua` in the configuration folder, which init.lua loads:

```lua
-- init.lua
require "config.options"
```

```lua
-- lua/config/options.lua
local opt = lulib.opt
opt.path.library = "~/calibre-library"
opt.ocr = "auto"
opt.path.log = os.getenv("HOME") .. "/lulibre.log"
```

`lulib.opt` is the settings as a table, as Neovim's `vim.opt`: a setting
read is `setman.get`, a setting assigned is `setman.set`. Any other name is
a field of the table like any other, so options of your own can be kept
there too. With `persistent` true, what this file sets is set again at each
start, over the saved state.

Two things write this file, and each has init.lua load it. They do so only
when you ask: lulibre doesn't touch either file otherwise.

- `w` in `:config` (or `:config write`) writes what you changed: every setting
  not at its default whose value the file doesn't give already, except what the
  command line gave for its run. A setting set back to its default loses its
  line. `a` (or `:config write all`) does that, then adds every other setting,
  commented out with its default.
- **Write options.lua** on `build/lulibre-setup`'s screen, or `sh
  setup/install.sh -s` on its plan, writes the choices made there.

A line that sets a setting is replaced only when its value changes, so one
written as an expression stays while it gives the same value; other lines
are kept, and `options.lua.bak` has the file as it was. Where there is no
init.lua, one is created holding only that `require`. In an init.lua without
it, a commented-out `require "config.options"` is uncommented, or else the
line goes at the end; `init.lua.bak` has the file as it was.

### Keeping settings elsewhere

Set them from any file init.lua runs, and don't use `w` and `a`: they write
only the standard layout, and the tab says `set` for a value that came from
your own file. To write your own scheme, `setman.ls` and `setman.info` give
every setting, its value and where the value came from. This command keeps
what was changed in a file of your choosing, which init.lua can `dofile`:

```lua
cmdman.create("keep", function()
  local out = assert(io.open(setman.get("path.config") .. "/mine.lua", "a"))
  for _, name in ipairs(setman.ls()) do
    local i = setman.info(name)
    if i.from == "set" then out:write(("setman.set(%q, %q)\n"):format(name, tostring(i.value))) end
  end
  out:close()
end, { desc = "append the settings changed to mine.lua" })
```

Every setting Lua can set takes effect at once, except the files the
index opens with (`path.indexdb` and the files beside it), which are read
when it opens. `path.config` and `path.state` come from the command line
only: they say where init.lua and the saved state are.

With `persistent` true, lulibre writes the settings changed during a run
to the saved state when it exits (and on `setman.save()`), and starts from
them the next time; what init.lua or the command line sets still lies over
them. A value saved there stays until it is changed or the file is
removed.

`setman.get` gives a `path.*` setting left empty as the path in use:
`setman.get("path.indexdb")` is the index file lulibre opened.

## Settings

| Setting | Default | |
|---|---|---|
| `path.library` | | the calibre library folder; if not set, `$LULIBRE_LIBRARY`, else the current directory when it is a library; else, on a terminal, lulibre asks whether to open the library calibre opened last (`library_path` in calibre's `global.py.json`), then about calibre's content server when one is running (found among the processes, with the port it listens on); the answers hold for that run, and `w` in `:config` keeps them |
| `path.indexdb` | | the index database; by default `<library's name>-<hash>.db` under `~/.local/share/lulibre/` |
| `path.journaldb` `path.customdb` `path.witdb` | | the journal of changes, your own `#fields`, the wits waiting for review; by default beside the index, `<index>.journal.db` and so on |
| `path.netdb` | | the online answers, for every library; by default `~/.local/share/lulibre/net.db` |
| `path.config` | | where init.lua and `lua/` are; by default `~/.config/lulibre`; command line only |
| `path.state` | | the saved settings; by default `~/.local/state/lulibre/settings`; command line only |
| `persistent` | `false` | keep the settings changed during a run, and start from them next time |
| `path.log` | | also append the log to this file |
| `path.crash` | | where a crash's report goes; by default `~/.local/state/lulibre/crash.log` |
| `jobs` | `0` | worker threads; 0 is one per core |
| `pages` | `10` | the first pages of each file read into the index |
| `ocr` | `auto` | `never`: no OCR; `auto`: OCR the files whose text is not usable; `always`: every file |
| `ocr_pages` `ocr_lang` | `3` `eng` | the pages OCR reads, and tesseract's language |
| `auto_index` | `auto` | `auto` · `ask` · `never`: read new or changed files when the interface starts |
| `mouse` | `true` | clicks select, the wheel scrolls |
| `leader` | `\` | the key `<Leader>` stands for |
| `blitter` | `auto` | how page images are drawn: `auto` · `pixel` · `sextant` · `quadrant` · `half` |
| `preview` | `text` | what the preview shows first: `text` · `image` |
| `path.sync` | | a folder of files waiting to be added to the library: its ebook files are read with calibre's records, and each is a book in `in:sync` (2 or gS shows them) |
| `path.modtree` | | a module prefix searched after lulibre's own modules and yours; not in a pixi environment |
| `rank_coverage` `rank_agreement` `rank_track` | `45` `35` `20` | what ranking a parse weighs: the fields it fills, its agreement with the sources, its record of review decisions |
| `track_after` | `100` | review decisions the journal holds before a record of decisions counts |
| `similar_near` `similar_same` | `0.7` `0.95` | how much of one value found in another makes them near, and the same |
| `embed` | `false` | every change to a record is also written into the book's files, once per batch |
| `expose_modules` | `true` | the internal functions of lulibre's modules are in their tables, and redefining one changes what lulibre does; `false`: lulibre calls its own |
| `write_jobs` | `4` | calibredb processes at once through the content server; straight to the folder, one |
| `contact_email` | | sent to the metadata services with each request, when set |
| `server` `user` `path.password` | | calibre's content server, which changes go through while it holds the library. lulibre adds the library's name to the address (`#calibre-library`), as calibre's server names it, unless the address has one. lulibre never reads the password: calibredb gets the file's name |
| `server_hook` | `false` | lulibre's systemd unit runs `lulibre offline` before each start of calibre's content server's unit: calibre's records read, the changes that wait made ([workflows](workflows.md#calibres-server-and-lulibres-systemd-units)) |
| `opf_writer` | `off` | `server`: calibre's content server starts with calibre's own opf writer, through a drop-in on its unit |
| `server_restart_at` | | `HH:MM`: a timer restarts calibre's content server every day at that time |

`:config` (the bar's Configuration tab) shows every setting as a form, in
the list's place: its value, where the value comes from, and, in a band
below, what the setting under the cursor does, its default and what it
takes. `e` or Enter types a value, Space takes the next of its choices
(true or false), `d` gives it its default back and `c` shows only the
settings not at their default. A change takes effect at once and holds
for the run, or is kept with `persistent` true; `w` and `a` write to
options.lua, as above. The Set column says `options.lua` for a value that
file gives, and `set` for one that nothing will keep.

### Proposal scoring and normalization

| Setting | Default | Effect |
|---|---|---|
| `check_title_k`, `check_title_base` | `1`, `0.25` | page-coverage title score: `min(1, k * found / words + base)`; common stop words do not count |
| `score_own_id`, `score_other_id` | `0.7`, `0.3` | scores for an identifier belonging to the file, or only mentioned in it, when no matching online record is available |
| `never_titles` | empty | comma-separated words or phrases that reject a title |
| `good_titles` | empty | comma-separated exact titles to allow despite junk checks; comparison ignores case and surrounding spaces |
| `one_word_titles` | `check` | `check`: apply word checks; `ok`: allow single-word titles; `junk`: reject them |
| `never_authors` | empty | comma-separated words or phrases that cannot be author names |
| `title_case` | `caps` | propose title case for titles in capitals; `never` preserves case |
| `math_notation` | `unicode` | render recognized mathematics in proposed titles as Unicode; `off` leaves notation unchanged |

These settings affect proposal generation and ranking. They do not write library
values until proposals are accepted and written in review.

## Colours

```lua
local c = uiman.theme
c.border = "#7982a9"      -- the line between windows
c.bar_bg = "#343a55"      -- a window's top line; the focused window's is `accent`
```

The colour names are `dim accent warn error ok cursor_bg cursor_bg_blur
visual_bg mark title border bar_bg bar_fg on_accent`. `uiman.theme()` returns them
with their values. The defaults assume a dark terminal.

## Keys and commands

```lua
keymap.set("n", "gu", "filter author:unknown", { desc = "books by nobody" })
keymap.set({"n", "v"}, "gx", function(o) uiman.notify(#o.selection .. " selected") end)
cmdman.create("unlabelled", function(o) uiman.filter("author:unknown no:tags " .. o.args) end,
           { desc = "[filter]  books with neither an author nor a subject" })
```

`<Leader>` in a key sequence stands for the key in the setting `leader`.
`:restart-scripts` starts the scripts again in a new Lua state, init.lua
first. See [the Lua API](api.md).

lulibre finds its own modules first, then those in `~/.config/lulibre/lua/`,
then those under the prefix `path.modtree` names, then Lua's own places as Lua
and the environment (`LUA_PATH_5_5`, `LUA_CPATH_5_5`) set them. Nothing is
looked for in the current directory. To change what one of lulibre's
modules does, redefine its function: no file of yours replaces one.

## One way to lay out a configuration

init.lua can stay a list of `require`s, one module of `lua/config/` for
each kind of thing:

```
~/.config/lulibre/
  init.lua
  lua/config/
    options.lua     settings
    keymaps.lua     keys
    cmds.lua        commands
    events.lua      what runs when something happens
```

```lua
-- init.lua
require "config.options"
require "config.keymaps"
require "config.cmds"
require "config.events"
```

```lua
-- lua/config/options.lua
local opt = lulib.opt
opt.path.library = "~/calibre-library"
opt.ocr = "auto"
```

```lua
-- lua/config/keymaps.lua
keymap.set("n", "<Leader>u", "filter author:unknown", { desc = "books by nobody" })
```

```lua
-- lua/config/cmds.lua
cmdman.create("untagged", function(o) uiman.filter("subject:none " .. o.args) end,
              { desc = "[filter]  books with no subject" })
```

```lua
-- lua/config/events.lua
evman.add("records_changed", function(ev)
  if #ev.fields == 0 then uiman.notify(#ev.ids .. " books changed in calibre") end
end)
```

## Where things are kept

| | |
|---|---|
| `~/.config/lulibre/` | `init.lua`, `lua/`, `docs/` |
| `~/.config/lulibre/docs/`, `~/.local/share/lulibre/docs/` | guides of your own, Markdown files `:help` reads after lulibre's (and their folders'): each heading is a tag, and so is what a table's first column names in `code` (a command under a `Command` heading, a setting under `Setting`, a key under `Key`) |
| `~/.local/state/lulibre/settings` | the saved settings, while `persistent` is true |
| `~/.local/share/lulibre/NAME-HASH.db` | the index of one library: what lulibre read from it and its files. A new version of its tables makes it again, keeping the sync folder's files |
| `~/.local/share/lulibre/NAME-HASH.journal.db` | beside the index, and never removed with it: every operation on the library, with where each value came from |
| `~/.local/share/lulibre/NAME-HASH.custom.db` | the fields of lulibre's own (`#name`) |
| `~/.local/share/lulibre/NAME-HASH.wit.db` | the reviews, their wits, and what was worked out from each file (which can be deleted) |
| `~/.local/share/lulibre/net.db` | every online answer, for every library |

lulibre honours `XDG_CONFIG_HOME`, `XDG_DATA_HOME` and `XDG_STATE_HOME`,
and each file has a `path.*` setting (above) that puts it elsewhere.

## Terminals

- **tmux.** The mouse needs `set -g mouse on`. Copies go through
  `tmux load-buffer -w`, so they land in a tmux paste buffer and, unless
  `set-clipboard` is `off`, in the terminal's clipboard. Page images use real pixels when tmux and
  notcurses support them, with
  block characters as a fallback. See [Using tmux](tmux.md) for image-enabled
  builds and terminal-response parsing.
- **A terminal with the kitty graphics protocol** (ghostty, kitty), outside
  tmux: `blitter = "auto"` asks notcurses for real pixels. This is not
  tested yet; if it misbehaves, set `blitter = "sextant"`.
- **Over ssh**, outside tmux, copies use OSC 52, which the terminal must allow.

### Changed review values

`review_batch` defaults to `25` and must be a positive integer. It controls
how many books a review initially loads and how many pressing `]` adds. The same
limit applies to saved reviews and ongoing proposal operations. Earlier groups
remain in place. The size is captured when the review panel opens.

`propose_batch` also defaults to `25`, independently of `review_batch`. It sets
the initial local work group before source lookups begin. Generation yields
between books and continues over its captured selection independently of review
loading. Datasets are scanned once for that selection. Online services retain
their own request batches and pacing. Closing review lets generation continue;
press `S` to stop the operation. Headless `:propose` remains synchronous.

`review_expand` controls automatic expansion:

| Value | Behavior |
|---|---|
| `never` | Load book headings only; expand manually. |
| `all` | Show all standard fields when a book enters review. |
| `proposals` | Show proposed fields when a book enters review (default). |
| `arrival` | Show proposed fields initially and reopen a collapsed book when a new proposal arrives. |

Manual expansion/collapse is respected until another arrival when using
`arrival`. Repeated refreshes, acceptance changes and score updates do not count
as arrivals. `x`/`X` toggle all fields for one/all loaded books; `Alt+x`/`Alt+X`
toggle proposed fields. Expansion preserves the selected field when available;
collapsing selects the book heading, and reopening restores the remembered field.

`clear_on_stale_field` defaults to `true`: a live change to any field selected
for proposal generation removes the entire book from that review, even if the
field received no proposal. Unrelated field changes leave the review alone.
`clear_on_changed_identifier` also defaults to `true`: any identifier change
removes the book, including identifiers outside the selected fields.

With automatic clearing disabled, stale fields remain flagged and the write
picker offers book-level write/clear choices for the pending batch. Skipping or
cancelling aborts all pending writes. `Alt+c` clears stale books; `C` regenerates
changed fields with the original choices. The older `review_changed` opening
policy (`keep`, `drop`, `rerun`) remains available after automatic clearing.

`field_history_limit` defaults to `10`, per book and field. It is a nonnegative
integer; zero disables retention. History is a distinct FIFO of accepted and
submitted manual values, separate from review proposals. Reaccepting a value
already cached does not move it. Reducing the limit trims a field when its history
is read or another value is entered. All three settings appear in Configuration.

`proposal_sources` defaults to `all`. Set `none` to use only file/grammar evidence,
or list individual metadata services separated by commas, for example
`arxiv-snapshot,zbmath-links`. Local dataset choices include `arxiv-snapshot`,
`arxiv-title`, `openlibrary-dump` and `zbmath-links`. The proposal and additional
sources dialogs expose the same choices with configured file readiness.
