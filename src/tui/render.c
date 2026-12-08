/* Drawing the screen: the windows, the status line, the bottom line, the
 * overlays and the bar of tabs. */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "core/log.h"
#include "lua/sched.h"
#include "tui/tui.h"

/* ---------------------------------------------------------------- render */

void tui_badge(struct tui *t, const char *name, const char *text, int color) {
  int i = 0;
  while (i < t->nbadges && strcmp(t->badges[i].name, name)) i++;
  if (i < t->nbadges) {
    free(t->badges[i].text);
    if (!text || !*text) { /* taken away: the later ones move up */
      free(t->badges[i].name);
      memmove(&t->badges[i], &t->badges[i + 1], (size_t)(t->nbadges - i - 1) * sizeof t->badges[0]);
      t->nbadges--;
    } else {
      t->badges[i].text = xstrdup(text);
      t->badges[i].color = color;
    }
  } else if (text && *text && t->nbadges < TUI_BADGES) {
    t->badges[i].name = xstrdup(name);
    t->badges[i].text = xstrdup(text);
    t->badges[i].color = color;
    t->nbadges++;
  }
  tui_dirty(t);
}

static void status_counter(sbuf *out, const char *icon, uint64_t value, int *width) {
  char digits[32];
  int n=snprintf(digits,sizeof digits,"%llu",(unsigned long long)value);
  if (*width<5) *width=5;
  if (*width<n) *width=n;
  sb_printf(out,"│ %s %*llu ",icon,*width,(unsigned long long)value);
}

static void draw_status(struct tui *t, int y) {
  struct ncplane *n = t->std;
  struct rows *r = &t->rows;
  int W = t->cols_n;
  dr_style(n, C_DEFAULT, theme.bar_bg, 0);
  dr_fill(n, y, 0, W);
  const char *mode = t->mode == MODE_VISUAL   ? "SELECT"
                     : t->mode == MODE_PROMPT ? "TYPE"
                     : t->mode == MODE_PICKER ? "FIND"
                                              : "NORMAL";
  char mode_text[24];
  snprintf(mode_text, sizeof mode_text, " %s ", mode);
  int x = dr_text(n, y, 0, W, mode_text);
  const char *left = NULL, *context = NULL;
  int has_context = panel_status(t, &left, &context);
  if (!has_context)
    left = t->workspace == 0 ? (r->filter && *r->filter ? r->filter : "Library") : wm_workspace_name(t->workspace);
  sbuf right = SBUF_INIT, local = SBUF_INIT;
  if (has_context && context && *context)
    sb_printf(&local, "%s   ", context);
  if (t->workspace == 0 && !has_context) {
    if (r->nmarks)
      sb_printf(&local, "%d marked   ", r->nmarks);
    sb_printf(&local, "%d/%d   ", r->n ? r->cur + 1 : 0, r->n);
  }
  uint64_t errors=log_errors()-t->errors_seen, warnings=log_warnings()-t->warnings_seen;
  if (t->indexing)
    sb_printf(&local, "indexing %d/%d   ", t->ix_done, t->ix_total);
  for (int i = 0; i < t->nbadges; i++)
    sb_printf(&local, "%s   ", t->badges[i].text);
  if (t->progress)
    sb_printf(&local, "%s   ", t->progress);
  status_counter(&right,"⏳︎",(uint64_t)sched_live(t->app),&t->counter_width[0]);
  status_counter(&right,"",errors,&t->counter_width[1]);
  status_counter(&right,"",warnings,&t->counter_width[2]);
  sb_puts(&right,"│");
  int rw = dr_width(right.s ? right.s : "", right.len);
  if (rw > W - x - 4)
    rw = W - x - 4 > 0 ? W - x - 4 : 0;
  dr_text(n, y, W - rw, rw, right.s ? right.s : "");
  int lw = dr_width(local.s ? local.s : "", local.len), limit = W - x - rw - 18;
  if (lw > limit)
    lw = limit > 0 ? limit : 0;
  dr_text(n, y, W - rw - lw, lw, local.s ? local.s : "");
  dr_text(n, y, x + 1, W - rw - lw - x - 2, left ? left : "");
  sb_free(&right);
  sb_free(&local);
}

/* The bottom line, and the lines above it that a long question or message
 * takes. A question wraps so that its end (the choices: "[y/N]") is never
 * cut, and what is typed follows it, on a line of its own when the question
 * leaves less than a third of the width. */
#define BOTTOM_MAX 64
struct bottom {
  const char *s;  /* the question or the message, NULL for none */
  int n;          /* its lines, which may be more than are shown */
  int alone;      /* what is typed goes on a line of its own */
  int h;          /* the lines given to the bottom */
  size_t off[BOTTOM_MAX], len[BOTTOM_MAX];
};

static void bottom_wrap(struct tui *t, struct bottom *b) {
  int W = t->cols_n;
  b->s = NULL;
  b->n = b->alone = 0;
  if (t->mode == MODE_PROMPT) {
    b->s = t->prompt == PROMPT_FILTER ? "&" : t->prompt == PROMPT_SEARCH ? "/"
         : t->prompt == PROMPT_INPUT && t->input_label ? t->input_label : ":";
    b->n = dr_lines(b->s, W - 1, b->off, b->len, BOTTOM_MAX);
    int last = b->n <= BOTTOM_MAX ? b->n - 1 : BOTTOM_MAX - 1;
    b->alone = W - dr_width(b->s + b->off[last], b->len[last]) < W / 3;
  } else if (t->msg && *t->msg) {
    b->s = t->msg;
    b->n = dr_lines(b->s, W - 12, b->off, b->len, BOTTOM_MAX);
  }
  int cap = t->rows_n / 3;
  if (cap > BOTTOM_MAX) cap = BOTTOM_MAX;
  b->h = b->n + b->alone;
  if (b->h > cap) b->h = cap;
  if (b->h < 1) b->h = 1;
}

static void draw_bottom(struct tui *t, int y, const struct bottom *b) {
  struct ncplane *n = t->std;
  int W = t->cols_n;
  if (t->mode == MODE_PROMPT) {
    /* the question's last lines, which hold the choices, when not all fit */
    int rows = b->h - b->alone, have = b->n < BOTTOM_MAX ? b->n : BOTTOM_MAX;
    int first = b->n <= BOTTOM_MAX && have > rows ? have - rows : 0, lw = 0;
    if (rows < 1) rows = 1;
    dr_style(n, theme.accent, C_DEFAULT, A_BOLD);
    for (int i = 0; i < rows && first + i < have; i++) {
      int x = i == 0 && first > 0 ? dr_text(n, y + i, 0, W, "… ") : 0;
      lw = x + dr_textn(n, y + i, x, W - x, b->s + b->off[first + i], b->len[first + i]);
    }
    int yi = y + b->h - 1;
    if (b->alone) lw = 0;
    const char *text = t->line.text.s ? t->line.text.s : "";
    dr_style(n, C_DEFAULT, C_DEFAULT, 0);
    /* keep the cursor in view on a long line */
    int cur = dr_width(text, t->line.cur);
    size_t skip = 0;
    while (cur - dr_width(text, skip) > W - lw - 2 && skip < t->line.cur) skip++;
    while (skip < t->line.text.len && ((unsigned char)text[skip] & 0xc0) == 0x80) skip++;
    int tw = dr_text(n, yi, lw, W - lw, text + skip);
    sbuf hint = SBUF_INIT; /* the line's hint (scrnman.set("line", ...)), where it has room */
    int hw = ctx_hint_line(KC_LINE, &hint) ? dr_width(hint.s, hint.len) : 0;
    if (hw && lw + tw + hw + 4 <= W) {
      dr_style(n, theme.dim, C_DEFAULT, 0);
      dr_text(n, yi, W - hw - 1, hw, hint.s);
    }
    sb_free(&hint);
    if (t->nsugg_match) draw_suggestions(t, y, b->alone ? 0 : lw);
    notcurses_cursor_enable(t->nc, yi, lw + cur - dr_width(text, skip));
    return;
  }
  if (b->s) {
    dr_style(n, t->msg_error ? theme.error : C_DEFAULT, C_DEFAULT, 0);
    for (int i = 0; i < b->h && i < BOTTOM_MAX; i++) {
      int w = dr_textn(n, y + i, 0, W - 12, b->s + b->off[i], b->len[i]);
      /* more than fits: the rest is in the console */
      if (i == b->h - 1 && b->n > b->h) dr_text(n, y + i, w < W - 13 ? w + 1 : W - 13, 1, "…");
    }
  }
  if (t->km->npending) {
    sbuf k = SBUF_INIT;
    key_format(&k, t->km->pending, t->km->npending);
    dr_style(n, theme.dim, C_DEFAULT, 0);
    dr_text(n, y + b->h - 1, W - 11, 10, k.s);
    sb_free(&k);
  }
}

/* ---- the bar's tabs: which of the library and the sync folder the list
 * is showing, and the screens made with tab = true (scrnman.create), whose
 * view takes the list's place while it is open. The sync folder's tab is
 * there once one is set. */

/* The command a click on tab i runs, in buf; NULL past the last tab. */
const char *tab_command(const struct tui *t, int i, char *buf, size_t size) {
  const char *builtins[] = {"library", "review", "sync", "config"};
  const char *name = NULL, *title;
  if (i >= 0 && i < 4)
    name = builtins[i];
  else {
    int custom = 4;
    for (int c = 0; ctx_tab(c, &name, &title) >= 0; c++) {
      if (!strcmp(name, "config"))
        continue;
      if (custom++ == i)
        break;
      name = NULL;
    }
    if (custom <= i)
      name = NULL;
  }
  if (!name)
    return NULL;
  snprintf(buf, size, "source %s", name);
  return buf;
}

static void draw_tabs(struct tui *t) {
  dr_style(t->std, C_DEFAULT, theme.bar_bg, 0);
  dr_fill(t->std, 0, 0, t->cols_n);
  int x = 0;
  t->tab_n = 0;
  for (int i = 0; i < TABS_MAX; i++) {
    char cmd[128];
    if (!tab_command(t, i, cmd, sizeof cmd))
      break;
    const char *name = cmd + 7;
    const char *label = i == 0   ? "Library"
                        : i == 1 ? "Review"
                        : i == 2 ? "Sync"
                        : i == 3 ? "Configuration"
                                 : ctx_title(ctx_named(name));
    char text[128];
    snprintf(text, sizeof text, " %d  %s ", i + 1, label ? label : name);
    dr_style(t->std, C_DEFAULT, i == t->workspace ? theme.accent : theme.bar_bg, i == t->workspace ? A_BOLD : 0);
    t->tab_x[i] = x;
    x += dr_text(t->std, 0, x, t->cols_n - x, text);
    t->tab_x[i + 1] = x;
    t->tab_n++;
    dr_style(t->std, theme.border, theme.bar_bg, 0);
    x += dr_text(t->std, 0, x, t->cols_n - x, "│");
  }
}

static void render(struct tui *t) {
  unsigned rows, cols;
  ncplane_dim_yx(t->std, &rows, &cols);
  t->rows_n = (int)rows;
  t->cols_n = (int)cols;
  ncplane_erase(t->std);
  notcurses_cursor_disable(t->nc);
  keymap_set_leader(t->km, app_str(t->app, S_LEADER));
  wm_note_focus(t);
  /* the panel that was looking has lost the cursor to the list, which says
   * again what the preview shows (in the preview itself, to page or copy
   * from it, the cursor keeps what it was showing) */
  if ((t->preview_owner || t->peek || t->preview_note) && t->focus->cls == &view_list) {
    t->preview_owner = NULL;
    t->peek = 0;
    free(t->preview_note);
    t->preview_note = NULL;
    preview_book_changed(t);
  }
  if (t->rows_n >= 4 && t->cols_n >= 20) {
    int top = 1; /* the bar of tabs */
    struct bottom b;
    bottom_wrap(t, &b);
    wm_layout(t, (struct rect){top, 0, t->rows_n - 1 - b.h - top, t->cols_n});
    wm_draw(t);
    if (top) draw_tabs(t);
    draw_status(t, t->rows_n - 1 - b.h);
    draw_bottom(t, t->rows_n - b.h, &b);
    sel_draw(t);
  }
  dr_style(t->std, C_DEFAULT, C_DEFAULT, 0);
  notcurses_render(t->nc);
}

void render_prepare_cb(uv_prepare_t *h) {
  struct tui *t = h->data;
  if (t->dirty && !t->quit) {
    t->dirty = 0;
    render(t);
  }
}
