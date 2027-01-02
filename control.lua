-- Entity lifecycle, VM scheduling and the editor GUI.
--
-- storage.processors[unit_number] = {
--   lib_name = string|nil,      -- library program this processor is linked to (editor header)
--   entity = LuaEntity,         -- main macroprocessor
--   out_red, out_green = LuaEntity, -- hidden constant combinators, one per output wire
--   source = string,            -- program text (see docs/language-spec.md)
--   vm     = table|nil,         -- compiled program + VM state (script/vm.lua)
--   compile_error = string|nil,
--   import_ids = { [name] = id }|nil, -- library programs the program imported (compiled in), their
--                               texts in storage.import_texts[id] (once per map; see imports_of):
--                               "name" from import_owner's own programs, "shared.name" from the force's,
--                               "std.name" from the library mod std (script/packs.lua)
--   import_owner = player index|nil, -- the owner: whose own programs its plain imports are (the first
--                               player to compile a program on it; shown in the Debug pane)
--   lib_private = true|nil, lib_owner = player index|nil, -- lib_name is that player's own program
--                               (else the force's Shared library)
--   lib_pack = string|nil,      -- lib_name is a program of the library mod with this prefix
--   import_error = string|nil,  -- a library save its program didn't compile with (still runs the old code)
--   written = { red = {key -> value}|nil, green = ... }|nil, -- what out_red / out_green hold (see write_wire)
--   lib_unrun = true|nil,       -- the program it is linked to was only loaded, not run (script/usage.lua)
--   deleted = { by = player_index, source = string }|nil, -- the program that was open here when it was deleted
--   display, display_map = string|nil, -- the display() texts from the console, while there is no vm
--   display_drawn = string|nil, -- the display() text that is drawn above it now, and the ids of its
--   display_ids = { id, ... }|nil, -- render objects (see script/display.lua)
--   display_tagged = string|nil, -- the display() text that is on the map now, and its map tag
--   display_tag = LuaCustomChartTag|nil,
--   no_power = bool, frozen = bool, -- why it doesn't run (see read_power)
-- }
-- storage.open_guis[player_index] = unit_number

local compiler = require("script.compiler")
local vm_mod = require("script.vm")
local signals = require("script.signals")
local gui = require("script.gui")
local int32 = require("script.int32")
local library = require("script.library")
local packs = require("script.packs")
local cost = require("script.cost")
local usage = require("script.usage")
local display = require("script.display")
local blueprints = require("script.blueprints")
local cut = require("script.text").cut

local MAIN = "macroprocessor"
local OUTPUT = "macroprocessor-output"
local TAG = "macroprocessor_source"
local TAG_STOPPED = "macroprocessor_stopped" -- true when the program was not running
local TAG_LIB = "macroprocessor_library" -- name of the library program it was loaded from / saved to
local TAG_LIB_UNRUN = "macroprocessor_library_unrun" -- true: that program was only loaded, it runs another
local TAG_IMPORTS = "macroprocessor_imports" -- { [name] = source }: the library programs it imports
local GUI_REFRESH_TICKS = 10
local COUNT_REFRESH_TICKS = 60 -- the numbers in the Library sidebar

local W = defines.wire_connector_id

-- Per-processor host tables (see make_host), by unit number. Not in storage: they hold functions.
-- They are rebuilt on demand after a load and only wrap the entity, so every client acts the same.
local hosts = {}

local function init_storage()
  storage.processors = storage.processors or {}
  storage.by_registration = storage.by_registration or {}
  storage.open_guis = storage.open_guis or {}
  storage.import_texts = storage.import_texts or {}
  library.init()
  cost.init()
end

---------------------------------------------------------------------------
-- Output
---------------------------------------------------------------------------

-- wire: "red" | "green". proc.written[wire] = { [signal key] = value }: what its hidden
-- combinator holds. A write that would change nothing skips the engine; the caller still counts it.
local function write_wire(proc, wire, output, values, out_signals)
  if not (output and output.valid) then return end
  local written = proc.written or {}
  proc.written = written
  local old = written[wire]
  local n, same = 0, old ~= nil
  for key, value in pairs(values) do
    if out_signals[key] then
      n = n + 1
      if same and old[key] ~= value then same = false end
    end
  end
  if same and table_size(old) == n then return n end -- (the same number: none was removed)
  written[wire] = nil -- (stays unknown if the write fails)
  local cb = output.get_or_create_control_behavior()
  local section = cb.get_section(1) or cb.add_section()
  if not section then return end
  local filters, now = {}, {}
  for key, value in pairs(values) do
    local s = out_signals[key]
    if s then
      filters[#filters + 1] = {
        value = { type = s.type, name = s.name, quality = s.quality, comparator = "=" },
        min = value,
      }
      now[key] = value
    end
  end
  local ok, e = pcall(function() section.filters = filters end)
  if ok then written[wire] = now end
  local vm = proc.vm
  if not ok and vm and vm.status ~= "error" then
    vm.status = "error"
    vm.error = "could not set outputs: " .. tostring(e)
    vm_mod.log(vm, vm_mod.stamp(game.tick) .. " error: " .. vm.error)
  end
  return n
end

-- Returns how many signals each wire has.
local function write_outputs(proc, outputs, out_signals)
  return write_wire(proc, "red", proc.out_red, outputs.red, out_signals) or 0,
    write_wire(proc, "green", proc.out_green, outputs.green, out_signals) or 0
end

-- The engine rewrites a wire's whole output section when any of its signals
-- changed. Large outputs pay for that: 1 step per 16 signals, taken from the
-- next tick's budget. A write that changes nothing costs the same steps, so a
-- program's timing doesn't depend on its values.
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
  opts = opts or {}
  opts.quality_level = signals.quality_level
  opts.libraries = packs.all()
  return compiler.compile(source or "", signals.resolve, opts)
end

-- Where `import` finds programs (compiler opts.modules): "shared.name" in the
-- force's Shared library, a plain name in the owner's own programs (the player
-- who compiled it), "std.name" in the library mod std. A processor keeps the imported text it was compiled with
-- (proc.import_ids, texts in storage.import_texts), so it never needs the
-- library to run, to be rebuilt from a blueprint, or after a mod update.
-- "shared.h" -> "shared", "h". nil for the plain name of a player's own program.
local function split_import(key)
  return key:match("^([%a_][%w_]*)%.(.+)$")
end

local function from_library(force_index, owner)
  return function(key)
    local from, name = split_import(key)
    local entry
    if from == "shared" then
      entry = force_index and library.get(library.shared(force_index), name)
    elseif from then
      entry = library.get(library.pack(from), name)
    elseif owner then
      entry = library.get(library.private(owner), key)
    end
    return entry and entry.source
  end
end

-- Programs from a saved set ({ [name] = source }, e.g. blueprint tags), then from `fallback`.
local function from_saved(imports, fallback)
  return function(name)
    local s = type(imports) == "table" and imports[name]
    if type(s) == "string" then return s end
    -- `from std import x` looks for a player's own std first. A program that got x from the library mod
    -- std keeps it, also when the player makes a program called std later.
    for key in pairs(type(imports) == "table" and imports or {}) do
      if type(key) == "string" and split_import(key) == name then return nil end
    end
    return fallback and fallback(name)
  end
end

-- The library first, then a saved set: for new text typed into a processor, so
-- an import it already had still works where the library lacks it.
local function library_then(force_index, owner, imports)
  local lib, saved = from_library(force_index, owner), from_saved(imports)
  return function(name) return lib(name) or saved(name) end
end

local function force_of(proc)
  return proc.entity and proc.entity.valid and proc.entity.force.index or nil
end

-- Is this processor linked to a program of the Shared library (or to none)?
local function is_shared_link(proc) return not proc.lib_private and not proc.lib_pack end

-- The name of the library program it is linked to, for messages.
local function link_name(proc)
  return proc.lib_pack and proc.lib_name and proc.lib_pack .. "." .. proc.lib_name or proc.lib_name
end

-- Imported texts are kept once per map, not once per processor:
-- storage.import_texts[id] = source, and proc.import_ids = { [name] = id }.
-- Texts no processor uses any more are dropped by sweep_import_texts.
local function text_id(s)
  local h = 5381
  for i = 1, #s, 64 do
    local bytes = { s:byte(i, math.min(i + 63, #s)) }
    for j = 1, #bytes do h = (h * 33 + bytes[j]) % 4294967296 end
  end
  local base = string.format("%08x:%d", h, #s)
  local id, n = base, 1
  local texts = storage.import_texts
  while texts[id] ~= nil and texts[id] ~= s do
    n = n + 1
    id = base .. ":" .. n
  end
  return id
end

-- { [name] = source } of a processor's imports (a fresh table), or nil.
local function imports_of(proc)
  if not (proc and proc.import_ids) then return nil end
  local out = {}
  for name, id in pairs(proc.import_ids) do out[name] = storage.import_texts[id] end
  return out
end

local function set_imports(proc, texts)
  proc.import_ids = nil
  for name, s in pairs(texts or {}) do
    local id = text_id(s)
    storage.import_texts[id] = s
    proc.import_ids = proc.import_ids or {}
    proc.import_ids[name] = id
  end
end

local function imports_name(proc, name)
  return proc.import_ids ~= nil and proc.import_ids[name] ~= nil
end

local function sweep_import_texts()
  local used = {}
  for _, proc in pairs(storage.processors) do
    for _, id in pairs(proc.import_ids or {}) do used[id] = true end
  end
  for id in pairs(storage.import_texts) do
    if not used[id] then storage.import_texts[id] = nil end
  end
end

-- Where a processor's imports come from when it compiles its own program again
-- (Run / Reset with unchanged text, a copy, a rebuild): the texts it carries,
-- so only Save and deploy moves it to a newer library version. The library
-- only for an import it doesn't carry. imports: { [name] = text } or nil, as imports_of gives
-- it. (Not a processor: a program can have any name, so the two can't be told apart.)
local function carried(imports, force_index, owner)
  return from_saved(imports, from_library(force_index, owner))
end

-- The console is kept across Run / Stop / compile errors; only cls() or the
-- Clear output button empties it.
-- run = false loads the program stopped (restoring a stopped processor).
-- owner: the player whose own programs plain imports come from (the one who
-- pressed Run, built it, ...). modules: where imports come from (default: the
-- libraries of the force and the owner).
-- owner_name: set when the player compiling it isn't its owner (see rerun_imports), for the
-- error about a plain import it doesn't carry.
local function start_program(proc, source, run, owner, modules, owner_name)
  proc.source = source
  proc.draft = nil
  proc.compile_error = nil
  proc.import_error = nil
  proc.display, proc.display_map = nil, nil
  local lines = gui.console_lines(proc)
  local prog, err = compile(source, { modules = modules or from_library(force_of(proc), owner),
    owner_name = owner_name })
  if prog then -- (a failed compile keeps the texts it carried, for the next try)
    set_imports(proc, prog.imports)
    -- every processor has an owner once someone compiles a program on it, imports or not
    proc.import_owner = owner or proc.import_owner
  end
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

-- storage.editor_shown[player_index]: the text the mod last put in that player's editor. While the
-- editor still has it, the player has typed nothing there.
local function note_shown(player)
  storage.editor_shown = storage.editor_shown or {}
  storage.editor_shown[player.index] = gui.source_text(player)
end

local function show_text(player, text, keep_breakpoints)
  gui.set_source_text(player, text, keep_breakpoints)
  note_shown(player)
end

-- Puts another program in the editor. name = nil: code that belongs to no library program.
local function switch_program(player, text, name, shared)
  gui.switch_program(player, text, name, shared)
  note_shown(player)
end

-- Unsaved editor text is kept as a draft; proc.source stays the program that
-- last ran, which is what blueprints, copy/paste and mod updates use. An editor
-- the player didn't type in changes nothing: another player may have left a draft since.
local function save_draft(player)
  local unit = storage.open_guis[player.index]
  local proc = unit and storage.processors[unit]
  local text = gui.source_text(player)
  if not (proc and text) or (storage.editor_shown and text == storage.editor_shown[player.index]) then return end
  if text == proc.source then proc.draft = nil else proc.draft = text end
  note_shown(player)
end

-- After a Run: every open editor of the processor that its player didn't type in shows the new
-- program. The others keep their text.
local function update_editors(proc)
  for player_index, unit in pairs(storage.open_guis) do
    local player = unit == proc.entity.unit_number and game.get_player(player_index)
    local text = player and gui.source_text(player)
    if text == proc.source then
      note_shown(player)
    elseif text and storage.editor_shown and text == storage.editor_shown[player_index] then
      show_text(player, proc.source, true)
    end
  end
end

-- Whose My programs a compile by this player (nil: no player, e.g. a remote call) may
-- take plain imports from: the player's own, when they own the processor or it has no
-- owner yet (they become it). Anyone else gets nil: only the plain imports the
-- processor already carries, so a teammate can't read the owner's other programs.
-- Also returns the owner's name for the error about a plain import it doesn't carry.
local function library_owner(proc, player_index)
  local owner = proc.import_owner
  if owner == nil or owner == player_index then return player_index, nil end
  local player = game.get_player(owner)
  return nil, player and player.name or "another player"
end

-- Run / Step / Reset by a player. The processor keeps its owner (proc.import_owner),
-- whoever presses the button; the player becomes the owner only of a processor that
-- has none yet. The program it has keeps the imported texts it carries; edited text
-- takes the library (plain names: the owner's, only when the owner presses it), then
-- what it carried. Returns owner, modules, owner_name for start_program.
local function rerun_imports(proc, text, player_index)
  local owner = proc.import_owner or player_index
  local lib, owner_name = library_owner(proc, player_index)
  if text == proc.source then
    return owner, carried(imports_of(proc), force_of(proc), lib), owner_name
  end
  return owner, library_then(force_of(proc), lib, imports_of(proc)), owner_name
end

local function start_from_editor(proc, text, player_index)
  start_program(proc, text, nil, rerun_imports(proc, text, player_index))
  proc.lib_unrun = nil
  update_editors(proc)
end

local is_running = usage.is_running

-- Whether a copy of this processor (blueprint, paste, clone, undo, ghost) starts running: yes
-- when it runs, and when its program finished by itself (its end, or halt()). Not when it was
-- stopped, is paused, or failed.
local function copy_runs(proc)
  if is_running(proc) then return true end
  local vm = proc and proc.vm
  return vm ~= nil and vm.status == "halted" and not vm.stopped and not vm.paused
end

local function is_paused(proc)
  return proc and proc.vm and proc.vm.paused or false
end

-- The compiled program a VM was made from, to make a fresh VM of it.
local function program_of(vm)
  return { version = vm.version, code = vm.code, lines = vm.lines, consts = vm.consts,
    var_names = vm.var_names, functions = vm.functions, main_end = vm.main_end, whole_waits = vm.whole_waits, uses_refs = vm.refs,
    modules = vm.modules, id = vm.id, origin = vm.origin }
end

local function deep_equal(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then
    return a == b or (a ~= a and b ~= b) -- NaN (math.nan) is never == itself, but is the same constant
  end
  for k, v in pairs(a) do
    if not deep_equal(v, b[k]) then return false end
  end
  for k in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end

-- Puts a program back at its top, stopped: variables and outputs cleared, the console kept.
-- A fresh VM of the compiled program, so nothing is compiled again.
local function rewind(proc)
  local vm = proc.vm
  local fresh = vm_mod.new(program_of(vm))
  fresh.log = vm.log
  fresh.status, fresh.stopped = "halted", true
  fresh.dirty = false
  proc.vm = fresh
  clear_outputs(proc)
end

-- Can calls that go through a function value (g = m.f, a handler) go on with these functions? They read
-- the parameters from here, not from the bytecode.
local function same_calls(old, new)
  for i, f in pairs(new) do
    local o = old[i]
    if not (o and o.nparams == f.nparams and o.entry == f.entry and (o.entry_v or o.entry) == (f.entry_v or f.entry)
        and deep_equal(o.defaults or {}, f.defaults or {})) then
      return false
    end
  end
  return true
end

-- If prog has the same plain bytecode (from before script/optimizer.lua) as vm's program: vm carries on
-- with its own code, which another version may have optimized differently or not at all, and gets prog's
-- line numbers and names (errors and the Debug pane use them). Returns whether it did.
local function carry_on(vm, prog)
  local base, origin = prog.base, vm.origin
  if vm.id then
    if vm.version ~= prog.version or vm.id ~= prog.id then return false end
    local lines, whole_waits = {}, nil
    for pc, from in ipairs(origin) do
      lines[pc] = base.lines[from]
      if base.whole_waits and base.whole_waits[from] then
        whole_waits = whole_waits or {}
        whole_waits[pc] = true
      end
    end
    vm.lines, vm.whole_waits = lines, whole_waits
    for i, f in ipairs(vm.functions) do -- (where its functions start is its own)
      f.name, f.local_names = base.functions[i].name, base.functions[i].local_names
    end
  else
    -- saved by a version without the optimizer: its code is the plain code
    if not (vm.version == base.version and deep_equal(vm.code, base.code) and deep_equal(vm.consts, base.consts)
        and same_calls(vm.functions, base.functions)) then
      return false
    end
    vm.lines, vm.functions, vm.whole_waits, vm.main_end = base.lines, base.functions, base.whole_waits, base.main_end
  end
  vm.var_names, vm.modules = prog.var_names, prog.modules
  return true
end

-- Stop: end the program and rewind it to the top (variables and outputs
-- cleared), keeping the console. Run then starts it from the top.
local function stop_program(proc, why)
  local vm = proc.vm
  if vm then
    if vm.paused or vm.status == "running" or vm.status == "waiting" then
      vm_mod.log(vm, vm_mod.stamp(game.tick) .. " stopped" .. (why or ""))
    end
    rewind(proc)
  else
    clear_outputs(proc)
    proc.display, proc.display_map = nil, nil -- (from the console)
  end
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

-- After a mod update: recompile from source (imports from the text it was
-- compiled with). Keep running state if the compiled program is identical,
-- otherwise restart it.
local function recompile_after_update(proc)
  if not proc.vm and not proc.compile_error then return end
  -- (no player compiles it: the texts it carries, and the Shared library, never anyone's My programs)
  local prog, err = compile(proc.source, { modules = carried(imports_of(proc), force_of(proc), nil) })
  if not prog then
    proc.console = gui.console_lines(proc) -- keep the console
    proc.vm = nil
    proc.compile_error = err
    clear_outputs(proc)
    return
  end
  proc.compile_error = nil
  set_imports(proc, prog.imports)
  local vm = proc.vm
  if vm and carry_on(vm, prog) then return end
  local was_running = vm and not vm.paused and (vm.status == "running" or vm.status == "waiting")
  local lines = gui.console_lines(proc) -- keep the console, also of a program that didn't compile before
  proc.vm = vm_mod.new(prog)
  proc.vm.log = lines
  proc.console = nil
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
local function ensure_outputs(proc)
  local main = proc.entity
  if not (main and main.valid) then return end
  if not (proc.out_red and proc.out_red.valid) then
    if proc.written then proc.written.red = nil end
    proc.out_red = make_output(main, W.combinator_output_red, W.circuit_red)
  end
  if not (proc.out_green and proc.out_green.valid) then
    if proc.written then proc.written.green = nil end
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
  local key = pos_key(entity.surface_index, entity.position)
  if not (proc and proc.source and proc.source ~= "") then
    -- an empty one: its ghost must not get the program of an older processor that stood here
    if storage.removed then storage.removed[key] = nil end
    return nil
  end
  storage.removed = storage.removed or {}
  for k, r in pairs(storage.removed) do
    if game.tick - r.tick > REMEMBER_TICKS then storage.removed[k] = nil end
  end
  local stopped = not copy_runs(proc)
  local lib = is_shared_link(proc) and proc.lib_name or nil -- a player's own program isn't carried
  local unrun = lib and proc.lib_unrun or nil
  local imports = imports_of(proc)
  storage.removed[key] = { source = proc.source, stopped = stopped,
    lib = lib, imports = imports, unrun = unrun, tick = game.tick }
  return proc.source, stopped, lib, imports, unrun
end

local function remembered(surface_index, position)
  local r = storage.removed and storage.removed[pos_key(surface_index, position)]
  if r and game.tick - r.tick <= REMEMBER_TICKS then return r.source, r.stopped, r.lib, r.imports, r.unrun end
end

local function tag_ghost(ghost, source, stopped, lib, imports, unrun)
  if not (ghost and ghost.valid and source) then return end
  local tags = ghost.tags or {}
  if tags[TAG] then return end
  tags[TAG] = source
  tags[TAG_STOPPED] = stopped or nil
  tags[TAG_LIB] = lib
  tags[TAG_LIB_UNRUN] = unrun
  tags[TAG_IMPORTS] = imports
  ghost.tags = tags
end

-- For this many ticks after a processor is built, control signals are only recorded. The signal
-- of a combinator built in the same tick is on the wire one tick later than one that was there.
local PRIME_TICKS = 2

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
    ctl = { prime = PRIME_TICKS },
  }
  storage.processors[entity.unit_number] = proc
  ensure_outputs(proc)
  return proc
end

-- A quality upgrade (upgrade planner) mines the old processor and builds the new one in its place in
-- the same tick, without tags. storage.mined = { tick = n, [position key] = unit number }.
local function remember_mined(entity)
  if not (storage.mined and storage.mined.tick == game.tick) then storage.mined = { tick = game.tick } end
  storage.mined[pos_key(entity.surface_index, entity.position)] = entity.unit_number
end

local KEPT = { "source", "draft", "compile_error", "import_error", "import_ids", "import_owner", "lib_name",
  "lib_private", "lib_owner", "lib_pack", "lib_unrun", "breakpoints", "vm", "console", "display",
  "display_map" }

-- Moves the program of the processor that an upgrade replaced to the new one, where it carries on
-- with its variables, outputs and console. Returns whether there was one.
local function take_over(proc)
  local mined = storage.mined
  local entity = proc.entity
  local unit = mined and mined.tick == game.tick and mined[pos_key(entity.surface_index, entity.position)]
  local old = unit and storage.processors[unit]
  if not old then return false end
  for player_index, u in pairs(storage.open_guis) do -- (its editor closes: keep the text)
    local player = u == unit and game.get_player(player_index)
    if player then save_draft(player) end
  end
  for _, field in ipairs(KEPT) do proc[field], old[field] = old[field], nil end
  old.source = "" -- (old is dropped when the game reports its entity destroyed)
  if proc.vm then proc.vm.dirty = true end -- the new outputs are still empty
  return true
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
  if not (source or event.source) and take_over(proc) then return end
  if event.source and event.source.valid then
    local src_proc = storage.processors[event.source.unit_number]
    source = src_proc and src_proc.source
    stopped = not copy_runs(src_proc)
    lib = src_proc and is_shared_link(src_proc) and src_proc.lib_name or nil
    imports = imports_of(src_proc)
  end
  if type(source) == "string" and source ~= "" then
    -- Keep the carried texts even if the program doesn't compile here (a signal from a mod
    -- that isn't loaded, say): a later Run, or a blueprint of it, still has them. A
    -- compile that works replaces them with what it used.
    imports = blueprints.texts_only(imports)
    if imports then set_imports(proc, imports) end
    -- It runs the imported text it carries (a copy runs what the original ran); the
    -- library is only asked for an import it doesn't carry. A copy (clone) is owned like
    -- the original, no owner included, and takes nothing from anyone's My programs; a
    -- build is owned by the builder (for robots: whoever placed the ghost).
    if event.source and event.source.valid then
      local src_proc = storage.processors[event.source.unit_number]
      start_program(proc, source, not stopped, nil, carried(imports, entity.force.index, nil))
      proc.import_owner = src_proc and src_proc.import_owner
      proc.lib_unrun = src_proc and src_proc.lib_unrun
    else
      local owner = event.player_index or (entity.last_user and entity.last_user.index)
      start_program(proc, source, not stopped, owner, carried(imports, entity.force.index, owner))
      proc.lib_unrun = lib and event.tags[TAG_LIB_UNRUN] == true or nil
    end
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
    for _, field in ipairs({ "out_red", "out_green" }) do
      local e = proc[field]
      if e and e.valid then e.destroy() end
    end
    display.remove_tag(proc)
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
  remember_mined(entity)
  local source, stopped, lib, imports, unrun = remember_removed(entity)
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
        if unrun then stack.set_undo_tag(1, ai, TAG_LIB_UNRUN, true) end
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
  -- their own programs go with them; processors keep the imported copies they run
  library.forget_player(i)
  for _, proc in pairs(storage.processors) do
    -- no owner now: the carried copies are used, and the next player to compile it owns it
    if proc.import_owner == i then proc.import_owner = nil end
    if proc.lib_private and proc.lib_owner == i then proc.lib_name, proc.lib_private, proc.lib_owner = nil, nil, nil end
  end
  for _, key in ipairs({ "editor_prev", "editor_shown", "editor_typed", "editor_undo", "blueprint_programs", "console_follow", "pending_scroll",
      "pending_scroll_again", "pending_editor_scroll" }) do
    if storage[key] then storage[key][i] = nil end
  end
  display.refresh()
end

-- The library program a processor is linked to, in a player's editor: header and highlight. The
-- link is dropped if the program is gone. Another player's own program isn't shown to this
-- player, but the link stays. text: the program to put in the editor, if it isn't there yet.
local function show_link(player, proc, text)
  if proc.lib_name and proc.lib_private and proc.lib_owner ~= player.index then
    if text then switch_program(player, text) end
    return gui.set_library_current(player, nil, false)
  end
  local shared = proc.lib_pack or not proc.lib_private
  if proc.lib_name and not library.get(library.shelf_of(player, shared), proc.lib_name) then
    proc.lib_name, proc.lib_private, proc.lib_owner, proc.lib_pack = nil, nil, nil, nil
  end
  if text then switch_program(player, text, proc.lib_name, proc.lib_name ~= nil and shared) end
  gui.set_library_current(player, proc.lib_name, proc.lib_name ~= nil and shared)
end

-- The text a processor's editor shows (an open editor's, else the draft kept from the last one),
-- and the players who have it open.
local function shown_text(proc)
  local editors, shown = {}, proc.draft or proc.source
  for player_index, unit in pairs(storage.open_guis) do
    local player = unit == proc.entity.unit_number and game.get_player(player_index)
    if player then
      editors[#editors + 1] = player
      local text = gui.source_text(player)
      if text and text ~= proc.source then shown = text end
    end
  end
  return shown, editors, proc.source
end

-- After another program was pasted onto a processor. shown, editors, before: from shown_text().
local function after_paste(proc, shown, editors, before)
  local points = proc.breakpoints
  if shown ~= before and shown ~= proc.source and shown:find("%S") then
    vm_mod.append(gui.console_lines(proc), vm_mod.stamp(game.tick)
      .. " a program was pasted here: it replaced text in the editor that was never run")
  end
  for _, player in ipairs(editors) do -- open editors show the new program
    proc.breakpoints = points -- each editor's Undo remembers them
    show_link(player, proc, proc.source)
  end
  proc.breakpoints = shown == proc.source and points or nil -- (another program: its lines differ)
  gui.redraw_gutters(proc)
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
    -- the copy runs what the original runs (its imported texts), owned like the original
    -- (no owner included); only the owner's own paste may fill a missing import from their
    -- My programs
    local lib, owner_name
    if sp.import_owner then lib, owner_name = library_owner(sp, event.player_index) end
    local shown, editors, before = shown_text(dp)
    local imports = imports_of(sp)
    set_imports(dp, imports) -- (also when it doesn't compile, for the next try)
    start_program(dp, sp.source, copy_runs(sp), nil, carried(imports, dst.force.index, lib), owner_name)
    dp.import_owner = sp.import_owner
    dp.lib_name, dp.lib_private, dp.lib_owner = sp.lib_name, sp.lib_private, sp.lib_owner
    dp.lib_pack, dp.lib_unrun = sp.lib_pack, sp.lib_unrun
    after_paste(dp, shown, editors, before)
  end
end

-- A blueprint pasted over a processor that is already there. Like the vanilla combinators it takes
-- the blueprint's settings. The same program carries on, with the imports it has: pasting a blueprint
-- over its own copy (to extend it, say) must not restart anything. A processor that was empty in
-- the blueprint changes nothing.
local function on_blueprint_settings_pasted(event)
  local entity = event.entity
  if not (entity and entity.valid and entity.name == MAIN) then return end
  local tags = event.tags or {}
  local source = tags[TAG]
  if type(source) ~= "string" or source == "" then return end
  local proc = storage.processors[entity.unit_number] or register(entity)
  if source == proc.source and proc.vm then return end
  local imports = blueprints.texts_only(tags[TAG_IMPORTS])
  local shown, editors, before = shown_text(proc)
  local owner = event.player_index
  proc.import_owner = owner -- whoever pastes it owns it, also when it doesn't compile yet
  set_imports(proc, imports)
  start_program(proc, source, not tags[TAG_STOPPED], owner, carried(imports, entity.force.index, owner))
  proc.lib_name, proc.lib_private, proc.lib_owner, proc.lib_pack, proc.lib_unrun = nil, nil, nil, nil, nil
  if type(tags[TAG_LIB]) == "string" then
    proc.lib_name = tags[TAG_LIB]
    proc.lib_unrun = tags[TAG_LIB_UNRUN] == true or nil
  end
  after_paste(proc, shown, editors, before)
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
        if not copy_runs(proc) then pcall(bp.set_blueprint_entity_tag, index, TAG_STOPPED, true) end
        if proc.lib_name and is_shared_link(proc) then
          pcall(bp.set_blueprint_entity_tag, index, TAG_LIB, proc.lib_name)
          if proc.lib_unrun then pcall(bp.set_blueprint_entity_tag, index, TAG_LIB_UNRUN, true) end
        end
        local imports = imports_of(proc)
        if imports then pcall(bp.set_blueprint_entity_tag, index, TAG_IMPORTS, imports) end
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
    quality_level = signals.quality_level,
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
  if proc.vm then
    rewind(proc) -- (compiled from proc.source: a pulsing reset signal must not compile on every pulse)
  else
    -- (a circuit isn't a player: only the texts it carries and the Shared library)
    start_program(proc, proc.source, false, proc.import_owner, carried(imports_of(proc), force_of(proc), nil))
  end
  proc.draft = draft
  if proc.vm then
    proc.vm.status, proc.vm.stopped = "running", nil -- (nil: when it ends, it has finished, not been stopped)
    vm_mod.log(proc.vm, vm_mod.stamp(game.tick) .. " " .. what .. " by circuit")
  end
end

-- Run / pause / stop / reset from the circuit: each acts on the tick its signal
-- turns non-zero (holding it does nothing more). When several turn on in the
-- same tick, only the strongest acts: reset, then stop, then pause, then run.
-- A processor's first ticks after it's built only record what is on the wire (PRIME_TICKS).
local NO_CTL = {} -- (never written to)
local function circuit_control(proc, entity)
  local prev = proc.ctl or NO_CTL
  local prime = prev.prime == true and 1 or prev.prime -- (true: a save from 1.3.1 or older)
  local left = prime and prime > 1 and prime - 1 or nil
  if not (entity.get_circuit_network(W.combinator_input_red) or entity.get_circuit_network(W.combinator_input_green)) then
    proc.ctl = left and { prime = left } -- no input wire: skip the signal reads
    return
  end
  local r, g = W.combinator_input_red, W.combinator_input_green
  local run = entity.get_signal(CTL_RUN, r, g) ~= 0
  local pause = entity.get_signal(CTL_PAUSE, r, g) ~= 0
  local stop = entity.get_signal(CTL_STOP, r, g) ~= 0
  local reset = entity.get_signal(CTL_RESET, r, g) ~= 0
  proc.ctl = (run or pause or stop or reset or left)
    and { run = run, pause = pause, stop = stop, reset = reset, prime = left } or nil
  if prime then return end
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

-- Why it can't run now: no power, or frozen. Also read for open editors, which show it.
local function read_power(proc, entity)
  proc.no_power = entity.status == defines.entity_status.no_power
  -- (the property, not entity.status, which shows one reason only: it can be frozen and without
  -- power. Only an entity whose prototype needs heat can freeze: is_freezable.)
  proc.frozen = entity.is_freezable and entity.frozen or false
end

-- Asleep in wait(n) with no wait_until timeout to watch: nothing to do until wake_tick, with or
-- without power.
local function asleep(vm, now)
  return vm.status == "waiting" and not vm.wait and vm.wake_tick and now < vm.wake_tick
    and not (vm.untils and vm.untils[1]) and not (vm.handlers and vm.handlers[1])
end

-- Returns the number of program steps run.
local function step(proc, unit, entity, now, budget)
  local vm = proc.vm
  if not vm or vm.paused or (vm.status ~= "running" and vm.status ~= "waiting") then return 0 end
  if asleep(vm, now) then return 0 end
  read_power(proc, entity)
  if proc.no_power or proc.frozen then
    vm_mod.unpowered(vm)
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
    if hit then
      vm_mod.log(vm, vm_mod.stamp(now) .. (vm.assertion and " paused on " or " paused at the breakpoint on ")
        .. vm_mod.line_text(vm, hit))
    end
  end
  return steps
end

-- Why the program stopped by itself: an error or a failed assert. nil when it didn't.
local function failure(proc)
  local vm = proc.vm
  if not vm then return nil end
  if vm.status == "error" then return tostring(vm.error) end
  return vm.assertion
end

-- An alert like the programmable speaker's, for the players of the force who have them on.
local ALERT_LENGTH = 200
local ALERT_SOUND = "utility/alert_expansion_base_built" -- (follows the player's alert volume)
local ALERT_SOUND_TICKS = 60 -- when many programs fail together, a player hears it once in this time
local function alert_failure(proc, entity, why)
  why = cut(why, ALERT_LENGTH)
  -- (the message is rich text: brackets the program quotes mustn't become tags)
  local function plain(s) return (s:gsub("%[", "("):gsub("%]", ")")) end
  local name = not proc.lib_unrun and link_name(proc)
  for _, player in pairs(entity.force.connected_players) do
    if player.mod_settings["macroprocessor-alerts"].value then
      -- (only its owner sees the name of a player's own program)
      local named = name and (not proc.lib_private or proc.lib_owner == player.index)
      local message
      if proc.vm.assertion then -- (its message and its place are in the editor's status)
        message = named and { "macroprocessor.alert-assert-named", plain(name) } or { "macroprocessor.alert-assert" }
      else
        message = named and { "macroprocessor.alert-failed-named", plain(name), plain(why) }
          or { "macroprocessor.alert-failed", plain(why) }
      end
      player.add_custom_alert(entity, { type = "item", name = MAIN }, message, true)
      if player.mod_settings["macroprocessor-alert-sound"].value then
        local last = storage.alert_sounds or {} -- player index -> tick of the last sound
        storage.alert_sounds = last
        if not last[player.index] or game.tick - last[player.index] >= ALERT_SOUND_TICKS then
          last[player.index] = game.tick
          player.play_sound({ path = ALERT_SOUND })
        end
      end
    end
  end
end

-- step() for one processor, turning a Lua error into a program error.
local function step_safely(proc, unit, entity, now, budget)
  local vm = proc.vm
  -- (checked first: most programs sleep most of the time. After an upgrade its outputs are still to be written)
  if vm and not vm.dirty and asleep(vm, now) then return 0 end
  local failed = failure(proc)
  local ok, e = pcall(step, proc, unit, entity, now, budget)
  local steps = ok and e or 0
  if not ok and vm then
    vm.status = "error"
    vm.error = "internal: " .. tostring(e)
    vm_mod.log(vm, vm_mod.stamp(now) .. " error: " .. vm.error)
  end
  if vm then flush(proc) end
  if not failed then -- (only when it fails, not while it stays failed)
    local why = failure(proc)
    if why then alert_failure(proc, entity, why) end
  end
  return steps
end

-- How /macroprocessor-stats names a processor: a map link, and its program.
local function describe(unit, proc)
  local e = proc.entity
  local name = link_name(proc)
  if not name then
    local first = (proc.source or ""):match("^%s*([^\n]*)") or ""
    name = #first > 30 and first:sub(1, 30) .. "..." or first
    name = name ~= "" and ('"' .. name .. '"') or "(empty)"
  end
  return string.format("[gps=%s,%s,%s] #%d %s", e.position.x, e.position.y, e.surface.name, unit, name)
end

local SWEEP_TICKS = 60 * 60 * 5 -- imported texts no processor uses are dropped this often

local function on_tick(event)
  local budget = settings.global["macroprocessor-instructions-per-tick"].value
  local now = event.tick
  if now % SWEEP_TICKS == 0 then sweep_import_texts() end
  local watched, sampling = cost.watched(now)
  local groups -- the players by interface scale, for the texts drawn in this tick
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
      if display.changed(proc) then groups = display.update(proc, groups) end
    end
  end
  if watched then
    if now % cost.WINDOW == 0 then cost.end_window(watched, now) end
    if sampling then cost.tick_stats(now, storage.processors, describe) end
  end

  gui.run_pending_scrolls(now)
  if now % GUI_REFRESH_TICKS == 0 then
    local recount = now % COUNT_REFRESH_TICKS == 0
    if recount then display.retry_tags() end
    for player_index, unit in pairs(storage.open_guis) do
      local player = game.get_player(player_index)
      local proc = storage.processors[unit]
      if player and proc then
        if proc.entity.valid then read_power(proc, proc.entity) end
        -- a GUI problem must not stop the game: log it and carry on
        local ok, e = pcall(gui.refresh, player, proc)
        if ok and recount then
          ok, e = pcall(gui.refresh_counts, player)
          if blueprints.get(player).waiting and blueprints.arrived(player) then
            blueprints.read(player)
            gui.refresh_blueprints(player)
          end
        end
        if not ok then log("macroprocessor: editor refresh failed: " .. tostring(e)) end
      end
    end
  end
end

---------------------------------------------------------------------------
-- GUI events
---------------------------------------------------------------------------

local function on_gui_opened(event)
  local player = game.get_player(event.player_index)
  local el = event.element
  if el and el.valid and (el.name == gui.FRAME or el.name == gui.SAVE_FRAME) then return end
  if storage.open_guis[player.index] then
    -- Something else opened in the editor's place, and there is no way to keep it waiting for an
    -- answer: the editor and its question go, and the text stays as a draft.
    save_draft(player)
    gui.close(player)
  end
  local entity = event.entity
  if not (entity and entity.valid and entity.name == MAIN) then return end
  local proc = storage.processors[entity.unit_number] or register(entity)
  read_power(proc, entity)
  gui.open(player, entity.unit_number, proc)
  blueprints.read(player)
  gui.refresh_blueprints(player)
  note_shown(player)
  if proc.lib_name then show_link(player, proc) end
end

-- Run one console line against the current inputs in a throwaway VM.
-- A bare expression is printed, like a Python REPL.
local CONSOLE_BUDGET = 10000
local NO_WRAP = { help = true, print = true, wait = true, halt = true, clear = true, cls = true,
  ["for"] = true, ["while"] = true, ["if"] = true, ["def"] = true, assert = true, del = true, import = true, from = true }

local function console_log(proc, line)
  vm_mod.append(gui.console_lines(proc), line)
end

local function run_console(proc, line, owner)
  if line:match("^%s*$") then return end
  console_log(proc, ">>> " .. line)
  local first = line:match("^%s*([%a_][%w_]*)")
  local prog, err
  local lib, owner_name = library_owner(proc, owner)
  local modules = library_then(force_of(proc), lib, imports_of(proc))
  if not (first and NO_WRAP[first]) and not line:match("^%s*#") then
    -- in its own brackets: 1, 2 is a tuple, and x = 5 isn't an expression, so it runs as a statement
    -- (the line break ends a # comment)
    prog = compile("_repl((" .. line .. "\n))", { repl = true })
  end
  if not prog then
    -- the console's imports: the library (plain names: the typing player's own programs only
    -- if they own the processor), then what the program carries
    prog, err = compile(line, { modules = modules, owner_name = owner_name })
  end
  if not prog then
    console_log(proc, (err:gsub("^1:", "col ")))
    return
  end
  local scratch = vm_mod.new(prog)
  scratch.no_break = true -- breakpoint() does nothing in the console
  scratch.no_handlers = true -- on_*() is an error in the console
  scratch.help_library = { get = modules, -- what help() can explain: what this line could import
    shared = function() return library.names(library.shared(force_of(proc))) end }
  scratch.program_vm = proc.vm -- unhook() acts on the running program's handlers
  scratch.log = gui.console_lines(proc) -- prints and cls() act on the real console
  -- without a program, the processor itself keeps the display() texts
  scratch.display, scratch.display_map = proc.display, proc.display_map
  vm_mod.run(scratch, get_host(proc.entity.unit_number, proc.entity), CONSOLE_BUDGET)
  if not proc.vm then proc.display, proc.display_map = scratch.display, scratch.display_map end
  if scratch.status == "running" then
    console_log(proc, "(stopped after " .. CONSOLE_BUDGET .. " instructions)")
  elseif scratch.status == "waiting" then
    console_log(proc, "(a wait ends a console line)")
  end
end

local lib_save, answer_save -- program library, below

local function on_gui_confirmed(event)
  local el = event.element
  if el and el.valid and el.name == "mp_lib_name" then
    -- Enter in the name field saves
    local player = game.get_player(event.player_index)
    if storage.open_guis[player.index] and not gui.question(player) then lib_save(player) end
    return
  end
  if el and el.valid and el.name == "mp_ask_name" then return answer_save(game.get_player(event.player_index)) end
  if not (el and el.valid and el.name == "mp_console_input") then return end
  local player = game.get_player(event.player_index)
  local unit = storage.open_guis[player.index]
  local proc = unit and storage.processors[unit]
  if not (proc and proc.entity.valid) then return end
  local ok, e = pcall(run_console, proc, el.text, player.index)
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
  elseif el and el.valid and el.name == "mp_ask_name" then
    gui.arm_question(game.get_player(event.player_index), nil)
  end
end

---------------------------------------------------------------------------
-- Program library (script/library.lua): the player's own programs (My
-- programs), the force's Shared library and the library mods. `shared` is false, true, or the
-- prefix of a library mod.
---------------------------------------------------------------------------

local shelf_of = library.shelf_of

-- Map setting "Only admins change the Shared library" (off by default): when it is on,
-- players who aren't admins can still load and import shared programs, but can't save,
-- deploy, share or delete them. Returns true, or false after telling the player why.
local function can_change_shared(player)
  local s = settings.global["macroprocessor-shared-admins-only"]
  return not (s and s.value) or player.admin
end
local function may_change_shared(player)
  if can_change_shared(player) then return true end
  gui.library_message(player, { "macroprocessor.lib-shared-admins-only" }, true)
  return false
end

-- Can this player save to that library? The programs of a library mod never change.
local function can_change(player, shared)
  return not shared or shared == true and can_change_shared(player)
end

-- The library program shown in this player's editor, also kept on the open
-- processor (proc.lib_name) so the editor shows it again when reopened.
local function set_current(player, name, shared)
  gui.set_library_current(player, name, shared)
  local unit = storage.open_guis[player.index]
  local proc = unit and storage.processors[unit]
  if proc then
    local private = name ~= nil and not shared
    local pack = name and type(shared) == "string" and shared or nil
    if proc.lib_name ~= name or (proc.lib_private or false) ~= private or proc.lib_pack ~= pack
        or private and proc.lib_owner ~= player.index then
      -- another program: the processor doesn't run it yet, unless it has the same text
      proc.lib_unrun = name and gui.source_text(player) ~= proc.source or nil
    end
    proc.lib_name = name
    proc.lib_pack = pack
    proc.lib_private = name and not shared or nil
    proc.lib_owner = name and not shared and player.index or nil
    if name then proc.deleted = nil end
  end
  gui.refresh_counts(player)
end

-- Is this processor's library link one to this shelf?
local function linked_to(proc, shelf)
  if shelf.shared then return is_shared_link(proc) and proc.entity.force.index == shelf.index end
  return proc.lib_private and proc.lib_owner == shelf.index
end

-- A program was renamed (new), deleted (new = nil) or shared (to_shared):
-- every processor linked to it follows or is unlinked. shelf: where it was.
local function relink(shelf, old, new, to_shared)
  for _, proc in pairs(storage.processors) do
    if proc.lib_name == old and proc.entity.valid and linked_to(proc, shelf) then
      proc.lib_name = new
      if to_shared or not new then proc.lib_private, proc.lib_owner = nil, nil end
    end
  end
end

-- Redraw the lists in every open editor that shows this shelf (for the shared
-- library: teammates too). After a rename or share, editors that had the old
-- one loaded follow it.
local function refresh_libraries(shelf, renamed_from, renamed_to, to_shared)
  for player_index in pairs(storage.open_guis) do
    local p = game.get_player(player_index)
    local shows = p and (shelf.shared and p.force.index == shelf.index or not shelf.shared and p.index == shelf.index)
    if shows then
      local cur, cur_shared = gui.library_current(p)
      if renamed_from and cur == renamed_from and (cur_shared or false) == (shelf.shared or false) then
        set_current(p, renamed_to, to_shared or shelf.shared)
      end
      gui.refresh_library(p)
    end
  end
end

-- Save and deploy: every processor that imports the saved program (directly
-- or through another import) is compiled again with the new text (its other
-- imports as they were). For a shared program that is every processor of the
-- force; for a player's own program, the processors that player compiled. One
-- whose bytecode is unchanged (e.g. only comments changed) carries on
-- undisturbed; one whose bytecode changed restarts from the top, running again
-- if it was running (paused: paused at the top; stopped: stays stopped). One
-- that no longer compiles keeps running its old code and is flagged
-- (proc.import_error, shown in its editor).
-- Returns updated (processors whose program changed), failed.
local function update_importers(shelf, name, source, force_index)
  -- (a player's own std.network or shared.m can't be imported: those names mean programs of others)
  if name:find(".", 1, true) then return 0, 0 end
  local key = shelf.shared and ("shared." .. name) or name
  local units = {}
  for unit, proc in pairs(storage.processors) do
    if proc.vm and imports_name(proc, key) and force_of(proc) == force_index then
      if shelf.shared or proc.import_owner == shelf.index then units[#units + 1] = unit end
    end
  end
  table.sort(units)
  local updated, failed = 0, 0
  for _, unit in ipairs(units) do
    local proc = storage.processors[unit]
    -- (My programs only when the owner deploys one of theirs, never for a shared deploy)
    local others = carried(imports_of(proc), force_of(proc), not shelf.shared and proc.import_owner or nil)
    local prog, err = compile(proc.source, { modules = function(n)
      if n == key then return source end
      return others(n)
    end })
    local vm = proc.vm
    local live = vm.paused or vm.status == "running" or vm.status == "waiting"
    if not prog then
      failed = failed + 1
      proc.import_error = "'" .. key .. "' was deployed but this program doesn't compile with it, so it "
        .. "still runs the previous version: " .. err
      vm_mod.log(vm, vm_mod.stamp(game.tick) .. " library program '" .. key .. "' was deployed but doesn't "
        .. "compile here; still running the previous version: " .. err)
    elseif carry_on(vm, prog) then
      set_imports(proc, prog.imports)
      proc.import_error = nil
    else
      updated = updated + 1
      local paused = vm.paused
      local fresh = vm_mod.new(prog)
      fresh.log = vm.log -- keep the console
      proc.vm, proc.import_error = fresh, nil
      set_imports(proc, prog.imports)
      clear_outputs(proc)
      if live then
        vm_mod.log(fresh, vm_mod.stamp(game.tick) .. " restarted: library program '" .. key .. "' was deployed")
        if paused then vm_mod.pause(fresh, game.tick) end
      else
        fresh.status, fresh.stopped = "halted", true
        vm_mod.log(fresh, vm_mod.stamp(game.tick) .. " reloaded: library program '" .. key .. "' was deployed")
      end
    end
  end
  return updated, failed
end

-- Puts a library program in the editor.
local function load_program(player, proc, name, shared)
  local entry = library.get(shelf_of(player, shared), name)
  if not entry then
    gui.refresh_library(player)
    return gui.library_message(player, { "macroprocessor.lib-gone", name })
  end
  gui.disarm_library(player)
  gui.show_library_name(player, nil)
  switch_program(player, entry.source, name, shared)
  proc.draft = entry.source ~= proc.source and entry.source or nil
  set_current(player, name, shared)
  gui.library_message(player, { "macroprocessor.lib-loaded", name })
end

-- Is this a name that looks fine but that no program can import: a reserved word, or math and random
-- in the player's own list? (Names with spaces and the like can't be imported either, but don't look
-- as if they could.) The compiler decides, so this always agrees with it.
local function is_reserved(name, shared)
  if not name:match("^[%a_][%w_]*$") then return false end
  local key = shared and ("shared." .. name) or name
  for _, line in ipairs({ "import " .. key .. "\n", "from " .. key .. " import f\n" }) do
    local found
    local prog = compile(line, { modules = function(n)
      found = n == key
      return "def f():\n    pass\n"
    end })
    if prog and found then return false end
  end
  return true
end

-- Save writes the editor text; Save and deploy (deploy) also updates every
-- processor that imports it (update_importers). Returns true if it was saved.
local function save_as(player, shelf, name, deploy)
  if shelf.shared and not may_change_shared(player) then return false end
  local text = gui.source_text(player) or ""
  if deploy then
    -- deploy only code that compiles: the library copy is what processors get when they
    -- are next reset, built or copied without one they carry
    local key = shelf.shared and ("shared." .. name) or name
    local lib = from_library(player.force.index, not shelf.shared and player.index or nil)
    local prog, err = compile(text, { modules = function(n)
      if n == key then return text end
      return lib(n)
    end })
    if not prog then
      -- (the note is rich text: brackets the program quotes mustn't become tags)
      local shown = err:gsub("%[", "("):gsub("%]", ")")
      gui.library_message(player, { "macroprocessor.lib-deploy-error", name, shown }, true)
      return false
    end
  end
  local ok, e = library.save(shelf, name, text, player.name, game.tick)
  if not ok then
    gui.library_message(player, e)
    return false
  end
  gui.show_library_name(player, nil)
  refresh_libraries(shelf)
  set_current(player, name, shelf.shared)
  if is_reserved(name, shelf.shared) then -- (so no processor imports it: there is nothing to deploy to)
    gui.library_message(player, { "macroprocessor.lib-saved-reserved", name }, true)
    return true
  end
  if not deploy then
    gui.library_message(player, { "macroprocessor.lib-saved", name })
    return true
  end
  local updated, failed = update_importers(shelf, name, text, player.force.index)
  if failed > 0 then
    gui.library_message(player, { "macroprocessor.lib-deployed-failed", name, updated, failed }, true)
  else
    gui.library_message(player, { "macroprocessor.lib-deployed", name, updated })
  end
  return true
end

-- Save / Save and deploy: to the loaded program, or ask for a name (a new
-- program in My programs) when there is none, or the player can't change it.
local function lib_save_button(player, deploy)
  gui.disarm_library(player)
  local current, shared = gui.library_current(player)
  local there = current and library.get(shelf_of(player, shared), current)
  if there and can_change(player, shared) then
    return save_as(player, shelf_of(player, shared), current, deploy)
  end
  gui.show_library_name(player, "new", "", deploy)
  -- (say why it asks for a name)
  if there and shared ~= true then return gui.library_message(player, { "macroprocessor.lib-pack-read-only" }, true) end
  if there then return may_change_shared(player) end
  gui.library_message(player, { "macroprocessor.lib-name-prompt" }, true)
end

-- The copy button of My programs: asks for a name to save the editor's text under. The loaded program
-- stays as it was saved.
local function lib_save_copy(player)
  gui.disarm_library(player)
  gui.show_library_name(player, "new", "")
  gui.library_message(player, { "macroprocessor.lib-name-prompt" }, true)
end

-- Enter in the name field: finish Save (a new program or a copy) or Rename, in My programs.
lib_save = function(player)
  local mode, text, armed, deploy = gui.library_name_field(player)
  if not mode then return end
  local name, err = library.clean_name(text)
  if not name then return gui.library_message(player, err) end
  local shelf = library.private(player.index)
  if mode == "rename" then
    local current = gui.library_current(player)
    local new, e = library.rename(shelf, current, name)
    if not new then return gui.library_message(player, e) end
    gui.show_library_name(player, nil)
    relink(shelf, current, new)
    refresh_libraries(shelf, current, new)
    set_current(player, new, false)
    if is_reserved(new, false) then
      return gui.library_message(player, { "macroprocessor.lib-renamed-reserved", new }, true)
    end
    return gui.library_message(player, { "macroprocessor.lib-renamed", current, new })
  end
  local existing = library.get(shelf, name)
  if existing and existing.source ~= (gui.source_text(player) or "") and armed ~= name then
    gui.arm_library_name(player, name)
    return gui.library_message(player, { "macroprocessor.lib-exists", name, existing.by or "?" }, true)
  end
  save_as(player, shelf, name, deploy)
end

-- Delete, in My programs (shared = false) or the Shared library: the button
-- turns into "Delete?", and clicking that deletes.
local function lib_delete(player, shared)
  local name, cur_shared = gui.library_current(player)
  if not (name and (cur_shared or false) == shared and library.get(shelf_of(player, shared), name)) then
    return gui.library_message(player, { shared and "macroprocessor.lib-pick-shared" or "macroprocessor.lib-pick" })
  end
  if shared and not may_change_shared(player) then return end
  if gui.library_delete_armed(player, shared) ~= name then
    return gui.arm_library_delete(player, name, shared)
  end
  local shelf = shelf_of(player, shared)
  local source = library.get(shelf, name).source
  library.delete(shelf, name)
  relink(shelf, name, nil)
  set_current(player, nil)
  local proc = storage.processors[storage.open_guis[player.index]]
  if proc then proc.deleted = { by = player.index, source = source } end
  refresh_libraries(shelf)
  gui.library_message(player, { "macroprocessor.lib-deleted", name })
end

-- The highlighted program of My programs, or nil after telling the player to pick one.
local function picked_private(player)
  gui.disarm_library(player)
  local name, shared = gui.library_current(player)
  if not (name and not shared and library.get(library.private(player.index), name)) then
    gui.library_message(player, { "macroprocessor.lib-pick" })
    return nil
  end
  return name
end

local function lib_rename(player)
  local name = picked_private(player)
  if not name then return end
  gui.show_library_name(player, "rename", name)
  gui.library_message(player, { "macroprocessor.lib-rename-prompt", name }, true)
end

-- Share: move the highlighted program of My programs to the Shared library.
local function lib_share(player)
  local name = picked_private(player)
  if not name then return end
  if not may_change_shared(player) then return end
  local from, to = library.private(player.index), library.shared(player.force.index)
  local ok, e = library.move(from, to, name)
  if not ok then return gui.library_message(player, e) end
  relink(from, name, name, true)
  refresh_libraries(from, name, name, true)
  refresh_libraries(to)
  set_current(player, name, true)
  if is_reserved(name, true) then
    return gui.library_message(player, { "macroprocessor.lib-shared-reserved", name }, true)
  end
  local importable = name:match("^[%a_][%w_]*$")
  gui.library_message(player, { importable and "macroprocessor.lib-shared-import" or "macroprocessor.lib-shared", name })
end

-- Unsaved code: it differs from the loaded library program. Without one, it is code that would be
-- lost: the code that the processor runs counts only for an empty program. The code of a program that
-- this player deleted here isn't unsaved, unless they changed it.
local function is_unsaved(player, proc, after)
  local text = gui.source_text(player) or ""
  local current, shared = gui.library_current(player)
  local entry = current and library.get(shelf_of(player, shared), current)
  if entry then return text ~= entry.source end
  local deleted = proc.deleted
  if deleted and deleted.by == player.index and deleted.source == text then return false end
  return text:find("%S") ~= nil and (after == "new" or text ~= proc.source)
end

local function ask_save(player, after, load_name, load_shared)
  local current, shared = gui.library_current(player)
  local there = current and library.get(shelf_of(player, shared), current)
  gui.ask_save(player, after, there and can_change(player, shared) and current or nil,
    load_name, load_shared)
end

-- Clicking a name in the Library.
local function lib_load(player, proc, name, shared)
  local entry = library.get(shelf_of(player, shared), name)
  if entry and entry.source ~= gui.source_text(player) and is_unsaved(player, proc, "load") then
    return ask_save(player, "load", name, shared)
  end
  load_program(player, proc, name, shared)
end

-- The + button: an empty program in the editor. The processor runs its own on until Run.
local function start_empty(player, proc)
  gui.disarm_library(player)
  gui.show_library_name(player, nil)
  switch_program(player, "")
  proc.draft = proc.source ~= "" and "" or nil
  set_current(player, nil)
  gui.library_message(player, { "macroprocessor.lib-new-started" })
  gui.back_to_editor(player)
end

local function lib_new(player, proc)
  if is_unsaved(player, proc, "new") then return ask_save(player, "new") end
  start_empty(player, proc)
end

-- Text that isn't saved in the library stays on the processor as a draft.
local function close_editor(player)
  save_draft(player)
  gui.close(player)
end

-- Escape, E or the X. Text that was there when the editor opened was asked about before.
local function request_close(player)
  local unit = storage.open_guis[player.index]
  local proc = unit and storage.processors[unit]
  if proc and gui.typed(player) and is_unsaved(player, proc, "close") then return ask_save(player, "close") end
  close_editor(player)
end

-- Copies programs to the player's own list. find(name) returns { source, imports|nil } or nil. A different
-- program of the player with the same name is replaced only by a second click (armed), unless the one in
-- My blueprints is known to be newer. what: see gui.arm_copy. Returns how many were copied and how many differ and weren't, or nil after an error.
local function copy_programs(player, names, find, shared, what)
  local shelf = library.private(player.index)
  local armed = gui.copy_armed(player, shared) == what
  local open, open_shared = gui.library_current(player)
  local copied, differ, imported, err = 0, 0, 0, nil
  local function copy(name, from)
    local ok, e = library.save(shelf, name, from.source, player.name, game.tick)
    if ok then blueprints.remember(library.get(shelf, name), from) else err = e end
    return ok
  end
  -- (for one program the player was asked about unsaved code, but not for all of them)
  local function outdated(name, own)
    return not shared and blueprints.state(player, name) == "newer"
      and not (what == gui.COPY_ALL and open == name and not open_shared and gui.source_text(player) ~= own.source)
  end
  for _, name in ipairs(names) do
    local from, own = find(name), library.get(shelf, name)
    if from and own and own.source ~= from.source and not armed and not outdated(name, own) then
      differ = differ + 1
      from = nil -- (its imports aren't copied either)
    elseif from and not (own and own.source == from.source) then
      local shown = own and open == name and not open_shared and gui.source_text(player) == own.source
      if not copy(name, from) then break end
      copied = copied + 1
      if shown then show_text(player, from.source) end -- (it is open without changes: show the new text)
    end
    -- the player's own programs that it imports, where there are none of that name
    local imports = {}
    for n in pairs(from and from.imports or {}) do imports[#imports + 1] = n end
    for _, n in ipairs(library.sort(imports)) do
      if library.clean_name(n) == n and not split_import(n) and not library.get(shelf, n) then
        local import = find(n) or { source = from.imports[n] }
        if type(import.source) == "string" and copy(n, import) then imported = imported + 1 end
      end
    end
    if err then break end
  end
  refresh_libraries(shelf)
  if err then
    gui.library_message(player, err)
    return nil
  end
  if differ > 0 then gui.arm_copy(player, shared, what) end
  return copied + imported, differ, imported
end

local function copied_note(player, copied, differ)
  if differ > 0 then
    return gui.library_message(player, { "macroprocessor.copy-differ", copied, differ }, true)
  end
  gui.library_message(player, { copied > 0 and "macroprocessor.copy-done" or "macroprocessor.copy-none", copied })
end

-- The copy button of the Shared library (shared = true) or a library mod (its prefix): the highlighted
-- program, or all of them with Shift. A copied program of a library mod is loaded, to edit it.
local function copy_shared(player, proc, all, shared)
  local from = shelf_of(player, shared)
  local name, current_shared = gui.library_current(player)
  if not all and not (name and current_shared == shared and library.get(from, name)) then
    gui.disarm_library(player)
    return gui.library_message(player, { "macroprocessor.lib-pick-shared" })
  end
  local copied, differ = copy_programs(player, all and library.names(from) or { name },
    function(n) return library.get(from, n) end, shared, all and gui.COPY_ALL or name)
  if not copied then return end
  if all then return copied_note(player, copied, differ) end
  if differ > 0 then return gui.library_message(player, { "macroprocessor.copy-replace", name }, true) end
  -- (not over code that the player changed)
  if shared ~= true and gui.source_text(player) == library.get(from, name).source then
    load_program(player, proc, name, false)
  end
  gui.library_message(player, { copied > 0 and "macroprocessor.copy-one" or "macroprocessor.copy-same", name })
end

-- A program of My blueprints: a copy in My programs, which is then loaded.
local function copy_and_load(player, proc, name)
  local programs = blueprints.get(player).programs
  local older = blueprints.state(player, name) == "older"
  local copied, differ, imported = copy_programs(player, { name }, function(n) return programs[n] end, false, name)
  if not copied then return end
  if differ > 0 then
    return gui.library_message(player, { older and "macroprocessor.copy-replace-newer" or "macroprocessor.copy-replace", name }, true)
  end
  load_program(player, proc, name, false)
  if imported > 0 then
    gui.library_message(player, { "macroprocessor.copy-imports", name, imported })
  elseif copied > 0 then
    gui.library_message(player, { "macroprocessor.copy-one", name })
  end
end

local function book_copy(player, proc, name)
  local program = blueprints.get(player).programs[name]
  if not program then return end
  -- (a program that needs a second click is asked about first, and then unsaved code)
  local state = blueprints.state(player, name)
  local sure = state ~= "differs" and state ~= "older" or gui.copy_armed(player, false) == name
  if sure and program.source ~= gui.source_text(player) and is_unsaved(player, proc, "load") then
    return ask_save(player, "copy", name)
  end
  copy_and_load(player, proc, name)
end

local function book_copy_all(player)
  local programs = blueprints.get(player).programs
  local copied, differ = copy_programs(player, blueprints.names(player), function(n) return programs[n] end, false, gui.COPY_ALL)
  if copied then copied_note(player, copied, differ) end
end

-- Closes the editor and puts the book in the player's hand.
local BOOK = "[book]" -- (no program can have this name)
local function give_book(player, sure)
  local waiting = blueprints.read(player).waiting
  if waiting and not sure then
    gui.refresh_blueprints(player)
    gui.arm_copy(player, false, BOOK)
    return gui.library_message(player, { "macroprocessor.book-waiting" }, true)
  end
  if not player.clear_cursor() then
    return gui.library_message(player, { "macroprocessor.book-hand-full" })
  end
  local ok, again, differ = pcall(blueprints.give_book, player, "Macroprocessor programs", function(source, saved, chosen, from_book)
    local function in_book(name) return not split_import(name) and chosen[name] or nil end
    local modules
    if from_book then
      -- what it carries, but the programs that are in the book as they are there
      local texts = {}
      for name, text in pairs(saved) do texts[name] = in_book(name) or text end
      local library = from_library(player.force.index, player.index)
      modules = from_saved(texts, function(name) return in_book(name) or library(name) end)
    else
      local library = library_then(player.force.index, player.index, saved)
      modules = function(name) return in_book(name) or library(name) end
    end
    local prog = compile(source, { modules = modules })
    if not prog then return saved end
    return next(prog.imports or {}) and prog.imports or nil
  end)
  if not ok then
    log("macroprocessor: can't make the blueprint book: " .. tostring(again))
    pcall(function() player.cursor_stack.clear() end)
    return gui.library_message(player, { "macroprocessor.book-failed" })
  end
  close_editor(player)
  -- (never "delete the old book" when it may have programs that this one doesn't)
  player.print({ waiting and "macroprocessor.book-given-waiting" or again and "macroprocessor.book-given-again"
    or "macroprocessor.book-given" })
  if differ[1] then
    local names = table.concat(differ, ", ", 1, math.min(#differ, 10)) .. (differ[11] and ", ..." or "")
    player.print({ "macroprocessor.book-given-differ", names })
  end
end

local function book_save(player, proc)
  local sure = gui.copy_armed(player, false) == BOOK
  gui.disarm_library(player)
  if gui.typed(player) and is_unsaved(player, proc, "close") then return ask_save(player, "book") end
  if not library.names(library.private(player.index))[1] then
    return gui.library_message(player, { "macroprocessor.book-no-programs" })
  end
  give_book(player, sure)
end

-- Goes on with what the question was about.
local function after_question(player)
  local after, name, shared = gui.question(player)
  gui.close_question(player)
  if after == "close" then return close_editor(player) end
  local unit = storage.open_guis[player.index]
  local proc = unit and storage.processors[unit]
  if not proc then return end
  if after == "new" then return start_empty(player, proc) end
  if after == "book" then
    gui.back_to_editor(player)
    if not library.names(library.private(player.index))[1] then
      return gui.library_message(player, { "macroprocessor.book-no-programs" })
    end
    return give_book(player)
  end
  if after == "copy" then copy_and_load(player, proc, name) else load_program(player, proc, name, shared) end
  gui.back_to_editor(player)
end

local function cancel_question(player)
  gui.close_question(player)
  gui.back_to_editor(player)
end

-- Save in the question, or Enter in its name field.
answer_save = function(player)
  local text, armed = gui.question_name(player)
  if not text then
    local current, shared = gui.library_current(player)
    -- (a teammate deleted it in the meantime: ask for a name)
    if not current then return ask_save(player, gui.question(player)) end
    if save_as(player, shelf_of(player, shared), current) then after_question(player) end
    return
  end
  local name, err = library.clean_name(text)
  if not name then return gui.library_message(player, err) end
  local shelf = library.private(player.index)
  local existing = library.get(shelf, name)
  if existing and existing.source ~= (gui.source_text(player) or "") and armed ~= name then
    gui.arm_question(player, name)
    if is_reserved(name, false) then
      return gui.library_message(player, { "macroprocessor.ask-exists-reserved", name })
    end
    return gui.library_message(player, { "macroprocessor.ask-exists", name })
  end
  if armed ~= name and is_reserved(name, false) then -- (after a save, this window and its note are gone)
    gui.arm_question(player, name)
    return gui.library_message(player, { "macroprocessor.ask-reserved", name })
  end
  if save_as(player, shelf, name) then after_question(player) end
end

local function undo_edit(player, proc, redo)
  gui.disarm_library(player)
  gui.undo(player, redo)
  gui.refresh(player, proc)
end

local function on_gui_closed(event)
  local el = event.element
  if el and el.valid and el.name == gui.FRAME then
    local player = game.get_player(event.player_index)
    -- (with the question open, it is the question that took the editor's place)
    if not gui.question(player) then request_close(player) end
  elseif el and el.valid and el.name == gui.SAVE_FRAME then
    -- Escape in the question: closes the editor without saving, or drops the + or the load
    local player = game.get_player(event.player_index)
    local after = gui.question(player)
    if after == "close" then after_question(player) elseif after then cancel_question(player) end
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
  if gui.question(player) then
    if action == "ask_save" then return answer_save(player) end
    if action == "ask_discard" then return after_question(player) end
    if action == "ask_cancel" then return cancel_question(player) end
    return gui.question_to_front(player)
  end
  if action == "close" then return request_close(player) end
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
  if action == "undo" or action == "redo" then return undo_edit(player, proc, action == "redo") end
  if action == "lib_load" then return lib_load(player, proc, el.tags.name, el.tags.shared or false) end
  if action == "lib_save" then return lib_save_button(player, false) end
  if action == "lib_deploy" then return lib_save_button(player, true) end
  if action == "lib_delete" then return lib_delete(player, false) end
  if action == "lib_delete_shared" then return lib_delete(player, true) end
  if action == "lib_share" then return lib_share(player) end
  if action == "lib_copy_shared" then return copy_shared(player, proc, event.shift, true) end
  if action == "lib_copy_pack" then
    local _, from = gui.library_current(player) -- the library mod of the highlighted program
    if type(from) == "string" then return copy_shared(player, proc, event.shift, from) end
    gui.disarm_library(player)
    return gui.library_message(player, { "macroprocessor.lib-pick-pack" })
  end
  if action == "book_copy" then return book_copy(player, proc, el.tags.name) end
  if action == "book_copy_all" then return book_copy_all(player) end
  if action == "book_save" then return book_save(player, proc) end
  if action == "lib_save_copy" then return lib_save_copy(player) end
  if action == "lib_rename" then return lib_rename(player) end
  if action == "lib_new" then return lib_new(player, proc) end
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
      start_from_editor(proc, text, player.index)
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
      start_from_editor(proc, text, player.index)
      if proc.vm then pause_program(proc) end
    end
  elseif action == "stop" then
    save_draft(player)
    stop_program(proc)
  elseif action == "reset" then
    start_from_editor(proc, text, player.index) -- stop, then run from the top
  end
  gui.refresh(player, proc)
  gui.refresh_counts(player)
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
    proc.written = nil -- the game drops signals of removed mods from the outputs
    ensure_outputs(proc)
    local lines = not storage.stamps_marked and gui.console_lines(proc)
    if lines then vm_mod.mark_old_stamps(lines) end
    recompile_after_update(proc)
    -- (a processor from before owners existed has none: the next player to compile it owns it)
  end
  sweep_import_texts()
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
script.on_event(defines.events.on_blueprint_settings_pasted, on_blueprint_settings_pasted)
script.on_event(defines.events.on_player_setup_blueprint, on_setup_blueprint)
script.on_event(defines.events.on_tick, on_tick)
script.on_event(defines.events.on_gui_opened, on_gui_opened)
script.on_event(defines.events.on_gui_closed, on_gui_closed)

script.on_event(defines.events.on_gui_click, on_gui_click)
script.on_event(defines.events.on_gui_confirmed, on_gui_confirmed)
script.on_event(defines.events.on_gui_text_changed, on_gui_text_changed)
script.on_event(defines.events.on_string_translated, function(event)
  gui.time_translated(game.get_player(event.player_index), event.id, event.result)
end)
script.on_event(defines.events.on_player_created, display.refresh)
script.on_event(defines.events.on_player_display_scale_changed, display.refresh)
script.on_event(defines.events.on_forces_merged, display.forces_merged)
script.on_event(defines.events.on_forces_merging, function(event)
  -- runs before the entities change force: clashing names that merge renamed are followed
  -- (each processor once: "a" can become "a (2)" while the old "a (2)" is renamed too)
  local renamed = library.merge(event.source.index, event.destination.index)
  for _, proc in pairs(storage.processors) do
    if proc.lib_name and renamed[proc.lib_name] and proc.entity.valid
        and linked_to(proc, library.shared(event.source.index)) then
      proc.lib_name = renamed[proc.lib_name]
    end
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
    player.print("Macroprocessor stats are already being measured. That can take up to 5 minutes.")
    return
  end
  player.print(string.format("Timing Macroprocessors for %d ticks (%.1f seconds)...", ticks, ticks / 60))
end
commands.add_command("macroprocessor-stats",
  "[ticks] - Times the Macroprocessors of your force for a while (default 300 ticks, 5 seconds) and lists the busiest. Admins see those of all forces.",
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
  -- player_index (optional): whose own programs plain imports come from.
  set_source = function(unit, source, player_index)
    local proc = storage.processors[unit]
    if not proc then return "no macroprocessor " .. tostring(unit) end
    if type(source) ~= "string" then return "source must be a string, got " .. type(source) end
    start_from_editor(proc, source, player_index)
    proc.lib_unrun = proc.lib_name ~= nil or nil -- (the text didn't come from the program it is linked to)
    for player_index, u in pairs(storage.open_guis) do -- open editors show the new text
      local player = u == unit and game.get_player(player_index)
      if player then show_text(player, source) end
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
