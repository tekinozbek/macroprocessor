-- This version against the released ones, whose code comes from git (the vX.Y.Z tags):
--   * a game saved by any released version carries on in this one as it does in the last release
--   * every program the last release compiles still compiles, to the same plain bytecode, and that does the
--     same in the same steps. Its errors, breakpoints and Step still use the same lines.
--   * what script/optimizer.lua makes of it does the same too, and never needs more steps.
-- A difference that is wanted goes in tests/approved.lua, and is in the changelog. Run by tests/run.lua.
local T = ...
local test, eq = T.test, T.eq
local World = T.World
local approved = assert(loadfile("tests/approved.lua"))()

-- git's version tags, oldest first, without the version being worked on
local function released()
  local p = io.popen("git tag --list")
  local tags = {}
  for tag in ((p and p:read("*a")) or ""):gmatch("[^\r\n]+") do
    local a, b, c = tag:match("^v(%d+)%.(%d+)%.(%d+)$")
    if a then tags[#tags + 1] = { tag = tag, n = a * 1000000 + b * 1000 + c } end
  end
  if p then p:close() end
  table.sort(tags, function(x, y) return x.n < y.n end)
  for i, t in ipairs(tags) do tags[i] = t.tag end
  return tags
end
local TAGS = released()
local LAST = TAGS[#TAGS]

-- Programs of the test board and the examples that use something newer than a release, by that release.
-- They aren't compared with it, so new things go in a file of their own.
local NEWER = { ["v1.3.3"] = { ["tests/ingame/15_assert_display.py"] = true, ["tests/ingame/16_library_mods.py"] = true,
  ["tests/ingame/17_timer.py"] = true },
  ["v1.4.0"] = { ["tests/ingame/16_library_mods.py"] = true, ["tests/ingame/17_timer.py"] = true,
  ["tests/ingame/18_import_names.py"] = true }, -- (it compiles there, but not from a blueprint)
  ["v1.4.1"] = { ["tests/ingame/19_busy_wire.py"] = true }, -- (it never ends there)
  ["v1.4.2"] = { ["tests/ingame/10_steps.py"] = true, -- (it checks how many ticks things take)
  ["tests/ingame/20_long_numbers.py"] = true } }

local function number(tag)
  local a, b, c = tag:match("(%d+)%.(%d+)%.(%d+)")
  return a * 1000000 + b * 1000 + c
end

test("releases: git has the released versions", function()
  assert(#TAGS >= 6, "found " .. #TAGS .. " version tags. The tests need git and the tags of all releases: "
    .. "run `git fetch --tags --unshallow` or `git fetch --tags`")
  eq(TAGS[1], "v1.0.0")
  local version = World.read_file("info.json"):match('"version": "([%d.]+)"')
  assert(number(LAST) <= number(version), "git has " .. LAST .. ", but info.json says " .. version)
end)

-- Every wanted difference has to be in the changelog.
test("releases: the approved differences are in the changelog", function()
  local log = World.read_file("changelog.txt"):gsub("%s+", " ")
  for tag, list in pairs(approved) do
    for _, a in ipairs(list) do
      assert(log:find(a.changelog, 1, true), "not in changelog.txt (approved for " .. tag .. "): " .. a.changelog)
    end
  end
end)

-- Saves ----------------------------------------------------------------------------------------------

-- What the circuits do: a function of the tick only.
local function red_at(t)
  local list = { { "virtual", "signal-A", t % 17 }, { "item", "iron-plate", t * 3 % 260 }, { "item", "iron-plate", t % 4, "rare" },
    { "item", "iron-plate", 50 - t % 50, "epic" } }
  if t % 40 > 20 then list[#list + 1] = { "fluid", "water", t } end
  return list
end
local function green_at(t)
  if t % 30 > 21 then return {} end
  return { { "virtual", "signal-B", 1 + math.floor(t / 10) % 4 }, { "item", "copper-plate", 1000 - t } }
end

local function text_of(w, proc)
  local V = w.require("script.values")
  local vm = proc.vm
  local out = {}
  V.deref = function() return 0 end -- (a reference shows as ref(...) either way)
  for i, name in ipairs(vm.var_names) do
    out[#out + 1] = name .. "=" .. (vm.vars[i] == nil and "-" or V.repr(vm.vars[i]))
  end
  V.deref = nil
  return table.concat(out, "\n")
end

-- What a player would see of a processor after a tick.
local function look(w, proc)
  local vm = proc.vm
  return vm.status .. (vm.paused and " paused " or " ") .. w.out(proc.entity) .. " lines " .. #vm.log
    .. " " .. tostring(vm.log[#vm.log])
end

local PROGRAMS = assert(loadfile("tests/programs.lua"))()
for _, path in ipairs(T.py_files("tests/ingame")) do -- the test board's programs are long and wait a lot
  if path:match("/%d%d_[^/]+$") then
    PROGRAMS[#PROGRAMS + 1] = { path, World.read_file(path), feedback = true, since = "any", imports = {
      testlib = World.read_file("tests/ingame/lib/testlib.py"), counter = World.read_file("tests/ingame/lib/counter.py"),
      -- (1.4.0 and older lose all imports of a blueprint that has this one)
      entity = path:find("18_import_names", 1, true) and World.read_file("tests/ingame/lib/entity.py") or nil,
      ["boardlib.first"] = World.read_file("tests/ingame/lib/boardlib.first.py"),
      ["boardlib.second"] = World.read_file("tests/ingame/lib/boardlib.second.py") } }
  end
end
for _, path in ipairs(T.py_files("examples")) do
  PROGRAMS[#PROGRAMS + 1] = { path, World.read_file(path), since = "any", imports = {} }
end

-- Is a difference from the last release approved (tests/approved.lua)?
local function is_approved(kind, ...)
  for _, x in ipairs(approved[LAST] or {}) do
    if x[kind] and x[kind](...) then return true end
  end
  return false
end

local AFTER = 25 -- ticks compared after each load
local seen_ops = {}
local last_release, why = World.release(LAST or "(no version tag)")
assert(last_release, why) -- (without it this version would be compared with itself)

-- The programs, in a game of release `tag`, saved after each of the ticks in save_at. After tick 4 one of
-- them is paused and one stopped.
local function saved_games(tag, save_at)
  local w = World.new({ read = assert(World.release(tag)), label = tag .. "/" })
  local red, green = w.constant({}), w.constant({})
  local held = w.constant({ { "virtual", "macroprocessor-stop", 1 } })
  local gone, gone_entity = w.build({ player = 1, source = "gone = 1\n" })
  assert(gone)
  local lib = w.library
  w.player(1)
  lib.save(lib.shared and lib.shared(1) or 1, "kept", "x = 1\n", "P1", 0) -- (before 1.3.0: one library per force)
  if lib.private then lib.save(lib.private(1), "own", "y = 2\n", "P1", 0) end
  local g = { red = red.unit_number, green = green.unit_number, own = lib.private ~= nil, saves = {}, procs = {} }
  for _, prog in ipairs(PROGRAMS) do
    -- (1.3.1 and older never finish compiling a default that calls its own function)
    local compiles = prog.since ~= "any" or tag == LAST and not (NEWER[tag] or {})[prog[1]] and T.limited(2e7, function()
      assert(w.require("script.compiler").compile(prog[2], w.require("script.signals").resolve, {
        modules = function(name) return prog.imports[name] end, quality_level = w.require("script.signals").quality_level }))
    end)
    if compiles then
      local proc, e = w.build({ player = 1, tags = { macroprocessor_source = prog[2], macroprocessor_imports = prog.imports },
        before = function(e) if prog.control then w.wire(held, "red", e, "input_red") end end })
      if proc.compile_error then
        assert(prog.since and number(prog.since) > number(tag),
          prog[1] .. " doesn't compile in " .. tag .. ": " .. proc.compile_error)
      else
        if not prog.control then w.wire(red, "red", e, "input_red") end
        for k, v in pairs(prog.state or {}) do proc[k] = v end
        if prog.feedback then w.wire(e, "output_green", e, "input_green")
        else w.wire(green, "green", e, "input_green") end
        g.procs[#g.procs + 1] = { name = prog[1], unit = e.unit_number, source = prog[2] }
      end
    end
  end
  assert(#g.procs >= 26, "only " .. #g.procs .. " programs compile in " .. tag)
  assert(g.procs[1].name == "latch" and g.procs[2].name == "loops")
  for _, t in ipairs(save_at) do
    while w.game.tick < t do
      w.set(red, red_at(w.game.tick + 1))
      w.set(green, green_at(w.game.tick + 1))
      w.tick(1)
      if w.game.tick == 4 then
        w.remotes.macroprocessor.stop(g.procs[1].unit)
        w.remotes.macroprocessor.pause(g.procs[2].unit)
        w.raise("on_entity_died", { entity = gone_entity })
        gone_entity.destroy()
      end
    end
    g.saves[t] = w.save()
  end
  for _, p in ipairs(g.procs) do
    -- A program that stopped long ago would test nothing. (Some of the test board need the board's wires.)
    local vm = w.storage.processors[p.unit].vm
    assert(vm.status ~= "error" or p.name == "failed" or p.name:find("^tests/"), p.name .. " fails in " .. tag .. ": " .. tostring(vm.error))
  end
  return g
end

-- What the mod keeps about a processor besides its vm, by name. (Not ctl: 1.3.2 changed its form. The
-- program "held_signal" tests what it is for.)
local function kept(proc)
  local out = {}
  for k, v in pairs(proc) do
    if k ~= "vm" and k ~= "entity" and k ~= "out_red" and k ~= "out_green" and k ~= "ctl" then
      out[k] = World.serialize(v, function() end)
    end
  end
  return out
end

-- A save, updated to the version that `read` has (nil: this one), and what happens next: what each
-- processor does by unit number, and what else is in storage.
local function carry_on(g, save, read)
  local w = World.load(save, { read = read })
  w.configuration_changed()
  local lib = w.library
  eq(lib.get(lib.shared(1), "kept").source, "x = 1\n", "the Shared library")
  if g.own then eq(lib.get(lib.private(1), "own").source, "y = 2\n", "My programs") end
  local red, green = w.entities[g.red], w.entities[g.green]
  local seen, fields, rest = {}, {}, {}
  local procs = {}
  for k, v in pairs(w.storage) do
    if k ~= "processors" and k ~= "by_registration" then rest[k] = World.serialize(v, function() end) end
  end
  for _, p in ipairs(g.procs) do
    local proc = w.storage.processors[p.unit]
    eq(proc.source, p.source, p.name)
    fields[p.unit] = kept(proc)
    procs[p.unit], seen[p.unit] = proc, { proc.compile_error and "compile error" or look(w, proc) }
  end
  w.remotes.macroprocessor.resume(g.procs[2].unit)
  for i = 1, AFTER do
    w.set(red, red_at(w.game.tick + 1))
    w.set(green, green_at(w.game.tick + 1))
    w.tick(1)
    for unit, proc in pairs(procs) do
      if proc.vm then seen[unit][i + 1] = look(w, proc) end
    end
  end
  w.game.tick = w.game.tick + 400 -- (long waits are over now)
  w.tick(3)
  for unit, proc in pairs(procs) do
    if proc.vm then seen[unit][AFTER + 2] = look(w, proc) .. "\n" .. w.log(proc) .. "\n" .. text_of(w, proc) end
  end
  return seen, fields, rest
end

for _, tag in ipairs(TAGS) do
  test("releases: games saved by " .. tag .. " carry on as they did in the last release", function()
    local save_at = tag == LAST and { 1, 2, 3, 5, 9, 16, 27, 45, 70 } or { 6, 33 }
    local g = saved_games(tag, save_at)
    local wrong, n = {}, 0
    for _, t in ipairs(save_at) do
      local before, fields, rest = carry_on(g, g.saves[t], last_release)
      local now, now_fields, now_rest = carry_on(g, g.saves[t])
      assert(rest.removed and rest.removed:find("gone = 1", 1, true) or t < 4, "the destroyed processor's program")
      for k, v in pairs(rest) do eq(now_rest[k], v, "storage." .. k .. ", saved at tick " .. t .. ":") end
      for _, p in ipairs(g.procs) do
        for k, v in pairs(fields[p.unit]) do
          eq(now_fields[p.unit][k], v, p.name .. "'s " .. k .. ", saved at tick " .. t .. ":")
        end
        for i = 1, AFTER + 2 do
          local a, b = before[p.unit][i], now[p.unit][i]
          if a ~= b then
            if not is_approved("saves", p.name, a, b) then
              n = n + 1
              if n <= 3 then
                wrong[n] = p.name .. ", saved at tick " .. t .. ", differs "
                  .. (i > AFTER + 1 and "400 ticks later, or in its console or variables" or "at tick " .. (t + i - 1))
                  .. ":\n  " .. LAST .. ": " .. tostring(a) .. "\n  now: " .. tostring(b)
              end
            end
            break
          end
        end
      end
    end
    if n > 0 then error(n .. " differences. The first ones:\n" .. table.concat(wrong, "\n"), 0) end
  end)
end

test("releases: the programs of tests/programs.lua use every instruction of the VM", function()
  local w = World.new()
  for _, prog in ipairs(PROGRAMS) do
    local proc = w.build({ player = 1, tags = { macroprocessor_source = prog[2], macroprocessor_imports = prog.imports } })
    assert(proc.vm, prog[1] .. ": " .. tostring(proc.compile_error))
    for _, ins in ipairs(proc.vm.code) do seen_ops[ins[1]] = true end
  end
  local missing = {}
  for op in World.read_file("script/compiler.lua"):gmatch('emit%("([A-Z_%d]+)"') do
    if not seen_ops[op] and op ~= "BREAK" then missing[op] = true end
  end
  for _, op in ipairs({ "JNZ_KEEP", "DUP2", "ROT3", "BUILD_SET", "BUILD_TUPLE", "LIST_APPEND", "SET_ADD", "ON_EV", "WAIT_EV",
      "READ_DYN" }) do
    if not seen_ops[op] then missing[op] = true end
  end
  eq(table.concat(World.sorted_keys(missing), " "), "", "not used by any program in tests/programs.lua:")
end)

-- Programs ---------------------------------------------------------------------------------------------

-- The compiler and VM of a release (read, see World.release), or of this version, with their own globals.
local function engine(read)
  local env = World.lua_globals()
  local loaded = {}
  env.require = function(name)
    if loaded[name] == nil then
      local path = name:gsub("%.", "/") .. ".lua"
      loaded[name] = assert(load((read or World.read_file)(path), "=" .. (read and LAST .. "/" or "") .. path, "t", env))() or true
    end
    return loaded[name]
  end
  return { compiler = env.require("script.compiler"), vm = env.require("script.vm"), V = env.require("script.values") }
end

-- The circuits a program sees: a function of the tick only.
local function host_at()
  local h = { now = 0, resolve = T.resolve, quality_level = T.quality_level, rng_salt = function() return 77 end }
  local wires = {}
  function h.set(t)
    h.now, wires.red, wires.green = t, {}, {}
    local function put(wire, typ, name, count, quality)
      if count ~= 0 then
        local sig = { type = typ, name = name, quality = quality or "normal" }
        wires[wire][#wires[wire] + 1] = { key = typ .. ":" .. name .. "@" .. sig.quality, signal = sig, count = count }
      end
    end
    put("red", "item", "iron-plate", 100 + t)
    put("red", "item", "iron-plate", 4, "rare")
    put("red", "virtual", "signal-A", t % 7)
    put("red", "virtual", "signal-B", t > 5 and 3 or 0)
    put("green", "fluid", "water", t % 11)
    put("green", "item", "copper-plate", 50)
    put("green", "virtual", "signal-A", -(t % 3))
    put("green", "virtual", "signal-C", t > 20 and 2147483647 or 0)
  end
  h.tick = function() return h.now end
  h.read_all = function(wire)
    local list = {}
    for _, name in ipairs(wire == "both" and { "red", "green" } or { wire }) do
      for _, s in ipairs(wires[name]) do list[#list + 1] = { signal = s.signal, count = s.count } end
    end
    return list
  end
  h.read = function(wire, sig)
    local key, n = sig.type .. ":" .. sig.name .. "@" .. (sig.quality or "normal"), 0
    for _, name in ipairs(wire == "both" and { "red", "green" } or { wire }) do
      for _, s in ipairs(wires[name]) do if s.key == key then n = n + s.count end end
    end
    return n
  end
  h.set(0)
  return h
end

local TICKS, STEPS = 60, 32

-- What a program does in its first ticks: its timing (steps and state of every tick), and its result
-- (outputs, console, variables). The text of an error doesn't count: it may be written better.
local function run_in(e, prog)
  local vm, host = e.vm.new(prog), host_at()
  local timing = {}
  for t = 0, TICKS do
    host.set(t)
    e.vm.wake(vm, t, host, STEPS)
    local steps = vm.status == "running" and e.vm.run(vm, host, STEPS) or 0
    timing[#timing + 1] = t .. ":" .. steps .. ":" .. vm.status .. ":" .. World.serialize(vm.outputs):match("return (.*)")
    if vm.status == "halted" or vm.status == "error" then break end
  end
  local out = { vm.status, World.serialize(vm.outputs):match("return (.*)") }
  for i, line in ipairs(vm.log) do
    if not (vm.status == "error" and i == #vm.log) then out[#out + 1] = (line:gsub("^\2?%[%d+%] ", "")) end
  end
  e.V.deref = function() return 0 end
  for i, name in ipairs(vm.var_names) do
    out[#out + 1] = name .. "=" .. (vm.vars[i] == nil and "-" or e.V.repr(vm.vars[i]))
  end
  e.V.deref = nil
  return table.concat(out, "\n"), table.concat(timing, "\n")
end

-- What a program does when each tick has more than enough steps: everything a player can see of it after
-- each tick, error texts too, and the steps of all ticks. Nil if it never waits or ends: then where a tick
-- stops it depends on the steps.
local function run_freely(e, prog)
  local vm, host = e.vm.new(prog), host_at()
  local seen, steps = {}, 0
  for t = 0, TICKS do
    host.set(t)
    e.vm.wake(vm, t, host, 20000)
    if vm.status == "running" then steps = steps + e.vm.run(vm, host, 20000) end
    if vm.status == "running" and not vm.stepped then return nil end
    vm.stepped = nil
    seen[#seen + 1] = t .. ":" .. vm.status .. ":" .. World.serialize(vm.outputs):match("return (.*)")
      .. (vm.status == "error" and "" or " sp " .. vm.sp)
    if vm.status == "halted" or vm.status == "error" then break end
  end
  for _, line in ipairs(vm.log) do seen[#seen + 1] = line end
  seen[#seen + 1] = tostring(vm.display) .. " " .. tostring(vm.error)
  e.V.deref = function() return 0 end
  for i, name in ipairs(vm.var_names) do
    seen[#seen + 1] = name .. "=" .. (vm.vars[i] == nil and "-" or e.V.repr(vm.vars[i]))
  end
  e.V.deref = nil
  return table.concat(seen, "\n"), steps
end

-- The lines where Step stops, one after the other.
local function step_through(e, prog)
  local vm, host = e.vm.new(prog), host_at()
  local seen, t = {}, 0
  e.vm.pause(vm, t)
  while #seen < 150 and t < TICKS do
    if vm.paused then e.vm.step(vm, t) end
    e.vm.wake(vm, t, host, 20000)
    if vm.status == "running" then e.vm.run(vm, host, 20000) end
    if vm.stepped then
      seen[#seen + 1] = vm.lines[vm.cur or vm.pc]
      e.vm.pause(vm, t)
    elseif vm.status == "halted" or vm.status == "error" then
      seen[#seen + 1] = vm.status
      break
    else
      t = t + 1
      host.set(t)
    end
  end
  return table.concat(seen, " ")
end

test("releases: every program the last release compiles does the same here", function()
  local old, new = engine(last_release), engine()
  local corpus = {}
  for _, p in ipairs(T.compiled) do corpus[#corpus + 1] = p end
  for _, p in ipairs(PROGRAMS) do corpus[#corpus + 1] = { source = p[2], imports = p.imports, path = p.since == "any" and p[1] } end
  local n, bad, first = 0, 0, {}
  local compared = 0 -- with the optimizer and without
  local function differs(kind, p, a, b)
    local src = p.source
    if is_approved("programs", kind, src, a, b, p.imports or {}) then return end
    bad = bad + 1
    if bad <= 3 then
      for _, name in ipairs(World.sorted_keys(p.imports or {})) do
        src = src:sub(1, 600) .. "\n--- " .. name .. ":\n" .. p.imports[name]
      end
      first[bad] = kind .. ":\n" .. src:sub(1, 1200) .. "\n--- " .. LAST .. ": " .. a:sub(1, 400) .. "\n--- now: " .. b:sub(1, 400)
    end
  end
  for _, p in ipairs(corpus) do
    local function compile(e)
      local ok, prog, err = T.limited(8e6, function()
        return e.compiler.compile(p.source, T.resolve, { quality_level = T.quality_level,
          modules = function(name) return p.imports and p.imports[name] end })
      end)
      if ok then return prog, err end
      return nil, tostring(prog)
    end
    local a, old_err = compile(old)
    if not a and p.path and not (NEWER[LAST] or {})[p.path] then
      error(p.path .. " isn't compared with " .. LAST .. ", which can't compile it: " .. tostring(old_err)
        .. ". Move what is new to another file.", 0)
    end
    if a then
      n = n + 1
      local b, err = compile(new)
      local best = b
      if b then b = b.base end
      if not b then differs("doesn't compile any more", p, "it compiles", err)
      elseif World.serialize({ a.code, a.consts }) ~= World.serialize({ b.code, b.consts }) then
        differs("the bytecode is different, so running programs restart", p, "", "")
      elseif table.concat(a.lines, " ") ~= table.concat(b.lines, " ") then
        differs("its code belongs to other lines", p, table.concat(a.lines, " "), table.concat(b.lines, " "))
      elseif not p.source:find("%f[%w_]help%s*%(") then -- (help texts may change)
        local result, timing = run_in(old, a)
        local result2, timing2 = run_in(new, b)
        if result ~= result2 then
          differs("the result is different", p, result, result2)
        elseif timing ~= timing2 then differs("it takes other steps or ticks", p, timing, timing2) end
        local plain, steps = run_freely(new, b)
        if plain and not (NEWER[LAST] or {})[p.path] then
          compared = compared + 1
          local quick, steps2 = run_freely(new, best)
          if plain ~= quick then differs("the optimized code does something else", p, plain, quick or "it never waits")
          elseif steps2 > steps then differs("the optimized code is slower", p, tostring(steps), tostring(steps2)) end
        end
        local stops, stops2 = step_through(new, b), step_through(new, best)
        if stops ~= stops2 then differs("Step stops on other lines in the optimized code", p, stops, stops2) end
      end
    end
  end
  assert(n >= 1000, "only " .. n .. " programs compared")
  assert(compared > n / 2, "only " .. compared .. " of " .. n .. " programs compared with the optimizer")
  if bad > 0 then error(bad .. " of " .. n .. " programs differ. The first ones:\n" .. table.concat(first, "\n\n"), 0) end
end)
