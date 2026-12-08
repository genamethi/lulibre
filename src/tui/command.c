/* Commands: everything the interface can do has a name here. Key bindings
 * and the ':' prompt both go through tui_exec, and Lua will register into
 * the same table. */
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "core/log.h"
#include "app.h"
#include "lua/lapi.h"
#include "tui/tui.h"

static struct command {
  char *name;
  command_fn *fn; /* NULL for a command implemented in Lua */
  int lua_ref;
  char *help;
  struct completion comp;
  /* a command of lulibre's that one made in Lua stands in front of: it
   * comes back when that one is removed (cmdman.del, :restart-scripts) */
  command_fn *under;
  char *under_help;
  struct completion under_comp;
} *cmds;

static void completion_free(struct completion *c, int unref) {
  free(c->words);
  if (unref && c->kind == COMPLETE_LUA) lapi_unref(c->ref);
  memset(c, 0, sizeof *c);
}
static void command_help(struct tui *t, int plain);
static int ncmds, capcmds;

/* comp is taken over (NULL: none) */
static void add(const char *name, command_fn *fn, int ref, const char *help, struct completion *comp) {
  struct completion none = {0};
  if (!comp) comp = &none;
  for (int i = 0; i < ncmds; i++)
    if (!strcmp(cmds[i].name, name)) { /* redefining a command replaces it */
      struct command *c = &cmds[i];
      if (!c->fn) { /* the function it replaces, and what completed it */
        lapi_unref(c->lua_ref);
        completion_free(&c->comp, 1);
      }
      if (fn) { /* lulibre's own again: nothing stands in front of it */
        if (c->fn) completion_free(&c->comp, 0); /* made again, as the scripts start again */
        free(c->under_help);
        completion_free(&c->under_comp, 0);
        c->under = NULL;
        c->under_help = NULL;
      } else if (c->fn && !c->under) { /* Lua in front of one of lulibre's */
        c->under = c->fn;
        c->under_help = c->help;
        c->under_comp = c->comp;
        c->help = NULL;
      } else if (c->fn) {
        completion_free(&c->comp, 0);
      }
      c->fn = fn;
      c->lua_ref = ref;
      c->comp = *comp;
      free(c->help);
      c->help = xstrdup(help ? help : "");
      return;
    }
  if (ncmds == capcmds) {
    capcmds = capcmds ? capcmds * 2 : 32;
    cmds = xrealloc(cmds, (size_t)capcmds * sizeof *cmds);
  }
  cmds[ncmds++] = (struct command){xstrdup(name), fn, ref, xstrdup(help ? help : ""), *comp, NULL, NULL, {0}};
}

/* The command made in Lua at i goes: lulibre's own comes back where there
 * was one in its place, else the entry is removed. */
static void drop_lua(int i, int unref) {
  struct command *c = &cmds[i];
  free(c->help);
  completion_free(&c->comp, unref);
  if (c->under) {
    c->fn = c->under;
    c->help = c->under_help;
    c->comp = c->under_comp;
    c->lua_ref = 0;
    c->under = NULL;
    c->under_help = NULL;
    memset(&c->under_comp, 0, sizeof c->under_comp);
    return;
  }
  free(c->name);
  cmds[i] = cmds[--ncmds];
}

void command_register(const char *name, command_fn *fn, const char *help) {
  add(name, fn, 0, help, NULL);
}

void command_register_lua(const char *name, int ref, const char *help, struct completion *comp) {
  add(name, NULL, ref, help, comp);
}

void command_set_complete(const char *name, enum complete_kind kind, const char *words) {
  for (int i = 0; i < ncmds; i++)
    if (!strcmp(cmds[i].name, name)) {
      completion_free(&cmds[i].comp, 0);
      cmds[i].comp.kind = kind;
      if (words) {
        cmds[i].comp.words = xstrdup(words);
        for (char *p = cmds[i].comp.words; *p; p++)
          if (*p == ' ') *p = '\n';
      }
      return;
    }
}

void commands_drop_lua(void) {
  for (int i = 0; i < ncmds;) {
    if (cmds[i].fn) {
      i++;
      continue;
    }
    int had = !!cmds[i].under;
    drop_lua(i, 0); /* the lua_State is gone, and its references with it */
    if (had) i++; /* lulibre's own is back at i; else i holds the last entry now */
  }
}

static void c_restart_scripts(struct tui *t, const char *args) {
  lstate_restart(t->app);
}

int command_remove_lua(const char *name) {
  for (int i = 0; i < ncmds; i++)
    if (!strcmp(cmds[i].name, name) && !cmds[i].fn) {
      lapi_unref(cmds[i].lua_ref);
      drop_lua(i, 1);
      return 0;
    }
  return -1;
}

void command_each(int (*fn)(const char *name, const char *help, void *ud), void *ud) {
  for (int i = 0; i < ncmds; i++)
    if (fn(cmds[i].name, cmds[i].help, ud)) return;
}

void commands_free(void) {
  for (int i = 0; i < ncmds; i++) {
    free(cmds[i].name);
    free(cmds[i].help);
    free(cmds[i].under_help);
    completion_free(&cmds[i].comp, 0);
    completion_free(&cmds[i].under_comp, 0);
  }
  free(cmds);
  cmds = NULL;
  ncmds = capcmds = 0;
}

static const struct { const char *alias, *name; } aliases[] = {
  {"q", "quit"}, {"f", "filter"}, {"s", "sort"}, {"h", "help"}, {"sp", "split"}, {"e", "echo"},
};

static struct command *find(const char *name, size_t len) {
  struct command *prefix = NULL;
  int nprefix = 0;
  for (int i = 0; i < ncmds; i++) {
    if (strlen(cmds[i].name) == len && !strncmp(cmds[i].name, name, len)) return &cmds[i];
    if (!strncmp(cmds[i].name, name, len)) {
      prefix = &cmds[i];
      nprefix++;
    }
  }
  for (size_t i = 0; i < ARRAY_LEN(aliases); i++)
    if (strlen(aliases[i].alias) == len && !strncmp(aliases[i].alias, name, len))
      return find(aliases[i].name, strlen(aliases[i].name));
  return nprefix == 1 ? prefix : NULL;
}

const char *command_completion(const char *line, size_t len, const struct completion **comp) {
  struct command *c = find(line, len);
  if (!c || c->comp.kind == COMPLETE_NONE) return NULL;
  *comp = &c->comp;
  return c->name;
}

void tui_exec(struct tui *t, const char *line) {
  while (*line == ' ' || *line == ':') line++;
  if (!*line) return;
  const char *e = line;
  while (*e && *e != ' ') e++;
  struct command *c = find(line, (size_t)(e - line));
  if (!c) {
    tui_msg(t, 1, "no such command: %.*s", (int)(e - line), line);
    return;
  }
  while (*e == ' ') e++;
  log_debug("command: %s", line);
  if (c->fn) c->fn(t, e);
  else lapi_spawn_ref(t->app, c->lua_ref, c->name, e);
}

const char *command_at(int i, const char **help) {
  if (i < 0 || i >= ncmds) return NULL;
  if (help) *help = cmds[i].help;
  return cmds[i].name;
}

/* ---- helpers ---- */

static int arg_is(const char *args, const char *word) {
  size_t n = strlen(word);
  return !strncmp(args, word, n) && (args[n] == '\0' || args[n] == ' ');
}

static const char *arg_rest(const char *args) {
  while (*args && *args != ' ') args++;
  while (*args == ' ') args++;
  return args;
}

/* ---- commands ---- */

static void c_quit(struct tui *t, const char *args) {
  t->quit = 1;
  uv_stop(t->app->loop);
}

static void c_move(struct tui *t, const char *args) {
  if (t->focus->cls == &view_panel) {
    panel_move_command(t->focus->state, args);
    return;
  }
  if (t->focus->cls != &view_preview && !tui_library_context(t, "move")) return;
  int page = list_page_rows(t), on_preview = t->focus->cls == &view_preview;
  struct rows *r = &t->rows;
  int delta = 0, to = -1;
  if (arg_is(args, "top")) to = 0;
  else if (arg_is(args, "bottom")) to = r->n - 1;
  else if (arg_is(args, "half-down")) delta = page / 2 > 0 ? page / 2 : 1;
  else if (arg_is(args, "half-up")) delta = -(page / 2 > 0 ? page / 2 : 1);
  else if (arg_is(args, "page-down")) delta = page;
  else if (arg_is(args, "page-up")) delta = -page;
  else delta = atoi(args);

  if (on_preview) { /* with the preview focused, movement scrolls it */
    preview_scroll(t, to == 0 ? -1000000 : to > 0 ? 1000000 : delta);
    return;
  }
  rows_move(t, to >= 0 ? to : r->cur + delta);
}

static int library_context(struct tui *t) {
  struct node *focus = t->focus;
  /* A replacement picker inherits its opening view's command ownership. */
  for (int depth = 0; focus && focus->cls == &view_picker && depth < 8; depth++) {
    struct node *back = wm_leaf_of(t, focus->back);
    if (!back || back == focus || back->cls != focus->back_class) break;
    focus = back;
  }
  return t->workspace == 0 && focus &&
         (focus->cls == &view_list || focus->cls == &view_preview) && !panel_owner_at(t, focus);
}

/* Commands invoked explicitly still check their destination at execution. */
int tui_library_context(struct tui *t, const char *command) {
  if (library_context(t)) return 1;
  tui_msg(t, 1, "%s belongs to Library; switch to the Library workspace first", command);
  return 0;
}

enum binding_target { BINDING_ANYWHERE, BINDING_LIBRARY, BINDING_PREVIEW, BINDING_BOOK };

static enum binding_target binding_target(const struct binding *b) {
  if (!b->command) return BINDING_ANYWHERE;
  const char *line = b->command + strspn(b->command, " :");
  const struct command *command = find(line, strcspn(line, " "));
  if (!command) return BINDING_ANYWHERE;
  struct binding canonical = {.command = command->name};
  const char *args = arg_rest(line);
  if (keymap_command_in(&canonical, "preview")) return BINDING_PREVIEW;
  if (keymap_command_in(&canonical, "filter search sort visual mark group fold enter pick")) return BINDING_LIBRARY;
  if (keymap_command_in(&canonical, "prompt") && (arg_is(args, "filter") || arg_is(args, "search")))
    return BINDING_LIBRARY;
  if (keymap_command_in(&canonical, "edit yank")) return BINDING_BOOK;
  if (keymap_command_in(&canonical, "change enrich propose") &&
      (!*args || !strcmp(args, "selection") || !strcmp(args, "-i"))) return BINDING_BOOK;
  return BINDING_ANYWHERE;
}

/* Check the command's destination before matching a key or a prefix. */
int tui_binding_available(struct tui *t, const struct binding *b) {
  switch (binding_target(b)) {
  case BINDING_LIBRARY: return library_context(t);
  case BINDING_PREVIEW: return preview_available(t);
  case BINDING_BOOK: {
    struct panel *p = panel_view_owner(t);
    sqlite3_int64 book = 0;
    if (p) return panel_points_at(p, &book) && book != 0;
    return library_context(t) && (t->peek || rows_current(t) || t->rows.nmarks);
  }
  case BINDING_ANYWHERE: return 1;
  }
  return 1;
}

static void c_filter(struct tui *t, const char *args) {
  if (!tui_library_context(t, "filter")) return;
  rows_set_filter(t, args);
}

static void c_prompt(struct tui *t, const char *args) {
  if (arg_is(args, "filter")) tui_prompt(t, PROMPT_FILTER, t->rows.filter);
  else if (arg_is(args, "search")) tui_prompt(t, PROMPT_SEARCH, "");
  else tui_prompt(t, PROMPT_COMMAND, arg_rest(args));
}

static void c_search(struct tui *t, const char *args) {
  if (!tui_library_context(t, "search")) return;
  if (arg_is(args, "next")) rows_search_next(t, 1);
  else if (arg_is(args, "prev")) rows_search_next(t, -1);
  else if (arg_is(args, "clear") || !*args) rows_search(t, NULL);
  else {
    rows_search_begin(t);
    rows_search_end(t, args, 1);
  }
}

static void c_sort(struct tui *t, const char *args) {
  if (!tui_library_context(t, "sort")) return;
  /* replace any sort: term in the current filter */
  sbuf f = SBUF_INIT;
  const char *p = t->rows.filter ? t->rows.filter : "";
  while (*p) {
    while (*p == ' ') p++;
    const char *e = p;
    while (*e && *e != ' ') e++;
    if (e > p && strncmp(p, "sort:", 5) != 0) {
      if (f.len) sb_putc(&f, ' ');
      sb_putn(&f, p, (size_t)(e - p));
    }
    p = e;
  }
  if (*args) sb_printf(&f, "%ssort:%s", f.len ? " " : "", args);
  rows_set_filter(t, f.s ? f.s : "");
  sb_free(&f);
}

static void c_visual(struct tui *t, const char *args) {
  if (!tui_library_context(t, "visual")) return;
  if (t->mode == MODE_VISUAL) {
    t->mode = MODE_NORMAL;
    t->rows.anchor = -1;
  } else if (t->rows.n > 0) {
    t->mode = MODE_VISUAL;
    t->rows.anchor = t->rows.cur;
  }
  tui_dirty(t);
}

/* What a mark command did, said as what happened: unmarking every book says
 * how many were unmarked, unmarking some how many and what is still marked,
 * and marking (or unmarking one) how many are marked now. */
static void mark_said(struct tui *t, int marked, int unmarked) {
  int now = t->rows.nmarks;
  if (marked && unmarked) tui_msg(t, 0, "%d marked, %d unmarked", marked, unmarked);
  else if (unmarked && now == 0) tui_msg(t, 0, "%d unmarked", unmarked);
  else if (unmarked > 1) tui_msg(t, 0, "%d unmarked, %d still marked", unmarked, now);
  else if (!marked && !unmarked && now == 0) tui_msg(t, 0, "no books were marked");
  else tui_msg(t, 0, "%d marked", now);
}

static void c_mark(struct tui *t, const char *args) {
  if (!tui_library_context(t, "mark")) return;
  struct rows *r = &t->rows;
  int before = r->nmarks, marked = 0, unmarked = 0;
  if (arg_is(args, "all")) {
    rows_mark_all(t, 1);
    marked = r->nmarks - before;
  } else if (arg_is(args, "none")) {
    rows_mark_all(t, 0);
    unmarked = before;
  } else if (arg_is(args, "invert")) {
    int in_list = 0;
    for (int i = 0; i < r->nall; i++) in_list += rows_marked(t, r->all[i]);
    rows_mark_all(t, -1);
    unmarked = in_list;
    marked = r->nmarks - (before - in_list);
  } else if (t->mode == MODE_VISUAL && r->anchor >= 0) {
    /* a range: mark it all, unless it is all marked already */
    int n;
    sqlite3_int64 *ids = rows_selection(t, &n);
    int all = 1;
    for (int i = 0; i < n; i++) all = all && rows_marked(t, ids[i]);
    for (int i = 0; i < n; i++) rows_mark(t, ids[i], !all);
    free(ids);
    if (all) unmarked = before - r->nmarks;
    else marked = r->nmarks - before;
    c_visual(t, "");
  } else if (rows_head(t, r->cur)) {
    /* a heading: every book under it, unless they all are already */
    const struct ghead *h = rows_head(t, r->cur);
    int all = 1;
    for (int i = 0; i < h->nbooks; i++) all = all && rows_marked(t, r->all[h->books[i]]);
    for (int i = 0; i < h->nbooks; i++) rows_mark(t, r->all[h->books[i]], !all);
    if (all) unmarked = before - r->nmarks;
    else marked = r->nmarks - before;
    rows_move(t, r->cur + 1);
  } else if (rows_current(t)) {
    rows_mark(t, rows_current(t), -1);
    if (r->nmarks < before) unmarked = 1;
    else marked = 1;
    rows_move(t, r->cur + 1);
  }
  mark_said(t, marked, unmarked);
}

static void c_focus(struct tui *t, const char *args) {
  if (arg_is(args, "next") || !*args) wm_focus_next(t, 1);
  else if (arg_is(args, "prev")) wm_focus_next(t, -1);
  else if (arg_is(args, "panel")) wm_focus_panel(t, arg_is(arg_rest(args), "prev") ? -1 : 1);
  else if (arg_is(args, "back")) wm_focus_back(t);
  else wm_focus_dir(t, args[0]);
}

static void c_split(struct tui *t, const char *args) {
  char dir = arg_is(args, "h") ? 'h' : 'v';
  const char *view = (arg_is(args, "h") || arg_is(args, "v")) ? arg_rest(args) : args;
  if (!wm_split(t, dir, view)) return;
  if (*view) tui_msg(t, 1, "no such view: %s (views: list, preview)", view);
  else tui_msg(t, 1, "a panel is not split: :split list, or :split preview");
}

static void c_close(struct tui *t, const char *args) { wm_close(t); }
static void c_only(struct tui *t, const char *args) { wm_only(t); }
static void c_resize(struct tui *t, const char *args) {
  static const struct { const char *word; char dir; int cells; } dirs[] = {
    {"left", 'h', 2}, {"right", 'l', 2}, {"up", 'k', 1}, {"down", 'j', 1},
  };
  for (size_t i = 0; i < ARRAY_LEN(dirs); i++)
    if (arg_is(args, dirs[i].word)) {
      int n = atoi(arg_rest(args));
      wm_resize_dir(t, dirs[i].dir, n > 0 ? n : dirs[i].cells);
      return;
    }
  wm_resize(t, atoi(args));
}

static void c_preview(struct tui *t, const char *args) {
  if (arg_is(args, "scroll")) preview_scroll(t, atoi(arg_rest(args)));
  else if (arg_is(args, "page")) preview_page(t, atoi(arg_rest(args)));
  else if (arg_is(args, "graphic")) preview_toggle_graphic(t);
  else if (arg_is(args, "pan")) preview_pan(t, atoi(arg_rest(args)));
  else if (arg_is(args, "zoom")) preview_zoom(t, atoi(arg_rest(args)));
  else if (arg_is(args, "select")) preview_select(t);
  else if (arg_is(args, "add")) {
    /* read the file as far as the page being looked at */
    sqlite3_int64 book;
    int page, indexed;
    if (!preview_position(t, &book, &page, &indexed)) tui_msg(t, 1, "there is no file in the preview");
    else if (page <= indexed) tui_msg(t, 0, "page %d is read already: the first %d pages of this file are", page, indexed);
    else {
      tui_index_page(t, book, page);
    }
  } else tui_msg(t, 1, "preview scroll N | page N | graphic | zoom N | pan N | select | add");
}

static void c_index(struct tui *t, const char *args) {
  long long book;
  int page;
  if (sscanf(args, "%lld %d", &book, &page) == 2) tui_index_page(t, book, page); /* as far as that page */
  else tui_start_index(t, arg_is(args, "force"));
}

static void c_reload(struct tui *t, const char *args) {
  if (t->indexing) {
    tui_msg(t, 1, "indexing is running; try again when it finishes");
    return;
  }
  if (t->mirroring) {
    tui_msg(t, 1, "calibre's database is being read already");
    return;
  }
  tui_mirror(t, 2, 1); /* asked for: every book, not only those calibre marked changed */
}

/* :set alone: every setting, lulibre's and those made in Lua, its value
 * and where it comes from, with what it is */
static void set_list(struct tui *t) {
  static const char *const from[] = {[FROM_DEFAULT] = "", [FROM_STATE] = "  (saved)", [FROM_API] = "  (set)",
                                     [FROM_CLI] = "  (command line)"};
  struct settings *st = t->app->settings;
  sbuf out = SBUF_INIT;
  for (int pass = 0; pass < 2; pass++) {
    sb_puts(&out, pass ? "\nMADE IN LUA   setman.create(name, {type=, default=, choices=, help=})\n" : "SETTINGS   :set name=value\n");
    for (int i = 0; i < settings_count(st); i++) {
      const struct setting_def *d = settings_def(st, i);
      if (!!(d->flags & SETTING_MADE) != pass || d->flags & SETTING_CLI_ONLY) continue;
      char *v = settings_format(d, settings_value(st, i));
      sb_printf(&out, "  %-20s %s%s\n      %s%s%s%s\n", d->name, *v ? v : "\"\"", from[settings_origin(st, i)], d->help,
                d->choices ? " (" : "", d->choices ? d->choices : "", d->choices ? ")" : "");
      free(v);
    }
  }
  tui_pager_folded(t, "settings", out.s, -1);
  sb_free(&out);
}

static void c_set(struct tui *t, const char *args) {
  const char *eq = strchr(args, '=');
  char *err = NULL;
  if (!*args) {
    set_list(t);
    return;
  }
  if (!eq) {
    int i = settings_find(t->app->settings, args);
    if (i < 0) {
      tui_msg(t, 1, "no setting is called %s", args);
      return;
    }
    char *v = settings_format(settings_def(t->app->settings, i), settings_value(t->app->settings, i));
    tui_msg(t, 0, "%s=%s", args, v);
    free(v);
    return;
  }
  char *name = xstrndup(args, (size_t)(eq - args));
  if (app_set(t->app, name, eq + 1, &err)) {
    tui_msg(t, 1, "%s", err);
    free(err);
  } else {
    tui_msg(t, 0, "%s", args);
  }
  free(name);
}

static void c_echo(struct tui *t, const char *args) {
  tui_msg(t, 0, "%s", args);
}

static void c_help(struct tui *t, const char *args) {
  if (arg_is(args, "plain")) command_help(t, 1);
  else if (*args) guides_help(t, args);
  else command_help(t, 0);
}

static void c_source(struct tui *t, const char *args) {
  if (*args >= '1' && *args <= '9' && !args[1]) { /* the tab with that number */
    char cmd[128];
    if (!tab_command(t, *args - '1', cmd, sizeof cmd)) tui_msg(t, 0, "the bar has no tab %s", args);
    else c_source(t, cmd + strlen("source "));
    return;
  }
  const char *name = *args ? args : t->workspace == 0 ? "sync" : "library";
  int workspace = wm_workspace_id(name);
  if (workspace == 0) {
    wm_workspace(t, 0);
    rows_set_source(t, 0);
    preview_book_changed(t);
    return;
  }
  if (workspace == 1 || workspace == 2) {
    wm_workspace(t, workspace);
    struct node *all[32];
    int n = wm_leaves(t, all, 32), open = 0;
    for (int i = 0; i < n; i++)
      if (all[i]->cls == &view_panel && panel_place(all[i]->state) == ctx_named("review"))
        open = 1;
    if (!open)
      tui_exec(t, workspace == 1 ? "review" : "sync review");
    if (workspace == 2)
      tui_mirror(t, 0, 0);
    return;
  }
  int screen = ctx_named(name);
  if (screen >= 0 && ctx_is_tab(screen)) {
    if (workspace < 0) {
      workspace = 4;
      const char *next, *title;
      for (int i = 0, c; (c = ctx_tab(i, &next, &title)) >= 0; i++) {
        if (!strcmp(next, "config"))
          continue;
        if (c == screen)
          break;
        workspace++;
      }
    }
    wm_workspace(t, workspace);
    if (t->screen_tab && panel_is_open(t->screen_tab) && panel_place(t->screen_tab) == screen)
      panel_focus(t->screen_tab);
    else
      tui_exec(t, name);
    return;
  }
  tui_msg(t, 1, "Unknown workspace: %s", name);
}

/* ---- pickers ---- */

/* ---- the list as a tree ---- */

static void group_save(struct tui *t) {
  const struct rows *r = &t->rows;
  sqlite3_stmt *st;
  if (sqlite3_prepare_v2(t->app->db.h, "INSERT OR REPLACE INTO kv(key, value) VALUES('list:group', ?)", -1, &st, NULL) != SQLITE_OK)
    return;
  char *v = xasprintf("%s%s", r->group ? r->group : "none", r->group_by_count ? " count" : "");
  sqlite3_bind_text(st, 1, v, -1, SQLITE_TRANSIENT);
  sqlite3_step(st);
  sqlite3_finalize(st);
  free(v);
}

static void c_pick(struct tui *t, const char *args);

static void c_group(struct tui *t, const char *args) {
  if (!tui_library_context(t, "group")) return;
  struct rows *r = &t->rows;
  if (!*args) {
    c_pick(t, "group");
    return;
  }
  char by[32] = "", order[32] = "";
  sscanf(args, "%31s %31s", by, order);
  int by_count = r->group_by_count;
  /* ":group count" and ":group name" change the order of the headings alone */
  if (!strcmp(by, "count") || !strcmp(by, "name")) {
    snprintf(order, sizeof order, "%s", by);
    snprintf(by, sizeof by, "%s", r->group ? r->group : "none");
  }
  if (*order) by_count = !strcmp(order, "count");
  if (rows_set_group(t, by, by_count)) {
    tui_msg(t, 1, "group: there is no grouping '%s' (author, subject, series, publisher, year, format, folder, none)", by);
    return;
  }
  group_save(t);
  if (r->source) tui_msg(t, 0, "the library will be grouped by %s; the sync folder is listed plainly", r->group ? r->group : "nothing");
  else if (r->group)
    tui_msg(t, 0, "grouped by %s, %s: %s opens a heading, %s all of them; %s changes the grouping", r->group,
            r->group_by_count ? "the largest first" : "by name", key_hint("enter"), key_hint("fold all"), key_hint("pick group"));
  else tui_msg(t, 0, "the plain list");
}

static void c_fold(struct tui *t, const char *args) {
  if (!tui_library_context(t, "fold")) return;
  if (!t->rows.head_of) {
    if (!t->rows.group) tui_msg(t, 0, "the list is not grouped: %s groups it", key_hint("pick group"));
    return;
  }
  rows_fold(t, arg_is(args, "open") ? 'o' : arg_is(args, "close") ? 'c' : arg_is(args, "all") ? 'O' : arg_is(args, "none") ? 'C' : 't');
}

/* Enter: a heading opens or closes; a book goes to the edit form. */
static void c_enter(struct tui *t, const char *args) {
  if (!tui_library_context(t, "enter")) return;
  if (rows_head(t, t->rows.cur)) rows_fold(t, 't');
  else if (rows_current(t)) tui_exec(t, "edit");
}

static void accept_word(struct tui *t, sqlite3_int64 id, const char *text, void *ud) {
  /* ud: the command; the choice's first word is what it is given */
  char word[32] = "";
  sscanf(text, "%31s", word);
  char *line = xasprintf("%s %s", (const char *)ud, !strcmp(word, "(none)") ? "" : word);
  tui_exec(t, line);
  free(line);
}

static void accept_book(struct tui *t, sqlite3_int64 id, const char *text, void *ud) {
  if (rows_reveal(t, id)) {
    preview_book_changed(t);
    return;
  }
  t->rows.want_id = id; /* not in the current list: show everything, land on it */
  rows_set_filter(t, "");
}

static void accept_filter(struct tui *t, sqlite3_int64 id, const char *text, void *ud) {
  /* ud is the field; the value is quoted so spaces and quotes survive */
  const char *field = ud;
  sbuf f = SBUF_INIT;
  if (field) {
    sb_printf(&f, "%s\"", field);
    for (const char *p = text; *p; p++) {
      if (*p == '"') sb_putc(&f, '\\');
      sb_putc(&f, *p);
    }
    sb_putc(&f, '"');
  } else {
    const char *arrow = strstr(text, "  →  ");
    sb_puts(&f, arrow ? arrow + strlen("  →  ") : text);
  }
  rows_set_filter(t, f.s);
  sb_free(&f);
}

static void c_pick(struct tui *t, const char *args) {
  if (!tui_library_context(t, "pick")) return;
  sqlite3 *h = t->app->db.h;
  sqlite3_stmt *st;
  struct picker *p;
  if (arg_is(args, "authors")) {
    p = picker_new(t, "authors", accept_filter, "author:=");
    if (sqlite3_prepare_v2(h, "SELECT name, n_books FROM authors WHERE id > 0 ORDER BY n_books DESC, name", -1,
                           &st, NULL) == SQLITE_OK) {
      while (sqlite3_step(st) == SQLITE_ROW) {
        char d[32];
        snprintf(d, sizeof d, "%d", sqlite3_column_int(st, 1));
        picker_add(p, 0, (const char *)sqlite3_column_text(st, 0), d);
      }
      sqlite3_finalize(st);
    }
  } else if (arg_is(args, "subjects")) {
    p = picker_new(t, "subjects", accept_filter, "subject:");
    if (sqlite3_prepare_v2(h, "SELECT name, n_books FROM tags WHERE id > 0 ORDER BY n_books DESC, name", -1, &st,
                           NULL) == SQLITE_OK) {
      while (sqlite3_step(st) == SQLITE_ROW) {
        char d[32];
        snprintf(d, sizeof d, "%d", sqlite3_column_int(st, 1));
        picker_add(p, 0, (const char *)sqlite3_column_text(st, 0), d);
      }
      sqlite3_finalize(st);
    }
  } else if (arg_is(args, "group")) {
    static const char *const ways[][2] = {
      {"none", "the plain list"}, {"author", "under their authors"}, {"subject", "the tree of subjects"},
      {"series", "under their series"}, {"publisher", "under their publishers (and journals)"}, {"year", "by year, the newest first"},
      {"format", "pdf, djvu, epub ..."}, {"folder", "as the calibre library is filed on disk"},
      {"count", "order the headings by size"}, {"name", "order the headings by name"},
    };
    p = picker_new(t, "group the list by", accept_word, "group");
    for (size_t i = 0; i < ARRAY_LEN(ways); i++) picker_add(p, 0, ways[i][0], ways[i][1]);
  } else if (arg_is(args, "sort")) {
    static const char *const orders[][2] = {
      {"title", "by title"}, {"author", "by author"}, {"-year", "the newest first"}, {"year", "the oldest first"},
      {"-added", "the latest additions first"}, {"-modified", "the latest changes first"}, {"series", "by series and number"},
      {"id", "in calibre's own order"}, {"(none)", "as the filter gives them"},
    };
    p = picker_new(t, "sort the books by", accept_word, "sort");
    for (size_t i = 0; i < ARRAY_LEN(orders); i++) picker_add(p, 0, orders[i][0], orders[i][1]);
  } else if (arg_is(args, "filters")) {
    static const char *const presets[] = {
      "everything  →  ",
      "marked  →  is:marked",
      "unknown author  →  author:unknown",
      "author is a list  →  is:listauthor",
      "title looks like a filename  →  is:filetitle",
      "no subject  →  subject:none",
      "no identifiers  →  no:ids -is:noncatalog",
      "non-catalog works  →  is:noncatalog",
      "no date  →  no:date",
      "no publisher  →  no:publisher",
      "no usable text (OCR candidates)  →  is:needsocr",
      "could not be read  →  is:error",
      "file missing on disk  →  is:missing",
      "recently added  →  sort:-added",
    };
    p = picker_new(t, "filters", accept_filter, NULL);
    for (size_t i = 0; i < ARRAY_LEN(presets); i++) picker_add(p, 0, presets[i], NULL);
  } else {
    p = picker_new(t, "books", accept_book, NULL);
    if (sqlite3_prepare_v2(h,
                           t->rows.source
                             ? "SELECT id, title, CASE WHEN authors IN ('Unknown', '()') THEN NULL"
                               " ELSE authors END FROM books WHERE id < 0 ORDER BY id DESC"
                             : "SELECT id, title, CASE WHEN authors IN ('Unknown', '()') THEN NULL"
                               " ELSE authors END FROM books WHERE id > 0 ORDER BY id",
                           -1, &st, NULL) == SQLITE_OK) {
      while (sqlite3_step(st) == SQLITE_ROW) {
        const char *title = (const char *)sqlite3_column_text(st, 1);
        picker_add(p, sqlite3_column_int64(st, 0), title ? title : "",
                   (const char *)sqlite3_column_text(st, 2));
      }
      sqlite3_finalize(st);
    }
  }
  picker_open(t, p);
}

void commands_builtin(void) {
  edit_commands();
  command_register("restart-scripts", c_restart_scripts,
                   "start the scripts again in a new Lua state: init.lua runs first, as at start");
  command_register("quit", c_quit, "leave lulibre");
  command_register("move", c_move, "+N | -N | top | bottom | half-down | half-up | page-down | page-up");
  command_register("filter", c_filter, "[filter]  show only matching books; no argument shows all");
  command_register("search", c_search,
                   "next | prev | clear | <filter>  jump between matching books without narrowing");
  command_register("prompt", c_prompt, "command | search | filter  open the bottom line for typing");
  command_register("sort", c_sort, "[-]id | title | author | year | series | added | modified");
  command_register("group", c_group,
                   "[author | subject | series | publisher | year | format | folder | none] [name | count]  the list as a tree");
  command_register("fold", c_fold, "toggle | open | close | all | none  open and close the headings of a grouped list");
  command_register("enter", c_enter, "open or close the heading under the cursor; on a book, edit it");
  command_register("mark", c_mark, "toggle | all | none | invert");
  command_register("visual", c_visual, "start or end a range selection");
  command_register("focus", c_focus,
                   "next | prev | h | j | k | l: the windows (list, previews, console) · panel [prev]: the panels · back: from a panel to its window");
  command_register("split", c_split, "[v|h] [list|preview]  open another window");
  command_register("close", c_close, "close the focused window");
  command_register("only", c_only, "close every window but the focused one");
  command_register("resize", c_resize,
                   "left | right | up | down [N]  move the line beside the focused window;  +N | -N  grow or shrink it");
  command_register("preview", c_preview,
                   "scroll N | page N | graphic | zoom +1|-1|0 | pan N  (zoom and pan: image only)");
  command_register("pick", c_pick, "books | authors | subjects | filters  fuzzy finder");
  command_register("index", c_index, "[force | BOOK PAGE]  extract text from new or changed files; or read a file as far as that page");
  command_register("reload", c_reload, "read calibre's metadata again now, every book");
  command_register("source", c_source,
                   "[N | library | sync | SCREEN]  the bar's tabs: the tab numbered N, the calibre library or the sync folder in the list, or a tab screen");
  command_register("set", c_set, "[name[=value]]  show or change a setting; alone, every setting");
  command_register("echo", c_echo, "text  show a message");
  command_register("help", c_help, "[TOPIC | plain]  the keys, by where they work; the guides, where they speak of TOPIC; or plain, keys and commands as one long page");
  command_set_complete("set", COMPLETE_SETTING, NULL);
  command_set_complete("help", COMPLETE_HELP, NULL);
  command_set_complete("filter", COMPLETE_FILTER, NULL);
  command_set_complete("search", COMPLETE_FILTER, NULL);
  command_set_complete("sort", COMPLETE_WORDS,
                       "id title author year series added modified -id -title -author -year -added -modified");
  command_set_complete("source", COMPLETE_WORDS, "library sync");
  command_set_complete("pick", COMPLETE_WORDS, "books authors subjects filters");
  command_set_complete("mark", COMPLETE_WORDS, "toggle all none invert");
  command_set_complete("preview", COMPLETE_WORDS, "graphic scroll page zoom pan");
  command_set_complete("focus", COMPLETE_WORDS, "next prev h j k l panel back");
  command_set_complete("index", COMPLETE_WORDS, "force");
  command_set_complete("group", COMPLETE_WORDS, "author subject series publisher year format folder none name count");
  command_set_complete("fold", COMPLETE_WORDS, "toggle open close all none");
  command_set_complete("move", COMPLETE_WORDS, "top bottom half-down half-up page-down page-up");
  command_set_complete("prompt", COMPLETE_WORDS, "command search filter");
}

/* The places whose keys the focused window takes, the first first: a
 * panel's screen, a form's, a panel's own; the console's; the preview's
 * while selecting. None for the list, whose keys are the global ones. */
static int focused_places(struct tui *t, int out[3]) {
  const struct view_class *cls = t->focus ? t->focus->cls : NULL;
  int n = 0;
  if (preview_selecting(t)) {
    out[n++] = KC_SELECT;
  } else if (cls == &view_console) {
    out[n++] = KC_CONSOLE;
  } else if (cls == &view_pager) {
    out[n++] = KC_PAGER;
  } else if (cls == &view_panel) {
    struct panel *p = t->focus->state;
    if (panel_place(p) >= 0) out[n++] = panel_place(p);
    if (panel_form(p)) out[n++] = KC_FORM;
    out[n++] = KC_PANEL;
  }
  struct panel *owner = panel_view_owner(t);
  if (owner && panel_place(owner) >= 0 && (n == 0 || out[0] != panel_place(owner))) {
    if (n < 3) { for (int i = n; i > 0; i--) out[i] = out[i - 1]; out[0] = panel_place(owner); n++; }
  }
  return n;
}

/* a link in the help: target is taken over */
static void help_link(struct rich *h, size_t off, size_t len, char *target) {
  rich_link(h, off, len, target);
  free(target);
}

/* a place's keys, its title a link to what the guides say of it */
static void help_place(struct rich *r, int place) {
  sbuf *h = &r->text;
  size_t at = h->len;
  ctx_describe(place, h, 1);
  const char *line = h->s + at, *call = strstr(line, "   keymap.set(");
  size_t len = call && call < line + strcspn(line, "\n") ? (size_t)(call - line) : strcspn(line, "\n");
  help_link(r, at, len, xasprintf("%s\nKeys that belong to a place", ctx_name(place)));
}

/* ? and :help: the focused window's keys first, open; then the global
 * keys, the other places' and the commands, under headings that open and
 * close (as they were left last time), and the guides. A key, a command or
 * a place is a link to what the guides say of it. :help-plain shows every
 * heading open. :help TOPIC opens the guides where they speak of TOPIC. */
static void command_help(struct tui *t, int plain) {
  struct rich r = {0};
  sbuf *h = &r.text;
  /* a screen's panel moves as any panel does: those keys come after its own */
  int first[3], nfirst = focused_places(t, first);
  for (int c = 0; c < nfirst; c++) {
    help_place(&r, first[c]);
    sb_putc(h, '\n');
  }
  sb_puts(h, "KEYS   keymap.set(mode, key, command [, {desc=, hidden=}])\n");
  for (int i = 0; i < t->km->n; i++) {
    const struct binding *b = &t->km->b[i];
    if (!(b->modes & (MODE_NORMAL | MODE_VISUAL | MODE_LIST | MODE_PREVIEW)) || b->hidden) continue;
    sbuf k = SBUF_INIT;
    key_format(&k, b->keys, b->nkeys);
    sb_puts(h, "  ");
    help_link(&r, h->len, k.len,
              b->command ? xasprintf("%s\n:%.*s", k.s, (int)strcspn(b->command, " "), b->command) : xstrdup(k.s));
    sb_printf(h, "%-12s %s%s\n", k.s, b->about ? b->about : b->command ? b->command : "a Lua function",
              b->modes == MODE_VISUAL ? "   (while selecting)" : b->modes == MODE_LIST ? "   (in the list)"
              : b->modes == MODE_PREVIEW ? "   (in the preview)"
              : binding_target(b) == BINDING_LIBRARY ? "   (Library list)"
              : binding_target(b) == BINDING_PREVIEW ? "   (with a preview open)"
              : binding_target(b) == BINDING_BOOK ? "   (with a book selected)" : "");
    sb_free(&k);
  }
  for (int c = 0; c < ctx_count(); c++) {
    int shown = !ctx_action_name(c, 1); /* one with no keys of its own, the preview */
    for (int k = 0; k < nfirst; k++) shown = shown || first[k] == c;
    if (shown) continue;
    sb_putc(h, '\n');
    help_place(&r, c);
  }
  sb_puts(h, "\nCOMMANDS   type : then the name; a unique prefix is enough\n"
              "  A command acts on the range being selected, else on the marked books in the list, else on\n"
              "  the book under the cursor.\n");
  for (int i = 0; i < ncmds; i++) {
    sb_puts(h, "  ");
    help_link(&r, h->len, strlen(cmds[i].name), xasprintf(":%s\n%s", cmds[i].name, cmds[i].name));
    sb_printf(h, "%-10s %s\n", cmds[i].name, cmds[i].help);
  }
  sb_putc(h, '\n');
  help_link(&r, h->len, strlen("SEARCH AND FILTER"), xstrdup("filters"));
  sb_puts(h,
          "SEARCH AND FILTER   / jumps to matches (n and N step through them);\n"
          "                    & narrows the list to them. Both take the same terms:\n"
          "  word  \"a phrase\"        in title, authors or subject\n"
          "  author:erdos  subject:number-theory  year:>1990  fmt:djvu\n"
          "  title:~^%d+%.%d+        ~ takes a Lua pattern;  = exact;  ^ prefix\n"
          "  text:\"class field\"      full text of the indexed pages\n"
          "  author:unknown  subject:none  no:ids  is:filetitle  is:marked\n"
          "  -term negates;  or  starts an alternative;  sort:-added orders\n\n");
  guides_list(t, &r);
  rich_plain(&r);
  tui_pager_rich(t, "help", &r, plain ? -1 : nfirst ? nfirst : 1, NULL);
}
