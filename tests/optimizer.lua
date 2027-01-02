-- script/optimizer.lua: what it makes of programs, and that they do the same with it as without. Run by
-- tests/run.lua. (tests/releases.lua compares all other programs of the tests too.)
local T = ...
local test, eq, make_host = T.test, T.eq, T.make_host
local compiler = require("script.compiler")
local vm_mod = require("script.vm")
local V = require("script.values")
local World = T.World

local function compile(src) return assert(compiler.compile(src, T.resolve, { unrecorded = true })) end

local function code(src)
  local out = {}
  for i, ins in ipairs(compile(src).code) do
    local words = {}
    for j = 1, 5 do
      if ins[j] ~= nil then words[#words + 1] = type(ins[j]) == "table" and ins[j].t or tostring(ins[j]) end
    end
    out[i] = table.concat(words, " ")
  end
  return table.concat(out, "\n") .. "\n"
end

-- Runs a program for some ticks. `change(host, tick)` sets the inputs. Returns all a player can see, and the steps.
local function play(prog, ticks, change, setup)
  local vm, host = vm_mod.new(prog), make_host({ red = {}, green = {} })
  if setup then setup(vm) end
  local seen, steps = {}, 0
  for t = 0, ticks do
    host.now = t
    if change then change(host, t) end
    vm_mod.wake(vm, t, host, 5000)
    if vm.status == "running" then steps = steps + vm_mod.run(vm, host, 5000) end
    if vm.hit_break then
      seen[#seen + 1] = "break at " .. vm.hit_break
      vm.hit_break, vm.stepped = nil, nil
    end
    seen[#seen + 1] = t .. " " .. vm.status .. " " .. World.serialize(vm.outputs):match("return (.*)")
      .. " " .. (vm.status == "error" and "" or vm.sp) -- (what is left on the stack after an error doesn't matter)
    if vm.status == "halted" or vm.status == "error" then break end
  end
  for _, line in ipairs(vm.log) do seen[#seen + 1] = line end
  for i, name in ipairs(vm.var_names) do
    seen[#seen + 1] = name .. "=" .. (vm.vars[i] == nil and "-" or V.repr(vm.vars[i]))
  end
  seen[#seen + 1] = tostring(vm.error)
  return table.concat(seen, "\n"), steps, vm
end

-- The program does the same with the optimizer as without. Returns what it does and its steps, with and without.
local function same(src, ticks, change, setup)
  local prog = compile(src)
  local a, plain = play(prog.base, ticks or 5, change, setup)
  local b, steps, vm = play(prog, ticks or 5, change, setup)
  eq(b, a, src)
  -- (an engine wait is one instruction more than the call it replaces, before its first check)
  assert(steps <= plain + 1, src .. ": " .. steps .. " steps, and " .. plain .. " without the optimizer")
  return b, steps, plain, vm
end

test("optimizer: the instructions it makes", function()
  eq(code("x = 60 * 5 + 2\n"), "PUSH 302\nSTORE_G 1\nHALT\n")
  eq(code("i = 0\nwhile i < 100:\n    i += 1\n"),
    "PUSH 0\nSTORE_G 1\nLOAD_G 1\nJCMPC 8 < false 100\nINC_G 1 + 1 true\n" -- (one line each for the test and the body)
    .. "LOAD_G 1\nJCMPC 5 < true 100\nHALT\n")
  eq(code("while True:\n    wait()\n"), "JMP 2\nPUSH 1\nWAIT\nPOP\nJMP 2\nHALT\n")
  eq(code("output.B = input.A\n"), "COPY both 1 2 both\nHALT\n")
  eq(code("a = b = 1\nif a and not b:\n    a = 2\n"),
    "PUSH 1\nDUP\nSTORE_G 1\nSTORE_G 2\nLOAD_G 1\nJZ 11\nLOAD_G 2\nJNZ 11\nPUSH 2\nSTORE_G 1\nHALT\n")
  eq(code("a = 1\nassert a == 1\n"),
    "PUSH 1\nSTORE_G 1\nLOAD_G 1\nJCMPC 8 == true 1\nPUSH a == 1\nASSERT\nPOP\nHALT\n")
  assert(code("wait_until(lambda: input.A > 5)\n"):find("^PUSH sigref\nPUSH 5\nPUSH_NONE\nWAIT_EV gt both until\nPOP\nHALT\n"))
end)

test("optimizer: fewer steps", function()
  for _, x in ipairs({
    { "i = 0\nwhile i < 100:\n    i += 1\n", 305, 907 },
    { "for i in range(100):\n    if i % 2 == 0 and i > 50:\n        output.A = i\n", 1, 1 },
  }) do
    local _, steps, plain = same(x[1])
    if x[2] > 1 then eq(steps, x[2], x[1]) eq(plain, x[3], x[1]) else assert(steps < plain * 0.8, steps .. " of " .. plain) end
  end
end)

test("optimizer: errors stay at run time, with the same text and line", function()
  for _, src in ipairs({
    "x = 1\ny = 1 // 0\n", "x = 1 % 0\n", "x = 1 / 0\n", "x = 1 << 40\n", "x = 0 ** -1\n", "x = 'a' + 1\n", "x = 1 + 'a'\n",
    "x = 'a' < 1\n", "if 'a' < 1:\n    pass\n", "x = 'a'\nx += 1\n", "x = [1]\nx += 1\n", "x = 3\nx //= 0\n",
    "def f():\n    n += 1\n    return n\nf()\n", "def f():\n    global n\n    n += 1\nn2 = f()\nn = 1\n",
    "x = 5\nwhile x > 'a':\n    x -= 1\n", "x = 5\nwhile 10 // x > 1:\n    x -= 1\n    if x == 2:\n        x = 0\n",
    "x = (1 +\n  2 //\n  0)\n", "x = None\nif x > 3:\n    pass\n", "x = -'a'\n", "x = ~1.5\n", "x = 2 in 5\n", "x = input.A in 5\n",
  }) do
    local seen = same(src)
    assert(seen:find("error", 1, true), src .. seen)
  end
end)

test("optimizer: values stay the same", function()
  same("x = [6 / 3, 7 // 2, -7 // 2, -7 % 3, 2 ** 31, 2147483647 + 1, 65536 * 65536, 2 ** 0.5, 1.5 + 1, True + True, not 0, ~5, 1 << 31]\n")
  same("x = [1 == 1.0, 1 == True, 'a' == 'a', 1 is 1, 1 in [1], None is None, 0 < 5 < 10, 0 < 15 < 10, 1 != 2, not 'a', not '']\n")
  same("xs = [1]\nys = xs\nxs += 'ab'\nxs *= 2\n") -- (in place)
  same("def f(xs):\n    xs += [2]\n    xs *= 2\n    n = 3\n    n *= 5\n    return n\nxs = [1]\ny = f(xs)\n")
  same("xs = [1, 2]\nys = xs\nxs = xs * 2\n") -- (a new list)
  same("x = 0.5\nx += 1\nx *= 1.5\ny = x > 2.25\n")
  same("a = [x or y for x in [0, 1, '', 'a'] for y in [0, 2, None]]\nb = [x and y for x in [0, 1, '', 'a'] for y in [0, 2, None]]\n")
  same("def f(a, b, c): return [1 if a and b or c else 2, 1 if (a or b) and c else 2, 1 if not (a and b) else 2, "
    .. "1 if not a or not b and c else 2, (a and b) or c, a and (b or c)]\n"
    .. "x = [f(a, b, c) for a in [0, 1] for b in [0, 'x'] for c in [None, [1]]]\n")
  same("x = 1 if True else 2\ny = 1 if 0 else 2\nif 1:\n    z = 1\nelse:\n    z = 2\n")
  same("output.A = input.A\noutput.red.B = input.green.A\noutput['iron-plate'] = input.red['iron-plate']\n", 3,
    function(h, t) h.red["virtual:signal-A"], h.green["virtual:signal-A"] = t + 3, 4 end)
  same("quality_of += 1\n")
  same("xs = []\nfor i in range(20):\n    if i % 2: continue\n    if i == 12: break\n    xs.append(i)\nelse_ = 1\n")
  same("i = n = 0\nwhile i < 9:\n    i += 1\n    if i == 3:\n        continue\n    j = 0\n    while j < i and n < 20:\n"
    .. "        j += 1\n        if j == 5:\n            break\n        n += 1\n")
  same("i = 0\nwhile True:\n    i += 1\n    while True:\n        i += 2\n        if i > 9: break\n    if i > 20: break\n")
end)

test("optimizer: what is only worked out in advance is an int or a bool", function()
  for _, src in ipairs({ "x = 0.1 + 0.2\n", "x = 7 / 2\n", "x = 2 ** -1\n", "x = 'a' + 'b'\n", "x = 'a' * 3\n", "x = -(1.5)\n" }) do
    eq(#compile(src).code >= 3 and code(src):find("BINC", 1, true) ~= nil or src:find("-(1.5)", 1, true) ~= nil, true, src)
  end
end)

local function signal(values) -- input.A by tick
  return function(h, t)
    local v = 0
    for _, x in ipairs(values) do if t >= x[1] then v = x[2] end end
    h.red["virtual:signal-A"] = v ~= 0 and v or nil
  end
end

test("optimizer: wait_until on one signal is checked by the engine, on the same ticks", function()
  local rises = signal({ { 4, 3 }, { 7, 6 }, { 9, 0 }, { 12, 5 }, { 14, -8 }, { 17, 1 } })
  local tests = { "input.A > 5", "input.A >= 5", "input.A < -3", "input.A <= -8", "input.A == 5", "input.A != 0", "input.A",
    "not input.A", "5 < input.A", "-3 > input.A", "5 == input.A", "0 != input.A", "input.red.A > 2 * 2", "input.green.A > 5",
    "input.green.A == 0", "input.A > True + 2" }
  for _, cond in ipairs(tests) do
    for _, timeout in ipairs({ "", ", timeout=0", ", timeout=6", ", timeout=6.5", ", timeout=-1", ", timeout=None", ", timeout=n" }) do
      for _, start in ipairs({ "", "wait(8)\n" }) do
        local src = "n = 10\n" .. start .. "wait_until(lambda: " .. cond .. timeout .. ")\nprint(tick())\n"
        local _, _, _, vm = same(src, 30, rises)
        local found
        for _, ins in ipairs(vm.code) do if ins[1] == "WAIT_EV" then found = true end end
        assert(found, src)
      end
    end
  end
  -- it costs no steps while it waits
  local _, steps, plain = same("wait_until(lambda: input.A > 5)\n", 200, signal({ { 199, 9 } }))
  assert(steps < 10 and plain > 1000, steps .. " and " .. plain)
  -- the rest still calls the function: its value is used, it can change, or it isn't about an input signal
  for _, src in ipairs({ "x = wait_until(lambda: input.A > 5)\n", "n = 5\nwait_until(lambda: input.A > n)\n",
      "wait_until(lambda: input.A > 5.5)\n", "wait_until(lambda: input.A > 5 and input.A < 9)\n", "wait_until(lambda: output.A == 0)\n",
      "wait_until(lambda: input.A + 1)\n", "def f(): return input.A > 5\nwait_until(f)\n", "wait_until(lambda: input['A'] > 2 and 1)\n",
      "def f(n):\n    wait_until(lambda: input.A > n)\nf(5)\n" }) do
    local _, _, _, vm = same(src, 30, rises)
    for _, ins in ipairs(vm.code) do assert(ins[1] ~= "WAIT_EV", src) end
  end
end)

test("optimizer: wait_until with handlers, in handlers and in a function that is itself waited for", function()
  local rises = signal({ { 4, 3 }, { 7, 6 }, { 9, 0 }, { 12, 7 } })
  same("def h(s):\n    output.B += 1\n    print('h', tick())\non_gt('A', 2, h)\nfor i in range(3):\n"
    .. "    wait_until(lambda: input.A > 5, timeout=4)\n    print(tick())\n    wait()\n", 30, rises)
  local seen = same("on_gt('A', 2, lambda: [f()])\ndef f():\n    wait_until(lambda: input.A > 5)\nwait(20)\n", 30, rises)
  assert(seen:find("wait_until() can't be used in an event handler", 1, true), seen)
  seen = same("wait_until(lambda: input.A > 5, timeout='x')\n")
  assert(seen:find("timeout must be a number of ticks", 1, true), seen)
  same("def f():\n    wait_until(lambda: input.A > 5)\n    return True\nprint(wait_until(f, timeout=3), tick())\n"
    .. "print(wait_until(f, timeout=30), tick())\n", 30, rises)
end)

test("optimizer: every line keeps its breakpoint", function()
  local src = "i = 0\nwhile True:\n    i += 1\n    if i == 2:\n        continue\n    elif i > 4 and i:\n        break\n"
    .. "    else:\n        pass\n    for j in range(2):\n        if j:\n            continue\nwhile i < 9:\n    i += 1\n"
    .. "while i and i < 12: i += 1\nassert i == 12\n"
  for line = 1, 16 do
    local seen = same(src, 60, nil, function(vm) vm.breakpoints = { [line] = true } end)
    if not ({ [8] = true, [9] = true })[line] then assert(seen:find("break at " .. line, 1, true), line .. "\n" .. seen) end
  end
end)

-- Random programs -------------------------------------------------------------------------------------

-- (numbers of its own, so that it makes the same programs in every Lua)
local seed = 1
local function rnd(n)
  seed = (seed * 48271) % 2147483647
  return seed % n + 1
end
local function pick(list) return list[rnd(#list)] end

local function expr(depth)
  local k = depth <= 0 and rnd(4) or rnd(13)
  if k == 1 then return pick({ "0", "1", "2", "-3", "7", "True", "False", "None", "1.5", "''", "'ab'" }) end
  if k <= 3 then return pick({ "a", "b", "c" }) end
  if k == 4 then return pick({ "input.A", "input.red.A", "output.B", "output.red.A" }) end
  if k <= 7 then return "(" .. expr(depth - 1) .. " " .. pick({ "+", "-", "*", "//", "%", "&", "<<", "/" }) .. " " .. expr(depth - 1) .. ")" end
  if k == 8 then return "(" .. expr(depth - 1) .. " " .. pick({ "<", ">", "<=", ">=", "==", "!=", "is", "is not" }) .. " " .. expr(depth - 1) .. ")" end
  if k == 9 then return "(" .. expr(depth - 1) .. " < " .. expr(depth - 1) .. " <= " .. expr(depth - 1) .. ")" end
  if k == 10 then return "(not " .. expr(depth - 1) .. ")" end
  if k == 11 then return "(" .. expr(depth - 1) .. " if " .. expr(depth - 1) .. " else " .. expr(depth - 1) .. ")" end
  return "(" .. expr(depth - 1) .. pick({ " and ", " or " }) .. expr(depth - 1) .. ")"
end
-- Mostly ints, so that most programs get far.
local function safe(depth)
  local k = depth <= 0 and rnd(3) or rnd(10)
  if k == 1 then return tostring(rnd(9) - 3) end
  if k == 2 then return pick({ "a", "b", "c" }) end
  if k == 3 then return pick({ "input.A", "input.green.A", "output.B" }) end
  if k <= 6 then return "(" .. safe(depth - 1) .. pick({ " + ", " - ", " * ", " & " }) .. safe(depth - 1) .. ")" end
  if k == 7 then return "(" .. safe(depth - 1) .. pick({ " < ", " > ", " == ", " != " }) .. safe(depth - 1) .. ")" end
  if k == 8 then return "(not " .. safe(depth - 1) .. ")" end
  return "(" .. safe(depth - 1) .. pick({ " and ", " or " }) .. safe(depth - 1) .. ")"
end

local function block(out, pad, depth, loop)
  for _ = 1, rnd(3) do
    local e = rnd(25) == 1 and expr(2) or safe(2)
    local k = rnd(depth > 0 and 14 or 8)
    local v = pick({ "a", "b", "c" })
    if k <= 2 then out[#out + 1] = pad .. v .. " = " .. e
    elseif k <= 4 then out[#out + 1] = pad .. v .. pick({ " += ", " -= ", " *= ", " &= " }) .. (rnd(2) == 1 and rnd(5) or e)
    elseif k == 5 then out[#out + 1] = pad .. pick({ "output.A", "output.red.B", "output.B" }) .. pick({ " = ", " += " }) .. e
    elseif k == 6 then out[#out + 1] = pad .. pick({ "wait()", "output.B = input.A", "wait_until(lambda: input.A > 2, timeout=3)",
      "wait_until(lambda: not input.A, timeout=2)", "assert " .. e, "print(a, b, c)" })
    elseif k == 7 then out[#out + 1] = pad .. (loop and "if " .. e .. ": " .. pick({ "break", "continue" }) or "c = 3")
    elseif k == 8 then out[#out + 1] = pad .. (loop and pick({ "break", "continue", "pass" }) or "pass")
    elseif k <= 11 then
      out[#out + 1] = pad .. "if " .. e .. ":"
      block(out, pad .. "  ", depth - 1, loop)
      if rnd(2) == 1 then
        out[#out + 1] = pad .. "elif " .. safe(1) .. ":"
        block(out, pad .. "  ", depth - 1, loop)
      end
      if rnd(2) == 1 then
        out[#out + 1] = pad .. "else:"
        block(out, pad .. "  ", depth - 1, loop)
      end
    elseif k <= 13 then
      -- (left counts down, so most loops end)
      out[#out + 1] = pad .. "while " .. pick({ "left > 0", "left > 0 and " .. e, "True", "left and " .. safe(1), "not left < 1" }) .. ":"
      out[#out + 1] = pad .. "  left -= 1"
      out[#out + 1] = pad .. "  if left < 0: break"
      block(out, pad .. "  ", depth - 1, true)
    else
      out[#out + 1] = pad .. "for " .. v .. " in range(" .. rnd(4) .. "):"
      block(out, pad .. "  ", depth - 1, true)
    end
  end
end

test("optimizer: random programs do the same with it as without", function()
  local ended, failed, n, saved, all = 0, 0, 1200, 0, 0
  for i = 1, n do
    seed = i * 7919
    local out = { "a = 1", "b = 2", "c = 0", "left = 12" }
    if i % 3 == 0 then
      out[#out + 1] = "def f(a, b=" .. safe(1) .. "):"
      out[#out + 1] = "  global left"
      out[#out + 1] = "  c = 1"
      block(out, "  ", 2, false)
      out[#out + 1] = "  return " .. safe(2)
      out[#out + 1] = "g = f"
      out[#out + 1] = "a = f(b) + g(a)"
    end
    block(out, "", 3, false)
    block(out, "", 2, false)
    local src = table.concat(out, "\n") .. "\n"
    local seen, steps, plain = same(src, 60, function(h, t)
      h.red["virtual:signal-A"] = t % 5 > 0 and t % 5 or nil
      h.green["virtual:signal-A"] = t % 7 > 3 and -2 or nil
    end, function(vm) if i % 4 == 0 then vm.breakpoints = { [5 + i % 9] = true } end end)
    if seen:find("\n%d+ halted") then ended = ended + 1 elseif seen:find("\n%d+ error") then failed = failed + 1 end
    saved, all = saved + plain - steps, all + plain
  end
  assert(ended > n / 4, ended .. " of " .. n .. " end")
  assert(failed >= 10, failed .. " fail")
  assert(saved > all / 10, saved .. " of " .. all .. " steps saved")
end)

-- Updates --------------------------------------------------------------------------------------------

test("optimizer: a running program keeps its code, whatever the optimizer did to it", function()
  local src = "def f(n):\n    wait()\n    return n + 1\nn = 0\nwhile True:\n    n = f(n)\n    wait_until(lambda: input.A == 0)\n"
  local function var(p) return p.vm.vars[1] end
  for _, kind in ipairs({ "plain", "the same", "other" }) do
    local w = World.new()
    local unit = w.build({ source = src, player = 1 }).entity.unit_number
    local p = w.storage.processors[unit]
    local prog = compile(src)
    if kind == "plain" then -- a program of a version without the optimizer
      local base = w.env.require("script.compiler").compile(src, w.env.require("script.signals").resolve, { optimize = false })
      p.vm = w.env.require("script.vm").new(base)
      eq(p.vm.id, nil)
    elseif kind == "other" then -- an optimizer that did something else: an instruction more at the start
      local vm = p.vm
      table.insert(vm.code, 1, { "JMP", 2 })
      table.insert(vm.lines, 1, 1)
      table.insert(vm.origin, 1, 1)
      for i = 2, #vm.code do
        local ins = vm.code[i]
        if ins[1]:find("^J") or ins[1] == "WU_TEST" then ins[2] = ins[2] + 1 end
      end
      for _, f in ipairs(vm.functions) do f.entry, f.entry_v = f.entry + 1, f.entry_v + 1 end
      vm.main_end = vm.main_end + 1
    end
    w.tick(10)
    local n, size = var(p), #p.vm.code
    assert(n >= 4, kind .. " " .. tostring(n))
    local l = World.load(w.save())
    l.configuration_changed()
    local q = l.storage.processors[unit]
    eq(#q.vm.code, size, kind)
    eq(#q.vm.lines, size, kind)
    eq(var(q), n, kind)
    l.tick(10)
    eq(q.vm.status, "waiting", kind .. ": " .. tostring(q.vm.error))
    assert(var(q) >= n + 4, kind .. " " .. tostring(var(q)))
    -- and its lines are still the right ones
    local lines = {}
    for i, line in ipairs(q.vm.lines) do lines[i] = prog.base.lines[q.vm.origin and q.vm.origin[i] or i] == line end
    for i, ok in ipairs(lines) do assert(ok, kind .. ": instruction " .. i) end
  end
end)

test("optimizer: an error keeps its line after a deploy that only moved line breaks", function()
  local w = World.new()
  local unit = w.build({ player = 1, tags = { macroprocessor_source = "import m\nn = 0\nwhile True:\n    wait()\n    n = m.f(n)\n",
    macroprocessor_imports = { m = "def f(n):\n    if n > 6: return n // 0\n    return n + 1\n" } } }).entity.unit_number
  w.tick(3)
  local p = w.storage.processors[unit]
  local vm = p.vm
  w.storage.import_texts[p.import_ids.m] = "def f(n):\n    if n > 6: return (n //\n\n\n        0)\n    return n + 1\n"
  w.configuration_changed()
  eq(p.vm, vm, "it carries on")
  w.tick(20)
  eq(vm.status, "error")
  local plain = compiler.compile(p.source, T.resolve, { unrecorded = true, modules = function() return w.storage.import_texts[p.import_ids.m] end }).base
  for i, ins in ipairs(vm.code) do
    if ins[1] == "BINC" and ins[2] == "//" then eq(vm.lines[i], plain.lines[vm.origin[i]]) end
  end
  assert(vm.error:find("line 2 of m", 1, true), vm.error)
end)

test("optimizer: if it fails, the program runs with the plain code", function()
  local optimizer = require("script.optimizer")
  local real = optimizer.optimize
  optimizer.optimize = function() error("oh no") end
  compiler.strict = false
  local ok, prog = pcall(compile, "i = 0\nwhile i < 9:\n    i += 1\nprint(i)\n")
  optimizer.optimize, compiler.strict = real, true
  assert(ok, prog)
  eq(#prog.code, #prog.base.code)
  eq(#prog.origin, #prog.code)
  eq(prog.id, compile("i = 0\nwhile i < 9:\n    i += 1\nprint(i)\n").id)
  local _, _, vm = play(prog, 5)
  eq(vm.status, "halted")
end)

test("optimizer: the fingerprint is that of the plain code", function()
  local function id(src) return compile(src).id end
  eq(id("x = 1\ny = x + 2\n"), id("# a comment\na = 1\n\nb = a + 2\n"), "other names and lines")
  for _, src in ipairs({ "x = 1\ny = x + 3\n", "x = 1\ny = x - 2\n", "x = 1\ny = x + 2.0\n", "x = 1\ny = x + '2'\n", "x = 3\n",
      "x = 1\ny = x + 2\ndef f(): pass\n" }) do
    assert(id(src) ~= id("x = 1\ny = x + 2\n"), src)
  end
  assert(id("x = input.A\n") ~= id("x = input.B\n"))
  eq(id("x = math.nan\ny = math.inf\n"), id("x = math.nan\ny = math.inf\n"))
  -- also when two programs have the same optimized code
  eq(code("x = 2 + 3\n"), code("x = 1 + 4\n"))
  assert(id("x = 2 + 3\n") ~= id("x = 1 + 4\n"))
end)

test("optimizer: a long program still compiles in time", function()
  local lines = {}
  for i = 1, 4900 do lines[i] = "x = " .. ("1+"):rep(2) .. "y" end
  lines[1] = "x = y = 0"
  local src = table.concat(lines, "\n") .. "\n"
  local ok, e = T.limited(1e8, function() compile(src) end)
  assert(ok, tostring(e))
end)
