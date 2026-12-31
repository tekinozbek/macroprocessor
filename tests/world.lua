-- A small stand-in for Factorio, to run the whole mod (control.lua and all of script/, the editor
-- too) outside the game. It is as strict as the game where that has mattered:
--   * reading a property that isn't listed here, or anything of a removed entity, is an error
--   * circuit networks are real: signals only travel along wires, and arrive one tick later
--   * whole-wire reads come in no useful order, without `type` for items and `quality` for normal
--   * events reach a handler only through its filters
--   * the tags of a GUI element are a copy, and only the properties the game has can be written
--   * only the parts of Lua that the game has are there, and a new global is an error
--   * `game` and `storage` aren't there while control.lua loads, and on_load can't change `storage`
-- Not covered: GUI elements aren't saved (a loaded map has no open editor), the styles and sprites of
-- GUI elements aren't checked, and w.press() and the like raise only the events they name.
-- Every world has its own globals and modules, so an old release can run next to this code.
--
--   local w = World.new()                 -- a new map (World.new({ read = f }): files from f(path))
--   local proc, entity = w.build({ source = "output.A = input.B", player = 1 })
--   w.wire(entity, "output_red", entity, "input_red")
--   w.tick(5)
--   w.out(entity)                         -- "red: ... green: ..."
--   local later = World.load(w.save())    -- the save, loaded in a new world

local M = {}

local EVENTS = { "on_tick", "on_built_entity", "on_robot_built_entity", "on_space_platform_built_entity",
  "script_raised_built", "script_raised_revive", "on_entity_cloned", "on_entity_died", "on_post_entity_died",
  "on_player_mined_entity", "on_robot_mined_entity", "on_space_platform_mined_entity", "on_player_removed",
  "on_player_left_game", "on_undo_applied", "on_object_destroyed", "on_entity_settings_pasted",
  "on_blueprint_settings_pasted", "on_player_setup_blueprint", "on_gui_opened", "on_gui_closed", "on_gui_click",
  "on_gui_confirmed", "on_gui_text_changed", "on_gui_selection_state_changed", "on_forces_merging", "on_forces_merged",
  "on_player_created", "on_player_display_scale_changed", "on_string_translated" }

-- The game's numbers: an input connector has the same number as a plain circuit connector.
local CONNECTORS = { circuit_red = 1, circuit_green = 2, combinator_input_red = 1, combinator_input_green = 2,
  combinator_output_red = 3, combinator_output_green = 4, pole_copper = 5 }
local SIDES = { input_red = 1, input_green = 2, output_red = 3, output_green = 4, red = 1, green = 2 }
local STATUS = { "working", "no_power", "low_power", "frozen", "normal", "disabled" }

-- The parts of Lua the game has (not os, io, coroutine, dofile, loadfile or collectgarbage).
local LUA = [[ assert error getmetatable ipairs load next pairs pcall print rawequal rawget rawlen rawset select setmetatable
  tonumber tostring type xpcall _VERSION bit32 math string table ]]

local QUALITIES = { normal = 0, uncommon = 1, rare = 2, epic = 3, legendary = 5 }

local function set_of(names)
  local t = {}
  for name in names:gmatch("%S+") do t[name] = { name = name } end
  return t
end

-- Some of the game's prototypes, with the name clashes that matter ("stone-furnace" is an item, an
-- entity and a recipe).
local function base_prototypes()
  local p = {
    item = set_of("iron-plate copper-plate steel-plate stone stone-brick stone-furnace iron-gear-wheel coal iron-ore copper-ore macroprocessor"),
    fluid = set_of("water steam crude-oil"),
    entity = set_of("stone-furnace iron-ore small-biter macroprocessor"),
    recipe = set_of("iron-gear-wheel stone-furnace advanced-oil-processing small-biter"),
    space_location = set_of("nauvis vulcanus advanced-oil-processing"),
    asteroid_chunk = set_of("metallic-asteroid-chunk nauvis"),
    virtual_signal = set_of("signal-red signal-green signal-yellow signal-blue signal-anything signal-everything signal-each"),
    quality = set_of("metallic-asteroid-chunk"),
    mod_data = {},
  }
  for c in ("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"):gmatch(".") do
    p.virtual_signal["signal-" .. c] = { name = "signal-" .. c }
  end
  for name, level in pairs(QUALITIES) do p.quality[name] = { name = name, level = level } end
  return p
end

local function strict(what, t)
  return setmetatable(t, { __index = function(_, k) error(what .. " doesn't contain key " .. tostring(k), 2) end })
end

local function wrap(n)
  n = n % 4294967296
  return n >= 2147483648 and n - 4294967296 or n
end

local function read_file(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("*a")
  f:close()
  return (s:gsub("\r\n", "\n"))
end
M.read_file = read_file

local function sorted_keys(t)
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b)
    if type(a) ~= type(b) then return type(a) < type(b) end
    if type(a) == "boolean" then return a and not b end
    return a < b
  end)
  return keys
end
M.sorted_keys = sorted_keys

local function signal_key(s) return (s.type or "item") .. ":" .. s.name .. "@" .. (s.quality or "normal") end

-- Saves -----------------------------------------------------------------------

-- Lua source that rebuilds `value`: plain data, and entities by unit number (E(n)). A table that is
-- reached twice stays one table, as in a real save.
function M.serialize(value, unit_of)
  local uses, shared, order = {}, {}, {}
  local function count(v)
    if type(v) ~= "table" or (unit_of and unit_of(v)) then return end
    uses[v] = (uses[v] or 0) + 1
    if uses[v] == 2 then order[#order + 1] = v shared[v] = #order end
    if uses[v] > 1 then return end
    if getmetatable(v) ~= nil and not rawget(v, "_tag") then error("a table with a metatable can't be saved") end
    for _, k in ipairs(sorted_keys(v)) do count(v[k]) end
  end
  count(value)
  local out
  local function fields(v)
    local parts, n = {}, #v
    for i = 1, n do parts[i] = out(v[i]) end
    for _, k in ipairs(sorted_keys(v)) do
      if not (type(k) == "number" and k >= 1 and k <= n and k % 1 == 0) then
        local tk = type(k)
        if tk ~= "string" and tk ~= "number" and tk ~= "boolean" then error("a " .. tk .. " key can't be saved") end
        local name = tk == "string" and k:match("^[%a_][%w_]*$") and not M.LUA_WORDS[k] and k or "[" .. out(k) .. "]"
        parts[#parts + 1] = name .. "=" .. out(v[k])
      end
    end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  function out(v)
    local t = type(v)
    if t == "string" then return (string.format("%q", v):gsub("\\\n", "\\n"):gsub("\r", "\\r")) end
    if t == "boolean" or t == "nil" then return tostring(v) end
    if t == "number" then
      if v ~= v then return "0/0" end
      if v == math.huge then return "1/0" elseif v == -math.huge then return "-1/0" end
      if v == 0 and 1 / v < 0 then return "-0.0" end
      local whole = v % 1 == 0 and math.abs(v) < 2 ^ 53
      -- (Lua 5.3 and newer have ints and floats)
      return string.format(whole and "%d" or "%.17g", v) .. (whole and math.type and math.type(v) == "float" and ".0" or "")
    end
    if t ~= "table" then error("a " .. t .. " can't be saved") end
    local unit = unit_of and unit_of(v)
    if unit then return "E(" .. unit .. ")" end
    if shared[v] then return "S[" .. shared[v] .. "]" end
    return fields(v)
  end
  local lines = { "local E, F = ...", "local S = {}", "for i = 1, " .. #order .. " do S[i] = {} end" }
  for i, v in ipairs(order) do lines[#lines + 1] = "F(S[" .. i .. "], " .. fields(v) .. ")" end
  lines[#lines + 1] = "return " .. out(value)
  return table.concat(lines, "\n") .. "\n"
end

M.LUA_WORDS = {}
for word in ("and break do else elseif end false for function goto if in local nil not or repeat return then true until while")
  :gmatch("%a+") do M.LUA_WORDS[word] = true end

local function fill(t, from)
  for k, v in pairs(from) do t[k] = v end
end

function M.deserialize(text, entity_of)
  return assert(load(text, "=save", "t", { }))(entity_of, fill)
end

-- GUI elements ------------------------------------------------------------------

local function words(s)
  local t = {}
  for word in s:gmatch("%S+") do t[word] = true end
  return t
end
local GUI_TYPES = words([[button sprite-button checkbox flow frame label line progressbar table textfield radiobutton
  sprite scroll-pane drop-down list-box choose-elem-button text-box slider empty-widget tabbed-pane tab switch]])
-- what can be written, and what only add() takes
local GUI_KEYS = words([[tags style text caption tooltip visible enabled items selected_index value state sprite number
  toggled location auto_center word_wrap read_only selectable ignored_by_interaction drag_target name
  horizontal_scroll_policy vertical_scroll_policy elem_value switch_state lose_focus_on_confirm
  clear_and_focus_on_right_click]])
local ADD_KEYS = words("type direction index column_count mouse_button_filter")

local function gui_element(spec, parent, player_index)
  local props = { valid = true, visible = true, enabled = true, text = "", caption = "", tooltip = "", items = {},
    selected_index = 0, player_index = player_index, children = {}, parent = parent }
  local tags = {}
  local e = {}
  local style = {}
  local function alive() if not props.valid then error("LuaGuiElement was removed", 3) end end
  local methods = {}
  function methods.add(s)
    alive()
    assert(GUI_TYPES[s.type], "a GUI element can't have the type " .. tostring(s.type))
    if s.name then assert(not e[s.name], "a GUI element called " .. tostring(s.name) .. " already exists here") end
    local c = gui_element(s, e, player_index)
    props.children[#props.children + 1] = c
    return c
  end
  function methods.destroy()
    alive()
    local function kill(x)
      for _, c in ipairs(x.children) do kill(c) end
      rawget(x, "_props").valid = false
    end
    kill(e)
    if parent then
      local list = rawget(parent, "_props").children
      for i, c in ipairs(list) do if c == e then table.remove(list, i) break end end
    end
  end
  function methods.clear()
    alive()
    for i = #props.children, 1, -1 do props.children[i].destroy() end
  end
  function methods.get_item(i) return props.items[i] end
  for _, m in ipairs({ "focus", "bring_to_front", "force_auto_center", "scroll_to_bottom", "scroll_to_top", "scroll_to_element", "select",
      "select_all", "scroll_to_left" }) do methods[m] = alive end
  rawset(e, "_props", props)
  setmetatable(e, {
    __index = function(_, k)
      if k == "valid" then return props.valid end
      alive()
      if k == "tags" then
        local copy = {}
        fill(copy, tags)
        return copy
      end
      if k == "style" then return style end
      if methods[k] then return methods[k] end
      if k == "children" then
        local copy = {}
        for i, c in ipairs(props.children) do copy[i] = c end
        return copy
      end
      if props[k] ~= nil then return props[k] end
      for _, c in ipairs(props.children) do if c.name == k then return c end end
    end,
    __newindex = function(_, k, v)
      alive()
      if k == "tags" then
        tags = {}
        fill(tags, v)
      elseif not GUI_KEYS[k] then error("LuaGuiElement key " .. tostring(k) .. " can't be written", 2)
      elseif k ~= "style" then
        props[k] = v
      end
    end,
  })
  for k, v in pairs(spec) do
    if ADD_KEYS[k] then props[k] = v
    elseif k ~= "style" then e[k] = v end
  end
  return e
end
M.gui_element = gui_element

-- A new table with the parts of Lua that a mod can use in the game.
function M.lua_globals()
  local env = {}
  for name in LUA:gmatch("%S+") do env[name] = _G[name] end
  env.debug = { getinfo = debug.getinfo, traceback = debug.traceback }
  env.table_size = function(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
  end
  return env
end

-- Blueprints and books --------------------------------------------------------------

-- An item stack that can hold a blueprint or a book, as far as the mod uses one.
local function item_stack()
  local item -- { name, label, entities, slots }
  local s = {}
  local methods = {
    clear = function() item = nil end,
    set_stack = function(spec)
      item = { name = spec.name }
      if spec.name == "blueprint-book" then item.slots = {} end
      return true
    end,
    is_blueprint_setup = function() return item.entities ~= nil end,
    set_blueprint_entities = function(list)
      assert(item.name == "blueprint" and list[1].entity_number == 1 and list[1].position.x)
      item.entities = {}
      fill(item.entities, list)
      for i, e in ipairs(list) do -- (tags are copied, and hold only plain values)
        item.entities[i] = M.deserialize(M.serialize(e, function() end), function() end)
      end
    end,
    get_inventory = function(id)
      assert(id == "item_main" and item.slots)
      return setmetatable({}, {
        __len = function() return #item.slots + 1 end, -- (a book has an empty slot at the end)
        __index = function(_, k)
          if type(k) == "number" then return item.slots[k] or item_stack() end
          assert(k == "insert", "LuaInventory doesn't contain key " .. tostring(k))
          return function(spec)
            local new = item_stack()
            new.set_stack(spec)
            item.slots[#item.slots + 1] = new
            return 1
          end
        end,
      })
    end,
  }
  return setmetatable(s, {
    __index = function(_, k)
      if k == "valid_for_read" then return item ~= nil end
      if k == "_item" then return item end
      if k == "is_blueprint" then return item.name == "blueprint" end
      if k == "is_blueprint_book" then return item.name == "blueprint-book" end
      if k == "label" then return item.label end
      return methods[k] or error("LuaItemStack doesn't contain key " .. tostring(k), 2)
    end,
    __newindex = function(_, k, v)
      assert(k == "label" or k == "preview_icons", "LuaItemStack key " .. tostring(k) .. " can't be written")
      item[k] = v
    end,
  })
end

-- The record of an item in the blueprint library (read-only, as in My blueprints).
function M.record(stack)
  local item = stack._item
  local r = { valid = true, is_preview = false, type = item.name, label = item.label }
  if item.slots then
    r.contents = {}
    for i, slot in ipairs(item.slots) do r.contents[i] = M.record(slot) end
  else
    local entities = item.entities or {}
    r.get_blueprint_entity_count = function() return #entities end
    r.get_blueprint_entity_tag = function(i, tag)
      assert(entities[i], "Index out of bounds")
      return (entities[i].tags or {})[tag]
    end
  end
  return strict("LuaRecord", r)
end

-- The world ---------------------------------------------------------------------

function M.new(opts)
  opts = opts or {}
  local read = opts.read or read_file
  local from = opts.save and M.deserialize(opts.save, function() end) -- (its storage is read below)
  local w = { entities = {}, players = {}, logged = {} }
  local handlers, filters, regs = {}, {}, {}
  local destroyed = {}
  local next_unit, next_reg = from and from.next_unit or 100, from and from.next_reg or 0
  local env = M.lua_globals()

  -- defines, prototypes and settings
  local defines = { events = {}, wire_connector_id = CONNECTORS, entity_status = {}, wire_origin = { player = 1, script = 2 }, inventory = { item_main = "item_main" } }
  for i, name in ipairs(EVENTS) do defines.events[name] = i - 1 end
  for i, name in ipairs(STATUS) do defines.entity_status[name] = i end
  for k, v in pairs(defines) do
    local copy = {}
    fill(copy, v)
    defines[k] = strict("defines." .. k, copy)
  end
  env.defines = strict("defines", defines)
  w.defines = env.defines

  local prototypes = opts.prototypes or base_prototypes()
  if opts.mod_data then prototypes.mod_data = opts.mod_data end -- what other mods add (script/packs.lua)
  local settings = { global = {}, player = {} }
  env.settings = settings
  local function data_stage(path, get)
    local data = { extend = function(_, list) for _, p in ipairs(list) do get(p) end end }
    assert(load(read(path), "=" .. path, "t", setmetatable({ data = data }, { __index = _G })))()
  end
  data_stage("settings.lua", function(p)
    local kind = p.setting_type == "runtime-global" and "global" or "player"
    settings[kind][p.name] = { value = p.default_value }
  end)
  data_stage("prototypes/signals.lua", function(p)
    if p.type == "virtual-signal" then prototypes.virtual_signal[p.name] = { name = p.name } end
  end)
  env.prototypes = strict("prototypes", prototypes)

  -- entities. state[e] is what the game knows about e; reading e checks it
  local state = {}
  local PLAIN = { name = true, unit_number = true, position = true, status = true, surface_index = true,
    is_freezable = true, frozen = true, last_user = true, combinator_description = true, destructible = true }
  local WRITABLE = { destructible = true, combinator_description = true, last_user = true }
  local forces = {}
  for i = 1, 3 do forces[i] = strict("LuaForce", { index = i, name = "force-" .. i, valid = true }) end
  local surface
  local now_nets -- what read_networks() found, until a wire or an output changes

  local function network_signals(node) -- { key = {signal, count} } of a connector's network
    local net = w.networks and w.networks[node]
    return net or {}
  end

  local function control_behavior(s)
    s.sections = s.sections or {}
    local function section(i)
      local data = s.sections[i]
      if not data then return nil end
      return setmetatable({}, {
        __index = function(_, k)
          if k == "filters" then return data end
          error("LuaLogisticSection doesn't contain key " .. tostring(k), 2)
        end,
        __newindex = function(_, k, list)
          assert(k == "filters", "LuaLogisticSection doesn't contain key " .. tostring(k))
          if w.fail_outputs then error("the outputs can't be set (a test asked for this)") end
          local new = {}
          for j, f in ipairs(list) do
            local v = f.value
            local group = ({ item = "item", fluid = "fluid", virtual = "virtual_signal", entity = "entity",
              recipe = "recipe", ["space-location"] = "space_location", ["asteroid-chunk"] = "asteroid_chunk",
              quality = "quality" })[v.type or "item"]
            assert(group and prototypes[group][v.name], "unknown signal " .. tostring(v.type) .. ":" .. tostring(v.name))
            assert(prototypes.quality[v.quality], "a filter needs a quality")
            assert(v.comparator == "=", "a filter with a quality needs a comparator")
            assert(type(f.min) == "number" and f.min % 1 == 0 and f.min >= -2147483648 and f.min <= 2147483647,
              "a filter's min must be a 32-bit integer, got " .. tostring(f.min))
            new[j] = { value = { type = v.type, name = v.name, quality = v.quality }, min = f.min }
          end
          s.sections[i] = new
          now_nets = nil
          s.writes = (s.writes or 0) + 1
        end,
      })
    end
    return strict("LuaConstantCombinatorControlBehavior", {
      get_section = section,
      add_section = function()
        s.sections[#s.sections + 1] = {}
        return section(#s.sections)
      end,
    })
  end

  local connector
  local function new_entity(s)
    local e = {}
    state[e] = s
    if s.valid == nil then s.valid = true end
    s.wires = s.wires or {}
    s.status = s.status or env.defines.entity_status.working
    w.entities[s.unit_number] = e
    local methods = {}
    function methods.get_circuit_network(id)
      for _, c in ipairs(s.wires) do if c.from == id then return { network_id = 1 } end end
    end
    function methods.get_signal(sig, a, b)
      assert(prototypes.quality[sig.quality or "normal"], "unknown quality")
      local key, n = signal_key(sig), 0
      for _, id in ipairs({ a, b }) do
        local got = network_signals(s.unit_number .. ":" .. id)[key]
        n = n + (got and got.count or 0)
      end
      return n
    end
    function methods.get_signals(a, b)
      local sum = {}
      for _, id in ipairs({ a, b }) do
        for key, got in pairs(network_signals(s.unit_number .. ":" .. id)) do
          sum[key] = sum[key] or { signal = got.signal, count = 0 }
          sum[key].count = sum[key].count + got.count
        end
      end
      local keys, list = sorted_keys(sum), {}
      for i = #keys, 1, -1 do -- (the game promises no order: this one is the wrong way round)
        local got = sum[keys[i]]
        list[#list + 1] = { count = got.count, signal = { name = got.signal.name,
          type = got.signal.type ~= "item" and got.signal.type or nil,
          quality = got.signal.quality ~= "normal" and got.signal.quality or nil } }
      end
      return #list > 0 and list or nil
    end
    function methods.get_wire_connector(id, create)
      assert(type(id) == "number", "a wire connector id is a number")
      -- (without create, a side that has no wire yet has no connector)
      if not create and not methods.get_circuit_network(id) then return nil end
      return connector(s, id)
    end
    function methods.get_or_create_control_behavior()
      return control_behavior(s)
    end
    function methods.get_control_behavior()
      return setmetatable({}, { __index = function() return s.parameters end,
        __newindex = function(_, k, v) assert(k == "parameters") s.parameters = v end })
    end
    function methods.destroy()
      s.valid = false
      now_nets = nil
      for _, other in pairs(state) do
        for i = #other.wires, 1, -1 do
          if other.wires[i].unit == s.unit_number then table.remove(other.wires, i) end
        end
      end
      s.wires = {}
      if s.reg then destroyed[#destroyed + 1] = s end
      return true
    end
    return setmetatable(e, {
      __index = function(_, k)
        if k == "valid" then return s.valid end
        if not s.valid then error("LuaEntity API call when LuaEntity was invalid", 2) end
        if methods[k] then return methods[k] end
        if k == "force" then return forces[s.force] end
        if k == "surface" then return surface end
        if k == "last_user" then return s.last_user and w.players[s.last_user] end
        if PLAIN[k] then return s[k] end
        error("LuaEntity doesn't contain key " .. tostring(k), 2)
      end,
      __newindex = function(_, k, v)
        if not s.valid then error("LuaEntity API call when LuaEntity was invalid", 2) end
        if not WRITABLE[k] then error("LuaEntity key " .. tostring(k) .. " can't be written", 2) end
        s[k] = v
      end,
    })
  end

  local COLOR = { "red", "green", "red", "green" }
  local function connect(a, ida, b, idb)
    if COLOR[ida] ~= COLOR[idb] or not COLOR[ida] then return false end -- a red wire has two red ends
    now_nets = nil
    a.wires[#a.wires + 1] = { from = ida, unit = b.unit_number, to = idb }
    b.wires[#b.wires + 1] = { from = idb, unit = a.unit_number, to = ida }
    return true
  end
  local connectors = setmetatable({}, { __mode = "k" })
  function connector(s, id)
    local c = { connect_to = function(other, _, origin)
      assert(connectors[other], "connect_to needs a wire connector")
      local o = connectors[other]
      return connect(s, id, o.s, o.id)
    end }
    connectors[c] = { s = s, id = id }
    return c
  end

  -- What is on every network now. The mod sees it from the next tick on, like any combinator.
  local function read_networks()
    if now_nets then return now_nets end
    local parent = {}
    local function root(n)
      parent[n] = parent[n] or n
      while parent[n] ~= n do n = parent[n] end
      return n
    end
    for _, unit in ipairs(sorted_keys(w.entities)) do
      local s = state[w.entities[unit]]
      for _, c in ipairs(s.wires) do parent[root(unit .. ":" .. c.from)] = root(c.unit .. ":" .. c.to) end
    end
    local sums = {}
    for _, unit in ipairs(sorted_keys(w.entities)) do
      local s = state[w.entities[unit]]
      if s.valid and s.sections and s.name ~= "macroprocessor" then
        for id = 1, 2 do
          local r = root(unit .. ":" .. id)
          sums[r] = sums[r] or {}
          for _, section in ipairs(s.sections) do
            for _, f in ipairs(section) do
              local key = signal_key(f.value)
              local got = sums[r][key] or { signal = f.value, count = 0 }
              sums[r][key] = { signal = f.value, count = wrap(got.count + f.min) }
            end
          end
        end
      end
    end
    for _, sum in pairs(sums) do
      for key, got in pairs(sum) do if got.count == 0 then sum[key] = nil end end
    end
    local nets = {}
    for n in pairs(parent) do nets[n] = sums[root(n)] or {} end
    now_nets = nets
    return nets
  end

  surface = strict("LuaSurface", { index = 1, name = "nauvis",
    create_entity = function(spec)
      next_unit = next_unit + 1
      assert(spec.name == "macroprocessor-output", "unexpected entity " .. tostring(spec.name))
      return new_entity({ name = spec.name, unit_number = next_unit, position = spec.position, force = spec.force.index,
        surface_index = 1 })
    end,
    find_entities_filtered = function() return w.ghosts or {} end,
  })

  -- the runtime API
  local game = strict("LuaGameScript", { tick = from and from.tick or 0, players = w.players,
    get_player = function(i) return w.players[i] end, get_surface = function() return surface end })
  w.game = game
  env.log = function(m) w.logged[#w.logged + 1] = tostring(m) end
  env.helpers = strict("LuaHelpers", { is_valid_sprite_path = function(path) return not (w.no_sprite and w.no_sprite[path]) end, create_profiler = function()
    return { reset = function() end, stop = function() end, add = function() end, divide = function() end }
  end })
  env.commands = { add_command = function(name, _, f) w.commands = w.commands or {} w.commands[name] = f end }
  env.remote = { add_interface = function(name, t) w.remotes = w.remotes or {} w.remotes[name] = t end }
  -- drawn texts: drawn[id] = { unit, y, text, mode, ... }. They go with their entity.
  local drawn, next_drawn = from and from.drawn or {}, from and from.next_drawn or 0
  local DRAWN_KEYS = { text = "string", use_rich_text = "boolean", visible = "boolean", players = "table", forces = "table" }
  local function indices(list) -- (an empty list means everyone, like nil)
    local t = {}
    for _, one in ipairs(list or {}) do t[type(one) == "table" and one.index or one] = true end
    return next(t) and t or nil
  end
  local function set_drawn(o, k, v)
    if (k == "players" or k == "forces") then v = indices(v) end
    o[k] = v
  end
  local function render_object(id)
    local o = drawn[id]
    if not (o and w.entities[o.unit] and w.entities[o.unit].valid) then return nil end
    return setmetatable({}, {
      __index = function(_, k)
        assert(drawn[id], "LuaRenderObject was removed")
        if k == "id" then return id end
        if k == "destroy" then return function() drawn[id] = nil end end
        error("LuaRenderObject doesn't contain key " .. tostring(k), 2)
      end,
      __newindex = function(_, k, v)
        local ok = DRAWN_KEYS[k] == type(v) or v == nil and DRAWN_KEYS[k] == "table"
        assert(drawn[id] and ok, "LuaRenderObject key " .. tostring(k) .. " can't be written")
        set_drawn(o, k, v)
      end,
    })
  end
  env.rendering = strict("LuaRendering", {
    draw_text = function(spec)
      local e = spec.target.entity
      assert(type(spec.text) == "string" and spec.color and spec.surface == surface and e.valid, "draw_text")
      next_drawn = next_drawn + 1
      w.draws = (w.draws or 0) + 1
      local o = { text = spec.text, use_rich_text = spec.use_rich_text or false, unit = e.unit_number, y = spec.target.offset[2], alt = spec.only_in_alt_mode or false,
        mode = spec.render_mode or "game", scale = spec.scale or 1, zoom = spec.scale_with_zoom or false,
        visible = spec.visible ~= false }
      set_drawn(o, "players", spec.players)
      set_drawn(o, "forces", spec.forces)
      drawn[next_drawn] = o
      return render_object(next_drawn)
    end,
    get_object_by_id = render_object,
    clear = function(mod) assert(mod == "macroprocessor") for id in pairs(drawn) do drawn[id] = nil end end,
  })
  w.drawn = drawn
  -- What a player sees above an entity in Alt-mode (no player: player 1, or everyone). nil: nothing.
  function w.display(e, player)
    local index, text = player and player.index or next(w.players) and 1, nil
    for _, id in ipairs(sorted_keys(drawn)) do
      local o = drawn[id]
      if o.unit == e.unit_number and (not o.players or o.players[index]) then
        assert(not text, "two texts at once")
        assert(o.alt and o.visible and not o.forces and o.mode == "game", "every force sees it, in Alt-mode only")
        assert(o.use_rich_text == (o.text:find("%[[%a%-]+=") ~= nil), "rich text only where it is needed")
        assert(o.zoom and o.scale == (w.players[index] and w.players[index].display_scale or 1),
          "the same size at every zoom, and it grows with the player's interface scale")
        text = o.text
      end
    end
    return text
  end

  -- map tags: map_tags[id] = { force, position, text }. In a save, a tag is a table with only its id.
  local map_tags, next_tag = from and from.map_tags or {}, from and from.next_tag or 0
  local TAG = {}
  TAG.__index = function(t, k)
    local tag = map_tags[rawget(t, "_tag")]
    if k == "valid" then return tag ~= nil end
    assert(tag, "LuaCustomChartTag was removed")
    if k == "text" then return tag.text end
    if k == "force" then return forces[tag.force] end
    if k == "destroy" then return function() map_tags[rawget(t, "_tag")] = nil end end
    error("LuaCustomChartTag doesn't contain key " .. tostring(k), 2)
  end
  TAG.__newindex = function(t, k, v)
    assert(map_tags[rawget(t, "_tag")] and k == "text" and type(v) == "string", "LuaCustomChartTag key " .. tostring(k))
    map_tags[rawget(t, "_tag")].text = v
    w.tag_writes = (w.tag_writes or 0) + 1
  end
  local function add_tag(force, on, spec)
    assert(on == surface and type(spec.text) == "string" and spec.position.x, "add_chart_tag")
    if w.uncharted then return nil end
    next_tag = next_tag + 1
    map_tags[next_tag] = { force = force, position = { x = spec.position.x, y = spec.position.y }, text = spec.text }
    return setmetatable({ _tag = next_tag }, TAG)
  end
  for i, force in ipairs(forces) do
    rawset(force, "connected_players", {})
    rawset(force, "add_chart_tag", function(on, spec) return add_tag(i, on, spec) end)
  end
  local function load_tags(t, seen)
    if seen[t] or state[t] then return end
    seen[t] = true
    if rawget(t, "_tag") then setmetatable(t, TAG) return end
    for _, v in pairs(t) do if type(v) == "table" then load_tags(v, seen) end end
  end
  w.map_tags = map_tags
  -- The text a player sees on the map at an entity, with the game's Tags option on. nil: nothing.
  function w.map_text(e, player)
    local text
    for _, tag in pairs(map_tags) do
      if tag.force == player.force.index and tag.position.x == e.position.x and tag.position.y == e.position.y then
        assert(not text, "two tags at once")
        text = tag.text
      end
    end
    return text
  end
  env.script = strict("LuaBootstrap", {
    on_event = function(id, f, filter)
      for _, one in ipairs(type(id) == "table" and id or { id }) do handlers[one], filters[one] = f, filter end
    end,
    on_init = function(f) handlers.init = f end,
    on_load = function(f) handlers.load = f end,
    on_configuration_changed = function(f) handlers.conf = f end,
    on_nth_tick = function() end,
    register_on_object_destroyed = function(e)
      local s = state[e]
      if not s.reg then next_reg = next_reg + 1 s.reg = next_reg end
      return s.reg, s.unit_number
    end,
  })
  env._G = env
  local loaded = {}
  env.require = function(name)
    if loaded[name] == nil then
      local path = name:gsub("%.", "/") .. ".lua"
      loaded[name] = assert(load(read(path), "@" .. (opts.label or "") .. path, "t", env))() or true
    end
    return loaded[name]
  end
  -- (game and storage aren't there while control.lua is loaded; a new global wouldn't be saved)
  setmetatable(env, {
    __index = function(_, k)
      if k ~= "game" and k ~= "storage" then error("the game has no global '" .. tostring(k) .. "'", 2) end
    end,
    __newindex = function(_, k) error("'" .. tostring(k) .. "' is assigned as a global: is a `local` missing?", 2) end,
  })
  w.require = env.require
  w.env = env

  local function passes(list, entity)
    if not list then return true end
    for _, f in ipairs(list) do
      if f.filter == "name" and entity.name == f.name then return true end
      if f.filter == "type" then return true end
    end
    return false
  end
  -- Raises an event as the game does: only to a handler whose filter takes the entity.
  function w.raise(name, data)
    local id = env.defines.events[name]
    data = data or {}
    data.name, data.tick = id, game.tick
    local entity = data.entity or data.destination
    if handlers[id] and (not entity or passes(filters[id], entity)) then handlers[id](data) end
  end

  -- players
  local asked = {} -- translations, given a tick later
  function w.player(i, o)
    if w.players[i] then return w.players[i] end
    o = o or {}
    local p = strict("LuaPlayer", { index = i, name = o.name or "P" .. i, force = forces[o.force or 1], admin = o.admin or false, valid = true,
      gui = { screen = gui_element({ type = "frame", name = "screen" }, nil, i) }, printed = {}, alerts = {}, sounds = {},
      mod_settings = {}, blueprint_to_setup = false, cursor_stack = item_stack(), cursor_stack_temporary = false, blueprints = {} })
    fill(p.mod_settings, settings.player)
    p.clear_cursor = function()
      if p.hand_full then return false end
      p.cursor_stack.clear()
      return true
    end
    rawset(p, "hand_full", false)
    p.print = function(m) p.printed[#p.printed + 1] = m end
    p.add_custom_alert = function(entity, icon, message, on_map)
      assert(state[entity] and entity.valid and icon.type == "item" and icon.name and on_map == true)
      p.alerts[#p.alerts + 1] = message
    end
    p.request_translation = function(text) -- (of a time: nothing else is translated for the mod)
      assert(type(text) == "table" and text[1] == "" and type(text[2]) == "table" and text[2].divide, "not a time")
      w.translations = (w.translations or 0) + 1
      asked[#asked + 1] = { player_index = i, id = w.translations }
      return w.translations
    end
    p.play_sound = function(spec)
      assert(type(spec.path) == "string", "play_sound needs a path")
      p.sounds[#p.sounds + 1] = spec.path
    end
    table.insert(p.force.connected_players, p)
    p.display_scale = o.display_scale or 1
    p.undo_redo_stack = { get_undo_item_count = function() return 0 end }
    -- opened: writing it closes what is open, also when it is the same again. The mod hears of the
    -- close first; what it opens then is closed without notice when something else was to open.
    local opened
    local function info(x) return { player_index = i, entity = state[x] and x or nil, element = not state[x] and x or nil } end
    local mt = getmetatable(p)
    local missing = mt.__index
    mt.__index = function(t, k)
      if k == "opened" then return opened end
      return missing(t, k)
    end
    mt.__newindex = function(t, k, v)
      if k ~= "opened" then return rawset(t, k, v) end
      local old = opened
      opened = nil
      if old and old.valid then w.raise("on_gui_closed", info(old)) end
      if v then
        opened = v
        w.raise("on_gui_opened", info(v))
      end
    end
    w.players[i] = p
    return p
  end

  -- Places a processor: source (or tags), player, event, position, force; before(entity) can wire it
  -- before the mod hears about it, as a blueprint does. Returns what the mod keeps
  -- about it (nil if no event reached the mod) and the entity.
  function w.build(o)
    next_unit = next_unit + 1
    local unit = next_unit
    local e = new_entity({ name = "macroprocessor", unit_number = unit, force = o.force or 1, surface_index = 1,
      position = o.position or { x = unit, y = 0 }, status = o.status, last_user = o.last_user,
      is_freezable = o.is_freezable or false, frozen = false })
    if o.player then w.player(o.player, { force = o.force }) end
    if o.before then o.before(e) end
    local tags = o.tags or (o.source and { macroprocessor_source = o.source }) or nil
    w.raise(o.event or "on_built_entity", { [o.event == "on_entity_cloned" and "destination" or "entity"] = e,
      tags = tags, player_index = o.player, source = o.from })
    return env.storage.processors[unit], e
  end

  -- A constant combinator. signals: { { type, name, count, quality }, ... }; set() changes them.
  function w.constant(signals)
    next_unit = next_unit + 1
    local e = new_entity({ name = "constant-combinator", unit_number = next_unit, force = 1, surface_index = 1,
      position = { x = next_unit, y = 5 } })
    w.set(e, signals or {})
    return e
  end
  function w.set(e, signals)
    local list = {}
    for i, s in ipairs(signals) do
      list[i] = { value = { type = s[1], name = s[2], quality = s[4] or "normal" }, min = s[3] }
    end
    state[e].sections = { list }
    now_nets = nil
  end

  -- w.wire(a, "output_red", b, "input_red"); a constant combinator's sides are "red" and "green".
  function w.wire(a, side_a, b, side_b)
    assert(connect(state[a], SIDES[side_a], state[b], SIDES[side_b]), "these can't be wired")
  end
  function w.state(e) return state[e] end
  function w.power(e, status) state[e].status = env.defines.entity_status[status] end

  -- The network of a connector, as text: "iron-plate=5 signal-A=1" (type and quality only if needed)
  function w.network(e, side)
    local net = read_networks()[state[e].unit_number .. ":" .. SIDES[side]] or {}
    local out = {}
    for _, key in ipairs(sorted_keys(net)) do out[#out + 1] = key:gsub("@normal$", ""):gsub("^%l+:", "") .. "=" .. net[key].count end
    return table.concat(out, " ")
  end
  function w.out(e) return "red: " .. w.network(e, "output_red") .. " green: " .. w.network(e, "output_green") end

  function w.tick(n, each)
    for _ = 1, n or 1 do
      game.tick = game.tick + 1
      w.networks = read_networks()
      if each then each(game.tick) end
      w.raise("on_tick")
      local translated = asked
      asked = {}
      for _, a in ipairs(translated) do
        w.raise("on_string_translated", { player_index = a.player_index, id = a.id, translated = true,
          result = w.time_text or "Duration: 0.004067ms" })
      end
      while destroyed[1] do
        local s = table.remove(destroyed, 1)
        w.raise("on_object_destroyed", { registration_number = s.reg, useful_id = s.unit_number, type = 1 })
        w.entities[s.unit_number] = nil
      end
    end
  end

  function w.log(proc) -- a processor's console, without time stamps
    local out = {}
    for i, line in ipairs(proc.vm and proc.vm.log or proc.console or {}) do out[i] = (line:gsub("^\2?%[%d+%] ", "")) end
    return table.concat(out, "\n")
  end

  -- the editor, as a player uses it
  function w.element(player, name)
    local function walk(e)
      if rawget(e, "_props").name == name then return e end
      for _, c in ipairs(e.children) do
        local r = walk(c)
        if r then return r end
      end
    end
    return walk(player.gui.screen)
  end
  function w.open(player, entity)
    player.opened = entity
  end
  -- Clicks the button with this action; line: the line number to click (action "breakpoint"). False
  -- if it is grey. (The mod redraws an open editor every 10 ticks: here just before the click.)
  function w.press(player, action, line, shift)
    env.require("script.gui").refresh(player, env.storage.processors[env.storage.open_guis[player.index]])
    local function walk(e)
      local t = e.tags
      if t.mp_action == action and (not line or t.line == line) then return e end
      for _, c in ipairs(e.children) do
        local r = walk(c)
        if r then return r end
      end
    end
    local el = assert(walk(player.gui.screen), "no button " .. action)
    if not el.enabled then return false end
    w.raise("on_gui_click", { player_index = player.index, element = el, shift = shift or false })
    return true
  end
  function w.type(player, text)
    local el = assert(w.element(player, "mp_code"), "no editor is open")
    assert(not el.read_only, "the code is read-only")
    el.text = text
    w.raise("on_gui_text_changed", { player_index = player.index, element = el, text = text })
  end
  function w.escape(player) -- closes the window that is open, as Escape or E does
    assert(player.opened, "nothing is open")
    player.opened = nil
  end
  function w.asks(player) -- the question about unsaved code: its first line, or nil
    local f = player.gui.screen.macroprocessor_save
    return f and f.children[1].children[1].caption[1]:gsub("^macroprocessor%.", "") or nil
  end
  function w.pick(player, name, shared)
    w.raise("on_gui_click", { player_index = player.index, element = w.library_row(player, name, shared).children[1] })
  end
  function w.library_row(player, name, shared) -- { button, number } of a program in the Library sidebar
    -- shared: false, true, or the prefix of a library mod
    local list = type(shared) == "string" and "mp_lib_pack_list" or shared and "mp_lib_shared_list" or "mp_lib_list"
    for _, row in ipairs(w.element(player, list).children) do
      local tags = row.children[1].tags
      if tags.name == name and tags.shared == (shared or false) then return row end
    end
    error("no library program " .. name, 2)
  end
  function w.enter(player, field, text) -- types in a text field and presses Enter
    local el = w.element(player, field)
    el.text = text
    w.raise("on_gui_confirmed", { player_index = player.index, element = el })
  end
  function w.note(player) -- the key of the note above the editor
    local note = w.element(player, "mp_note").caption
    return type(note) == "table" and note[1]:gsub("^macroprocessor%.", "") or note
  end

  function w.configuration_changed() handlers.conf({ mod_changes = {} }) end

  function w.save()
    local list = {}
    for _, unit in ipairs(sorted_keys(w.entities)) do
      if state[w.entities[unit]].valid then list[#list + 1] = state[w.entities[unit]] end
    end
    local players = {}
    for _, i in ipairs(sorted_keys(w.players)) do
      local p = w.players[i]
      players[#players + 1] = { index = i, name = p.name, force = p.force.index, admin = p.admin, display_scale = p.display_scale }
    end
    return M.serialize({ tick = game.tick, next_unit = next_unit, next_reg = next_reg, drawn = drawn, next_drawn = next_drawn, map_tags = map_tags, next_tag = next_tag, entities = list, players = players,
      storage = env.storage }, function(t) return state[t] and state[t].unit_number end)
  end

  local gone = setmetatable({}, { __index = function(_, k) return k ~= "valid" and error("removed entity") end })
  if from then
    for _, p in ipairs(from.players) do w.player(p.index, p) end
    for _, s in ipairs(from.entities) do new_entity(s) end
    w.storage = M.deserialize(opts.save, function(unit) return w.entities[unit] or gone end).storage
    load_tags(w.storage, {})
  else
    w.storage = {}
  end
  env.require("control")
  w.library = env.require("script.library")
  rawset(env, "storage", w.storage)
  if not from then
    rawset(env, "game", game)
    handlers.init()
  else
    if handlers.load then -- (no game here, and changing storage is an error)
      local function text() return M.serialize(w.storage, function(t) return state[t] and state[t].unit_number or t == gone and 0 end) end
      local before = text()
      handlers.load()
      assert(text() == before, "on_load changed storage")
    end
    rawset(env, "game", game)
  end
  return w
end

-- Loads a save (w.save()) in a new world. opts: as for World.new. The mod update itself is
-- w.configuration_changed(), as the game raises it.
function M.load(text, opts)
  local o = {}
  fill(o, opts or {})
  o.save = text
  return M.new(o)
end

-- Files of an old release, from git: read = M.release("v1.3.1"). nil and why if git or the tag isn't
-- there. One `git archive`, read as the tar file it is.
function M.release(tag)
  local cmd = "git archive --format=tar " .. tag .. " info.json settings.lua control.lua prototypes script"
  local ok, p = pcall(io.popen, cmd, "rb") -- (Windows needs the b, and other systems refuse it)
  if not (ok and p) then p = io.popen(cmd, "r") end
  if not p then return nil, "git can't be started" end
  local tar = p:read("*a") or ""
  p:close()
  local files, at = {}, 1
  while #tar >= at + 511 do
    local name, size = tar:sub(at, at + 99):match("^%Z*"), tonumber(tar:sub(at + 124, at + 134), 8)
    if name == "" or not size then break end
    if tar:sub(at + 156, at + 156) == "0" then files[name] = tar:sub(at + 512, at + 511 + size):gsub("\r\n", "\n") end
    at = at + 512 + math.ceil(size / 512) * 512
  end
  if not files["control.lua"] then return nil, "git has no " .. tag end
  return function(path) return files[path] or error("no " .. path .. " in " .. tag) end
end

return M
