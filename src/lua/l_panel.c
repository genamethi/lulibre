/* Panels: tables a script fills and steers. The edit form, proposal review
 * and pattern capture are Lua scripts built on this.
 *
 *   local p <close> = uiman.panel{
 *     title = "review", help = "a accept  r reject  w write",
 *     columns = { {"Field", 12}, "Current", "Proposed", {"Source", 18} },
 *     rows = { {"authors", "Unknown", "E. Di Nardo", "title page", id = 1299, style = "ok"} },
 *     follow = true,      -- moving through rows moves the list to row.id
 *     preview = 12,       -- the preview shows this book while the panel is up,
 *                         -- or (a string) says that in place of a book
 *     height = 0.45,      -- share of the screen
 *     side = "left",      -- a column down the left instead (width = 0.28);
 *                         -- "main": in the list's window, which comes back when
 *                         -- the panel closes (the focus stays where it was)
 *     focus = false,      -- leave the focus where it is (a panel takes it otherwise)
 *     screen_tab = true,  -- the panel is the bar's Configuration tab while open
 *     moves = true,       -- wait() also returns "<Move>" when the cursor moves
 *     dialog = true,      -- Esc closes it, as q does (a form that asks
 *                         -- something); in other panels Esc goes back to
 *                         -- the window and leaves the panel open
 *     reloads = true,     -- and "<Reload>" when the library has been read again
 *     tabs = { "this run (9)", "all waiting (212)" }, tab = 1,
 *                         -- names in the bar, one of them as the one in view
 *     screen = "review",             -- the screen it is (scrnman.create): a key
 *                                    -- bound to one of its actions reaches
 *                                    -- wait() as the action's name, and the
 *                                    -- bar shows its hint where no help is
 *     view = "about",                -- one of the screen's views (scrnman.create's
 *                                    -- views): placed as it says, closed with
 *                                    -- the screen's main panel
 *     form = true,                   -- the rows are a form's fields, {label,
 *                                    -- value} each: the place form's edit asks
 *                                    -- for a field's value on the line, and
 *                                    -- wait() returns "edit", the row and it
 *     keys = { "a", "r", "<CR>" },   -- else the keys this script handles, and
 *     pass = "preview yank",         -- the global commands its other keys may
 *                                    -- still reach (P, ], yy ...); see below
 *   }
 *   while true do
 *     local key, row = p:wait()     -- nil once the panel is closed; one
 *                                   -- task waits on a panel, a second raises
 *     if not key then break end
 *     ...
 *     p:rows(new_rows)
 *   end
 *
 *   p:update{rows=rows, title=title, detail=band, cursor=key} applies rows and title in
 *     one UI turn, preserving the UI's selected key and viewport offset.
 *     wait() reports <Update> after delivery. Rows may carry a unique string
 *     key and integer revision; id remains the book followed by the preview.
 *   p:detail(key, revision, rows) publishes evidence only while the named
 *     content remains selected. wait() returns action, row, value, displayed,
 *     with displayed.key/revision captured when the input occurred.
 *   p:rows(rows)  p:title(s)  p:help(s)  p:cursor([row])  p:close()
 *   p:preview(id | text | nil)   what the preview shows while it is up; nil
 *                          gives it back to the rows (or the list)
 *   p:hide()  p:show()     off the screen and back, without closing: around a
 *                          panel opened on top of this one
 *   p:focus()              the cursor to it (shown again first if hidden)
 *   p:height(share)        resize (a share of the screen, 0.1 to 0.9)
 *   p:keys(list)           say again which keys are handled
 *   p:tabs(names, current) the names in the bar and which is in view. The
 *                          panel only draws them: the script switches, on
 *                          keys of its choosing, and wait() returns "<Tab>"
 *                          and the tab's number when one is clicked
 *   p:send(key [, row])    make wait() return key, from another task: how a
 *                          script that is not the panel's own tells it that
 *                          something it shows has changed
 *
 * Panel navigation and explicit screen/form actions take precedence over
 * normal bindings. Other normal commands and functions remain available;
 * explicit pass restricts them by command word, beyond common utilities.
 * Matching uses complete sequences across scopes, so shared first keys do
 * not reserve an entire prefix. A dead prefix retries its final key in all
 * scopes, and focus or input-mode changes clear the pending sequence.
 * A column is a title, or {title, width}: width in columns, or 0 or less
 * for a share of what is left. Row styles: dim accent ok warn error, and
 * head and note, whose first cell is shown across the whole width. */
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <lauxlib.h>
#include <lua.h>

#include "app.h"
#include "core/queue.h"
#include "core/util.h"
#include "lua/bridge.h"
#include "lua/lapi.h"
#include "lua/sched.h"
#include "tui/tui.h"

#define MT "lulibre.panel"

struct pevent {
  long long id, revision;
  int has_key, row;
  char key[32];
  char *value, *item;
  struct pevent *next;
  int near_end;
};

/* The panel itself belongs to the interface thread; this, the script's side
 * of it, to the Lua thread. Each side knows the other only by the panel's
 * number: calls go to the interface as messages (lua/uicall.c), keys come
 * back as messages, and a message for a panel a side no longer has is
 * dropped there. */
struct lpanel {
  struct app *app;
  long long id;
  struct task *waiter;
  struct pevent *head, *tail;
  int closed; /* the panel has closed, or was closed from Lua */
};

/* ---- the panels by number: each table belongs to its thread ---- */

struct slot {
  long long id;
  void *v;
};

struct table {
  struct slot *s;
  int n;
};

static void *find(struct table *t, long long id) {
  for (int i = 0; i < t->n; i++)
    if (t->s[i].id == id) return t->s[i].v;
  return NULL;
}

static void put(struct table *t, long long id, void *v) {
  t->s = xrealloc(t->s, (size_t)(t->n + 1) * sizeof *t->s);
  t->s[t->n++] = (struct slot){id, v};
}

static void drop(struct table *t, long long id) {
  for (int i = 0; i < t->n; i++)
    if (t->s[i].id == id) t->s[i] = t->s[--t->n];
}

static struct table lua_side; /* the Lua thread's: id -> struct lpanel */
struct ui_panel {
  struct panel *p;
  long long detail, revision;
  char *selected;
};
static struct table ui_side; /* the interface thread's: id -> struct ui_panel */
static long long next_id;

static void event_free(struct pevent *e) {
  free(e->value);
  free(e->item);
  free(e);
}

static int event_push(lua_State *L, const struct pevent *e) {
  lua_pushstring(L, e->key);
  lua_pushinteger(L, e->row + 1);
  if (e->value)
    lua_pushstring(L, e->value);
  else
    lua_pushnil(L);
  lua_newtable(L);
  lua_pushboolean(L, e->near_end);
  lua_setfield(L, -2, "near_end");
  if (e->item) {
    lua_pushstring(L, e->item);
    lua_setfield(L, -2, "key");
  }
  lua_pushinteger(L, e->revision);
  lua_setfield(L, -2, "revision");
  return 4;
}

static int notification(const char *key) {
  return !strcmp(key, "<Move>") || !strcmp(key, "<Reload>") || !strcmp(key, "<Refresh>") || !strcmp(key, "<Update>");
}

static void deliver(struct app *app, void *arg) { /* Lua thread */
  struct pevent *e = arg;
  struct lpanel *lp = find(&lua_side, e->id);
  if (!lp) { /* the Lua object is gone */
    event_free(e);
    return;
  }
  if (!e->has_key) lp->closed = 1;
  if (lp->waiter) {
    struct task *t = lp->waiter;
    lp->waiter = NULL;
    lua_State *L = sched_end_wait(t);
    if (L && e->has_key) {
      sched_wake(t, event_push(L, e));
    } else if (L) {
      lua_pushnil(L);
      sched_wake(t, 1);
    }
    event_free(e);
    return;
  }
  if (!e->has_key) {
    event_free(e);
    return;
  }
  /* Keep every action. Notifications describe replaceable state: remove
   * the older one and append the latest at its actual place in the stream. */
  if (notification(e->key)) {
    struct pevent **at = &lp->head, *prev = NULL;
    while (*at) {
      struct pevent *old = *at;
      if (!strcmp(old->key, e->key)) {
        *at = old->next;
        if (lp->tail == old) lp->tail = prev;
        event_free(old);
        break;
      }
      prev = old;
      at = &old->next;
    }
  }
  if (lp->tail)
    lp->tail->next = e;
  else
    lp->head = e;
  lp->tail = e;
}

/* interface thread: a key the panel does not handle itself (with a form's
 * edited value), or NULL when the panel has closed */
static void on_event(struct panel *p, const char *key, int row, const char *value, void *ud) {
  struct pevent *e = xcalloc(1, sizeof *e);
  e->id = (long long)(intptr_t)ud;
  e->row = row;
  e->value = value ? xstrdup(value) : NULL;
  if (p) {
    e->near_end = panel_near_end(p);
    const char *item = panel_row_key(p, row, &e->revision);
    e->item = item ? xstrdup(item) : NULL;
    /* Clear obsolete evidence on the UI loop, before another frame can
     * display the new selection beside the previous selection's evidence. */
    if (key && (!strcmp(key, "<Move>") || !strcmp(key, "<Update>"))) {
      struct ui_panel *owner = find(&ui_side, e->id);
      struct ui_panel *detail = owner ? find(&ui_side, owner->detail) : NULL;
      int same = owner && owner->selected && item && !strcmp(owner->selected, item) && owner->revision == e->revision;
      if (!same && detail && panel_is_open(detail->p)) panel_clear_rows(detail->p);
      if (owner) {
        free(owner->selected);
        owner->selected = item ? xstrdup(item) : NULL;
        owner->revision = e->revision;
      }
    }
  }
  if (key) {
    e->has_key = 1;
    snprintf(e->key, sizeof e->key, "%s", key);
  }
  queue_post(LOOP_LUA, deliver, e);
}

static struct lpanel *check(lua_State *L) {
  struct lpanel **ud = luaL_checkudata(L, 1, MT);
  if (!*ud) luaL_error(L, "this panel is gone");
  return *ud;
}

/* interface thread: the panel a call names by its number (argument 1), or
 * NULL when it has gone */
static struct panel *panel_of(lua_State *L) {
  struct ui_panel *u = find(&ui_side, luaL_checkinteger(L, 1));
  struct panel *p = u ? u->p : NULL;
  return p && panel_is_open(p) ? p : NULL;
}

/* Lua thread: the call fn, made on the interface thread with the panel's
 * number in place of the panel */
static int to_ui(lua_State *L, lua_CFunction fn, const char *name, int ask) {
  struct lpanel *lp = check(L);
  if (lp->closed) return 0;
  lua_pushinteger(L, lp->id);
  lua_replace(L, 1);
  return ask ? ui_ask(L, fn, name) : ui_send(L, fn, name);
}

static int style_of(lua_State *L, int idx) {
  static const char *const names[] = {"normal", "dim", "accent", "ok", "warn", "error", "head", "note", NULL};
  lua_getfield(L, idx, "style");
  int style = PSTYLE_NORMAL;
  if (lua_isstring(L, -1)) {
    const char *s = lua_tostring(L, -1);
    for (int i = 0; names[i]; i++)
      if (!strcmp(names[i], s)) style = i;
  }
  lua_pop(L, 1);
  return style;
}

/* rows table at idx -> the panel */
/* a form's rows, {label, value [, note]} each: its fields, the label their name
 */
static void set_fields(lua_State *L, struct panel *p, int idx) {
  int n = (int)lua_rawlen(L, idx), any = 0;
  char **cell[3];
  for (int c = 0; c < 3; c++)
    cell[c] = xcalloc((size_t)n + 1, sizeof *cell[c]);
  for (int i = 0; i < n; i++) {
    lua_rawgeti(L, idx, i + 1);
    for (int c = 0; c < 3; c++) {
      lua_rawgeti(L, -1, c + 1);
      any = any || (c == 2 && !lua_isnil(L, -1));
      cell[c][i] = xstrdup(lua_isnil(L, -1) ? "" : luaL_tolstring(L, -1, NULL));
      lua_settop(L, lua_gettop(L) - (lua_isnil(L, -1) ? 1 : 2));
    }
    lua_pop(L, 1);
  }
  panel_set_fields(p, n, (const char *const *)cell[0], (const char *const *)cell[0], (const char *const *)cell[1],
                   any ? (const char *const *)cell[2] : NULL);
  for (int c = 0; c < 3; c++) {
    for (int i = 0; i < n; i++)
      free(cell[c][i]);
    free(cell[c]);
  }
}

static void read_rows(lua_State *L, struct panel *p, int idx, int append) {
  int offset = append ? panel_row_count(p) : 0;
  idx = lua_absindex(L, idx);
  if (panel_form(p)) {
    int top = lua_gettop(L);
    set_fields(L, p, idx);
    lua_settop(L, top);
  } else {
    luaL_checkstack(L, 80, "panel row");
    if (!append) panel_clear_rows(p);
    lua_Integer n = (lua_Integer)lua_rawlen(L, idx);
    for (lua_Integer i = 1; i <= n; i++) {
      lua_rawgeti(L, idx, i);
      int row = lua_gettop(L);
      const char *cells[32];
      int nc = 0;
      if (lua_istable(L, row)) {
        lua_Integer m = (lua_Integer)lua_rawlen(L, row);
        for (lua_Integer c = 1; c <= m && nc < 32; c++) {
          lua_rawgeti(L, row, c);
          cells[nc++] = luaL_tolstring(L, -1, NULL); /* stays on the stack until added */
        }
        lua_getfield(L, row, "id");
        sqlite3_int64 id = lua_tointeger(L, -1);
        lua_pop(L, 1);
        panel_add_row(p, nc, cells, id, style_of(L, row));
      } else {
        cells[nc++] = luaL_tolstring(L, row, NULL);
        panel_add_row(p, nc, cells, 0, PSTYLE_NORMAL);
      }
      lua_settop(L, row - 1);
    }
  }
  for (lua_Integer i = 1; i <= (lua_Integer)lua_rawlen(L, idx); i++) {
    lua_rawgeti(L, idx, i);
    if (lua_istable(L, -1)) {
      lua_getfield(L, -1, "key");
      size_t len = 0;
      const char *key = lua_isnil(L, -1) ? NULL : luaL_checklstring(L, -1, &len);
      if (key && strlen(key) != len) return (void)luaL_error(L, "a panel row key cannot contain a zero byte");
      lua_getfield(L, -2, "revision");
      panel_row_identity(p, offset + (int)i - 1, key, luaL_optinteger(L, -1, 0));
      lua_pop(L, 2);
    }
    lua_pop(L, 1);
  }
}

static void set_rows(lua_State *L, struct panel *p, int idx) { read_rows(L, p, idx, 0); }

/* a list of key names at idx -> the keys the script calls its own */
static void set_tabs(lua_State *L, struct panel *p, int idx, int current) {
  const char *names[PANEL_TABS];
  idx = lua_absindex(L, idx);
  int n = (int)lua_rawlen(L, idx);
  if (n > PANEL_TABS) n = PANEL_TABS;
  for (int i = 0; i < n; i++) {
    lua_rawgeti(L, idx, i + 1);
    names[i] = luaL_tolstring(L, -1, NULL); /* stays on the stack until set */
    lua_remove(L, -2);
  }
  panel_set_tabs(p, n, names, current);
  lua_pop(L, n);
}

static void set_own(lua_State *L, struct panel *p, int idx) {
  idx = lua_absindex(L, idx);
  uint32_t keys[128];
  int n = 0;
  lua_Integer m = (lua_Integer)lua_rawlen(L, idx);
  for (lua_Integer i = 1; i <= m && n < 128; i++) {
    lua_rawgeti(L, idx, i);
    uint32_t seq[KEYSEQ_MAX];
    const char *spec = lua_tostring(L, -1);
    if (spec && key_parse(spec, seq) == 1) keys[n++] = seq[0];
    lua_pop(L, 1);
  }
  panel_set_own(p, n, keys);
}

static void set_columns(lua_State *L, struct panel *p, int idx) {
  idx = lua_absindex(L, idx);
  const char *titles[32];
  int widths[32], n = 0;
  lua_Integer m = (lua_Integer)lua_rawlen(L, idx);
  int base = lua_gettop(L);
  for (lua_Integer i = 1; i <= m && n < 32; i++) {
    lua_rawgeti(L, idx, i);
    widths[n] = 0;
    if (lua_istable(L, -1)) {
      lua_rawgeti(L, -1, 1);
      titles[n] = lua_tostring(L, -1);
      lua_rawgeti(L, -2, 2);
      widths[n] = (int)lua_tointeger(L, -1);
      lua_pop(L, 1);
    } else {
      titles[n] = lua_tostring(L, -1);
    }
    if (!titles[n]) titles[n] = "";
    n++;
  }
  panel_set_columns(p, n, titles, widths);
  lua_settop(L, base);
}

/* interface thread: the options, the panel's number */
static int l_panel_ui(lua_State *L) {
  struct tui *t = lapi_app(L)->tui;
  long long id = luaL_checkinteger(L, 2);
  if (!t || !t->nc) {
    on_event(NULL, NULL, 0, NULL, (void *)(intptr_t)id); /* closed at once */
    return luaL_error(L, "panels need the interface, which is not running");
  }
  luaL_checktype(L, 1, LUA_TTABLE);
  int place = -1;
  lua_getfield(L, 1, "screen");
  if (lua_isstring(L, -1) && (place = ctx_named(lua_tostring(L, -1))) < 0) {
    on_event(NULL, NULL, 0, NULL, (void *)(intptr_t)id); /* closed at once */
    return luaL_error(L, "no screen is called %s (scrnman.create makes one)", lua_tostring(L, -1));
  }
  lua_pop(L, 1);
  /* where it goes: as the opener says, else as its screen does, else along the
   * bottom */
  char side = 'b', screen_side = 0;
  float size, screen_size = 0;
  ctx_placement(place, &screen_side, &screen_size);
  lua_getfield(L, 1, "view");
  const char *view = lua_tostring(L, -1);
  if (view && !ctx_view(place, view, &screen_side, &screen_size)) {
    on_event(NULL, NULL, 0, NULL, (void *)(intptr_t)id); /* closed at once */
    return luaL_error(L, "the screen has no view called %s (scrnman.create's views)", view);
  }
  int is_view = view != NULL;
  lua_pop(L, 1);
  lua_getfield(L, 1, "side");
  if (lua_isstring(L, -1)) {
    const char *s = lua_tostring(L, -1);
    side = s[0] == 'l' ? 'l' : s[0] == 'm' ? 'm' : 'b';
  } else if (screen_side) {
    side = screen_side;
  }
  lua_getfield(L, 1, side == 'l' || side == 't' ? "width" : "height");
  if (lua_isnumber(L, -1))
    size = (float)lua_tonumber(L, -1);
  else if (screen_size > 0 && side == screen_side)
    size = screen_size;
  else
    size = side == 'l' ? 0.28f : side == 'f' ? 0.6f : side == 'o' ? 1.0f : side == 't' ? 0.5f : 0.45f;
  lua_pop(L, 2);

  lua_getfield(L, 1, "focus");
  int keep_focus = lua_isboolean(L, -1) && !lua_toboolean(L, -1);
  lua_getfield(L, 1, "screen_tab");
  int screen_tab = lua_toboolean(L, -1) || (ctx_is_tab(place) && !is_view);
  lua_pop(L, 2);
  int previous_workspace = t->workspace;
  lua_getfield(L, 1, "workspace");
  if (!lua_isnil(L, -1)) {
    int id = wm_workspace_id(luaL_checkstring(L, -1));
    if (id < 0)
      return luaL_error(L, "unknown workspace");
    if (keep_focus)
      wm_workspace_quiet(t, id);
    else
      wm_workspace(t, id);
  } else if (screen_tab && place >= 0) {
    int id = 3;
    if (place != ctx_named("config")) {
      id = 4;
      const char *name, *title;
      for (int i = 0, c; (c = ctx_tab(i, &name, &title)) >= 0; i++) {
        if (!strcmp(name, "config"))
          continue;
        if (c == place)
          break;
        id++;
      }
    }
    if (keep_focus)
      wm_workspace_quiet(t, id);
    else
      wm_workspace(t, id);
  }
  lua_pop(L, 1);
  struct node *was = t->focus;
  struct panel *p = panel_open(t, size, side);
  struct ui_panel *u = xcalloc(1, sizeof *u);
  u->p = p;
  put(&ui_side, id, u);
  if (keep_focus && was) t->focus = was;
  panel_on_event(p, on_event, (void *)(intptr_t)id);
  if (screen_tab) panel_set_screen_tab(p);
  if (is_view)
    panel_set_view_of(p, place);
  else if (place >= 0)
    panel_set_place(p, place);

  lua_getfield(L, 1, "title");
  if (lua_isstring(L, -1)) panel_set_title(p, lua_tostring(L, -1));
  lua_getfield(L, 1, "help");
  if (lua_isstring(L, -1)) panel_set_help(p, lua_tostring(L, -1));
  lua_getfield(L, 1, "follow");
  panel_set_follow(p, lua_toboolean(L, -1));
  lua_getfield(L, 1, "moves");
  panel_set_moves(p, lua_toboolean(L, -1));
  lua_getfield(L, 1, "dialog");
  panel_set_dialog(p, lua_toboolean(L, -1));
  lua_getfield(L, 1, "reloads");
  panel_set_reloads(p, lua_toboolean(L, -1));
  lua_pop(L, 2);
  lua_getfield(L, 1, "pass");
  if (lua_isstring(L, -1)) panel_set_pass(p, lua_tostring(L, -1));
  lua_getfield(L, 1, "keys");
  if (lua_istable(L, -1)) set_own(L, p, -1);
  lua_pop(L, 6);
  lua_getfield(L, 1, "columns");
  if (lua_istable(L, -1)) set_columns(L, p, -1);
  lua_pop(L, 1);
  lua_getfield(L, 1, "tab");
  int tab = (int)luaL_optinteger(L, -1, 1) - 1;
  lua_getfield(L, 1, "tabs");
  if (lua_istable(L, -1)) set_tabs(L, p, -1, tab);
  lua_pop(L, 2);
  lua_getfield(L, 1, "form");
  if (lua_toboolean(L, -1)) panel_set_form(p, FORM_DIRECT);
  lua_pop(L, 1);
  lua_getfield(L, 1, "rows");
  if (lua_istable(L, -1)) set_rows(L, p, -1);
  lua_pop(L, 1);
  lua_getfield(L, 1, "preview");
  if (lua_isinteger(L, -1))
    panel_set_preview(p, 1, lua_tointeger(L, -1), NULL);
  else if (lua_type(L, -1) == LUA_TSTRING)
    panel_set_preview(p, 1, 0, lua_tostring(L, -1));
  lua_pop(L, 1);
  panel_set_cursor(p, 0);
  if (keep_focus)
    wm_workspace_quiet(t, previous_workspace);
  return 0;
}

/* Lua thread: the Lua object, at once; the panel follows on the
 * interface thread. */
static int l_panel(lua_State *L) {
  luaL_checktype(L, 1, LUA_TTABLE);
  lua_settop(L, 1);
  struct lpanel **ud = lua_newuserdatauv(L, sizeof *ud, 0);
  *ud = NULL;
  luaL_setmetatable(L, MT);
  struct lpanel *lp = *ud = xcalloc(1, sizeof *lp);
  lp->app = lapi_app(L);
  lp->id = ++next_id;
  put(&lua_side, lp->id, lp);
  lua_State *T = lua_newthread(L); /* a stack whose arguments are the options and the number */
  lua_pushvalue(L, 1);
  lua_xmove(L, T, 1);
  lua_pushinteger(T, lp->id);
  ui_send(T, l_panel_ui, "panel");
  lua_settop(L, 2);
  return 1;
}

/* The methods that touch the panel run on the interface thread. */
#define SEND(name)                                                                                                     \
  static int name(lua_State *L) { return to_ui(L, name##_ui, #name + 2, 0); }
#define ASK(name)                                                                                                      \
  static int name(lua_State *L) { return to_ui(L, name##_ui, #name + 2, 1); }

static int m_rows_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  luaL_checktype(L, 2, LUA_TTABLE);
  if (p) {
    struct panel_position position = panel_position(p);
    set_rows(L, p, 2);
    panel_restore(p, &position);
  }
  return 0;
}
SEND(m_rows)

/* Check all edit ranges against the original list before changing any row. */
static void check_ranges(lua_State *L, struct panel *p, int idx) {
  idx = lua_absindex(L, idx);
  if (panel_form(p)) luaL_error(L, "row ranges require a list panel");
  lua_Integer end = (lua_Integer)panel_row_count(p) + 1;
  for (lua_Integer i = lua_rawlen(L, idx); i > 0; i--) {
    lua_geti(L, idx, i);
    luaL_checktype(L, -1, LUA_TTABLE);
    lua_getfield(L, -1, "first");
    lua_getfield(L, -2, "remove");
    lua_Integer first = luaL_checkinteger(L, -2), remove = luaL_checkinteger(L, -1);
    if (first < 1 || first > end || remove < 0 || remove > end - first)
      luaL_error(L, "invalid panel row range");
    end = first;
    lua_pop(L, 2);
    lua_getfield(L, -1, "rows");
    luaL_checktype(L, -1, LUA_TTABLE);
    for (lua_Integer j = 1; j <= (lua_Integer)lua_rawlen(L, -1); j++) {
      lua_geti(L, -1, j);
      if (lua_istable(L, -1)) {
        lua_getfield(L, -1, "key");
        size_t len;
        if (!lua_isnil(L, -1)) {
          const char *key = luaL_checklstring(L, -1, &len);
          if (strlen(key) != len) luaL_error(L, "a panel row key cannot contain a zero byte");
        }
        lua_pop(L, 1);
        lua_getfield(L, -1, "revision");
        luaL_optinteger(L, -1, 0);
        lua_pop(L, 1);
      }
      lua_pop(L, 1);
    }
    lua_pop(L, 2);
  }
}

/* A whole list update, preserving the UI's selection at delivery time. */
static int m_update_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  luaL_checktype(L, 2, LUA_TTABLE);
  if (!p) return 0;
  struct ui_panel *u = find(&ui_side, lua_tointeger(L, 1));
  lua_getfield(L, 2, "detail");
  if (lua_isinteger(L, -1)) u->detail = lua_tointeger(L, -1);
  lua_pop(L, 1);
  lua_getfield(L, 2, "rows");
  lua_getfield(L, 2, "ranges");
  if (lua_istable(L, -2) || lua_istable(L, -1)) {
    if (!lua_istable(L, -2)) check_ranges(L, p, -1);
    struct panel_position position = panel_position(p);
    if (lua_istable(L, -2)) set_rows(L, p, -2);
    else {
      /* Positions refer to the previous publication. Apply edits from the
       * end so earlier offsets stay valid throughout the update. */
      for (lua_Integer i = lua_rawlen(L, -1); i > 0; i--) {
        lua_geti(L, -1, i);
        lua_getfield(L, -1, "first");
        lua_getfield(L, -2, "remove");
        lua_Integer first = luaL_checkinteger(L, -2), remove = luaL_checkinteger(L, -1);
        lua_pop(L, 2);
        lua_getfield(L, -1, "rows");
        luaL_checktype(L, -1, LUA_TTABLE);
        int old = panel_row_count(p);
        read_rows(L, p, -1, 1);
        panel_splice_appended(p, (int)(first - 1), (int)remove, old);
        lua_pop(L, 2);
      }
    }
    panel_restore(p, &position);
    lua_getfield(L, 2, "cursor");
    const char *wanted = lua_isnil(L, -1) ? NULL : luaL_checkstring(L, -1);
    if (wanted) {
      for (lua_Integer i = 1; i <= panel_row_count(p); i++) {
        const char *key = panel_row_key(p, (int)i - 1, NULL);
        if (key && !strcmp(key, wanted)) { panel_set_cursor(p, (int)i - 1); break; }
      }
    }
    lua_pop(L, 1);
  }
  lua_pop(L, 2);
  lua_getfield(L, 2, "title");
  if (lua_isstring(L, -1)) panel_set_title(p, lua_tostring(L, -1));
  lua_pop(L, 1);
  lua_getfield(L, 2, "status");
  if (lua_istable(L, -1)) {
    lua_geti(L, -1, 1);
    lua_geti(L, -2, 2);
    panel_set_status(p, luaL_optstring(L, -2, ""), luaL_optstring(L, -1, ""));
    lua_pop(L, 2);
  }
  lua_pop(L, 1);
  on_event(p, "<Update>", panel_cursor(p), NULL, (void *)(intptr_t)lua_tointeger(L, 1));
  return 0;
}

static int m_update(lua_State *L) {
  luaL_checktype(L, 2, LUA_TTABLE);
  /* Copy the options so converting a panel handle doesn't mutate the caller. */
  lua_newtable(L);
  lua_pushnil(L);
  while (lua_next(L, 2)) {
    lua_pushvalue(L, -2);
    lua_pushvalue(L, -2);
    lua_rawset(L, -5);
    lua_pop(L, 1);
  }
  lua_getfield(L, 2, "detail");
  if (!lua_isnil(L, -1)) {
    struct lpanel **ud = luaL_checkudata(L, -1, MT);
    if (!*ud) return luaL_error(L, "the detail panel is gone");
    lua_pushinteger(L, (*ud)->id);
    lua_setfield(L, -3, "detail");
  }
  lua_pop(L, 1);
  lua_replace(L, 2);
  lua_settop(L, 2);
  return to_ui(L, m_update_ui, "panel update", 0);
}

/* Evidence is applied only if its item is still selected on the UI loop. */
static int m_detail_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  if (!p) return 0;
  struct ui_panel *u = find(&ui_side, lua_tointeger(L, 1));
  struct ui_panel *detail = find(&ui_side, u->detail);
  long long revision;
  const char *key = panel_row_key(p, panel_cursor(p), &revision);
  if (detail && panel_is_open(detail->p) && key && !strcmp(key, luaL_checkstring(L, 2)) &&
      revision == luaL_checkinteger(L, 3)) {
    set_rows(L, detail->p, 4);
  }
  return 0;
}
SEND(m_detail)

static int m_title_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  if (p) panel_set_title(p, luaL_checkstring(L, 2));
  return 0;
}
SEND(m_title)

static int m_help_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  if (p) panel_set_help(p, luaL_checkstring(L, 2));
  return 0;
}
SEND(m_help)

static int m_columns_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  luaL_checktype(L, 2, LUA_TTABLE);
  if (p) set_columns(L, p, 2);
  return 0;
}
SEND(m_columns)

static int m_status_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  if (p)
    panel_set_status(p, luaL_optstring(L, 2, ""), luaL_optstring(L, 3, ""));
  return 0;
}
SEND(m_status)

static int m_cursor_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  if (!p) return 0;
  if (!lua_isnoneornil(L, 2)) panel_set_cursor(p, (int)luaL_checkinteger(L, 2) - 1);
  int cur = panel_cursor(p);
  if (cur < 0)
    lua_pushnil(L);
  else
    lua_pushinteger(L, cur + 1);
  return 1;
}
ASK(m_cursor)

static int m_hide_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  if (p) panel_hide(p);
  return 0;
}
SEND(m_hide)

static int m_preview_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  if (p) {
    if (lua_isinteger(L, 2))
      panel_set_preview(p, 1, lua_tointeger(L, 2), NULL);
    else if (lua_type(L, 2) == LUA_TSTRING)
      panel_set_preview(p, 1, 0, lua_tostring(L, 2));
    else
      panel_set_preview(p, 0, 0, NULL);
  }
  return 0;
}
SEND(m_preview)

static int m_show_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  if (p) panel_show(p);
  return 0;
}
SEND(m_show)

static int m_focus_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  if (p) panel_focus(p);
  return 0;
}
SEND(m_focus)

static int m_height_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  if (p) panel_set_size(p, (float)luaL_checknumber(L, 2));
  return 0;
}
SEND(m_height)

static int m_keys_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  luaL_checktype(L, 2, LUA_TTABLE);
  if (p) set_own(L, p, 2);
  return 0;
}
SEND(m_keys)

static int m_tabs_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  luaL_checktype(L, 2, LUA_TTABLE);
  if (p) set_tabs(L, p, 2, (int)luaL_optinteger(L, 3, 1) - 1);
  return 0;
}
SEND(m_tabs)

/* Lua thread: a key from another task, as if the panel had sent it */
static int m_send(lua_State *L) {
  struct lpanel *lp = check(L);
  const char *key = luaL_checkstring(L, 2);
  int row = (int)luaL_optinteger(L, 3, 1) - 1;
  if (lp->closed) return 0;
  struct pevent *e = xcalloc(1, sizeof *e);
  e->id = lp->id;
  e->row = row;
  e->has_key = 1;
  snprintf(e->key, sizeof e->key, "%s", key);
  deliver(lp->app, e);
  return 0;
}

/* interface thread: the panel's number; closing reports back through
 * on_event */
static int close_ui(lua_State *L) {
  struct panel *p = panel_of(L);
  if (p) panel_close(p);
  return 0;
}

static void wait_cancelled(void *ud) {
  struct lpanel *lp = ud;
  lua_State *T = lua_newthread(lp->app->L); /* a stack whose only argument is the number */
  lua_pushinteger(T, lp->id);
  ui_send(T, close_ui, "panel close");
  lua_pop(lp->app->L, 1);
}

static int m_wait(lua_State *L) {
  struct lpanel *lp = check(L);
  if (lp->head) {
    struct pevent *e = lp->head;
    lp->head = e->next;
    if (!lp->head) lp->tail = NULL;
    int n = event_push(L, e);
    event_free(e);
    return n;
  }
  if (lp->closed) {
    lua_pushnil(L);
    return 1;
  }
  /* a panel's keys go to one task (design 33): a second would take the
   * first one's place, and the first would wait for ever */
  if (lp->waiter) return luaL_error(L, "another task is waiting on this panel; its keys go to that task");
  lp->waiter = sched_begin_wait(L, "panel input");
  sched_on_cancel(lp->waiter, wait_cancelled, lp);
  return lua_yield(L, 0);
}

/* interface thread: the panel's number */
static int release_ui(lua_State *L) {
  long long id = luaL_checkinteger(L, 1);
  struct ui_panel *u = find(&ui_side, id);
  if (!u) return 0;
  struct panel *p = u->p;
  drop(&ui_side, id);
  if (panel_is_open(p)) panel_close(p); /* a waiter is woken with nil */
  panel_on_event(p, NULL, NULL);        /* no key is sent after this */
  panel_unref(p);
  free(u->selected);
  free(u);
  return 0;
}

static void release(lua_State *L, struct lpanel *lp) {
  if (lp->closed == 2) return;
  lp->closed = 2; /* released */
  lua_State *T = lua_newthread(L);
  lua_pushinteger(T, lp->id);
  ui_send(T, release_ui, "panel close");
  lua_pop(L, 1);
}

static int m_close(lua_State *L) {
  struct lpanel **ud = luaL_checkudata(L, 1, MT);
  if (*ud) release(L, *ud);
  return 0;
}

static int m_gc(lua_State *L) {
  struct lpanel **ud = luaL_checkudata(L, 1, MT);
  struct lpanel *lp = *ud;
  if (!lp) return 0;
  *ud = NULL;
  release(L, lp);
  drop(&lua_side, lp->id); /* a key still on its way finds no panel, and is dropped */
  while (lp->head) {
    struct pevent *e = lp->head;
    lp->head = e->next;
    event_free(e);
  }
  free(lp);
  return 0;
}

static int m_is_open(lua_State *L) {
  struct lpanel *lp = check(L);
  lua_pushboolean(L, !lp->closed);
  return 1;
}

void l_panel_open(lua_State *L) {
  static const luaL_Reg methods[] = {
      {"status", m_status}, {"rows", m_rows},   {"title", m_title},     {"help", m_help},       {"columns", m_columns},
      {"cursor", m_cursor}, {"wait", m_wait},   {"close", m_close},     {"is_open", m_is_open}, {"hide", m_hide},
      {"show", m_show},     {"focus", m_focus}, {"preview", m_preview}, {"height", m_height},   {"keys", m_keys},
      {"tabs", m_tabs},     {"send", m_send},   {"update", m_update},   {"detail", m_detail},   {"__gc", m_gc},
      {"__close", m_close}, {NULL, NULL},
  };
  luaL_newmetatable(L, MT);
  lua_pushvalue(L, -1);
  lua_setfield(L, -2, "__index");
  luaL_setfuncs(L, methods, 0);
  lua_pop(L, 1);
  lua_pushcfunction(L, l_panel);
  lua_setfield(L, -2, "panel");
}
