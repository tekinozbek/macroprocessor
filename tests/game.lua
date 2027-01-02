-- The part of the mod that talks to the game: wires, power, building, saves, circuit control and the
-- editor, on the stand-in game of tests/world.lua. Run by tests/run.lua.
local T = ...
local test, eq = T.test, T.eq
local World = T.World

local LOOP = "n = 0\nwhile True:\n    n += 1\n    output.N = n\n    wait()\n"

-- A world with one program and its input wires. Returns the world, the processor, its entity and the
-- two constant combinators on the wires.
local function with_inputs(src, red, green, o)
  local w = World.new()
  o = o or {}
  o.source, o.player = src, o.player or 1
  local p, e = w.build(o)
  local cr, cg = w.constant(red), w.constant(green)
  w.wire(cr, "red", e, "input_red")
  w.wire(cg, "green", e, "input_green")
  return w, p, e, cr, cg
end

local function var(p, name)
  for i, n in ipairs(p.vm.var_names) do
    if n == name then return p.vm.vars[i] end
  end
  error("no variable " .. name)
end

local function has(text, part, msg)
  if not text:find(part, 1, true) then error((msg or "") .. " expected '" .. part .. "' in:\n" .. text, 2) end
end

local function has_not(text, part, msg)
  if text:find(part, 1, true) then error((msg or "") .. " expected no '" .. part .. "' in:\n" .. text, 2) end
end

-- Wires --------------------------------------------------------------------------

test("game: red and green input are separate wires, and input is their sum", function()
  local w, p, e, cr = with_inputs([[
wait()
print(input.red.A, input.green.A, input.A)
print(input.red["iron-plate"], input.green["iron-plate"], input["iron-plate"])
print(input.red["iron-plate@rare"], input["water"], input["entity:stone-furnace"], input["stone-furnace"])
print(input.red)
print(input.green)
print(input)
wait_gt("A", 100, input.red)
print(input.red.A, input.green.A)
]], { { "virtual", "signal-A", 5 }, { "item", "iron-plate", 2 }, { "item", "iron-plate", 9, "rare" }, { "fluid", "water", 30 } },
    { { "virtual", "signal-A", 7 }, { "item", "copper-plate", 1 }, { "entity", "stone-furnace", 4 } })
  w.tick(8)
  eq(w.log(p), "started\n5 7 12\n2 0 2\n9 30 4 0\n"
    .. "{'water': 30, 'iron-plate': 2, 'iron-plate@rare': 9, 'signal-A': 5}\n"
    .. "{'entity:stone-furnace': 4, 'copper-plate': 1, 'signal-A': 7}\n"
    .. "{'entity:stone-furnace': 4, 'water': 30, 'copper-plate': 1, 'iron-plate': 2, 'iron-plate@rare': 9, 'signal-A': 12}")
  w.set(cr, { { "virtual", "signal-A", 101 } })
  w.tick(3)
  has(w.log(p), "\n101 7\nfinished")
end)

test("game: red + green wraps to 32 bits, for one signal and for a whole wire", function()
  local big = { { "virtual", "signal-A", 2147483647 }, { "virtual", "signal-B", -2147483648 } }
  local w, p = with_inputs("wait()\nprint(input.A, input.B, input.red.A)\nprint(input)\noutput = input\noutput.C = input.A\n",
    big, { { "virtual", "signal-A", 1 }, { "virtual", "signal-B", -1 } })
  w.tick(4)
  eq(w.log(p), "started\n-2147483648 2147483647 2147483647\n{'signal-A': -2147483648, 'signal-B': 2147483647}\nfinished")
  eq(p.vm.status, "halted", p.vm.error)
end)

test("game: outputs go to the output connector of their own wire", function()
  local w, p, e = with_inputs("output.red.R = 1\noutput.green.G = 2\noutput.X = 3\n", {}, {})
  w.tick(1)
  eq(w.out(e), "red: signal-R=1 signal-X=3 green: signal-G=2 signal-X=3")
  eq(p.vm.status, "halted")
  w.tick(20)
  eq(w.out(e), "red: signal-R=1 signal-X=3 green: signal-G=2 signal-X=3", "they stay after the end of the program")
end)

test("game: an output is only written when it changed, and costs the same steps either way", function()
  local w, p = with_inputs("wait(100000)\n", {}, {})
  w.tick(3)
  local function tick(green, blink) -- returns the writes of green and red in a tick, and the debt after it
    local vm = p.vm
    vm.outputs.green, vm.outputs.red, vm.out_signals = {}, {}, {}
    for name, v in pairs(green) do
      local key = "virtual:signal-" .. name .. "@normal"
      vm.outputs.green[key], vm.out_signals[key] = v, { type = "virtual", name = "signal-" .. name, quality = "normal" }
    end
    if blink then
      vm.outputs.red["virtual:signal-Z@normal"] = blink
      vm.out_signals["virtual:signal-Z@normal"] = { type = "virtual", name = "signal-Z", quality = "normal" }
    end
    vm.dirty, vm.debt = true, 0
    local g, r = w.state(p.out_green).writes or 0, w.state(p.out_red).writes or 0
    w.tick(1)
    return ((w.state(p.out_green).writes or 0) - g) .. " " .. ((w.state(p.out_red).writes or 0) - r) .. " " .. vm.debt
  end
  local function letters(n)
    local t = {}
    for i = 1, n do t[string.char(64 + i)] = i end
    return t
  end
  local function green() return w.network(p.entity, "output_green") end
  -- 15, 16 and 17 signals on both wires together: 1 step per 16
  eq(tick(letters(14), 1), "1 1 0")
  eq(tick(letters(14), 2), "0 1 0", "only red changed")
  eq(tick(letters(15), 2), "1 0 1")
  eq(tick(letters(15), 2), "0 0 1", "nothing changed")
  eq(tick(letters(16), 2), "1 0 1")
  eq(tick({ A = 1, B = 2 }, 2), "1 0 0", "signals removed")
  eq(green(), "signal-A=1 signal-B=2")
  eq(tick({ A = 1, C = 2 }, 2), "1 0 0", "as many signals, but another one")
  eq(green(), "signal-A=1 signal-C=2")
  eq(tick({ A = 1, C = 3 }, 2), "1 0 0", "another value")
  eq(tick({}, 2), "1 0 0", "cleared")
  eq(green(), "")
  eq(tick({}, 2), "0 0 0", "still empty")
  eq(tick({ A = 1 }, 2), "1 0 0")
  -- a loaded save knows what was written
  local l = World.load(w.save())
  local q = l.storage.processors[p.entity.unit_number]
  local before = l.state(q.out_green).writes or 0
  q.vm.dirty = true
  l.tick(1)
  eq((l.state(q.out_green).writes or 0) - before, 0)
  -- after a write that failed, the same values are written again
  w.fail_outputs = true
  tick({ A = 5 }, 2)
  eq(p.vm.status, "error")
  w.fail_outputs = nil
  eq(tick({ A = 5 }, 2), "1 0 0")
  eq(green(), "signal-A=5")
end)

test("game: an output keeps its type and quality", function()
  local w, _, e = with_inputs([[
output.red["iron-plate@rare"] = 1
output.red["iron-plate"] = 2
output.red["water"] = 3
output.red["entity:stone-furnace"] = 4
output.red["recipe:stone-furnace"] = 5
output.red["quality:rare"] = 6
output.green = {"iron-plate@legendary": 7, "space-location:nauvis": 8}
]], {}, {})
  w.tick(3)
  eq(w.network(e, "output_red"), "stone-furnace=4 water=3 iron-plate=2 iron-plate@rare=1 rare=6 stone-furnace=5")
  eq(w.network(e, "output_green"), "iron-plate@legendary=7 space-location:nauvis=8")
end)

test("game: a program sees its own output on the next tick", function()
  local w = World.new()
  local _, e = w.build({ source = "seen = []\nwhile True:\n    output.green.A = tick()\n    seen.append(tick() - input.green.A)\n    wait()\n", player = 1 })
  w.wire(e, "output_green", e, "input_green")
  w.tick(6)
  local seen = var(w.storage.processors[e.unit_number], "seen")
  local got = {}
  for i = 1, seen.n do got[i] = seen[i] end
  eq(table.concat(got, " "), "1 1 1 1 1 1")
end)

test("game: whole-wire reads leave out the control signals, reading one by name works", function()
  for _, wire in ipairs({ "red", "green" }) do
    local w, p, e = with_inputs("wait(3)\noutput = input\nprint(input.red, input.green, input)\nprint(len(input." .. wire
      .. "), input['macroprocessor-run'], input." .. wire .. "['macroprocessor-run'])\n",
      wire == "red" and { { "virtual", "macroprocessor-run", 4 }, { "virtual", "signal-A", 1 } } or {},
      wire == "green" and { { "virtual", "macroprocessor-run", 4 }, { "virtual", "signal-A", 1 } } or {})
    w.tick(6)
    eq(w.out(e), "red: signal-A=1 green: signal-A=1", wire)
    has(w.log(p), "{'signal-A': 1}\n1 4 4\n", wire)
    has_not(w.log(p), "'macroprocessor", wire)
  end
  -- the other three as well: they are on the wire before the processor is built, so they do nothing to it
  for _, name in ipairs({ "pause", "stop", "reset" }) do
    local w = World.new()
    local c = w.constant({ { "virtual", "macroprocessor-" .. name, 1 }, { "virtual", "signal-B", 1 } })
    w.tick(2)
    local p, e = w.build({ player = 1, source = "wait(3)\nprint(input, input['macroprocessor-" .. name .. "'])\noutput = input\n",
      before = function(e) w.wire(c, "red", e, "input_red") end })
    w.tick(6)
    eq(w.log(p), "started\n{'signal-B': 1} 1\nfinished", name)
    eq(w.out(e), "red: signal-B=1 green: signal-B=1", name)
  end
end)

-- Signal names, on real names that clash ------------------------------------------------

test("game: a name without a type is the first type that has it", function()
  local signals = World.new().require("script.signals")
  -- item, fluid, virtual, entity, recipe, space-location, asteroid-chunk, quality
  for name, want in pairs({ ["stone-furnace"] = "item:stone-furnace", ["iron-ore"] = "item:iron-ore",
      ["iron-gear-wheel"] = "item:iron-gear-wheel", water = "fluid:water", ["signal-A"] = "virtual:signal-A",
      A = "virtual:signal-A", ["7"] = "virtual:signal-7", ["small-biter"] = "entity:small-biter",
      ["advanced-oil-processing"] = "recipe:advanced-oil-processing", nauvis = "space-location:nauvis",
      ["metallic-asteroid-chunk"] = "asteroid-chunk:metallic-asteroid-chunk", rare = "quality:rare" }) do
    local key, sig = signals.resolve(name)
    eq(key, want .. "@normal")
    eq(sig.type .. ":" .. sig.name .. "@" .. sig.quality, key)
  end
  eq((signals.resolve("stone-furnace@epic")), "item:stone-furnace@epic")
  eq((signals.resolve("recipe:stone-furnace@rare")), "recipe:stone-furnace@rare")
  -- the shortest name that gives the same signal back
  for key, want in pairs({ ["item:stone-furnace@normal"] = "stone-furnace", ["item:iron-ore@rare"] = "iron-ore@rare",
      ["entity:stone-furnace@normal"] = "entity:stone-furnace", ["recipe:stone-furnace@epic"] = "recipe:stone-furnace@epic",
      ["entity:small-biter@normal"] = "small-biter", ["recipe:small-biter@normal"] = "recipe:small-biter",
      ["virtual:signal-A@normal"] = "signal-A", ["space-location:nauvis@normal"] = "nauvis",
      ["asteroid-chunk:nauvis@normal"] = "asteroid-chunk:nauvis" }) do
    eq(signals.name_of(key), want)
    eq((signals.resolve(want)), key)
  end
  for name, want in pairs({ ["no-such"] = "unknown signal 'no-such'", ["item:water"] = "unknown item signal 'water'",
      ["iron-plate@"] = "empty quality", ["iron-plate@best"] = "unknown quality 'best'", ["thing:x"] = "unknown signal type 'thing'",
      ["signal-each"] = "wildcard" }) do
    local key, e = signals.resolve(name)
    eq(key, nil, name)
    has(e, want)
  end
end)

test("game: a wire is read in the same order every time, whatever order the game gives", function()
  -- By type, then name, where "@quality" is part of the name's text. Programs rely on this order
  -- (`for sig, v in input`, ANY_SIGNAL, the lists that waits return), so it must not change.
  local w, p = with_inputs([[
wait()
print([s for s, v in input.red])
print(input.red.keys() == [s for s, v in input.red], sorted(input.red.values()))
print(wait_gt(ANY_SIGNAL, 2, input.red))
print(wait_nonempty(input.red) == input.red.items())
]], { { "item", "stone", 2 }, { "item", "stone-brick", 1 }, { "item", "stone", 4, "rare" }, { "item", "stone", 3, "epic" },
      { "virtual", "signal-B", 1 }, { "virtual", "signal-0", 1 }, { "fluid", "water", 1 }, { "entity", "small-biter", 1 },
      { "recipe", "stone-furnace", 1 } }, {})
  w.tick(12)
  eq(w.log(p), "started\n['small-biter', 'water', 'stone-brick', 'stone@epic', 'stone', 'stone@rare', "
    .. "'recipe:stone-furnace', 'signal-0', 'signal-B']\nTrue [1, 1, 1, 1, 1, 1, 2, 3, 4]\n('stone@epic', 3)\nTrue\nfinished")
end)

-- Power and heat --------------------------------------------------------------------------

test("game: low power is not full power, and no power stops the program", function()
  local w, p, e = with_inputs("on_power(lambda: print('power', tick()))\nn = 0\nwhile True:\n    n += 1\n    wait()\n", {}, {})
  w.tick(3)
  w.power(e, "low_power")
  w.tick(3)
  eq(var(p, "n"), 6, "it runs in a brownout")
  has_not(w.log(p), "power ")
  w.power(e, "working")
  w.tick(3)
  has(w.log(p), "power 7")
  w.power(e, "no_power")
  w.tick(5)
  eq(var(p, "n"), 9, "it stands still without power")
  eq(p.no_power, true)
  w.power(e, "working")
  w.tick(2)
  has(w.log(p), "power 15")
  eq(var(p, "n"), 11)

  local v, q, f = with_inputs("wait_power()\nprint('full', tick())\n", {}, {}, { status = 3 })
  eq(v.defines.entity_status.low_power, 3)
  v.tick(5)
  eq(v.log(q), "started", "wait_power() waits in a brownout")
  v.power(f, "working")
  v.tick(2)
  has(v.log(q), "full 6")
end)

test("game: a frozen processor stands still, and its wait goes on by the clock", function()
  local w, p, e = with_inputs("wait(5)\nprint('done', tick())\n", {}, {}, { is_freezable = true })
  w.tick(2)
  w.state(e).frozen = true
  w.tick(8)
  eq(w.log(p), "started")
  w.state(e).frozen = false
  w.tick(1)
  has(w.log(p), "done 11")
end)

-- Ticks and steps ---------------------------------------------------------------------------

test("game: a program runs as many steps a tick as the map setting says", function()
  local w, p = with_inputs("n = 0\nwhile True:\n    n += 1\n", {}, {})
  -- the loop is 2 steps: INC_G and the JMP
  w.tick(100)
  local at_default = var(p, "n")
  local steps = (100 * 32 - 2) / 2
  assert(math.abs(at_default - steps) <= 1, at_default .. " rounds in 100 ticks of 32 steps, expected about " .. steps)
  w.env.settings.global["macroprocessor-instructions-per-tick"].value = 70
  w.tick(100)
  eq(var(p, "n") - at_default, 3500, "70 steps a tick are 35 rounds")
end)

test("game: a program asleep in wait(n) still runs its handlers and its wait_until timeout", function()
  local w, p, _, cr = with_inputs("on_gt('A', 10, lambda: print('high', tick()))\nwait(600)\nprint('awake', tick())\n", {}, {})
  w.tick(5)
  w.set(cr, { { "virtual", "signal-A", 11 } })
  w.tick(3)
  has(w.log(p), "high 6")
  w.tick(600)
  has(w.log(p), "awake 601")
  local v, q = with_inputs("def slow():\n    wait(100)\n    return True\nprint(wait_until(slow, timeout=20), tick())\n", {}, {})
  v.tick(30)
  has(v.log(q), "None 21")
end)

test("game: a program asleep in wait(n) still obeys the circuit, and an upgrade keeps its outputs", function()
  local w, p, e, cr = with_inputs("output.A = tick()\nwait(100)\nprint('awake', tick())\n", {}, {})
  w.tick(10)
  local started = w.out(e)
  local function pulse(name)
    w.set(cr, { { "virtual", "macroprocessor-" .. name, 1 } })
    w.tick(1)
    w.set(cr, {})
    w.tick(3)
  end
  pulse("reset")
  assert(w.out(e) ~= started, "a reset of one tick starts it again: " .. w.out(e))
  pulse("pause")
  eq(p.vm.paused, true)
  w.tick(150)
  has_not(w.log(p), "awake")
  pulse("run")
  eq(p.vm.paused or false, false)
  pulse("stop")
  eq(p.vm.status, "halted")
  pulse("run")
  eq(p.vm.status, "waiting", "a stopped program starts again")
  -- the upgraded processor writes the outputs while the program sleeps
  local outputs, at = w.out(e), e.position
  has(outputs, "signal-A=")
  w.raise("on_robot_mined_entity", { entity = e })
  e.destroy()
  p, e = w.build({ event = "on_robot_built_entity", position = at })
  w.tick(1)
  eq(p.vm.status, "waiting")
  eq(w.out(e), outputs)
  w.power(e, "no_power") -- it sleeps by the clock, also without power
  w.tick(50)
  w.power(e, "working")
  w.tick(60)
  has(w.log(p), "awake")
  eq(p.vm.status, "halted", p.vm.error)
end)

test("game: one processor's error leaves the others alone", function()
  local w = World.new()
  local bad = w.build({ source = "wait(2)\nx = 1 // 0\n", player = 1 })
  local good = w.build({ source = LOOP, player = 1 })
  w.tick(10)
  eq(bad.vm.status, "error")
  has(w.log(bad), "error: line 2: ")
  eq(var(good, "n"), 10)
  -- a write the game refuses is that program's error too
  w.fail_outputs = true
  w.tick(1)
  eq(good.vm.status, "error")
  has(good.vm.error, "could not set outputs")
end)

-- Building and removing -----------------------------------------------------------------------

test("game: a processor gets its program however it is built", function()
  for _, event in ipairs({ "on_built_entity", "on_robot_built_entity", "on_space_platform_built_entity",
      "script_raised_built", "script_raised_revive" }) do
    local w = World.new()
    local p, e = w.build({ event = event, tags = { macroprocessor_source = LOOP } })
    assert(p, event .. " doesn't reach the mod")
    w.tick(3)
    eq(w.out(e), "red: signal-N=3 green: signal-N=3", event)
  end
  local w = World.new()
  local p = w.build({ source = LOOP, player = 1 })
  w.tick(5)
  local copy, e = w.build({ event = "on_entity_cloned", from = p.entity })
  w.tick(2)
  eq(w.out(e), "red: signal-N=2 green: signal-N=2", "a clone runs from the top")
  assert(copy ~= p)
end)

test("game: events for other entities are not taken", function()
  local w = World.new()
  local chest = { valid = true, name = "steel-chest", unit_number = 1 }
  for _, event in ipairs({ "on_built_entity", "on_robot_built_entity", "on_space_platform_built_entity", "script_raised_built",
      "script_raised_revive", "on_entity_cloned", "on_entity_died", "on_player_mined_entity", "on_robot_mined_entity",
      "on_space_platform_mined_entity" }) do
    w.raise(event, { entity = chest })
  end
  eq(next(w.storage.processors), nil)
end)

test("game: a removed processor is forgotten, with its hidden outputs", function()
  local w = World.new()
  local p, e = w.build({ source = LOOP, player = 1 })
  w.tick(2)
  local red, green = p.out_red, p.out_green
  assert(red.valid and green.valid and red ~= green)
  eq(tostring(red.destructible) .. tostring(green.destructible), "falsefalse", "nothing can destroy the hidden outputs")
  w.raise("on_player_mined_entity", { entity = e, player_index = 1 })
  e.destroy()
  w.tick(2)
  eq(next(w.storage.processors), nil)
  eq(red.valid, false)
  eq(green.valid, false)
end)

test("game: an upgraded processor carries on, also on a space platform", function()
  for _, event in ipairs({ "on_robot_mined_entity", "on_player_mined_entity", "on_space_platform_mined_entity" }) do
    local w = World.new()
    local _, e = w.build({ source = LOOP, player = 1 })
    w.tick(5)
    w.raise(event, { entity = e, player_index = event == "on_player_mined_entity" and 1 or nil })
    local at = e.position
    e.destroy()
    local q, f = w.build({ event = "on_robot_built_entity", position = at })
    w.tick(1)
    eq(q.vm and var(q, "n"), 6, event)
    eq(w.out(f), "red: signal-N=6 green: signal-N=6", event)
  end
end)

-- Saves -------------------------------------------------------------------------------------------

test("game: a loaded save carries on, with its library, links and editor text", function()
  local w = World.new()
  local lib = w.library
  w.player(1)
  lib.save(lib.private(1), "mine", "V = 2\n", "P1", 0)
  lib.save(lib.shared(1), "ours", "def f(x):\n    return x * 3\n", "P1", 0)
  local p, e = w.build({ source = "import mine\nimport shared.ours\nn = 0\nwhile True:\n    n += mine.V\n"
    .. "    output.N = shared.ours.f(n)\n    wait()\n", player = 1 })
  eq(p.compile_error, nil)
  w.tick(4)
  eq(w.out(e), "red: signal-N=24 green: signal-N=24")
  local l = World.load(w.save())
  l.configuration_changed()
  local f = l.entities[e.unit_number]
  eq(l.out(f), "red: signal-N=24 green: signal-N=24")
  l.tick(1)
  eq(l.out(f), "red: signal-N=30 green: signal-N=30")
  has_not(l.log(l.storage.processors[e.unit_number]), "reloaded")
  eq(l.library.get(l.library.private(1), "mine").source, "V = 2\n")
  eq(table.concat(l.library.names(l.library.shared(1)), ","), "ours")
end)

test("game: a mod update restarts, rewinds or keeps a program whose bytecode changed", function()
  local w = World.new()
  local units = {}
  for i, name in ipairs({ "running", "waiting", "paused", "stopped", "finished", "failed", "broken" }) do
    local src = ({ LOOP, "output.A = 1\nwait(1000)\n", LOOP, LOOP, "output.A = 1\n", "output.A = 1\nx = 1 // 0\n", "x = \n" })[i]
    units[name] = w.build({ source = src, player = 1 }).entity.unit_number
  end
  w.tick(5)
  local api = w.remotes.macroprocessor
  api.pause(units.paused)
  api.stop(units.stopped)
  w.tick(1)
  -- the save of a version that compiled everything a little differently
  for _, proc in pairs(w.storage.processors) do
    if proc.vm then proc.vm.version = -1 end
  end
  local l = World.load(w.save())
  for _, proc in pairs(l.storage.processors) do -- (a hidden output that is gone is made again)
    if proc.source == LOOP then proc.out_red.destroy() end
  end
  l.configuration_changed()
  local function proc(name) return l.storage.processors[units[name]] end
  for _, name in ipairs({ "running", "waiting" }) do
    eq(proc(name).vm.status, "running", name)
    has(l.log(proc(name)), "program reloaded after mod update", name)
  end
  for _, name in ipairs({ "paused", "stopped", "finished", "failed" }) do
    eq(proc(name).vm.status, "halted", name)
    eq(proc(name).vm.stopped, true, name)
    eq(l.out(proc(name).entity), "red:  green: ", name)
  end
  assert(proc("broken").compile_error)
  l.tick(2)
  eq(l.out(proc("running").entity), "red: signal-N=2 green: signal-N=2")
  -- and with the same bytecode nothing is touched
  local m = World.load(l.save())
  m.configuration_changed()
  for name, unit in pairs(units) do
    if name ~= "broken" then eq(m.log(m.storage.processors[unit]), l.log(proc(name)), name) end
  end
  m.tick(1)
  eq(m.out(m.entities[units.running]), "red: signal-N=3 green: signal-N=3")
  eq(m.storage.processors[units.paused].vm.status, "halted")
end)

test("game: a program that compiles again after a mod update keeps its console", function()
  local w = World.new()
  local p, e = w.build({ player = 1, source = "import shared.m\nprint(shared.m.x)\n" })
  assert(p.compile_error)
  local player = w.players[1]
  w.open(player, e)
  w.enter(player, "mp_console_input", "print(42)")
  w.library.save(w.library.shared(1), "m", "x = 2\n", "P1", 0)
  w.configuration_changed()
  eq(p.compile_error, nil)
  eq(w.log(p), ">>> print(42)\n42\nprogram reloaded after mod update")
  eq(p.console, nil)
  local l = World.load(w.save())
  l.configuration_changed()
  eq(l.log(l.storage.processors[e.unit_number]), w.log(p))
end)

test("game: a pasted program that doesn't compile brings its imports", function()
  local main = "import m\nprint(m.x)\n"
  -- the processor it is pasted on: with an m of its own, with another import, or empty
  for _, before in ipairs({ { macroprocessor_source = main, macroprocessor_imports = { m = "x = 2\n" } },
      { macroprocessor_source = "import other\n", macroprocessor_imports = { other = "x = 3\n" } }, {} }) do
    local w = World.new()
    local _, from = w.build({ player = 1, tags = { macroprocessor_source = main .. "bad =", macroprocessor_imports = { m = "x = 1\n" } } })
    local p, e = w.build({ player = 1, tags = before })
    w.raise("on_entity_settings_pasted", { player_index = 1, source = from, destination = e })
    assert(p.compile_error)
    -- after a save, and copied once more
    local l = World.load(w.save())
    local q, f = l.build({ player = 1, source = "" })
    l.raise("on_entity_settings_pasted", { player_index = 1, source = l.entities[e.unit_number], destination = f })
    for _, proc in ipairs({ l.storage.processors[e.unit_number], q }) do
      eq(l.storage.import_texts[proc.import_ids.m], "x = 1\n")
      eq(proc.import_ids.other, nil)
      l.open(l.players[1], proc.entity)
      l.type(l.players[1], main)
      l.press(l.players[1], "run")
      l.tick(2)
      has(l.log(proc), "\n1\nfinished")
    end
  end
  -- and without imports, the ones from before go
  local w = World.new()
  local _, from = w.build({ player = 1, source = "bad =" })
  local p, e = w.build({ player = 1, tags = { macroprocessor_source = main, macroprocessor_imports = { m = "x = 2\n" } } })
  w.raise("on_entity_settings_pasted", { player_index = 1, source = from, destination = e })
  eq(p.import_ids, nil)
end)

test("game: who pastes a blueprint over a processor owns it, also when it doesn't compile", function()
  local w = World.new()
  local main = "import m\nprint(m.x)\n"
  local p, e = w.build({ player = 2, tags = { macroprocessor_source = main, macroprocessor_imports = { m = "x = 2\n" } } })
  eq(p.import_owner, 2)
  w.raise("on_blueprint_settings_pasted", { player_index = 1, entity = e, tags = { macroprocessor_source = main .. "bad =" } })
  assert(p.compile_error)
  eq(p.import_owner, 1)
  -- a teammate who repairs it doesn't become the owner, and their own m isn't used
  w.library.save(w.library.private(2), "m", "x = 22\n", "P2", 0)
  local player, other = w.player(1), w.player(2)
  w.open(other, e)
  w.type(other, main)
  w.press(other, "run")
  has(tostring(p.compile_error), "m")
  eq(p.import_owner, 1)
  w.library.save(w.library.private(1), "m", "x = 11\n", "P1", 0)
  w.open(player, e)
  w.type(player, main .. "\n")
  w.press(player, "run")
  w.tick(2)
  has(w.log(p), "\n11\nfinished")
end)

-- The editor ------------------------------------------------------------------------------------------

local function editor(src, opts)
  local w = World.new(opts)
  local p, e = w.build({ source = src, player = 1 })
  local player = w.players[1]
  w.open(player, e)
  return w, p, player, e
end

test("editor: Run, Pause, Stop and Reset do what they say", function()
  local w, p, player, e = editor(LOOP)
  w.tick(5)
  eq(w.press(player, "run"), false, "Run is grey while the program runs")
  w.press(player, "pause")
  eq(p.vm.paused, true)
  w.tick(5)
  eq(var(p, "n"), 5)
  eq(w.press(player, "pause"), false)
  w.press(player, "run")
  w.tick(1)
  eq(var(p, "n"), 6, "Run carries on after a pause")
  w.press(player, "reset")
  w.tick(1)
  eq(var(p, "n"), 1, "Reset starts over")
  local console = w.log(p)
  w.press(player, "stop")
  eq(p.vm.status, "halted")
  eq(w.out(e), "red:  green: ")
  eq(w.log(p):sub(1, #console), console, "Stop keeps the console")
  eq(w.press(player, "stop"), false)
  w.press(player, "run")
  w.tick(2)
  eq(var(p, "n"), 2)
  -- edited text runs from the top; until then the old program goes on
  w.type(player, "output.Z = 9\n")
  w.tick(1)
  eq(var(p, "n"), 3)
  w.press(player, "run")
  w.tick(1)
  eq(w.out(e), "red: signal-Z=9 green: signal-Z=9")
  eq(p.source, "output.Z = 9\n")
end)

test("editor: Step runs one line at a time and pauses again", function()
  local w, p, player = editor("a = 1\nb = 2\nwait(3)\nc = 4\n")
  w.press(player, "stop")
  local function line() return p.vm.lines[p.vm.cur or p.vm.pc] end
  w.press(player, "step")
  eq(p.vm.paused, true, "Step on a stopped program starts paused at the top")
  eq(p.vm.vars[1], nil)
  w.press(player, "step")
  eq(p.vm.paused, true)
  eq(line(), 2)
  eq(var(p, "a"), 1)
  w.press(player, "step")
  eq(line(), 3)
  w.press(player, "step") -- over the wait: it takes as long as the wait
  eq(p.vm.paused, nil)
  w.tick(2)
  eq(var(p, "b"), 2)
  w.tick(2)
  eq(p.vm.paused, true)
  eq(line(), 4)
  w.press(player, "run")
  w.tick(1)
  eq(p.vm.status, "halted")
  -- on a running program Step pauses
  local v, q, one = editor(LOOP)
  v.tick(3)
  v.press(one, "step")
  eq(q.vm.paused, true)
  eq(var(q, "n"), 3)
end)

test("editor: a breakpoint pauses the program before its line, until it is cleared", function()
  local w, p, player = editor("n = 0\nwhile True:\n    n += 1\n    wait()\n")
  w.tick(1)
  w.press(player, "breakpoint", 3)
  w.tick(3)
  eq(p.vm.paused, true)
  eq(var(p, "n"), 1)
  has(w.log(p), "paused at the breakpoint on line 3")
  w.press(player, "run")
  w.tick(3)
  eq(p.vm.paused, true)
  eq(var(p, "n"), 2, "once around")
  w.press(player, "breakpoint", 3)
  w.press(player, "run")
  w.tick(3)
  eq(p.vm.paused, nil)
  assert(var(p, "n") >= 4)
  -- breakpoint() in the code pauses there too
  local v, q, one = editor("x = 1\nbreakpoint()\nx = 2\n")
  v.tick(3)
  eq(q.vm.paused, true)
  eq(var(q, "x"), 1)
  v.press(one, "run")
  v.tick(1)
  eq(var(q, "x"), 2)
end)

test("editor: the console works on the live inputs, and never on the program", function()
  local w, p, player, e = editor("x = 1\nwhile True:\n    wait()\n")
  local c = w.constant({ { "virtual", "signal-A", 21 } })
  w.wire(c, "red", e, "input_red")
  w.tick(2)
  local function say(line)
    local before = #p.vm.log
    w.enter(player, "mp_console_input", line)
    local out = {}
    for i = before + 2, #p.vm.log do out[#out + 1] = p.vm.log[i]:gsub("^\2?%[%d+%] ", "") .. "" end
    return table.concat(out, "\n")
  end
  eq(say("input.red.A * 2"), "42")
  eq(say("'a' + 'b'"), "'ab'")
  eq(say("print(1); print(2)"), "1\n2")
  eq(say("1, 2"), "(1, 2)")
  eq(say("for i in range(2): print(i)"), "0\n1")
  eq(say("None"), "")
  eq(say("output.A = 5"), "")
  has(say("x"), "name 'x' is never assigned")
  has(say("wait()"), "a wait ends a console line")
  has(say("while True: pass"), "stopped after 10000 instructions")
  eq(say("breakpoint()"), "")
  has(say("on_gt('A', 1, print)"), "on_gt")
  has(say("1 // 0"), "division")
  w.tick(1)
  eq(w.out(e), "red:  green: ")
  eq(p.vm.paused, nil)
  eq(var(p, "x"), 1)
end)

-- An open editor that notes the ticks in which its console scrolls to the end. quiet() lets the
-- waiting scrolls run and forgets them; scrolls(n) runs n ticks and gives the ticks, counted from now.
local function console(src)
  local w, p, player, e = editor(src)
  local at = {}
  local c = { w = w, p = p, player = player, e = e, storage = w.storage }
  function c.watch()
    rawset(w.element(player, "mp_log"), "scroll_to_bottom", function() at[#at + 1] = w.game.tick end)
  end
  function c.scrolls(n, each)
    local from = w.game.tick
    for i = #at, 1, -1 do at[i] = nil end
    w.tick(n, each)
    local out = {}
    for i, tick in ipairs(at) do out[i] = tick - from end
    return table.concat(out, " ")
  end
  function c.quiet() -- ends just after a redraw (every 10 ticks)
    w.tick(20 - w.game.tick % 10)
  end
  function c.refresh() w.require("script.gui").refresh(player, p) end
  c.watch()
  return c
end
local IDLE = "while True:\n    wait()\n"

test("console: scrolls when something new is printed, and not on other redraws", function()
  local c = console("while True:\n    wait_gt('A', 0)\n    print('hi')\n    wait_lt('A', 1)\n")
  local a = c.w.constant()
  c.w.wire(a, "red", c.e, "input_red")
  c.quiet()
  eq(c.scrolls(100), "", "nothing new")
  eq(c.storage.pending_scroll[1], nil)
  eq(c.storage.pending_scroll_again[1], nil)
  c.w.set(a, { { "virtual", "signal-A", 1 } })
  eq(c.scrolls(60), "11 16", "the redraw in tick 10 finds the new line: one scroll and one more")
  has(c.w.log(c.p), "hi")
  -- a line typed in the console redraws at once
  c.quiet()
  c.w.enter(c.player, "mp_console_input", "1 + 1")
  eq(c.scrolls(60), "1 6")
end)

test("console: a program that prints all the time doesn't hold up the scroll", function()
  local c = console("while True:\n    print('x')\n    wait()\n")
  c.quiet()
  eq(c.scrolls(30), "1 6 11 16 21 26")
  -- even if new lines are drawn in every tick, just before the scrolls run
  eq(c.scrolls(9, c.refresh), "1 3 5 7 9")
end)

test("console: opening the editor scrolls to the end", function()
  local c = console(IDLE)
  c.quiet()
  c.w.open(c.player, c.e)
  c.watch()
  eq(c.scrolls(60), "1 6")
  -- closing it drops a scroll that is waiting
  c.w.open(c.player, c.e)
  c.w.press(c.player, "close")
  eq(c.storage.pending_scroll[1], nil)
  eq(c.storage.pending_scroll_again[1], nil)
end)

test("console: the follow button", function()
  local c = console(IDLE)
  c.quiet()
  c.w.press(c.player, "scroll_end")
  eq(c.w.element(c.player, "mp_scroll_end").toggled, false)
  c.w.enter(c.player, "mp_console_input", "1")
  eq(c.scrolls(60), "", "off: new lines don't scroll")
  c.w.press(c.player, "scroll_end")
  eq(c.w.element(c.player, "mp_scroll_end").toggled, true)
  eq(c.scrolls(60), "1 6", "on: to the end")
  -- turning it off drops both the first and the second scroll
  c.w.enter(c.player, "mp_console_input", "2")
  c.w.press(c.player, "scroll_end")
  eq(c.scrolls(60), "")
  c.w.press(c.player, "scroll_end")
  eq(c.scrolls(3), "1")
  c.w.press(c.player, "scroll_end")
  eq(c.scrolls(60), "")
end)

test("console: a new line scrolls when the log is full", function()
  local c = console("for i in range(300): print(i)\n" .. IDLE)
  c.w.tick(100)
  c.quiet()
  local n = #c.p.vm.log
  eq(n, c.w.require("script.vm").LOG_LINES)
  eq(c.scrolls(40), "")
  c.w.enter(c.player, "mp_console_input", "print('new')")
  eq(#c.p.vm.log, n)
  eq(c.scrolls(60), "1 6")
end)

test("console: text added to the last line scrolls, an empty print doesn't", function()
  local c = console("print('a', end='')\nwait_gt('A', 0)\nprint('b', end='')\nwait_gt('A', 1)\nprint('', end='')\n" .. IDLE)
  local a = c.w.constant()
  c.w.wire(a, "red", c.e, "input_red")
  c.quiet()
  local n = #c.p.vm.log
  c.w.set(a, { { "virtual", "signal-A", 1 } })
  eq(c.scrolls(60), "11 16")
  has(c.w.log(c.p), "ab")
  eq(#c.p.vm.log, n)
  local edits = c.p.vm.log.edits
  c.w.set(a, { { "virtual", "signal-A", 2 } })
  eq(c.scrolls(60), "")
  assert(c.p.vm.log.edits > edits)
end)

test("console: a clear scrolls to the end, other time stamps don't", function()
  local c = console("print('a')\n" .. IDLE)
  c.quiet()
  local box = c.w.element(c.player, "mp_log_text")
  local text, height = box.text, box.style.height
  c.player.mod_settings["macroprocessor-console-time"] = { value = "ticks" }
  eq(c.scrolls(60), "")
  assert(box.text ~= text, "the time stamps changed")
  eq(box.style.height, height, "as tall as before, so the view stays in place")
  c.w.press(c.player, "clear_console")
  eq(box.text, "")
  eq(c.scrolls(60), "1 6")
end)

test("console: a scroll waiting in a save from 1.3.2 or older still runs", function()
  local c = console(IDLE)
  c.quiet()
  c.storage.pending_scroll = { [1] = c.w.game.tick + 1 } -- (all that those versions keep)
  c.storage.pending_scroll_again = nil
  eq(c.scrolls(60), "1")
  c.storage.pending_scroll = { [1] = c.w.game.tick + 1 }
  c.storage.pending_scroll_again = nil
  c.w.enter(c.player, "mp_console_input", "1")
  eq(c.scrolls(60), "1 6", "with a new line on top")
end)

-- The library, in the editor -----------------------------------------------------------------------------

test("library: save under a new name, load, rename, share and delete", function()
  local w, p, player, e = editor("a = 1\n")
  local lib = w.library
  w.press(player, "lib_save")
  eq(w.note(player), "lib-name-prompt")
  w.enter(player, "mp_lib_name", "first")
  eq(w.note(player), "lib-saved")
  eq(lib.get(lib.private(1), "first").source, "a = 1\n")
  eq(p.lib_name, "first")
  eq(p.lib_private, true)
  eq(p.lib_owner, 1)
  -- a second one, then back to the first: text that isn't saved is asked about
  w.press(player, "lib_new")
  w.type(player, "b = 2\n")
  w.press(player, "lib_save")
  w.enter(player, "mp_lib_name", "second")
  eq(p.lib_name, "second")
  w.type(player, "b = 3\n")
  w.pick(player, "first")
  eq(w.asks(player), "ask-save")
  eq(w.element(player, "mp_code").text, "b = 3\n")
  w.press(player, "ask_discard")
  eq(w.note(player), "lib-loaded")
  eq(w.element(player, "mp_code").text, "a = 1\n")
  eq(p.lib_name, "first")
  eq(p.source, "a = 1\n", "loading runs nothing")
  -- a second processor linked to it, and a rename
  local q, f = w.build({ source = "a = 1\n", player = 2 })
  local other = w.players[2]
  q.lib_name, q.lib_private, q.lib_owner = "first", true, 1
  local shared = w.build({ source = "a = 1\n", player = 2, tags = { macroprocessor_source = "a = 1\n", macroprocessor_library = "first" } })
  w.press(player, "lib_rename")
  eq(w.note(player), "lib-rename-prompt")
  w.enter(player, "mp_lib_name", "second")
  eq(w.note(player), "lib-err-taken")
  w.enter(player, "mp_lib_name", "better")
  eq(w.note(player), "lib-renamed")
  eq(p.lib_name, "better")
  eq(q.lib_name, "better", "a link follows the new name")
  eq(shared.lib_name, "first", "a link to the Shared library doesn't")
  eq(lib.get(lib.private(1), "first"), nil)
  -- share
  w.open(other, f)
  w.press(player, "lib_share")
  eq(w.note(player), "lib-shared-import")
  eq(lib.get(lib.private(1), "better"), nil)
  eq(lib.get(lib.shared(1), "better").source, "a = 1\n")
  for i, proc in ipairs({ p, q }) do
    eq(proc.lib_name, "better", i)
    eq(proc.lib_private, nil, i)
    eq(proc.lib_owner, nil, i)
  end
  w.pick(other, "better", true)
  eq(w.element(other, "mp_code").text, "a = 1\n", "a teammate can load it")
  -- delete asks once more
  w.press(player, "lib_delete_shared")
  assert(lib.get(lib.shared(1), "better"))
  w.press(player, "lib_delete_shared")
  eq(w.note(player), "lib-deleted")
  eq(lib.get(lib.shared(1), "better"), nil)
  eq(p.lib_name, nil)
  eq(q.lib_name, nil)
  eq(p.source, "a = 1\n", "the processors keep their program")
end)

test("editor: undo and redo take typing word by word", function()
  local w, _, player = editor("")
  local function text() return w.element(player, "mp_code").text end
  local function keys(s) for i = 1, #s do w.type(player, text() .. s:sub(i, i)) w.tick(5) end end
  eq(w.press(player, "undo"), false, "nothing to undo")
  keys("while True:\n")
  eq(text(), "while True:\n    ", "auto-indent")
  keys("x = 1")
  for _, want in ipairs({ "while True:\n    x = ", "while True:\n    x ", "while True:\n    ", "while True:", "while ", "" }) do
    eq(w.press(player, "undo"), true)
    eq(text(), want)
  end
  eq(w.press(player, "undo"), false)
  for _ = 1, 6 do w.press(player, "redo") end
  eq(text(), "while True:\n    x = 1")
  eq(w.press(player, "redo"), false)
  -- Backspace, and a break in typing
  w.type(player, "while True:\n    x = ")
  w.type(player, "while True:\n    x =")
  w.tick(200)
  w.type(player, "while True:\n    x ")
  w.press(player, "undo")
  eq(text(), "while True:\n    x =")
  w.press(player, "undo")
  eq(text(), "while True:\n    x = 1")
  -- typing after an undo: nothing to redo any more
  keys("2")
  eq(w.press(player, "redo"), false)
  -- closed: the history is gone
  w.press(player, "close")
  w.press(player, "ask_discard")
  eq(next(w.storage.editor_undo), nil)
end)

-- The lines of a processor that have a breakpoint.
local function points_of(p)
  local list = {}
  for l in pairs(p.breakpoints or {}) do list[#list + 1] = l end
  table.sort(list)
  return table.concat(list, " ")
end

test("editor: undo brings back deleted lines with their breakpoints", function()
  local w, p, player = editor("a = 1\nb = 2\nc = 3\nd = 4\n")
  local function points() return points_of(p) end
  w.press(player, "breakpoint", 2)
  w.press(player, "breakpoint", 4)
  w.type(player, "a = 1\nd = 4\n")
  eq(points(), "2")
  w.press(player, "undo")
  eq(points(), "2 4")
  w.press(player, "redo")
  eq(points(), "2")
  w.press(player, "undo")
  eq(points(), "2 4")
  eq(w.element(player, "mp_code").text, "a = 1\nb = 2\nc = 3\nd = 4\n")
end)

test("editor: breakpoints stay on their lines when Enter with auto-indent is undone", function()
  local w, p, player = editor("if a:\n    b = 1\n    c = 2\nd = 3\n")
  local function state() return w.element(player, "mp_code").text .. "| " .. points_of(p) end
  for _, l in ipairs({ 1, 2, 3, 4 }) do w.press(player, "breakpoint", l) end
  local before = state()
  for _, typed in ipairs({ "if a:\n\n    b = 1\n    c = 2\nd = 3\n", "if a:\n    b = 1\n\n    c = 2\nd = 3\n",
      "if a:\n    b = 1\n    c = 2\n\nd = 3\n", "if a:\n    b = 1\n    c = \n2\nd = 3\n" }) do
    w.type(player, typed)
    local after = state()
    assert(after:find("\n    \n", 1, true) or after:find("\n    2", 1, true), "auto-indent")
    for _ = 1, 2 do
      w.press(player, "undo")
      eq(state(), before, typed)
      w.press(player, "redo")
      eq(state(), after, typed)
    end
    w.press(player, "undo")
  end
end)

test("editor: undo and redo bring back the breakpoints of the text they show", function()
  local w, p, player = editor("a = 1\nb = 2\n")
  w.press(player, "breakpoint", 1)
  w.type(player, "a = 1\nx = 5\ny = 6\nb = 2\n")
  w.press(player, "breakpoint", 3) -- on a line that undo takes away
  w.press(player, "undo")
  eq(points_of(p), "1")
  w.press(player, "redo")
  eq(points_of(p), "1 3")
  -- the same for a program that replaced the text
  w.library.save(w.library.private(1), "one", "x = 1\ny = 2\n", "P1", 0)
  w.require("script.gui").refresh_library(player)
  w.pick(player, "one")
  w.press(player, "ask_discard") -- (the text was never run: it asks first)
  eq(w.element(player, "mp_code").text .. points_of(p), "x = 1\ny = 2\n")
  w.press(player, "breakpoint", 2)
  w.press(player, "lib_new")
  eq(points_of(p), "")
  w.press(player, "undo")
  eq(points_of(p), "1 3")
  w.press(player, "redo")
  eq(points_of(p), "")
  -- a program that is loaded again has them again
  w.pick(player, "one")
  eq(w.element(player, "mp_code").text .. points_of(p), "x = 1\ny = 2\n2")
end)

test("editor: undoing a paste onto the processor brings back the breakpoints", function()
  for _, way in ipairs({ "settings", "blueprint" }) do
    local w, p, one, e = editor("a = 1\nb = 2\n")
    local two = w.player(2)
    w.open(two, e)
    w.press(one, "breakpoint", 2)
    if way == "settings" then
      local _, other = w.build({ source = "x = 1\n", player = 1 })
      w.raise("on_entity_settings_pasted", { player_index = 1, source = other, destination = e })
    else
      w.raise("on_blueprint_settings_pasted", { player_index = 1, entity = e, tags = { macroprocessor_source = "x = 1\n" } })
    end
    eq(points_of(p), "", way)
    for _, player in ipairs({ one, two }) do
      eq(w.element(player, "mp_code").text, "x = 1\n", way)
      w.press(player, "undo")
      eq(w.element(player, "mp_code").text, "a = 1\nb = 2\n", way)
      eq(points_of(p), "2", way)
    end
    -- nobody has it open: the breakpoints of the old program are gone
    w.press(one, "close")
    w.press(two, "close")
    w.raise("on_blueprint_settings_pasted", { player_index = 1, entity = e, tags = { macroprocessor_source = "y = 1\n" } })
    eq(points_of(p), "", way)
  end
end)

-- An editor with two programs of the player and a shared one. shown(): the text, the loaded program, and which of
-- the Undo and Redo buttons can be pressed.
local function undo_editor(src, opts)
  local w, p, player, e = editor(src, opts)
  local lib = w.library
  lib.save(lib.private(1), "one", "x = 1\n", "P1", 0)
  lib.save(lib.private(1), "two", "x = 2\n", "P1", 0)
  lib.save(lib.shared(1), "one", "x = 3\n", "P1", 0)
  w.require("script.gui").refresh_library(player)
  local function shown()
    w.require("script.gui").refresh(player, p)
    local name, shared = w.require("script.gui").library_current(player)
    return w.element(player, "mp_code").text:gsub("\n", ";") .. " " .. tostring(name) .. (shared and " shared" or "")
      .. (w.element(player, "mp_undo").enabled and " U" or "") .. (w.element(player, "mp_redo").enabled and " R" or "")
  end
  local function discard(name, shared) -- loads it over unsaved code
    w.pick(player, name, shared)
    w.press(player, "ask_discard")
  end
  return w, p, player, shown, discard, e
end

test("editor: every program has its own undo, which never goes to another program", function()
  local w, p, player, shown, discard = undo_editor("a = 1\n")
  w.pick(player, "one")
  eq(shown(), "x = 1; one", "nothing to undo yet")
  w.type(player, "x = 11\n")
  w.press(player, "lib_save")
  w.pick(player, "two")
  eq(shown(), "x = 2; two")
  w.type(player, "x = 22\n")
  w.press(player, "lib_save")
  w.pick(player, "one", true)
  eq(shown(), "x = 3; one shared", "not the history of the player's own program of that name")
  w.pick(player, "one")
  eq(shown(), "x = 11; one U")
  w.press(player, "undo")
  eq(shown(), "x = 1; one R")
  eq(w.press(player, "undo"), false)
  eq(p.lib_name, "one")
  w.press(player, "redo")
  w.pick(player, "two")
  eq(shown(), "x = 22; two U")
  w.press(player, "undo")
  eq(shown(), "x = 2; two R")
  -- changes that weren't saved: load it again and press Undo. Redo goes back to the saved text
  discard("one")
  eq(shown(), "x = 11; one U")
  w.pick(player, "two")
  eq(shown(), "x = 22; two U")
  w.press(player, "undo")
  eq(shown(), "x = 2; two R")
  w.press(player, "redo")
  eq(shown(), "x = 22; two U")
  -- typing on in a program doesn't join a step from before the switch
  w.type(player, "x = 22\nb")
  w.press(player, "lib_save")
  w.pick(player, "one")
  w.pick(player, "two")
  w.type(player, "x = 22\nbc")
  w.press(player, "undo")
  eq(shown(), "x = 22;b two U R")
end)

test("editor: loading the same program again, and code without a name, can be undone", function()
  local w, _, player, shown, discard = undo_editor("a = 1\n")
  w.pick(player, "one")
  w.type(player, "x = 11\n")
  discard("one")
  eq(shown(), "x = 1; one U")
  w.press(player, "undo")
  eq(shown(), "x = 11; one U R")
  discard("two")
  -- the code that was there first
  w.press(player, "lib_new")
  eq(shown(), " nil U")
  w.press(player, "undo")
  eq(shown(), "a = 1; nil R")
  w.type(player, "a = 2\n")
  w.press(player, "lib_new")
  w.press(player, "ask_discard")
  eq(shown(), " nil U")
  w.type(player, "c = 3\n")
  discard("two")
  eq(shown(), "x = 2; two")
  w.press(player, "lib_new")
  w.press(player, "undo")
  eq(shown(), "c = 3; nil U R")
  w.press(player, "undo")
  w.press(player, "undo")
  eq(shown(), "a = 2; nil U R")
  w.press(player, "undo")
  eq(shown(), "a = 1; nil R")
end)

test("editor: the undo steps follow a program that is saved, renamed, shared or deleted", function()
  local w, _, player, shown, discard = undo_editor("")
  w.type(player, "a = 1\n")
  w.press(player, "lib_save")
  w.enter(player, "mp_lib_name", "new")
  eq(shown(), "a = 1; new U")
  w.press(player, "lib_new")
  eq(shown(), " nil", "they went with it")
  w.pick(player, "new")
  w.press(player, "undo")
  eq(shown(), " new R")
  w.press(player, "redo")
  w.press(player, "lib_rename")
  w.enter(player, "mp_lib_name", "newer")
  eq(shown(), "a = 1; newer U")
  w.press(player, "lib_share")
  eq(shown(), "a = 1; newer shared U")
  -- a copy has them too, and the program that was copied keeps its own
  w.type(player, "a = 2\n")
  w.press(player, "lib_save_copy")
  w.enter(player, "mp_lib_name", "copy")
  eq(shown(), "a = 2; copy U")
  w.press(player, "undo")
  eq(shown(), "a = 1; copy U R")
  w.pick(player, "newer", true) -- (it has the same text: nothing to ask)
  eq(shown(), "a = 1; newer shared U")
  w.press(player, "undo")
  eq(shown(), "a = 2; newer shared U R")
  -- deleted: it goes on as code without a name, and what was there comes before it
  w.press(player, "lib_new")
  w.press(player, "ask_discard")
  w.type(player, "b = 1\n")
  discard("copy")
  eq(shown(), "a = 2; copy U")
  w.press(player, "lib_delete")
  w.press(player, "lib_delete")
  eq(shown(), "a = 2; nil U")
  local seen = {}
  while w.press(player, "undo") do seen[#seen + 1] = shown() end
  eq(table.concat(seen, " | "), "a = 1; nil U R |  nil U R | b = 1; nil U R |  nil R")
  for _ = 1, #seen do w.press(player, "redo") end
  eq(shown(), "a = 2; nil U")
end)

test("editor: a paste of a library program has that program's undo", function()
  local w, p, player, shown, _, e = undo_editor("a = 1\n")
  local q, other = w.build({ source = "x = 1\n", player = 1 })
  q.lib_name, q.lib_private, q.lib_owner = "one", true, 1
  w.type(player, "a = 2\n")
  w.raise("on_entity_settings_pasted", { player_index = 1, source = other, destination = e })
  eq(shown(), "x = 1; one")
  eq(p.lib_name, "one")
  w.press(player, "lib_new")
  w.press(player, "undo")
  eq(shown(), "a = 2; nil U R")
end)

test("editor: the question about unsaved code says how to get it back", function()
  local w, _, player = undo_editor("")
  local function note()
    for _, c in ipairs(player.gui.screen.macroprocessor_save.children[1].children) do
      local key = type(c.caption) == "table" and c.caption[1]
      if key and key:find("%-note$") then return (key:gsub("^macroprocessor%.", "")) end
    end
  end
  w.type(player, "a = 1\n")
  w.press(player, "lib_new") eq(note(), "ask-new-note") w.press(player, "ask_cancel")
  w.pick(player, "one") eq(note(), "ask-code-note") w.press(player, "ask_discard")
  w.type(player, "x = 11\n")
  w.pick(player, "two") eq(note(), "ask-changes-note") w.press(player, "ask_cancel")
  w.pick(player, "one", true) eq(note(), "ask-changes-note") w.press(player, "ask_cancel")
  w.press(player, "lib_new") eq(note(), "ask-changes-note") w.press(player, "ask_cancel")
  w.pick(player, "one") eq(note(), "ask-new-note") w.press(player, "ask_cancel")
  w.escape(player) eq(note(), "ask-close-note")
end)

test("editor: the undo histories of all programs have one limit, and the oldest go first", function()
  local w, _, player, shown, discard = undo_editor("")
  local undo = w.require("script.undo")
  undo.MAX_ALL_STEPS = 5
  w.pick(player, "one")
  for i = 1, 3 do w.type(player, "x = " .. i .. "0000\n") end
  w.tick(10)
  discard("two")
  for i = 1, 3 do w.type(player, "x = " .. i .. "0000\n") end
  eq(shown(), "x = 30000; two U", "the program in the editor keeps its own")
  discard("one")
  eq(shown(), "x = 1; one")
end)

test("editor: undo works on the player's own editor, also after another player ran new code", function()
  local w, p, one, e = editor("a = 1\n")
  local two = w.player(2)
  w.open(two, e)
  local function text(player) return w.element(player, "mp_code").text end
  w.type(one, "a = 2\n")
  eq(w.press(two, "undo"), false)
  w.press(one, "run")
  eq(text(two), "a = 2\n")
  w.press(two, "undo")
  eq(text(two) .. text(one) .. p.source, "a = 1\na = 2\na = 2\n")
  -- the text that undo brought back is kept when the editor closes
  w.press(two, "close")
  w.press(two, "ask_discard")
  eq(p.draft, "a = 1\n")
end)

test("editor: every editor open on a processor shows its breakpoints", function()
  local w, p, one, e = editor("a = 1\nb = 2\nc = 3\nd = 4\n")
  local two, three = w.player(2), w.player(3)
  local _, other = w.build({ source = "a = 1\nb = 2\nc = 3\nd = 4\n", player = 3 })
  w.open(two, e)
  w.open(three, other)
  local function dots(player) -- the lines with a red dot
    local list = {}
    for i, l in ipairs(w.element(player, "mp_gutter").children) do
      if l.caption:find("\226\151\143", 1, true) then list[#list + 1] = i end
    end
    return table.concat(list, " ")
  end
  local function check(want, what)
    eq(points_of(p), want, what)
    eq(dots(one), want, what .. ": the first player")
    eq(dots(two), want, what .. ": the second player")
    eq(dots(three), "", what .. ": another processor")
  end
  w.press(one, "breakpoint", 2)
  check("2", "set")
  w.press(two, "breakpoint", 4)
  check("2 4", "set by the other")
  w.press(two, "breakpoint", 2)
  check("4", "cleared by the other")
  w.type(one, "a = 1\nc = 3\nd = 4\n")
  check("3", "moved by an edit")
  w.press(one, "undo")
  check("4", "moved back by Undo")
  w.library.save(w.library.private(1), "prog", "x = 1\ny = 2\n", "P1", 0)
  w.require("script.gui").refresh_library(one)
  w.pick(one, "prog")
  check("", "cleared by a load")
  w.press(one, "lib_new")
  w.press(one, "undo")
  check("4", "brought back by Undo")
  -- a paste over edited text clears them, also for a player who already has the pasted text
  w.type(one, "a = 1\nb = 2\nc = 3\nd = 9\n")
  check("4", "kept by an edit")
  w.raise("on_entity_settings_pasted", { source = other, destination = e, player_index = 1 })
  check("", "cleared by a paste")
end)

test("editor: two players in the same processor", function()
  local w, p, one, e = editor("a = 1\n")
  local two = w.player(2)
  w.open(two, e)
  local function text(player) return w.element(player, "mp_code").text end
  w.type(one, "a = 2\n")
  w.press(one, "run")
  eq(text(two), "a = 2\n", "who typed nothing sees the new program")
  w.type(two, "mine = 1\n")
  w.type(one, "a = 3\n")
  w.press(one, "run")
  eq(text(two), "mine = 1\n", "who typed something keeps it")
  w.remotes.macroprocessor.set_source(e.unit_number, "a = 4\n", 1)
  eq(text(one), "a = 4\n")
  eq(text(two), "a = 4\n")
  eq(p.source, "a = 4\n")
end)

test("library: My programs and the Shared library can have programs of the same name", function()
  local w, _, one, e = editor("a = 1\n")
  local lib, two = w.library, w.player(2)
  local _, f = w.build({ source = "b = 1\n", player = 2 })
  lib.save(lib.private(1), "same", "x = 1\n", "P1", 0)
  lib.save(lib.private(2), "same", "x = 2\n", "P2", 0)
  lib.save(lib.shared(1), "same", "x = 3\n", "P1", 0)
  w.open(one, e)
  w.open(two, f)
  local function current(player)
    local name, shared = w.require("script.gui").library_current(player)
    return tostring(name) .. (shared and " (shared)" or "")
  end
  w.pick(one, "same")
  w.pick(two, "same", true)
  eq(w.element(one, "mp_code").text .. w.element(two, "mp_code").text, "x = 1\nx = 3\n")
  w.press(one, "lib_rename")
  w.enter(one, "mp_lib_name", "other")
  eq(current(one) .. ", " .. current(two), "other, same (shared)", "a rename in My programs")
  w.pick(two, "same")
  w.press(two, "lib_delete")
  w.press(two, "lib_delete")
  eq(lib.get(lib.private(2), "same"), nil)
  eq(lib.get(lib.shared(1), "same").source, "x = 3\n", "the Shared one of the same name stays")
  eq(lib.get(lib.private(1), "other").source, "x = 1\n")
end)

test("editor: closing it with unsaved code asks first", function()
  local w, p, player, e = editor("a = 1\n")
  local lib = w.library
  local function open() return w.element(player, "mp_code") ~= nil end
  local function text() return w.element(player, "mp_code").text end
  -- nothing typed, typed and taken back, or run: no question
  w.escape(player)
  eq(open(), false)
  w.open(player, e)
  w.type(player, "a = 2\n")
  w.type(player, "a = 1\n")
  w.escape(player)
  eq(open(), false)
  w.open(player, e)
  w.type(player, "a = 2\n")
  w.press(player, "run")
  w.escape(player)
  eq(open(), false)
  -- Cancel goes back; meanwhile the editor's buttons do nothing
  w.open(player, e)
  w.type(player, "a = 3\n")
  w.escape(player)
  eq(w.asks(player), "ask-save-as")
  w.press(player, "run")
  w.press(player, "close")
  eq(p.source, "a = 2\n")
  w.press(player, "ask_cancel")
  eq(w.asks(player), nil)
  eq(text(), "a = 3\n")
  eq(player.opened, w.element(player, "macroprocessor_editor"), "Escape works again")
  -- Escape twice: closed, and the text is still there. It isn't asked about again
  w.escape(player)
  w.escape(player)
  eq(open(), false)
  eq(w.asks(player), nil)
  eq(p.draft, "a = 3\n")
  w.open(player, e)
  eq(text(), "a = 3\n")
  w.escape(player)
  eq(open(), false)
  -- Save asks for a name, and again before it overwrites another program
  lib.save(lib.private(1), "taken", "old = 1\n", "P1", 0)
  w.open(player, e)
  w.type(player, "a = 4\n")
  w.press(player, "close")
  w.press(player, "ask_save")
  eq(w.asks(player), "ask-save-as", "no name")
  w.enter(player, "mp_ask_name", "taken")
  eq(w.element(player, "mp_ask_problem").caption[1], "macroprocessor.ask-exists")
  eq(lib.get(lib.private(1), "taken").source, "old = 1\n")
  w.enter(player, "mp_ask_name", "mine")
  eq(open(), false)
  eq(w.asks(player), nil)
  eq(lib.get(lib.private(1), "mine").source, "a = 4\n")
  eq(p.lib_name, "mine")
  eq(p.source, "a = 2\n", "saving runs nothing")
  -- a library program: also asked after Run, and saved under its own name
  w.open(player, e)
  w.type(player, "a = 5\n")
  w.press(player, "run")
  w.escape(player)
  eq(w.asks(player), "ask-save")
  w.press(player, "ask_save")
  eq(open(), false)
  eq(lib.get(lib.private(1), "mine").source, "a = 5\n")
  -- the processor goes away: so does the question
  w.open(player, e)
  w.type(player, "a = 6\n")
  w.escape(player)
  w.open(player, e)
  eq(w.asks(player), nil)
  eq(text(), "a = 6\n", "opened again: nothing is lost")
end)

test("editor: closing with changes to a shared program", function()
  local w, _, player, e = editor("a = 1\n")
  local lib = w.library
  lib.save(lib.shared(1), "team", "x = 1\n", "P2", 0)
  w.open(player, e)
  w.pick(player, "team", true)
  w.type(player, "x = 2\n")
  -- a teammate deletes it while the question is open
  w.escape(player)
  eq(w.asks(player), "ask-save")
  local two = w.player(2)
  w.open(two, e)
  w.pick(two, "team", true)
  w.press(two, "lib_delete_shared")
  w.press(two, "lib_delete_shared")
  w.press(player, "ask_save")
  eq(w.asks(player), "ask-save-as")
  w.press(player, "ask_cancel")
  -- only admins may change it: it asks for a name of the player's own
  lib.save(lib.shared(1), "team", "x = 1\n", "P2", 0)
  w.press(player, "undo")
  w.env.settings.global["macroprocessor-shared-admins-only"] = { value = true }
  w.open(player, e)
  w.pick(player, "team", true)
  w.type(player, "x = 3\n")
  w.press(player, "lib_save")
  eq(w.note(player), "lib-shared-admins-only")
  eq(w.element(player, "mp_lib_name").visible, true)
  w.escape(player)
  eq(w.asks(player), "ask-save-as")
  w.enter(player, "mp_ask_name", "own")
  eq(lib.get(lib.private(1), "own").source, "x = 3\n")
  eq(lib.get(lib.shared(1), "team").source, "x = 1\n")
end)

test("library: loading another program asks about unsaved code", function()
  local w, p, player = editor("a = 1\n")
  local lib = w.library
  local function text() return w.element(player, "mp_code").text end
  lib.save(lib.private(1), "one", "x = 1\n", "P1", 0)
  lib.save(lib.shared(1), "two", "x = 2\n", "P1", 0)
  w.open(player, p.entity)
  w.pick(player, "one") -- (the processor runs the code that was there)
  eq(w.asks(player), nil)
  eq(text(), "x = 1\n")
  -- Cancel and Escape stay at the code
  w.type(player, "x = 11\n")
  for _, how in ipairs({ "cancel", "escape" }) do
    w.pick(player, "two", true)
    eq(w.asks(player), "ask-save", how)
    if how == "cancel" then w.press(player, "ask_cancel") else w.escape(player) end
    eq(w.asks(player), nil, how)
    eq(text() .. p.lib_name, "x = 11\none", how)
    eq(player.opened, w.element(player, "macroprocessor_editor"), how)
  end
  -- also when it was run: it still isn't saved
  w.press(player, "run")
  w.pick(player, "two", true)
  eq(w.asks(player), "ask-save")
  w.press(player, "ask_save")
  eq(lib.get(lib.private(1), "one").source, "x = 11\n")
  eq(text() .. p.lib_name, "x = 2\ntwo")
  eq(p.lib_private, nil, "the shared one")
  eq(player.opened, w.element(player, "macroprocessor_editor"))
  -- not saved: Undo brings it back when the program is loaded again
  w.type(player, "x = 22\n")
  w.pick(player, "one")
  w.press(player, "ask_discard")
  eq(text() .. p.lib_name, "x = 11\none")
  eq(lib.get(lib.shared(1), "two").source, "x = 2\n")
  w.pick(player, "two", true)
  w.press(player, "undo")
  eq(text() .. p.lib_name, "x = 22\ntwo")
  -- it was deleted while the question was open
  w.pick(player, "one")
  lib.delete(lib.private(1), "one")
  w.press(player, "ask_discard")
  eq(w.note(player), "lib-gone")
  eq(text(), "x = 22\n")
end)

test("library: the code of a program that was just deleted isn't asked about", function()
  for _, shared in ipairs({ false, true }) do
    local w, p, player = editor(LOOP)
    local lib = w.library
    local shelf = shared and lib.shared(1) or lib.private(1)
    local button = shared and "lib_delete_shared" or "lib_delete"
    local function load(source)
      lib.save(shelf, "gone", source, "P1", 0)
      w.open(player, p.entity)
      w.pick(player, "gone", shared)
      if w.asks(player) then w.press(player, "ask_discard") end
    end
    local function press_delete()
      w.press(player, button)
      w.press(player, button)
      eq(lib.get(shelf, "gone"), nil)
    end
    lib.save(lib.private(1), "other", "o = 1\n", "P1", 0)
    -- load another
    load("a = 1\n")
    press_delete()
    w.pick(player, "other")
    eq(w.asks(player), nil)
    eq(w.element(player, "mp_code").text, "o = 1\n")
    -- the + button
    load("a = 1\n")
    press_delete()
    w.press(player, "lib_new")
    eq(w.asks(player), nil)
    eq(w.element(player, "mp_code").text, "")
    -- close, also after typing and saving, and load another after opening it again
    load("a = 1\n")
    w.type(player, "a = 2\n")
    w.press(player, "lib_save")
    press_delete()
    w.escape(player)
    eq(w.asks(player), nil)
    w.open(player, p.entity)
    eq(w.element(player, "mp_code").text, "a = 2\n", "it stays as a draft")
    w.pick(player, "other")
    eq(w.asks(player), nil)
    -- changed code is still asked about, before or after the delete
    load("a = 1\n")
    w.type(player, "a = 3\n")
    press_delete()
    w.pick(player, "other")
    eq(w.asks(player), "ask-save-as")
    w.press(player, "ask_discard")
    load("a = 1\n")
    press_delete()
    w.type(player, "a = 4\n")
    w.pick(player, "other")
    eq(w.asks(player), "ask-save-as")
    w.press(player, "ask_discard")
  end
  -- a teammate deleted the shared program: the player who has it open is asked
  local w, p, player = editor(LOOP)
  local lib = w.library
  lib.save(lib.shared(1), "team", "a = 1\n", "P1", 0)
  lib.save(lib.private(1), "other", "o = 1\n", "P1", 0)
  w.open(player, p.entity)
  w.pick(player, "team", true)
  local _, e = w.build({ player = 1 })
  local two = w.player(2)
  w.open(two, e)
  w.pick(two, "team", true)
  w.press(two, "lib_delete_shared")
  w.press(two, "lib_delete_shared")
  w.pick(player, "other")
  eq(w.asks(player), "ask-save-as")
end)

test("library: + starts an empty program, and asks about unsaved code", function()
  local w, p, player = editor("a = 1\nwait(1000)\n")
  local lib = w.library
  local function text() return w.element(player, "mp_code").text end
  local function back() return player.opened == w.element(player, "macroprocessor_editor") end
  w.tick(1)
  -- code that is in no library, also when it runs: Escape or Cancel keeps it
  w.press(player, "lib_new")
  eq(w.asks(player), "ask-save-as")
  w.escape(player)
  eq(w.asks(player), nil)
  eq(text(), "a = 1\nwait(1000)\n")
  eq(back(), true)
  w.press(player, "lib_new")
  w.enter(player, "mp_ask_name", "first")
  eq(lib.get(lib.private(1), "first").source, "a = 1\nwait(1000)\n")
  eq(text(), "")
  eq(p.lib_name, nil)
  eq(back(), true)
  eq(p.vm.status, "waiting", "the processor runs on")
  -- empty, or saved: no question
  w.press(player, "lib_new")
  eq(w.asks(player), nil)
  w.pick(player, "first")
  w.press(player, "lib_new")
  eq(w.asks(player), nil)
  eq(text(), "")
  -- changes to a library program: saved to it, or not
  w.pick(player, "first")
  w.type(player, "b = 1\n")
  w.press(player, "lib_new")
  eq(w.asks(player), "ask-save")
  w.press(player, "ask_discard")
  eq(text(), "")
  eq(lib.get(lib.private(1), "first").source, "a = 1\nwait(1000)\n")
  w.pick(player, "first")
  w.press(player, "undo")
  eq(text(), "b = 1\n", "Undo brings it back")
  eq(p.lib_name, "first")
  w.press(player, "lib_new")
  w.press(player, "ask_save")
  eq(text(), "")
  eq(lib.get(lib.private(1), "first").source, "b = 1\n")
  -- Save on the empty editor's code makes a new program, not the old one
  w.type(player, "c = 1\n")
  w.press(player, "lib_save")
  w.enter(player, "mp_lib_name", "second")
  eq(lib.get(lib.private(1), "second").source, "c = 1\n")
  eq(lib.get(lib.private(1), "first").source, "b = 1\n")
end)

test("library: says when a program's name can't be imported", function()
  local w, _, player, e = editor("a = 1\n")
  local lib = w.library
  local mine = lib.private(1)
  w.press(player, "lib_save")
  w.enter(player, "mp_lib_name", "assert")
  eq(w.note(player), "lib-saved-reserved")
  eq(lib.get(mine, "assert").source, "a = 1\n", "it is saved")
  w.press(player, "lib_deploy")
  eq(w.note(player), "lib-saved-reserved")
  w.press(player, "lib_share")
  eq(w.note(player), "lib-shared-reserved")
  eq(lib.get(lib.shared(1), "assert").source, "a = 1\n")
  w.press(player, "lib_save")
  eq(w.note(player), "lib-saved-reserved", "the shared one")
  -- every name: the Library says the same as a program that imports it
  local _, f = w.build({ player = 1, source = "x = 1\n" })
  local api = w.remotes.macroprocessor
  local function works(name, prefix)
    local key = prefix .. name
    return api.set_source(f.unit_number, "import " .. key .. "\nprint(" .. key .. ".f())\n", 1) == nil
      or api.set_source(f.unit_number, "from " .. key .. " import f\nprint(f())\n", 1) == nil
  end
  local reserved = {}
  lib.save(mine, "start", "def f():\n    return 1\n", "P1", 0)
  w.open(player, e)
  w.pick(player, "start")
  for _, name in ipairs({ "good", "my prog", "a, b", "class", "for", "True", "math", "random", "shared", "print", "input",
      "display", "on_gt" }) do
    w.press(player, "lib_rename")
    w.enter(player, "mp_lib_name", name)
    local note = w.note(player)
    assert(note == "lib-renamed-reserved" or note == "lib-renamed", note)
    if note == "lib-renamed-reserved" then reserved[#reserved + 1] = name end
    if name:match("^[%w_]+$") then eq(note == "lib-renamed", works(name, ""), name) end
  end
  eq(table.concat(reserved, " "), "class for True math random shared")
  w.press(player, "lib_rename")
  w.enter(player, "mp_lib_name", "math")
  w.press(player, "lib_share")
  eq(w.note(player), "lib-shared-import", "shared.math is a fine name")
  eq(works("math", "shared."), true)
  -- in the question about unsaved code, it asks for a second Save
  w.press(player, "lib_new")
  w.type(player, "b = 1\n")
  w.escape(player)
  w.enter(player, "mp_ask_name", "class")
  eq(w.element(player, "mp_ask_problem").caption[1], "macroprocessor.ask-reserved")
  eq(lib.get(mine, "class"), nil)
  w.press(player, "ask_save")
  eq(lib.get(mine, "class").source, "b = 1\n")
  eq(w.element(player, "macroprocessor_editor"), nil)
end)

test("library: math and random are only reserved among the player's own programs", function()
  local w, _, player, e = editor("a = 1\n")
  local lib = w.library
  lib.save(lib.shared(1), "math", "a = 1\n", "P1", 0)
  w.open(player, nil)
  w.open(player, e)
  w.pick(player, "math", true)
  w.type(player, "a = 2\n")
  w.press(player, "lib_save")
  eq(w.note(player), "lib-saved", "shared.math can be imported")
  eq(lib.get(lib.shared(1), "math").source, "a = 2\n")
  w.press(player, "lib_new")
  w.type(player, "b = 1\n")
  w.escape(player)
  w.enter(player, "mp_ask_name", "math")
  eq(w.element(player, "mp_ask_problem").caption[1], "macroprocessor.ask-reserved")
end)

test("library: a reserved name that is also taken gives both warnings at once", function()
  local w, _, player = editor("")
  local mine = w.library.private(1)
  w.library.save(mine, "class", "old = 1\n", "P1", 0)
  w.library.save(mine, "fine", "old = 1\n", "P1", 0)
  w.type(player, "b = 1\n")
  w.escape(player)
  w.enter(player, "mp_ask_name", "fine")
  eq(w.element(player, "mp_ask_problem").caption[1], "macroprocessor.ask-exists")
  w.enter(player, "mp_ask_name", "class")
  eq(w.element(player, "mp_ask_problem").caption[1], "macroprocessor.ask-exists-reserved")
  eq(w.library.get(mine, "class").source, "old = 1\n")
  w.press(player, "ask_save")
  eq(w.library.get(mine, "class").source, "b = 1\n")
end)

test("library: a row's tooltip has the program's name, then how many run it", function()
  local w, _, player, e = editor("")
  w.library.save(w.library.private(1), "prog", "wait(1000)\n", "P1", 0)
  w.open(player, nil)
  w.open(player, e)
  w.pick(player, "prog")
  w.press(player, "run")
  w.tick(61)
  local tip = w.library_row(player, "prog").children[1].tooltip
  eq(table.concat(tip, "|"), "macroprocessor.lib-row-tooltip|prog|1")
  local text = World.read_file("locale/en/locale.cfg"):match("\nlib%-row%-tooltip=([^\n]*)")
  assert(text:find("]__1__[", 1, true) and text:find("\\n__2__ __plural_for_parameter__2__{", 1, true), text)
end)

test("library: Save over another program's name asks first", function()
  local w, _, player = editor("a = 1\n")
  local lib = w.library
  lib.save(lib.private(1), "taken", "old = 1\n", "P1", 0)
  w.press(player, "lib_save")
  w.enter(player, "mp_lib_name", "taken")
  eq(w.note(player), "lib-exists")
  eq(lib.get(lib.private(1), "taken").source, "old = 1\n")
  w.enter(player, "mp_lib_name", "taken")
  eq(lib.get(lib.private(1), "taken").source, "a = 1\n")
end)

-- Processors that import the same library program, one in each state.
local function importers(shared)
  local w = World.new()
  local lib = w.library
  w.player(1)
  local shelf = shared and lib.shared(1) or lib.private(1)
  lib.save(shelf, "m", "V = 1\ndef f():\n    return V\n", "P1", 0)
  local name = shared and "shared.m" or "m"
  local src = "import " .. name .. "\nn = 0\nwhile n < 1000:\n    n += 1\n    output.V = " .. name .. ".f()\n    output.N = n\n    wait()\n"
  local procs = {}
  for _, state in ipairs({ "running", "paused", "stopped", "finished" }) do
    procs[state] = w.build({ player = 1,
      source = state == "finished" and "import " .. name .. "\noutput.V = " .. name .. ".f()\n" or src })
  end
  procs.wants_v = w.build({ player = 1, source = "from " .. name .. " import V\noutput.V = V\nwait(1000)\n" })
  procs.failed = w.build({ player = 1, source = "import " .. name .. "\nx = 1 // 0\n" })
  procs.unrelated = w.build({ player = 1, source = LOOP })
  local ed = w.build({ player = 1, source = "" })
  w.tick(3)
  local api = w.remotes.macroprocessor
  api.pause(procs.paused.entity.unit_number)
  api.stop(procs.stopped.entity.unit_number)
  local player = w.players[1]
  w.open(player, ed.entity)
  w.pick(player, "m", shared)
  local function deploy(text)
    w.type(player, text)
    w.press(player, "lib_deploy")
  end
  return w, procs, deploy, player, shelf
end

test("deploy: every processor that imports the program gets it, and keeps its state of running", function()
  for _, shared in ipairs({ false, true }) do
    local w, p, deploy, player = importers(shared)
    deploy("V = 5\ndef f():\n    return V + 1\n")
    eq(w.note(player), "lib-deployed")
    w.tick(1)
    eq(w.out(p.running.entity), "red: signal-N=1 signal-V=6 green: signal-N=1 signal-V=6", "running: from the top")
    has(w.log(p.running), "restarted: library program '" .. (shared and "shared.m" or "m") .. "' was deployed")
    eq(p.paused.vm.paused, true)
    eq(var(p.paused, "n"), nil, "paused: at the top")
    eq(w.out(p.paused.entity), "red:  green: ")
    for _, state in ipairs({ "stopped", "finished", "failed" }) do
      eq(p[state].vm.status, "halted", state)
      eq(p[state].vm.stopped, true, state)
      eq(w.out(p[state].entity), "red:  green: ", state)
      has(w.log(p[state]), "reloaded: library program", state)
    end
    eq(var(p.unrelated, "n"), 4)
    w.remotes.macroprocessor.resume(p.paused.entity.unit_number)
    w.tick(1)
    eq(w.out(p.paused.entity), "red: signal-N=1 signal-V=6 green: signal-N=1 signal-V=6")
  end
end)

test("deploy: a change that compiles to the same bytecode disturbs nothing", function()
  local w, p, deploy = importers(false)
  local vms = {}
  for state, proc in pairs(p) do vms[state] = proc.vm end
  deploy("# a comment\nV = 1\n\ndef f():\n    return V # the same\n")
  for state, proc in pairs(p) do eq(proc.vm, vms[state], state) end
  w.tick(1)
  eq(var(p.running, "n"), 4)
  eq(p.paused.vm.paused, true)
  eq(w.storage.import_texts[p.running.import_ids.m]:sub(1, 11), "# a comment", "but it carries the new text")
end)

test("deploy: a function with other parameters restarts the programs that import it", function()
  local w = World.new()
  local lib = w.library
  local player = w.player(1)
  local _, e = w.build({ player = 1, source = "" })
  local texts = { "def f(x):\n    return 1\n", "def f(x, y):\n    return 1\n" }
  lib.save(lib.private(1), "m", texts[1], "P1", 0)
  local src = "import m\ng = m.f\nn = 0\nwhile True:\n    n += 1\n    wait()\n"
  local p, stopped = w.build({ player = 1, source = src }), w.build({ player = 1, source = src })
  w.remotes.macroprocessor.stop(stopped.entity.unit_number)
  w.tick(5)
  w.open(player, e)
  w.pick(player, "m")
  local function deploy(text)
    w.type(player, text)
    w.press(player, "lib_deploy")
    eq(w.note(player), "lib-deployed")
  end
  local vm = p.vm
  deploy("# a comment\ndef f(x): # another\n    return 1\n")
  eq(p.vm, vm, "the same parameters: it carries on")
  deploy(texts[2])
  assert(p.vm ~= vm, "it restarts")
  eq(p.vm.status, "running")
  eq(stopped.vm.status, "halted")
  has(w.log(p), "restarted: library program 'm' was deployed")
  -- from a save it is the same program again
  local l = World.load(w.save())
  l.configuration_changed()
  has_not(l.log(l.storage.processors[p.entity.unit_number]), "reloaded")
end)

test("deploy: a processor that doesn't compile with it keeps running the old version", function()
  local w, p, deploy, player = importers(false)
  deploy("W = 5\ndef f():\n    return W\n") -- no V any more
  eq(w.note(player), "lib-deployed-failed")
  eq(p.wants_v.vm.status, "waiting")
  eq(w.out(p.wants_v.entity), "red: signal-V=1 green: signal-V=1")
  has(p.wants_v.import_error, "still runs the previous version")
  has(w.log(p.wants_v), "doesn't compile here; still running the previous version")
  w.tick(1)
  eq(w.out(p.running.entity), "red: signal-N=1 signal-V=5 green: signal-N=1 signal-V=5", "the others are updated")
  -- the text it carries is still the old one, so a reset runs the old version again
  eq(w.storage.import_texts[p.wants_v.import_ids.m], "V = 1\ndef f():\n    return V\n")
end)

test("deploy: code with an error is refused, and nothing is saved", function()
  local w, p, deploy, player, shelf = importers(false)
  local vm = p.running.vm
  deploy("V = = 5\n")
  eq(w.note(player), "lib-deploy-error")
  eq(w.library.get(shelf, "m").source, "V = 1\ndef f():\n    return V\n")
  eq(p.running.vm, vm)
end)

-- The numbers in the Library sidebar -------------------------------------------------------------------------

-- "name=n ..." of a Library list, as the player sees it
local function counts(w, player, shared)
  local out = {}
  for _, row in ipairs(w.element(player, shared and "mp_lib_shared_list" or "mp_lib_list").children) do
    out[#out + 1] = row.children[1].caption .. "=" .. row.children[2].caption
  end
  return table.concat(out, " ")
end

test("library: each program shows how many processors run it, also as an import", function()
  local w = World.new()
  local lib = w.library
  w.player(1)
  lib.save(lib.private(1), "loop", LOOP, "P1", 0)
  lib.save(lib.private(1), "base", "V = 1\n", "P1", 0)
  lib.save(lib.private(1), "middle", "import base\nV = base.V\n", "P1", 0)
  lib.save(lib.shared(1), "base", "V = 2\n", "P1", 0)
  lib.save(lib.shared(1), "unused", "x = 1\n", "P1", 0)
  local a = w.build({ source = LOOP, player = 1 })
  local b = w.build({ source = LOOP, player = 1 })
  w.build({ source = "import middle\nwait(100000)\n", player = 1 }) -- and through it, base
  w.build({ source = "import shared.base\nwait(100000)\n", player = 1 })
  w.build({ source = "import shared.base\n", player = 1 }) -- finished
  w.build({ source = "import shared.base\nx = 1 // 0\n", player = 1 }) -- failed
  w.build({ source = LOOP, player = 2, force = 2 }) -- another force
  local _, e = w.build({ source = "", player = 1 })
  local one = w.players[1]
  w.tick(2)
  w.open(one, e)
  eq(counts(w, one), "base=1 loop=2 middle=1")
  eq(counts(w, one, true), "base=1 unused=0")
  -- they follow the processors while the editor is open
  local api = w.remotes.macroprocessor
  api.pause(a.entity.unit_number)
  w.tick(60)
  eq(counts(w, one), "base=1 loop=1 middle=1", "a paused one doesn't count")
  api.resume(a.entity.unit_number)
  api.stop(b.entity.unit_number)
  b.entity.destroy()
  w.tick(60)
  eq(counts(w, one), "base=1 loop=1 middle=1")
  -- a teammate: their own `base` isn't the one that player 1's processors import
  lib.save(lib.private(3), "base", "V = 3\n", "P3", 0)
  local three = w.player(3)
  w.open(three, e)
  eq(counts(w, three), "base=0")
  eq(counts(w, three, true), "base=1 unused=0")
end)

test("library: the numbers tell a loaded program from one that runs, and follow a save", function()
  local w, p, player = editor(LOOP)
  local lib = w.library
  lib.save(lib.private(1), "old", LOOP, "P1", 0)
  lib.save(lib.private(1), "new", "wait(5000)\n", "P1", 0)
  w.open(player, p.entity)
  eq(counts(w, player), "new=0 old=1")
  w.pick(player, "new")
  eq(p.lib_name, "new")
  w.tick(60)
  eq(counts(w, player), "new=0 old=1", "loaded, not run")
  w.press(player, "run")
  eq(counts(w, player), "new=1 old=0", "at once after Run")
  -- saving a newer text: it still runs that program, the version before
  w.type(player, "wait(6000)\n")
  w.press(player, "lib_save")
  eq(p.source, "wait(5000)\n")
  eq(counts(w, player), "new=1 old=0")
  -- saving what the editor has as another program doesn't run that one
  w.press(player, "lib_new")
  w.type(player, "wait(7000)\n")
  w.press(player, "lib_save")
  w.enter(player, "mp_lib_name", "third")
  eq(p.lib_name, "third")
  eq(counts(w, player), "new=0 old=0 third=0")
  w.press(player, "stop")
  eq(counts(w, player), "new=0 old=0 third=0")
end)

test("library: a program that was only loaded counts in no copy of the processor", function()
  local w, p, player, e = editor(LOOP)
  local lib = w.library
  lib.save(lib.shared(1), "team", "wait(5000)\n", "P1", 0)
  w.open(player, e)
  local function count() w.open(player, e) return counts(w, player, true) end
  local function copied(q, how, n)
    eq(q.source, LOOP, how)
    eq(q.vm.status, "waiting", how)
    eq(q.lib_name, "team", how)
    eq(q.lib_unrun, true, how)
    eq(count(), "team=" .. (n or 0), how)
  end
  w.tick(2)
  w.pick(player, "team", true)
  eq(count(), "team=0")
  -- paste, clone, blueprint, blueprint over another processor
  local q, f = w.build({ player = 1, source = "x = 1\n" })
  w.raise("on_entity_settings_pasted", { player_index = 1, source = e, destination = f })
  w.tick(1)
  copied(q, "paste")
  local c = w.build({ event = "on_entity_cloned", from = e })
  w.tick(1)
  copied(c, "clone")
  local tags = {}
  w.raise("on_player_setup_blueprint", { player_index = 1, mapping = { get = function() return { e } end },
    stack = { set_blueprint_entity_tag = function(_, k, v) tags[k] = v end } })
  local b, g = w.build({ player = 1, tags = tags })
  w.tick(1)
  copied(b, "blueprint")
  local o, h = w.build({ player = 1, source = "x = 1\n" })
  w.raise("on_blueprint_settings_pasted", { player_index = 1, entity = h, tags = tags })
  w.tick(1)
  copied(o, "blueprint over it")
  -- a blueprint of one that runs an older version of it does count
  w.raise("on_blueprint_settings_pasted", { player_index = 1, entity = h,
    tags = { macroprocessor_source = "wait(4999)\n", macroprocessor_library = "team" } })
  w.tick(1)
  eq(count(), "team=1")
  -- death: the ghost carries it
  w.raise("on_entity_died", { entity = g })
  local ghost = { valid = true, tags = {} }
  w.raise("on_post_entity_died", { ghost = ghost, prototype = { name = "macroprocessor" }, surface_index = 1, position = g.position })
  eq(ghost.tags.macroprocessor_library_unrun, true)
  -- mined with an undo tag, then upgraded
  local undo = {}
  player.undo_redo_stack = { get_undo_item_count = function() return 1 end,
    get_undo_item = function() return { { type = "removed-entity", target = { name = "macroprocessor", position = f.position } } } end,
    set_undo_tag = function(_, _, k, v) undo[k] = v end }
  w.raise("on_player_mined_entity", { entity = f, player_index = 1 })
  eq(undo.macroprocessor_library_unrun, true)
  local at = f.position
  f.destroy()
  copied(w.build({ event = "on_robot_built_entity", position = at }), "upgrade", 1) -- (1: the older version above)
  -- Run ends it
  w.press(player, "run")
  w.tick(1)
  eq(p.lib_unrun, nil)
  eq(counts(w, player, true), "team=2")
end)

test("library: programs of two players with the same name are counted apart", function()
  local w, p, one, e = editor("wait(5000)\n")
  local lib, two = w.library, w.player(2)
  lib.save(lib.private(1), "x", "wait(5000)\n", "P1", 0)
  lib.save(lib.private(2), "x", "wait(6000)\n", "P2", 0)
  w.open(one, e)
  w.pick(one, "x")
  w.press(one, "run")
  w.tick(1)
  eq(counts(w, one), "x=1")
  w.open(two, e)
  eq(counts(w, two), "x=0")
  w.pick(two, "x")
  eq(p.lib_owner, 2)
  eq(counts(w, two), "x=0", "loaded, not run")
  w.press(two, "run")
  eq(counts(w, two), "x=1")
end)

test("library: a processor counts once for a program, and not for one it no longer runs", function()
  local w, _, player, e = editor("")
  local lib = w.library
  lib.save(lib.private(1), "m", "V = 1\n", "P1", 0)
  w.open(player, e)
  w.pick(player, "m")
  w.type(player, "import m\nwait(5000)\n")
  w.press(player, "run")
  w.tick(1)
  eq(counts(w, player), "m=1", "linked to it, and imports it")
  w.remotes.macroprocessor.set_source(e.unit_number, "wait(9)\n", 1)
  w.tick(1)
  w.open(player, e)
  eq(counts(w, player), "m=0", "the remote interface put another program there")
end)

test("editor: opening something else closes it, and the code stays as a draft", function()
  for _, how in ipairs({ "typed", "new", "load", "nothing" }) do
    local w, p, player, e = editor("a = 1\n")
    local lib = w.library
    lib.save(lib.private(1), "one", "x = 1\n", "P1", 0)
    w.open(player, e)
    if how ~= "nothing" then w.type(player, "a = 2\n") end
    if how == "new" then w.press(player, "lib_new") end
    if how == "load" then w.pick(player, "one") end
    eq(w.asks(player), (how == "new" or how == "load") and "ask-save-as" or nil, how)
    local chest = w.constant({})
    w.open(player, chest)
    eq(player.opened, chest, how)
    eq(w.asks(player), nil, how)
    eq(w.element(player, "macroprocessor_editor"), nil, how)
    eq(w.storage.open_guis[1], nil, how)
    eq(p.draft, how ~= "nothing" and "a = 2\n" or nil, how)
    -- the same for another Macroprocessor
    w.open(player, e)
    eq(w.element(player, "mp_code").text, how ~= "nothing" and "a = 2\n" or "a = 1\n", how)
    w.type(player, "a = 3\n")
    local _, f = w.build({ player = 1, source = "b = 1\n" })
    w.open(player, f)
    eq(w.element(player, "mp_code").text, "b = 1\n", how)
    eq(player.opened, w.element(player, "macroprocessor_editor"), how)
    eq(w.asks(player), nil, how)
    eq(p.draft, "a = 3\n", how)
  end
end)

test("editor: a save that fails keeps the code, and a name is asked about again", function()
  local w, _, player = editor("a = 1\n")
  local lib = w.library
  local mine = lib.private(1)
  lib.save(mine, "taken", "old = 1\n", "P1", 0)
  w.type(player, "a = 2\n")
  -- the name field in the sidebar does nothing while the question is open
  w.press(player, "lib_save")
  w.escape(player)
  eq(w.asks(player), "ask-save-as")
  w.enter(player, "mp_lib_name", "side")
  eq(lib.get(mine, "side"), nil)
  -- typing in the name field takes back a pending overwrite
  w.enter(player, "mp_ask_name", "taken")
  w.raise("on_gui_text_changed", { player_index = 1, element = w.element(player, "mp_ask_name") })
  w.enter(player, "mp_ask_name", "taken")
  eq(lib.get(mine, "taken").source, "old = 1\n")
  eq(w.asks(player), "ask-save-as")
  w.press(player, "ask_cancel")
  -- a full library
  for i = 2, lib.MAX_PROGRAMS do lib.save(mine, "p" .. i, "x = 1\n", "P1", 0) end
  w.press(player, "lib_new")
  w.enter(player, "mp_ask_name", "more")
  eq(w.element(player, "mp_ask_problem").caption[1], "macroprocessor.lib-err-full")
  eq(w.asks(player), "ask-save-as", "still open")
  eq(w.element(player, "mp_code").text, "a = 2\n")
  -- without saving: the empty program is still there after closing
  w.press(player, "ask_discard")
  eq(w.element(player, "mp_code").text, "")
  w.escape(player)
  w.open(player, w.entities[next(w.storage.processors)])
  eq(w.element(player, "mp_code").text, "")
end)

test("library: the loaded program is the highlighted row", function()
  local w, _, player = editor("a = 1\n")
  local lib = w.library
  lib.save(lib.private(1), "same", "x = 1\n", "P1", 0)
  lib.save(lib.shared(1), "same", "x = 1\n", "P1", 0)
  w.open(player, w.storage.processors[w.storage.open_guis[1]].entity)
  local function on(shared) return w.library_row(player, "same", shared).children[1].toggled or false end
  eq(tostring(on(false)) .. tostring(on(true)), "falsefalse")
  w.press(player, "run")
  w.pick(player, "same", true)
  w.pick(player, "same", true)
  eq(tostring(on(false)) .. tostring(on(true)), "falsetrue")
  w.pick(player, "same")
  eq(tostring(on(false)) .. tostring(on(true)), "truefalse")
end)

-- My blueprints: programs in other saves -----------------------------------------------------------------------

-- the rows of the My blueprints list: "name=state ...", and one row's button
local function book_rows(w, player)
  local list = w.element(player, "mp_book_list")
  local out = {}
  for i, row in ipairs(list.children) do
    out[i] = row.children[1].caption .. "=" .. row.children[2].caption[1]:match("%-(%a+)$")
  end
  eq(list.visible, out[1] ~= nil, "hidden while it is empty")
  return table.concat(out, " ")
end
local function pick_book(w, player, name)
  for _, row in ipairs(w.element(player, "mp_book_list").children) do
    if row.children[1].caption == name then
      return w.raise("on_gui_click", { player_index = player.index, element = row.children[1], shift = false })
    end
  end
  error("not in My blueprints: " .. name, 2)
end
local function own(w, name)
  local p = w.library.get(w.library.private(1), name)
  return p and p.source
end
-- A game whose player 1 has these programs, and the record of the book they get
local function make_book(programs, records)
  local w, _, player = editor("")
  for name, source in pairs(programs) do w.library.save(w.library.private(1), name, source, "P1", 0) end
  player.blueprints = records or {}
  w.press(player, "book_save")
  return World.record(player.cursor_stack), w, player
end

test("blueprints: the button gives a book with a blueprint for each of the player's own programs", function()
  local w, p, player = editor(LOOP)
  local lib = w.library
  w.press(player, "book_save")
  eq(w.note(player), "book-no-programs")
  lib.save(lib.private(1), "b", "import a\nfrom shared.s import V\nx = a.A + V\nwait(1000)\n", "P1", 0)
  lib.save(lib.private(1), "a", "A = 1\n", "P1", 0)
  lib.save(lib.private(1), "broken", "x = = 1\n", "P1", 0)
  lib.save(lib.private(2), "not mine", "x = 2\n", "P2", 0)
  lib.save(lib.shared(1), "s", "V = 2\n", "P1", 0)
  player.hand_full = true
  w.press(player, "book_save")
  eq(w.note(player), "book-hand-full")
  player.hand_full = false
  w.press(player, "book_save")
  eq(w.element(player, "mp_code"), nil, "the editor closes")
  eq(player.cursor_stack_temporary, true)
  eq(player.printed[1][1], "macroprocessor.book-given")
  local book = World.record(player.cursor_stack)
  eq(book.type .. ": " .. book.label, "blueprint-book: Macroprocessor programs")
  local names = {}
  for i, r in ipairs(book.contents) do names[i] = r.label end
  eq(table.concat(names, " "), "a b broken")
  -- each one is a working blueprint too, also in a game without the imports
  local tags = { macroprocessor_source = book.contents[2].get_blueprint_entity_tag(1, "macroprocessor_source"),
    macroprocessor_imports = book.contents[2].get_blueprint_entity_tag(1, "macroprocessor_imports") }
  local other = World.new()
  local q = other.build({ player = 1, tags = tags })
  other.tick(1)
  eq(q.vm.status, "waiting")
  eq(var(q, "x"), 3)
  eq(p.source, LOOP, "the processor keeps its program")
end)

test("blueprints: another save lists the programs, and a click copies and loads one", function()
  local book = make_book({ a = "A = 1\n", b = "import a\nx = a.A\n", c = "import b\n", d = "D = 1\n" })
  local w, p, player = editor(LOOP)
  eq(book_rows(w, player), "")
  eq(w.element(player, "mp_book_copy").visible, false)
  player.blueprints = { book }
  w.open(player, p.entity)
  eq(book_rows(w, player), "a=new b=new c=new d=new")
  pick_book(w, player, "c") -- with what it imports, directly or not
  eq(w.note(player), "copy-imports")
  eq(own(w, "c") .. own(w, "b") .. own(w, "a"), "import b\nimport a\nx = a.A\nA = 1\n")
  eq(own(w, "d"), nil)
  eq(w.element(player, "mp_code").text .. p.lib_name, "import b\nc")
  eq(p.source, LOOP, "it runs only after Run")
  eq(book_rows(w, player), "a=same b=same c=same d=new")
  pick_book(w, player, "a")
  eq(w.note(player), "lib-loaded")
  eq(p.lib_name, "a")
  -- a different one of the player's own needs a second click
  w.type(player, "A = 5\n")
  w.press(player, "lib_save")
  eq(book_rows(w, player), "a=older b=same c=same d=new")
  pick_book(w, player, "a")
  eq(w.note(player), "copy-replace-newer")
  eq(own(w, "a"), "A = 5\n")
  pick_book(w, player, "d") -- (anything else cancels)
  pick_book(w, player, "a")
  eq(own(w, "a"), "A = 5\n")
  pick_book(w, player, "a")
  eq(own(w, "a"), "A = 1\n")
  eq(w.element(player, "mp_code").text, "A = 1\n")
  -- an import that the player already has isn't replaced
  w.type(player, "A = 7\n")
  w.press(player, "lib_save")
  w.library.delete(w.library.private(1), "b")
  pick_book(w, player, "b")
  eq(own(w, "b") .. own(w, "a"), "import a\nx = a.A\nA = 7\n")
end)

test("blueprints: unsaved code is asked about, and is never lost by Save", function()
  local book = make_book({ a = "A = 1\n" })
  local w, p, player = editor(LOOP)
  player.blueprints = { book }
  w.open(player, p.entity)
  w.type(player, "mine = 1\n")
  pick_book(w, player, "a")
  eq(w.asks(player), "ask-save-as")
  w.press(player, "ask_cancel")
  eq(w.element(player, "mp_code").text, "mine = 1\n")
  eq(own(w, "a"), nil)
  pick_book(w, player, "a")
  w.press(player, "ask_discard")
  eq(own(w, "a") .. w.element(player, "mp_code").text, "A = 1\nA = 1\n")
  -- the open program is the one that is clicked: what Save just wrote isn't replaced
  w.type(player, "A = 9\n")
  pick_book(w, player, "a")
  eq(w.asks(player), "ask-save")
  w.press(player, "ask_save")
  eq(own(w, "a") .. w.element(player, "mp_code").text, "A = 9\nA = 9\n")
  eq(w.note(player), "copy-replace-newer")
  pick_book(w, player, "a")
  eq(own(w, "a"), "A = 1\n")
  -- the book button asks too: a new program goes into the book
  w.press(player, "lib_new")
  w.type(player, "n = 1\n")
  w.press(player, "book_save")
  eq(w.asks(player), "ask-save-as")
  w.escape(player)
  eq(w.element(player, "mp_code").text, "n = 1\n", "Escape goes back")
  eq(player.cursor_stack.valid_for_read, false)
  w.press(player, "book_save")
  w.enter(player, "mp_ask_name", "new one")
  eq(w.element(player, "mp_code"), nil)
  eq(#World.record(player.cursor_stack).contents, 2)
  eq(player.printed[1][1], "macroprocessor.book-given-again", "there is an old book to delete")
end)

test("blueprints: Copy all, and a second click for the ones that differ", function()
  local book = make_book({ a = "A = 1\n", b = "B = 1\n", c = "C = 1\n" })
  local w, p, player = editor(LOOP)
  w.library.save(w.library.private(1), "b", "B = 2\n", "P1", 0)
  player.blueprints = { book }
  w.open(player, p.entity)
  w.pick(player, "b")
  w.press(player, "book_copy_all")
  eq(w.note(player), "copy-differ")
  eq(own(w, "a") .. own(w, "b") .. own(w, "c"), "A = 1\nB = 2\nC = 1\n")
  w.press(player, "book_copy_all")
  eq(w.note(player), "copy-done")
  eq(own(w, "b") .. w.element(player, "mp_code").text, "B = 1\nB = 1\n", "the open one shows the new text")
  w.press(player, "book_copy_all")
  eq(w.note(player), "copy-none")
  -- no room
  local lib = w.library
  for i = 1, lib.MAX_PROGRAMS do lib.save(lib.private(1), "p" .. i, "", "P1", 0) end
  lib.delete(lib.private(1), "a")
  lib.save(lib.private(1), "last", "", "P1", 0)
  w.press(player, "book_copy_all")
  eq(w.note(player), "lib-err-full")
end)

test("blueprints: the newest book counts, names and places don't, and other blueprints do no harm", function()
  local old = make_book({ a = "A = 1\n", gone = "G = 1\n" })
  local new = make_book({ a = "A = 2\n" }, { old })
  new.label, new.contents[1].label = "something else", "x"
  local w, p, player = editor(LOOP)
  local function record(o) return setmetatable(o, { __index = function(_, k) error("no " .. k) end }) end
  local function odd(tags)
    return record({ valid = true, is_preview = false, type = "blueprint", get_blueprint_entity_count = function() return 1 end,
      get_blueprint_entity_tag = function(_, t) return tags[t] end })
  end
  local tiles = record({ valid = true, is_preview = false, type = "blueprint", get_blueprint_entity_count = function() return 0 end,
    get_blueprint_entity_tag = function() error("Index out of bounds: 1 > 0.") end })
  local outer = record({ valid = true, is_preview = false, type = "blueprint-book", contents = { [2] = new, [7] = tiles } })
  player.blueprints = { tiles, record({ valid = false }), record({ valid = true, is_preview = false, type = "upgrade-planner" }),
    odd({}), odd({ macroprocessor_source = "x = 1\n" }), odd({ macroprocessor_program = "bad [name]", macroprocessor_source = "" }),
    odd({ macroprocessor_program = "no text" }), odd({ macroprocessor_program = 5, macroprocessor_source = "" }), outer, old }
  w.open(player, p.entity)
  eq(book_rows(w, player), "a=new gone=new")
  pick_book(w, player, "a")
  eq(own(w, "a"), "A = 2\n")
  player.blueprints = { old, outer } -- in the other order
  w.open(player, p.entity)
  eq(book_rows(w, player), "a=same gone=new")
end)

test("blueprints: the list says which one is newer", function()
  local function save_own(w, name, source) w.library.save(w.library.private(1), name, source, "P1", 0) end
  local function see(w, p, player, record)
    player.blueprints = { record }
    w.open(player, p.entity)
    return book_rows(w, player)
  end
  -- save 1 makes a book, save 2 copies from it
  local book1, w1, player1 = make_book({ a = "A = 1\n", b = "B = 1\n", c = "C = 1\n" })
  local p1 = w1.build({ player = 1, source = LOOP })
  local w2, p2, player2 = editor(LOOP)
  eq(see(w2, p2, player2, book1), "a=new b=new c=new")
  w2.press(player2, "book_copy_all")
  -- each changes some
  save_own(w1, "a", "A = 2\n")
  save_own(w1, "c", "C = 2\n")
  save_own(w2, "b", "B = 5\n")
  save_own(w2, "c", "C = 5\n")
  eq(see(w1, p1, player1, book1), "a=older b=same c=older")
  eq(see(w2, p2, player2, book1), "a=same b=older c=older")
  w1.press(player1, "book_save")
  local book2 = World.record(player1.cursor_stack)
  eq(see(w1, p1, player1, book2), "a=same b=same c=same")
  eq(see(w1, p1, player1, book1), "a=older b=same c=older", "an old book")
  eq(see(w2, p2, player2, book2), "a=newer b=older c=differs")
  -- Copy all: only the newer one at once, but not over changes in the editor
  w2.pick(player2, "a")
  w2.type(player2, "A = 77\n")
  w2.press(player2, "book_copy_all")
  eq(own(w2, "a"), "A = 1\n")
  w2.type(player2, "A = 1\n")
  w2.open(player2, p2.entity) -- (so that the next click isn't the second one)
  w2.press(player2, "book_copy_all")
  eq(w2.note(player2), "copy-differ")
  eq(own(w2, "a") .. own(w2, "b") .. own(w2, "c"), "A = 2\nB = 5\nC = 5\n")
  eq(w2.element(player2, "mp_code").text, "A = 2\n")
  eq(book_rows(w2, player2), "a=same b=older c=differs")
  -- a third save, two books behind: one click updates it
  local w3, p3, player3 = editor(LOOP)
  see(w3, p3, player3, book1)
  w3.press(player3, "book_copy_all")
  save_own(w1, "a", "A = 3\n")
  w1.open(player1, p1.entity)
  w1.press(player1, "book_save")
  local book3 = World.record(player1.cursor_stack)
  eq(see(w3, p3, player3, book3), "a=newer b=same c=newer")
  pick_book(w3, player3, "a")
  eq(own(w3, "a") .. w3.note(player3), "A = 3\ncopy-one")
  -- back to an earlier text: it can't tell
  save_own(w3, "a", "A = 1\n")
  eq(see(w3, p3, player3, book3), "a=differs b=same c=newer")
end)

test("blueprints: a program in the book has the same text of its imports as the book", function()
  local MAIN = "import dep\nprint(dep.x)\n"
  -- what each program of the book prints when its blueprint is built in a new game
  local function prints(book, name)
    for _, record in pairs(book.contents) do
      if record.get_blueprint_entity_tag(1, "macroprocessor_program") == name then
        local w = World.new()
        local p = w.build({ player = 1, tags = { macroprocessor_source = record.get_blueprint_entity_tag(1, "macroprocessor_source"),
          macroprocessor_imports = record.get_blueprint_entity_tag(1, "macroprocessor_imports") } })
        w.tick(2)
        return w.log(p)
      end
    end
  end
  local book1, a, playera = make_book({ dep = "x = 1\n", main = MAIN })
  local b, pb, playerb = editor(LOOP)
  playerb.blueprints = { book1 }
  b.open(playerb, pb.entity)
  b.press(playerb, "book_copy_all")
  a.library.save(a.library.private(1), "dep", "x = 2\n", "P1", 0)
  a.library.save(a.library.private(1), "top", "import main\n", "P1", 0)
  playera.blueprints = { book1 }
  a.open(playera, select(2, next(a.storage.processors)).entity)
  a.press(playera, "book_save")
  local book2 = World.record(playera.cursor_stack)
  has(prints(book2, "main"), "started\n2\n")
  -- dep is newer in My blueprints, main is the same, and top is only there
  playerb.blueprints = { book2 }
  b.open(playerb, pb.entity)
  eq(book_rows(b, playerb), "dep=newer main=same top=new")
  b.press(playerb, "book_save")
  local book3 = World.record(playerb.cursor_stack)
  has(prints(book3, "main"), "started\n2\n")
  has(prints(book3, "top"), "started\n2\n")
  -- the other way around: the player's own dep is the newer one, and top is only in My blueprints
  local c, pc, playerc = editor(LOOP)
  playerc.blueprints = { book2 }
  c.open(playerc, pc.entity)
  pick_book(c, playerc, "dep")
  c.library.save(c.library.private(1), "dep", "x = 3\n", "P1", 0)
  c.open(playerc, pc.entity)
  eq(book_rows(c, playerc), "dep=older main=new top=new")
  c.press(playerc, "book_save")
  local book4 = World.record(playerc.cursor_stack)
  has(prints(book4, "main"), "started\n3\n")
  has(prints(book4, "top"), "started\n3\n")
end)

test("blueprints: a book without history still tells what changed since it was seen", function()
  local old = make_book({ a = "A = 1\n" })
  local tag = old.contents[1].get_blueprint_entity_tag
  old.contents[1].get_blueprint_entity_tag = function(i, t) return t ~= "macroprocessor_program_history" and tag(i, t) or nil end
  local w, p, player = editor(LOOP)
  w.library.save(w.library.private(1), "a", "A = 1\n", "P1", 0)
  player.blueprints = { old }
  w.open(player, p.entity)
  eq(book_rows(w, player), "a=same")
  w.library.save(w.library.private(1), "a", "A = 2\n", "P1", 0)
  w.open(player, p.entity)
  eq(book_rows(w, player), "a=older")
end)

test("blueprints: the history of a program has a limit, and the newest texts stay", function()
  local w, p, player = editor(LOOP)
  local lib = w.library
  local books = {}
  for i = 1, 105 do
    lib.save(lib.private(1), "a", "A = " .. i .. "\n", "P1", 0)
    w.open(player, p.entity)
    w.press(player, "book_save")
    books[i] = World.record(player.cursor_stack)
  end
  local n = 0
  for _ in lib.get(lib.private(1), "a").history:gmatch("%S+") do n = n + 1 end
  eq(n, 100)
  for i, state in pairs({ [105] = "same", [104] = "older", [6] = "older", [5] = "differs" }) do
    player.blueprints = { books[i] }
    w.open(player, p.entity)
    eq(book_rows(w, player), "a=" .. state, i)
  end
end)

test("blueprints: ones that the game hasn't sent yet appear by themselves", function()
  local book = make_book({ a = "A = 1\n" })
  local w, p, player = editor(LOOP)
  book.is_preview = true
  player.blueprints = { book }
  w.open(player, p.entity)
  eq(book_rows(w, player), "")
  w.tick(60)
  eq(book_rows(w, player), "")
  book.is_preview = false
  w.tick(60)
  eq(book_rows(w, player), "a=new")
  w.escape(player)
  eq(w.storage.blueprint_programs[1], nil, "kept only while the editor is open")
end)

test("blueprints: a program called * isn't all programs", function()
  local book = make_book({ ["*"] = "x = 1\n", b = "x = 1\n" })
  local w, p, player = editor(LOOP)
  local lib = w.library
  for _, name in ipairs({ "*", "b" }) do lib.save(lib.private(1), name, "x = 2\n", "P1", 0) end
  player.blueprints = { book }
  w.open(player, p.entity)
  local function mine() return (own(w, "*") .. own(w, "b")):gsub("%s", "") end
  pick_book(w, player, "*")
  eq(w.note(player), "copy-replace")
  w.press(player, "book_copy_all")
  eq(w.note(player), "copy-differ")
  eq(mine(), "x=2x=2")
  pick_book(w, player, "*")
  eq(w.note(player), "copy-replace", "and the other way round")
  eq(mine(), "x=2x=2")
  pick_book(w, player, "*")
  eq(mine(), "x=1x=2")
  -- the same for the Shared library
  for _, name in ipairs({ "*", "b" }) do lib.save(lib.shared(1), name, "x = 3\n", "P1", 0) end
  w.open(player, p.entity)
  w.pick(player, "*", true)
  w.press(player, "lib_copy_shared")
  eq(w.note(player), "copy-replace")
  w.press(player, "lib_copy_shared", nil, true)
  eq(w.note(player), "copy-differ")
  eq(mine(), "x=1x=2")
end)

test("blueprints: a new book keeps the shared programs that this save doesn't have", function()
  local w1, _, player1 = editor(LOOP)
  local lib = w1.library
  local main = "import shared.s\nprint(shared.s.x)\n"
  lib.save(lib.private(1), "main", main, "P1", 0)
  lib.save(lib.private(1), "half", main .. "bad =", "P1", 0)
  lib.save(lib.shared(1), "s", "x = 42\n", "P1", 0)
  w1.press(player1, "book_save")
  local book = World.record(player1.cursor_stack)
  local function imports(b, name)
    for _, r in ipairs(b.contents) do
      if r.label == name then return r.get_blueprint_entity_tag(1, "macroprocessor_imports") end
    end
  end
  eq(imports(book, "main")["shared.s"], "x = 42\n")
  -- another save, where the player also changes the program
  for _, change in ipairs({ "", "# changed\n", "bad =" }) do
    local w2, p2, player2 = editor(LOOP)
    player2.blueprints = { book }
    w2.open(player2, p2.entity)
    pick_book(w2, player2, "main")
    if change ~= "" then w2.library.save(w2.library.private(1), "main", main .. change, "P1", 0) end
    w2.press(player2, "book_save")
    local again = World.record(player2.cursor_stack)
    eq(imports(again, "main")["shared.s"], "x = 42\n", change)
    -- a third, empty one builds it
    if change ~= "bad =" then
      local w3 = World.new()
      local q = w3.build({ player = 1, tags = { macroprocessor_source = main .. change, macroprocessor_imports = imports(again, "main") } })
      w3.tick(2)
      has(w3.log(q), "\n42\nfinished")
    end
  end
  -- a save with a shared s of its own uses that one, as before
  local w4, p4, player4 = editor(LOOP)
  w4.library.save(w4.library.shared(1), "s", "x = 7\n", "P1", 0)
  player4.blueprints = { book }
  w4.open(player4, p4.entity)
  pick_book(w4, player4, "main")
  w4.press(player4, "book_save")
  eq(imports(World.record(player4.cursor_stack), "main")["shared.s"], "x = 7\n")
end)

test("blueprints: imports in a book that aren't text are left out", function()
  local function record(imports)
    local tags = { macroprocessor_source = "x = 1\n", macroprocessor_imports = imports, macroprocessor_program = "a",
      macroprocessor_program_version = 1 }
    return { valid = true, type = "blueprint", get_blueprint_entity_count = function() return 1 end,
      get_blueprint_entity_tag = function(_, name) return tags[name] end }
  end
  for _, imports in ipairs({ { "x = 1", "x = 2" }, { b = "y = 1\n", "x = 2" }, { b = "y = 1\n", c = 5, d = {}, [2.5] = "x" }, 5, "b" }) do
    for _, button in ipairs({ "one", "all" }) do
      local w, p, player = editor(LOOP)
      player.blueprints = { record(imports) }
      w.open(player, p.entity)
      if button == "one" then pick_book(w, player, "a") else w.press(player, "book_copy_all") end
      eq(own(w, "a"), "x = 1\n")
      eq(own(w, "b"), type(imports) == "table" and imports.b or nil)
      eq(#w.library.names(w.library.private(1)), type(imports) == "table" and imports.b and 2 or 1)
    end
  end
end)

test("blueprints: a new book keeps what only the old one has, and what is newer there", function()
  local function save_own(w, name, source) w.library.save(w.library.private(1), name, source, "P1", 0) end
  local function texts(book)
    local out = {}
    for i, r in ipairs(book.contents) do
      out[i] = r.label .. ":" .. r.get_blueprint_entity_tag(1, "macroprocessor_source"):gsub("%s+$", "")
    end
    return table.concat(out, " ")
  end
  -- save 1 and save 2 both start from book 1, then save 1 makes book 2
  local book1, w1, player1 = make_book({ a = "A = 1\n", b = "B = 1\n", c = "C = 1\n", only = "import a\nx = a.A\n" })
  local w2, p2, player2 = editor(LOOP)
  player2.blueprints = { book1 }
  w2.open(player2, p2.entity)
  w2.press(player2, "book_copy_all")
  save_own(w1, "a", "A = 2\n")
  save_own(w1, "c", "C = 2\n")
  player1.blueprints = { book1 }
  w1.open(player1, w1.entities[next(w1.storage.processors)])
  w1.press(player1, "book_save")
  local book2 = World.record(player1.cursor_stack)
  eq(texts(book2), "a:A = 2 b:B = 1 c:C = 2 only:import a\nx = a.A")
  eq(#player1.printed, 2, "nothing differs: no more than the note for each book")
  -- save 2: a is newer in the book, b in the save, c changed in both, and `only` isn't in the save
  save_own(w2, "b", "B = 5\n")
  save_own(w2, "c", "C = 5\n")
  save_own(w2, "mine", "M = 1\n")
  w2.library.delete(w2.library.private(1), "only")
  player2.blueprints = { book2 }
  w2.open(player2, p2.entity)
  eq(book_rows(w2, player2), "a=newer b=older c=differs only=new")
  w2.press(player2, "book_save")
  local book3 = World.record(player2.cursor_stack)
  eq(texts(book3), "a:A = 2 b:B = 5 c:C = 5 mine:M = 1 only:import a\nx = a.A")
  eq(book3.contents[5].get_blueprint_entity_tag(1, "macroprocessor_imports").a, "A = 2\n", "with the import it had")
  eq(player2.printed[1][1], "macroprocessor.book-given-again")
  eq(table.concat(player2.printed[2], "|"), "macroprocessor.book-given-differ|c")
  eq(own(w2, "a") .. tostring(own(w2, "only")), "A = 1\nnil", "the save's own programs don't change")
  -- save 1 sees all of it in the new book alone, and c still isn't replaced without a question
  player1.blueprints = { book3 }
  w1.open(player1, w1.entities[next(w1.storage.processors)])
  eq(book_rows(w1, player1), "a=same b=newer c=differs mine=new only=same")
end)

test("blueprints: a book made before all blueprints are there asks first, and says to keep the old one", function()
  local book = make_book({ a = "A = 1\n" })
  local w, p, player = editor(LOOP)
  w.library.save(w.library.private(1), "b", "B = 1\n", "P1", 0)
  book.is_preview = true
  player.blueprints = { book }
  w.open(player, p.entity)
  w.press(player, "book_save")
  eq(w.note(player), "book-waiting")
  eq(player.cursor_stack.valid_for_read, false)
  w.press(player, "book_copy_all") -- (anything else cancels)
  w.press(player, "book_save")
  eq(w.note(player), "book-waiting")
  w.press(player, "book_save")
  eq(player.printed[1][1], "macroprocessor.book-given-waiting")
  eq(#World.record(player.cursor_stack).contents, 1)
  -- it arrives between the two clicks: the book has everything
  w.open(player, p.entity)
  w.press(player, "book_save")
  book.is_preview = false
  w.press(player, "book_save")
  eq(player.printed[2][1], "macroprocessor.book-given-again")
  eq(#World.record(player.cursor_stack).contents, 2)
end)

test("blueprints: while some aren't there yet, the list is only made anew when it changes", function()
  local one, two = make_book({ a = "A = 1\n" }), make_book({ b = "B = 1\n" })
  local w, p, player = editor(LOOP)
  local reads, count = 0, one.contents[1].get_blueprint_entity_count
  one.contents[1].get_blueprint_entity_count = function() reads = reads + 1 return count() end
  two.is_preview = true
  local same = make_book({ a = "A = 1\n" })
  same.is_preview = true
  player.blueprints = { one, two, two, same }
  w.open(player, p.entity)
  local row, before = w.element(player, "mp_book_list").children[1], reads
  w.tick(300)
  eq(row.valid, true, "the same rows")
  eq(reads, before, "and the blueprints aren't read again")
  same.is_preview = false
  w.tick(60)
  assert(reads > before, "read again")
  eq(row.valid, true, "but it changes no row")
  two.is_preview = false
  w.tick(60)
  eq(book_rows(w, player), "a=new b=new")
  pick_book(w, player, "a")
  eq(book_rows(w, player), "a=same b=new", "a new state shows")
end)

test("blueprints: a first click that only asks copies no imports either", function()
  local book = make_book({ main = "import alarms\nx = 1\n", alarms = "A = 1\n" })
  local w, p, player = editor(LOOP)
  w.library.save(w.library.private(1), "main", "x = 2\n", "P1", 0)
  player.blueprints = { book }
  w.open(player, p.entity)
  pick_book(w, player, "main")
  eq(w.note(player), "copy-replace")
  eq(own(w, "alarms"), nil)
  pick_book(w, player, "main")
  eq(own(w, "main") .. own(w, "alarms"), "import alarms\nx = 1\nA = 1\n")
  -- the same program, but without its import: that is still copied
  w.library.delete(w.library.private(1), "alarms")
  w.open(player, p.entity)
  pick_book(w, player, "main")
  eq(own(w, "alarms"), "A = 1\n")
end)

test("library: the copy button of the player's own programs saves the text under a new name", function()
  for _, shared in ipairs({ false, true }) do
    local w, p, player = editor(LOOP)
    local lib = w.library
    local shelf = shared and lib.shared(1) or lib.private(1)
    lib.save(shelf, "smelter", "a = 1\n", "P1", 0)
    lib.save(lib.private(1), "taken", "t = 1\n", "P1", 0)
    w.open(player, p.entity)
    w.pick(player, "smelter", shared)
    w.type(player, "a = 2\n")
    w.press(player, "lib_save_copy")
    eq(w.note(player), "lib-name-prompt")
    eq(w.asks(player), nil)
    w.enter(player, "mp_lib_name", "taken")
    eq(w.note(player), "lib-exists")
    w.enter(player, "mp_lib_name", "smelter 2")
    eq(own(w, "smelter 2") .. lib.get(shelf, "smelter").source .. own(w, "taken"), "a = 2\na = 1\nt = 1\n")
    eq(p.lib_name .. tostring(p.lib_private), "smelter 2true", "the copy is the open one")
    eq(p.source, LOOP, "nothing runs")
  end
end)

test("library: the copy button copies shared programs to the player's own", function()
  local w, p, player = editor(LOOP)
  local lib = w.library
  w.press(player, "lib_copy_shared")
  eq(w.note(player), "lib-pick-shared")
  for _, n in ipairs({ "a", "b", "c" }) do lib.save(lib.shared(1), n, n .. " = 1\n", "P2", 0) end
  w.open(player, p.entity)
  w.pick(player, "a", true)
  w.press(player, "lib_copy_shared")
  eq(w.note(player), "copy-one")
  eq(own(w, "a"), "a = 1\n")
  eq(lib.get(lib.shared(1), "a").source, "a = 1\n", "the shared one stays")
  eq(p.lib_private, nil, "and stays open")
  w.press(player, "lib_copy_shared")
  eq(w.note(player), "copy-same")
  lib.save(lib.private(1), "a", "a = 2\n", "P1", 0)
  w.press(player, "lib_copy_shared")
  eq(w.note(player), "copy-replace")
  eq(own(w, "a"), "a = 2\n")
  -- a click in My blueprints cancels that, also one that waits for its own second click
  player.blueprints = { (make_book({ a = "a = 3\n" })) }
  w.open(player, p.entity)
  w.pick(player, "a", true)
  w.press(player, "lib_copy_shared")
  pick_book(w, player, "a")
  eq(w.note(player), "copy-replace")
  w.press(player, "lib_copy_shared")
  eq(w.note(player), "copy-replace")
  eq(own(w, "a"), "a = 2\n")
  -- Shift: all of them. A click on one doesn't confirm that
  w.press(player, "lib_copy_shared", nil, true)
  eq(w.note(player), "copy-differ")
  eq(own(w, "a") .. own(w, "b") .. own(w, "c"), "a = 2\nb = 1\nc = 1\n")
  w.press(player, "lib_copy_shared", nil, true)
  eq(own(w, "a"), "a = 1\n")
  eq(w.note(player), "copy-done")
end)

test("editor: the Debug pane shows Cost and Variables as rows, with the names in one column", function()
  local w, p, player = editor("a = 45\nlong_name = list(range(3000))\nwhile True:\n    wait()\n")
  local function rows()
    local out, widths = {}, {}
    for _, c in ipairs(w.element(player, "mp_debug").children) do
      local cells = c.children or {}
      if #cells == 2 and cells[1].style.width then
        out[#out + 1] = tostring(cells[1].caption) .. "=" .. tostring(cells[2].caption):sub(1, 9)
        widths[#widths + 1] = cells[1].style.width
      end
    end
    return out, widths
  end
  w.tick(200)
  local function memory(n) -- the row, and how its tooltip starts
    p.vm.mem = n
    w.tick(61)
    for _, c in ipairs(w.element(player, "mp_debug").children) do
      local cells = c.children or {}
      if #cells == 2 and cells[1].caption == "Memory" then
        return cells[2].caption .. " | " .. (cells[2].tooltip or cells[1].tooltip):match("^(.-) items%.")
      end
    end
  end
  eq(memory(0), "< 1% | 0 of 1,000,000")
  eq(memory(447), "< 1% | 447 of 1,000,000")
  eq(memory(9999), "< 1% | 9,999 of 1,000,000", "the tooltip changes when the percentage doesn't")
  eq(memory(10000), "1% | 10,000 of 1,000,000")
  eq(memory(999999), "99% | 999,999 of 1,000,000")
  eq(memory(1000000), "100% | 1,000,000 of 1,000,000")
  eq(memory(1234567), "100% | More than 1,000,000")
  local out = rows()
  has(out[1], "Steps=")
  eq(out[2], "Time=0.0041 ms")
  eq(out[3], "Memory=100%")
  -- the time comes in the player's language, once per second
  local before = w.translations
  for text, want in pairs({ ["Dauer: 1,5 ms"] = "1.5000 ms", ["Süre: 0.012345ms"] = "0.0123 ms", ["soon"] = "soon" }) do
    w.time_text = text
    w.tick(60)
    eq(w.element(player, "mp_cost_time").caption, want)
  end
  eq(w.translations, before + 3)
  w.press(player, "pause")
  local widths
  out, widths = rows()
  eq(out[1], "a=45")
  eq(out[2], "long_name=[0, 1, 2,")
  eq(widths[1], widths[2])
end)

-- help() for the player's programs ----------------------------------------------------------------------------------

-- What a console line prints, headings as "## ".
local function console(w, player, p, line)
  local log = (p.vm and p.vm.log) or p.console or {}
  local before = log.seq or 0
  w.enter(player, "mp_console_input", line)
  log = (p.vm and p.vm.log) or p.console
  local out = {}
  for i = #log - ((log.seq or 0) - before) + 2, #log do out[#out + 1] = (log[i]:gsub("^\1", "## ")) end
  return table.concat(out, "\n")
end

local ALARMS = [[
# ------------------
# Rings when something is missing.
#
#   ring(3)
# ------------------

LIMIT = 5   # not help

# Rings n times.
#   n: a whole number
def ring(n, sound=(1, 2), text="a # (b",   # the text
         last=None):
    # not this one
    return n

def stop():
    # Stops ringing.
    pass

# Not for players
def _hidden():
    pass

def bare(): return 1
]]

test("help: a program's comment and its functions, and each function's comment", function()
  local w, p, player = editor("a = 1\n")
  local lib = w.library
  lib.save(lib.private(1), "alarms", ALARMS, "P1", 0)
  eq(console(w, player, p, "help(alarms)"), "## alarms\nRings when something is missing.\n\n  ring(3)\n\n## Functions\n"
    .. "  ring(n, sound=(1, 2), text=\"a # (b\", last=None)\n      Rings n times.\n  stop()\n      Stops ringing.\n"
    .. "  bare()\n\nhelp(alarms.ring) explains one of them.")
  eq(console(w, player, p, "help(alarms.ring)"),
    "## alarms.ring(n, sound=(1, 2), text=\"a # (b\", last=None)\nRings n times.\n  n: a whole number")
  eq(console(w, player, p, "help(alarms.stop)"), "## alarms.stop()\nStops ringing.")
  eq(console(w, player, p, "help(alarms._hidden)"), "## alarms._hidden()\nNot for players")
  has(console(w, player, p, "help(alarms.bare)"), "It has no help. Write a comment right above def bare in alarms")
  eq(console(w, player, p, "help(alarms.nope)"), "The program alarms has no function called 'nope'. Try help(alarms).")
  eq(console(w, player, p, 'help("alarms.stop")'), "## alarms.stop()\nStops ringing.")
  has(console(w, player, p, "help(nothing)"), "No help for 'nothing'")
end)

test("help: programs without a comment, with one for a function, or that don't compile", function()
  local w, p, player = editor("a = 1\n")
  local lib = w.library
  local function show(source, topic)
    lib.save(lib.private(1), "m", source, "P1", 0)
    return console(w, player, p, "help(" .. (topic or "m") .. ")")
  end
  has(show(""), "It has no help. Write a comment at the top of the program")
  has(show("x = 1\n"), "It has no help")
  eq(show("def f():\n    pass\n"), "## m\n## Functions\n  f()\n\nhelp(m.f) explains one of them.")
  eq(show("\n# Adds one.\ndef f(x):\n    return x + 1\n"),
    "## m\nAdds one.\n\n## Functions\n  f(x)\n\nhelp(m.f) explains one of them.")
  eq(show("# Adds one.\ndef f(x):\n    return x + 1\n", "m.f"), "## m.f(x)\nAdds one.")
  eq(show("# About\r\n\r\n# F\r\ndef f(a,\r\n  b\r\n):\r\n  pass\r\nx = = 1\n", "m.f"), "## m.f(a, b)\nF")
  show("def f(a, 'b", "m.f") -- (unfinished text must not break it)
  show("def f(\n\n", "m")
  -- the last def of a name counts
  eq(show("# one\ndef f(): pass\n\n# two\ndef f(x): pass\n", "m.f"), "## m.f(x)\ntwo")
end)

test("help: a program with the name of a topic shows after it", function()
  local w, p, player = editor("a = 1\n")
  local lib = w.library
  local before = console(w, player, p, "help(control)")
  lib.save(lib.private(1), "control", "# Mine.\n\ndef f(): pass\n", "P1", 0)
  has(console(w, player, p, "help(control)"), before .. "\n\n## control\nMine.\n")
  eq(console(w, player, p, "help(control.f)"):match("^[^\n]+"), "## control.f()")
end)

test("help: the Shared library, and only programs that the player could import", function()
  local w, p, player, e = editor("a = 1\n")
  local lib = w.library
  eq(console(w, player, p, "help(shared)"), "## The Shared library\nIt has no programs yet.")
  lib.save(lib.shared(1), "bells", ALARMS, "P2", 0)
  lib.save(lib.shared(1), "a", "x = 1\n", "P2", 0)
  eq(console(w, player, p, "help(shared)"), "## The Shared library\n  shared.a\n  shared.bells: Rings when something is missing.")
  eq(console(w, player, p, "help(shared.bells.stop)"), "## shared.bells.stop()\nStops ringing.")
  has(console(w, player, p, "help(bells)"), "No help for 'bells'")
  -- a teammate's own programs stay their own
  lib.save(lib.private(2), "secret", "# Secret\n", "P2", 0)
  has(console(w, player, p, "help(secret)"), "No help for 'secret'")
  lib.save(lib.private(1), "mine", "# Mine\n", "P1", 0)
  has(console(w, player, p, "help(mine)"), "Mine")
  eq(p.import_owner, 1)
  local other = w.player(2)
  w.open(other, e)
  has(console(w, other, p, "help(mine)"), "No help for 'mine'")
  has(console(w, other, p, "help(shared.bells)"), "Rings when")
end)

-- Library mods -------------------------------------------------------------------------------------------------

local function std(programs, more)
  local mods = { ["std-mod"] = { data_type = "macroprocessor-library", localised_name = "Standard library",
    localised_description = "About it", data = { prefix = "std", programs = programs } } }
  for k, v in pairs(more or {}) do mods[k] = v end
  return { mod_data = mods }
end
local STD = { one = { source = "# First line\n# More\n\ndef f():\n    return 1\n" },
  two = { source = "from std import one\nV = one.f() + 1\nwait(1000)\n" } }

test("library mods: without one the sidebar is as before", function()
  local w, _, player = editor("a = 1\n", { mod_data = { other = { data_type = "x", data = {} } } })
  local side = w.element(player, "mp_lib_side")
  eq(#side.children, 7)
end)

test("library mods: load, run, count and copy a program, but never change it", function()
  local w, p, player, e = editor("import std.one\nwhile True:\n    output.N = std.one.f()\n    wait()\n", std(STD))
  local lib = w.library
  eq(p.compile_error, nil)
  w.tick(4)
  eq(w.out(e), "red: signal-N=1 green: signal-N=1")
  eq(#w.element(player, "mp_lib_side").children, 9)
  w.tick(60)
  eq(w.library_row(player, "one", "std").children[2].caption, "1", "an import counts")
  eq(w.library_row(player, "two", "std").children[2].caption, "0")
  for _, name in ipairs({ "one", "two" }) do -- the same tooltip as the player's own programs have
    local tooltip = w.library_row(player, name, "std").children[1].tooltip
    eq(tooltip[1], "macroprocessor.lib-row-tooltip")
    eq(tooltip[2], "std." .. name)
  end
  -- its copy button needs a program of this library
  w.press(player, "lib_copy_pack")
  eq(w.note(player), "lib-pick-pack")
  w.type(player, "a = 1\n")
  w.pick(player, "two", "std")
  eq(w.asks(player), "ask-save-as", "the typed code is not saved")
  w.press(player, "ask_discard")
  eq(w.element(player, "mp_code").text, STD.two.source)
  eq(p.lib_pack .. "." .. p.lib_name, "std.two")
  eq(w.library_row(player, "two", "std").children[1].toggled, true)
  w.press(player, "run")
  w.tick(61)
  eq(p.compile_error, nil)
  eq(w.library_row(player, "two", "std").children[2].caption, "1")
  -- the buttons of the other lists don't act on it
  for action, note in pairs({ lib_rename = "lib-pick", lib_share = "lib-pick", lib_delete = "lib-pick",
    lib_delete_shared = "lib-pick-shared", lib_copy_shared = "lib-pick-shared" }) do
    w.press(player, action)
    eq(w.note(player), note, action)
  end
  -- its code can only be read
  eq(w.element(player, "mp_code").read_only, true)
  eq(pcall(w.type, player, "V = 5\n"), false)
  eq(w.press(player, "lib_save"), false)
  eq(w.press(player, "lib_deploy"), false)
  -- a changed one, such as from an older version of the mod, can be edited. Save makes a program of the player's own
  w.escape(player)
  p.draft = "V = 4\n"
  w.open(player, e)
  eq(w.element(player, "mp_code").read_only or false, false)
  w.type(player, "V = 5\n")
  for _, action in ipairs({ "lib_deploy", "lib_save" }) do
    w.press(player, action)
    eq(w.note(player), "lib-pack-read-only")
  end
  w.enter(player, "mp_lib_name", "mine")
  eq(own(w, "mine"), "V = 5\n")
  eq(p.lib_pack, nil)
  eq(p.lib_private, true)
  eq(lib.get(lib.pack("std"), "two").source, STD.two.source)
  eq(pcall(lib.save, lib.pack("std"), "two", "x", "P1", 0), false)
  -- copy: only the program itself; what it imports still comes from the mod
  w.pick(player, "two", "std")
  w.press(player, "lib_copy_pack")
  eq(w.note(player), "copy-one")
  eq(own(w, "two"), STD.two.source)
  eq(own(w, "std.one"), nil)
  -- the copy is open, to edit it
  eq(p.lib_name, "two") eq(p.lib_pack, nil) eq(p.lib_private, true)
  eq(w.element(player, "mp_code").read_only or false, false)
  w.type(player, "V = 9\n")
  w.press(player, "lib_save")
  eq(own(w, "two"), "V = 9\n")
  w.pick(player, "two", "std")
  w.press(player, "lib_copy_pack")
  eq(w.note(player), "copy-replace")
  w.press(player, "lib_copy_shared")
  w.press(player, "lib_copy_pack")
  eq(w.note(player), "copy-replace", "another button cancels the second click")
  eq(own(w, "two"), "V = 9\n")
  w.press(player, "lib_copy_pack", nil, true)
  eq(w.note(player), "copy-differ")
  eq(own(w, "one"), STD.one.source)
  w.press(player, "lib_copy_pack", nil, true)
  eq(own(w, "two"), STD.two.source)
end)

test("library mods: all of them share one section, by the names that import them", function()
  local more = { ["b-mod"] = { data_type = "macroprocessor-library", localised_name = "B", localised_description = "About b",
    data = { prefix = "a_b", programs = { one = { source = "V = 7\nwait(1000)\n" }, zero = { source = "V = 0\n" } } } } }
  local w, p, player = editor("", std(STD, more))
  eq(#w.element(player, "mp_lib_side").children, 9)
  local shown = {}
  for i, row in ipairs(w.element(player, "mp_lib_pack_list").children) do shown[i] = row.children[1].caption end
  eq(table.concat(shown, " "), "a_b.one a_b.zero std.one std.two")
  -- two with the same name are not mixed up
  local function on(prefix) return w.library_row(player, "one", prefix).children[1].toggled end
  w.pick(player, "one", "a_b")
  eq(w.element(player, "mp_code").text, "V = 7\nwait(1000)\n")
  eq(p.lib_pack, "a_b")
  eq(on("a_b"), true)
  eq(on("std"), false)
  w.press(player, "run")
  w.tick(61)
  eq(w.library_row(player, "one", "a_b").children[2].caption .. w.library_row(player, "one", "std").children[2].caption, "10")
  -- Shift copies only the programs of the same mod
  w.press(player, "lib_copy_pack", nil, true)
  eq(w.note(player), "copy-done")
  eq(own(w, "one"), "V = 7\nwait(1000)\n")
  eq(own(w, "zero"), "V = 0\n")
  eq(own(w, "two"), nil)
end)

test("library mods: closing with changes to one of its programs asks for a name", function()
  local w, _, player = editor("", std(STD))
  w.pick(player, "one", "std")
  w.escape(player)
  eq(w.asks(player), nil, "nothing was changed")
  -- (only one that is changed already can be edited)
  local w2, p2, two, e2 = editor("", std(STD))
  w2.pick(two, "one", "std")
  w2.escape(two)
  p2.draft = "V = 0\n"
  w2.open(two, e2)
  w2.type(two, "V = 1\n")
  w2.escape(two)
  eq(w2.asks(two), "ask-save-as")
end)

test("library mods: their programs have nothing to undo", function()
  local w, p, player = editor("", std(STD))
  for _, name in ipairs({ "one", "two", "one" }) do
    w.pick(player, name, "std")
    eq(w.press(player, "undo"), false)
    eq(w.press(player, "redo"), false)
  end
  eq(w.element(player, "mp_code").text, STD.one.source)
  eq(p.lib_pack .. "." .. p.lib_name, "std.one")
end)

test("editor: another program with the same code keeps the breakpoints", function()
  local w, p, player = editor("a = 1\nb = 2\n")
  w.library.save(w.library.private(1), "same", "a = 1\nb = 2\n", "P1", 0)
  w.library.save(w.library.private(1), "other", "c = 1\nd = 2\n", "P1", 0)
  w.require("script.gui").refresh_library(player)
  w.press(player, "breakpoint", 2)
  w.pick(player, "same")
  eq(points_of(p), "2")
  w.pick(player, "other")
  eq(points_of(p), "")
  w.press(player, "breakpoint", 1)
  w.pick(player, "same")
  eq(points_of(p), "2")
  -- the copy of a program of a library mod
  w, p, player = editor("", std(STD))
  w.pick(player, "one", "std")
  w.press(player, "breakpoint", 1)
  w.press(player, "lib_copy_pack")
  eq(p.lib_private, true)
  eq(points_of(p), "1")
end)

test("library mods: a processor keeps its copy when the mod is updated or removed", function()
  local USE = "from std import one\nwhile True:\n    output.N = one.f()\n    wait()\n"
  local w, p, player, e = editor(USE, std(STD))
  w.pick(player, "one", "std")
  w.tick(3)
  local save, unit = w.save(), e.unit_number
  local NEW = { one = { source = "def f():\n    return 2\n" } }
  for i, opts in ipairs({ std(NEW), {} }) do
    local l = World.load(save, opts)
    l.configuration_changed()
    local q, f = l.storage.processors[unit], l.entities[unit]
    l.tick(3)
    eq(l.out(f), "red: signal-N=1 green: signal-N=1")
    has_not(l.log(q), "reloaded")
    local one = l.players[1]
    l.open(one, f)
    eq(q.lib_name, i == 1 and "one" or nil, "the link goes with the mod")
    -- a program called std that the player makes later isn't what this one imports
    l.library.save(l.library.private(1), "std", "one = 7\n", "P1", 0)
    l.type(one, USE)
    l.press(one, "reset")
    l.tick(3)
    eq(q.compile_error, nil)
    eq(l.out(f), "red: signal-N=1 green: signal-N=1", "Reset keeps the copy")
    l.library.delete(l.library.private(1), "std")
    -- edited code takes the new version, or keeps the copy when there is none
    l.type(one, USE .. "# edited\n")
    l.press(one, "run")
    l.tick(3)
    eq(q.compile_error, nil)
    eq(l.out(f), i == 1 and "red: signal-N=2 green: signal-N=2" or "red: signal-N=1 green: signal-N=1")
  end
end)

test("library mods: a blueprint carries the copy, but no link", function()
  local w, _, player, e = editor("import std.one\nwait(1000)\n", std(STD))
  w.pick(player, "two", "std")
  w.press(player, "run")
  local tags = {}
  w.raise("on_player_setup_blueprint", { player_index = 1, mapping = { get = function() return { e } end },
    stack = { set_blueprint_entity_tag = function(_, k, v) tags[k] = v end } })
  eq(tags.macroprocessor_library, nil)
  eq(tags.macroprocessor_imports["std.one"], STD.one.source)
  local l = World.new() -- a game without the mod
  local q = l.build({ player = 1, tags = tags })
  eq(q.compile_error, nil)
  -- the copy button of My blueprints doesn't make a program called std.one
  local there, _, one = editor("", std(STD))
  there.library.save(there.library.private(1), "x", "import std.one\n", "P1", 0)
  there.press(one, "book_save")
  local new, _, two, e2 = editor("")
  two.blueprints = { World.record(one.cursor_stack) }
  new.open(two, e2)
  pick_book(new, two, "x")
  eq(own(new, "x"), "import std.one\n")
  eq(own(new, "std.one"), nil)
end)

test("library mods: help() shows the comments at the top of the programs", function()
  local w, p, player = editor("", std(STD))
  local function help(line)
    w.enter(player, "mp_console_input", "cls()")
    w.enter(player, "mp_console_input", line)
    return w.log(p)
  end
  has(help("help(std)"), "std.one: First line")
  has(help("help(std)"), "std.two")
  has(help("help(std.one)"), "First line\nMore")
  has_not(help("help(std.one)"), "def f")
  has(help("help(std.two)"), "has no help")
  has(help("help(std.nope)"), "no program called 'nope'")
  has(help("help(wait)"), "wait(")
end)

-- Alerts for failed programs ----------------------------------------------------------------------------------

test("alerts: a program that fails tells its force, once", function()
  local w, p, player = editor("x = input.A\nassert x > 0, f'[A] is {x}'\nx = 1 // x\n")
  local mate, off, enemy = w.player(2), w.player(3), w.player(4, { force = 2 })
  off.mod_settings["macroprocessor-alerts"] = { value = false }
  w.tick(5)
  eq(p.vm.paused, true)
  eq(#player.alerts .. #mate.alerts .. #off.alerts .. #enemy.alerts, "1100")
  eq(table.concat(player.alerts[1], "|"), "macroprocessor.alert-assert")
  eq(w.log(p):match("Assertion failure: [^\n]*\n.*"):gsub("%s+$", ""), "Assertion failure: [A] is 0\npaused on line 2")
  local gui = w.require("script.gui")
  local text, detail = gui.status_text(p)
  eq(text .. " " .. detail, "[color=yellow]Paused[/color] Assertion failure: [A] is 0 (line 2)")
  -- Run goes on, into the error on the next line: a second alert, now with the program's name
  p.lib_name = "main [1]"
  w.press(player, "run")
  w.tick(5)
  eq(p.vm.status, "error")
  eq(#player.alerts, 2)
  eq(player.alerts[2][1] .. player.alerts[2][2], "macroprocessor.alert-failed-namedmain (1)")
  assert(player.alerts[2][3]:find("^line 3: "), player.alerts[2][3])
  -- a pause, a breakpoint and a failed assert in the console give none
  w.type(player, "breakpoint()\nwait(100)\n")
  w.press(player, "run")
  w.tick(3)
  eq(p.vm.paused, true)
  w.enter(player, "mp_console_input", "assert 0, 'typed'")
  assert(w.log(p):find("Assertion failure: typed", 1, true))
  w.tick(3)
  eq(#player.alerts, 2)
  w.type(player, "assert 0\n")
  w.press(player, "run")
  w.tick(3)
  eq(#player.alerts, 3)
end)

test("alerts: a sound plays with them, once when many programs fail together", function()
  local w, _, player = editor("wait(3)\nassert 0\n")
  local silent, off, enemy = w.player(2), w.player(3), w.player(4, { force = 2 })
  silent.mod_settings["macroprocessor-alert-sound"] = { value = false }
  off.mod_settings["macroprocessor-alerts"] = { value = false }
  w.build({ player = 1, source = "wait(3)\nassert 0\n" })
  w.build({ player = 1, source = "wait(10)\nassert 0\n" })
  w.tick(1)
  eq(#player.sounds, 0)
  w.tick(30)
  eq(#player.alerts, 3)
  eq(table.concat(player.sounds, " "), "utility/alert_expansion_base_built")
  eq(#silent.alerts .. #silent.sounds, "30", "only the sound is off")
  eq(#off.alerts .. #off.sounds, "00", "no alert, no sound")
  eq(#enemy.sounds, 0)
  -- a second later the next failure is heard again, also after loading a save
  w.press(player, "reset")
  w = World.load(w.save())
  w.tick(20)
  eq(#w.players[1].alerts .. #w.players[1].sounds, "10", "too soon")
  w.tick(60)
  w.build({ player = 1, source = "assert 0\n" })
  w.tick(3)
  eq(#w.players[1].alerts .. #w.players[1].sounds, "21")
end)

test("alerts: only its owner sees the name of a player's own program", function()
  local w, p, player, e = editor("")
  local mate = w.player(2)
  local lib = w.library
  local function fail_with(name, shared)
    lib.save(shared and lib.shared(1) or lib.private(1), name, "x = 1 // 0\n", "P1", 0)
    w.open(player, nil)
    w.open(player, e)
    w.pick(player, name, shared)
    w.press(player, "run")
    w.tick(2)
    eq(p.vm.status, "error")
    return table.concat(player.alerts[#player.alerts], "|") .. " / " .. table.concat(mate.alerts[#mate.alerts], "|")
  end
  eq(fail_with("secret"), "macroprocessor.alert-failed-named|secret|line 1: division by zero"
    .. " / macroprocessor.alert-failed|line 1: division by zero")
  eq(fail_with("ours", true), "macroprocessor.alert-failed-named|ours|line 1: division by zero"
    .. " / macroprocessor.alert-failed-named|ours|line 1: division by zero")
end)

test("alerts: a failed assert in a module: the alert says that one failed, the status says where", function()
  local w, p, player, e = editor("")
  local mate, mine = w.player(2), w.library.private(1)
  w.library.save(mine, "alarms", "def f(level):\n    x = level\n    assert level > 0, 'tank is empty'\n", "P1", 0)
  w.library.save(mine, "main", "import alarms\nalarms.f(0)\n", "P1", 0)
  w.open(player, nil)
  w.open(player, e)
  w.pick(player, "main")
  w.press(player, "run")
  w.tick(3)
  eq(table.concat(player.alerts[1], "|") .. " / " .. table.concat(mate.alerts[1], "|"),
    "macroprocessor.alert-assert-named|main / macroprocessor.alert-assert")
  local gui = w.require("script.gui")
  local _, detail = gui.status_text(p)
  eq(detail, "Assertion failure: tank is empty (line 3 of alarms)")
  w.press(player, "run")
  w.tick(2)
  eq(p.vm.status, "halted")
  w.press(player, "pause")
  _, detail = gui.status_text(p)
  eq(detail, nil)
end)

test("alerts: a program that was only loaded isn't named", function()
  local w, p, player, e = editor("wait(5)\nx = 1 // 0\n")
  w.library.save(w.library.shared(1), "other", "y = 1\n", "P1", 0)
  w.tick(1)
  w.open(player, nil)
  w.open(player, e)
  w.pick(player, "other", true)
  eq(p.lib_name, "other")
  w.tick(10)
  eq(p.vm.status, "error")
  eq(#player.alerts, 1)
  eq(player.alerts[1][1], "macroprocessor.alert-failed")
end)

test("alerts: a long message isn't cut inside a character", function()
  local w, _, player = editor("x = {}['[AB]' + '\195\169' * 220]\n")
  w.tick(2)
  eq(player.alerts[1][2], "line 1: KeyError: '(AB)" .. ("\195\169"):rep(88) .. "...")
end)

test("alerts: a program that had failed before the save is quiet after loading", function()
  for _, src in ipairs({ "x = 1 // 0\n", "assert 0\nwait(1000)\n" }) do
    local w, p, player, e = editor(src)
    w.tick(3)
    eq(#player.alerts, 1)
    local w2 = World.load(w.save())
    w2.tick(20)
    local q = w2.storage.processors[e.unit_number]
    eq(q.vm.status .. tostring(q.vm.paused) .. tostring(q.vm.assertion), p.vm.status .. tostring(p.vm.paused) .. tostring(p.vm.assertion))
    eq(#w2.players[1].alerts, 0)
  end
end)

test("alerts: a failure on a Step and an error of the mod itself give one too", function()
  local w, p, player = editor("x = 1\ny = 1 // 0\nz = 1\n")
  p.breakpoints = { [2] = true }
  w.tick(2)
  eq(p.vm.paused, true)
  eq(#player.alerts, 0)
  w.press(player, "step")
  eq(p.vm.status, "error")
  eq(#player.alerts, 1)
  w.type(player, "wait(3)\n")
  w.press(player, "run")
  local vm = w.require("script.vm")
  local run = vm.run
  vm.run = function() error("boom") end
  w.tick(5)
  vm.run = run
  eq(p.vm.status, "error")
  eq(#player.alerts, 2)
  assert(player.alerts[2][2]:find("^internal: .*boom"), player.alerts[2][2])
end)

-- A failed assert in the game -------------------------------------------------------------------------------

test("assert: the editor marks its line, and Step and breakpoints take the next one", function()
  local w, p, player = editor("x = 1\nassert x > 5, 'low'\ny = 2\nz = 3\n")
  local gui = w.require("script.gui")
  local function at() return gui.current_line(p, p.source) end
  w.tick(2)
  eq(at(), 2)
  w.press(player, "step")
  w.tick(1)
  eq(at(), 3, "Step doesn't skip a line")
  eq(p.vm.assertion, nil)
  w.press(player, "reset")
  p.breakpoints = { [3] = true }
  w.tick(2)
  eq(at(), 2)
  w.press(player, "run")
  w.tick(1)
  eq(at(), 3, "nor does Run a breakpoint")
  w.press(player, "run")
  w.tick(1)
  eq(p.vm.status, "halted")
  -- at the end of a block too, where the next line to run is another one
  w.type(player, "for i in range(2):\n    x = i\n    assert i > 5\nif x:\n    assert False\nz = 1\n")
  w.press(player, "run")
  local seen = {}
  for i = 1, 3 do
    w.tick(2)
    seen[i] = at()
    w.press(player, "run")
  end
  w.tick(1)
  eq(table.concat(seen, " ") .. p.vm.status, "3 3 5halted")
end)

test("assert: in a handler, with circuit signals and in a copy", function()
  local w = World.new()
  local ctl = w.constant({})
  local p, e = w.build({ player = 1, source = "def f(s, v):\n    assert v < 5, f'{v}'\n    output.A = v\non_signal('B', f)\n",
    before = function(e) w.wire(ctl, "red", e, "input_red") end })
  local player = w.players[1]
  w.tick(3)
  eq(p.vm.paused, nil)
  w.set(ctl, { { "virtual", "signal-B", 7 } })
  w.tick(3)
  eq(p.vm.assertion, "Assertion failure: 7")
  eq(#player.alerts, 1)
  local copy = w.build({ event = "on_entity_cloned", from = e })
  w.tick(3)
  eq(copy.vm and copy.vm.assertion, nil, "a copy doesn't take the failure over")
  w.set(ctl, { { "virtual", "signal-B", 7 }, { "virtual", "macroprocessor-run", 1 } })
  w.tick(3)
  eq(tostring(p.vm.paused) .. tostring(p.vm.assertion), "nilnil", "the run signal continues it")
  assert(w.out(e):find("signal-A", 1, true), "after the assert: " .. w.out(e))
  w.set(ctl, {})
  w.tick(3)
  w.set(ctl, { { "virtual", "signal-B", 8 } })
  w.tick(3)
  eq(p.vm.assertion, "Assertion failure: 8")
  w.set(ctl, { { "virtual", "signal-B", 8 }, { "virtual", "macroprocessor-reset", 1 } })
  w.tick(3)
  eq(tostring(p.vm.paused) .. tostring(p.vm.assertion), "nilnil", "reset starts again")
  eq(p.vm.status, "waiting")
end)

-- display() ---------------------------------------------------------------------------------------------------

test("display: shows a text above the processor in Alt-mode, and each call replaces it", function()
  local w = World.new()
  local p, e = w.build({ player = 1, source = "for p in range(3):\n    display(f'Accumulator: {p}%')\n    wait()\n"
    .. "display('a', 1, 2.5, None)\nwait()\ndisplay('a', 'b', sep='')\nwait()\ndisplay('top\\n\\nbottom')\nwait()\n"
    .. "display('one')\nwait()\ndisplay()\nwait()\ndisplay('')\nwait()\ndisplay('end')\n" })
  eq(w.display(e), nil)
  for _, want in ipairs({ "Accumulator: 0%", "Accumulator: 1%", "Accumulator: 2%", "a 1 2.5 None", "ab", "top |  | bottom",
      "one", "nothing", "nothing", "end" }) do
    w.tick(1)
    eq(w.display(e) or "nothing", want, tostring(p.vm.error))
  end
  w.tick(5)
  eq(p.vm.status, "halted")
  eq(w.display(e), "end", "it stays when the program has ended")
  eq(w.draws, 2, "a changed text is written to the same object")
  local other = w.build({ player = 1, source = "display('other')\n" })
  w.tick(1)
  eq(w.display(e) .. w.display(other.entity), "endother")
end)

test("display: Stop, new code and an error in the code take it away, a pause and a failure don't", function()
  local SHOW = "display('on')\nwait(1000)\n"
  local w, p, player, e = editor(SHOW)
  w.tick(1)
  eq(w.display(e), "on")
  w.press(player, "pause")
  w.tick(1)
  eq(w.display(e), "on")
  w.press(player, "stop")
  w.tick(1)
  eq(w.display(e), nil)
  w.press(player, "run")
  w.tick(1)
  eq(w.display(e), "on")
  w.type(player, "wait(1000)\n")
  w.press(player, "run")
  w.tick(1)
  eq(w.display(e), nil)
  w.type(player, "display('last')\nx = 1 // 0\n")
  w.press(player, "run")
  w.tick(1)
  eq(p.vm.status, "error")
  eq(w.display(e), "last")
  w.type(player, "x = \n")
  w.press(player, "run")
  w.tick(1)
  eq(w.display(e), nil)
  -- typed in the console, it acts on the running program
  w.type(player, SHOW)
  w.press(player, "run")
  w.tick(1)
  w.enter(player, "mp_console_input", "display('console')")
  w.tick(1)
  eq(w.display(e), "console")
end)

test("display: from the console, without a program or with one that never calls it", function()
  for _, src in ipairs({ "", "x = (\n", "x = 1\n", "wait(1000)\n", "x = 1 // 0\n" }) do
    local w, _, player, e = editor(src)
    w.tick(2)
    w.enter(player, "mp_console_input", "display('hello', tag=True)")
    w.tick(3)
    eq(w.display(e), "hello", src)
    eq(w.map_text(e, player), "hello", src)
    w.enter(player, "mp_console_input", "1 + 1")
    w.tick(1)
    eq(w.display(e), "hello", "another line leaves it")
    local l = World.load(w.save())
    l.tick(1)
    eq(l.display(l.entities[e.unit_number]), "hello", "it is saved")
    w.enter(player, "mp_console_input", "display()")
    w.tick(1)
    eq(w.display(e), nil, src)
    w.enter(player, "mp_console_input", "display('again')")
    w.type(player, "wait(999)\n")
    assert(w.press(player, "run") ~= false, "Run isn't grey")
    w.tick(1)
    eq(w.display(e), nil, "running code takes it away")
  end
end)

test("display: on the map it is a map tag of the force", function()
  local w = World.new()
  local p, e = w.build({ player = 1, source = "display('a\\nb', tag=True)\nwait(5)\ndisplay('c', tag=True)\nwait(5)\n"
    .. "display()\nwait(5)\ndisplay('d', tag=True)\n" })
  local one, two, enemy = w.players[1], w.player(2), w.player(3, { force = 2 })
  w.tick(1)
  eq(w.map_text(e, one), "a | b", "the game can't break lines there")
  eq(w.map_text(e, two), "a | b")
  eq(w.map_text(e, enemy), nil)
  w.tick(5)
  eq(w.map_text(e, one), "c")
  eq(w.tag_writes, 1, "the same tag")
  w.tick(5)
  eq(w.map_text(e, one), nil)
  eq(next(w.map_tags), nil)
  w.tick(5)
  eq(w.map_text(e, one), "d")
  -- a player can delete it
  p.display_tag.destroy()
  w.tick(120)
  eq(w.map_text(e, one), nil, "it stays away until there is a new text")
  w.raise("on_player_display_scale_changed", { player_index = 1, old_scale = 1 })
  w.raise("on_player_created", { player_index = 2 })
  w.tick(1)
  eq(w.map_text(e, one), nil, "also when the players change")
  w.open(one, e)
  w.enter(one, "mp_console_input", "display('new', tag=True)")
  w.tick(1)
  eq(w.map_text(e, one), "new")
  -- it goes with the processor
  w.raise("on_player_mined_entity", { entity = e, player_index = 1 })
  e.destroy()
  local reg = next(w.storage.by_registration)
  w.raise("on_object_destroyed", { registration_number = reg })
  eq(next(w.map_tags), nil)
end)

test("display: world= and tag= choose where it shows", function()
  local function shown(args)
    local w = World.new()
    local p, e = w.build({ player = 1, source = "display(" .. args .. ")\n" })
    w.tick(1)
    eq(p.vm.error, nil, args)
    return (w.display(e) or "-") .. "/" .. (w.map_text(e, w.players[1]) or "-")
  end
  eq(shown("'a'"), "a/-", "above the processor only")
  eq(shown("'a', tag=True"), "a/a")
  eq(shown("'a', tag=True, world=False"), "-/a")
  eq(shown("'a', world=False"), "-/-")
  eq(shown("'a', world=1, tag=0"), "a/-", "like Python: 0 is False")
  eq(shown("tag=True"), "-/-")
  -- each call replaces both, and only the one that changed is written
  local w = World.new()
  local _, e = w.build({ player = 1, source = "display('a', tag=True)\nwait()\ndisplay('b', world=False, tag=True)\nwait()\n"
    .. "display('c')\nwait()\ndisplay('d', tag=True)\nwait()\ndisplay()\n" })
  for _, want in ipairs({ "a/a", "-/b", "c/-", "d/d", "-/-" }) do
    w.tick(1)
    eq((w.display(e) or "-") .. "/" .. (w.map_text(e, w.players[1]) or "-"), want)
  end
end)

test("display: the map tag waits until the map is charted", function()
  local w = World.new()
  w.uncharted = true
  local _, e = w.build({ player = 1, source = "display('[coal]\\nb', tag=True)\nwait(1000)\n" })
  w.tick(70)
  eq(w.map_text(e, w.players[1]), nil)
  eq(w.display(e), "[img=item/coal] | b")
  w.uncharted = nil
  w.tick(60)
  eq(w.map_text(e, w.players[1]), "[img=item/coal] | b")
end)

test("display: as big as the floating texts, which grow with each player's interface scale", function()
  local w = World.new()
  local one, two = w.player(1, { display_scale = 1.75 }), w.player(2, { display_scale = 1.75 })
  local _, e = w.build({ player = 1, source = "display('a')\nwait(5)\ndisplay('b')\nwait(1000)\n" })
  w.tick(1)
  eq(w.display(e, one) .. w.display(e, two), "aa") -- (w.display checks the scale)
  eq(w.draws, 1, "the same scale: the same object")
  two.display_scale = 1
  w.raise("on_player_display_scale_changed", { player_index = 2, old_scale = 1.75 })
  eq(w.display(e, one) .. w.display(e, two), "aa")
  local draws = w.draws
  w.tick(5)
  eq(w.display(e, one) .. w.display(e, two), "bb")
  eq(w.draws, draws, "a changed text is written to the same objects")
  local three = w.player(3, { display_scale = 2 })
  w.raise("on_player_created", { player_index = 3 })
  eq(w.display(e, three), "b")
end)

test("display: names in brackets are icons", function()
  local function shown(text)
    local w = World.new()
    local p, e = w.build({ player = 1, source = "display(" .. text .. ", tag=True)\n" })
    w.tick(1)
    eq(w.map_text(e, w.players[1]), w.display(e))
    return w.display(e), p.vm.error
  end
  eq(shown("f'[iron-plate]: {5 * 2}'"), "[img=item/iron-plate]: 10")
  eq(shown("'[water] [signal-red][recipe:iron-gear-wheel]'"), "[img=fluid/water] [img=virtual-signal/signal-red][img=recipe/iron-gear-wheel]")
  eq(shown("'[iron-plate@uncommon]'"), "[img=item/iron-plate]", "an icon has no quality")
  eq(shown("'[item=iron-plate] [color=red]x[/color]'"), "[item=iron-plate] [color=red]x[/color]", "the game's own tags")
  eq(shown("'[virtual-signal=signal-red] Low'"), "[virtual-signal=signal-red] Low") -- (w.display checks that it is drawn as one)
  eq(shown("'[no-such-thing] [] [[coal]] [a b]'"), "[no-such-thing] [] [[img=item/coal]] [a b]")
  eq(shown("[5]"), "[5]", "a list, not the signal of the digit 5")
  eq(shown("f\"[iron-plate]: {input['iron-plate']}\""), "[img=item/iron-plate]: 0", "the example in the docs")
  -- the same objects show texts with and without icons
  local w = World.new()
  w.no_sprite = { ["item/coal"] = true }
  local bare = select(2, w.build({ player = 1, source = "display('[coal]')\n" }))
  w.tick(1)
  eq(w.display(bare), "[coal]", "no icon in the game: as typed")
  w = World.new()
  local _, e = w.build({ player = 1, source = "display('a')\nwait()\ndisplay('[coal]')\nwait()\ndisplay('b')\n" })
  for _, want in ipairs({ "a", "[img=item/coal]", "b" }) do w.tick(1) eq(w.display(e), want) end
  eq(w.draws, 1)
end)

test("display: a merge of forces gives the processors that moved a new tag", function()
  local w = World.new()
  local SHOW = "display('a', tag=True)\nwait(1000)\n"
  local _, e = w.build({ player = 1, source = SHOW })
  local _, f = w.build({ player = 2, force = 2, source = SHOW })
  w.tick(1)
  eq(w.map_text(f, w.players[1]), nil)
  local kept = w.storage.processors[e.unit_number].display_tag
  w.raise("on_forces_merging", { source = f.force, destination = e.force })
  w.state(f).force = 1
  w.raise("on_forces_merged", { source_index = 2, source_name = "enemy", destination = e.force })
  eq(w.map_text(e, w.players[1]) .. w.map_text(f, w.players[1]), "aa")
  eq(w.storage.processors[e.unit_number].display_tag, kept, "the other one keeps its tag")
  local n = 0
  for _ in pairs(w.map_tags) do n = n + 1 end
  eq(n, 2, "none is left behind")
end)

test("display: a removed player's text goes, and the players are looked up once per tick", function()
  local w = World.new()
  local one = w.player(1)
  w.player(2, { display_scale = 2 })
  for _ = 1, 3 do w.build({ player = 1, source = "display('a')\nwait(5)\ndisplay('b')\nwait(1000)\n" }) end
  w.tick(1)
  local function drawn()
    local n = 0
    for _ in pairs(w.drawn) do n = n + 1 end
    return n
  end
  eq(drawn(), 6)
  w.players[2] = nil
  w.raise("on_player_removed", { player_index = 2 })
  eq(drawn(), 3)
  local reads, mt = 0, getmetatable(one)
  local before = mt.__index
  one.display_scale = nil
  mt.__index = function(t, k)
    if k == "display_scale" then reads = reads + 1 return 1 end
    return before(t, k)
  end
  w.tick(5)
  eq(reads, 1)
end)

test("display: Stop and new code take away a text from the console without a program", function()
  for _, src in ipairs({ "", "x = (\n" }) do
    local w, _, player, e = editor(src)
    local function show()
      w.enter(player, "mp_console_input", "display('hello', tag=True)")
      w.tick(1)
      eq(w.display(e), "hello")
    end
    show()
    w.remotes.macroprocessor.stop(e.unit_number)
    w.tick(1)
    eq(w.display(e), nil, "Stop")
    eq(w.map_text(e, player), nil, "Stop")
    show()
    w.type(player, "y = (\n") -- (it doesn't compile either)
    w.press(player, "run")
    w.tick(1)
    eq(w.display(e), nil, "new code")
    eq(w.map_text(e, player), nil, "new code")
    -- an upgrade keeps it
    show()
    w.raise("on_robot_mined_entity", { entity = e })
    local at = e.position
    e.destroy()
    local _, f = w.build({ event = "on_robot_built_entity", position = at })
    w.tick(1)
    eq(w.display(f), "hello", "upgrade")
    eq(w.map_text(f, player), "hello", "upgrade")
  end
end)

test("display: it can be used before the program gives the name another meaning", function()
  local w = World.new()
  local p, e = w.build({ player = 1, source = "display('x')\nif input.A:\n    display = 3\nwait(5)\n" })
  w.tick(1)
  eq(p.vm.error, nil)
  eq(w.display(e), "x")
end)

test("display: a save and an upgrade keep it", function()
  local w = World.new()
  local _, e = w.build({ player = 1, source = "display('a\\nb', tag=True)\nwait(5)\ndisplay('c', tag=True)\nwait(1000)\n" })
  w.tick(2)
  local l = World.load(w.save())
  l.configuration_changed()
  local f = l.entities[e.unit_number]
  eq(l.display(f), "a | b")
  l.tick(5)
  eq(l.display(f), "c")
  eq(l.draws, nil, "the text of the save is used again")
  eq(l.map_text(f, l.players[1]), "c", "and its map tag")
  l.raise("on_robot_mined_entity", { entity = f })
  local at = f.position
  f.destroy()
  local _, g = l.build({ event = "on_robot_built_entity", position = at })
  l.tick(1)
  eq(l.display(g), "c")
  l.raise("on_object_destroyed", { registration_number = next(l.storage.by_registration) })
end)

test("display: limits, arguments and handlers", function()
  local function shown(src)
    local w, p, e, red = with_inputs(src, {}, {})
    w.tick(2)
    w.set(red, { { "virtual", "signal-A", 7 } })
    w.tick(3)
    return w.display(e), p.vm.error
  end
  eq(shown("display('x' * 200)\n"), ("x"):rep(200))
  eq(shown("display('x' * 201)\n"), ("x"):rep(200) .. "...")
  eq(shown("display('x' + '\195\169' * 150)\n"), "x" .. ("\195\169"):rep(99) .. "...", "no half characters")
  eq(shown("display('1\\n2\\n3\\n4\\n5\\n6\\n7')\n"), "1 | 2 | 3 | 4 | 5 | 6 | 7")
  eq(shown("display('a\\n\\n')\n"), "a")
  eq(shown("display('\\n')\n"), nil)
  eq(shown("display('[item=iron-plate]')\n"), "[item=iron-plate]")
  eq(shown("on_gt('A', 5, display)\n"), "signal-A 7")
  local _, e = shown("display('a', end='')\n")
  has(e, "display() got an unexpected keyword argument 'end'")
  _, e = shown("display('a', sep=1)\n")
  has(e, "display() sep must be a string")
end)

-- Other mods ----------------------------------------------------------------------------------------------

test("game: the remote interface does what its functions say", function()
  local w = World.new()
  local p, e = w.build({ player = 1 })
  local api = w.remotes.macroprocessor
  local unit = e.unit_number
  eq(api.set_source(unit, LOOP, 1), nil)
  w.tick(3)
  local s = api.get_state(unit)
  eq(s.source, LOOP)
  eq(s.status, "waiting")
  eq(s.paused, false)
  eq(s.error, nil)
  eq(s.outputs.red["virtual:signal-N@normal"], 3)
  eq(s.log[1], "[0] started")
  eq(api.pause(unit), true)
  eq(api.pause(unit), false)
  eq(api.get_state(unit).paused, true)
  eq(api.resume(unit), true)
  w.tick(1)
  eq(var(p, "n"), 4)
  api.console(unit, "1 + 1")
  has(w.log(p), ">>> 1 + 1\n2")
  api.stop(unit)
  eq(api.get_state(unit).status, "halted")
  has(api.set_source(unit, "x = \n"), "1:")
  has(api.get_state(unit).compile_error, "1:")
end)

-- The in-game test board (tests/ingame) ----------------------------------------------------------------------

test("in-game board: every program passes on the stand-in game", function()
  -- what each test has on its wires: EXTRAS in tests/ingame/make_board.py
  local function plates()
    local list = { { "virtual", "signal-A", 10 } }
    for i, q in ipairs({ "normal", "uncommon", "rare", "epic", "legendary" }) do
      list[#list + 1] = { "item", "iron-plate", i, q }
    end
    return list
  end
  local extras = {
    ["04_wires"] = { red = { { "virtual", "signal-A", 5 }, { "virtual", "signal-0", 3 }, { "item", "iron-plate", 10 },
      { "item", "stone-furnace", 2 }, { "fluid", "water", 20 } },
      green = { { "virtual", "signal-A", 7 }, { "virtual", "signal-B", 1 }, { "virtual", "signal-red", 4 } } },
    ["05_outputs"] = { feedback = true }, ["06_waits"] = { feedback = true }, ["07_handlers"] = { feedback = true },
    ["08_refs"] = { feedback = true }, ["09_imports"] = { imports = { "testlib", "counter" } },
    ["10_steps"] = { feedback = true }, ["11_control"] = { partner = "11_control_target" },
    ["13_quality"] = { quality = true, feedback = true, red = plates() },
    ["14_limits"] = { feedback = true },
    ["16_library_mods"] = { imports = { "boardlib.first", "boardlib.second" } },
    ["18_import_names"] = { imports = { "entity" } }, ["19_busy_wire"] = { feedback = true },
  }
  local read = World.read_file
  local listed = read("tests/ingame/make_board.py"):match("\nEXTRAS = {\n(.-)\n}\n")
  for name in listed:gmatch('\n?    "(%d%d_%w+)": {') do
    assert(extras[name], "make_board.py has wires for " .. name .. " that aren't here")
  end
  local w = World.new()
  local procs, previous, n = {}, nil, 0
  for _, path in ipairs(T.py_files("tests/ingame")) do
    local name = path:match("/(%d%d_[^/]+)%.py$")
    if name then
      local x = extras[name] or {}
      local tags = { macroprocessor_source = read(path) }
      for _, m in ipairs(x.imports or {}) do
        tags.macroprocessor_imports = tags.macroprocessor_imports or {}
        tags.macroprocessor_imports[m] = read("tests/ingame/lib/" .. m .. ".py")
      end
      local p, e = w.build({ tags = tags, player = 1 })
      eq(p.compile_error, nil, name)
      if x.feedback then w.wire(e, "output_green", e, "input_green") end
      if x.red then w.wire(w.constant(x.red), "red", e, "input_red") end
      if x.green then w.wire(w.constant(x.green), "green", e, "input_green") end
      if x.partner then
        local _, h = w.build({ source = read("tests/ingame/helpers/" .. x.partner .. ".py"), player = 1 })
        w.wire(e, "output_green", h, "input_green")
        w.wire(h, "output_green", e, "input_green")
      end
      if previous then w.wire(previous, "output_red", e, "output_red") end
      previous, n = e, n + 1
      procs[name] = p
    end
  end
  assert(n >= 13, "only " .. n .. " programs on the board")
  local sum, s = w.build({ source = read("tests/ingame/summary.py"):gsub("{tests}", tostring(n)), player = 1 })
  w.wire(previous, "output_red", s, "input_red")
  for _ = 1, 40 do
    w.tick(50)
    if sum.vm.status == "halted" or sum.vm.status == "error" then break end
  end
  for name, p in pairs(procs) do
    assert(("\n" .. w.log(p)):find("\nPASS"), name .. ":\n" .. tostring(p.vm.error) .. "\n" .. w.log(p))
  end
  has(w.log(sum), "All " .. n .. " tests passed")
  eq(w.out(s), "red: signal-green=1 green: signal-green=1")
  -- and still passes from a save, as the release steps ask
  local l = World.load(w.save())
  l.configuration_changed()
  l.tick(5)
  eq(l.out(l.entities[s.unit_number]), "red: signal-green=1 green: signal-green=1")
end)

-- Programs can have any name --------------------------------------------------------------------------------------

test("game: imports called entity and import_ids are carried like any other", function()
  local both = "import entity\nimport import_ids\nprint(entity.x, import_ids.x)\n"
  local texts = { entity = "x = 42\n", import_ids = "x = 1\n" }
  local tags = { macroprocessor_source = both, macroprocessor_imports = texts }
  local w = World.new()
  -- the builder has other programs with these names
  local player = w.player(1)
  for name in pairs(texts) do w.library.save(w.library.private(player.index), name, "x = 'mine'\n", "P1", 0) end
  local p, e = w.build({ player = 1, tags = tags })
  w.tick(20)
  eq(p.compile_error, nil)
  has(w.log(p), "42 1")
  -- a copy of it, and a blueprint pasted over another processor
  local copy = w.build({ event = "on_entity_cloned", from = e })
  w.tick(20)
  has(w.log(copy), "42 1")
  local other, oe = w.build({ player = 1, source = "a = 1\n" })
  w.raise("on_blueprint_settings_pasted", { entity = oe, player_index = 1, tags = tags })
  w.tick(20)
  has(w.log(other), "42 1")
  -- only text is taken from the tags of a blueprint
  for _, imports in ipairs({ { entity = "x = 1\n", import_ids = 5 }, { entity = {}, import_ids = { "x" } }, { entity = true }, "text" }) do
    local q = w.build({ player = 1, tags = { macroprocessor_source = "print('ok')\n", macroprocessor_imports = imports } })
    w.tick(20)
    has(w.log(q), "ok")
  end
end)

test("library mods: help() shows a library that has the name of a help topic", function()
  for _, prefix in ipairs({ "control", "events", "handlers" }) do
    local mods = std(STD)
    mods.mod_data["std-mod"].data.prefix = prefix
    mods.mod_data["std-mod"].data.programs = { one = STD.one }
    local w, p, player = editor("", mods)
    local text = console(w, player, p, "help(" .. prefix .. ")")
    has(text, prefix .. ".one: First line")
    assert(#text > 300, "the help topic is there too")
  end
end)

test("help: a function of the player's own program shows after a library mod's program of that name", function()
  local w, p, player = editor("", std(STD))
  w.library.save(w.library.private(1), "std", "# Mine.\n\n# My function.\ndef one(n):\n    pass\n", "P1", 0)
  local text = console(w, player, p, "help(std.one)")
  has(text, "First line")
  has(text, "In your own program std:")
  has(text, "My function.")
  assert(text:find("First line", 1, true) < text:find("My function.", 1, true))
  assert(not console(w, player, p, "help(std.two)"):find("own program", 1, true))
  -- without the mod there is only the player's own
  w, p, player = editor("")
  w.library.save(w.library.private(1), "std", "# My function.\ndef one(n):\n    pass\n", "P1", 0)
  text = console(w, player, p, "help(std.one)")
  has(text, "My function.")
  assert(not text:find("In your own program", 1, true))
end)

test("cost: after a load, the time is divided by the ticks that were really timed", function()
  -- a profiler that counts 1 for each processor's tick
  local function profiler()
    local p = { n = 0 }
    function p.reset() p.n = 1 end
    function p.stop() end
    function p.add(o) p.n = p.n + o.n end
    function p.divide(d) p.n = p.n / d end
    return p
  end
  local storage, printed = { open_guis = { 7 } }, {}
  local env = setmetatable({ storage = storage, helpers = { create_profiler = profiler }, game = { tick = 0,
    get_player = function() return { valid = true, admin = true, force = { index = 1 }, print = function(m) printed[#printed + 1] = m end } end } }, { __index = _G })
  local function load_cost() return assert(load(World.read_file("script/cost.lua"), "cost", "t", env))() end
  local cost = load_cost()
  local function tick(now)
    env.game.tick = now
    local watched, sampling = cost.watched(now)
    cost.start()
    cost.stop(7, 5, watched[7], sampling)
    if now % cost.WINDOW == 0 then cost.end_window(watched, now) end
    if sampling then cost.tick_stats(now, { [7] = { entity = { valid = true } } }, function() return "x" end) end
  end
  for now = 1, 150 do tick(now) end
  local _, time = cost.readout(7)
  eq(time[2].n, 1)
  cost.start_stats({ index = 1 }, 100, 150)
  for now = 151, 200 do tick(now) end
  cost = load_cost() -- save and load: storage stays, and the profilers are gone
  tick(201)
  _, time = cost.readout(7)
  eq(time[2].n, 1, "right after the load")
  for now = 202, 250 do tick(now) end
  _, time = cost.readout(7)
  eq(time[2].n, 1, "the window that the load was in")
  eq(printed[1][#printed[1]].n, 1, "all processors")
  eq(printed[2][#printed[2]].n, 1, "one processor")
end)

test("stats: players see the processors of their own force, and admins see all", function()
  local w = World.new()
  w.build({ player = 1, source = "ours = 1\nwhile True: wait()\n" })
  w.build({ player = 2, force = 2, source = "theirs = 1\nwhile True: wait()\n" })
  local function stats(player)
    local from = #player.printed
    w.commands["macroprocessor-stats"]({ player_index = player.index, parameter = "10" })
    w.tick(15)
    local out = {}
    for i = from + 1, #player.printed do
      local line = player.printed[i]
      if type(line) == "table" then
        local parts = {}
        for _, x in ipairs(line) do parts[#parts + 1] = type(x) == "table" and "" or tostring(x) end
        line = table.concat(parts)
      end
      out[#out + 1] = line
    end
    return table.concat(out, "\n")
  end
  local text = stats(w.players[1])
  has(text, " 1 processors of your force") has(text, "ours") has_not(text, "theirs")
  text = stats(w.players[2])
  has(text, " 1 processors of your force") has(text, "theirs") has_not(text, "ours")
  text = stats(w.player(3, { admin = true }))
  has(text, " 2 processors.") has(text, "ours") has(text, "theirs")
end)

test("library mods: read-only code, with the note, Undo, and the copy button", function()
  local w, p, player, e = editor("", std(STD))
  local function locked() return w.element(player, "mp_code").read_only or false end
  local function label() return w.element(player, "mp_read_only").visible end
  eq(locked(), false) eq(label(), false)
  w.type(player, "a = 1\n")
  w.pick(player, "one", "std")
  w.press(player, "ask_discard")
  eq(locked(), true)
  eq(label(), false, "the note that it was loaded goes first")
  w.tick(400)
  eq(label(), true)
  -- it stays locked while it runs, and after the editor was closed
  w.press(player, "run")
  w.tick(30)
  eq(p.compile_error, nil) eq(locked(), true)
  w.escape(player)
  w.open(player, e)
  eq(locked(), true) eq(label(), true)
  -- an empty program, and a program of the player's own, can be edited
  w.press(player, "lib_new")
  eq(locked(), false) eq(label(), false)
  w.type(player, "b = 2\n")
  w.press(player, "lib_save")
  w.enter(player, "mp_lib_name", "mine")
  w.pick(player, "two", "std")
  eq(locked(), true)
  -- there is nothing to undo, and the player's own program still has its steps
  eq(w.press(player, "undo"), false)
  w.pick(player, "mine")
  eq(locked(), false)
  eq(w.press(player, "undo"), true)
  w.press(player, "redo")
  w.pick(player, "two", "std")
  eq(locked(), true)
  -- a different program of the player with that name is only replaced by a second click
  w.library.save(w.library.private(1), "two", "V = 9\n", "P1", 0)
  w.press(player, "lib_copy_pack")
  eq(w.note(player), "copy-replace")
  eq(locked(), true) eq(own(w, "two"), "V = 9\n")
  w.press(player, "lib_copy_pack")
  eq(own(w, "two"), STD.two.source)
  eq(locked(), false) eq(p.lib_private, true)
  -- the same one is opened too
  w.pick(player, "two", "std")
  w.press(player, "lib_copy_pack")
  eq(w.note(player), "copy-same")
  eq(locked(), false)
  -- Shift copies all, and leaves the editor as it is
  w.pick(player, "two", "std")
  w.press(player, "lib_copy_pack", nil, true)
  eq(locked(), true) eq(p.lib_pack, "std")
  eq(own(w, "one"), STD.one.source)
end)

test("deploy: an own program named like one of a library mod or the Shared library changes no processor", function()
  for _, name in ipairs({ "std.one", "shared.m" }) do
    local w, _, player = editor("x = 1\n", std(STD))
    local lib = w.library
    lib.save(lib.shared(1), "m", "def f():\n    return 1\n", "P1", 0)
    local q, e = w.build({ player = 1, source = "import " .. name .. "\nprint(" .. name .. ".f())\nwait(9999)\n" })
    w.tick(30)
    eq(q.compile_error, nil)
    local vm, log = q.vm, w.log(q)
    w.type(player, "def f():\n    return 99\n")
    w.press(player, "lib_save")
    w.enter(player, "mp_lib_name", name)
    eq(own(w, name), "def f():\n    return 99\n", "it can still be saved")
    w.press(player, "lib_deploy")
    w.tick(30)
    eq(q.vm, vm, name)
    eq(w.log(q), log)
    -- also not on its next Run
    w.open(player, e)
    w.press(player, "reset")
    w.tick(30)
    assert(not w.log(q):find("99", 1, true), w.log(q))
  end
end)
