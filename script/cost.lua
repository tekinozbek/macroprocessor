-- How much script time each processor costs: shown in the Debug pane, and
-- listed by /macroprocessor-stats.
--
-- Measuring is off unless someone looks: a processor is timed only while its
-- editor is open, or while /macroprocessor-stats is sampling. When nobody
-- looks, on_tick pays a few table lookups per tick.
--
-- Time comes from LuaProfiler, which Lua cannot read (it differs between
-- machines): it can only be shown, inside a localised string. The profilers
-- live in this file's tables, not in storage (they can't be saved), and are
-- made again on demand after a load. Everything that decides what happens,
-- such as the step counts and the ranking, is kept in storage, so every
-- multiplayer client does the same.

local M = {}

M.WINDOW = 60          -- ticks averaged for the Debug pane's readout
M.STATS_TICKS = 300    -- default sample length for /macroprocessor-stats
M.STATS_MAX = 300 * 60 -- longest sample allowed (5 minutes)
M.TOP = 10             -- processors listed by /macroprocessor-stats

local timer             -- one running clock, reset around each processor
local acc = {}          -- unit -> profiler: time in the current pane window
local last = {}         -- unit -> profiler: average time per tick, last window
local sample = {}       -- unit -> profiler: time in the /macroprocessor-stats sample
-- How many ticks the profilers of acc and sample have timed. After a load, that is less than the
-- window or the sample. Local like them, so only the shown times may depend on it.
local acc_ticks = {}    -- unit -> ticks
local sample_ticks = 0

local function profiler()
  return helpers.create_profiler(true)
end

local data

local function get(t, unit)
  local p = t[unit]
  if not p then p = profiler(); t[unit] = p end
  return p
end

-- storage.cost = { steps = {unit -> steps this window}, per_tick = {unit -> avg},
--   ready = {unit -> true}, begun = {unit -> tick first timed},
--   stats = nil | { player, ticks, start, steps = {unit -> n} } }
function M.init()
  storage.cost = storage.cost or {}
  local c = storage.cost
  c.steps, c.per_tick, c.ready, c.begun = c.steps or {}, c.per_tick or {}, c.ready or {}, c.begun or {}
  return c
end

-- storage.cost, set up on first use: a save from before this file, loaded by
-- the same mod version, gets no on_configuration_changed to set it up.
data = function()
  return storage.cost or M.init()
end

-- The processors to time this tick: a set of unit numbers, or nil for none.
function M.watched(now)
  local c = data()
  if not c.stats and next(storage.open_guis) == nil and next(c.begun) == nil and next(c.ready) == nil then return nil end
  local w = {}
  for _, unit in pairs(storage.open_guis) do w[unit] = true end
  -- editors closed: drop what was measured, also a window that hasn't ended
  for unit in pairs(c.begun) do
    if not w[unit] then M.forget(unit) end
  end
  for unit in pairs(c.ready) do
    if not w[unit] then M.forget(unit) end
  end
  if next(w) == nil and not c.stats then return nil end
  return w, c.stats ~= nil
end

function M.start()
  if not timer then timer = profiler() end
  timer.reset()
end

-- Records one processor's tick: `steps` program steps, the time since start().
function M.stop(unit, steps, pane, stats)
  timer.stop()
  if pane then
    local c = data()
    get(acc, unit).add(timer)
    acc_ticks[unit] = (acc_ticks[unit] or 0) + 1
    c.steps[unit] = (c.steps[unit] or 0) + steps
    if not c.begun[unit] then c.begun[unit] = game.tick end
  end
  if stats then
    get(sample, unit).add(timer)
    local s = data().stats.steps
    s[unit] = (s[unit] or 0) + steps
  end
end

-- Every WINDOW ticks: turn the watched processors' totals into averages.
-- A window that began part way (the editor was just opened) is thrown away.
function M.end_window(watched, now)
  local c = data()
  c.ended = now
  for unit in pairs(watched) do
    local begun = c.begun[unit]
    if begun and now - begun >= M.WINDOW - 1 then
      local p = get(acc, unit)
      p.divide(acc_ticks[unit] or 1)
      last[unit] = p
      c.per_tick[unit] = (c.steps[unit] or 0) / M.WINDOW
      c.ready[unit] = true
    end
    acc[unit], acc_ticks[unit] = profiler(), nil
    c.steps[unit] = nil
    c.begun[unit] = begun and now + 1 or nil
  end
  for unit in pairs(c.ready) do -- editors closed since
    if not watched[unit] then M.forget(unit) end
  end
end

-- Forget a processor (removed, or its editor closed).
function M.forget(unit)
  local c = data()
  c.steps[unit], c.per_tick[unit], c.ready[unit], c.begun[unit] = nil, nil, nil, nil
  acc[unit], last[unit], acc_ticks[unit] = nil, nil, nil
end

-- The Debug pane's readout: nil while the first window is still being measured,
-- else steps per tick, a localised string with the time per tick, and the tick when they were measured.
function M.readout(unit)
  local c = data()
  if not c.ready[unit] then return nil end
  if not last[unit] and acc_ticks[unit] then -- the game was just loaded: the time since then
    local p = profiler()
    p.add(acc[unit])
    p.divide(acc_ticks[unit])
    return c.per_tick[unit] or 0, { "", p }, c.ended or 0
  end
  return c.per_tick[unit] or 0, { "", get(last, unit) }, c.ended or 0
end

---------------------------------------------------------------------------
-- /macroprocessor-stats
---------------------------------------------------------------------------

function M.start_stats(player, ticks, now)
  local c = data()
  if c.stats then return false end
  c.stats = { player = player.index, ticks = ticks, start = now, steps = {} }
  sample, sample_ticks = {}, 0
  return true
end

-- Called each tick while sampling; prints the ranking when the sample is done.
function M.tick_stats(now, processors, describe)
  local c = data()
  local st = c.stats
  if not st then return end
  sample_ticks = sample_ticks + 1
  if now - st.start < st.ticks then return end
  c.stats = nil
  local player = game.get_player(st.player)
  if not (player and player.valid) then sample = {} return end
  -- the list shows where processors are and what they run, so only admins see those of other forces
  local all, force = player.admin, player.force.index
  local rows = {}
  for unit, proc in pairs(processors) do
    if proc.entity and proc.entity.valid and (all or proc.entity.force.index == force) then
      rows[#rows + 1] = { unit = unit, proc = proc, steps = st.steps[unit] or 0 }
    end
  end
  -- Ranked by program steps: Lua can't read the times to sort by them (they
  -- differ between machines). Steps track the work a program does, though
  -- reading and writing many signals costs time that steps don't show.
  table.sort(rows, function(a, b)
    if a.steps ~= b.steps then return a.steps > b.steps end
    return a.unit < b.unit
  end)
  local total = profiler()
  for _, r in ipairs(rows) do total.add(get(sample, r.unit)) end
  total.divide(sample_ticks)
  player.print({ "", "Macroprocessor stats over ", tostring(st.ticks), " ticks, ", tostring(#rows),
    all and " processors" or " processors of your force", ". Script time per tick for all of them: ", total })
  for i = 1, math.min(M.TOP, #rows) do
    local r = rows[i]
    local p = get(sample, r.unit)
    p.divide(sample_ticks)
    player.print({ "", tostring(i), ". ", describe(r.unit, r.proc), ": ",
      string.format("%.1f", r.steps / st.ticks), " steps per tick. ", p })
  end
  if #rows > M.TOP then player.print("(" .. (#rows - M.TOP) .. " more not listed)") end
  sample = {}
end

return M
