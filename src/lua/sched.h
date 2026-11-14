#ifndef LULIBRE_SCHED_H
#define LULIBRE_SCHED_H

/* Lua tasks: coroutines that take turns where they wait.
 *
 * Tasks share one Lua state and one thread (the Lua thread when the
 * interface is up; see lua/bridge.h). A task runs until it waits (a
 * subprocess, a timer, text extraction, a picker) or calls taskman.yield():
 * between two of those, nothing else runs on its thread, so its steps there
 * are one step for the others. A task that computes for long holds the
 * others up, not the interface. Everything here belongs to the Lua thread,
 * except where a function says otherwise. */

struct lua_State;
struct app;
struct task;

void sched_init(struct app *app);
void sched_free(struct app *app);

/* The function and its nargs arguments are on top of L's stack; they are
 * moved into a new task, which starts on the next loop iteration. Returns
 * the task id. name says what started it; NULL names it "task N". */
int sched_spawn(struct lua_State *L, int nargs, const char *name);

/* The same, but the task runs its first slice now, until it first waits,
 * yields or ends: what it does before that is done when this returns. */
int sched_spawn_now(struct lua_State *L, int nargs, const char *name);

/* ---- for C functions that wait ----
 *
 *   struct task *t = sched_begin_wait(L, "operation");   // raises unless L is a task
 *   ... start the operation, remembering t ...
 *   return lua_yield(L, 0);
 *
 * and when the operation completes, on the loop thread:
 *
 *   lua_State *co = sched_end_wait(t);
 *   if (co) { push results onto co; sched_wake(t, nresults); }
 *
 * sched_end_wait returns NULL when the task was cancelled meanwhile. */
struct task *sched_begin_wait(struct lua_State *L, const char *reason);
void sched_wait_deadline(struct task *t, long long milliseconds);
void sched_abort_wait(struct task *t); /* the operation could not start */
struct lua_State *sched_end_wait(struct task *t);
void sched_wake(struct task *t, int nargs);
/* The same for a job on a worker thread (uv_queue_work): counted, so that
 * the loop is not stopped while one runs (bridge_stop waits for them). */
struct task *sched_begin_job(struct lua_State *L, const char *reason);
struct lua_State *sched_end_job(struct task *t);
int sched_jobs(const struct app *app); /* jobs begun and not yet ended */
/* Raise a Lua error unless L is a task that may wait. */
void sched_require_task(struct lua_State *L);

/* How to hurry a waiting task along when it is cancelled (kill the process,
 * stop the timer). The operation must still complete through
 * sched_end_wait. Cleared when the wait ends. */
typedef void sched_cancel_fn(void *ud);
void sched_on_cancel(struct task *t, sched_cancel_fn *fn, void *ud);

int sched_cancel(struct app *app, int id); /* 0 if there is no such task */
void sched_cancel_all(struct app *app);
int sched_live(const struct app *app);   /* tasks not yet finished */
int sched_failed(const struct app *app); /* tasks that ended in an error */
/* An error outside any task (a luv callback's) counts as a failure too:
 * `lulibre run` then exits 1. */
void sched_note_failure(struct app *app);

/* The task that is running, for another thread: how long it has run
 * without waiting (0: none runs), and its id. Any thread. */
long long sched_running_ms(void);
int sched_running_id(void);
/* Any thread: task id is to stop if it is running when the hook next
 * looks; the caller then sends sched_watch_signal() to the thread running
 * Lua (lua/bridge.c). */
void sched_stop_running(int id);
/* A run that goes 2 s without waiting is reported, by a hook a signal
 * installs; the hook also stops a cancelled task. sched_watch_here: the
 * calling thread runs Lua from now on, and the signal goes to it
 * (sched_init calls it; so does the Lua thread as it starts). */
void sched_watch_here(void);
int sched_watch_signal(void);

/* coroutine.resume and coroutine.wrap in L, as Lua's, but the coroutine a
 * task resumes is reached by the hook too. */
void sched_open_coroutines(struct lua_State *L);

/* The tasks as they were at the last change, for the interface: sent with
 * lapi_tasks_changed, the receiver's to free. */
enum sched_task_state { TASK_RUNNABLE, TASK_WAITING, TASK_COMPLETED, TASK_FAILED, TASK_CANCELLED };
#define SCHED_HISTORY 128
struct sched_task_info {
  int id, parent, cancelled, state;
  long long created_ms, changed_ms, finished_ms, deadline_ms;
  char name[64], reason[96], error[160];
};
/* Incremental owner-published updates; reset clears the receiver on restart. */
struct sched_task_list {
  int n, reset;
  struct sched_task_info task[];
};

/* Push detached active task diagnostics; history also includes the last 128 outcomes. */
void sched_push_tasks(struct lua_State *L, int history);
const char *sched_name(struct lua_State *L, const char *name);
int sched_spawn_named(struct lua_State *L, int nargs, const char *name);
const char *sched_state_name(int state);
int sched_current_id(struct lua_State *L); /* 0 outside a task */

#endif
