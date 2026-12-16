-- Entity lifecycle, VM scheduling and the editor GUI.
--
-- storage.processors[unit_number] = {
--   lib_name = string|nil,      -- library program this processor is linked to (editor header)
--   entity = LuaEntity,         -- main macroprocessor
--   out_red, out_green = LuaEntity, -- hidden constant combinators, one per output wire
--   source = string,            -- program text (see docs/language-spec.md)
--   vm     = table|nil,         -- compiled program + VM state (script/vm.lua)
--   compile_error = string|nil,
--   imports = { [name] = source }|nil, -- library programs the program imported (compiled in)
--   import_error = string|nil,  -- a library save its program didn't compile with (still runs the old code)
--   no_power = bool,
-- }
-- storage.open_guis[player_index] = unit_number

local compiler = require("script.compiler")
local vm_mod = require("script.vm")
local signals = require("script.signals")
local gui = require("script.gui")
local int32 = require("script.int32")
local library = require("script.library")
local cost = require("script.cost")

local MAIN = "macroprocessor"
local OUTPUT = "macroprocessor-output"
local TAG = "macroprocessor_source"
local TAG_STOPPED = "macroprocessor_stopped" -- true when the program was not running
local TAG_LIB = "macroprocessor_library" -- name of the library program it was loaded from / saved to
local TAG_IMPORTS = "macroprocessor_imports" -- { [name] = source }: the library programs it imports
local GUI_REFRESH_TICKS = 10

local W = defines.wire_connector_id

-- Per-processor host tables (see make_host), by unit number. Not in storage: they hold functions.
-- They are rebuilt on demand after a load and only wrap the entity, so every client acts the same.
local hosts = {}

local function init_storage()
  storage.processors = storage.processors or {}
  storage.by_registration = storage.by_registration or {}
  storage.open_guis = storage.open_guis or {}
  library.init()
  cost.init()
end

---------------------------------------------------------------------------
-- Output
---------------------------------------------------------------------------

local function write_wire(proc, output, values, out_signals)
  if not (output and output.valid) then return end
  local cb = output.get_or_create_control_behavior()
  local section = cb.get_section(1) or cb.add_section()
  if not section then return end
  local filters = {}
  for key, value in pairs(values) do
    local s = out_signals[key]
    if s then filters[#filters + 1] = {
      value = { type = s.type, name = s.name, quality = s.quality, comparator = "=" },
      min = value,
    } end
  end
  local ok, e = pcall(function() section.filters = filters end)
  local vm = proc.vm
  if not ok and vm and vm.status ~= "error" then
    vm.status = "error"
    vm.error = "could not set outputs: " .. tostring(e)
    vm_mod.log(vm, vm_mod.stamp(game.tick) .. " error: " .. vm.error)
  end
  return #filters
end

-- Returns how many signals were written.
local function write_outputs(proc, outputs, out_signals)
  return write_wire(proc, proc.out_red, outputs.red, out_signals) or 0,
    write_wire(proc, proc.out_green, outputs.green, out_signals) or 0
end

-- The engine rewrites a wire's whole output section when any of its signals
-- changed. Large outputs pay for that: 1 step per 16 signals written, taken
-- from the next tick's budget.
local function flush(proc)
  local vm = proc.vm
  if vm then
    if vm.dirty then
      local nr, ng = write_outputs(proc, vm.outputs, vm.out_signals)
      vm.dirty = false
      local cost = math.floor((nr + ng) / 16)
      if cost > 0 then vm.debt = (vm.debt or 0) + cost end
    end
  end
end

local function clear_outputs(proc)
  write_outputs(proc, { red = {}, green = {} }, {})
end

---------------------------------------------------------------------------
-- Program control
---------------------------------------------------------------------------

local function compile(source, opts)
  return compiler.compile(source or "", signals.resolve, opts)
end

-- Where `import` finds programs (compiler opts.modules). A processor keeps the
-- imported text it was compiled with (proc.imports), so it never needs the
-- library to run, to be rebuilt from a blueprint, or after a mod update.
local function from_library(force_index)
  return function(name)
    local entry = library.get(force_index, name)
    return entry and entry.source
  end
end

-- Programs from a saved set ({ [name] = source }, e.g. blueprint tags), then from `fallback`.
local function from_saved(imports, fallback)
  return function(name)
    local s = type(imports) == "table" and imports[name]
    if type(s) == "string" then return s end
    return fallback and fallback(name)
  end
end

-- The library first, then a saved set: for programs built from a blueprint or copied,
-- so they use the force's current version and still work where the library lacks it.
local function library_then(force_index, imports)
  local lib, saved = from_library(force_index), from_saved(imports)
  return function(name) return lib(name) or saved(name) end
end

local function force_of(proc)
  return proc.entity and proc.entity.valid and proc.entity.force.index or nil
end

-- The console is kept across Run / Stop / compile errors; only cls() or the
-- Clear output button empties it.
-- run = false loads the program stopped (restoring a stopped processor).
-- modules: where imports come from (default: the force's library).
local function start_program(proc, source, run, modules)
  proc.source = source
  proc.draft = nil
  proc.compile_error = nil
  proc.import_error = nil
  local lines = gui.console_lines(proc)
  local force = force_of(proc)
  local prog, err = compile(source, { modules = modules or (force and from_library(force)) })
  proc.imports = prog and prog.imports or nil
  if not prog then
    proc.vm = nil
    proc.console = lines
    proc.compile_error = err
    clear_outputs(proc)
    return
  end
  proc.vm = vm_mod.new(prog)
  proc.vm.log = lines
  proc.console = nil
  if run == false then
    proc.vm.status = "halted"
    proc.vm.stopped = true
  else
    vm_mod.log(proc.vm, vm_mod.stamp(game.tick) .. " started")
  end
  clear_outputs(proc)
end

-- Running or waiting, and not paused.
local function is_running(proc)
  local vm = proc and proc.vm
  return vm ~= nil and not vm.paused and (vm.status == "running" or vm.status == "waiting")
end

local function is_paused(proc)
  return proc and proc.vm and proc.vm.paused or false
end

-- The compiled program a VM was made from, to make a fresh VM of it.
local function program_of(vm)
  return { version = vm.version, code = vm.code, lines = vm.lines, consts = vm.consts,
    var_names = vm.var_names, functions = vm.functions, main_end = vm.main_end, uses_refs = vm.refs,
    modules = vm.modules }
end

-- Stop: end the program and rewind it to the top (variables and outputs
-- cleared), keeping the console. Run then starts it from the top.
local function stop_program(proc, why)
  local vm = proc.vm
  if vm then
    if vm.paused or vm.status == "running" or vm.status == "waiting" then
      vm_mod.log(vm, vm_mod.stamp(game.tick) .. " stopped" .. (why or ""))
    end
    local fresh = vm_mod.new(program_of(vm))
    fresh.log = vm.log
    fresh.status = "halted"
    fresh.stopped = true
    fresh.dirty = false
    fresh.outputs, fresh.out_signals = { red = {}, green = {} }, {}
    proc.vm = fresh
  end
  clear_outputs(proc)
end

-- Pause: freeze where it is; outputs stay. Returns true if it paused.
local function pause_program(proc, why)
  local vm = proc.vm
  if not (vm and vm_mod.pause(vm, game.tick)) then return false end
  vm_mod.log(vm, vm_mod.stamp(game.tick) .. " paused" .. (why or ""))
  return true
end

local function resume_program(proc, why)
  local vm = proc.vm
  if not (vm and vm_mod.resume(vm, game.tick)) then return false end
  vm_mod.log(vm, vm_mod.stamp(game.tick) .. " resumed" .. (why or ""))
  return true
end

local function deep_equal(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return a == b end
  for k, v in pairs(a) do
    if not deep_equal(v, b[k]) then return false end
  end
  for k in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end

-- After a mod update: recompile from source (imports from the text it was
-- compiled with). Keep running state if the compiled program is identical,
-- otherwise restart it.
local function recompile_after_update(proc)
  if not proc.vm and not proc.compile_error then return end
  local force = force_of(proc)
  local prog, err = compile(proc.source, { modules = from_saved(proc.imports, force and from_library(force)) })
  if not prog then
    proc.console = gui.console_lines(proc) -- keep the console
    proc.vm = nil
    proc.compile_error = err
    clear_outputs(proc)
    return
  end
  proc.compile_error = nil
  proc.imports = prog.imports
  local vm = proc.vm
  if vm and vm.version == prog.version and deep_equal(vm.code, prog.code) and deep_equal(vm.consts, prog.consts) then
    -- same bytecode: keep running, but take the new line numbers and names (errors and the
    -- Debug pane use them)
    vm.lines, vm.functions, vm.var_names, vm.main_end = prog.lines, prog.functions, prog.var_names, prog.main_end
    vm.modules = prog.modules
    return
  end
  local was_running = vm and not vm.paused and (vm.status == "running" or vm.status == "waiting")
  proc.vm = vm_mod.new(prog)
  if vm then proc.vm.log = vm.log end -- keep the console
  if not was_running then
    proc.vm.status = "halted"
    proc.vm.stopped = true
  end
  vm_mod.log(proc.vm, vm_mod.stamp(game.tick) .. " program reloaded after mod update")
  clear_outputs(proc)
end

---------------------------------------------------------------------------
-- Entity lifecycle
---------------------------------------------------------------------------

local function make_output(main, main_connector, out_connector)
  local output = main.surface.create_entity({
    name = OUTPUT,
    position = main.position,
    force = main.force,
    create_build_effect_smoke = false,
  })
  output.destructible = false
  main.get_wire_connector(main_connector, true)
    .connect_to(output.get_wire_connector(out_connector, true), false, defines.wire_origin.script)
  return output
end

-- One hidden constant combinator per output wire, so red and green can differ.
-- Also migrates processors from 0.1.0, which had a single one wired to both.
local function ensure_outputs(proc)
  local main = proc.entity
  if not (main and main.valid) then return end
  if proc.output then
    if proc.output.valid then proc.output.destroy() end
    proc.output = nil
  end
  if not (proc.out_red and proc.out_red.valid) then
    proc.out_red = make_output(main, W.combinator_output_red, W.circuit_red)
  end
  if not (proc.out_green and proc.out_green.valid) then
    proc.out_green = make_output(main, W.combinator_output_green, W.circuit_green)
  end
end

-- Programs of removed processors, by position. Used only for the ghosts that
-- death and undo create, never for ghosts a player places later.
local REMEMBER_TICKS = 60 * 60 * 60

local function pos_key(surface_index, position)
  return surface_index .. ":" .. position.x .. "," .. position.y
end

local function remember_removed(entity)
  local proc = storage.processors[entity.unit_number]
  if not (proc and proc.source and proc.source ~= "") then return nil end
  storage.removed = storage.removed or {}
  for k, r in pairs(storage.removed) do
    if game.tick - r.tick > REMEMBER_TICKS then storage.removed[k] = nil end
  end
  local stopped = not is_running(proc)
  storage.removed[pos_key(entity.surface_index, entity.position)] = { source = proc.source, stopped = stopped,
    lib = proc.lib_name, imports = proc.imports, tick = game.tick }
  return proc.source, stopped, proc.lib_name, proc.imports
end

local function remembered(surface_index, position)
  local r = storage.removed and storage.removed[pos_key(surface_index, position)]
  if r and game.tick - r.tick <= REMEMBER_TICKS then return r.source, r.stopped, r.lib, r.imports end
end

local function tag_ghost(ghost, source, stopped, lib, imports)
  if not (ghost and ghost.valid and source) then return end
  local tags = ghost.tags or {}
  if tags[TAG] then return end
  tags[TAG] = source
  tags[TAG_STOPPED] = stopped or nil
  tags[TAG_LIB] = lib
  tags[TAG_IMPORTS] = imports
  ghost.tags = tags
end

-- Starts tracking a processor (empty program). Also used for one that another
-- mod created without raising an event, the first time someone opens it.
local function register(entity)
  local reg = script.register_on_object_destroyed(entity)
  storage.by_registration[reg] = entity.unit_number
  local proc = {
    entity = entity,
    source = "",
    vm = nil,
    -- control signals already on the wire when it's built, copied or undone aren't edges
    ctl = { prime = true },
  }
  storage.processors[entity.unit_number] = proc
  ensure_outputs(proc)
  return proc
end

local function on_built(event)
  local entity = event.entity or event.destination
  if not (entity and entity.valid) then return end
  if entity.name == OUTPUT then
    -- clone_area copies the hidden outputs too; the cloned processor makes its own
    if event.source then entity.destroy() end
    return
  end
  if entity.name ~= MAIN then return end

  local proc = register(entity)

  local source = event.tags and event.tags[TAG]
  local stopped = event.tags and event.tags[TAG_STOPPED]
  local lib = event.tags and event.tags[TAG_LIB]
  local imports = event.tags and event.tags[TAG_IMPORTS]
  if event.source and event.source.valid then
    local src_proc = storage.processors[event.source.unit_number]
    source = src_proc and src_proc.source
    stopped = not is_running(src_proc)
    lib = src_proc and src_proc.lib_name
    imports = src_proc and src_proc.imports
  end
  if type(source) == "string" and source ~= "" then
    start_program(proc, source, not stopped, library_then(entity.force.index, imports))
  end
  if type(lib) == "string" then proc.lib_name = lib end -- checked against the library when opened
end

local function on_destroyed(event)
  local unit = storage.by_registration[event.registration_number]
  if not unit then return end
  storage.by_registration[event.registration_number] = nil
  local proc = storage.processors[unit]
  storage.processors[unit] = nil
  hosts[unit] = nil
  cost.forget(unit)
  if proc then
    for _, field in ipairs({ "output", "out_red", "out_green" }) do
      local e = proc[field]
      if e and e.valid then e.destroy() end
    end
  end
  for player_index, u in pairs(storage.open_guis) do
    if u == unit then
      local player = game.get_player(player_index)
      if player then gui.close(player) end
    end
  end
end

local function on_entity_died(event)
  local entity = event.entity
  if entity and entity.valid and entity.name == MAIN then remember_removed(entity) end
end

local function on_post_entity_died(event)
  if event.prototype and event.prototype.name == MAIN and event.ghost then
    tag_ghost(event.ghost, remembered(event.surface_index, event.position))
  end
end

-- Mined by a player: also tag the undo action so undo rebuilds the program.
local function on_mined(event)
  local entity = event.entity
  if not (entity and entity.valid and entity.name == MAIN) then return end
  local source, stopped, lib, imports = remember_removed(entity)
  if not (source and event.player_index) then return end
  local player = game.get_player(event.player_index)
  local pos = entity.position
  pcall(function()
    local stack = player.undo_redo_stack
    if stack.get_undo_item_count() == 0 then return end
    for ai, action in ipairs(stack.get_undo_item(1)) do
      local t = action.target
      if action.type == "removed-entity" and t and t.name == MAIN and t.position
          and math.abs(t.position.x - pos.x) < 0.01 and math.abs(t.position.y - pos.y) < 0.01 then
        stack.set_undo_tag(1, ai, TAG, source)
        if stopped then stack.set_undo_tag(1, ai, TAG_STOPPED, true) end
        if lib then stack.set_undo_tag(1, ai, TAG_LIB, lib) end
        if imports then stack.set_undo_tag(1, ai, TAG_IMPORTS, imports) end
      end
    end
  end)
end

-- Undo of a mined processor: give the ghost it recreates the program (if the
-- undo tag set in on_mined didn't already).
local function on_undo_applied(event)
  for _, action in pairs(event.actions or {}) do
    local t = action.target
    if action.type == "removed-entity" and t and t.name == MAIN and t.position then
      local surface = game.get_surface(action.surface_index or 1)
      if surface then
        for _, ghost in pairs(surface.find_entities_filtered({ ghost_name = MAIN, position = t.position, radius = 0.5 })) do
          tag_ghost(ghost, remembered(surface.index, ghost.position))
        end
      end
    end
  end
end

local function on_player_removed(event)
  local i = event.player_index
  storage.open_guis[i] = nil
  for _, key in ipairs({ "editor_prev", "console_follow", "pending_scroll", "pending_editor_scroll" }) do
    if storage[key] then storage[key][i] = nil end
  end
end

local function on_settings_pasted(event)
  local src, dst = event.source, event.destination
  if dst.valid and dst.name == MAIN and not (src.valid and src.name == MAIN) then
    -- pasted from a vanilla arithmetic combinator (the same entity type): the game has copied
    -- its arithmetic onto the processor's hidden logic, which would add its own output signal.
    -- Clear it back to no operation; the program is left alone.
    pcall(function()
      local cb = dst.get_control_behavior()
      if cb then cb.parameters = {} end
    end)
    return
  end
  if not (src.valid and dst.valid and src.name == MAIN and dst.name == MAIN) then return end
  local sp, dp = storage.processors[src.unit_number], storage.processors[dst.unit_number]
  if sp and dp then
    start_program(dp, sp.source, is_running(sp), library_then(dst.force.index, sp.imports))
    dp.lib_name = sp.lib_name
  end
end

local function on_setup_blueprint(event)
  local ok, mapping = pcall(function() return event.mapping.get() end)
  if not ok or not mapping then return end
  local bp = event.stack or event.record
  if not bp then
    local player = game.get_player(event.player_index)
    if player.blueprint_to_setup and player.blueprint_to_setup.valid_for_read then
      bp = player.blueprint_to_setup
    elseif player.cursor_stack and player.cursor_stack.valid_for_read and player.cursor_stack.is_blueprint then
      bp = player.cursor_stack
    end
  end
  if not bp then return end
  for index, entity in pairs(mapping) do
    if entity.valid and entity.name == MAIN then
      local proc = storage.processors[entity.unit_number]
      if proc and proc.source ~= "" then
        pcall(bp.set_blueprint_entity_tag, index, TAG, proc.source)
        if not is_running(proc) then pcall(bp.set_blueprint_entity_tag, index, TAG_STOPPED, true) end
        if proc.lib_name then pcall(bp.set_blueprint_entity_tag, index, TAG_LIB, proc.lib_name) end
        if proc.imports then pcall(bp.set_blueprint_entity_tag, index, TAG_IMPORTS, proc.imports) end
      end
    end
  end
end

---------------------------------------------------------------------------
-- Tick
---------------------------------------------------------------------------

-- Circuit control signals, handled by the engine before the program runs.
local CONTROL = { ["macroprocessor-run"] = true, ["macroprocessor-pause"] = true, ["macroprocessor-stop"] = true,
  ["macroprocessor-reset"] = true }
local CTL_RUN = { type = "virtual", name = "macroprocessor-run" }
local CTL_PAUSE = { type = "virtual", name = "macroprocessor-pause" }
local CTL_STOP = { type = "virtual", name = "macroprocessor-stop" }
local CTL_RESET = { type = "virtual", name = "macroprocessor-reset" }

-- Whole-wire reads leave out the control signals (so `output = input` doesn't pass them on).
local function without_control(entries)
  if not entries then return entries end
  for i = #entries, 1, -1 do
    local sig = entries[i].signal
    if sig.type == "virtual" and CONTROL[sig.name] then table.remove(entries, i) end
  end
  return entries
end

local function make_host(entity)
  return {
    read = function(wire, signal)
      if wire == "red" then
        return entity.get_signal(signal, W.combinator_input_red)
      elseif wire == "green" then
        return entity.get_signal(signal, W.combinator_input_green)
      end
      return int32.wrap(entity.get_signal(signal, W.combinator_input_red, W.combinator_input_green))
    end,
    read_all = function(wire)
      if wire == "red" then
        return without_control(entity.get_signals(W.combinator_input_red))
      elseif wire == "green" then
        return without_control(entity.get_signals(W.combinator_input_green))
      end
      return without_control(entity.get_signals(W.combinator_input_red, W.combinator_input_green))
    end,
    full_power = function()
      local st = entity.status
      return st ~= defines.entity_status.no_power and st ~= defines.entity_status.low_power
    end,
    resolve = signals.resolve,
    signal_name = signals.name_of,
    tick = function() return game.tick end,
    rng_salt = function() return entity.unit_number end, -- random's default seed differs per processor
  }
end

local function get_host(unit, entity)
  local h = hosts[unit]
  if not h then
    h = make_host(entity)
    hosts[unit] = h
  end
  return h
end

local function restart_by_circuit(proc, what)
  local draft = proc.draft -- keep unsaved editor text
  local vm = proc.vm
  if vm then
    -- proc.vm was compiled from proc.source: a fresh VM of it, without compiling again
    -- (a pulsing reset signal would otherwise recompile on every pulse)
    local fresh = vm_mod.new(program_of(vm))
    fresh.log = vm.log
    fresh.status, fresh.stopped = "halted", true
    proc.vm = fresh
    clear_outputs(proc)
  else
    local force = force_of(proc)
    start_program(proc, proc.source, false, from_saved(proc.imports, force and from_library(force)))
  end
  proc.draft = draft
  if proc.vm then
    proc.vm.status = "running"
    vm_mod.log(proc.vm, vm_mod.stamp(game.tick) .. " " .. what .. " by circuit")
  end
end

-- Run / pause / stop / reset from the circuit: each acts on the tick its signal
-- turns non-zero (holding it does nothing more). When several turn on in the
-- same tick, only the strongest acts: reset, then stop, then pause, then run.
-- A processor's first tick after it's built only records what is on the wire.
local function circuit_control(proc, entity)
  local prev = proc.ctl or {}
  if not (entity.get_circuit_network(W.combinator_input_red) or entity.get_circuit_network(W.combinator_input_green)) then
    proc.ctl = nil -- no input wire: skip the three signal reads
    return
  end
  local r, g = W.combinator_input_red, W.combinator_input_green
  local run = entity.get_signal(CTL_RUN, r, g) ~= 0
  local pause = entity.get_signal(CTL_PAUSE, r, g) ~= 0
  local stop = entity.get_signal(CTL_STOP, r, g) ~= 0
  local reset = entity.get_signal(CTL_RESET, r, g) ~= 0
  proc.ctl = (run or pause or stop or reset) and { run = run, pause = pause, stop = stop, reset = reset } or nil
  if prev.prime then return end
  if reset and not prev.reset then
    restart_by_circuit(proc, "reset")
  elseif stop and not prev.stop then
    stop_program(proc, " by circuit") -- like the Stop button: also clears a halted program's outputs
  elseif pause and not prev.pause then
    pause_program(proc, " by circuit")
  elseif run and not prev.run then
    if is_paused(proc) then
      resume_program(proc, " by circuit")
    elseif not is_running(proc) then
      restart_by_circuit(proc, "started")
    end
  end
end

-- Returns the number of program steps run.
local function step(proc, unit, entity, now, budget)
  local vm = proc.vm
  if not vm or vm.paused or (vm.status ~= "running" and vm.status ~= "waiting") then return 0 end
  proc.no_power = entity.status == defines.entity_status.no_power
  if proc.no_power then
    vm_mod.unpowered(vm)
    return 0
  end
  -- asleep in wait(n) with no wait_until timeout to watch: nothing to do until wake_tick
  if vm.status == "waiting" and not vm.wait and vm.wake_tick and now < vm.wake_tick
      and not (vm.untils and vm.untils[1]) and not (vm.handlers and vm.handlers[1]) then
    return 0
  end
  local host = get_host(unit, entity)
  vm.breakpoints = proc.breakpoints
  vm_mod.wake(vm, now, host, budget)
  local steps = 0
  if vm.status == "running" then steps = vm_mod.run(vm, host, budget) end
  -- ran off the end or called halt() (an error logs its own line)
  if vm.status == "halted" then vm_mod.log(vm, vm_mod.stamp(now) .. " finished") end
  if vm.stepped then -- a Step reached the next line, or a breakpoint was hit
    local hit = vm.hit_break
    vm.hit_break = nil
    vm_mod.pause(vm, now)
    if hit then vm_mod.log(vm, vm_mod.stamp(now) .. " paused at the breakpoint on " .. vm_mod.line_text(vm, hit)) end
  end
  return steps
end

-- step() for one processor, turning a Lua error into a program error.
local function step_safely(proc, unit, entity, now, budget)
  local ok, e = pcall(step, proc, unit, entity, now, budget)
  local steps = ok and e or 0
  local vm = proc.vm
  if not ok and vm then
    vm.status = "error"
    vm.error = "internal: " .. tostring(e)
    vm_mod.log(vm, vm_mod.stamp(now) .. " error: " .. vm.error)
  end
  if vm then flush(proc) end
  return steps
end

-- How /macroprocessor-stats names a processor: a map link, and its program.
local function describe(unit, proc)
  local e = proc.entity
  local name = proc.lib_name
  if not name then
    local first = (proc.source or ""):match("^%s*([^\n]*)") or ""
    name = #first > 30 and first:sub(1, 30) .. "..." or first
    name = name ~= "" and ('"' .. name .. '"') or "(empty)"
  end
  return string.format("[gps=%s,%s,%s] #%d %s", e.position.x, e.position.y, e.surface.name, unit, name)
end

local function on_tick(event)
  local budget = settings.global["macroprocessor-instructions-per-tick"].value
  local now = event.tick
  local watched, sampling = cost.watched(now)
  for unit, proc in pairs(storage.processors) do
    local entity = proc.entity
    if entity.valid then
      if watched and (sampling or watched[unit]) then
        cost.start()
        circuit_control(proc, entity)
        local steps = step_safely(proc, unit, entity, now, budget)
        cost.stop(unit, steps, watched[unit], sampling)
      else
        circuit_control(proc, entity)
        step_safely(proc, unit, entity, now, budget)
      end
    end
  end
  if watched then
    if now % cost.WINDOW == 0 then cost.end_window(watched, now) end
    if sampling then cost.tick_stats(now, storage.processors, describe) end
  end

  gui.run_pending_scrolls(now)
  if now % GUI_REFRESH_TICKS == 0 then
    for player_index, unit in pairs(storage.open_guis) do
      local player = game.get_player(player_index)
      local proc = storage.processors[unit]
      if player and proc then
        -- a GUI problem must not stop the game: log it and carry on
        local ok, e = pcall(gui.refresh, player, proc)
        if not ok then log("macroprocessor: editor refresh failed: " .. tostring(e)) end
      end
    end
  end
end

---------------------------------------------------------------------------
-- GUI events
---------------------------------------------------------------------------

local function on_gui_opened(event)
  local entity = event.entity
  if not (entity and entity.valid and entity.name == MAIN) then return end
  local player = game.get_player(event.player_index)
  local proc = storage.processors[entity.unit_number] or register(entity)
  gui.open(player, entity.unit_number, proc)
  -- the library program it is linked to: header and highlight (dropped if it is gone)
  if proc.lib_name and not library.get(player.force.index, proc.lib_name) then proc.lib_name = nil end
  if proc.lib_name then gui.set_library_current(player, proc.lib_name) end
end

-- Unsaved editor text is kept as a draft; proc.source stays the program that
-- last ran, which is what blueprints, copy/paste and mod updates use.
local function save_draft(player)
  local unit = storage.open_guis[player.index]
  local proc = unit and storage.processors[unit]
  local text = gui.source_text(player)
  if proc and text then
    if text == proc.source then proc.draft = nil else proc.draft = text end
  end
end

-- Run one console line against the current inputs in a throwaway VM.
-- A bare expression is printed, like a Python REPL.
local CONSOLE_BUDGET = 10000
local NO_WRAP = { help = true, print = true, wait = true, halt = true, clear = true, cls = true,
  ["for"] = true, ["while"] = true, ["if"] = true, ["def"] = true, del = true, import = true, from = true }

local function console_log(proc, line)
  vm_mod.append(gui.console_lines(proc), line)
end

local function run_console(proc, line)
  if line:match("^%s*$") then return end
  console_log(proc, ">>> " .. line)
  local first = line:match("^%s*([%a_][%w_]*)")
  local prog, err
  if not (first and NO_WRAP[first]) then
    prog = compile("_repl(" .. line .. ")", { repl = true })
  end
  local force = force_of(proc)
  if not prog then prog, err = compile(line, { modules = force and from_library(force) }) end
  if not prog then
    console_log(proc, (err:gsub("^1:", "col ")))
    return
  end
  local scratch = vm_mod.new(prog)
  scratch.no_break = true -- breakpoint() does nothing in the console
  scratch.no_handlers = true -- on_*() is an error in the console
  scratch.program_vm = proc.vm -- unhook() acts on the running program's handlers
  scratch.log = gui.console_lines(proc) -- prints and cls() act on the real console
  vm_mod.run(scratch, get_host(proc.entity.unit_number, proc.entity), CONSOLE_BUDGET)
  if scratch.status == "running" then
    console_log(proc, "(stopped after " .. CONSOLE_BUDGET .. " instructions)")
  elseif scratch.status == "waiting" then
    console_log(proc, "(a wait ends a console line)")
  end
end

local lib_save -- program library, below

local function on_gui_confirmed(event)
  local el = event.element
  if el and el.valid and el.name == "mp_lib_name" then
    -- Enter in the name field saves
    local player = game.get_player(event.player_index)
    if storage.open_guis[player.index] then lib_save(player) end
    return
  end
  if not (el and el.valid and el.name == "mp_console_input") then return end
  local player = game.get_player(event.player_index)
  local unit = storage.open_guis[player.index]
  local proc = unit and storage.processors[unit]
  if not (proc and proc.entity.valid) then return end
  local ok, e = pcall(run_console, proc, el.text)
  if not ok then vm_mod.append(gui.console_lines(proc), "internal error: " .. tostring(e)) end
  el.text = ""
  el.focus()
  gui.refresh(player, proc)
end

local function on_gui_text_changed(event)
  local el = event.element
  if el and el.valid and el.name == "mp_code" then
    gui.on_text_changed(game.get_player(event.player_index), el)
  elseif el and el.valid and el.name == "mp_lib_name" then
    gui.disarm_library(game.get_player(event.player_index)) -- a pending overwrite was for the old name
  end
end

---------------------------------------------------------------------------
-- Program library (script/library.lua): shared by the player's force
---------------------------------------------------------------------------

-- The library program shown in this player's editor, also kept on the open
-- processor (proc.lib_name) so the editor shows it again when reopened.
local function set_current(player, name)
  gui.set_library_current(player, name)
  local unit = storage.open_guis[player.index]
  local proc = unit and storage.processors[unit]
  if proc then proc.lib_name = name end
end

-- A force's program was renamed (new) or deleted (new = nil): every processor
-- of that force linked to it follows or is unlinked.
local function relink(force_index, old, new)
  for _, proc in pairs(storage.processors) do
    if proc.lib_name == old and proc.entity.valid and proc.entity.force.index == force_index then
      proc.lib_name = new
    end
  end
end

-- Redraw the list in every open editor of this force (teammates too). After a
-- rename, editors that had the old name loaded follow it to the new one.
local function refresh_libraries(force_index, renamed_from, renamed_to)
  for player_index in pairs(storage.open_guis) do
    local p = game.get_player(player_index)
    if p and p.force.index == force_index then
      if renamed_from and gui.library_current(p) == renamed_from then set_current(p, renamed_to) end
      gui.refresh_library(p)
    end
  end
end

-- Saving a library program updates every processor of the force that imports
-- it (directly or through another import): each is compiled again with the
-- new text (its other imports as they were). One whose bytecode is unchanged
-- (e.g. only comments changed) carries on undisturbed; one whose bytecode
-- changed restarts from the top, running again if it was running (paused:
-- paused at the top; stopped: stays stopped). One that no longer compiles keeps
-- running its old code and is flagged (proc.import_error, shown in its editor).
--
-- dry_run: change nothing. Returns restarts (running or paused processors that
-- would restart), updated (processors whose program changes), failed.
local function update_importers(force_index, name, source, dry_run)
  local units = {}
  for unit, proc in pairs(storage.processors) do
    if proc.imports and proc.imports[name] and proc.vm and force_of(proc) == force_index then
      units[#units + 1] = unit
    end
  end
  table.sort(units)
  local lib = from_library(force_index)
  local restarts, updated, failed = 0, 0, 0
  for _, unit in ipairs(units) do
    local proc = storage.processors[unit]
    local saved = proc.imports
    local prog, err = compile(proc.source, { modules = function(n)
      if n == name then return source end
      return saved[n] or lib(n)
    end })
    local vm = proc.vm
    local live = vm.paused or vm.status == "running" or vm.status == "waiting"
    if not prog then
      failed = failed + 1
      if not dry_run then
        proc.import_error = "'" .. name .. "' was saved but this program doesn't compile with it, so it "
          .. "still runs the previous version: " .. err
        vm_mod.log(vm, vm_mod.stamp(game.tick) .. " library program '" .. name .. "' was saved but doesn't "
          .. "compile here; still running the previous version: " .. err)
      end
    elseif vm.version == prog.version and deep_equal(vm.code, prog.code) and deep_equal(vm.consts, prog.consts) then
      if not dry_run then
        proc.imports, proc.import_error = prog.imports, nil
        vm.lines, vm.functions, vm.var_names, vm.main_end = prog.lines, prog.functions, prog.var_names, prog.main_end
        vm.modules = prog.modules
      end
    else
      updated = updated + 1
      if live then restarts = restarts + 1 end
      if not dry_run then
        local paused = vm.paused
        local fresh = vm_mod.new(prog)
        fresh.log = vm.log -- keep the console
        proc.vm, proc.imports, proc.import_error = fresh, prog.imports, nil
        clear_outputs(proc)
        if live then
          vm_mod.log(fresh, vm_mod.stamp(game.tick) .. " restarted: library program '" .. name .. "' changed")
          if paused then vm_mod.pause(fresh, game.tick) end
        else
          fresh.status, fresh.stopped = "halted", true
          vm_mod.log(fresh, vm_mod.stamp(game.tick) .. " reloaded: library program '" .. name .. "' changed")
        end
      end
    end
  end
  return restarts, updated, failed
end

-- Clicking a name loads it into the editor. Text that was neither run nor
-- saved needs a second click on the same name.
local function lib_load(player, proc)
  local name = gui.library_clicked(player)
  if not name then return end
  local entry = library.get(player.force.index, name)
  if not entry then
    gui.refresh_library(player)
    return gui.library_message(player, { "macroprocessor.lib-gone", name })
  end
  local text = gui.source_text(player) or ""
  local current = gui.library_current(player)
  local current_entry = current and library.get(player.force.index, current)
  local unsaved = text ~= "" and text ~= proc.source and text ~= entry.source
    and not (current_entry and current_entry.source == text)
  if unsaved and gui.library_load_armed(player) ~= name then
    gui.arm_library_load(player, name)
    gui.set_library_current(player, current) -- keep the loaded one highlighted
    return gui.library_message(player, { "macroprocessor.lib-load-unsaved", name }, true)
  end
  gui.disarm_library(player)
  gui.show_library_name(player, nil)
  gui.set_source_text(player, entry.source)
  proc.draft = entry.source ~= proc.source and entry.source or nil
  set_current(player, name)
  gui.library_message(player, { "macroprocessor.lib-loaded", name })
end

-- confirmed: the key gui.arm_library_restart was given when the player was
-- asked to confirm restarting processors that import this program.
local function save_as(player, name, confirmed)
  local force = player.force.index
  local text = gui.source_text(player) or ""
  local restarts = update_importers(force, name, text, true)
  local key = name .. "\n" .. restarts
  if restarts > 0 and confirmed ~= key then
    gui.arm_library_restart(player, key)
    return gui.library_message(player, { "macroprocessor.lib-restart-confirm", name, restarts }, true)
  end
  local ok, e = library.save(force, name, text, player.name, game.tick)
  if not ok then return gui.library_message(player, e) end
  gui.disarm_library(player)
  gui.show_library_name(player, nil)
  local _, updated, failed = update_importers(force, name, text, false)
  refresh_libraries(force)
  set_current(player, name)
  if failed > 0 then
    gui.library_message(player, { "macroprocessor.lib-saved-failed", name, updated, failed }, true)
  elseif updated > 0 then
    gui.library_message(player, { "macroprocessor.lib-saved-updated", name, updated })
  else
    gui.library_message(player, { "macroprocessor.lib-saved", name })
  end
end

-- Save: to the loaded program, or ask for a name when there is none.
local function lib_save_button(player)
  local confirmed = gui.library_restart_armed(player)
  gui.disarm_library(player)
  local current = gui.library_current(player)
  if current and library.get(player.force.index, current) then return save_as(player, current, confirmed) end
  gui.show_library_name(player, "new", "")
  gui.library_message(player, { "macroprocessor.lib-name-prompt" }, true)
end

-- Enter in the name field: finish New (save as) or Rename.
lib_save = function(player)
  local mode, text, armed = gui.library_name_field(player)
  if not mode then return end
  local name, err = library.clean_name(text)
  if not name then return gui.library_message(player, err) end
  local force = player.force.index
  if mode == "rename" then
    local current = gui.library_current(player)
    local new, e = library.rename(force, current, name)
    if not new then return gui.library_message(player, e) end
    gui.show_library_name(player, nil)
    relink(force, current, new)
    refresh_libraries(force, current, new)
    set_current(player, new)
    return gui.library_message(player, { "macroprocessor.lib-renamed", current, new })
  end
  local existing = library.get(force, name)
  if existing and existing.source ~= (gui.source_text(player) or "") and armed ~= name then
    gui.arm_library_name(player, name)
    return gui.library_message(player, { "macroprocessor.lib-exists", name, existing.by or "?" }, true)
  end
  save_as(player, name, gui.library_restart_armed(player))
end

local function lib_delete(player)
  local name = gui.library_current(player)
  if not (name and library.get(player.force.index, name)) then
    return gui.library_message(player, { "macroprocessor.lib-pick" })
  end
  if gui.library_delete_armed(player) ~= name then
    return gui.arm_library_delete(player, name) -- the button turns into "Delete?"
  end
  library.delete(player.force.index, name)
  relink(player.force.index, name, nil)
  set_current(player, nil)
  refresh_libraries(player.force.index)
  gui.library_message(player, { "macroprocessor.lib-deleted", name })
end

local function lib_rename(player)
  gui.disarm_library(player)
  local name = gui.library_current(player)
  if not (name and library.get(player.force.index, name)) then
    return gui.library_message(player, { "macroprocessor.lib-pick" })
  end
  gui.show_library_name(player, "rename", name)
  gui.library_message(player, { "macroprocessor.lib-rename-prompt", name }, true)
end

local function lib_new(player)
  gui.disarm_library(player)
  gui.show_library_name(player, "new", "")
  gui.library_message(player, { "macroprocessor.lib-name-prompt" }, true)
end

local function on_gui_selection_state_changed(event)
  local e = event.element
  if not (e and e.valid and e.name == "mp_lib_list") then return end
  local player = game.get_player(event.player_index)
  local unit = storage.open_guis[player.index]
  local proc = unit and storage.processors[unit]
  if proc then lib_load(player, proc) end
end

local function on_gui_closed(event)
  local el = event.element
  if el and el.valid and el.name == gui.FRAME then
    local player = game.get_player(event.player_index)
    save_draft(player)
    gui.close(player)
  end
end

local function on_gui_click(event)
  local el = event.element
  if not (el and el.valid) then return end
  local action = el.tags and el.tags.mp_action
  if not action then return end
  local player = game.get_player(event.player_index)
  local unit = storage.open_guis[player.index]
  local proc = unit and storage.processors[unit]
  if action == "close" then
    save_draft(player)
    gui.close(player)
    return
  end
  if action == "scroll_end" then
    gui.set_following(player, not gui.following(player))
    if proc then gui.refresh(player, proc) end
    return
  end
  if not proc then return end
  if action == "breakpoint" then return gui.toggle_breakpoint(player, el.tags.line) end
  if action == "clear_console" then
    vm_mod.clear_log(gui.console_lines(proc))
    return gui.refresh(player, proc)
  end
  if action == "lib_save" then return lib_save_button(player) end
  if action == "lib_delete" then return lib_delete(player) end
  if action == "lib_rename" then return lib_rename(player) end
  if action == "lib_new" then return lib_new(player) end
  gui.disarm_library(player)
  local text = gui.source_text(player) or proc.source
  if action == "run" then
    -- like a media player: a paused program carries on, a running one keeps running;
    -- edited code, or a stopped / finished / failed program, starts from the top
    local same = text == proc.source and not proc.compile_error
    if same and is_paused(proc) then
      proc.draft = nil
      resume_program(proc)
    elseif not (same and is_running(proc)) then
      start_program(proc, text)
    end
  elseif action == "pause" then
    save_draft(player)
    pause_program(proc)
  elseif action == "step" then
    -- paused: run to the next line and pause again; running: pause; otherwise
    -- (stopped, finished, failed, or the code was edited) start paused at the top
    local same = text == proc.source and not proc.compile_error
    if same and is_paused(proc) then
      proc.draft = nil
      vm_mod.step(proc.vm, game.tick)
      step_safely(proc, unit, proc.entity, game.tick, settings.global["macroprocessor-instructions-per-tick"].value)
    elseif same and is_running(proc) then
      pause_program(proc)
    else
      start_program(proc, text)
      if proc.vm then pause_program(proc) end
    end
  elseif action == "stop" then
    save_draft(player)
    stop_program(proc)
  elseif action == "reset" then
    start_program(proc, text) -- stop, then run from the top
  end
  gui.refresh(player, proc)
end

---------------------------------------------------------------------------
-- Registration
---------------------------------------------------------------------------

script.on_init(function()
  init_storage()
  storage.stamps_marked = true -- a new map has no old-style console lines
end)
script.on_configuration_changed(function()
  init_storage()
  -- editors saved open were built by the old version: close them so they reopen with the new
  -- layout, keeping text that was neither run nor saved
  for _, player in pairs(game.players) do
    pcall(save_draft, player)
    gui.close(player)
  end
  for _, proc in pairs(storage.processors) do
    ensure_outputs(proc)
    local lines = not storage.stamps_marked and gui.console_lines(proc)
    if lines then vm_mod.mark_old_stamps(lines) end
    recompile_after_update(proc)
  end
  storage.stamps_marked = true -- once: later "[5] ..." lines are printed text
end)

local filter = { { filter = "name", name = MAIN } }
script.on_event(defines.events.on_built_entity, on_built, filter)
script.on_event(defines.events.on_robot_built_entity, on_built, filter)
script.on_event(defines.events.on_space_platform_built_entity, on_built, filter)
script.on_event(defines.events.script_raised_built, on_built, filter)
script.on_event(defines.events.script_raised_revive, on_built, filter)
script.on_event(defines.events.on_entity_cloned, on_built,
  { { filter = "name", name = MAIN }, { filter = "name", name = OUTPUT, mode = "or" } })
script.on_event(defines.events.on_entity_died, on_entity_died, filter)
script.on_event(defines.events.on_post_entity_died, on_post_entity_died,
  { { filter = "type", type = "arithmetic-combinator" } })
script.on_event(defines.events.on_player_mined_entity, on_mined, filter)
script.on_event(defines.events.on_robot_mined_entity, on_mined, filter)
script.on_event(defines.events.on_space_platform_mined_entity, on_mined)
script.on_event(defines.events.on_player_removed, on_player_removed)
-- A player who leaves with an editor open: close it (keeping the text), so the editor isn't
-- refreshed and its processor timed while nobody looks.
script.on_event(defines.events.on_player_left_game, function(event)
  local player = game.get_player(event.player_index)
  if player and storage.open_guis[player.index] then
    save_draft(player)
    gui.close(player)
  end
end)
script.on_event(defines.events.on_undo_applied, on_undo_applied)
script.on_event(defines.events.on_object_destroyed, on_destroyed)
script.on_event(defines.events.on_entity_settings_pasted, on_settings_pasted)
script.on_event(defines.events.on_player_setup_blueprint, on_setup_blueprint)
script.on_event(defines.events.on_tick, on_tick)
script.on_event(defines.events.on_gui_opened, on_gui_opened)
script.on_event(defines.events.on_gui_closed, on_gui_closed)

script.on_event(defines.events.on_gui_click, on_gui_click)
script.on_event(defines.events.on_gui_confirmed, on_gui_confirmed)
script.on_event(defines.events.on_gui_text_changed, on_gui_text_changed)
script.on_event(defines.events.on_gui_selection_state_changed, on_gui_selection_state_changed)
script.on_event(defines.events.on_forces_merging, function(event)
  -- runs before the entities change force: clashing names that merge renamed are followed
  for old, new in pairs(library.merge(event.source.index, event.destination.index)) do
    relink(event.source.index, old, new)
  end
end)

local function stats_command(cmd)
  local player = cmd.player_index and game.get_player(cmd.player_index)
  if not player then return end
  local ticks = cost.STATS_TICKS
  if cmd.parameter and cmd.parameter ~= "" then
    ticks = math.floor(tonumber(cmd.parameter) or 0)
    if ticks < 1 or ticks > cost.STATS_MAX then
      player.print("Usage: /macroprocessor-stats [ticks], with ticks from 1 to " .. cost.STATS_MAX .. ".")
      return
    end
  end
  if not cost.start_stats(player, ticks, game.tick) then
    player.print("Macroprocessor stats are already being measured. Try again in a few seconds.")
    return
  end
  player.print(string.format("Timing every Macroprocessor for %d ticks (%.1f seconds)...", ticks, ticks / 60))
end
commands.add_command("macroprocessor-stats",
  "[ticks] - Times every Macroprocessor for a while (default 300 ticks, 5 seconds) and lists the busiest.",
  stats_command)

-- Console lines for the remote interface: stamps as plain "[tick]" text.
local function remote_log(lines)
  local out = {}
  for i, line in ipairs(lines) do out[i] = vm_mod.show_line(line, "ticks") end
  return out
end

-- Remote interface (scripting / automated tests).
remote.add_interface("macroprocessor", {
  -- Compile and start a program on the processor with this unit number.
  -- Returns nil on success or the compile error.
  set_source = function(unit, source)
    local proc = storage.processors[unit]
    if not proc then return "no macroprocessor " .. tostring(unit) end
    if type(source) ~= "string" then return "source must be a string, got " .. type(source) end
    start_program(proc, source)
    for player_index, u in pairs(storage.open_guis) do -- open editors show the new text
      local player = u == unit and game.get_player(player_index)
      if player then gui.set_source_text(player, source) end
    end
    return proc.compile_error
  end,
  get_state = function(unit)
    local proc = storage.processors[unit]
    if not proc then return nil end
    local vm = proc.vm
    return {
      source = proc.source,
      compile_error = proc.compile_error,
      status = vm and vm.status,
      paused = vm and vm.paused or false,
      error = vm and vm.error,
      outputs = vm and vm.outputs,
      log = remote_log(gui.console_lines(proc)),
    }
  end,
  stop = function(unit)
    local proc = storage.processors[unit]
    if proc then stop_program(proc) end
  end,
  pause = function(unit)
    local proc = storage.processors[unit]
    return proc ~= nil and pause_program(proc)
  end,
  resume = function(unit)
    local proc = storage.processors[unit]
    return proc ~= nil and resume_program(proc)
  end,
  console = function(unit, line)
    local proc = storage.processors[unit]
    if not proc or type(line) ~= "string" then return end
    local ok, e = pcall(run_console, proc, line)
    if not ok then vm_mod.append(gui.console_lines(proc), "internal error: " .. tostring(e)) end
  end,
})
