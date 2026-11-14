/* The interface, from Lua: the uiman global.
 *
 *   uiman.notify(msg [, "error"])     message line (stderr when headless)
 *   print(...)                        same, joined with tabs; never stdout
 *                                     while the interface is up
 *   uiman.exec(line)                  run a command line
 *   uiman.mark(id [, on])             mark, unmark, or toggle (on omitted)
 *   uiman.filter([expr])              get, or set, the list filter
 *   uiman.pick(items [, {title=}])    fuzzy-pick one; returns item, index
 *                                     or nil if cancelled (waits)
 *   uiman.input([{prompt=, default=, suggestions=, separator=, on_change=}])
 *                                     a line of text, or nil (waits).
 *                                     suggestions: strings or {text=, detail=},
 *                                     best first; Tab takes the highlighted one.
 *                                     separator (" & "): the value is a list and
 *                                     completion applies to its last item.
 *                                     on_change(text) runs after each keystroke.
 *   uiman.progress(text | nil)        a note in the status line while a
 *                                     script works
 *   uiman.status(name, text [, style])  a badge in the status line, beside
 *                                     the mode, under a name of your own:
 *                                     set again to change it, with nil to
 *                                     take it away. style: accent (default)
 *                                     ok warn error dim
 *   uiman.jump(id)                    waits: move the list cursor to a book;
 *                                     false if it is not in the list
 *   uiman.clipboard(text)             copy to the clipboard: through tmux when
 *                                     inside it, else OSC 52 (works over ssh)
 *   uiman.clipboard()                 what was copied last (tmux's newest
 *                                     buffer inside tmux), or nil
 *   uiman.log(text [, level])         write to the log the console (`) shows:
 *                                     "info", "warn", "error", or "debug"
 *                                     (kept only by a debug build)
 *   uiman.edit_file(path), uiman.in_terminal(argv),
 *   uiman.key(command [, mode]), uiman.maps()   (below)
 *
 * This file also holds the ':' commands that exist because of Lua:
 * run, lua, messages, tasks, cancel. */
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include <lua.h>
#include <lauxlib.h>

#include "app.h"
#include "config.h"
#include "core/log.h"
#include "core/util.h"
#include "lua/bridge.h"
#include "lua/lapi.h"
#include "lua/sched.h"
#include "core/queue.h"
#include "tui/tui.h"

/* ---- reporting ---- */

/* On the interface thread: the message line and the log, or stderr. */
static void report_show(struct app *app, int level, const char *msg) {
  struct tui *t = app->tui;
  log_text(level ? LOG_ERROR : LOG_INFO, msg); /* without the interface, errors print from there */
  if (!t || !t->nc) {
    if (!level) fprintf(stderr, "%s\n", msg);
    return;
  }
  const char *nl = strchr(msg, '\n');
  if (nl) {
    char *first = xasprintf("%.*s   (` shows the rest)", (int)(nl - msg), msg);
    tui_show_msg(t, level, first);
    free(first);
  } else {
    tui_show_msg(t, level, msg);
  }
}

struct report {
  int level;
  char *msg;
};

static void report_ui(struct app *app, void *arg) {
  struct report *r = arg;
  report_show(app, r->level, r->msg);
  free(r->msg);
  free(r);
}

/* From either thread: a message, shown in the order sent. */
void lapi_report(struct app *app, int level, const char *msg) {
  struct report *r = xcalloc(1, sizeof *r);
  r->level = level;
  r->msg = xstrdup(msg ? msg : "");
  queue_post(LOOP_UI, report_ui, r);
}

/* The task list as last sent (lua/sched.h), the interface thread's: :tasks
 * shows it at once, since a task that runs reads no message. */
static struct sched_task_info *tasks_seen;
static int ntasks_seen, tasks_capacity;
static struct sched_task_info tasks_recent[SCHED_HISTORY];
static int ntasks_recent, tasks_recent_next;

static void tasks_arrived(struct app *app, void *arg) {
  struct sched_task_info *info = arg;
  if (!info->id) {
    free(tasks_seen);
    tasks_seen = NULL;
    ntasks_seen = tasks_capacity = ntasks_recent = tasks_recent_next = 0;
  } else {
    int i = 0;
    while (i < ntasks_seen && tasks_seen[i].id != info->id)
      i++;
    if (info->finished_ms) {
      if (i < ntasks_seen) tasks_seen[i] = tasks_seen[--ntasks_seen];
      tasks_recent[tasks_recent_next] = *info;
      tasks_recent_next = (tasks_recent_next + 1) % SCHED_HISTORY;
      if (ntasks_recent < SCHED_HISTORY) ntasks_recent++;
    } else {
      if (i == ntasks_seen) {
        if (ntasks_seen == tasks_capacity) {
          tasks_capacity = tasks_capacity ? tasks_capacity * 2 : 32;
          tasks_seen = xrealloc(tasks_seen, (size_t)tasks_capacity * sizeof *tasks_seen);
        }
        ntasks_seen++;
      }
      tasks_seen[i] = *info;
    }
  }
  free(info);
  if (app->tui) tui_dirty(app->tui);
}

void lapi_tasks_changed(struct app *app, struct sched_task_info *info) {
  queue_post(LOOP_UI, tasks_arrived, info);
}

/* Most of what follows touches the interface, so it runs there (design
 * 34): a call that answers nothing is sent as a message, a call that
 * answers yields the task until the answer comes (lua/uicall.c). Each
 * uiman.x is a one-line wrapper around its x_ui. */
#define SEND(name, word) \
  static int name(lua_State *L) { return ui_send(L, name##_ui, word); }
#define ASK(name, word) \
  static int name(lua_State *L) { return ui_ask(L, name##_ui, word); }

static int l_notify_ui(lua_State *L) {
  const char *msg = luaL_tolstring(L, 1, NULL);
  const char *level = luaL_optstring(L, 2, "info");
  lapi_report(lapi_app(L), !strcmp(level, "error"), msg);
  return 0;
}
SEND(l_notify, "notify")

static int l_print_ui(lua_State *L) {
  struct app *app = lapi_app(L);
  int n = lua_gettop(L);
  luaL_Buffer b;
  luaL_buffinit(L, &b);
  for (int i = 1; i <= n; i++) {
    size_t len;
    const char *s = luaL_tolstring(L, i, &len); /* pushes the string */
    if (i > 1) luaL_addchar(&b, '\t');
    luaL_addvalue(&b); /* pops it */
    (void)s;
    (void)len;
  }
  luaL_pushresult(&b);
  const char *out = lua_tostring(L, -1);
  if (app->tui && app->tui->nc) lapi_report(app, 0, out);
  else puts(out);
  return 0;
}
SEND(l_print, "print")

static struct tui *need_tui(lua_State *L) {
  struct tui *t = lapi_app(L)->tui;
  if (!t || !t->nc) luaL_error(L, "this needs the interface, which is not running");
  return t;
}

/* ---- commands and keys ---- */

/* (name, the function's reference, help [, complete]): complete is a list
 * of words, the name of a kind, or a function's reference */
static int l_command_ui(lua_State *L) {
  const char *name = luaL_checkstring(L, 1);
  /* the function, as its reference in the main lua_State (lua/uicall.c) */
  int ref = (int)luaL_checkinteger(L, 2);
  const char *help = luaL_optstring(L, 3, "(defined in Lua)");
  struct completion comp = {0};
  if (lua_isinteger(L, 4)) {
    comp.kind = COMPLETE_LUA;
    comp.ref = (int)lua_tointeger(L, 4);
  } else if (lua_isstring(L, 4)) {
    const char *k = lua_tostring(L, 4);
    comp.kind = !strcmp(k, "filter") ? COMPLETE_FILTER : !strcmp(k, "setting") ? COMPLETE_SETTING
                : !strcmp(k, "help") ? COMPLETE_HELP : COMPLETE_COMMAND;
  } else if (lua_istable(L, 4)) {
    sbuf w = SBUF_INIT;
    for (lua_Integer i = 1; i <= (lua_Integer)lua_rawlen(L, 4); i++) {
      lua_rawgeti(L, 4, i);
      if (lua_isstring(L, -1)) sb_printf(&w, "%s%s", w.len ? "\n" : "", lua_tostring(L, -1));
      lua_pop(L, 1);
    }
    comp.kind = COMPLETE_WORDS;
    comp.words = sb_take(&w);
  }
  command_register_lua(name, ref, help, &comp);
  return 0;
}

/* keymap.set on the UI thread: (modes, keys, target [, about])
 * target: a command line, or a function (which runs as a task).
 * about: what the help overlay (?) is to say the key does; without it the
 * overlay shows the command line, or for a function "a Lua function".
 * false keeps the key out of the overlay. */
static int l_map_ui(lua_State *L) {
  const char *modes = luaL_checkstring(L, 1);
  const char *keys = luaL_checkstring(L, 2);
  unsigned mask = 0;
  for (const char *m = modes; *m; m++) {
    if (*m == 'n') mask |= MODE_NORMAL;
    else if (*m == 'v') mask |= MODE_VISUAL;
    else if (*m == 'l') mask |= MODE_LIST;
    else if (*m == 'p') mask |= MODE_PREVIEW;
    else return luaL_argerror(L, 1, "modes are \"n\" (normal), \"v\" (selecting) or \"nv\"");
  }
  int hidden = lua_isboolean(L, 4) && !lua_toboolean(L, 4);
  const char *about = lua_type(L, 4) == LUA_TSTRING ? lua_tostring(L, 4) : NULL;
  int failed;
  if (lua_isinteger(L, 3)) /* a function, as its reference in the main lua_State */
    failed = keymap_bind_fn(&tui_keymap, mask, keys, (int)lua_tointeger(L, 3), about ? about : "a Lua function", hidden);
  else failed = keymap_bind_as(&tui_keymap, mask, keys, luaL_checkstring(L, 3), about, hidden);
  if (failed) {
    if (lua_isinteger(L, 3)) lapi_unref((int)lua_tointeger(L, 3)); /* nothing holds it */
    return luaL_error(L, "cannot parse the key sequence '%s'", keys);
  }
  return 0;
}

/* uiman.key(command [, mode]): the keys bound to that command line, as
 * they are typed ("gr", "<C-w>v"), or nil when nothing is. For messages
 * that name a key, so they name the one in force. */
static int l_key_ui(lua_State *L) {
  const char *command = luaL_checkstring(L, 1);
  const char *mode = luaL_optstring(L, 2, "n");
  sbuf out = SBUF_INIT;
  if (keymap_key_of(&tui_keymap, *mode == 'v' ? MODE_VISUAL : MODE_NORMAL, command, &out)) lua_pushstring(L, out.s);
  else lua_pushnil(L);
  sb_free(&out);
  return 1;
}
ASK(l_key, "key")

/* uiman.maps(): every global binding, { {modes = "nv", keys = "gg", command = "move top"}, ... };
 * a key bound to a function has the function as callback, and no command */
static int l_maps_ui(lua_State *L) {
  lua_newtable(L);
  int n = 0;
  for (int i = 0; i < tui_keymap.n; i++) {
    const struct binding *b = &tui_keymap.b[i];
    if (!(b->modes & (MODE_NORMAL | MODE_VISUAL | MODE_LIST | MODE_PREVIEW))) continue; /* replaced by a later binding */
    sbuf k = SBUF_INIT;
    key_format(&k, b->keys, b->nkeys);
    lua_createtable(L, 0, 3);
    lua_pushstring(L, b->modes & MODE_LIST ? "list" : b->modes & MODE_PREVIEW ? "preview"
                      : b->modes & MODE_NORMAL ? (b->modes & MODE_VISUAL ? "nv" : "n") : "v");
    lua_setfield(L, -2, "modes");
    lua_pushstring(L, k.s);
    lua_setfield(L, -2, "keys");
    lua_pushstring(L, b->command);
    lua_setfield(L, -2, "command");
    if (b->lua_ref) {
      ui_push_ref(L, b->lua_ref);
      lua_setfield(L, -2, "callback");
    }
    if (b->about) {
      lua_pushstring(L, b->about);
      lua_setfield(L, -2, "about");
    }
    lua_pushboolean(L, b->hidden);
    lua_setfield(L, -2, "hidden");
    lua_rawseti(L, -2, ++n);
    sb_free(&k);
  }
  return 1;
}
ASK(l_maps, "maps")

/* cmdman.ls(): every command there is, lulibre's and those made in Lua,
 * { {name = "group", help = "..."}, ... }; cmdman.get(name): one, or nil */
static void push_command(lua_State *L, const char *name, const char *help) {
  lua_createtable(L, 0, 2);
  lua_pushstring(L, name);
  lua_setfield(L, -2, "name");
  lua_pushstring(L, help);
  lua_setfield(L, -2, "help");
}

static int add_command(const char *name, const char *help, void *ud) {
  lua_State *L = ud;
  push_command(L, name, help);
  lua_rawseti(L, -2, (lua_Integer)lua_rawlen(L, -2) + 1);
  return 0;
}

static int l_cmd_ls_ui(lua_State *L) {
  lua_newtable(L);
  command_each(add_command, L);
  return 1;
}
ASK(l_cmd_ls, "cmdman.ls")

static int find_command(const char *name, const char *help, void *ud) {
  lua_State *L = ud;
  if (strcmp(name, lua_tostring(L, 1))) return 0;
  push_command(L, name, help);
  return 1;
}

static int l_cmd_get_ui(lua_State *L) {
  luaL_checkstring(L, 1);
  lua_settop(L, 1);
  command_each(find_command, L);
  if (lua_gettop(L) == 1) lua_pushnil(L);
  return 1;
}
ASK(l_cmd_get, "cmdman.get")

/* keymap.set(place, key, action [, desc, hidden]): a key of a place that
 * has keys of its own ("panel", "line", "picker", "pager", "console",
 * "select", or a screen's) bound to one of its actions; "" unbinds. desc
 * and hidden change what ? says of the action. */
static int l_place_map_ui(lua_State *L) {
  const char *place = luaL_checkstring(L, 1);
  if (ctx_named(place) < 0) return luaL_error(L, "no place is called %s", place);
  char *err = NULL;
  int hidden = lua_isboolean(L, 5) ? lua_toboolean(L, 5) : -1;
  if (ctx_bind(place, luaL_checkstring(L, 2), luaL_optstring(L, 3, ""), luaL_optstring(L, 4, NULL), hidden, &err)) {
    lua_pushstring(L, err);
    free(err);
    return lua_error(L);
  }
  lua_pushboolean(L, 1);
  return 1;
}


static int l_exec_ui(lua_State *L) {
  tui_exec(need_tui(L), luaL_checkstring(L, 1));
  return 0;
}
SEND(l_exec, "exec")

/* uiman.pager(title, text [, {markdown = true}]): Markdown is laid out,
 * and its links lead into the guides */
static int l_pager_ui(lua_State *L) {
  struct tui *t = need_tui(L);
  size_t n;
  const char *title = lua_tostring(L, 1), *text = lua_tolstring(L, 2, &n);
  if (!lua_toboolean(L, 3)) {
    tui_pager(t, title, text);
    return 0;
  }
  struct rich r;
  md_render(text, n, 0, &r);
  tui_pager_rich(t, title, &r, -1, NULL);
  return 0;
}

static int l_pager(lua_State *L) {
  luaL_checkstring(L, 1);
  luaL_checkstring(L, 2);
  if (!lua_isnoneornil(L, 3)) luaL_checktype(L, 3, LUA_TTABLE);
  int md = 0;
  if (lua_istable(L, 3)) {
    lua_getfield(L, 3, "markdown");
    md = lua_toboolean(L, -1);
  }
  lua_settop(L, 2);
  lua_pushboolean(L, md); /* title, text, markdown */
  return ui_send(L, l_pager_ui, "pager");
}

/* ---- the list ---- */


static int l_mark_ui(lua_State *L) {
  struct tui *t = need_tui(L);
  lua_Integer id = luaL_checkinteger(L, 1);
  rows_mark(t, id, lua_isnoneornil(L, 2) ? -1 : lua_toboolean(L, 2));
  return 0;
}
SEND(l_mark, "mark")

static int l_filter_ui(lua_State *L) {
  struct tui *t = need_tui(L);
  if (lua_isnoneornil(L, 1)) {
    lua_pushstring(L, t->rows.filter ? t->rows.filter : "");
    return 1;
  }
  rows_set_filter(t, luaL_checkstring(L, 1));
  return 0;
}
ASK(l_filter, "filter")

/* ---- pick ----
 * The picker lives on the interface thread and the waiting task on the Lua
 * thread: the picker is built over there, its answer is sent back here. */

/* Which lua_State a reference belongs to: one more at each restart, so a
 * message about a reference into the old state is dropped. */
static atomic_uint generation;

void lapi_new_generation(void) {
  atomic_fetch_add(&generation, 1);
}

/* A pick or an input a task waits on is known to the interface by its id,
 * never by its address: a cancel can reach the interface after the wait
 * has ended and its struct is freed. Ids are given on the Lua thread and
 * never reused, across :restart-scripts too. */
static unsigned next_wait;

struct pwait {
  struct app *app;
  struct task *task;
  unsigned id;
  int items_ref;
  unsigned gen; /* the lua_State items_ref is in */
};

struct pdone {
  struct pwait *w;
  sqlite3_int64 index;
};

static void pick_done(struct app *app, void *arg) { /* Lua thread */
  struct pdone *d = arg;
  struct pwait *w = d->w;
  lua_State *L = sched_end_wait(w->task);
  if (L) {
    if (d->index > 0) {
      lua_rawgeti(L, LUA_REGISTRYINDEX, w->items_ref);
      lua_rawgeti(L, -1, d->index);
      lua_remove(L, -2);
      lua_pushinteger(L, d->index);
      sched_wake(w->task, 2);
    } else {
      lua_pushnil(L);
      sched_wake(w->task, 1);
    }
  }
  if (app->L && w->gen == atomic_load(&generation)) luaL_unref(app->L, LUA_REGISTRYINDEX, w->items_ref);
  free(w);
  free(d);
}

static void pick_finish(struct pwait *w, sqlite3_int64 index) {
  struct pdone *d = xcalloc(1, sizeof *d);
  d->w = w;
  d->index = index;
  queue_post(LOOP_LUA, pick_done, d);
}

static void pick_accept(struct tui *t, sqlite3_int64 id, const char *text, void *ud) {
  pick_finish(ud, id);
}

static void pick_cancel(struct tui *t, void *ud) {
  pick_finish(ud, 0);
}

static unsigned *wait_id(unsigned id) {
  unsigned *p = xmalloc(sizeof *p);
  *p = id;
  return p;
}

/* the task's picker, if it is still the one open: an open picker's pwait
 * has not been answered, so it is not freed yet */
static void picker_close_ui(struct app *app, void *arg) {
  unsigned *id = arg;
  struct pwait *w = app->tui ? picker_ud_if(app->tui, pick_accept) : NULL;
  if (w && w->id == *id) picker_close(app->tui); /* reports back through pick_cancel */
  free(id);
}

static void pick_task_cancelled(void *ud) { /* Lua thread, the task still waiting */
  queue_post(LOOP_UI, picker_close_ui, wait_id(((struct pwait *)ud)->id));
}

/* items, options, the pwait (an integer) */
static int pick_open_ui(lua_State *L) {
  struct pwait *w = (struct pwait *)(intptr_t)luaL_checkinteger(L, 3);
  struct tui *t = lapi_app(L)->tui;
  if (!t || !t->nc) {
    pick_finish(w, 0);
    return 0;
  }
  const char *title = "pick";
  if (lua_istable(L, 2)) {
    lua_getfield(L, 2, "title");
    if (lua_isstring(L, -1)) title = lua_tostring(L, -1);
  }
  struct picker *p = picker_new(t, title, pick_accept, w);
  picker_on_cancel(p, pick_cancel);
  lua_Integer n = (lua_Integer)lua_rawlen(L, 1);
  for (lua_Integer i = 1; i <= n; i++) {
    lua_rawgeti(L, 1, i);
    const char *text = NULL, *detail = NULL;
    int pushed = 1;
    if (lua_istable(L, -1)) {
      lua_getfield(L, -1, "text");
      if (lua_isnil(L, -1)) {
        lua_pop(L, 1);
        lua_rawgeti(L, -1, 1);
      }
      lua_getfield(L, -2, "detail");
      text = lua_tostring(L, -2);
      detail = lua_tostring(L, -1);
      pushed = 3;
    } else {
      text = luaL_tolstring(L, -1, NULL);
      pushed = 2;
    }
    picker_add(p, i, text ? text : "", detail);
    lua_pop(L, pushed);
  }
  picker_open(t, p);
  return 0;
}

static int l_pick(lua_State *L) {
  luaL_checktype(L, 1, LUA_TTABLE);
  sched_require_task(L);
  if (!lapi_app(L)->tui) return luaL_error(L, "this needs the interface, which is not running");
  struct pwait *w = xcalloc(1, sizeof *w);
  w->id = ++next_wait;
  w->gen = atomic_load(&generation);
  w->app = lapi_app(L);
  lua_settop(L, 2);
  lua_pushvalue(L, 1);
  w->items_ref = luaL_ref(L, LUA_REGISTRYINDEX);
  lua_pushinteger(L, (lua_Integer)(intptr_t)w);
  /* waiting before the picker exists, so its answer cannot come too early */
  w->task = sched_begin_wait(L, "picker input");
  sched_on_cancel(w->task, pick_task_cancelled, w);
  ui_send(L, pick_open_ui, "pick");
  return lua_yield(L, 0);
}

/* ---- input ---- */

struct iwait {
  struct app *app;
  struct task *task;
  unsigned id;
  int change_ref; /* registry ref of on_change, or LUA_NOREF */
  unsigned gen;   /* the lua_State change_ref is in */
};

struct itext {
  struct iwait *w;
  char *text; /* NULL: cancelled */
  int final;
};

static void input_event(struct app *app, void *arg) { /* Lua thread */
  struct itext *e = arg;
  struct iwait *w = e->w;
  if (e->final) {
    lua_State *L = sched_end_wait(w->task);
    if (L) {
      if (e->text) lua_pushstring(L, e->text);
      else lua_pushnil(L);
      sched_wake(w->task, 1);
    }
    if (app->L && w->gen == atomic_load(&generation)) luaL_unref(app->L, LUA_REGISTRYINDEX, w->change_ref);
    free(w);
  } else if (w->change_ref != LUA_NOREF && w->gen == atomic_load(&generation)) {
    /* on_change runs on the main state, between keystrokes: it cannot wait */
    lua_State *L = app->L;
    lua_rawgeti(L, LUA_REGISTRYINDEX, w->change_ref);
    lua_pushstring(L, e->text ? e->text : "");
    if (lua_pcall(L, 1, 0, 0) != LUA_OK) {
      lapi_report(app, 1, lua_tostring(L, -1));
      lua_pop(L, 1);
    }
  }
  free(e->text);
  free(e);
}

static void input_send(struct iwait *w, const char *text, int final) {
  struct itext *e = xcalloc(1, sizeof *e);
  e->w = w;
  e->text = text ? xstrdup(text) : NULL;
  e->final = final;
  queue_post(LOOP_LUA, input_event, e);
}

static void input_answer(struct tui *t, const char *text, void *ud) {
  input_send(ud, text, 1);
}

static void input_changed(struct tui *t, const char *text, void *ud) {
  input_send(ud, text ? text : "", 0);
}

/* the task's question, if it is still the one open (as for pick) */
static void input_cancel_ui(struct app *app, void *arg) {
  unsigned *id = arg;
  struct iwait *w = app->tui ? tui_input_ud_if(app->tui, input_answer) : NULL;
  if (w && w->id == *id) tui_input_cancel(app->tui);
  free(id);
}

static void input_task_cancelled(void *ud) { /* Lua thread, the task still waiting */
  queue_post(LOOP_UI, input_cancel_ui, wait_id(((struct iwait *)ud)->id));
}

/* the options table (or prompt string), the iwait (an integer) */
static int input_open_ui(lua_State *L) {
  struct iwait *w = (struct iwait *)(intptr_t)luaL_checkinteger(L, 2);
  struct tui *t = lapi_app(L)->tui;
  if (!t || !t->nc) {
    input_send(w, NULL, 1);
    return 0;
  }
  const char *prompt = "> ", *initial = "", *sep = NULL;
  const char **texts = NULL, **details = NULL;
  int nsugg = 0;
  if (lua_istable(L, 1)) {
    lua_getfield(L, 1, "prompt");
    if (lua_isstring(L, -1)) prompt = lua_tostring(L, -1);
    lua_getfield(L, 1, "default");
    if (lua_isstring(L, -1)) initial = lua_tostring(L, -1);
    lua_getfield(L, 1, "separator");
    if (lua_isstring(L, -1)) sep = lua_tostring(L, -1);
    lua_getfield(L, 1, "suggestions");
    if (lua_istable(L, -1)) {
      int tbl = lua_gettop(L);
      int n = (int)lua_rawlen(L, tbl);
      luaL_checkstack(L, n * 3 + 8, "too many suggestions");
      texts = lua_newuserdatauv(L, ((size_t)n + 1) * sizeof *texts, 0);
      details = lua_newuserdatauv(L, ((size_t)n + 1) * sizeof *details, 0);
      memset(texts, 0, ((size_t)n + 1) * sizeof *texts);
      memset(details, 0, ((size_t)n + 1) * sizeof *details);
      for (int i = 1; i <= n; i++) { /* strings stay on the stack until copied */
        lua_rawgeti(L, tbl, i);
        if (lua_istable(L, -1)) {
          lua_getfield(L, -1, "text");
          lua_getfield(L, -2, "detail");
          texts[nsugg] = lua_tostring(L, -2);
          details[nsugg] = lua_tostring(L, -1);
        } else {
          texts[nsugg] = lua_tostring(L, -1);
        }
        if (texts[nsugg] && *texts[nsugg]) nsugg++;
      }
    }
  } else if (lua_isstring(L, 1)) {
    prompt = lua_tostring(L, 1);
  }
  tui_input(t, prompt, initial, input_answer, w);
  if (nsugg) tui_input_suggest(t, nsugg, texts, details, sep);
  if (w->change_ref != LUA_NOREF) tui_input_on_change(t, input_changed);
  return 0;
}

static int l_input(lua_State *L) {
  sched_require_task(L);
  if (!lapi_app(L)->tui) return luaL_error(L, "this needs the interface, which is not running");
  struct iwait *w = xcalloc(1, sizeof *w);
  w->id = ++next_wait;
  w->gen = atomic_load(&generation);
  w->app = lapi_app(L);
  w->change_ref = LUA_NOREF;
  lua_settop(L, 1);
  if (lua_istable(L, 1)) {
    lua_getfield(L, 1, "on_change");
    if (lua_isfunction(L, -1)) w->change_ref = luaL_ref(L, LUA_REGISTRYINDEX);
    else lua_pop(L, 1);
    /* the options go to the interface without on_change: a function in a
     * message is held for the receiver, and this one stays here */
    lua_newtable(L);
    for (lua_pushnil(L); lua_next(L, 1); lua_pop(L, 1)) {
      if (lua_type(L, -2) == LUA_TSTRING && !strcmp(lua_tostring(L, -2), "on_change")) continue;
      lua_pushvalue(L, -2);
      lua_pushvalue(L, -2);
      lua_rawset(L, -5);
    }
    lua_replace(L, 1);
  }
  lua_pushinteger(L, (lua_Integer)(intptr_t)w);
  w->task = sched_begin_wait(L, "text input");
  sched_on_cancel(w->task, input_task_cancelled, w);
  ui_send(L, input_open_ui, "input");
  return lua_yield(L, 0);
}

/* uiman.clipboard(text) copies; uiman.clipboard() gives back what was
 * copied last (tui/clip.c says where from). */
static int l_clipboard_ui(lua_State *L) {
  if (lua_isnoneornil(L, 1)) {
    char *text = clip_paste();
    if (text) lua_pushstring(L, text);
    else lua_pushnil(L);
    free(text);
    return 1;
  }
  size_t n;
  const char *s = luaL_checklstring(L, 1, &n);
  lua_pushboolean(L, clip_copy(s, n));
  return 1;
}
ASK(l_clipboard, "clipboard")

/* uiman.edit_file(path): the editor ($VISUAL, $EDITOR, else vim or vi) on
 * a file, with the terminal handed over until it exits. Returns its exit
 * status, or nil and why when none could be run. */
static int l_edit_file_ui(lua_State *L) {
  struct app *app = lapi_app(L);
  const char *path = luaL_checkstring(L, 1);
  int status = -1;
  if (app->tui && app->tui->nc) {
    status = tui_edit_file(app->tui, path);
  } else {
    /* no interface: the terminal is the editor's anyway */
    const char *editor = getenv("VISUAL");
    if (!editor || !*editor) editor = getenv("EDITOR");
    if (!editor || !*editor) editor = "vi";
    char *cmd = xasprintf("%s '%s'", editor, path);
    int rc = system(cmd);
    free(cmd);
    status = rc == -1 ? -1 : WEXITSTATUS(rc);
  }
  if (status < 0) {
    lua_pushnil(L);
    lua_pushstring(L, "no editor: set $EDITOR (vim and vi were not found either)");
    return 2;
  }
  lua_pushinteger(L, status);
  return 1;
}
ASK(l_edit_file, "edit_file")

/* uiman.in_terminal(argv): a program with the terminal handed over until
 * it exits (sudo asking for a password, say); argv[1] is looked for on
 * $PATH. Without the interface it runs in the terminal lulibre runs in.
 * Returns its exit status, or nil and why when it could not be run. */
static int l_in_terminal_ui(lua_State *L) {
  struct app *app = lapi_app(L);
  luaL_checktype(L, 1, LUA_TTABLE);
  int n = (int)lua_rawlen(L, 1);
  if (n < 1) return luaL_error(L, "in_terminal: { program, arguments... }");
  char **argv = xcalloc((size_t)n + 1, sizeof *argv);
  for (int i = 1; i <= n; i++) {
    lua_rawgeti(L, 1, i);
    argv[i - 1] = (char *)luaL_checkstring(L, -1); /* (the table keeps the string) */
    lua_pop(L, 1);
  }
  int status = -1;
  if (app->tui && app->tui->nc) {
    status = tui_in_terminal(app->tui, argv);
  } else {
    pid_t pid = fork();
    if (pid == 0) {
      execvp(argv[0], argv);
      _exit(127);
    } else if (pid > 0) {
      int st;
      while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {
      }
      status = WIFEXITED(st) ? WEXITSTATUS(st) : -1;
    }
  }
  free(argv);
  if (status == 127 || status < 0) {
    lua_pushnil(L);
    lua_pushstring(L, status == 127 ? "could not be run" : "did not exit");
    return 2;
  }
  lua_pushinteger(L, status);
  return 1;
}
ASK(l_in_terminal, "in_terminal")

static int l_progress_ui(lua_State *L) {
  struct app *app = lapi_app(L);
  const char *text = lua_isnoneornil(L, 1) ? NULL : luaL_tolstring(L, 1, NULL);
  if (app->tui && app->tui->nc) tui_progress(app->tui, text);
  return 0;
}
SEND(l_progress, "progress")

static int l_status_ui(lua_State *L) {
  static const char *const styles[] = {"accent", "ok", "warn", "error", "dim", NULL};
  struct app *app = lapi_app(L);
  const char *name = luaL_checkstring(L, 1);
  const char *text = lua_isnoneornil(L, 2) ? NULL : luaL_tolstring(L, 2, NULL);
  int style = luaL_checkoption(L, 3, "accent", styles);
  int color = style == 1 ? theme.ok : style == 2 ? theme.warn : style == 3 ? theme.error
            : style == 4 ? theme.dim : theme.accent;
  if (app->tui && app->tui->nc) tui_badge(app->tui, name, text, color);
  return 0;
}
SEND(l_status, "status")

static int l_goto_ui(lua_State *L) {
  struct tui *t = need_tui(L);
  lua_Integer id = luaL_checkinteger(L, 1);
  int found = rows_reveal(t, id);
  if (found) preview_book_changed(t);
  /* a list that is still being read may yet hold it: land there when it comes */
  else if (t->rows.running || t->rows.queued[0]) t->rows.want_id = id;
  lua_pushboolean(L, found);
  return 1;
}
ASK(l_goto, "jump")

static int l_workspace_ui(lua_State *L) {
  struct tui *t = lapi_app(L)->tui;
  if (!t) {
    lua_pushnil(L);
    return 1;
  }
  if (!lua_isnoneornil(L, 1)) {
    int id = wm_workspace_id(luaL_checkstring(L, 1));
    if (id < 0)
      return luaL_error(L, "workspace must be library, review, sync or config");
    wm_workspace(t, id);
  }
  lua_pushstring(L, wm_workspace_name(t->workspace));
  return 1;
}
ASK(l_workspace, "workspace")

static int l_preview_ui(lua_State *L) {
  struct tui *t = lapi_app(L)->tui;
  if (!t) { lua_pushnil(L); lua_pushliteral(L, "The interface is not running."); return 2; }
  if (lua_gettop(L) == 0) {
    sqlite3_int64 book; int page, indexed;
    if (!preview_position(t, &book, &page, &indexed)) { lua_pushnil(L); return 1; }
    lua_createtable(L, 0, 3);
    lua_pushinteger(L, book); lua_setfield(L, -2, "book");
    lua_pushinteger(L, page); lua_setfield(L, -2, "page");
    lua_pushinteger(L, indexed); lua_setfield(L, -2, "indexed");
    return 1;
  }
  sqlite3_int64 book = luaL_checkinteger(L, 1);
  luaL_checktype(L, 2, LUA_TTABLE);
  lua_getfield(L, 2, "file"); sqlite3_int64 file = luaL_checkinteger(L, -1);
  lua_getfield(L, 2, "stamp"); long long stamp = luaL_checkinteger(L, -1);
  lua_getfield(L, 2, "page"); int page = (int)luaL_checkinteger(L, -1);
  lua_getfield(L, 2, "text"); const char *needle = luaL_optstring(L, -1, "");
  lua_getfield(L, 2, "y"); double y = luaL_optnumber(L, -1, -1);
  const char *error = NULL;
  if (!preview_locate(t, book, file, stamp, page, needle, y, &error)) {
    lua_pushnil(L); lua_pushstring(L, error); return 2;
  }
  lua_pushboolean(L, 1); return 1;
}
ASK(l_preview, "preview")



/* ---- scripts ---- */

int lapi_run_file(struct app *app, const char *path, int argc, char **argv, char **err) {
  lua_State *L = app->L;
  if (luaL_loadfile(L, path) != LUA_OK) {
    *err = xstrdup(lua_tostring(L, -1));
    lua_pop(L, 1);
    return 0;
  }
  for (int i = 0; i < argc; i++) lua_pushstring(L, argv[i]);
  const char *base = strrchr(path, '/');
  return sched_spawn(L, argc, base ? base + 1 : path);
}

/* ---- what the interface asks of Lua: each request is sent to the Lua
 * thread, which answers through lapi_report or the pager ---- */

/* A command or key's function, run as a task with what the interface was
 * at when it was invoked (design 4, 34): fn{ name=, args=, book=,
 * selection = { id, ... } }. */
struct spawn_req {
  int ref;
  unsigned gen;
  char *name, *arg;
  long long book;
  long long *selection;
  int nselection;
};

static void spawn_ref(struct app *app, void *arg) {
  struct spawn_req *r = arg;
  lua_State *L = app->L;
  if (L && r->gen == atomic_load(&generation)) {
    lua_rawgeti(L, LUA_REGISTRYINDEX, r->ref);
    lua_createtable(L, 0, 4);
    lua_pushstring(L, r->name);
    lua_setfield(L, -2, "name");
    lua_pushstring(L, r->arg);
    lua_setfield(L, -2, "args");
    if (r->book) {
      lua_pushinteger(L, r->book);
      lua_setfield(L, -2, "book");
    }
    lua_createtable(L, r->nselection, 0);
    for (int i = 0; i < r->nselection; i++) {
      lua_pushinteger(L, r->selection[i]);
      lua_rawseti(L, -2, i + 1);
    }
    lua_setfield(L, -2, "selection");
    sched_spawn(L, 1, r->name);
  }
  free(r->selection);
  free(r->name);
  free(r->arg);
  free(r);
}

/* The interface thread. */
void lapi_spawn_ref(struct app *app, int ref, const char *name, const char *arg) {
  struct spawn_req *r = xcalloc(1, sizeof *r);
  r->ref = ref;
  r->gen = atomic_load(&generation);
  r->name = xstrdup(name);
  r->arg = xstrdup(arg ? arg : "");
  struct tui *t = app->tui;
  if (t) {
    struct panel *owner = panel_view_owner(t);
    sqlite3_int64 book = 0;
    r->book = owner && panel_points_at(owner, &book) ? book
              : t->peek                              ? t->peek
              : t->workspace == 0                    ? rows_current(t)
                                                     : 0;
    sqlite3_int64 *ids = t->workspace == 0 ? rows_selection(t, &r->nselection) : NULL;
    if (t->workspace != 0 && r->book) {
      r->nselection = 1;
      ids = xmalloc(sizeof *ids);
      ids[0] = r->book;
    }
    r->selection = xcalloc((size_t)r->nselection + 1, sizeof *r->selection);
    for (int i = 0; i < r->nselection; i++) r->selection[i] = ids[i];
    free(ids);
  }
  queue_post(LOOP_LUA, spawn_ref, r);
}

/* ---- a command's completions, from its Lua function ---- */

struct creq {
  int ref;
  unsigned gen;
  char *name, *arglead, *line, *ctx;
};

struct canswer {
  char *ctx;
  int n;
  char **text, **detail;
};

static void complete_show(struct app *app, void *arg) { /* the interface thread */
  struct canswer *a = arg;
  if (app->tui) complete_answered(app->tui, a->ctx, a->n, a->text, a->detail);
  else {
    for (int i = 0; i < a->n; i++) {
      free(a->text[i]);
      free(a->detail[i]);
    }
    free(a->text);
    free(a->detail);
    free(a->ctx);
  }
  free(a);
}

/* the function's answer: a list of words, or of {text=, detail=} */
static int complete_k(lua_State *L, int status, lua_KContext k) {
  struct canswer *a = xcalloc(1, sizeof *a);
  a->ctx = xstrdup(lua_tostring(L, 1));
  if (lua_istable(L, -1)) {
    int n = (int)lua_rawlen(L, -1);
    a->text = xcalloc((size_t)n + 1, sizeof *a->text);
    a->detail = xcalloc((size_t)n + 1, sizeof *a->detail);
    for (int i = 1; i <= n; i++) {
      lua_rawgeti(L, -1, i);
      const char *text = NULL, *detail = NULL;
      if (lua_istable(L, -1)) {
        lua_getfield(L, -1, "text");
        lua_getfield(L, -2, "detail");
        text = lua_tostring(L, -2);
        detail = lua_tostring(L, -1);
        lua_pop(L, 2);
      } else if (lua_type(L, -1) == LUA_TSTRING) {
        text = lua_tostring(L, -1);
      }
      if (text && *text) {
        a->text[a->n] = xstrdup(text);
        a->detail[a->n++] = detail ? xstrdup(detail) : NULL;
      }
      lua_pop(L, 1);
    }
  }
  queue_post(LOOP_UI, complete_show, a);
  return 0;
}

/* a task: (ctx, fn, arglead, line) */
static int complete_task(lua_State *L) {
  lua_pushvalue(L, 2);
  lua_pushvalue(L, 3);
  lua_pushvalue(L, 4);
  lua_callk(L, 2, 1, 0, complete_k);
  return complete_k(L, LUA_OK, 0);
}

static void complete_ask(struct app *app, void *arg) { /* the Lua thread */
  struct creq *r = arg;
  lua_State *L = app->L;
  if (L && r->gen == atomic_load(&generation)) {
    lua_pushcfunction(L, complete_task);
    lua_pushstring(L, r->ctx);
    lua_rawgeti(L, LUA_REGISTRYINDEX, r->ref);
    lua_pushstring(L, r->arglead);
    lua_pushstring(L, r->line);
    char *task = xasprintf("completing :%s", r->name);
    sched_spawn(L, 4, task);
    free(task);
  }
  free(r->name);
  free(r->arglead);
  free(r->line);
  free(r->ctx);
  free(r);
}

void lapi_complete(struct app *app, int ref, const char *name, const char *arglead, const char *line,
                   const char *ctx) {
  struct creq *r = xcalloc(1, sizeof *r);
  r->ref = ref;
  r->gen = atomic_load(&generation);
  r->name = xstrdup(name);
  r->arglead = xstrdup(arglead);
  r->line = xstrdup(line);
  r->ctx = xstrdup(ctx);
  queue_post(LOOP_LUA, complete_ask, r);
}

struct unref_req {
  int ref;
  unsigned gen;
};

static void unref(struct app *app, void *arg) {
  struct unref_req *u = arg;
  if (app->L && u->gen == atomic_load(&generation)) luaL_unref(app->L, LUA_REGISTRYINDEX, u->ref);
  free(u);
}

void lapi_unref(int ref) {
  if (ref <= 0) return;
  struct unref_req *u = xcalloc(1, sizeof *u);
  u->ref = ref;
  u->gen = atomic_load(&generation);
  queue_post(LOOP_LUA, unref, u);
}

/* :lua CODE: lulib._eval.run(CODE) as a task */
static void eval_line(struct app *app, void *arg) {
  lua_State *L = app->L;
  if (!L) {
    free(arg);
    return;
  }
  lua_getglobal(L, "require");
  lua_pushliteral(L, "lulib._eval");
  if (lua_pcall(L, 1, 1, 0) != LUA_OK) {
    lapi_report(app, 1, lua_tostring(L, -1));
    lua_pop(L, 1);
  } else {
    lua_getfield(L, -1, "run");
    lua_remove(L, -2);
    lua_pushstring(L, arg);
    sched_spawn(L, 1, ":lua");
  }
  free(arg);
}

static void c_lua(struct tui *t, const char *args) {
  queue_post(LOOP_LUA, eval_line, xstrdup(args));
}

static void message_line(const struct log_entry *e, void *ud) {
  time_t secs = (time_t)e->when;
  struct tm tm;
  char stamp[16];
  localtime_r(&secs, &tm);
  strftime(stamp, sizeof stamp, "%H:%M:%S", &tm);
  sb_printf(ud, "%s %-5s  %s\n", stamp, log_level_name(e->level), e->text);
}

/* the whole log in the pager; the console (`) is the live view of the same */
static void c_messages(struct tui *t, const char *args) {
  sbuf out = SBUF_INIT;
  log_each(message_line, &out);
  tui_pager(t, "messages", out.len ? out.s : "(nothing has been logged yet)\n");
  sb_free(&out);
  tui_pager_end(t); /* newest at the bottom */
}

/* ` : show or hide the console, leaving the focus where it is */
static void c_console(struct tui *t, const char *args) {
  struct node *open = wm_find(t, &view_console);
  if (open && open->cls == &view_console) {
    /* not through t->focus: the focused node may be the one whose place the
     * console's sibling takes, and would be freed under a saved pointer */
    wm_undock(t, open->state);
  } else {
    struct node *was = t->focus;
    char side;
    float size;
    ctx_placement(KC_CONSOLE, &side, &size); /* scrnman.set */
    wm_place(t, &view_console, view_console.create(t), size > 0 ? size : 0.3f, side ? side : 'b');
    if (!strcmp(args, "focus")) return;
    t->focus = was;
  }
  tui_dirty(t);
}

/* uiman.log(text [, level]): level is "info" (default), "warn", "error" or
 * "debug"; debug entries are dropped by a release build. Any thread. */
static int l_log(lua_State *L) {
  static const char *const levels[] = {"error", "warn", "info", "debug", NULL};
  int level = luaL_checkoption(L, 2, "info", levels);
  const char *text = luaL_tolstring(L, 1, NULL);
  if (level == LOG_DEBUG && !LULIBRE_DEBUG) return 0;
  log_text(level, text);
  return 0;
}

static void task_line(sbuf *out, const struct sched_task_info *info, int running, long long now) {
  char state[32];
  if (info->finished_ms)
    snprintf(state, sizeof state, "%s", sched_state_name(info->state));
  else if (info->cancelled)
    snprintf(state, sizeof state, "cancelling");
  else if (info->id == running)
    snprintf(state, sizeof state, "running %.1fs", sched_running_ms() / 1000.0);
  else
    snprintf(state, sizeof state, "%s", sched_state_name(info->state));
  long long age = (info->finished_ms ? info->finished_ms : now) - info->created_ms;
  sb_printf(out, "  %-4d %-6d %-14s %7.1fs  %s\n", info->id, info->parent, state, age / 1000.0, info->name);
  if (*info->reason) {
    sb_printf(out, "                             Waiting for %s", info->reason);
    if (info->deadline_ms)
      sb_printf(out, " (%.1fs remaining)", (info->deadline_ms > now ? info->deadline_ms - now : 0) / 1000.0);
    sb_puts(out, "\n");
  }
  if (*info->error) sb_printf(out, "                             %s\n", info->error);
}

static void c_tasks(struct tui *t, const char *args) {
  if (*args && strcmp(args, "history")) {
    tui_msg(t, 1, "Use :tasks or :tasks history");
    return;
  }
  sbuf out = SBUF_INIT;
  int running = sched_running_id();
  long long now = (long long)(uv_hrtime() / 1000000);
  sb_puts(&out, "  ID   Parent State          Age       Task / wait reason\n");
  for (int i = 0; i < ntasks_seen; i++)
    task_line(&out, &tasks_seen[i], running, now);
  if (!ntasks_seen) sb_puts(&out, "\nNo active tasks.\n");
  if (*args) {
    sb_puts(&out, "\nRECENT TASKS\n");
    for (int i = 0; i < ntasks_recent; i++) {
      int at = (tasks_recent_next - 1 - i + SCHED_HISTORY) % SCHED_HISTORY;
      task_line(&out, &tasks_recent[at], 0, now);
    }
  }
  sb_puts(&out, "\n:cancel ID stops one task; :cancel all stops every active task.\n");
  tui_pager(t, "tasks", out.s);
  sb_free(&out);
}

static void cancel_tasks(struct app *app, void *arg) {
  char *which = arg;
  if (!strcmp(which, "all")) {
    sched_cancel_all(app);
    lapi_report(app, 0, "cancelling every task");
  } else if (!sched_cancel(app, atoi(which))) {
    char *msg = xasprintf("no task %s (see :tasks)", which);
    lapi_report(app, 1, msg);
    free(msg);
  }
  free(which);
}

static void c_cancel(struct tui *t, const char *args) {
  /* the running task, if it is the one, at once: it reads no message */
  bridge_interrupt(t->app, !strcmp(args, "all") ? sched_running_id() : atoi(args));
  queue_post(LOOP_LUA, cancel_tasks, xstrdup(args));
}

/* ---- keymap and cmd: key bindings and commands, as Neovim's ----
 *
 *   keymap.set(mode, lhs, rhs [, opts])  mode "n", "v", "nv" or {"n", "v"}, or a
 *                                        place ("panel", "line", "picker",
 *                                        "pager", "console", "select") and rhs
 *                                        one of its actions ("" unbinds);
 *                                        rhs a command line, or a function
 *                                        run as a task with {book=,
 *                                        selection=}; opts {desc=, hidden=}
 *   keymap.del(mode, lhs)
 *   cmdman.create(name, fn [, opts])     :name runs fn{name=, args=, book=,
 *                                        selection=} as a task; opts {desc=, complete=};
 *                                        a command of that name is replaced
 *                                        (one of lulibre's comes back when
 *                                        this one is deleted)
 *   cmdman.del(name)
 *   cmdman.ls()  cmdman.get(name)        waits: every command, or one
 *
 * Each is a message to the interface (design 34): an error there (a key
 * sequence it cannot read) is reported, not raised. */

static const char *modes_of(lua_State *L, int idx) {
  if (lua_istable(L, idx)) {
    int n = (int)lua_rawlen(L, idx);
    luaL_Buffer b;
    luaL_buffinit(L, &b);
    for (int i = 1; i <= n; i++) {
      lua_rawgeti(L, idx, i);
      luaL_addvalue(&b);
    }
    luaL_pushresult(&b);
    lua_replace(L, idx);
  }
  const char *m = luaL_checkstring(L, idx);
  for (const char *p = m; *p; p++)
    if (*p != 'n' && *p != 'v') luaL_argerror(L, idx, "modes are \"n\" (normal), \"v\" (selecting) or both");
  return m;
}

static int is_place(lua_State *L, int idx) {
  return lua_type(L, idx) == LUA_TSTRING && strspn(lua_tostring(L, idx), "nv") != strlen(lua_tostring(L, idx));
}

/* "list" and "preview" are no places of actions: their keys run commands and
 * functions as the global ones do, while that view has the focus. As the
 * letter l_map_ui takes; 0 for anything else. */
static int view_mode(lua_State *L, int idx) {
  const char *m = lua_type(L, idx) == LUA_TSTRING ? lua_tostring(L, idx) : "";
  if (!strcmp(m, "list")) lua_pushliteral(L, "l");
  else if (!strcmp(m, "preview")) lua_pushliteral(L, "p");
  else return 0;
  lua_replace(L, idx);
  return 1;
}

static int keymap_set(lua_State *L) {
  int view = view_mode(L, 1);
  if (!view && is_place(L, 1)) { /* a place's key: one of its actions */
    luaL_checkstring(L, 2);
    luaL_checkstring(L, 3);
    /* opts {desc=, hidden=}: what ? says the action does, or that it leaves it out */
    if (lua_istable(L, 4)) {
      lua_getfield(L, 4, "desc");
      lua_getfield(L, 4, "hidden");
      lua_remove(L, 4);
    }
    lua_settop(L, 5);
    return ui_send(L, l_place_map_ui, "keymap.set");
  }
  if (!view) modes_of(L, 1);
  luaL_checkstring(L, 2);
  uint32_t keys[KEYSEQ_MAX];
  if (!key_parse(lua_tostring(L, 2), keys)) return luaL_argerror(L, 2, "not a key sequence (\"gr\", \"<C-w>v\", \"<Space>\")");
  if (!lua_isfunction(L, 3)) luaL_checkstring(L, 3);
  /* the about l_map_ui takes: the description, or false to hide the key */
  int hidden = 0;
  const char *desc = NULL;
  if (lua_istable(L, 4)) {
    lua_getfield(L, 4, "hidden");
    hidden = lua_toboolean(L, -1);
    lua_getfield(L, 4, "desc");
    desc = lua_tostring(L, -1);
    lua_pop(L, 2);
  }
  lua_settop(L, 3);
  if (hidden) lua_pushboolean(L, 0);
  else if (desc) lua_pushstring(L, desc);
  return ui_send(L, l_map_ui, "keymap.set");
}

static int keymap_del_ui(lua_State *L) {
  const char *modes = luaL_checkstring(L, 1);
  unsigned mask = (strchr(modes, 'n') ? MODE_NORMAL : 0) | (strchr(modes, 'v') ? MODE_VISUAL : 0) |
                  (strchr(modes, 'l') ? MODE_LIST : 0) | (strchr(modes, 'p') ? MODE_PREVIEW : 0);
  if (keymap_unbind(&tui_keymap, mask, luaL_checkstring(L, 2)) > 0)
    return luaL_error(L, "nothing is bound to %s", lua_tostring(L, 2));
  return 0;
}

static int keymap_del(lua_State *L) {
  int view = view_mode(L, 1);
  if (!view && is_place(L, 1)) {
    luaL_checkstring(L, 2);
    lua_settop(L, 2);
    lua_pushliteral(L, "");
    return ui_send(L, l_place_map_ui, "keymap.del");
  }
  if (!view) modes_of(L, 1);
  luaL_checkstring(L, 2);
  lua_settop(L, 2);
  return ui_send(L, keymap_del_ui, "keymap.del");
}

static int cmd_create(lua_State *L) {
  const char *name = luaL_checkstring(L, 1);
  luaL_argcheck(L, *name && !strchr(name, ' '), 1, "a command name is one word");
  luaL_checktype(L, 2, LUA_TFUNCTION);
  const char *desc = NULL;
  lua_settop(L, 3);
  if (lua_istable(L, 3)) {
    lua_getfield(L, 3, "desc");
    desc = lua_tostring(L, -1);
    lua_getfield(L, 3, "complete");
  } else {
    lua_pushnil(L);
    lua_pushnil(L);
  }
  /* 4: desc, 5: complete */
  int t = lua_type(L, 5);
  if (t == LUA_TSTRING) {
    const char *k = lua_tostring(L, 5);
    if (strcmp(k, "filter") && strcmp(k, "setting") && strcmp(k, "command") && strcmp(k, "help"))
      return luaL_error(L, "complete: a list of words, a function, or \"filter\", \"setting\", \"command\" or \"help\", not \"%s\"", k);
  } else if (t != LUA_TNIL && t != LUA_TTABLE && t != LUA_TFUNCTION) {
    return luaL_error(L, "complete: a list of words, a function, or \"filter\", \"setting\", \"command\" or \"help\"");
  }
  lua_pushvalue(L, 1);
  lua_pushvalue(L, 2);
  if (desc) lua_pushvalue(L, 4);
  else lua_pushliteral(L, "(defined in Lua)");
  lua_pushvalue(L, 5);
  lua_rotate(L, 1, 4); /* the four on top come first */
  lua_settop(L, 4);
  return ui_send(L, l_command_ui, "cmdman.create");
}

static int cmd_del_ui(lua_State *L) {
  if (command_remove_lua(luaL_checkstring(L, 1))) return luaL_error(L, "no command %s was made in Lua", lua_tostring(L, 1));
  return 0;
}

static int cmd_del(lua_State *L) {
  luaL_checkstring(L, 1);
  lua_settop(L, 1);
  return ui_send(L, cmd_del_ui, "cmdman.del");
}

int luaopen_keymap(lua_State *L) {
  static const luaL_Reg fns[] = {{"set", keymap_set}, {"del", keymap_del}, {NULL, NULL}};
  luaL_newlib(L, fns);
  return 1;
}

int luaopen_cmdman(lua_State *L) {
  static const luaL_Reg fns[] = {
    {"create", cmd_create}, {"del", cmd_del}, {"ls", l_cmd_ls}, {"get", l_cmd_get}, {NULL, NULL},
  };
  luaL_newlib(L, fns);
  return 1;
}

void l_ui_open(lua_State *L) {
  static const luaL_Reg fns[] = {
      {"notify", l_notify},
      {"exec", l_exec},
      {"mark", l_mark},
      {"filter", l_filter},
      {"pick", l_pick},
      {"input", l_input},
      {"progress", l_progress},
      {"status", l_status},
      {"edit_file", l_edit_file},
      {"in_terminal", l_in_terminal},
      {"workspace", l_workspace},
      {"jump", l_goto},
      {"preview", l_preview},
      {"clipboard", l_clipboard},
      {"log", l_log},
      {"key", l_key},
      {"maps", l_maps},
      {"pager", l_pager},
      {NULL, NULL},
  };
  luaL_setfuncs(L, fns, 0);
  lua_pushcfunction(L, l_print);
  lua_setglobal(L, "print");

  command_register("lua", c_lua, "code  run a line of Lua and show what it returns");
  command_register("messages", c_messages, "the log so far, in a pager");
  command_register("console", c_console, "[focus]  show or hide the log console");
  command_register("tasks", c_tasks, "active tasks and wait reasons; history includes recent outcomes");
  command_set_complete("tasks", COMPLETE_WORDS, "history");
  command_register("cancel", c_cancel, "ID | all  stop a running script");
  command_set_complete("console", COMPLETE_WORDS, "focus");
}
