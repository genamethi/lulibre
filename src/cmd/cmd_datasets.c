/* Dataset management has no dependency on a calibre library. The Lua
 * module owns selection, fetching and adoption; run it as a task so fetch
 * subprocesses can wait through the ordinary scheduler. */
#include <stdio.h>

#include <lua.h>

#include "app.h"
#include "core/util.h"
#include "lua/sched.h"

int cmd_datasets(struct app *app, int argc, char **argv) {
  lua_State *L = app->L;
  lua_getglobal(L, "require");
  lua_pushliteral(L, "lulib._datasets");
  if (lua_pcall(L, 1, 1, 0) != LUA_OK) {
    warnf("datasets: %s", lua_tostring(L, -1));
    lua_pop(L, 1);
    return 1;
  }
  lua_getfield(L, -1, "cli");
  lua_remove(L, -2);
  if (!lua_isfunction(L, -1)) {
    warnf("datasets: the packaged module has no CLI entry point");
    lua_pop(L, 1);
    return 1;
  }
  lua_createtable(L, argc - 1, 0);
  for (int i = 1; i < argc; i++) {
    lua_pushstring(L, argv[i]);
    lua_rawseti(L, -2, i);
  }
  sched_spawn(L, 1, "datasets");
  uv_run(app->loop, UV_RUN_DEFAULT);
  return sched_failed(app) ? 1 : 0;
}
