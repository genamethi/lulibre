#include <ctype.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#include "lua/lapi.h"
#include "match/fold.h"
#include "tui/tui.h"

static const struct { const char *name; uint32_t key; } named[] = {
  {"Space", ' '},          {"Tab", NCKEY_TAB},       {"Esc", NCKEY_ESC},
  {"CR", NCKEY_ENTER},     {"Enter", NCKEY_ENTER},   {"BS", NCKEY_BACKSPACE},
  {"Up", NCKEY_UP},        {"Down", NCKEY_DOWN},     {"Left", NCKEY_LEFT},
  {"Right", NCKEY_RIGHT},  {"PageUp", NCKEY_PGUP},   {"PageDown", NCKEY_PGDOWN},
  {"Home", NCKEY_HOME},    {"End", NCKEY_END},       {"Del", NCKEY_DEL},
  {"lt", '<'},            {"Leader", KEY_LEADER},
};

uint32_t key_from_input(const struct ncinput *ni) {
  uint32_t k = ni->id;
  unsigned modifiers = ni->modifiers;
#if NOTCURSES_VERNUM_MAJOR < 4
  /* ABI 3's legacy escape decoder fills the boolean fields, while extended
   * keyboard protocols fill modifiers. Accept both representations. */
  if (ni->alt) modifiers |= NCKEY_MOD_ALT;
  if (ni->ctrl) modifiers |= NCKEY_MOD_CTRL;
  if (ni->shift) modifiers |= NCKEY_MOD_SHIFT;
#endif
#ifdef NCINPUT_MAX_EFF_TEXT_CODEPOINTS
  /* In the kitty keyboard protocol (ghostty, kitty; not through tmux) a
   * shifted key comes as the key and Shift, with the text it types beside
   * it: ':' is ';' with Shift and the text ':'. The key is what it types
   * (as it is anyway from a terminal that sends the text alone). Alt retains
   * the typed case, so Alt+x and Alt+X remain distinct; Ctrl names the key. */
  uint32_t typed = ni->eff_text[0];
  if (!(modifiers & NCKEY_MOD_CTRL) && !nckey_synthesized_p(k) && typed >= 0x20 &&
      typed != 0x7f && typed <= 0x10ffff && ni->eff_text[1] == 0)
    k = typed;
#endif
  if ((modifiers & NCKEY_MOD_ALT) && (modifiers & NCKEY_MOD_SHIFT) && k < 0x80 && isalpha((int)k))
    k = (uint32_t)toupper((int)k);
  if (k == '\r' || k == '\n') k = NCKEY_ENTER;
  if (k == 0x7f) k = NCKEY_BACKSPACE;
  if (modifiers & NCKEY_MOD_CTRL) {
    if (k < 0x80 && isalpha((int)k)) k = (uint32_t)tolower((int)k);
    k |= KEY_CTRL;
  }
  if (modifiers & NCKEY_MOD_ALT) k |= KEY_ALT;
  if ((modifiers & NCKEY_MOD_SHIFT) && ni->id == NCKEY_TAB) k |= KEY_SHIFT;
  return k;
}

int key_parse(const char *spec, uint32_t out[KEYSEQ_MAX]) {
  int n = 0;
  size_t len = strlen(spec);
  for (size_t i = 0; i < len;) {
    if (n == KEYSEQ_MAX) return 0;
    const char *close = spec[i] == '<' ? strchr(spec + i, '>') : NULL;
    if (close && close > spec + i + 1) {
      char name[32];
      size_t nl = (size_t)(close - (spec + i + 1));
      if (nl >= sizeof name) return 0;
      memcpy(name, spec + i + 1, nl);
      name[nl] = '\0';
      uint32_t mods = 0;
      const char *p = name;
      while (p[0] && p[1] == '-' && p[2]) {
        if (p[0] == 'C' || p[0] == 'c') mods |= KEY_CTRL;
        else if (p[0] == 'M' || p[0] == 'A' || p[0] == 'm' || p[0] == 'a') mods |= KEY_ALT;
        else if (p[0] == 'S' || p[0] == 's') mods |= KEY_SHIFT;
        else return 0;
        p += 2;
      }
      uint32_t key = 0;
      for (size_t k = 0; k < ARRAY_LEN(named); k++)
        if (strcasecmp(named[k].name, p) == 0) key = named[k].key;
      if (!key) {
        unsigned cp;
        int l = utf8_decode(p, strlen(p), &cp);
        if (p[l] != '\0') return 0;
        key = cp;
        if ((mods & KEY_CTRL) && key < 0x80) key = (uint32_t)tolower((int)key);
      }
      out[n++] = key | mods;
      i = (size_t)(close - spec) + 1;
    } else {
      unsigned cp;
      i += (size_t)utf8_decode(spec + i, len - i, &cp);
      out[n++] = cp;
    }
  }
  return n;
}

void key_format(sbuf *out, const uint32_t *keys, int n) {
  for (int i = 0; i < n; i++) {
    if (keys[i] == KEY_LEADER && tui_keymap.leader && tui_keymap.leader != KEY_LEADER) {
      key_format(out, &tui_keymap.leader, 1); /* shown as the key it is */
      continue;
    }
    uint32_t k = keys[i] & ~(KEY_CTRL | KEY_ALT | KEY_SHIFT);
    const char *name = NULL;
    for (size_t j = 0; j < ARRAY_LEN(named); j++)
      if (named[j].key == k) { name = named[j].name; break; }
    int mods = (keys[i] & (KEY_CTRL | KEY_ALT | KEY_SHIFT)) != 0;
    if (!mods && !name) {
      char u[8];
      sb_putn(out, u, (size_t)utf8_encode(u, k));
      continue;
    }
    sb_putc(out, '<');
    if (keys[i] & KEY_CTRL) sb_puts(out, "C-");
    if (keys[i] & KEY_ALT) sb_puts(out, "M-");
    if (keys[i] & KEY_SHIFT) sb_puts(out, "S-");
    if (name) {
      sb_puts(out, name);
    } else {
      char u[8];
      sb_putn(out, u, (size_t)utf8_encode(u, k));
    }
    sb_putc(out, '>');
  }
}

static int keymap_bind(struct keymap *km, unsigned modes, const char *spec, const char *command) {
  return keymap_bind_as(km, modes, spec, command, NULL, 0);
}

/* A binding loses these modes; one left in none lets go of its function. */
static void take_modes(struct binding *b, unsigned modes) {
  b->modes &= ~modes;
  if (!b->modes && b->lua_ref) {
    lapi_unref(b->lua_ref);
    b->lua_ref = 0;
  }
}

static int add_binding(struct keymap *km, unsigned modes, const char *spec, const char *command, int ref,
                       const char *about, int hidden) {
  uint32_t keys[KEYSEQ_MAX];
  int n = key_parse(spec, keys);
  if (!n) return -1;
  for (int i = 0; i < km->n; i++) {
    struct binding *b = &km->b[i];
    if (b->nkeys == n && (b->modes & modes) && !memcmp(b->keys, keys, (size_t)n * sizeof *keys))
      take_modes(b, modes); /* the new binding takes these modes over */
  }
  if (km->n == km->cap) {
    km->cap = km->cap ? km->cap * 2 : 64;
    km->b = xrealloc(km->b, (size_t)km->cap * sizeof *km->b);
  }
  struct binding *b = &km->b[km->n++];
  memset(b, 0, sizeof *b);
  b->modes = modes;
  b->nkeys = n;
  memcpy(b->keys, keys, (size_t)n * sizeof *keys);
  b->command = command ? xstrdup(command) : NULL;
  b->lua_ref = ref;
  b->about = about && *about ? xstrdup(about) : NULL;
  b->hidden = hidden;
  return 0;
}

int keymap_bind_as(struct keymap *km, unsigned modes, const char *spec, const char *command, const char *about,
                   int hidden) {
  return add_binding(km, modes, spec, command, 0, about, hidden);
}

int keymap_bind_fn(struct keymap *km, unsigned modes, const char *spec, int ref, const char *about, int hidden) {
  return add_binding(km, modes, spec, NULL, ref, about, hidden);
}

int keymap_unbind(struct keymap *km, unsigned modes, const char *spec) {
  uint32_t keys[KEYSEQ_MAX];
  int n = key_parse(spec, keys), found = 0;
  if (!n) return -1;
  for (int i = 0; i < km->n; i++) {
    struct binding *b = &km->b[i];
    if (b->nkeys == n && (b->modes & modes) && !memcmp(b->keys, keys, (size_t)n * sizeof *keys)) {
      take_modes(b, modes);
      found = 1;
    }
  }
  return found ? 0 : 1;
}

/* Does what was typed match a binding's keys? A <Leader> in the binding is
 * matched by the leader key. */
static int keys_match(const struct keymap *km, const uint32_t *bound, const uint32_t *typed, int n) {
  for (int i = 0; i < n; i++)
    if (bound[i] != typed[i] && !(bound[i] == KEY_LEADER && km->leader && typed[i] == km->leader)) return 0;
  return 1;
}

void keymap_set_leader(struct keymap *km, const char *spec) {
  uint32_t keys[KEYSEQ_MAX];
  km->leader = spec && key_parse(spec, keys) == 1 && keys[0] != KEY_LEADER ? keys[0] : 0;
}

int keymap_key_of(const struct keymap *km, unsigned mode, const char *command, sbuf *out) {
  for (int i = km->n - 1; i >= 0; i--) { /* the newest binding is the one to show */
    const struct binding *b = &km->b[i];
    if (!(b->modes & mode) || !b->command || strcmp(b->command, command)) continue;
    key_format(out, b->keys, b->nkeys);
    return 1;
  }
  return 0;
}

const char *key_hint_in(char *buf, size_t size, const char *command) {
  sbuf out = SBUF_INIT;
  if (keymap_key_of(&tui_keymap, MODE_NORMAL, command, &out)) snprintf(buf, size, "%s", out.s);
  else snprintf(buf, size, ":%s", command);
  sb_free(&out);
  return buf;
}

const struct binding *keymap_feed(struct keymap *km, unsigned mode, uint32_t key) {
  return keymap_feed_if(km, mode, key, NULL, NULL);
}

const struct binding *keymap_match(const struct keymap *km, unsigned mode, const uint32_t *keys, int n,
                                  keymap_allow_fn allow, const void *ud, int *longer) {
  const struct binding *exact = NULL;
  *longer = 0;
  for (int i = 0; i < km->n; i++) {
    const struct binding *b = &km->b[i];
    if (!(b->modes & mode) || b->nkeys < n || !keys_match(km, b->keys, keys, n)) continue;
    if (allow && !allow(b, ud)) continue;
    if (b->nkeys > n) *longer = 1;
    else if (!exact || (b->modes & (MODE_LIST | MODE_PREVIEW)) || !(exact->modes & (MODE_LIST | MODE_PREVIEW))) exact = b;
  }
  return exact;
}

const struct binding *keymap_feed_if(struct keymap *km, unsigned mode, uint32_t key,
                                    keymap_allow_fn allow, const void *ud) {
  for (int attempt = 0; attempt < 2; attempt++) {
    if (km->npending == KEYSEQ_MAX) km->npending = 0;
    km->pending[km->npending++] = key;
    const struct binding *exact = NULL;
    int longer = 0;
    for (int i = 0; i < km->n; i++) {
      const struct binding *b = &km->b[i];
      if (!(b->modes & mode) || b->nkeys < km->npending) continue;
      if (!keys_match(km, b->keys, km->pending, km->npending)) continue;
      if (allow && !allow(b, ud)) continue;
      /* one of a view's goes before the global one on the same keys */
      if (b->nkeys == km->npending) exact = !exact || (b->modes & (MODE_LIST | MODE_PREVIEW)) || !(exact->modes & (MODE_LIST | MODE_PREVIEW)) ? b : exact;
      else longer = 1;
    }
    if (exact && !longer) {
      km->npending = 0;
      return exact;
    }
    if (longer) return NULL; /* wait for the rest of the sequence */
    /* a dead end: drop the prefix and try this key on its own */
    int had_prefix = km->npending > 1;
    km->npending = 0;
    if (!had_prefix) break;
  }
  return NULL;
}

int keymap_starts_if(const struct keymap *km, unsigned mode, uint32_t key, keymap_allow_fn allow, const void *ud) {
  for (int i = 0; i < km->n; i++) {
    const struct binding *b = &km->b[i];
    if (!(b->modes & mode) || b->nkeys < 1 || !keys_match(km, b->keys, &key, 1)) continue;
    if (!allow || allow(b, ud)) return 1;
  }
  return 0;
}

int keymap_command_in(const struct binding *b, const char *commands) {
  if (!b->command || !commands) return 0;
  const char *command = b->command;
  while (isspace((unsigned char)*command)) command++;
  size_t len = strcspn(command, " \t\r\n");
  if (!len) return 0;
  for (const char *c = commands; *c;) {
    while (isspace((unsigned char)*c)) c++;
    size_t cl = strcspn(c, " \t\r\n");
    if (cl == len && !strncmp(c, command, len)) return 1;
    c += cl;
  }
  return 0;
}

void keymap_free(struct keymap *km) {
  for (int i = 0; i < km->n; i++) {
    free(km->b[i].command);
    free(km->b[i].about);
  }
  free(km->b);
  memset(km, 0, sizeof *km);
}

struct keymap tui_keymap;

void keymap_defaults(struct keymap *km) {
  static const struct { unsigned modes; const char *keys, *command; } d[] = {
    /* moving */
    {MODE_NORMAL | MODE_VISUAL, "j", "move +1"},
    {MODE_NORMAL | MODE_VISUAL, "k", "move -1"},
    {MODE_NORMAL | MODE_VISUAL, "<Down>", "move +1"},
    {MODE_NORMAL | MODE_VISUAL, "<Up>", "move -1"},
    {MODE_NORMAL | MODE_VISUAL, "gg", "move top"},
    {MODE_NORMAL | MODE_VISUAL, "G", "move bottom"},
    {MODE_NORMAL | MODE_VISUAL, "<Home>", "move top"},
    {MODE_NORMAL | MODE_VISUAL, "<End>", "move bottom"},
    {MODE_NORMAL | MODE_VISUAL, "<C-d>", "move half-down"},
    {MODE_NORMAL | MODE_VISUAL, "<C-u>", "move half-up"},
    {MODE_NORMAL | MODE_VISUAL, "<C-f>", "move page-down"},
    {MODE_NORMAL | MODE_VISUAL, "<C-b>", "move page-up"},
    {MODE_NORMAL | MODE_VISUAL, "<PageDown>", "move page-down"},
    {MODE_NORMAL | MODE_VISUAL, "<PageUp>", "move page-up"},
    /* finding */
    {MODE_NORMAL | MODE_VISUAL, "/", "prompt search"},
    {MODE_NORMAL | MODE_VISUAL, "n", "search next"},
    {MODE_NORMAL | MODE_VISUAL, "N", "search prev"},
    {MODE_NORMAL, "&", "prompt filter"},
    {MODE_NORMAL, ":", "prompt command"},
    {MODE_NORMAL, "f", "pick books"},
    {MODE_NORMAL, "ga", "pick authors"},
    {MODE_NORMAL, "gs", "pick subjects"},
    {MODE_NORMAL, "gf", "pick filters"},
    {MODE_NORMAL, "<BS>", "filter"},
    /* selecting */
    {MODE_NORMAL, "<CR>", "enter"},
    {MODE_NORMAL, "l", "fold open"},
    {MODE_NORMAL, "<Right>", "fold open"},
    {MODE_NORMAL, "h", "fold close"},
    {MODE_NORMAL, "<Left>", "fold close"},
    {MODE_NORMAL, "za", "fold toggle"},
    {MODE_NORMAL, "zo", "fold open"},
    {MODE_NORMAL, "zc", "fold close"},
    {MODE_NORMAL, "zR", "fold all"},
    {MODE_NORMAL, "zM", "fold none"},
    {MODE_NORMAL, "gh", "pick group"},
    {MODE_NORMAL, "gH", "group none"},
    {MODE_NORMAL, "s", "pick sort"},
    {MODE_NORMAL, "<Space>", "mark toggle"},
    {MODE_NORMAL, "V", "visual"},
    {MODE_VISUAL, "V", "visual"},
    {MODE_VISUAL, "<Space>", "mark toggle"},
    {MODE_VISUAL, "<Esc>", "visual"},
    /* preview */
    {MODE_NORMAL | MODE_VISUAL, "J", "preview scroll +3"},
    {MODE_NORMAL | MODE_VISUAL, "K", "preview scroll -3"},
    {MODE_NORMAL | MODE_VISUAL, "]", "preview page +1"},
    {MODE_NORMAL | MODE_VISUAL, "[", "preview page -1"},
    {MODE_NORMAL | MODE_VISUAL, "P", "preview graphic"},
    {MODE_NORMAL, "v", "preview select"},
    {MODE_NORMAL, "a", "preview add"},
    {MODE_NORMAL | MODE_VISUAL, "+", "preview zoom +1"},
    {MODE_NORMAL | MODE_VISUAL, "-", "preview zoom -1"},
    {MODE_NORMAL | MODE_VISUAL, "=", "preview zoom 0"},
    {MODE_NORMAL | MODE_VISUAL, "H", "preview pan -6"},
    {MODE_NORMAL | MODE_VISUAL, "L", "preview pan +6"},
    /* windows */
    /* panels and windows apart: Tab goes through the panels, <C-w> through
     * the list, the previews and the console */
    {MODE_NORMAL, "<Tab>", "focus panel"},
    {MODE_NORMAL, "<S-Tab>", "focus panel prev"},
    {MODE_NORMAL, "<C-w>w", "focus next"},
    {MODE_NORMAL, "<C-w>W", "focus prev"},
    {MODE_NORMAL, "<C-w>h", "focus h"},
    {MODE_NORMAL, "<C-w>j", "focus j"},
    {MODE_NORMAL, "<C-w>k", "focus k"},
    {MODE_NORMAL, "<C-w>l", "focus l"},
    {MODE_NORMAL, "<C-w>v", "split v preview"},
    {MODE_NORMAL, "<C-w>s", "split h preview"},
    {MODE_NORMAL, "<C-w>c", "close"},
    {MODE_NORMAL, "<C-w>o", "only"},
    {MODE_NORMAL, "<C-w>>", "resize +1"},
    {MODE_NORMAL, "<C-w><lt>", "resize -1"},
    {MODE_NORMAL, "<M-Left>", "resize left"},
    {MODE_NORMAL, "<M-Right>", "resize right"},
    {MODE_NORMAL, "<M-Up>", "resize up"},
    {MODE_NORMAL, "<M-Down>", "resize down"},
    {MODE_NORMAL, "<Leader><Left>", "resize left"},
    {MODE_NORMAL, "<Leader><Right>", "resize right"},
    {MODE_NORMAL, "<Leader><Up>", "resize up"},
    {MODE_NORMAL, "<Leader><Down>", "resize down"},
    /* changing things (these commands are defined in lua/lulibre/commands/) */
    {MODE_NORMAL | MODE_VISUAL, "e", "edit"},
    {MODE_NORMAL | MODE_VISUAL, "gp", "propose"},
    {MODE_NORMAL, "<Leader><Space>", "mark none"},
    {MODE_NORMAL, "gr", "review"},
    {MODE_NORMAL, "gb", "sync beside"},
    {MODE_NORMAL, "gz", "snapshot"},
    {MODE_NORMAL, "gd", "dupes"},
    {MODE_NORMAL, "go", "orphans"},
    {MODE_NORMAL, "gt", "browse"},
    {MODE_NORMAL | MODE_VISUAL, "yb", "yank bib"},
    {MODE_NORMAL | MODE_VISUAL, "yk", "yank key"},
    {MODE_NORMAL | MODE_VISUAL, "yp", "yank path"},
    {MODE_NORMAL | MODE_VISUAL, "yy", "yank title"},
    {MODE_NORMAL | MODE_VISUAL, "<Leader>pr", "propose -i"},
    {MODE_NORMAL | MODE_VISUAL, "<Leader>e", "enrich -i"},
    {MODE_NORMAL | MODE_VISUAL, "<Leader>c", "change"},
    {MODE_NORMAL | MODE_VISUAL, "<Leader>s", "sync"},
    {MODE_NORMAL | MODE_VISUAL, "r", "review selection"},
    /* the bar's tabs, by the numbers they show */
    {MODE_NORMAL, "1", "source 1"},
    {MODE_NORMAL, "2", "source 2"},
    {MODE_NORMAL, "3", "source 3"},
    {MODE_NORMAL, "4", "source 4"},
    {MODE_NORMAL, "5", "source 5"},
    {MODE_NORMAL, "6", "source 6"},
    {MODE_NORMAL, "7", "source 7"},
    {MODE_NORMAL, "8", "source 8"},
    {MODE_NORMAL, "9", "source 9"},
    {MODE_NORMAL, "gl", "source library"},
    {MODE_NORMAL, "gS", "source sync"},
    {MODE_NORMAL, "u", "undo"},
    /* misc */
    {MODE_NORMAL, "R", "reload"},
    {MODE_NORMAL, "?", "help"},
    {MODE_NORMAL, "`", "console"},
    {MODE_NORMAL, "q", "quit"},
    {MODE_NORMAL, "ZZ", "quit"},
  };
  for (size_t i = 0; i < ARRAY_LEN(d); i++) keymap_bind(km, d[i].modes, d[i].keys, d[i].command);
}
