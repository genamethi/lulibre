#!/bin/sh
# Where a screen's views go (scrnman.create's place, tab), in the interface,
# in a private tmux server: a band along the bottom, a column down the
# left, over the list, tiled beside the focused window, a box floating
# above the windows, over all of them; the pager and the picker above the
# windows, giving the focus back; help, the focused screen's first; the
# guides, with links; hints set for lulibre's places; and a tab screen's
# tab in the bar.
#   places.sh BUILT_BINARY
set -eu
bin=$(realpath "$1")
src=$(cd "$(dirname "$0")" && pwd)
if ! command -v tmux >/dev/null; then
  echo "places: tmux not found, skipping"
  exit 0
fi
t=$(mktemp -d)
T="tmux -L lulibre-places-$$"
trap 'rm -rf "$t"; $T kill-server 2>/dev/null || true' EXIT
sh "$src/mklib.sh" "$t/lib" >/dev/null 2>&1
mkdir -p "$t/config/lulibre/docs/more"
# a guide of the user's, in a folder below their docs/, linking to lulibre's
cat >"$t/config/lulibre/docs/more/mine.md" <<'MD'
# Mine

## Plums

Plums are kept [with the keys](keys.md#the-leader-key).
MD
cat >"$t/config/lulibre/init.lua" <<'LUA'
for _, kind in ipairs { "band", "column", "over", "tiled", "float", "overlay" } do
  scrnman.create("p" .. kind, { place = { kind = kind }, actions = { { "hello", "h", "say hello" } }, hint = { "hello" } })
  cmdman.create("p" .. kind, function() uiman.list { title = "P-" .. kind, screen = "p" .. kind, items = { "row" } } end)
end
keymap.set("pband", "y", "hello", { desc = "greet the row" })
keymap.set("console", "c", "clear", { hidden = true })
scrnman.set("console", { hint = { "close" } })
keymap.set("list", "Y", "echo in the list")
keymap.set("preview", "Y", "echo in the preview")
cmdman.create("layoutreview", function()
  local wit = require "wit"
  local r=wit.new("layout fixture")
  wit.set(2,{{field="title",value="Lecture notes on additive number theory",source="fixture"},
    {field="identifier:isbn",value="9780000000002",source="fixture"}},r)
  setman.set("review_expand","all")
  require("lulib._review").open({2},{review=r})
end)
setman.create("mine.colour", { default = "red", choices = { "red", "blue" }, help = "a colour of mine" })
scrnman.set("pager", { hint = {} })
scrnman.create("ptab", { title = "Tabbed", tab = true })
cmdman.create("ptab", function() uiman.list { title = "P-tab", screen = "ptab", items = { "row" } } end)
LUA

screen() { $T capture-pane -p -t s; }
wait_for() { # text: up to 5 s
  i=0
  while [ $i -lt 50 ]; do
    case $(screen) in *"$1"*) return 0 ;; esac
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}
# the row and column (from 1) where text first is, "0 0" for nowhere
at() {
  screen | awk -v s="$1" '{ i = index($0, s); if (i) { print NR, i; found = 1; exit } } END { if (!found) print 0, 0 }'
}

fails=0
check() { # what, then a test
  what=$1
  shift
  if "$@"; then echo "ok    $what"; else echo "FAIL  $what"; screen | sed 's/^/      /'; fails=$((fails + 1)); fi
}

$T new-session -d -s s -x 120 -y 30 "env TERM=xterm-256color XDG_CONFIG_HOME='$t/config' XDG_DATA_HOME='$t/data' XDG_STATE_HOME='$t/state' '$bin' -L '$t/lib'; sleep 30"
wait_for "Library" || true
sleep 0.5

open() { # a command, then the panel's title appears
  $T send-keys -t s ":$1" Enter
  wait_for "$2" || true
  sleep 0.3
}
close() {
  $T send-keys -t s q
  sleep 0.4
}

# Global counter icons keep their columns when the task count gains a digit.
screen | grep '⏳' > "$t/counters-before"
$T send-keys -t s ':lua counter_test_done=false; for i=1,12 do taskman.spawn(function() while not counter_test_done do taskman.sleep(100) end end) end' Enter
sleep 0.5
screen | grep '⏳' > "$t/counters-during"
check "global task/error/warning counters reserve five digits and keep icon columns" python3 - "$t/counters-before" "$t/counters-during" <<'PY'
import sys,re
before,after=(open(p).read() for p in sys.argv[1:])
for icon in ('⏳','',''):
    assert before.index(icon)==after.index(icon),(before,after)
assert re.search(r'⏳\ufe0e? +(\d+)',after) and int(re.search(r'⏳\ufe0e? +(\d+)',after)[1])>=12
for line in (before,after):
    assert all(len(section.rstrip())>=7 for section in line.split('│')[-4:-1]),line
PY
$T send-keys -t s ':lua counter_test_done=true' Enter
sleep 0.5

open pband P-band
set -- $(at P-band)
check "band: along the bottom, across the screen" test "$1" -gt 12 -a "$2" -le 3
close
open pcolumn P-column
set -- $(at P-column)
check "column: down the left, from the top" test "$1" -le 3 -a "$2" -le 3
close
open pover P-over
set -- $(at P-over)
check "over: in the list's place, the list's window" test "$1" -le 3 -a "$2" -le 3
close
open ptiled P-tiled
set -- $(at P-tiled)
check "tiled: beside the focused window, which it splits" test "$1" -le 3 -a "$2" -gt 10 -a "$2" -lt 70
close
open pfloat P-float
set -- $(at P-float)
frame=$(screen | sed -n "$(($1 - 1))p")
check "float: a box above the windows, framed" test "$1" -gt 3 -a "$2" -gt 10
check "with its frame above it" sh -c "case '$frame' in *╭*) exit 0 ;; *) exit 1 ;; esac"
check "and its rows, without columns given" sh -c "$T capture-pane -p -t s | grep -q '│ row'"
check "and the action's hint in its bar" sh -c "screen() { $T capture-pane -p -t s; }; screen | grep -q 'h hello'"
close
open poverlay P-overlay
set -- $(at P-overlay)
check "overlay: over every window, from the top left" test "$1" -le 3 -a "$2" -le 3
check "and none of them shows through" sh -c "! $T capture-pane -p -t s | grep -q 'Notes'"
close
# the pager and the picker are floating windows too, which take every key
$T send-keys -t s "?"
wait_for "COMMANDS" || true
check "? opens the pager over the windows" sh -c "$T capture-pane -p -t s | grep -q 'KEYS'"
$T send-keys -t s x
sleep 0.4
check "and a key it has no action for closes it" sh -c "! $T capture-pane -p -t s | grep -q 'COMMANDS'"
open pband P-band
$T send-keys -t s ':lua uiman.pick({"one","two"},{title="sample choice"})' Enter
wait_for "sample choice" || true
sleep 0.3
check "the picker opens over a panel" sh -c "$T capture-pane -p -t s | grep -q '╭'"
$T send-keys -t s Escape
sleep 0.4
$T send-keys -t s q
sleep 0.4
check "and closing it gives the focus back to the panel: q closes the panel" sh -c "! $T capture-pane -p -t s | grep -q 'P-band'"
# ? shows the focused screen's keys first, under headings that open and close
open pband P-band
$T send-keys -t s "?"
wait_for "KEYS" || true
check "? in a screen's panel: its actions first, open" sh -c "screen() { $T capture-pane -p -t s; }; screen | grep -A1 ' pband ' | grep -q 'greet the row'"
check "then a panel's movement, open" sh -c "$T capture-pane -p -t s | grep -q 'down a row'"
check "and the global keys closed" sh -c "! $T capture-pane -p -t s | grep -q 'move +1'"
$T send-keys -t s z M
sleep 0.3
check "zM closes every heading" sh -c "! $T capture-pane -p -t s | grep -q 'greet the row'"
$T send-keys -t s / g r e e t Enter
sleep 0.3
check "/ finds a line under a closed heading and opens it" sh -c "$T capture-pane -p -t s | grep -q '› .*greet the row'"
$T send-keys -t s q
sleep 0.3
check "q leaves help for the panel" sh -c "$T capture-pane -p -t s | grep -q 'P-band' && ! $T capture-pane -p -t s | grep -q 'KEYS'"
close
$T send-keys -t s "?"
wait_for "KEYS" || true
check "from the list: its keys first, open" sh -c "$T capture-pane -p -t s | grep -q 'move +1'"
check "and pband's heading closed, as it was left" sh -c "! $T capture-pane -p -t s | grep -q 'greet the row'"
$T send-keys -t s q
sleep 0.3
$T send-keys -t s ":help plain" Enter
wait_for "KEYS" || true
$T send-keys -t s / f o r g e t Enter
sleep 0.3
check "an action keymap.set hid is left out" sh -c "$T capture-pane -p -t s | grep -q 'no line holds it'"
$T send-keys -t s q
sleep 0.3
# the guides, as vim's help
$T send-keys -t s ":help 'ocr'" Enter
wait_for "help: configuration" || true
check ":help 'ocr' opens the setting's line in configuration.md, at the top" sh -c "$T capture-pane -p -t s | sed -n 3p | grep -q 'ocr .*never'"
check "and scrnman.set took the overlay's hint away" sh -c "! $T capture-pane -p -t s | sed -n 2p | grep -q 'toggle'"
$T send-keys -t s q
sleep 0.3
$T send-keys -t s ":help plums" Enter
wait_for "help: more/mine" || true
check "a guide in docs/ under the configuration folder, found by its heading" sh -c "$T capture-pane -p -t s | grep -q 'Plums are kept'"
$T send-keys -t s j j K
wait_for "help: keys" || true
check "K follows its link into lulibre's keys.md, at the heading" sh -c "$T capture-pane -p -t s | sed -n 3p | grep -q 'THE LEADER KEY'"
$T send-keys -t s C-t
sleep 0.3
check "<C-t> goes back" sh -c "$T capture-pane -p -t s | grep -q 'help: more/mine'"
$T send-keys -t s Tab
sleep 0.3
check "<Tab> forward again" sh -c "$T capture-pane -p -t s | grep -q 'help: keys'"
$T send-keys -t s q
sleep 0.3
$T send-keys -t s "?"
wait_for "KEYS" || true
$T send-keys -t s j K
sleep 0.4
check "on ?, K on a key: what the guides say of it" sh -c "$T capture-pane -p -t s | grep -q 'help: keys'"
$T send-keys -t s q
sleep 0.3
$T send-keys -t s ":help xylograph" Enter
sleep 0.4
check "a word no guide has: said" sh -c "$T capture-pane -p -t s | grep -q 'say nothing about'"
$T send-keys -t s ":help calibredb" Enter
wait_for "MENTION IT" || true
first=$(grep -n -i calibredb "$src/../docs/api.md" | head -1 | cut -d: -f1)
check "a word without a tag: the lines that mention it, by their line in the file" sh -c "$T capture-pane -p -t s | grep -q 'api.md:$first '"
$T send-keys -t s j K
wait_for "help: api" || true
check "K on one: the guide, that line at the top" sh -c "$T capture-pane -p -t s | sed -n 3,4p | grep -qi 'calibredb'"
$T send-keys -t s q
sleep 0.3
# Markdown from a script, laid out as the guides are
$T send-keys -t s ':lua uiman.pager("notes", "# Hello\n\nSome **bold** and a [link](keys.md#the-leader-key)\n", {markdown = true})' Enter
wait_for "HELLO" || true
check "uiman.pager lays Markdown out" sh -c "$T capture-pane -p -t s | grep -q 'Some bold and a link' && ! $T capture-pane -p -t s | grep -q '\\*\\*'"
$T send-keys -t s j j K
wait_for "help: keys" || true
check "and its links lead into the guides" sh -c "$T capture-pane -p -t s | sed -n 3p | grep -q 'THE LEADER KEY'"
$T send-keys -t s q
sleep 0.3
$T send-keys -t s ":set" Enter
wait_for "SETTINGS" || true
$T send-keys -t s G
sleep 0.3
check ":set alone lists settings made in Lua" sh -c "$T capture-pane -p -t s | grep -q 'mine.colour'"
$T send-keys -t s q
sleep 0.3
$T send-keys -t s ":set mine.col" Tab
sleep 0.4
check ":set completes a setting made in Lua" sh -c "$T capture-pane -p -t s | tail -1 | grep -q ':set mine.colour='"
$T send-keys -t s "b" Tab Enter
sleep 0.4
$T send-keys -t s ":set mine.colour" Enter
sleep 0.4
check "and its choices; :set changes it" sh -c "$T capture-pane -p -t s | tail -1 | grep -q 'mine.colour=blue'"
# the Configuration tab: a form of every setting, in the list's place
$T send-keys -t s ":config" Enter
wait_for "changes hold for this run" || true
check ":config opens the Configuration tab, its tab in the bar" sh -c "$T capture-pane -p -t s | sed -n 1p | grep -q 'Configuration' && $T capture-pane -p -t s | grep -q '^ pages  *10'"
$T send-keys -t s / p a g e s Enter
sleep 0.3
$T send-keys -t s e C-u 9 Enter
sleep 0.5
check "e edits a setting there, which says it was set" sh -c "$T capture-pane -p -t s | grep -q '^.pages  *9  .*set'"
check "and a band says what the one under the cursor does" sh -c "$T capture-pane -p -t s | grep -q 'what it does .*pages of each file'"
$T send-keys -t s j Space
sleep 0.5
check "Space takes the next of its choices" sh -c "$T capture-pane -p -t s | grep -q '^.ocr  *always'"
$T send-keys -t s c
sleep 0.5
check "c shows only those not at their default" sh -c "$T capture-pane -p -t s | grep -q '^.ocr ' && ! $T capture-pane -p -t s | grep -q '^.ocr_pages '"
$T send-keys -t s / o c r Enter
sleep 0.3
$T send-keys -t s d
sleep 0.5
check "d gives one its default back" sh -c "! $T capture-pane -p -t s | grep -q '^.ocr  *always'"
# w: the settings into options.lua, and init.lua loading it
$T send-keys -t s w
wait_for "add its require to init.lua" || true
check "w asks, saying what it will write, and that init.lua gets the require" sh -c "$T capture-pane -p -t s | grep -q 'write pages, mine.colour to lua/config/options.lua, and add its require to init.lua'"
$T send-keys -t s n Enter
wait_for "nothing written" || true
check "n writes nothing" sh -c "[ ! -e '$t/config/lulibre/lua/config/options.lua' ]"
$T send-keys -t s w
wait_for "add its require to init.lua" || true
$T send-keys -t s y Enter
wait_for "written:" || true
check "y writes the setting there" grep -q '^opt.pages = 9$' "$t/config/lulibre/lua/config/options.lua"
check "a dotted setting made in Lua, in brackets" grep -q '^opt\["mine.colour"\] = "blue"$' "$t/config/lulibre/lua/config/options.lua"
check "not what the command line gave" sh -c "! grep -q 'path.library' '$t/config/lulibre/lua/config/options.lua'"
check "and init.lua loads it" grep -q '^require "config.options"$' "$t/config/lulibre/init.lua"
check "init.lua.bak has the file before" sh -c "! grep -q 'config.options' '$t/config/lulibre/init.lua.bak'"
sleep 0.3
check "the row says options.lua now" sh -c "$T capture-pane -p -t s | grep -q '^.pages  *9  .*options.lua'"
$T send-keys -t s w
wait_for "says all this already" || true
check "w with nothing new says so" sh -c "$T capture-pane -p -t s | grep -q 'says all this already'"
$T send-keys -t s q
sleep 0.3
$T send-keys -t s ":set pages" Enter
sleep 0.3
check "the change holds outside the tab" sh -c "$T capture-pane -p -t s | tail -1 | grep -q 'pages=9'"
# the bar's tabs by their numbers, a screen's view closing with it
$T send-keys -t s 4
wait_for "changes hold for this run" || true
check "4 restores the Configuration workspace" sh -c "$T capture-pane -p -t s | grep -q 'what it does'"
$T send-keys -t s 1
sleep 0.5
check "1 returns to Library without showing Configuration" sh -c "! $T capture-pane -p -t s | grep -q 'what it does'"
# keys for one view
$T send-keys -t s Y
sleep 0.3
check "keymap.set(\"list\", ...): a key for the list" sh -c "$T capture-pane -p -t s | tail -1 | grep -q 'in the list'"
$T send-keys -t s ":focus next" Enter
sleep 0.3
$T send-keys -t s Y
sleep 0.3
check "keymap.set(\"preview\", ...): the same key for the preview" sh -c "$T capture-pane -p -t s | tail -1 | grep -q 'in the preview'"
$T send-keys -t s ":focus next" Enter
sleep 0.3
$T send-keys -t s ":help plu" Tab
sleep 0.4
check "Tab completes a tag" sh -c "$T capture-pane -p -t s | tail -1 | grep -q ':help Plums'"
$T send-keys -t s Escape
sleep 0.2
$T send-keys -t s '`'
sleep 0.4
check "the console's bar shows the hint scrnman.set gave it" sh -c "$T capture-pane -p -t s | grep 'console' | grep -q 'q close' && ! $T capture-pane -p -t s | grep -q 'e errors'"
$T send-keys -t s '`'
sleep 0.3
# The ordinary one-preview review arrangement and its expanded identifiers.
open layoutreview "review: layout fixture"
set -- $(at "review information and evidence")
check "four core workspaces have fixed tab numbers" sh -c "$T capture-pane -p -t s | head -1 | grep -q '1  Library.*2  Review.*3  Sync.*4  Configuration'"
check "review status names its review and counts decisions" sh -c "$T capture-pane -p -t s | tail -2 | head -1 | grep -q 'layout fixture.*accepted.*unresolved'"
check "review status uses proposal and field icons" sh -c "$T capture-pane -p -t s | tail -2 | head -1 | grep -q '.*⫶☰'"
check "review list has no loading explanation row" sh -c "! $T capture-pane -p -t s | grep -q 'Loaded.*books'"
check "review information occupies the upper left" test "$1" -le 3 -a "$2" -le 3
set -- $(at "TXT")
check "one preview occupies the upper right at roughly forty percent width" test "$1" -lt 10 -a "$2" -ge 70 -a "$2" -le 75
set -- $(at "review: layout fixture")
check "review occupies approximately the bottom thirty percent" test "$1" -ge 20 -a "$1" -le 23 -a "$2" -le 3
sleep 0.5
check "page passages appear in the information pane" sh -c "$T capture-pane -p -t s | head -18 | cut -c1-70 | grep -q 'page 1'"
$T send-keys -t s G k
sleep 0.3
check "expanded review shows a proposed identifier" sh -c "$T capture-pane -p -t s | grep -q 'id:isbn'"
$T send-keys -t s k
sleep 0.3
check "expanded review shows the live DOI identifier" sh -c "$T capture-pane -p -t s | grep -q 'id:doi'"
close
check "closing review restores the library list" sh -c "! $T capture-pane -p -t s | grep -q 'review information and evidence'"
$T send-keys -t s ":lua uiman.jump(1)" Enter
sleep 0.3
# the preview and the console where scrnman.set says
$T send-keys -t s ":lua scrnman.set('preview', { place = { kind = 'band', size = 0.4 } })" Enter
sleep 0.4
set -- $(at "A Note on Sieve")
check "the preview goes below the list when scrnman.set says" test "$1" -gt 15
$T send-keys -t s ":lua scrnman.set('console', { place = { kind = 'float' } })" Enter
sleep 0.3
$T send-keys -t s '`'
sleep 0.4
check "the console opens where scrnman.set says" sh -c "$T capture-pane -p -t s | grep -q '╭'"
$T send-keys -t s '`'
sleep 0.3
wait_for "Tabbed" || true
check "the bar has a tab for a tab screen" sh -c "$T capture-pane -p -t s | head -1 | grep -q 'Tabbed'"
open ptab P-tab
$T send-keys -t s ":source library" Enter
sleep 0.5
check "and :source library closes it" sh -c "! $T capture-pane -p -t s | grep -q 'P-tab'"
$T send-keys -t s ":q" Enter
[ $fails -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
