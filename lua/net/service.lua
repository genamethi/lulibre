--- Queues, batches and rate-limits metadata requests per service.
-- Callers wait for individual results. One task per service sends batches
-- at the configured interval. Rate-limit responses pause subsequent requests.
-- Valid answers are cached across libraries in `path.netdb`.
-- Pacing deadlines and requested pauses survive process/script restarts.
-- Processes sharing the cache serialize requests by rate group; unrelated
-- groups can proceed independently. Cache reads do not wait for a request slot.
--
-- @submodule net
local sql = require "sql"
local sqlite3 = require "lsqlite3"
local uv = require "luv"
local curl = require "curl"

local M = {}

--- The services, by name.
M.services = {}

--- Seconds a "no such record" answer is trusted before the service is
-- asked again.
M.FORGET = 30 * 86400

local function valid(how)
  assert(how.offline==nil or type(how.offline)=="boolean","offline must be a boolean")
  for _, field in ipairs { "pace", "hold" } do
    local value = how[field]
    assert(value == nil or type(value) == "number" and value >= 0 and value < math.huge,
           field .. " must be a finite, nonnegative number")
  end
  assert(how.batch == nil or math.tointeger(how.batch) and how.batch >= 1, "batch must be a positive integer")
  assert(how.batchable == nil or type(how.batchable) == "function", "batchable must be a function")
  assert(how.rate_group == nil or type(how.rate_group) == "string" and how.rate_group ~= "", "rate_group must be a nonempty string")
end

--- Defines a service.
-- @tparam string name
-- @tparam table how `{ ident=, pace=, hold=, batch=, batchable=, rate_group=, offline=, request=, record= }`:
-- ident, the identifier type it is asked by ("doi", "isbn", "arxiv"), a list of
-- them, or "title" for the book's folded title (net.keys);
-- pace, the seconds between two requests; hold, the seconds it is left
-- alone after it says it is asked too much; batch, the works one request
-- asks about; optional batchable(key), a predicate that must not wait, sends
-- a key alone when false (for identifiers the batch endpoint cannot express);
-- request(keys, mail), which returns `{ [key] = answer }` (an answer
-- is the service's text, false when it has no record), or nil, the reason,
-- and true when the service asked to be left alone (or Retry-After's seconds
-- or HTTP-date string); rate_group, a shared pacing/hold name, defaulting to
-- the service name; record(answer, key), the fields of the record: `{ title=,
-- authors=, pubdate=, publisher=, series=, ... }`, as calibre names them
-- Invalid pace/hold/batch/batchable/group definitions raise. Pace and hold may be fractional.
function M.define(name, how)
  assert(type(name) == "string" and name ~= "", "service name must be nonempty")
  valid(how)
  M.services[name] = { name = name, how = how, queue = {}, answers = {}, asking = {}, next_at = 0, held_until = 0 }
end

local function now()
  return os.time()
end

local db, cache_path
local memory_owners = {}

local function initialize(conn)
  -- The WAL mode change can return BUSY immediately, bypassing SQLite's
  -- busy handler when another first opener still holds a read lock.
  local deadline = uv.hrtime() + 5e9
  repeat
    local rc = conn:exec("PRAGMA journal_mode=WAL;")
    if rc == sqlite3.OK then break end
    if (rc ~= sqlite3.BUSY and rc ~= sqlite3.LOCKED) or uv.hrtime() >= deadline then return rc end
    uv.sleep(10)
  until false
  return conn:exec("CREATE TABLE IF NOT EXISTS answers(service TEXT NOT NULL, key TEXT NOT NULL, answer TEXT,"
    .. " ts INTEGER, PRIMARY KEY(service, key)) WITHOUT ROWID;"
    .. "CREATE TABLE IF NOT EXISTS service_limits(name TEXT PRIMARY KEY, next_at REAL NOT NULL DEFAULT 0,"
    .. " held_until REAL NOT NULL DEFAULT 0) WITHOUT ROWID;")
end

-- a statement on the file, opened (and the file made) on first use
local function run(query, ...)
  if not db then
    local path = setman.get("path.netdb")
    local conn = sql.open(path)
    if initialize(conn) ~= sqlite3.OK then
      local why = conn:errmsg()
      conn:close()
      error("cannot initialize the service cache: " .. why, 0)
    end
    cache_path = path == ":memory:" and path or assert(uv.fs_realpath(path))
    db = conn
  end
  return sql.run(db, query, ...)
end

--- The answer kept for a key: the answer, or false for "no record" still
-- trusted; nil when none is kept.
function M.kept(name, key)
  local row = run("SELECT answer, ts FROM answers WHERE service = ? AND key = ?", name, key)[1]
  if not row then return nil end
  if row.answer == "" then
    if now() - (row.ts or 0) > M.FORGET then return nil end
    return false
  end
  return row.answer
end

--- Keeps an answer, as though the service had given it.
local function keep(name, key, answer)
  run("INSERT OR REPLACE INTO answers(service, key, answer, ts) VALUES (?, ?, ?, ?)", name, key, answer or "", now())
end

--- Stores a service response in the shared cache without making a request.
-- @function keep
-- @tparam string name registered service name
-- @tparam string key lookup key
-- @tparam[opt] string answer response text; nil records a temporary negative result
M.keep = keep

-- Wall-clock deadlines survive restarts; monotonic time measures a request's
-- duration. uv.gettimeofday supplies subsecond precision for fractional pacing.
local function wall()
  local sec, usec = uv.gettimeofday()
  assert(sec, usec)
  return sec + usec / 1e6
end

local function monotonic() return uv.hrtime() / 1e9 end

-- Retry-After permits delay-seconds or HTTP-date, not only a numeric string.
-- https://www.rfc-editor.org/rfc/rfc9110.html#section-10.2.3
local function hold_seconds(value, minimum, stamp)
  local seconds = tonumber(value)
  if not seconds and type(value) == "string" then
    local date = curl.getdate(value)
    if date then seconds = date - stamp end
  end
  if not seconds or seconds ~= seconds or seconds == math.huge then seconds = 0 end
  return math.max(minimum, seconds)
end

local function finish(g, hold)
  local stamp = wall()
  local delay = math.max(g.pace, monotonic() - g.started)
  local till = hold and stamp + hold_seconds(hold, g.hold, stamp) or 0
  run("INSERT INTO service_limits(name,next_at,held_until) VALUES (?,?,?)"
      .. " ON CONFLICT(name) DO UPDATE SET next_at=MAX(next_at,excluded.next_at),"
      .. " held_until=MAX(held_until,excluded.held_until)", g.name, stamp + delay, till)
  g.finished = true
end

local function release(g)
  -- Persist an interrupted request's cooldown before relinquishing its slot.
  -- Even a failed cache write must release the separate lock connection.
  local ok, why = true, nil
  if g.started and not g.finished then ok, why = pcall(finish, g) end
  if g.lock then g.lock:exec("ROLLBACK"); g.lock:close(); g.lock = nil end
  if memory_owners[g.name] == g then memory_owners[g.name] = nil end
  if not ok then error(why, 0) end
end

-- A separate rollback-mode SQLite file supplies the process lock. No cache
-- transaction spans a wait or HTTP request. SQLite releases the OS lock when
-- the connection closes or its process dies; there is no expiring lease that
-- could admit a second live request. BEGIN EXCLUSIVE / locking semantics:
-- https://www.sqlite.org/lang_transaction.html
-- https://www.sqlite.org/lockingv3.html
local function acquire(s)
  local how = s.how
  valid(how)
  local g = setmetatable({ name = how.rate_group or s.name, pace = how.pace or 1,
                           hold = how.hold or 300 }, { __close = release })
  local transferred = false
  local cleanup <close> = setmetatable({}, { __close = function() if not transferred then release(g) end end })
  if cache_path == ":memory:" then
    while memory_owners[g.name] do taskman.sleep(50,"service request slot: "..g.name) end
    memory_owners[g.name] = g
  else
    local dir = cache_path .. ".requests"
    local made, why = uv.fs_mkdir(dir, 448) -- 0700; the cache's parent exists
    if not made then
      local st = uv.fs_stat(dir)
      if not st or st.type ~= "directory" then error("cannot open service locks: " .. tostring(why), 0) end
    end
    local name = g.name:gsub(".", function(c) return ("%02x"):format(c:byte()) end)
    g.lock = sql.open(dir .. "/" .. name .. ".db")
    g.lock:busy_timeout(0) -- contention yields the task instead of blocking Lua
    while true do
      local rc = g.lock:exec("BEGIN EXCLUSIVE")
      if rc == sqlite3.OK then break end
      if rc ~= sqlite3.BUSY and rc ~= sqlite3.LOCKED then error(g.lock:errmsg(), 0) end
      taskman.sleep(50,"service request slot: "..g.name)
    end
  end
  transferred = true
  return g
end

local function turn(g, s)
  while true do
    local r = run("SELECT next_at,held_until FROM service_limits WHERE name=?", g.name)[1] or {}
    s.next_at, s.held_until = r.next_at or 0, r.held_until or 0
    local stamp = wall()
    if s.held_until > stamp then
      return nil, ("held back: %s asked for a pause (%.0f seconds remaining)"):format(g.name, math.ceil(s.held_until - stamp))
    end
    local wait = s.next_at - stamp
    if wait <= 0 then return true end
    taskman.sleep(math.ceil(wait * 1000),"service pacing: "..g.name)
  end
end

local serve

-- Results belong to the captured waiter table. A new request for the same key
-- cannot reset a failed result before the old callers have resumed.
local function answer(s, key, a)
  local waiting = s.asking[key]
  if not waiting then return end
  waiting.answer, s.answers[key], s.asking[key] = a, a, nil
  for _, id in ipairs(waiting) do taskman.wake(id) end
end

local function failed(s, why)
  for key in pairs(s.asking) do answer(s, key, { nil, why }) end
  s.queue, s.busy, s.worker = {}, nil, nil
end

local function live(s)
  if not s.worker then return false end
  for _, t in ipairs(taskman.tasks()) do if t.id == s.worker then return true end end
  return false
end

local function start(s)
  if s.busy then
    if live(s) then return end
    failed(s, "the service's task was cancelled before it started")
    return
  end
  s.busy = true
  s.worker = taskman.spawn_named("Metadata source: "..s.name, serve, s)
end

-- A worker owns its slot and captured pace/hold policy until completion. A
-- cancelled or failed worker settles every caller, including keys still queued.
function serve(s)
  local cleanup <close> = setmetatable({}, { __close = function(_, err)
    if err or next(s.asking) then failed(s, "the service's task ended: " .. tostring(err or "cancelled")) end
    s.busy, s.worker = nil, nil
  end })
  local mail <const> = setman.get("contact_email")
  while #s.queue > 0 do
    local keys = {}
    local how = s.how
    valid(how)
    while #s.queue > 0 and #keys < (how.batch or 1) do
      local can_batch = not how.batchable or how.batchable(s.queue[1])
      if #keys > 0 and not can_batch then break end
      keys[#keys + 1] = table.remove(s.queue, 1)
      if not can_batch then break end
    end
    local gate <close> = acquire(s)
    local pending = {}
    -- Another process may have populated the cache while this worker waited.
    for _, key in ipairs(keys) do
      local kept = M.kept(s.name, key)
      if kept ~= nil then answer(s, key, { kept, cached = true })
      else pending[#pending + 1] = key end
    end
    if #pending > 0 then
      local allowed, why = turn(gate, s)
      if not allowed then failed(s, why); break end
      gate.started = monotonic()
      -- Record a conservative deadline before starting external work as well.
      run("INSERT INTO service_limits(name,next_at,held_until) VALUES (?,?,0)"
          .. " ON CONFLICT(name) DO UPDATE SET next_at=MAX(next_at,excluded.next_at)", gate.name, wall() + gate.pace)
      local ok, got, err, hold = pcall(how.request, pending, mail)
      if not ok then got, err = nil, tostring(got) end
      if got and type(got) ~= "table" then got, err = nil, "the service returned an invalid answer map" end
      finish(gate, hold)
      if got then
        for _, key in ipairs(pending) do
          local a = got[key]
          if a == nil then a = false end
          if a ~= false and (type(a) ~= "string" or a == "") then
            answer(s, key, { nil, "the service returned an invalid answer" })
          else
            keep(s.name, key, a)
            answer(s, key, { a })
          end
        end
      else
        for _, key in ipairs(pending) do answer(s, key, { nil, err or "the service returned no answer" }) end
      end
    end
  end
end

local function await(s, waiting)
  while not waiting.answer do
    -- Also detect cancellation before serve's cleanup scope ever ran.
    taskman.sleep(100,"metadata result: "..s.name)
    if not waiting.answer and not live(s) then failed(s, "the service's task ended before answering") end
  end
  return waiting.answer
end

--- Asks a service about a work, and waits for the answer: kept, or asked.
-- The same work asked for by several tasks at once is asked for once.
-- Other processes may fill the cache while the request waits; that returns
-- a cached answer without another request. Worker failure/cancellation answers
-- all waiting callers with nil and a reason. Failures are not negative records.
-- @treturn string|false|nil the answer, false when the service has no
-- record, or nil and the reason
-- @treturn boolean true when the service was asked now, not answered from
-- what was kept
function M.ask(name, key)
  local s = M.services[name]
  if not s then return nil, "no service is called " .. name end
  local kept = M.kept(name, key)
  if kept ~= nil then return kept, false end
  local waiting = s.asking[key]
  if not waiting then
    waiting = {}
    s.asking[key] = waiting
    s.answers[key] = nil
    table.insert(s.queue, key)
  end
  waiting[#waiting + 1] = taskman.self()
  start(s)
  local a = await(s, waiting)
  if a[1] == nil then return nil, a[2] end
  return a[1], not a.cached
end

--- Asks a service about many works at once, so that they go in as few requests
-- as it takes; waits for all. fn(key, answer) is called for each answer that is
-- new, as it comes, and fn(key, nil, why) for each that fails.
-- New means absent when the call began, including answers another process
-- caches while this call waits. Cached answers present at entry do not call fn.
-- @tparam string name
-- @tparam {string,...} keys
-- @tparam[opt] function fn
function M.ask_all(name, keys, fn)
  local s = M.services[name]
  if not s then return nil, "no service is called " .. name end
  local pending = {}
  for _, key in ipairs(keys) do
    if M.kept(name, key) == nil and not pending[key] then
      if not s.asking[key] then
        s.asking[key] = {}
        s.answers[key] = nil
        table.insert(s.queue, key)
      end
      table.insert(s.asking[key], taskman.self())
      pending[key] = s.asking[key]
    end
  end
  if not next(pending) then return true end
  start(s)
  while next(pending) do
    taskman.sleep(100,"metadata result: "..s.name)
    if not live(s) then
      for _, waiting in pairs(pending) do
        if not waiting.answer then failed(s, "the service's task ended before answering"); break end
      end
    end
    for key, waiting in pairs(pending) do
      local a = waiting.answer
      if a then
        pending[key] = nil
        if fn then
          if a[1] == nil then fn(key, nil, a[2]) else fn(key, a[1]) end
        end
      end
    end
  end
  return true
end

return M
