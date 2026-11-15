--- Coordinates local-first proposal operations independently of review loading.
-- Operation state belongs to the Lua thread. Work yields between books and
-- publishes group progress. Datasets cover the captured scope once; services
-- use their own request batching and pacing, independent of loaded review groups.
-- @library lulib._generation
local wit = require "wit"
local M = {}
local latest, lookups, serial = {}, {}, 0

local function copy(value)
  if type(value) ~= "table" then return value end
  local out = {}; for key, item in pairs(value) do out[key] = copy(item) end; return out
end
local function changed(book) evman.post("proposed", book and { book = book } or {}) end
local function active(id)
  for _, task in ipairs(taskman.tasks()) do if task.id == id then return true end end
  return false
end
local function describe(run)
  if run.error then return "Proposal generation failed: " .. run.error end
  if run.cancelled then return "Proposal generation cancelled." end
  local ready, failed, waiting, source_failed = 0, 0, 0, 0
  for _, book in ipairs(run.ids) do
    local state = run.books[book]
    if state.local_error then failed = failed + 1 elseif state.local_ready then ready = ready + 1 end
    for _, outcome in pairs(state.sources) do
      if outcome == "pending" then waiting = waiting + 1
      elseif outcome == "failed" then source_failed = source_failed + 1 end
    end
  end
  local text = ("Local proposals ready: %d of %d books"):format(ready, #run.ids)
  if failed > 0 then text = text .. ("; %d failed"):format(failed) end
  if not run.first_ready then text = text .. "; preparing local proposals"
  elseif not run.sources_done then text = text .. "; reading local sources"
  elseif waiting > 0 then text = text .. ("; %d source lookup%s pending"):format(waiting, waiting == 1 and "" or "s")
  else text = text .. "; requested sources settled" end
  if source_failed > 0 then text = text .. ("; %d source lookup%s failed"):format(source_failed, source_failed == 1 and "" or "s") end
  return text .. "."
end

--- The latest operation for a review, including its captured scope and per-book state.
-- @tparam integer review
-- @treturn table|nil operation; nil when the review has no operation in this session
function M.get(review) return latest[review] end

--- A lightweight progress sentence for an open review.
-- @tparam integer review
-- @treturn string|nil current operation summary
function M.summary(review)
  local extra = lookups[review]
  if extra and not extra.cancelled and not extra.done then return "Retrieving additional review sources." end
  local run = latest[review]; return run and describe(run)
end

--- A detached progress snapshot for inspection and user-facing summaries.
-- @tparam integer review
-- @treturn table|nil snapshot with id, review, prepared, total, books and status
function M.status(review)
  local run = latest[review]
  if not run then return nil end
  return { id = run.id, review = review,
    prepared = run.prepared, total = #run.ids, status = describe(run), cancelled = run.cancelled,
    books = copy(run.books) }
end

local function wake(run)
  for _, id in pairs(run.tasks) do taskman.wake(id) end
end

--- One book's background readiness, independent of whether its fields are expanded.
-- @tparam integer review
-- @tparam integer book
-- @treturn table|nil pending, failed and cancelled flags; nil without an operation
function M.book_status(review, book)
  local run = latest[review]
  local state = run and run.books[book]
  local extra = lookups[review]
  local additional = extra and extra.books[book]
  if not state and not additional then return nil end
  local pending, failed = false, false
  if state then
    pending = not run.cancelled and ((not state.local_ready and not state.local_error) or not run.sources_done
      or state.refreshing or state.dirty and state.local_ready)
    failed = state.local_error ~= nil or run.error ~= nil
    for _, outcome in pairs(state.sources) do
      pending = pending or not run.cancelled and outcome == "pending"
      failed = failed or outcome == "failed"
    end
  end
  local extra_pending = additional and not extra.cancelled and not extra.done
  return { pending = not not (pending or extra_pending), failed = failed or additional and not not (extra.error or extra.failed[book]) or false,
    cancelled = not extra_pending and (state and run.cancelled or additional and extra.cancelled) or false }
end

--- Stops this operation's tasks; shared service workers remain available to other callers.
-- Closing a review panel does not cancel its operation.
-- @tparam integer review
function M.cancel(review)
  for _, run in pairs { latest[review], lookups[review] } do
    run.cancelled = true
    for id in pairs(run.owned) do if id ~= taskman.self() then taskman.cancel(id) end end
  end
  changed()
end

local function spawn(run, label, fn)
  local id
  id = taskman.spawn_named(("Review %d: %s"):format(run.review,label),function()
    local cleanup <close> = setmetatable({}, { __close = function(_, err)
      run.owned[id], run.tasks[label] = nil, nil
      if err and not run.cancelled then
        run.error = tostring(err)
        if latest[run.review] == run then M.cancel(run.review) end
      end
      changed()
    end })
    if run.cancelled then return end
    fn()
  end)
  run.owned[id], run.tasks[label] = true, id
  return id
end

--- Adds sources to an existing review without replacing its scope or choices.
-- Progress survives closing/reopening the panel. Cancel stops these owned tasks too.
-- @tparam integer review
-- @tparam table ids captured books to enrich
-- @tparam[opt] table options services set, online permission, and title lookup choice
-- @treturn boolean false when an additional lookup is already active
function M.enrich(review, ids, options)
  local previous = lookups[review]
  if previous and not previous.done and not previous.cancelled then return false end
  local extra = { review = review, ids = {}, books = {}, owned = {}, tasks = {}, of = {}, failed = {} }
  for _, book in ipairs(ids) do extra.ids[#extra.ids + 1] = book; extra.books[book] = true end
  local settings = wit.context(review) or require("lulib._propose").settings()
  if options then
    settings=copy(settings)
    settings.services=options.services
    settings.online,settings.titles=options.online,options.titles
    wit.filter_sources(review,settings.services)
    wit.context(review,settings)
  end
  settings.append, settings.evidence = true, true
  lookups[review] = extra; changed()
  spawn(extra, "additional sources", function()
    local cleanup <close> = setmetatable({}, { __close = function() extra.done = true end })
    require("net").enrich_many(extra.ids, { review = review, offline = settings.online==false, titles = settings.titles,
      services = settings.services,
      on_keys = function(book, keys)
        for _, key in ipairs(keys) do
          local identity = key.service .. "\0" .. key.key
          extra.of[identity] = extra.of[identity] or {}; extra.of[identity][book] = true
        end
      end,
      on_result = function(service, key, _, why)
        if why then for book in pairs(extra.of[service .. "\0" .. key] or {}) do extra.failed[book] = true end end
      end })
    for _, book in ipairs(extra.ids) do
      require("lulib._propose").propose(book, settings, review)
      taskman.yield()
    end
  end)
  return true
end

local function refresh(run, book)
  local state = run.books[book]
  state.dirty = true
  if state.refreshing or not state.local_ready or run.cancelled then return end
  state.refreshing = true
  spawn(run, "source:" .. book, function()
    local cleanup <close> = setmetatable({}, { __close = function() state.refreshing = false end })
    while state.dirty and not run.cancelled do
      state.dirty = false
      local w = copy(run.settings); w.append = true
      require("lulib._propose").propose(book, w, run.review)
      state.updated = os.time()
    end
  end)
end

--- Routes late sources through the operation's captured settings.
-- Unprepared books retain the cached answer until their local group is prepared.
-- @tparam integer review
-- @tparam integer book
-- @treturn boolean true when an operation owns this book's refresh policy
function M.source(review, book)
  local run = latest[review]
  if not run or not run.books[book] then return false end
  local extra = lookups[review]
  if run.cancelled and extra and extra.books[book] and not extra.cancelled and not extra.done then return false end
  if not run.cancelled then refresh(run, book) end
  return true
end

--- Captures a proposal operation without starting work, so its panel can open first.
-- @tparam {integer,...} ids captured book order
-- @tparam table settings generation choices
-- @tparam integer review destination
-- @tparam[opt] table o `{ accept= }`: optional threshold for empty fields,
-- guarded against explicit decisions
-- @treturn table operation passed to start and optionally to review.open
function M.new(ids, settings, review, o)
  o = o or {}
  local previous = latest[review]
  if previous or lookups[review] then M.cancel(review) end
  lookups[review] = nil
  serial = serial + 1
  local size = setman.get("propose_batch")
  assert(math.tointeger(size) and size > 0, "propose_batch must be a positive integer")
  local run = { id = serial, review = review, ids = {}, settings = copy(settings), size = size,
    prepared = 0, books = {}, owned = {}, tasks = {}, keys = {}, accept = o.accept,
    started = os.time(), previous = previous }
  run.settings.evidence = true
  for _, book in ipairs(ids) do
    if not run.books[book] then
      run.ids[#run.ids + 1] = book
      run.books[book] = { sources = {} }
    end
  end
  wit.begin(review, run.ids, run.settings.only)
  wit.filter_sources(review,run.settings.services)
  latest[review] = run
  wit.context(review, run.settings)
  changed()
  return run
end

local function result(run, name, key, answer, why)
  local service = require("net.service").services[name]
  local covers = service and service.how.covers
  for _, book in ipairs(run.of[name] and run.of[name][key] or {}) do
    local state = run.books[book]
    state.sources[name .. ":" .. key] = why and "failed" or answer and "found" or "missing"
    if why then state.source_errors = state.source_errors or {}; state.source_errors[name .. ":" .. key] = why end
    if covers and answer then state.sources[covers .. ":" .. key] = "covered" end
    changed(book)
  end
  run.source_results = (run.source_results or 0) + 1
  if run.source_results % run.size == 0 then changed() end
end

--- Starts local preparation after the review panel has been created.
-- Subsequent calls are harmless. Closing/reopening the view keeps this operation.
-- @tparam table run operation returned by new
function M.start(run)
  if run.started_tasks or run.cancelled then return end
  run.started_tasks = true
  spawn(run, "local", function()
    -- A replacement operation waits for its cancelled predecessor to release scope.
    while run.previous do
      local waiting = false
      for id in pairs(run.previous.owned) do waiting = waiting or active(id) end
      if not waiting then run.previous = nil else taskman.sleep(10,"previous proposal operation") end
    end
    for i, book in ipairs(run.ids) do
      if not wit.exists(run.review) then M.cancel(run.review); return end
      local state, revisions = run.books[book], {}
      for _, field in ipairs(wit.get(book, { review = run.review, deep = true })) do revisions[field.field] = field.revision end
      state.preparing = true; changed(book)
      local ok, why = pcall(require("lulib._propose").propose, book, run.settings, run.review)
      state.preparing, state.local_ready, state.local_error = false, ok, not ok and tostring(why) or nil
      run.prepared = i
      if ok and run.accept and run.accept > 0 then
        for _, field in ipairs(wit.get(book, { review = run.review })) do
          local candidate = field.proposed
          if candidate and not field.accepted and field.revision == (revisions[field.field] or 0)
              and (candidate.score or 0) >= run.accept and (wit.now(book, field.field) or "") == "" then
            wit.accept(candidate.id, nil, run.review)
          end
        end
      end
      if state.dirty then refresh(run, book) end
      if i == math.min(run.size, #run.ids) then run.first_ready = true; wake(run) end
      changed(book)
      if i % run.size == 0 then changed() end
      taskman.yield()
    end
    run.local_done, run.first_ready = true, true
    wake(run)
  end)
  spawn(run, "sources", function()
    while not run.first_ready do taskman.sleep(nil,"first local proposal group") end
    local net = require "net"
    run.of = {}
    net.enrich_many(run.ids, { offline = true, services = run.settings.services, titles = run.settings.titles,
      review = run.review,
      on_keys = function(book, keys)
        run.keys[book] = keys
        for _, item in ipairs(keys) do
          run.of[item.service] = run.of[item.service] or {}
          local of = run.of[item.service]
          of[item.key] = of[item.key] or {}; of[item.key][#of[item.key] + 1] = book
          run.books[book].sources[item.service .. ":" .. item.key] = "pending"
        end
      end,
      on_result = function(...) result(run, ...) end })
    run.sources_done = true; changed()
    if not run.settings.online then
      for _, state in pairs(run.books) do
        for key, outcome in pairs(state.sources) do if outcome == "pending" then state.sources[key] = "not requested" end end
      end
      return
    end
    net.enrich_many(run.ids, { review = run.review, keys = run.keys, skip_datasets = true,
      titles = run.settings.titles, services = run.settings.services,
      on_result = function(...) result(run, ...) end })
    run.network_done = true; changed()
  end)
end

return M
