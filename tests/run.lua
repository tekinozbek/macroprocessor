-- Plain-Lua unit tests for the lexer, parser, compiler and VM.
-- Run from the mod root:  lua tests/run.lua
package.path = "./?.lua;" .. package.path

if not bit32 then
  -- Lua 5.3+ test shim; Factorio (Lua 5.2) has bit32 built in.
  bit32 = load([[
    local M = {}
    local MASK = 0xFFFFFFFF
    function M.band(a, b) return (math.floor(a) & math.floor(b)) & MASK end
    function M.bor(a, b) return (math.floor(a) | math.floor(b)) & MASK end
    function M.bxor(a, b) return (math.floor(a) ~ math.floor(b)) & MASK end
    function M.bnot(a) return (~math.floor(a)) & MASK end
    function M.lshift(a, n) return (math.floor(a) << n) & MASK end
    function M.rshift(a, n) return ((math.floor(a) & MASK) >> n) & MASK end
    function M.arshift(a, n)
      a = math.floor(a) & MASK
      if a >= 0x80000000 then a = a - 0x100000000 end
      return (a >> n | (a < 0 and ~(MASK >> n) or 0)) & MASK
    end
    return M
  ]])()
end

local compiler = require("script.compiler")
local vm_mod = require("script.vm")

local function resolve(s)
  local typ, name, quality = s:match("^([%w%-]+):([^@]+)@?(.*)$")
  if not typ then
    name, quality = s:match("^([^@]+)@?(.*)$")
    if name:match("^[A-Z0-9]$") then name = "signal-" .. name end -- like script/signals.lua
    typ = name:match("^signal%-") and "virtual" or (name == "water" and "fluid" or "item")
  end
  if quality == "" then quality = "normal" end
  if name == "bogus" then return nil, "unknown signal '" .. s .. "'" end
  if typ == "virtual" and (name == "signal-anything" or name == "signal-everything" or name == "signal-each") then
    return nil, "the wildcard signal '" .. name .. "' can't be read or written" -- like script/signals.lua
  end
  return typ .. ":" .. name .. "@" .. quality, { type = typ, name = name, quality = quality }
end

local function make_host(inputs)
  local h = { now = 0, red = {}, green = {} }
  for k, v in pairs(inputs or {}) do h[k] = v end
  h.read = function(wire, sig)
    local key = sig.type .. ":" .. sig.name
    if wire == "both" then return (h.red[key] or 0) + (h.green[key] or 0) end
    return h[wire][key] or 0
  end
  h.read_all = function(wire)
    local merged = {}
    local wires = wire == "both" and { "red", "green" } or { wire }
    local list = {}
    for _, w in ipairs(wires) do
      for key, v in pairs(h[w]) do
        local typ, name = key:match("^(.-):(.*)$")
        list[#list + 1] = { signal = { type = typ, name = name }, count = v }
      end
    end
    return list
  end
  h.resolve = resolve
  h.tick = function() return h.now end
  return h
end

-- Run to completion (or max ticks), honoring waits. Returns vm, host.
local function run(src, opts)
  opts = opts or {}
  local prog, err = compiler.compile(src, resolve)
  assert(prog, err)
  local vm = vm_mod.new(prog)
  local host = make_host(opts.inputs)
  for t = 0, (opts.ticks or 1000) do
    host.now = t
    if opts.on_tick then opts.on_tick(t, host) end
    vm_mod.wake(vm, t, host)
    if vm.status == "running" then vm_mod.run(vm, host, opts.budget or 100000) end
    if vm.status == "halted" or vm.status == "error" then break end
  end
  return vm, host
end

local function var(vm, name)
  for i, n in ipairs(vm.var_names) do
    if n == name then return vm.vars[i] end
  end
  error("no variable " .. name)
end

local passed, failed = 0, 0
local function test(name, fn)
  local ok, e = xpcall(fn, debug.traceback)
  if ok then
    passed = passed + 1
  else
    failed = failed + 1
    print("FAIL " .. name .. ": " .. tostring(e))
  end
end

local function eq(a, b, msg)
  if a ~= b then error((msg or "") .. " expected " .. tostring(b) .. ", got " .. tostring(a), 2) end
end

local function expr_val(e)
  local vm = run("x = " .. e .. "\n")
  assert(vm.status == "halted", vm.error)
  return var(vm, "x")
end

-- repr of an expression's value
local V = require("script.values")
local function show(e)
  local vm = run("x = " .. e .. "\n")
  assert(vm.status == "halted", vm.error)
  return V.repr(var(vm, "x"))
end

local function gshow(vm, name)
  return V.repr(var(vm, name))
end

local function compile_err(src)
  local prog, err = compiler.compile(src, resolve)
  assert(not prog, "expected compile error")
  return err
end

-- Arithmetic -----------------------------------------------------------------

test("basic arithmetic", function()
  eq(expr_val("1 + 2 * 3"), 7)
  eq(expr_val("(1 + 2) * 3"), 9)
  eq(expr_val("2 ** 10"), 1024)
  eq(expr_val("-2 ** 2"), -4)
  eq(expr_val("2 ** 3 ** 2"), 512)
  eq(expr_val("10 - 3 - 2"), 5)
end)

test("floor division and modulo like Python", function()
  eq(expr_val("7 // 2"), 3)
  eq(expr_val("-7 // 2"), -4)
  eq(expr_val("7 // -2"), -4)
  eq(expr_val("-7 % 3"), 2)
  eq(expr_val("7 % -3"), -2)
  eq(expr_val("-2147483648 // -1"), -2147483648)
end)

test("int32 wrapping", function()
  eq(expr_val("2147483647 + 1"), -2147483648)
  eq(expr_val("-2147483648 - 1"), 2147483647)
  eq(expr_val("65536 * 65536"), 0)
  eq(expr_val("123456789 * 987654321"), -67153019)
  eq(expr_val("-123456789 * 987654321"), 67153019)
  eq(expr_val("3 ** 40"), 689956897)
  eq(expr_val("0xFFFFFFFF"), -1)
  eq(expr_val("-(-2147483648)"), -2147483648)
end)

test("bitwise", function()
  eq(expr_val("0b1100 & 0b1010"), 8)
  eq(expr_val("0b1100 | 0b1010"), 14)
  eq(expr_val("0b1100 ^ 0b1010"), 6)
  eq(expr_val("~0"), -1)
  eq(expr_val("1 << 31"), -2147483648)
  eq(expr_val("-16 >> 2"), -4)
  eq(expr_val("1_000 + 0x10 + 0o10"), 1024)
end)

test("comparisons and booleans", function()
  eq(expr_val("1 < 2"), true)
  eq(expr_val("0 < 5 < 10"), true)
  eq(expr_val("0 < 15 < 10"), false)
  eq(expr_val("5 < 3 < 10"), false)
  eq(expr_val("1 < 2 < 3 < 4"), true)
  eq(expr_val("1 < 2 < 3 > 4"), false)
  eq(expr_val("3 and 4"), 4)
  eq(expr_val("0 and 4"), 0)
  eq(expr_val("0 or 7"), 7)
  eq(expr_val("5 or 7"), 5)
  eq(expr_val("not 0"), true)
  eq(expr_val("not 3"), false)
  eq(expr_val("True + True"), 2)
  eq(expr_val("not 1 == 2"), true)
  eq(expr_val("1 == 1.0"), true)
end)

test("builtins", function()
  eq(expr_val("abs(-5)"), 5)
  eq(expr_val("min(4, -2, 9)"), -2)
  eq(expr_val("max(4, -2, 9)"), 9)
  eq(expr_val("max([4, 7, 1])"), 7)
  eq(expr_val("min([], default=-1)"), -1)
  eq(expr_val("sum(range(5))"), 10)
  eq(expr_val("len('abc') + len([1, 2]) + len({1: 2})"), 6)
  eq(show("sorted([3, 1, 2], reverse=True)"), "[3, 2, 1]")
  eq(show("reversed('abc')"), "['c', 'b', 'a']")
  eq(show("list(enumerate('ab', 1))"), "[(1, 'a'), (2, 'b')]")
  eq(show("list(zip([1, 2, 3], 'ab'))"), "[(1, 'a'), (2, 'b')]")
  eq(show("any([0, 0, 3]), all([1, 0])"), "(True, False)")
  eq(show("int('42') + int(3.9) + int(-3.9)"), "42")
  eq(show("float('1.5'), str(12), repr('x'), type([])"), "(1.5, '12', \"'x'\", 'list')")
  eq(show("round(2.5), round(3.5), round(2.675, 2), round(7)"), "(2, 4, 2.68, 7)")
  eq(show("divmod(-7, 2)"), "(-4, 1)")
  eq(show("dict(a=1, b=2)"), "{'a': 1, 'b': 2}")
  eq(show("bool([]), bool('x')"), "(False, True)")
end)

test("floats and math", function()
  eq(show("7 / 2"), "3.5")
  eq(show("6 / 3"), "2.0")
  eq(show("1.5 + 1"), "2.5")
  eq(show("0.1 + 0.2"), "0.30000000000000004")
  eq(show("7.5 // 2, 7.5 % 2, -7.5 // 2"), "(3.0, 1.5, -4.0)")
  eq(show("2 ** -1, 2.0 ** 3"), "(0.5, 8.0)")
  eq(show("1e20, 1.5e-5, .5"), "(1e+20, 1.5e-05, 0.5)")
  eq(show("math.sqrt(16), math.floor(2.7), math.ceil(2.1), math.floor(-2.5)"), "(4.0, 2, 3, -3)")
  eq(show("round(math.pi, 4), round(math.sin(math.pi / 2), 3)"), "(3.1416, 1.0)")
  eq(show("math.log(100, 10), math.hypot(3, 4), math.gcd(12, 18)"), "(2.0, 5.0, 6)")
  eq(show("math.inf > 1e308, math.isnan(math.nan)"), "(True, True)")
  local vm = run("output.A = 2.9\noutput.B = -2.9\noutput.C = True\noutput.D = 7 / 2\n")
  eq(vm.outputs.red["virtual:signal-A@normal"], 2)
  eq(vm.outputs.red["virtual:signal-B@normal"], -2)
  eq(vm.outputs.red["virtual:signal-C@normal"], 1)
  eq(vm.outputs.red["virtual:signal-D@normal"], 3)
  vm = run("x = 1 / 0\n")
  eq(vm.error, "line 1: division by zero")
  vm = run("x = math.sqrt(-1)\n")
  eq(vm.error, "line 1: math domain error")
end)

test("strings", function()
  eq(show("'ab' + 'cd', 'ab' * 2, 'abc'[1], 'abcdef'[1:4], 'abc'[::-1]"), "('abcd', 'abab', 'b', 'bcd', 'cba')")
  eq(show("'b' in 'abc', 'Hi There'.lower(), ' x '.strip()"), "(True, 'hi there', 'x')")
  eq(show("'a,b,c'.split(','), '-'.join(['x', 'y']), 'a b  c'.split()"), "(['a', 'b', 'c'], 'x-y', ['a', 'b', 'c'])")
  eq(show("'abc'.startswith('ab'), 'abc'.find('c'), 'aXbX'.replace('X', '.')"), "(True, 2, 'a.b.')")
  eq(show("'it''s', \"a\\tb\""), "('its', 'a\\tb')")
end)

test("lists", function()
  local vm = run([[
a = [3, 1, 2]
a.append(5)
a.insert(0, 9)
a.sort()
b = a[:]
b.reverse()
c = a + [7] * 2
a[0] = 100
a[-1] += 1
del a[1]
p = c.pop()
q = c.pop(0)
e = [x * x for x in range(6) if x % 2 == 0]
n = [[i, j] for i in range(2) for j in 'ab']
s = a[1:3]
a[1:3] = ['x']
]])
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "a"), "[100, 'x', 10]")
  eq(gshow(vm, "b"), "[9, 5, 3, 2, 1]")
  eq(gshow(vm, "c"), "[2, 3, 5, 9, 7]")
  eq(gshow(vm, "p"), "7")
  eq(gshow(vm, "q"), "1")
  eq(gshow(vm, "e"), "[0, 4, 16]")
  eq(gshow(vm, "n"), "[[0, 'a'], [0, 'b'], [1, 'a'], [1, 'b']]")
  eq(gshow(vm, "s"), "[3, 5]")
  vm = run("a = [1]\nx = a[5]\n")
  eq(vm.error, "line 2: list index out of range")
end)

test("dicts, sets, tuples", function()
  local vm = run([[
d = {"a": 1, "b": 2}
d["c"] = 3
d["a"] += 10
del d["b"]
ks = list(d)
items = d.items()
g = d.get("zz", 0)
has = "c" in d
sq = {k: v * v for k, v in d.items()}
s = {3, 1, 3, 2}
s.add(9)
s.discard(1)
u = s | {100}
i = s & {2, 9, 50}
t = (1, 2)
x, y = t
x, y = y, x
nested = {(1, 2): "pair"}
look = nested[(1, 2)]
e = set()
]])
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "d"), "{'a': 11, 'c': 3}")
  eq(gshow(vm, "ks"), "['a', 'c']")
  eq(gshow(vm, "items"), "[('a', 11), ('c', 3)]")
  eq(gshow(vm, "g"), "0")
  eq(gshow(vm, "has"), "True")
  eq(gshow(vm, "sq"), "{'a': 121, 'c': 9}")
  eq(gshow(vm, "s"), "{3, 2, 9}")
  eq(gshow(vm, "u"), "{3, 2, 9, 100}")
  eq(gshow(vm, "i"), "{2, 9}")
  eq(gshow(vm, "x") .. gshow(vm, "y"), "21")
  eq(gshow(vm, "look"), "'pair'")
  eq(gshow(vm, "e"), "set()")
  vm = run("d = {}\nx = d['nope']\n")
  eq(vm.error, "line 2: KeyError: 'nope'")
  vm = run("d = {[1]: 2}\n")
  eq(vm.error, "line 1: unhashable type: 'list'")
end)

test("for loops", function()
  local vm = run([[
total = 0
for i in range(10):
    if i == 7:
        break
    if i % 2:
        continue
    total += i
names = []
for k, v in {"x": 1, "y": 2}.items():
    names.append(k * v)
count = 0
for i in range(3):
    for j in range(3):
        if j == 1:
            break
        count += 1
down = [i for i in range(10, 0, -3)]
]])
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "total"), "12")
  eq(gshow(vm, "names"), "['x', 'yy']")
  eq(gshow(vm, "count"), "3")
  eq(gshow(vm, "down"), "[10, 7, 4, 1]")
end)

test("for over input wires", function()
  local inputs = {
    red = { ["item:iron-plate"] = 10, ["virtual:signal-A"] = 3 },
    green = { ["item:iron-plate"] = 5, ["fluid:water"] = 7 },
  }
  local vm = run([[
seen = []
for sig, value in input.red:
    seen.append((sig, value))
both = dict(input)
n = len(input)
pairs = input.green.items()
has = "iron-plate" in input.red
w = input["water"]
big = [s for s, v in input if v > 6]
for sig, value in input:
    output[sig] = value * 2
output.red = {"signal-Z": 4.7}
]], { inputs = inputs })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "seen"), "[('iron-plate', 10), ('signal-A', 3)]")
  eq(gshow(vm, "both"), "{'water': 7, 'iron-plate': 15, 'signal-A': 3}")
  eq(gshow(vm, "n"), "3")
  eq(gshow(vm, "has"), "True")
  eq(gshow(vm, "w"), "7")
  eq(gshow(vm, "big"), "['water', 'iron-plate']")
  eq(vm.outputs.green["item:iron-plate@normal"], 30)
  eq(vm.outputs.green["fluid:water@normal"], 14)
  eq(vm.outputs.red["virtual:signal-Z@normal"], 4)
  eq(vm.outputs.red["item:iron-plate@normal"], nil)
end)

test("functions", function()
  local vm = run([[
def fib(n):
    if n < 2:
        return n
    return fib(n - 1) + fib(n - 2)

def add(a, b=10):
    return a + b

def bump():
    global counter
    counter += 1

def noret():
    x = 5

def scale(items, k=2):
    return [i * k for i in items]

counter = 0
bump()
bump()
f = fib(15)
a = add(1)
b = add(1, b=2)
c = noret()
d = scale([1, 2], k=3)
]], { budget = 1000000 })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "f"), "610")
  eq(gshow(vm, "a") .. "/" .. gshow(vm, "b"), "11/3")
  eq(gshow(vm, "counter"), "2")
  eq(gshow(vm, "c"), "None")
  eq(gshow(vm, "d"), "[3, 6]")
  vm = run("def f(n):\n    return f(n + 1)\nf(0)\n", { budget = 1000000 })
  eq(vm.error, "line 2 in f(): maximum recursion depth exceeded")
  vm = run("def f():\n    wait(3)\n    return tick()\nx = f()\n")
  eq(gshow(vm, "x"), "3")
  vm = run("def f():\n    y = y + 1\nf()\n")
  eq(vm.error, "line 2 in f(): local variable 'y' used before it was assigned")
end)

test("clear()", function()
  local vm = run("output.A = 1\noutput.red.B = 2\noutput.green.C = 3\nclear(output.red)\n")
  eq(vm.outputs.red["virtual:signal-A@normal"], nil)
  eq(vm.outputs.green["virtual:signal-A@normal"], 1)
  eq(vm.outputs.green["virtual:signal-C@normal"], 3)
  eq(vm.out_signals["virtual:signal-B@normal"], nil)
  vm = run("output.A = 1\nclear(output)\nx = [1, 2]\nclear(x)\n")
  eq(next(vm.outputs.green), nil)
  eq(gshow(vm, "x"), "[]")
  assert(compile_err("clear(input)\n"):find("only output can be cleared"))
end)

test("instruction budget counts collection work", function()
  local prog = assert(compiler.compile("x = sorted(range(4000))\ny = 1\n", resolve))
  local vm = vm_mod.new(prog)
  local host = make_host()
  local ticks = 0
  while vm.status == "running" do
    vm_mod.run(vm, host, 32)
    ticks = ticks + 1
  end
  assert(ticks > 100, "sorting 4000 items should take many ticks, took " .. ticks)
end)

-- Control flow ----------------------------------------------------------------

test("if / elif / else", function()
  local src = [[
r = 0
for_x = 5
if for_x < 3:
    r = 1
elif for_x < 10:
    r = 2
else:
    r = 3
]]
  eq(var(run(src), "r"), 2)
end)

test("while with break and continue", function()
  local src = [[
i = 0
total = 0
while True:
    i += 1
    if i > 10:
        break
    if i % 2 == 0:
        continue
    total += i
]]
  local vm = run(src)
  eq(var(vm, "total"), 25)
  eq(var(vm, "i"), 11)
end)

test("nested loops", function()
  local src = [[
n = 0
a = 0
while a < 3:
    b = 0
    while b < 4:
        n += 1
        b += 1
    a += 1
]]
  eq(var(run(src), "n"), 12)
end)

test("single-line suites and comments", function()
  local src = "x = 0  # set\nif True: x = 5\n# trailing comment\n"
  eq(var(run(src), "x"), 5)
end)

test("implicit line joining", function()
  eq(var(run("x = (1 +\n     2 +\n  3)\n"), "x"), 6)
end)

test("reading a variable before it is assigned is an error", function()
  local vm = run("if False:\n    y = 5\nx = y + 1\n")
  eq(vm.error, "line 3: name 'y' is not defined yet")
end)

-- Circuit I/O -----------------------------------------------------------------

test("inputs and outputs", function()
  local src = [[
output["iron-plate"] = input.red["iron-plate"] + 1
output.A = input.green.A * 2
output.B = input.A
output["copper-plate"] = 5
output["copper-plate"] = 0
output.C += 3
output.C += 3
]]
  local vm = run(src, { inputs = {
    red = { ["item:iron-plate"] = 10, ["virtual:signal-A"] = 1 },
    green = { ["virtual:signal-A"] = 4 },
  } })
  eq(vm.outputs.red["item:iron-plate@normal"], 11)
  eq(vm.outputs.red["virtual:signal-A@normal"], 8)
  eq(vm.outputs.red["virtual:signal-B@normal"], 5)
  eq(vm.outputs.red["item:copper-plate@normal"], nil)
  eq(vm.outputs.red["virtual:signal-C@normal"], 6)
  eq(vm.out_signals["virtual:signal-C@normal"].name, "signal-C")
end)


test("whole-wire (vector) operations", function()
  local inputs = {
    red = { ["item:iron-plate"] = 10, ["virtual:signal-A"] = 3 },
    green = { ["item:iron-plate"] = 5, ["item:copper-plate"] = 7 },
  }
  local vm = run("output = input\n", { inputs = inputs })
  eq(vm.outputs.red["item:iron-plate@normal"], 15)
  eq(vm.outputs.red["item:copper-plate@normal"], 7)
  eq(vm.outputs.red["virtual:signal-A@normal"], 3)
  eq(vm.out_signals["item:copper-plate@normal"].name, "copper-plate")

  vm = run("output = input.red - input.green\n", { inputs = inputs })
  eq(vm.outputs.red["item:iron-plate@normal"], 5)
  eq(vm.outputs.red["item:copper-plate@normal"], -7)

  vm = run("output = input.red * 2 + input.green // 2\noutput.A = 0\n", { inputs = inputs })
  eq(vm.outputs.red["item:iron-plate@normal"], 22)
  eq(vm.outputs.red["item:copper-plate@normal"], 3)
  eq(vm.outputs.red["virtual:signal-A@normal"], nil)

  vm = run("output = input.red\noutput -= input.red\n", { inputs = inputs })
  eq(next(vm.outputs.red), nil)

  vm = run("output = 3 * -input.green\noutput += input.red\n", { inputs = inputs })
  eq(vm.outputs.red["item:iron-plate@normal"], -5)
  eq(vm.outputs.red["item:copper-plate@normal"], -21)

  vm = run("output = input.red // 0\n", { inputs = inputs })
  eq(vm.status, "error")
  -- empty wire: no error
  vm = run("output = input.red // 0\n")
  eq(vm.status, "halted")
end)

test("separate red and green outputs", function()
  local inputs = { red = { ["virtual:signal-A"] = 3 }, green = { ["virtual:signal-B"] = 4 } }
  local vm = run([[
output.red.X = 1
output.green.Y = 2
output.Z = 3
output.red.Z += 10
output.red["iron-plate"] = output.green.Y
output.green = input.red * 2
]], { inputs = inputs })
  eq(vm.outputs.red["virtual:signal-X@normal"], 1)
  eq(vm.outputs.red["virtual:signal-Z@normal"], 13)
  eq(vm.outputs.red["item:iron-plate@normal"], 2)
  eq(vm.outputs.red["virtual:signal-Y@normal"], nil)
  eq(vm.outputs.green["virtual:signal-A@normal"], 6)
  eq(vm.outputs.green["virtual:signal-Z@normal"], nil)
  eq(vm.out_signals["virtual:signal-A@normal"].name, "signal-A")
  eq(vm.out_signals["virtual:signal-Y@normal"], nil)
  vm = run("output.A = 5\noutput.green.A = 0\nx = output.A\ny = output.green.A\n")
  eq(var(vm, "x"), 5)
  eq(var(vm, "y"), 0)
  eq(vm.outputs.red["virtual:signal-A@normal"], 5)
  vm = run("output = input\noutput.red = input.green\n", { inputs = inputs })
  eq(vm.outputs.red["virtual:signal-B@normal"], 4)
  eq(vm.outputs.red["virtual:signal-A@normal"], nil)
  eq(vm.outputs.green["virtual:signal-A@normal"], 3)
end)

test("help", function()
  local function help_text(src)
    local vm = run(src .. "\n")
    assert(vm.status == "halted", vm.error)
    for _, l in ipairs(vm.log) do
      assert(#l <= 80, "help line over 80 chars: " .. l)
      assert(not l:find("^\2"), "help has no time stamp: " .. l)
    end
    return table.concat(vm.log, "\n")
  end
  assert(help_text("help()"):find("Macroprocessor help"))
  assert(help_text("help(wait)"):find("wait%(n=1%)"))
  assert(help_text('help("while")'):find("while cond"))
  assert(help_text("help(range)"):find("range%(stop%)"))
  assert(help_text("help(input.red)"):find("Signals arriving"))
  assert(help_text("help(math.sqrt)"):find("math.sqrt"))
  assert(help_text("help(lambda_)"):find("No help"))
  assert(help_text("help(for)"):find("for x in iterable"))
  assert(help_text("help(f)"):find("f%-strings"))
  assert(help_text("help(cls)"):find("clear the console"))
  assert(compile_err("help(1 + 2)\n"):find("help%(%) takes a name"))
  -- every topic fits in 80 columns
  local help = require("script.help")
  for _, t in ipairs({ "input", "output", "clear", "wait", "print", "len", "enumerate", "zip", "int",
      "round", "math", "list", "tuple", "dict", "set", "str", "for", "def", "help", "while", "if",
      "and", "None", "f", "events", "control", "wait_until", "lambda", "sorted", "range", false }) do
    for line in (help.get(t or nil) .. "\n"):gmatch("([^\n]*)\n") do
      line = line:gsub("^\1", "")
      assert(#line <= 78, tostring(t) .. ": " .. line)
      assert(not line:find("^## "), "unconverted heading: " .. line)
    end
  end
  -- every topic's own text fits in 80 columns, without relying on the wrapper
  local topics = help.topics()
  assert(#topics > 50, "help.topics lists every topic")
  table.insert(topics, 1, false)
  for _, t in ipairs(topics) do
    for _, text in ipairs({ help.raw(t or nil), help.get(t or nil) }) do
      for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        local n = #line:gsub("^\1", ""):gsub("[\128-\191]", "")
        assert(n <= 80, tostring(t) .. ": " .. n .. " chars: " .. line)
      end
    end
  end
  for _, t in ipairs({ "class", "nosuchthing", "wait_foo", "on_foo" }) do
    for line in (help.get(t) .. "\n"):gmatch("([^\n]*)\n") do assert(#line <= 80, line) end
  end
  -- headings are marked for the console, and the text is laid out in sections
  assert(help.get("events"):find("^\1Event waits\n"))
  assert(help.get("events"):find("\n\n\1Options\n"))
  assert(help.get("wait_until"):find("\1Cost\n"))
  -- the wrapper breaks long lines at spaces
  help.WIDTH = 20
  local w = help.get("while")
  help.WIDTH = 80
  for line in (w .. "\n"):gmatch("([^\n]*)\n") do assert(#line <= 20 or not line:find(" ", 3), line) end
end)

test("f-strings", function()
  eq(expr_val('f"a{1+2}b"'), "a3b")
  eq(expr_val([[f"{'x'!r} {'x'} {'x'!s}"]]), "'x' x x")
  eq(expr_val('f"{{}} {{x}}"'), "{} {x}")
  eq(expr_val('f"{3.14159:.2f}|{7:>4}|{7:<4}|{7:^5}|{7:04}|{-7:05}"'), "3.14|   7|7   |  7  |0007|-0007")
  eq(expr_val('f"{1234567:,}|{1234567:_}|{255:x}|{255:#X}|{5:b}|{8:#o}"'), "1,234,567|1_234_567|ff|0XFF|101|0o10")
  eq(expr_val('f"{5:+}|{-5:+}|{5: }|{0.25:.1%}|{1234.5:e}|{0.0001:g}"'), "+5|-5| 5|25.0%|1.234500e+03|0.0001")
  eq(expr_val('f"{\'ab\':*^6}|{\'abcdef\':.3}|{\'ab\':>4}"'), "**ab**|abc|  ab")
  eq(expr_val('f"{2.5}|{True}|{None}|{[1, \'a\']}"'), "2.5|True|None|[1, 'a']")
  eq(expr_val('f"{3.14159:{8}.{3}f}"'), "   3.142")
  eq(expr_val('f"{1234.5:,.1f}|{2.0:g}|{1e20:.3g}|{65:c}"'), "1,234.5|2|1e+20|A")
  local vm = run('x = 5\ny = "hi"\nd = {"k": 2}\ns = f"{x=} {y=} {d[\'k\'] * 2} {x if x > 3 else 0}"\n')
  eq(var(vm, "s"), "x=5 y='hi' 4 5")
  -- implicit concatenation with plain strings
  vm = run('x = 1\ns = "a" f"{x}" \'b\'\n')
  eq(var(vm, "s"), "a1b")
  eq(expr_val('format(3.5, ".3f")'), "3.500")
  eq(expr_val('format(42)'), "42")
  eq(expr_val('"{} and {:>3} {name} {0!r}".format("a", 7, name="n")'), "a and   7 n 'a'")
  eq(expr_val('"{{}}{}".format(1)'), "{}1")
  -- errors
  assert(compile_err('x = f"{}"\n'):find("empty expression"))
  assert(compile_err('x = f"{x"\n'):find("expecting '}'"))
  assert(compile_err('x = f"a}"\n'):find("single '}'"))
  assert(compile_err('x = f"{1 +}"\n'):find("in f%-string"))
  local e = compile_err('y = 1\nx = f"{y!z}"\n')
  assert(e:find("^2:"), e)
  vm = run('x = f"{1:d.2}"\n')
  eq(vm.status, "error")
  vm = run('x = f"{1.5:d}"\n')
  assert(vm.error:find("unknown format code"), vm.error)
  assert(compile_err('x = f"{undefined_name}"\n'):find("never assigned"))
end)

test("console time stamps", function()
  eq(vm_mod.stamp(0), "\2[0]")
  eq(vm_mod.stamp(1234), "\2[1234]")
  eq(vm_mod.game_time(0), "[00:00:00]")
  eq(vm_mod.game_time(59), "[00:00:00]")
  eq(vm_mod.game_time(60), "[00:00:01]")
  eq(vm_mod.game_time(60 * 3723), "[01:02:03]")
  eq(vm_mod.game_time(60 * (123 * 3600 + 4 * 60 + 5) + 30), "[123:04:05]")
  eq(vm_mod.game_time(4294967295), "[19884:06:28]")
  local line = vm_mod.stamp(60 * 3723) .. " hello"
  eq(vm_mod.show_line(line, "game-time"), "[01:02:03] hello")
  eq(vm_mod.show_line(line, "ticks"), "[223380] hello")
  -- unstamped lines (help, echoed input, print(end=...) continuations) stay as they are
  eq(vm_mod.show_line("[5] x", "game-time"), "[5] x")
  eq(vm_mod.show_line(">>> 1", "ticks"), ">>> 1")
  -- the console shows each player's choice, and redraws when it changes
  local gui = require("script.gui")
  _G.storage = { console_follow = {} }
  _G.game = { tick = 0 }
  local function pane()
    local p = { children = {}, tags = {} }
    function p.add(spec)
      local el = { caption = spec.caption }
      function el.destroy() for i, c in ipairs(p.children) do if c == el then table.remove(p.children, i) end end end
      p.children[#p.children + 1] = el
      return el
    end
    function p.clear() p.children = {} end
    return p
  end
  local setting = { value = "game-time" }
  local player = { index = 1, mod_settings = { ["macroprocessor-console-time"] = setting } }
  local lines = { line, seq = 1 }
  local p = pane()
  gui.render_console(player, p, lines)
  eq(p.children[1].caption, "[01:02:03] hello")
  setting.value = "ticks"
  gui.render_console(player, p, lines)
  eq(#p.children, 1)
  eq(p.children[1].caption, "[223380] hello")
  -- consoles from older saves get the marker on their stamped lines only
  local old = { "[12] a", ">>> 1", "\2[3] b", "[x] c" }
  vm_mod.mark_old_stamps(old)
  eq(table.concat(old, "|"), "\2[12] a|>>> 1|\2[3] b|[x] c")
  -- no setting (tests, or before settings load): game time
  eq(gui.time_mode({ index = 2 }), "game-time")
end)

test("editor fits 80 columns", function()
  local gui = require("script.gui")
  eq(gui.COLUMNS, 80)
  local f = io.open("prototypes/gui.lua")
  local src = f:read("*a")
  f:close()
  eq(tonumber(src:match("local VIEW_W = (%d+)")), gui.VIEW_W)
  local _, n = src:gsub("width = VIEW_W,", "")
  eq(n, 3) -- editor, console and prompt
end)

test("console pane appends only new lines", function()
  local gui = require("script.gui")
  _G.storage = { console_follow = {} }
  _G.game = { tick = 0 }
  local pane = { children = {}, tags = {} }
  function pane.add(spec)
    local el = { caption = spec.caption }
    function el.destroy()
      for i, c in ipairs(pane.children) do if c == el then table.remove(pane.children, i) break end end
    end
    pane.children[#pane.children + 1] = el
    return el
  end
  function pane.clear() pane.children = {} end
  local player = { index = 1 }
  local function captions()
    local t = {}
    for i, c in ipairs(pane.children) do t[i] = c.caption end
    return table.concat(t, "|")
  end
  local lines = {}
  vm_mod.append(lines, "a")
  vm_mod.append(lines, "")
  gui.render_console(player, pane, lines)
  eq(captions(), "a| ")
  local first = pane.children[1]
  vm_mod.append(lines, "b")
  gui.render_console(player, pane, lines)
  eq(captions(), "a| |b")
  assert(pane.children[1] == first, "existing labels are kept")
  local old = vm_mod.LOG_LINES
  vm_mod.LOG_LINES = 3
  vm_mod.append(lines, "c")
  vm_mod.append(lines, "d")
  gui.render_console(player, pane, lines)
  eq(captions(), "b|c|d")
  vm_mod.LOG_LINES = old
  vm_mod.clear_log(lines)
  vm_mod.append(lines, "e")
  gui.render_console(player, pane, lines)
  eq(captions(), "e")
  _G.storage, _G.game = nil, nil
end)

test("review: hangs, recursion and size limits", function()
  -- self-referencing containers print and compare without crashing
  local vm = run("a = []\na.append(a)\nprint(a)\nb = a == a\nd = {}\nd['x'] = d\nprint(d)\n")
  eq(vm.status, "halted", vm.error)
  eq(vm.log[1], "\2[0] [[...]]")
  eq(vm.log[2], "\2[0] {'x': {...}}")
  -- two different self-referencing lists: error, not a Lua stack overflow
  vm = run("a = []\na.append(a)\nb = []\nb.append(b)\nc = a == b\n")
  eq(vm.status, "error")
  assert(vm.error:find("nesting depth"), vm.error)
  -- a Lua error inside a builtin becomes a program error
  vm = run("x = math.isclose(None, 1)\n")
  eq(vm.status, "error")
  -- string building is capped and charged
  vm = run('s = "x" * 100000\nt = s + "y"\n')
  assert(vm.error:find("string too large"), vm.error)
  vm = run('s = "x" * 10000\nt = s.replace("x", s)\n')
  assert(vm.error:find("string too large"), vm.error)
  vm = run('s = "x" * 10000\nt = (s * 5).join(["a"] * 10)\n')
  assert(vm.error:find("string too large"), vm.error)
  vm = run('t = sum(["a", "b"], "")\n')
  assert(vm.error:find("join"), vm.error)
  vm = run('a = [0] * 100000\nb = a + a\n')
  assert(vm.error:find("too long"), vm.error)
  vm = run('a = [0] * 100000\na.insert(0, 1)\n')
  assert(vm.error:find("too long"), vm.error)
  -- big work spreads over ticks instead of running in one
  local _, host = run('a = [[i] for i in range(20000)]\nb = [[i] for i in range(20000)]\nc = a == b\nhalt()\n', { budget = 64, ticks = 100000 })
  assert(host.now > 300, "deep compare should cost steps, took " .. host.now .. " ticks")
  _, host = run('a = list(range(50000))\ns = str(a)\nhalt()\n', { budget = 64, ticks = 100000 })
  assert(host.now > 100, "str() of a big list should cost steps, took " .. host.now .. " ticks")
  -- one step can't do unbounded work
  -- (rows shared, so the lists hold little memory but compare 300,000 elements)
  vm = run('r = [0] * 1000\ns = [0] * 1000\na = [r] * 300\nb = [s] * 300\nc = a == b\n', { ticks = 200000 })
  assert(vm.error and vm.error:find("operation too large"), tostring(vm.error))
  -- str() output is capped
  vm = run('s = str(list(range(50000)))\nn = len(s)\n', { ticks = 100000 })
  eq(var(vm, "n"), 100003)
  -- long error messages are cut
  vm = run('d = {}\nx = d["k" * 3000]\n')
  assert(#vm.error <= 520, #vm.error)
  -- console lines are cut
  vm = run('print("x" * 5000)\n')
  eq(#vm.log[1], vm_mod.MAX_LINE + 3)
  -- deeply nested source is a compile error
  assert(compile_err("x = " .. string.rep("(", 500) .. "1" .. string.rep(")", 500) .. "\n"):find("nested too deeply"))
  assert(compile_err("x = " .. string.rep("-", 500) .. "1\n"):find("nested too deeply"))
end)

test("review: semantics", function()
  eq(show('{"a": 1}.get("x", False)'), "False")
  eq(show('{"a": 1}.get("x")'), "None")
  local vm = run('d = {}\nr = d.setdefault("y", False)\n')
  eq(gshow(vm, "d"), "{'y': False}")
  -- defaults see top-level names, not the caller's locals
  vm = run("y = 1\ndef f(x=y):\n    return x\ndef g():\n    y = 99\n    return f()\nr = g()\n")
  eq(var(vm, "r"), 1)
  -- += changes lists / sets / dicts in place
  vm = run("a = [1]\nb = a\na += [2]\na += (3,)\ns = {1}\nt = s\ns |= {2}\nd = {'k': 1}\ne = d\nd |= {'j': 2}\nn = 5\nm = n\nn += 1\n")
  eq(gshow(vm, "b"), "[1, 2, 3]")
  eq(gshow(vm, "t"), "{1, 2}")
  eq(gshow(vm, "e"), "{'k': 1, 'j': 2}")
  eq(var(vm, "m"), 5)
  vm = run("a = [[1]]\na[0] += [2]\n")
  eq(gshow(vm, "a"), "[[1, 2]]")
  -- escapes
  eq(expr_val([["a\qb"]]), "a\\qb")
  eq(expr_val([["\x41\r"]]), "A\r")
  eq(show([["x\ry"]]), [['x\ry']])
  -- math edge cases
  eq(expr_val("math.gcd(-2147483648, 0)"), -2147483648)
  local e = run('x = math.isnan("abc")\n')
  eq(e.status, "error")
  eq(show("5.0 % math.inf"), "5.0")
  eq(show("-5.0 % math.inf"), "inf")
  eq(show("5.0 % -math.inf"), "-inf")
  eq(show("{1, 2} < {1, 2, 3}"), "True")
  eq(show("{1, 2} < {1, 2}"), "False")
  eq(show("{1, 2, 3} > {1}"), "True")
  -- print end= and sep=
  vm = run('print("a", end="")\nprint("b", "c", sep="-")\nprint("x", end="!\\n")\nprint("y")\n')
  eq(vm.log[1], "\2[0] ab-c")
  eq(vm.log[2], "\2[0] x!")
  eq(vm.log[3], "\2[0] y")
end)

test("printing wires", function()
  local vm = run("print(input.red)\nprint(input)\noutput.red.A = 3\noutput.green['iron-plate'] = 2\nprint(output.red, output.green)\ns = f'{input.red}'\n",
    { inputs = { red = { ["virtual:signal-B"] = 5, ["item:iron-plate"] = 7 } } })
  eq(vm.status, "halted", vm.error)
  eq(vm.log[1], "\2[0] {'iron-plate': 7, 'signal-B': 5}")
  eq(vm.log[3], "\2[0] {'signal-A': 3} {'iron-plate': 2}")
  eq(var(vm, "s"), "{'iron-plate': 7, 'signal-B': 5}")
end)

test("cls clears the console", function()
  local vm = run('print(1)\nprint(2)\ncls()\nprint(3)\n')
  eq(#vm.log, 1)
  eq(vm.log[1], "\2[0] 3")
end)

test("print logs", function()
  local vm = run("print(1, -2, 3)\nprint()\n")
  eq(vm.log[1], "\2[0] 1 -2 3")
  eq(vm.log[2], "\2[0] ")
  vm = run("print('a', 1, \"b c\")\n")
  eq(vm.log[1], "\2[0] a 1 b c")
end)

test("log keeps last 200 lines", function()
  local vm = run("i = 0\nwhile i < 260:\n    print(i)\n    i += 1\n")
  eq(#vm.log, 200)
  eq(vm.log[200], "\2[0] 259")
end)

-- Save / load -------------------------------------------------------------------

local function serialize(v)
  local t = type(v)
  if t == "number" then return string.format("%.17g", v) end
  if t == "string" then return string.format("%q", v) end
  if t == "boolean" or t == "nil" then return tostring(v) end
  assert(t == "table", "non-serializable value in VM state: " .. t)
  local parts = {}
  for k, val in pairs(v) do
    parts[#parts + 1] = "[" .. serialize(k) .. "]=" .. serialize(val)
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

test("state survives serialize/deserialize mid-program", function()
  local src = "i = 0\ns = 0\nwhile i < 50:\n    s += i\n    i += 1\n    wait()\noutput.S = s\n"
  local prog = assert(compiler.compile(src, resolve))
  local vm = vm_mod.new(prog)
  local host = make_host()
  for t = 0, 20 do
    host.now = t
    vm_mod.wake(vm, t)
    vm_mod.run(vm, host, 7)
  end
  local restored = load("return " .. serialize(vm))()
  for t = 21, 200 do
    host.now = t
    vm_mod.wake(restored, t)
    vm_mod.run(restored, host, 7)
  end
  eq(restored.status, "halted")
  eq(restored.outputs.red["virtual:signal-S@normal"], 1225)
end)

test("state survives save/load inside a function, for loop and collections", function()
  local src = [[
def work(n):
    acc = {}
    for i in range(n):
        acc[str(i)] = [i, i / 2]
        wait()
    return acc
r = work(30)
output.S = len(r) + r["29"][1]
]]
  local prog = assert(compiler.compile(src, resolve))
  local vm = vm_mod.new(prog)
  local host = make_host()
  for t = 0, 10 do host.now = t; vm_mod.wake(vm, t); vm_mod.run(vm, host, 5) end
  local restored = load("return " .. serialize(vm))()
  for t = 11, 300 do host.now = t; vm_mod.wake(restored, t); vm_mod.run(restored, host, 5) end
  eq(restored.status, "halted", restored.error)
  eq(restored.outputs.red["virtual:signal-S@normal"], 44)
end)

-- Errors ------------------------------------------------------------------------

test("event waits", function()
  local function logged(vm)
    local out = {}
    for _, l in ipairs(vm.log) do out[#out + 1] = (l:gsub("^\2%[%d+%] ", "")) end
    return out
  end
  -- threshold already true returns at once with (sig, v)
  local vm = run('r = wait_gt("iron-plate", 5)\nprint(r)\nprint(tick())', { inputs = { red = { ["item:iron-plate"] = 9 } } })
  local l = logged(vm)
  assert(l[1] == "('iron-plate', 9)", l[1])
  assert(l[2] == "0", l[2])
  -- waits until the input rises; checks cost no steps
  vm = run('sig, v = wait_gt("signal-A", 10)\nprint(sig, v, tick())', {
    on_tick = function(t, h) h.red["virtual:signal-A"] = t end, budget = 3 })
  l = logged(vm)
  assert(l[1] == "signal-A 11 12", l[1])
  -- timeout returns None
  vm = run('print(wait_eq("signal-A", 3, timeout=20), tick())')
  l = logged(vm)
  assert(l[1] == "None 20", l[1])
  -- wait_lt / wait_neq on one wire
  vm = run('print(wait_lt(input.green.A, 0))\nprint(wait_neq("signal-A", 0, input.red))', {
    on_tick = function(t, h) if t == 5 then h.green["virtual:signal-A"] = -2 end if t == 8 then h.red["virtual:signal-A"] = 4 end end })
  l = logged(vm)
  assert(l[1] == "('signal-A', -2)" and l[2] == "('signal-A', 4)", l[1] .. " / " .. tostring(l[2]))
  -- wait_signal fires on a change, even to 0
  vm = run('print(wait_signal("signal-A"), tick())', { inputs = { red = { ["virtual:signal-A"] = 7 } },
    on_tick = function(t, h) if t == 4 then h.red["virtual:signal-A"] = nil end end })
  assert(logged(vm)[1] == "('signal-A', 0) 4", logged(vm)[1])
  -- wait_change lists every changed signal
  vm = run('print(wait_change(wire=input.red))', { inputs = { red = { ["virtual:signal-A"] = 1 } },
    on_tick = function(t, h) if t == 3 then h.red["virtual:signal-A"] = 2; h.red["virtual:signal-B"] = 5 end end })
  assert(logged(vm)[1] == "[('signal-A', 2), ('signal-B', 5)]", logged(vm)[1])
  -- wait_any returns the first non-zero one
  vm = run('print(wait_any("signal-A", "signal-B", "signal-C"))', {
    on_tick = function(t, h) if t == 6 then h.red["virtual:signal-B"] = 3 end end })
  assert(logged(vm)[1] == "('signal-B', 3)", logged(vm)[1])
  -- wait_power: no power info -> True at once
  vm = run('print(wait_power())')
  assert(logged(vm)[1] == "True", logged(vm)[1])
  -- dynamic names and save/load while waiting
  local prog = assert(compiler.compile('n = "signal-A"\nr = wait_gt(n, 2)\nprint(r)', resolve))
  vm = vm_mod.new(prog)
  local h = make_host()
  for t = 0, 3 do h.now = t; vm_mod.wake(vm, t, h); if vm.status == "running" then vm_mod.run(vm, h, 100) end end
  assert(vm.status == "waiting" and vm.wait)
  assert(vm_mod.describe_wait(vm.wait) == "signal-A > 2", vm_mod.describe_wait(vm.wait))
  local restored = load("return " .. serialize(vm))()
  h.red["virtual:signal-A"] = 3
  h.now = 4; vm_mod.wake(restored, 4, h); vm_mod.run(restored, h, 100)
  assert(restored.log[1]:find("('signal-A', 3)", 1, true), restored.log[1])
  -- errors
  local function cerr(src, pat)
    local p, e = compiler.compile(src, resolve)
    assert(not p and e:find(pat), tostring(e))
  end
  cerr('wait_gt("signal-A")', "a signal name and a value")
  cerr('wait_any()', "at least one")
  cerr('wait_gt(output.A, 1)', "input signals")
  cerr('wait_gt(input.red.A, 1, wire=input.green)', "same wire")
  cerr('wait_gt("signal-A", 1, wire=5)', "wire must be")
  cerr('wait_gt = 3', "built%-in")
  vm = run('wait_gt("bogus", 1)')
  assert(vm.status == "error" and vm.error:find("unknown signal"), vm.error)
  vm = run('wait_gt("signal-A", "x")')
  assert(vm.status == "error" and vm.error:find("must be a number"), vm.error)
end)

test("lambdas and functions as values", function()
  local function out(src)
    local vm = run(src)
    assert(vm.status == "halted", tostring(vm.error))
    local l = {}
    for _, line in ipairs(vm.log) do l[#l + 1] = (line:gsub("^\2%[%d+%] ", "")) end
    return table.concat(l, "\n")
  end
  eq(out("sq = lambda x: x * x\nprint(sq(5), (lambda: 7)(), sq, len)"), "25 7 <function <lambda>> <built-in function len>")
  eq(out("def add(a, b=10):\n    return a + b\nf = add\nprint(f(1), f(1, 2), f == add)"), "11 3 True")
  eq(out("def make(n):\n    return lambda x: x + n\nfs = [make(i) for i in range(3)]\nprint([g(10) for g in fs])"), "[10, 11, 12]")
  eq(out("fact = lambda n: 1 if n <= 1 else n * fact(n - 1)\nprint(fact(6))"), "720")
  eq(out("ops = {'+': lambda a, b: a + b}\nprint(ops['+'](2, 3), [abs, len][1]('xy'))"), "5 2")
  -- key=
  eq(out("w = ['pear', 'fig', 'banana']\nprint(sorted(w, key=len), sorted(w, key=len, reverse=True))"),
    "['fig', 'pear', 'banana'] ['banana', 'pear', 'fig']")
  eq(out("print(min(['pear', 'fig'], key=len), max(3, -7, 5, key=abs), max([], key=len, default=0))"), "fig -7 0")
  eq(out("print(sorted([(1, 'b'), (0, 'a'), (2, 'a')], key=lambda p: p[1]), sorted([3, 1], key=None))"),
    "[(0, 'a'), (2, 'a'), (1, 'b')] [1, 3]")
  eq(out("def f():\n    m = 3\n    return sorted([5, 1, 4], key=lambda v: (v % m, v))\nprint(f())"), "[1, 4, 5]")
  -- wait_until
  local vm = run("r = wait_until(lambda: input.red.A > 4)\nprint(r, tick())\nprint(wait_until(lambda: False, timeout=5), tick())",
    { on_tick = function(t, h) h.red["virtual:signal-A"] = t end })
  eq(vm.log[1], "\2[5] True 5")
  eq(vm.log[2], "\2[10] None 10")
  -- predicate value is returned; a wait_until survives save/load
  local prog = assert(compiler.compile("def f(lim):\n    return wait_until(lambda: input.red.A >= lim and input.red.A)\nprint(f(3))", resolve))
  vm = vm_mod.new(prog)
  local h = make_host()
  for t = 0, 2 do h.now = t; h.red["virtual:signal-A"] = t; vm_mod.wake(vm, t, h); if vm.status == "running" then vm_mod.run(vm, h, 1000) end end
  assert(vm.status == "waiting" and vm.until_wait)
  local restored = load("return " .. serialize(vm))()
  h.now = 3; h.red["virtual:signal-A"] = 3; vm_mod.wake(restored, 3, h); vm_mod.run(restored, h, 1000)
  eq(restored.log[1], "\2[3] 3")
  -- errors
  vm = run("wait_until(input.A > 1)")
  assert(vm.status == "error" and vm.error:find("needs a function"), vm.error)
  vm = run("x = 5\nx()")
  assert(vm.status == "error" and vm.error:find("'int' object is not callable"), vm.error)
  vm = run("f = lambda a: a\nf()")
  assert(vm.status == "error" and vm.error:find("missing argument .a."), vm.error)
  vm = run("sorted([1], key=5)")
  assert(vm.status == "error" and vm.error:find("key must be a function"), vm.error)
end)

test("runtime errors halt with line number", function()
  local vm = run("x = 0\ny = 5 // x\n")
  eq(vm.status, "error")
  eq(vm.error, "line 2: division by zero")
  vm = run("wait(0)\n")
  eq(vm.status, "error")
  vm = run("x = 1 << 40\n")
  eq(vm.status, "error")
  eq(show("2 ** -1"), "0.5")
  eq(run("x = 'a' + 1\n").error, "line 1: unsupported operand type(s) for +: 'str' and 'int'")
  eq(run("x = [1] < 'a'\n").error, "line 1: '<' not supported between 'list' and 'str'")
  eq(run("a, b = [1, 2, 3]\n").error, "line 1: too many values to unpack (expected 2)")
  eq(run("output.A = 'x'\n").error, "line 1: signal values must be numbers, got str")
  eq(run("n = 'bo' + 'gus'\nx = input[n]\n").error, "line 2: unknown signal 'bogus'")
end)

test("compile errors", function()
  eq(compile_err("x = y\n"), "1:5: name 'y' is never assigned")
  eq(compile_err("input.red.A = 1\n"), "1:13: cannot assign to 'input.red', only to output")
  eq(compile_err("break\n"), "1:1: 'break' outside of a loop")
  eq(compile_err("return 1\n"), "1:1: 'return' outside of a function")
  eq(compile_err("x = foo(1)\n"), "1:5: unknown function 'foo'")
  eq(compile_err("x = wait\n"), "1:5: 'wait' can't be used as a value; call it with wait(...)")
  eq(compile_err("f = lambda x: x\nf(x=1)\n"), "2:3: keyword arguments can't be used when calling a function value")
  eq(compile_err("output[\"bogus\"] = 1\n"), "1:1: unknown signal 'bogus'")
  eq(compile_err("if x\n    y = 1\n"), "1:5: expected ':', got end of line")
  eq(compile_err("if 1:\ny = 1\n"), "2:1: expected an indented block")
  eq(compile_err("x = 1\n  y = 2\n"), "2:1: unexpected indent")
  eq(compile_err("if 1:\n    x = 1\n  y = 2\n"), "3:1: unindent does not match any outer indentation level")
  eq(compile_err("if 1:\n\tx = 1\n    y = 1\n"), "3:1: indentation mixes tabs and spaces")
  eq(compile_err("x = (1\n"), "1:1: unclosed bracket at end of program")
  eq(compile_err("x = 'abc\n"), "1:5: unterminated string")
  eq(compile_err("wait = 1\n"), "1:1: 'wait' is a built-in function; call it with wait(...)")
  eq(compile_err("x = 1.5.2\n"), "1:5: invalid number literal")
  eq(compile_err("x = 99999999999\n"), "1:5: integer literal too large: 99999999999")
  eq(compile_err("class A:\n    pass\n"), "1:1: classes is not supported")
  eq(compile_err("def f(a, a):\n    pass\n"), "1:10: duplicate parameter 'a'")
  eq(compile_err("def f(a):\n    pass\nf()\n"), "3:1: f() missing argument 'a'")
  eq(compile_err("def f(a):\n    pass\nf(1, 2)\n"), "3:1: f() takes 1 argument(s), got 2")
  eq(compile_err("x = math.nope(1)\n"), "1:10: math has no function 'nope'")
  eq(compile_err("if 1:\n    def f():\n        pass\n"), "2:5: functions can only be defined at the top level")
end)

test("example program from spec", function()
  local src = [[
# Keep a chest topped up: request plates when below 200.
threshold = 200
while True:
    have = input["iron-plate"]
    if have < threshold:
        output.R = threshold - have
    elif have > threshold * 2:
        output.R = 0
        print("overfull", have)
    else:
        output.R = 0
    wait()
]]
  local vm = run(src, { ticks = 3, inputs = { red = { ["item:iron-plate"] = 50 } } })
  eq(vm.outputs.red["virtual:signal-R@normal"], 150)
  eq(vm.status, "waiting")
  vm = run(src, { ticks = 0, inputs = { red = { ["item:iron-plate"] = 500 } } })
  eq(vm.log[1], "\2[0] overfull 500")
end)

-- Editor helpers ------------------------------------------------------------------

test("editor auto-indent, tabs and smart backspace", function()
  local gui = require("script.gui")
  local t, c = gui.edit_assist("while True:", "while True:\n")
  eq(t, "while True:\n    ")
  eq(c, 16)
  t, c = gui.edit_assist("    x = 1", "    x = 1\n")
  eq(t, "    x = 1\n    ")
  t, c = gui.edit_assist("if a:  # c\nz", "if a:  # c\n\nz")
  eq(t, "if a:  # c\n    \nz")
  eq(c, 15)
  eq(gui.edit_assist("x = 1", "x = 1\n"), nil)
  t, c = gui.edit_assist("a\nb", "a\n\tb")
  eq(t, "a\n    b")
  eq(c, 6)
  t, c = gui.edit_assist("x:\n        y", "x:\n       y")
  eq(t, "x:\n    y")
  eq(c, 7)
  t, c = gui.edit_assist("x:\n      y", "x:\n     y")
  eq(t, "x:\n    y")
  eq(gui.edit_assist("x = 1 ", "x = 1"), nil)
  -- indent width 2 (per-player setting)
  t, c = gui.edit_assist("while True:", "while True:\n", 2)
  eq(t, "while True:\n  ")
  t = gui.edit_assist("a\nb", "a\n\tb", 2)
  eq(t, "a\n  b")
  t = gui.edit_assist("x:\n    y", "x:\n   y", 2) -- Backspace: back to the indent stop at 2
  eq(t, "x:\n  y")
end)

test("1.2.1 review fixes", function()
  local function lines(vm)
    local l = {}
    for _, line in ipairs(vm.log) do l[#l + 1] = (line:gsub("^\2%[%d+%] ", "")) end
    return table.concat(l, "\n")
  end
  -- wait_until's timeout holds while f() is blocked in another wait or runs past the budget
  local vm = run("def p():\n    wait_gt('signal-A', 0)\n    return True\nprint(wait_until(p, timeout=3), tick())\nprint('after')")
  eq(vm.status, "halted", vm.error)
  eq(lines(vm), "None 3\nafter")
  vm = run("def p():\n    s = 0\n    for i in range(1000):\n        s += i\n    return True\n"
    .. "x = [1, 2]\nprint(wait_until(p, timeout=5), tick(), x)", { budget = 20 })
  eq(lines(vm), "None 5 [1, 2]")
  -- nested: the outer timeout unwinds the inner wait_until too
  vm = run("def inner():\n    return wait_until(lambda: False)\nprint(wait_until(inner, timeout=4), tick())")
  eq(lines(vm), "None 4")
  -- a parked wait_until still gets its last check on the deadline tick
  vm = run("print(wait_until(lambda: tick() >= 3 and 'ok', timeout=3), tick())")
  eq(lines(vm), "ok 3")
  -- survives save/load while being unwound
  local prog = assert(compiler.compile("def p():\n    wait(100)\n    return 1\nprint(wait_until(p, timeout=7), tick())", resolve))
  local host = make_host()
  local v = vm_mod.new(prog)
  local function deepcopy(x, seen)
    if type(x) ~= "table" then return x end
    seen = seen or {}
    if seen[x] then return seen[x] end
    local r = {}
    seen[x] = r
    for k, val in pairs(x) do r[deepcopy(k, seen)] = deepcopy(val, seen) end
    return r
  end
  for t = 0, 20 do
    host.now = t
    vm_mod.wake(v, t, host, 50)
    if v.status == "running" then vm_mod.run(v, host, 50) end
    v = deepcopy(v)
  end
  eq(lines(v), "None 7")

  -- timeout=0 checks once without yielding, for every wait
  eq(lines(run("print(wait_change(timeout=0), tick())")), "None 0")
  eq(lines(run("print(wait_signal('signal-A', timeout=0), wait_until(lambda: 0, timeout=0), tick())")), "None None 0")
  eq(lines(run("print(wait_gt('signal-A', 5, timeout=0))", { inputs = { red = { ["virtual:signal-A"] = 9 } } })),
    "('signal-A', 9)")

  -- wait_any takes a trailing wire like the other waits
  vm = run("print(wait_any('signal-A', 'signal-B', input.red, timeout=2))\nprint(wait_any('signal-A', input.green))",
    { inputs = { green = { ["virtual:signal-A"] = 5 } } })
  eq(lines(vm), "None\n('signal-A', 5)")

  -- a lambda reading a def local that had no value when it was made says why
  vm = run("def g():\n    f = lambda n: f(n - 1)\n    return f(3)\ng()")
  eq(vm.status, "error")
  assert(vm.error:find("had no value yet when this lambda was made"), vm.error)

  -- describe_wait uses the namer it is given
  prog = assert(compiler.compile("wait_gt('signal-A', 3)", resolve))
  v = vm_mod.new(prog)
  vm_mod.run(v, make_host(), 100)
  eq(vm_mod.describe_wait(v.wait, function() return "A!" end), "A! > 3")
  eq(vm_mod.describe_wait(v.wait), "signal-A > 3")

  -- an error raised while checking a wait stops the program with its message
  prog = assert(compiler.compile("x = 1\nwait_change()", resolve))
  v = vm_mod.new(prog)
  host = make_host()
  vm_mod.run(v, host, 100)
  host.read_all = function() error({ vm_error = "boom" }, 0) end
  vm_mod.wake(v, 1, host, 100)
  eq(v.status, "error")
  eq(v.error, "line 2: boom")

  -- wait_change pays for big wires out of the tick budget: checks get rarer, never free
  prog = assert(compiler.compile("print(wait_change(), tick())", resolve))
  v = vm_mod.new(prog)
  host = make_host()
  for i = 1, 400 do host.red["item:x" .. i] = i end
  local reads = 0
  local read_all = host.read_all
  host.read_all = function(w) reads = reads + 1 return read_all(w) end
  vm_mod.run(v, host, 20)
  reads = 0
  for t = 1, 20 do
    host.now = t
    vm_mod.wake(v, t, host, 20)
  end
  eq(v.status, "waiting")
  assert(reads >= 3 and reads <= 5, "reads " .. reads) -- 100 steps a check, 20 a tick
  host.red["item:x1"] = 0
  for t = 21, 30 do
    host.now = t
    vm_mod.wake(v, t, host, 20)
    if v.status == "running" then vm_mod.run(v, host, 20) end
  end
  eq(v.status, "halted", v.error)
end)

test("ANY_SIGNAL in event waits", function()
  local function lines(vm)
    local l = {}
    for _, line in ipairs(vm.log) do l[#l + 1] = (line:gsub("^\2%[%d+%] ", "")) end
    return table.concat(l, "\n")
  end
  -- first signal on the wire, in iteration order (type, then name)
  local vm = run("print(wait_neq(ANY_SIGNAL, 0, input.red), tick())", { on_tick = function(t, h)
    if t == 3 then h.red["virtual:signal-A"] = 2; h.red["item:iron-plate"] = 4; h.green["item:coal"] = 1 end
  end })
  eq(lines(vm), "('iron-plate', 4) 3")
  vm = run("print(wait_gt(ANY_SIGNAL, 10), tick())", { inputs = { red = { ["item:a"] = 3 } },
    on_tick = function(t, h) if t == 5 then h.green["item:b"] = 20 end end })
  eq(lines(vm), "('b', 20) 5")
  eq(lines(run("print(wait_eq(ANY_SIGNAL, 7))", { inputs = { green = { ["item:z"] = 7, ["item:y"] = 7 } } })), "('y', 7)")
  -- wait_signal(ANY_SIGNAL): the first signal that changed, also to 0
  vm = run("print(wait_signal(ANY_SIGNAL), tick())", { inputs = { red = { ["item:a"] = 3 } },
    on_tick = function(t, h) if t == 4 then h.red["item:a"] = nil end end })
  eq(lines(vm), "('a', 0) 4")
  eq(lines(run("print(wait_any(ANY_SIGNAL, timeout=3), wait_lt('signal-anything', 0, timeout=0))")), "None None")
  vm = run("wait_eq(ANY_SIGNAL, 0)")
  eq(vm.status, "error")
  assert(vm.error:find("never fires"), vm.error)
  -- ANY_SIGNAL is an ordinary name if the program assigns it
  eq(lines(run("ANY_SIGNAL = 5\nprint(ANY_SIGNAL)")), "5")
  local prog = assert(compiler.compile("wait_gt(ANY_SIGNAL, 3)", resolve))
  local v = vm_mod.new(prog)
  vm_mod.run(v, make_host(), 100)
  eq(vm_mod.describe_wait(v.wait), "ANY_SIGNAL > 3")

  -- EVERY_SIGNAL: all signals pass; the whole wire comes back
  vm = run("print(wait_gt(EVERY_SIGNAL, 0, input.red), tick())", { inputs = { red = { ["item:a"] = 3, ["item:b"] = -1 } },
    on_tick = function(t, h) if t == 4 then h.red["item:b"] = 2 end end })
  eq(lines(vm), "[('a', 3), ('b', 2)] 4")
  -- vacuously true on an empty wire (like vanilla Everything): wait for the wire to empty
  vm = run("print(wait_eq(EVERY_SIGNAL, 0), tick())", { inputs = { green = { ["item:a"] = 3 } },
    on_tick = function(t, h) if t == 6 then h.green["item:a"] = nil end end })
  eq(lines(vm), "[] 6")
  eq(lines(run("print(wait_gt('signal-everything', 0, timeout=2) is None)", { inputs = { red = { ["item:a"] = -3 } } })), "True")
  vm = run("wait_signal(EVERY_SIGNAL)")
  eq(vm.status, "error")
  assert(vm.error:find("EVERY_SIGNAL works with"), vm.error)
  vm = run("wait_any('A', EVERY_SIGNAL)")
  assert(vm.error:find("EVERY_SIGNAL works with"), vm.error)
  -- wait_empty / wait_nonempty: cheap while waiting, return at once if already true
  vm = run("print(wait_nonempty(input.red), tick())\nprint(wait_empty(input.red), tick())", {
    inputs = { green = { ["item:x"] = 1 } },
    on_tick = function(t, h)
      if t == 3 then h.red["item:b"] = 2; h.red["item:a"] = 5 end
      if t == 7 then h.red = {} end
    end })
  eq(lines(vm), "[('a', 5), ('b', 2)] 3\nTrue 7")
  eq(lines(run("print(wait_empty(timeout=0), wait_nonempty(timeout=2), tick())")), "True None 2")
  local cprog = assert(compiler.compile("wait_nonempty()", resolve))
  local cv = vm_mod.new(cprog)
  local chost = make_host()
  vm_mod.run(cv, chost, 100)
  eq(vm_mod.describe_wait(cv.wait), "a signal on the wire")
  for i = 1, 400 do chost.green["item:z" .. i] = 0 end -- zero entries don't fire it
  cv.debt = 0
  vm_mod.wake(cv, 1, chost, 20)
  eq(cv.status, "waiting")
  eq(cv.debt, 5) -- but reading 400 entries costs 400 / 16 = 25 steps: 20 from this tick, 5 owed
  vm_mod.wake(cv, 2, chost, 1000)
  eq(cv.debt, 0)
  -- any() / all() builtins are separate from ANY_SIGNAL / EVERY_SIGNAL
  eq(lines(run("print(any([0, 2]), all([1, 0]))")), "True False")
end)

test("program library", function()
  local saved_storage = storage
  storage = {}
  local lib = require("script.library")
  assert(lib.save(lib.shared(1), "  Belt counter ", "x = 1", "tekin", 10))
  assert(lib.save(lib.shared(1), "alarm", "y = 2", "sam", 11))
  assert(lib.save(lib.shared(1), "Zeta", "z = 3", "sam", 12))
  assert(lib.save(lib.shared(2), "alarm", "other force", "kim", 13))
  eq(table.concat(lib.names(lib.shared(1)), ","), "alarm,Belt counter,Zeta")
  eq(lib.get(lib.shared(1), "Belt counter").source, "x = 1")
  eq(lib.get(lib.shared(1), "Belt counter").by, "tekin")
  eq(lib.get(lib.shared(2), "alarm").source, "other force") -- forces don't see each other's programs
  local ok, e = lib.save(lib.shared(1), "   ", "x")
  eq(not ok and e[1], "macroprocessor.lib-err-no-name") -- errors are LocalisedStrings
  ok, e = lib.save(lib.shared(1), string.rep("n", 41), "x")
  eq(not ok and e[1], "macroprocessor.lib-err-too-long")
  eq(e[2], 40)
  assert(lib.save(lib.shared(1), "alarm", "y = 3", "tekin", 20)) -- overwrite (the GUI asks first)
  eq(lib.get(lib.shared(1), "alarm").source, "y = 3")
  assert(lib.delete(lib.shared(1), "Zeta"))
  assert(not lib.delete(lib.shared(1), "Zeta"))
  eq(table.concat(lib.names(lib.shared(1)), ","), "alarm,Belt counter")
  -- rename refuses to replace another program
  local r, re = lib.rename(lib.shared(1), "Belt counter", "alarm")
  eq(not r and re[1], "macroprocessor.lib-err-taken")
  eq(lib.rename(lib.shared(1), "Belt counter", " Belts "), "Belts")
  eq(lib.get(lib.shared(1), "Belts").source, "x = 1")
  assert(not lib.get(lib.shared(1), "Belt counter"))
  eq(lib.rename(lib.shared(1), "Belts", "Belt counter"), "Belt counter")
  -- merging forces keeps both versions of a clashing name
  local renamed = lib.merge(2, 1)
  eq(renamed.alarm, "alarm (2)") -- reported, so linked processors can follow
  eq(table.concat(lib.names(lib.shared(1)), ","), "alarm,alarm (2),Belt counter")
  eq(lib.get(lib.shared(1), "alarm (2)").source, "other force")
  eq(#lib.names(lib.shared(2)), 0)
  -- private libraries: per player, apart from the shared one
  local mine, theirs = lib.private(1), lib.private(2)
  assert(lib.save(mine, "alarm", "private alarm", "tekin", 30))
  assert(lib.save(theirs, "solo", "s", "sam", 31))
  eq(lib.get(mine, "alarm").source, "private alarm")
  eq(lib.get(lib.shared(1), "alarm").source, "y = 3") -- same name, different shelf
  eq(table.concat(lib.names(mine), ","), "alarm")
  assert(not lib.get(theirs, "alarm"))
  -- Share moves a program, and refuses to replace one in the shared library
  local ok2, e2 = lib.move(mine, lib.shared(1), "alarm")
  eq(not ok2 and e2[1], "macroprocessor.lib-err-shared-taken")
  assert(lib.move(theirs, lib.shared(1), "solo"))
  assert(not lib.get(theirs, "solo"))
  eq(lib.get(lib.shared(1), "solo").by, "sam")
  lib.forget_player(1)
  assert(not lib.get(mine, "alarm"))
  storage = saved_storage
end)

test("random", function()
  local function lines(vm)
    local l = {}
    for _, line in ipairs(vm.log) do l[#l + 1] = (line:gsub("^\2%[%d+%] ", "")) end
    return table.concat(l, "\n")
  end
  local src = "random.seed(42)\na = [random.randint(1, 6) for i in range(200)]\nrandom.seed(42)\n"
    .. "b = [random.randint(1, 6) for i in range(200)]\nprint(a == b, min(a), max(a), len(set(a)))\n"
    .. "x = [random.random() for i in range(100)]\nprint(min(x) >= 0, max(x) < 1)\n"
    .. "l = list(range(20))\nrandom.shuffle(l)\nprint(sorted(l) == list(range(20)), l != list(range(20)))\n"
    .. "print(random.choice('abc') in 'abc', 2 <= random.uniform(2, 3) < 3)"
  eq(lines(run(src)), "True 1 6 6\nTrue True\nTrue True\nTrue True")
  -- the same seed gives the same numbers on every run (multiplayer clients agree)
  local a = lines(run("random.seed(7)\nprint([random.randint(0, 99) for i in range(5)])"))
  eq(lines(run("random.seed(7)\nprint([random.randint(0, 99) for i in range(5)])")), a)
  -- unseeded: depends on the tick and the processor, so two processors differ
  local function unseeded(salt)
    local prog = assert(compiler.compile("print([random.randint(0, 999) for i in range(4)])", resolve))
    local v = vm_mod.new(prog)
    local h = make_host()
    h.now = 100
    h.rng_salt = function() return salt end
    vm_mod.run(v, h, 1000)
    return v.log[1]
  end
  eq(unseeded(5), unseeded(5))
  assert(unseeded(5) ~= unseeded(6))
  -- the stream survives save/load: state is a plain number in vm.rng
  local prog = assert(compiler.compile("random.seed(3)\nprint(random.randint(0, 999))\nwait()\nprint(random.randint(0, 999))", resolve))
  local v = vm_mod.new(prog)
  local h = make_host()
  vm_mod.run(v, h, 1000)
  eq(type(v.rng), "number")
  local copy = {}
  for k, val in pairs(v) do copy[k] = val end
  h.now = 1
  vm_mod.wake(copy, 1, h)
  vm_mod.run(copy, h, 1000)
  local ref = lines(run("random.seed(3)\nprint(random.randint(0, 999))\nprint(random.randint(0, 999))"))
  eq(lines(copy), ref)
  -- errors, and a variable called random still works
  assert(run("random.randint(3, 1)").error:find("a <= b"))
  assert(run("random.choice([])").error:find("empty"))
  assert(run("random.shuffle((1, 2))").error:find("needs a list"))
  eq(lines(run("random = 5\nprint(random)")), "5")
  assert(compile_err("random.foo()"):find("random has no function 'foo'"))
  -- 1.3.0: non-finite seeds would reach bit32 (machine-dependent result): refused
  assert(run("random.seed(float('inf'))").error:find("finite"))
  assert(run("random.seed(float('nan'))").error:find("finite"))
  -- seed mixing multiplies exactly mod 2^32 (a plain multiply passes 2^53 and drops low bits)
  local B = require("script.builtins")
  eq(B.mul32(4294967295, 2654435761), (4294967296 - 2654435761) % 4294967296)
  eq(B.mul32(123456789, 987654321), 4227814277) -- 121932631112635269 % 2^32, exact
  eq(B.mul32(65536, 65536), 0)
  eq(B.mul32(3, 5), 15)
  local seen, distinct = {}, 0
  for n = 0, 199 do
    local l = lines(run("random.seed(" .. (4000000000 + n) .. ")\nprint(random.randint(0, 2**31 - 1))"))
    if not seen[l] then seen[l] = true; distinct = distinct + 1 end
  end
  eq(distinct, 200) -- neighbouring large seeds give different streams
end)

test("1.3.0 review fixes", function()
  local function lines(vm)
    local l = {}
    for _, line in ipairs(vm.log) do l[#l + 1] = (line:gsub("^\2%[%d+%] ", "")) end
    return table.concat(l, "\n")
  end
  -- wildcards can't be read or written, only waited on
  assert(run("x = input[ANY_SIGNAL]").error:find("wildcard"))
  assert(run("output[EVERY_SIGNAL] = 1").error:find("wildcard"))
  assert(compile_err("x = input['signal-each']"):find("wildcard")) -- a literal name: at compile time
  -- help(repr) is its own entry, not str's
  local h = lines(run("help(repr)"))
  assert(h:find("repr%(\"hi\"%)"), h)
  assert(not h:find("methods: upper"), h)
  -- import math / import random: allowed, and do nothing (they are always available)
  eq(run("import math, random\nx = math.floor(2.5) + random.randint(1, 1)\n").status, "halted")
  -- a VM run over several ticks reuses its ctx and still counts cost per run
  local prog = assert(compiler.compile("while True:\n    x = sorted(range(400))\n", resolve))
  local v = vm_mod.new(prog)
  local hst = make_host()
  local n1 = vm_mod.run(v, hst, 50)
  local n2 = vm_mod.run(v, hst, 50)
  assert(n1 >= 50 and n2 >= 0, n1 .. " " .. n2)
end)

test("pause and resume", function()
  -- drives a VM tick by tick; pauses over [p0, p1)
  local function drive(src, p0, p1, ticks, inputs)
    local prog = assert(compiler.compile(src, resolve))
    local v = vm_mod.new(prog)
    local h = make_host(inputs)
    for t = 0, ticks do
      h.now = t
      if t == p0 then assert(vm_mod.pause(v, t)) end
      if t == p1 then assert(vm_mod.resume(v, t)) end
      vm_mod.wake(v, t, h)
      if v.status == "running" then vm_mod.run(v, h, 1000) end
      if v.status == "halted" or v.status == "error" then break end
    end
    local l = {}
    for _, line in ipairs(v.log) do l[#l + 1] = line end
    return table.concat(l, "\n"), v
  end
  -- wait(10) from tick 0, paused over ticks 3..23: 20 ticks later, at 30
  eq(drive("wait(10)\nprint(tick())", 3, 23, 100), "\2[30] 30")
  -- nothing runs while paused, and the place is kept
  local out, v = drive("x = 0\nwhile True:\n    x += 1\n    wait()", 5, nil, 50)
  eq(v.paused, true)
  local x = v.vars[1]
  assert(x >= 4 and x <= 6, x)
  -- timeout= of an event wait is shifted too: timeout 10 from tick 0, paused 3..13 -> None at 20
  eq(drive("print(wait_gt('A', 5, timeout=10), tick())", 3, 13, 100), "\2[20] None 20")
  -- wait_until's timeout as well
  eq(drive("print(wait_until(lambda: False, timeout=10), tick())", 2, 12, 100), "\2[20] None 20")
  -- the event can still fire after resuming
  eq(drive("print(wait_gt('signal-A', 5, timeout=50), tick())", 3, 13, 100, { red = { ["virtual:signal-A"] = 9 } }),
    "\2[0] ('signal-A', 9) 0")
  -- pause only applies to a running or waiting program; resume only to a paused one
  local _, done = drive("x = 1", nil, nil, 3)
  eq(vm_mod.pause(done, 5), false)
  eq(vm_mod.resume(done, 5), false)
end)

test("step", function()
  local src = "x = 1\ny = 2\ndef f(a):\n    b = a * 2\n    return b\nz = f(y)\nwait(5)\nprint(z)"
  local prog = assert(compiler.compile(src, resolve))
  local v = vm_mod.new(prog)
  local h = make_host()
  h.now = 0
  assert(vm_mod.pause(v, 0))
  -- like the host: step, run, pause again when the step reached the next line
  local function step(t)
    h.now = t
    if v.paused then assert(vm_mod.step(v, t)) end
    vm_mod.wake(v, t, h)
    if v.status == "running" then vm_mod.run(v, h, 1000) end
    if v.stepped then vm_mod.pause(v, t) end
    return v.lines[v.cur or v.pc]
  end
  eq(v.lines[v.pc], 1)
  eq(step(0), 2); eq(v.vars[1], 1); eq(v.vars[2], nil); eq(v.paused, true)
  eq(step(0), 6)
  eq(step(0), 4) -- into f()
  eq(#v.frames, 1)
  eq(step(0), 5)
  eq(step(0), 6) -- back to store z
  eq(step(0), 7)
  -- a step over wait(5) takes the 5 ticks
  eq(step(1), 7); eq(v.paused, nil); eq(v.status, "waiting")
  for t = 2, 5 do step(t) end
  eq(v.paused, nil)
  eq(step(6), 8); eq(v.paused, true)
  step(6) -- the last line: runs off the end
  eq(v.status, "halted")
  eq(v.log[#v.log], "\2[6] 4")
  -- Run after a step carries on freely
  local v2 = vm_mod.new(prog)
  assert(vm_mod.pause(v2, 0))
  assert(vm_mod.step(v2, 0))
  vm_mod.pause(v2, 0)
  assert(vm_mod.resume(v2, 0))
  eq(v2.step_line, nil)
end)

test("breakpoints", function()
  local src = "x = 0\nwhile x < 3:\n    x += 1\n    y = x\nbreakpoint()\nprint(x)"
  local prog = assert(compiler.compile(src, resolve))
  local v = vm_mod.new(prog)
  local h = make_host()
  v.breakpoints = { [4] = true }
  -- like the host: run, and pause when stopped at a breakpoint
  local function go()
    if v.paused then assert(vm_mod.resume(v, 0)) end
    vm_mod.run(v, h, 1000)
    local hit = v.hit_break
    if v.stepped then v.hit_break = nil; vm_mod.pause(v, 0) end
    return hit
  end
  -- pauses before line 4 runs, each time round the loop
  for i = 1, 3 do
    eq(go(), 4); eq(v.paused, true); eq(v.vars[1], i); eq(v.vars[2], i > 1 and i - 1 or nil)
  end
  -- breakpoint() pauses after it, on its own line
  eq(go(), 5); eq(v.paused, true)
  go()
  eq(v.status, "halted")
  eq(v.log[#v.log], "\2[0] 3")
  -- breakpoint() takes no arguments, and does nothing where no_break is set (the console)
  compile_err("breakpoint(1)", "takes no arguments")
  local c = vm_mod.new(assert(compiler.compile("breakpoint()\nprint(1)", resolve)))
  c.no_break = true
  vm_mod.run(c, h, 1000)
  eq(c.status, "halted")
end)

test("breakpoints follow edits", function()
  local gui = require("script.gui")
  local function shift(bps, old, new)
    local pre = 0
    while pre < math.min(#old, #new) and old:byte(pre + 1) == new:byte(pre + 1) do pre = pre + 1 end
    local suf = 0
    while suf < math.min(#old, #new) - pre and old:byte(#old - suf) == new:byte(#new - suf) do suf = suf + 1 end
    local proc = { breakpoints = bps }
    gui.shift_breakpoints(proc, old, pre, old:sub(pre + 1, #old - suf), new:sub(pre + 1, #new - suf))
    local r = {}
    for l in pairs(proc.breakpoints) do r[#r + 1] = l end
    table.sort(r)
    return table.concat(r, ",")
  end
  local t = "a\nb\nc\nd\n"
  eq(shift({ [2] = true, [4] = true }, t, "a\nX\nb\nc\nd\n"), "3,5")     -- a line added above
  eq(shift({ [2] = true, [4] = true }, t, "a\nc\nd\n"), "3")             -- line 2 deleted
  eq(shift({ [2] = true, [4] = true }, t, "a\nbc\nd\n"), "2,3")          -- lines 2 and 3 joined
  eq(shift({ [2] = true }, t, "a\nb\nc\nd\ne\n"), "2")                 -- added below
  eq(shift({ [2] = true }, t, "a\nbb\nc\nd\n"), "2")                    -- edited in place
  eq(shift({ [1] = true, [3] = true }, t, "a\nb\nc\n\nd\n"), "1,3")     -- Enter at the end of line 3
end)

-- Event handlers (spec 6.2) ---------------------------------------------------

local function hlines(vm) -- console lines, with their tick stamps
  return table.concat(vm.log, "\n")
end
local function setter(changes) -- on_tick that sets red signal-A from a {tick = value} table
  return function(t, h) if changes[t] ~= nil then h.red["virtual:signal-A"] = changes[t] end end
end

test("event handlers: edge-triggered, with (sig, v), at the start of the tick", function()
  local vm = run("def f(sig, v):\n    print(sig, v, tick())\non_gt('signal-A', 5, f)\nwait(20)\nprint('done')\nhalt()",
    { on_tick = setter({ [3] = 9, [6] = 2, [9] = 7, [10] = 8 }) })
  eq(vm.status, "halted", vm.error)
  eq(hlines(vm), "\2[3] signal-A 9 3\n\2[9] signal-A 7 9\n\2[20] done")
  -- a condition that already holds fires at the first check; a handler without parameters gets none
  vm = run("on_gt('signal-A', 5, lambda: print('high', tick()))\nwait(5)\nhalt()", { inputs = { red = { ["virtual:signal-A"] = 9 } } })
  eq(hlines(vm), "\2[1] high 1")
  -- every kind calls with the matching wait's result
  vm = run("on_change(input.red, print)\non_signal(input.red.A, print)\non_nonempty(lambda s: print('ne', s))\n"
    .. "on_empty(lambda: print('empty'))\non_any('signal-B', 'signal-A', print)\non_neq(ANY_SIGNAL, 0, print)\n"
    .. "on_gt(EVERY_SIGNAL, 0, input.red, print)\non_power(lambda: print('power'))\nwait(10)\nhalt()",
    { on_tick = setter({ [3] = 4, [6] = 0 }) })
  eq(vm.status, "halted", vm.error)
  eq(hlines(vm), table.concat({ "\2[1] empty", "\2[1] []", -- on_power waits for power to come back
    "\2[3] [('signal-A', 4)]", "\2[3] signal-A 4", "\2[3] ne [('signal-A', 4)]", "\2[3] signal-A 4", "\2[3] signal-A 4",
    "\2[6] [('signal-A', 0)]", "\2[6] signal-A 0", "\2[6] empty" }, "\n")) -- EVERY_SIGNAL > 0 held throughout
end)

test("event handlers: order, queueing and the main program", function()
  -- handlers that fire in the same tick run in install order, then the main program resumes the same tick
  local vm = run("on_gt('signal-A', 0, lambda: print('one'))\non_gt('signal-A', 0, lambda: print('two'))\n"
    .. "print(wait_gt('signal-A', 0), tick())\nhalt()", { on_tick = setter({ [4] = 1 }) })
  eq(hlines(vm), "\2[4] one\n\2[4] two\n\2[4] ('signal-A', 1) 4")
  -- a busy main program isn't interrupted: the handler waits for its next wait
  vm = run("on_gt('signal-A', 0, lambda: print('handler', tick()))\nx = 0\nwhile x < 300:\n    x += 1\n"
    .. "print('main', tick())\nwait(2)\nprint('end', tick())\nhalt()", { budget = 20, on_tick = setter({ [1] = 1 }) })
  eq(vm.status, "halted", vm.error)
  local main_t = tonumber(vm.log[1]:match("main (%d+)"))
  assert(main_t > 5, vm.log[1])
  eq(vm.log[2], "\2[" .. (main_t + 1) .. "] handler " .. (main_t + 1))
  eq(vm.log[3], "\2[" .. (main_t + 2) .. "] end " .. (main_t + 2))
  -- a long handler spends the budget over several ticks, the main program waits for it,
  -- and the handler isn't checked again while its call runs (changes are coalesced)
  vm = run("def slow(sig, v):\n    print('start', v, tick())\n    s = 0\n    for i in range(60):\n        s += i\n"
    .. "    print('end', v, tick())\non_signal('signal-A', slow)\nwait(3)\nprint('main', tick())\nwait(60)\nhalt()",
    { budget = 30, on_tick = setter({ [1] = 1, [3] = 2, [4] = 3, [40] = 4 }) })
  eq(vm.status, "halted", vm.error)
  local l = {}
  for _, line in ipairs(vm.log) do l[#l + 1] = line:gsub("^\2%[%d+%] ", "") end
  eq(l[1], "start 1 1")
  assert(l[2]:match("^end 1 %d+$"), l[2])
  local t_end = tonumber(l[2]:match("(%d+)$"))
  assert(t_end > 5, l[2])
  eq(l[3], "main " .. t_end) -- the main program's wait(3) ran out during the handler; it resumes right after
  eq(l[4], "start 3 " .. (t_end + 1)) -- 2 and 3 arrived while it ran: one call, with the latest value
  assert(l[6] == "start 4 40", l[6])
end)

test("event handlers: end of program, unhook(), halt() and errors", function()
  -- reaching the end keeps the program alive; removing the last handler finishes it
  local vm = run("n = 0\ndef f(sig, v):\n    global n\n    n += 1\n    print('got', v)\n    if n == 2:\n        unhook(h)\n"
    .. "h = on_signal('signal-A', f)\nprint('installed')", { on_tick = setter({ [3] = 1, [5] = 2, [7] = 3 }) })
  eq(vm.status, "halted", vm.error)
  eq(hlines(vm), "\2[0] installed\n\2[0] end of program, waiting for events\n\2[3] got 1\n\2[5] got 2")
  -- unhook() returns whether it removed something; unhook() removes all; halt() ends the handlers too
  vm = run("h = on_change(print)\nprint(unhook(h), unhook(h), unhook(99))\non_change(print)\nunhook()\nprint('x')")
  eq(vm.status, "halted", vm.error)
  eq(hlines(vm), "\2[0] True False False\n\2[0] x")
  vm = run("on_change(print)\nhalt()", { on_tick = setter({ [2] = 1 }) })
  eq(vm.status, "halted")
  eq(hlines(vm), "")
  vm = run("on_gt('signal-A', 0, lambda: halt())\nwhile True:\n    wait()", { on_tick = setter({ [2] = 1 }) })
  eq(vm.status, "halted")
  -- waiting in a handler is an error, also in a function it calls
  for _, w in ipairs({ "wait()", "wait_gt('signal-B', 0)", "wait_until(lambda: True)" }) do
    vm = run("def g():\n    " .. w .. "\ndef f():\n    g()\non_gt('signal-A', 0, f)\nwait(10)", { on_tick = setter({ [2] = 1 }) })
    eq(vm.status, "error")
    assert(vm.error:find("can't be used in an event handler") and vm.error:find("in g%(%)"), vm.error)
  end
  -- handler errors and arity errors stop the program, with the line
  vm = run("x = 0\non_gt('signal-A', 0, lambda: 1 // x)\nwait(10)", { on_tick = setter({ [2] = 1 }) })
  eq(vm.status, "error")
  assert(vm.error:find("^line 2 in <lambda>%(%)") or vm.error:find("^line 2"), vm.error)
  vm = run("on_gt('signal-A', 0, lambda x: x)\nwait(10)", { on_tick = setter({ [2] = 1 }) })
  eq(vm.status, "error")
  assert(vm.error:find("^line 1: on_gt%(%)'s handler <lambda>%(%) takes 1 argument%(s%), but on_gt%(%) passes 2"), vm.error)
  vm = run("on_gt('signal-A', 0, 5)")
  assert(vm.error:find("needs a function as its last argument, got int"), vm.error)
  vm = run("for i in range(101):\n    on_change(print)")
  assert(vm.error:find("too many event handlers"), vm.error)
  -- compile errors
  assert(compile_err("on_gt('A', 5, input.red)"):find("handler function as its last argument"))
  assert(compile_err("on_gt('A', print)"):find("a signal name and a value"))
  assert(compile_err("on_gt('A', 5, print, timeout=3)"):find("unexpected keyword argument 'timeout'"))
  assert(compile_err("on_change(input.red)"):find("handler function"))
  assert(compile_err("on_gt(output.A, 1, print)"):find("watches input signals"))
  -- the console can't install handlers
  local c = vm_mod.new(assert(compiler.compile("on_change(print)", resolve)))
  c.no_handlers = true
  vm_mod.run(c, make_host(), 1000)
  eq(c.status, "error")
  assert(c.error:find("not in the console"), c.error)
end)

test("event handlers: pause, save/load and wires", function()
  -- save/load in the middle of a handler call, with a queued call behind it
  local src = "def slow(sig, v):\n    s = 0\n    for i in range(100):\n        s += i\n    print('slow', v, s)\n"
    .. "on_gt('signal-A', 0, slow)\non_gt('signal-A', 0, lambda: print('second'))\nprint(wait_gt('signal-B', 0))\nhalt()"
  local prog = assert(compiler.compile(src, resolve))
  local vm = vm_mod.new(prog)
  local host = make_host()
  local function tick_to(v, from, to)
    for t = from, to do
      host.now = t
      if t == 2 then host.red["virtual:signal-A"] = 5; host.red["virtual:signal-B"] = 1 end
      vm_mod.wake(v, t, host, 20)
      if v.status == "running" then vm_mod.run(v, host, 20) end
    end
  end
  tick_to(vm, 0, 4)
  assert(vm.hmain, "a handler call is in progress")
  local restored = load("return " .. serialize(vm))()
  tick_to(restored, 5, 60)
  eq(restored.status, "halted", restored.error)
  local l = {}
  for _, line in ipairs(restored.log) do l[#l + 1] = line:gsub("^\2%[%d+%] ", "") end
  eq(table.concat(l, "|"), "slow 5 4950|second|('signal-B', 1)")
  -- pausing during a handler moves the main program's wait deadline too
  vm = vm_mod.new(assert(compiler.compile("def slow():\n    s = 0\n    for i in range(20):\n        s += i\n"
    .. "on_gt('signal-A', 0, slow)\nprint(wait_gt('signal-B', 0, timeout=10), tick())\nhalt()", resolve)))
  host = make_host()
  for t = 0, 60 do
    host.now = t
    if t == 1 then host.red["virtual:signal-A"] = 1 end
    if t == 3 then vm_mod.pause(vm, t) end
    if t == 23 then vm_mod.resume(vm, t) end
    vm_mod.wake(vm, t, host, 20)
    if vm.status == "running" then vm_mod.run(vm, host, 20) end
  end
  eq(vm.status, "halted", vm.error)
  eq(vm.log[1], "\2[30] None 30") -- timeout 10 from tick 0, plus 20 paused
  -- wires: a trailing input.green, and a signal reference
  vm = run("on_gt('signal-A', 0, input.green, lambda: print('green', tick()))\n"
    .. "on_gt(input.red.A, 0, lambda: print('red', tick()))\nwait(10)\nhalt()",
    { on_tick = function(t, h) if t == 2 then h.red["virtual:signal-A"] = 1 end
      if t == 4 then h.green["virtual:signal-A"] = 1 end end })
  eq(hlines(vm), "\2[2] red 2\n\2[4] green 4")
end)

test("event handlers: whole-wire checks pay from the budget", function()
  -- two on_change handlers on a 100-signal wire: 25 steps each per check, over a budget of 30
  local vm = vm_mod.new(assert(compiler.compile("on_change(lambda c: print('a', len(c)))\n"
    .. "on_change(lambda c: print('b', len(c)))\nwait(1000)", resolve)))
  local host = make_host()
  for i = 1, 100 do host.red["item:x" .. i] = 1 end
  local fired, reads = 0, 0
  local read_all = host.read_all
  host.read_all = function(w) reads = reads + 1 return read_all(w) end
  for t = 0, 40 do
    host.now = t
    if t == 10 then host.red["item:x1"] = 2 end
    vm_mod.wake(vm, t, host, 30)
    if vm.status == "running" then vm_mod.run(vm, host, 30) end
  end
  eq(vm.status, "waiting", vm.error)
  eq(#vm.log, 2)
  assert(vm.log[1]:find("a 1$") and vm.log[2]:find("b 1$"), vm.log[1])
  assert(vm.debt <= 60, "debt " .. vm.debt)
  -- the wire is read once per check pass for both handlers, and passes are skipped while paying
  assert(reads < 41, "reads " .. reads)
end)

test("output.set writes outputs as an expression", function()
  local vm = run("f = lambda v: output.set('signal-E', v)\nprint(f(3))\noutput.red.set('signal-R', 4)\n"
    .. "output.green.set('iron-plate', 5)\nn = 'signal-D'\nx = [output.set(n, 6)]\noutput.set('signal-E', 0)")
  eq(vm.status, "halted", vm.error)
  eq(vm.log[1], "\2[0] None")
  local red, green = vm.outputs.red, vm.outputs.green
  eq(red["virtual:signal-E@normal"], nil)
  eq(red["virtual:signal-R@normal"], 4); eq(green["virtual:signal-R@normal"], nil)
  eq(green["item:iron-plate@normal"], 5); eq(red["item:iron-plate@normal"], nil)
  eq(red["virtual:signal-D@normal"], 6); eq(green["virtual:signal-D@normal"], 6)
  -- from an event handler
  vm = run("on_lt('signal-A', 25, lambda: output.set('signal-E', 1))\nwait(5)\nhalt()", { on_tick = function(t, h)
    h.red["virtual:signal-A"] = t < 2 and 30 or 10 end })
  eq(vm.outputs.red["virtual:signal-E@normal"], 1)
  assert(compile_err("input.set('signal-A', 1)"):find("can't be written"))
  assert(compile_err("output.set('signal-A')"):find("takes a signal name and a value"))
  assert(compile_err("output.set('bogus', 1)"):find("bogus"))
  eq(run("output.set(5, 1)").status, "error")
end)

test("bare letters and digits name virtual signals", function()
  -- script/signals.lua against stub prototypes
  local saved = prototypes
  prototypes = { quality = { normal = {} }, item = { ["iron-plate"] = {} }, fluid = {}, entity = {}, recipe = {},
    virtual_signal = { ["signal-A"] = {}, ["signal-E"] = {}, ["signal-7"] = {} } }
  package.loaded["script.signals"] = nil
  local signals = require("script.signals")
  eq(signals.resolve("E"), "virtual:signal-E@normal")
  eq(signals.resolve("7"), "virtual:signal-7@normal")
  eq(signals.resolve("signal-A"), "virtual:signal-A@normal")
  eq(signals.resolve("iron-plate"), "item:iron-plate@normal")
  eq(signals.resolve("Z"), nil) -- no such virtual signal
  local prog, err = compiler.compile('on_lt(input.red.A, 25, lambda: output.set("E", 1))\n'
    .. 'on_gt(input.red.A, 50, lambda: output.set("E", 0))', signals.resolve)
  prototypes = saved
  package.loaded["script.signals"] = nil
  assert(prog, err)
  -- Tekin's program: E turns on below 25 and off above 50
  local vm = run('on_lt(input.red.A, 25, lambda: output.set("E", 1))\non_gt(input.red.A, 50, lambda: output.set("E", 0))',
    { ticks = 12, on_tick = function(t, h) h.red["virtual:signal-A"] = ({ [0] = 30, 10, 10, 40, 60, 60, 30, 20 })[t] or 20 end })
  eq(vm.status, "waiting", vm.error)
  local seen = {}
  -- replay with snapshots of E per tick
  vm = vm_mod.new(assert(compiler.compile('on_lt(input.red.A, 25, lambda: output.set("E", 1))\n'
    .. 'on_gt(input.red.A, 50, lambda: output.set("E", 0))', resolve)))
  local h = make_host()
  for t = 0, 8 do
    h.now = t
    h.red["virtual:signal-A"] = ({ [0] = 30, 10, 10, 40, 60, 60, 30, 20, 20 })[t]
    vm_mod.wake(vm, t, h, 32)
    if vm.status == "running" then vm_mod.run(vm, h, 32) end
    seen[#seen + 1] = vm.outputs.red["virtual:signal-E@normal"] or 0
  end
  eq(table.concat(seen, ""), "011100011") -- on below 25 (t1, t7), off above 50 (t4)
end)

test("event handlers: review fixes", function()
  local function plain(vm)
    local l = {}
    for _, line in ipairs(vm.log) do l[#l + 1] = (line:gsub("^\2%[%d+%] ", "")) end
    return table.concat(l, "|")
  end
  -- 1.1.0 programs that use off, unhook / on_* as their own names still compile and run
  eq(plain(run("unhook = 0\nprint(unhook)")), "0")
  eq(plain(run("off = 1\nprint(off)")), "1") -- off is an ordinary name again
  eq(plain(run("def on_change(x):\n    return x * 2\nprint(on_change(2))")), "4")
  eq(plain(run("def f(unhook, on_gt):\n    return unhook + on_gt\nprint(f(1, 2), (lambda unhook: unhook)(3))")), "3 3")
  eq(plain(run("def g():\n    unhook = 5\n    return unhook\nprint(g())")), "5")
  -- debt is paid once per tick while handlers are installed and the main program runs
  local vm = vm_mod.new(assert(compiler.compile("on_gt('signal-A', 0, print)\nx = 0\nwhile True:\n    x += 1", resolve)))
  local h = make_host()
  vm_mod.run(vm, h, 20)
  eq(vm.status, "running")
  vm.debt = 100
  vm_mod.wake(vm, 1, h, 30)
  vm_mod.run(vm, h, 30)
  eq(vm.debt, 70)
  -- on_power fires again after a full blackout (no_power: the processor doesn't run)
  vm = vm_mod.new(assert(compiler.compile("on_power(lambda: print('power', tick()))\nwait(100)", resolve)))
  h = make_host()
  for t = 0, 10 do
    h.now = t
    if t >= 3 and t <= 5 then
      vm_mod.unpowered(vm)
    else
      vm_mod.wake(vm, t, h, 32)
      if vm.status == "running" then vm_mod.run(vm, h, 32) end
    end
  end
  eq(plain(vm), "power 6") -- not at install, only when power comes back
  -- builtins without parameters work as handlers
  vm = run("print('x')\non_gt('signal-A', 0, cls)\non_gt('signal-A', 0, tick)\nwait(5)\nhalt()",
    { on_tick = function(t, hh) if t == 2 then hh.red["virtual:signal-A"] = 1 end end })
  eq(vm.status, "halted", vm.error)
  eq(#vm.log, 0)
  -- unhook() in the console acts on the running program; a program at its end then finishes
  vm = vm_mod.new(assert(compiler.compile("h = on_change(print)", resolve)))
  h = make_host()
  vm_mod.run(vm, h, 100)
  eq(vm.status, "waiting")
  local c = vm_mod.new(assert(compiler.compile("print(unhook(1), unhook(1))", resolve)))
  c.no_handlers, c.program_vm = true, vm
  vm_mod.run(c, h, 100)
  eq(c.log[1], "\2[0] True False")
  vm_mod.wake(vm, 1, h, 32)
  eq(vm.status, "halted")
  -- "A" and "signal-A" name the same signal for set, reads and waits
  vm = run("output.set('A', 1)\noutput.red.set('signal-B', 2)\nprint(output['signal-A'], output['B'], input['A'], "
    .. "input.red['signal-A'], wait_gt('A', 0), wait_gt('signal-A', 0))", { inputs = { red = { ["virtual:signal-A"] = 7 } } })
  eq(plain(vm), "1 2 7 7 ('signal-A', 7) ('signal-A', 7)")
end)

test("event handlers: an extra parameter gets the handle", function()
  local vm = run("def once(sig, v, h):\n    print('once', v, h)\n    unhook(h)\n"
    .. "on_signal('signal-A', once)\non_change(lambda c, h: print('change', len(c), h))\n"
    .. "wait(10)\nhalt()",
    { on_tick = function(t, hh) hh.red["virtual:signal-A"] = t end })
  eq(vm.status, "halted", vm.error)
  local l = {}
  for _, line in ipairs(vm.log) do l[#l + 1] = (line:gsub("^\2%[%d+%] ", "")) end
  eq(l[1], "once 1 1"); eq(l[2], "change 1 2"); eq(l[3], "change 1 2")
  vm = run("on_empty(lambda h: print('empty', h))\nwait(3)\nhalt()")
  eq(vm.log[1], "\2[1] empty 1")
  for i = 2, #l do assert(not l[i]:find("once"), l[i]) end
  -- one parameter too many is still an error
  vm = run("on_gt('signal-A', 0, lambda a, b, c, d: 1)\nwait(5)", { on_tick = function(t, hh) hh.red["virtual:signal-A"] = 1 end })
  assert(vm.status == "error" and vm.error:find("passes 2 argument%(s%) %(3 with the handle%)"), vm.error)
end)

test("1.2.0 review: limits, costs and nits", function()
  local function plain(vm)
    local l = {}
    for _, line in ipairs(vm.log) do l[#l + 1] = (line:gsub("^\2%[%d+%] ", "")) end
    return table.concat(l, "|")
  end
  -- str.format is capped like f-strings
  local vm = run("x = ('{0}' * 30000).format('a' * 1000)")
  eq(vm.status, "error")
  assert(vm.error:find("string too large"), vm.error)
  eq(plain(run("print(len('{}-{}'.format('ab', 'c')), '{{}}'.format())")), "4 {}")
  -- repeating an empty sequence a huge number of times returns at once
  local t0 = os.clock()
  eq(plain(run("print(len('' * 2**30), len([] * 2**30), len(() * 2**30))\nx = []\nx *= 2**30\nprint(x)")), "0 0 0|[]")
  assert(os.clock() - t0 < 0.1, "took " .. (os.clock() - t0))
  -- sum() over lists charges for the copying, like +
  local prog = assert(compiler.compile("x = sum([[0] * 400 for i in range(50)], [])\nprint(len(x))", resolve))
  vm = vm_mod.new(prog)
  local ticks = 0
  local h = make_host()
  while vm.status == "running" and ticks < 1000 do vm_mod.run(vm, h, 100); ticks = ticks + 1 end
  eq(vm.log[1], "\2[0] 20000")
  assert(ticks > 50, "sum ran in " .. ticks .. " ticks")
  -- round with a huge ndigits, dict(**kw) order, no-argument methods
  eq(plain(run("print(round(1.5, 400), round(123, -400), round(2.5, 10**6), round(-1.5, -400))")), "1.5 0 2.5 -0.0")
  eq(plain(run("print(dict(b=1, a=2, c=3))")), "{'b': 1, 'a': 2, 'c': 3}")
  vm = run("x = ' a '.strip(1)")
  assert(vm.status == "error" and vm.error:find("takes 0 argument"), vm.error)
  vm = run("x = {}.keys(1)")
  eq(vm.status, "error")
  -- a global named unhook is the builtin until it is assigned
  eq(plain(run("print(unhook(5))\nunhook = 3\nprint(unhook)")), "False|3")
  -- library merges keep names within 40 characters
  local library = require("script.library")
  local saved = storage
  storage = {}
  local long = string.rep("x", 40)
  library.save(library.shared(1), long, "a = 1", "p", 0)
  library.save(library.shared(2), long, "a = 2", "p", 0)
  local renamed = library.merge(1, 2)
  local new = renamed[long]
  assert(new and #new <= 40 and new:find(" %(2%)$"), tostring(new))
  storage = saved
end)

-- Example programs (examples/) ------------------------------------------------

local function example(name)
  local f = assert(io.open("examples/" .. name, "r"))
  local src = f:read("*a")
  f:close()
  return src
end

test("example: backup power", function()
  local A = { [0] = 5, [3] = 50, [6] = 95, [9] = 50, [12] = 5, [15] = 95 }
  local vm = vm_mod.new(assert(compiler.compile(example("backup_power.py"), resolve)))
  local h = make_host()
  local e = {}
  for t = 0, 17 do
    h.now = t
    if A[t] then h.red["virtual:signal-A"] = A[t] end
    vm_mod.wake(vm, t, h, 32)
    if vm.status == "running" then vm_mod.run(vm, h, 32) end
    e[#e + 1] = vm.outputs.red["virtual:signal-E@normal"] or 0
  end
  eq(vm.status, "waiting", vm.error) -- listening for events after the end
  -- on at the first check (cold start below 10, the handler fires because the condition
  -- already holds), off above 90, stays off at 50, on again below 10
  eq(table.concat(e, ""), "011111000000111000")
end)

test("example: train loader", function()
  local vm = vm_mod.new(assert(compiler.compile(example("train_loader.py"), resolve)))
  local h = make_host()
  local outs, log = vm.outputs, {}
  local function chest(k) return h.red["item:" .. k] or 0 end
  local loaded = 0
  for t = 0, 120 do
    h.now = t
    -- a train arrives at 2 and 60 with the same requests (coal a tick late), and leaves at 40 and 100
    if t == 2 or t == 60 then h.green["item:iron-plate"] = -200 end
    if t == 3 or t == 61 then h.green["item:coal"] = -50 end
    if t == 40 or t == 100 then h.green = {} end
    -- the requester chest fills while it has requests (robots overshoot to 210), the loader
    -- empties it while L=1
    if (outs.green["item:iron-plate@normal"] or 0) > 0 then
      h.red["item:iron-plate"] = math.min(210, chest("iron-plate") + 30)
      h.red["item:coal"] = math.min(50, chest("coal") + 25)
    elseif (outs.red["virtual:signal-L@normal"] or 0) == 1 then
      loaded = loaded + chest("iron-plate") + chest("coal")
      h.red = {}
    end
    vm_mod.wake(vm, t, h, 32)
    if vm.status == "running" then vm_mod.run(vm, h, 32) end
    outs = vm.outputs
  end
  eq(vm.status, "waiting", vm.error)
  local l = {}
  for _, line in ipairs(vm.log) do l[#l + 1] = (line:gsub("^\2%[%d+%] ", "")) end
  eq(table.concat(l, "|"), "Requesting {'coal': 50, 'iron-plate': 200}|All requests fulfilled|"
    .. "Requesting {'coal': 50, 'iron-plate': 200}|All requests fulfilled")
  eq(loaded, 2 * 260) -- both trains got 210 plates and 50 coal
  eq(next(outs.red), nil) -- loader off, nothing requested once the second train has left
  eq(next(outs.green), nil)
end)

test("1.2.1 review: no quadratic text patterns", function()
  local text = require("script.text")
  eq(text.trim("  a b \t\n"), "a b")
  eq(text.trim(" \t "), "")
  eq(text.rtrim("a  \n"), "a")
  eq(text.rtrim(""), "")
  -- a long run of spaces inside the string used to take quadratic time (seconds at 20,000)
  local t0 = os.clock()
  local vm = run('s = "x" + " " * 99996 + "x"\nn = len(s.strip())\nm = len((" " + s + " ").strip())\n',
    { ticks = 100000 })
  eq(var(vm, "n"), 99998, vm.error)
  eq(var(vm, "m"), 99998)
  vm = run('s = "x" + " " * 99998 + "x"\ni = int(" 7 ")\nf = float(" 2.5\\n")\nint(s)\n', { ticks = 100000 })
  eq(var(vm, "i"), 7)
  eq(var(vm, "f").v, 2.5)
  assert(vm.error:find("invalid literal"), vm.error)
  vm = run('s = "x" + " " * 99998 + "x"\nfloat(s)\n', { ticks = 100000 })
  assert(vm.error:find("could not convert"), vm.error)
  -- f-strings with long runs of spaces compile quickly too, and f"{x=}" still works
  local p = compiler.compile('x = 1\ny = f"{x' .. string.rep(" ", 50000) .. '+ 1}"\n', resolve)
  assert(p, "f-string with spaces should compile")
  vm = run('x = 1\ny = f"{x = }"\n')
  eq(var(vm, "y"), "x = 1")
  assert(os.clock() - t0 < 2, "trimming took " .. (os.clock() - t0) .. " s")
end)

test("1.2.1 review: program size limits", function()
  local _, e = compiler.compile(string.rep("x = 1\n", 12000), resolve)
  assert(e and e:find("program too long"), tostring(e))
  _, e = compiler.compile(string.rep("\n", 5000) .. "x = 1", resolve)
  assert(e and e:find("5000 lines"), tostring(e))
  assert(compiler.compile(string.rep("\n", 4998) .. "x = 1", resolve), "4999 lines compile")
end)

test("1.2.1 review: console stamps can't be forged", function()
  -- the lines after a newline in end= are the program's text: no stamp marker at their start
  local vm = run('print("a", end="\\n\\x02[999999999999999999999999999999] x\\n\\x01head")\n'
    .. 'print("", end="")\nprint("\\x02[5] y")\n')
  for i = 2, #vm.log do
    assert(not vm.log[i]:find("^[\1\2]") or vm.log[i]:find("^\2%[%d+%] "), "forged marker: " .. vm.log[i])
  end
  eq(vm.log[2], "[999999999999999999999999999999] x")
  -- a stamp the mod didn't write, or a huge tick, shows without crashing
  eq(vm_mod.show_line("\2[999999999999999999999999999999] x", "game-time"), "[999999999999999999999999999999] x")
  eq(vm_mod.show_line("\2[216000] x", "game-time"), "[01:00:00] x")
  eq(vm_mod.game_time(1e300), "[00:00:00]")
  -- help() text is looked up when it runs, not stored in the bytecode
  local p = assert(compiler.compile("help(wait)\n", resolve))
  for _, ins in ipairs(p.code) do
    assert(not (type(ins[2]) == "string" and #ins[2] > 40), "help text in the bytecode")
  end
  vm = run("help(wait)\n")
  assert(#vm.log > 3 and vm.log[1]:find("^\1"), "help() prints its heading")
  -- internal builtins can't be called or shadow-checked by programs
  local _, e = compiler.compile('_help("x")\n', resolve)
  assert(e and e:find("unknown function '_help'"), tostring(e))
  _, e = compiler.compile('_repl(1)\n', resolve)
  assert(e and e:find("unknown function"), tostring(e))
  assert(compiler.compile('_repl(1)\n', resolve, { repl = true }), "the console may use _repl")
  assert(compiler.compile('def _join(a):\n    return a\nprint(_join(1))\n', resolve), "_join is an ordinary name")
end)

test("1.2.1 review: sorting is correct and its work is counted", function()
  -- the C fast paths give the same result as the merge sort
  local items = {}
  local seed = 12345
  for i = 1, 300 do
    seed = (seed * 1103515245 + 12345) % 2147483648
    items[i] = tostring(seed % 50 - 25)
  end
  local list = table.concat(items, ", ")
  local vm = run("a = [" .. list .. "]\n"
    .. "b = sorted(a)\nc = sorted(a, reverse=True)\n"
    .. "d = sorted([(v, i) for i, v in enumerate(a)], key=lambda p: p[0])\n"
    .. "e = sorted([(v, i) for i, v in enumerate(a)], key=lambda p: p[0], reverse=True)\n"
    .. "f = sorted([str(v) for v in a])\ng = sorted([v + 0.5 for v in a])\n"
    .. "ok = all([b[i] <= b[i + 1] for i in range(len(b) - 1)])\n"
    .. "okr = all([c[i] >= c[i + 1] for i in range(len(c) - 1)])\n"
    .. "stable = all([d[i][0] < d[i + 1][0] or (d[i][0] == d[i + 1][0] and d[i][1] < d[i + 1][1]) for i in range(len(d) - 1)])\n"
    .. "stabler = all([e[i][0] > e[i + 1][0] or (e[i][0] == e[i + 1][0] and e[i][1] < e[i + 1][1]) for i in range(len(e) - 1)])\n"
    .. "oks = all([f[i] <= f[i + 1] for i in range(len(f) - 1)])\n"
    .. "okf = all([g[i] <= g[i + 1] for i in range(len(g) - 1)]) and str(g[0])[-2:] == \".5\"\n"
    .. "mixed = sorted([2, 1.5, True, 0])\nz = sorted([0.0, -0.0])\n", { ticks = 100000 })
  assert(vm.status == "halted", tostring(vm.error))
  for _, name in ipairs({ "ok", "okr", "stable", "stabler", "oks", "okf" }) do eq(var(vm, name), true, name) end
  eq(gshow(vm, "mixed"), "[0, True, 1.5, 2]")
  eq(gshow(vm, "z"), "[0.0, -0.0]")
  -- a merge sort is charged per comparison: one too big for a step stops with an error
  vm = run("a = [[i % 7, i] for i in range(60000)]\nb = sorted(a)\n", { ticks = 100000 })
  assert(vm.error and vm.error:find("operation too large"), tostring(vm.error))
  -- building a set of many tuples in one step does too, one by one is fine
  vm = run("a = [(i, i) for i in range(20000)]\nb = set(a)\n", { ticks = 100000 })
  assert(vm.error and vm.error:find("operation too large"), tostring(vm.error))
  vm = run("b = set()\nfor i in range(20000):\n    b.add((i, i))\nn = len(b)\n", { ticks = 100000 })
  eq(var(vm, "n"), 20000)
  -- (0,) and (-0.0,) are the same key
  vm = run("d = {(0,): 1}\nx = d[(-0.0,)]\nc = dict(d)\nc[(1,)] = 2\nn = len(d)\nm = len(c)\n")
  eq(var(vm, "x"), 1)
  eq(var(vm, "n"), 1)
  eq(var(vm, "m"), 2)
end)

test("1.2.1 review: memory limit", function()
  local vm = run("a = []\nwhile True:\n    a.append([0] * 99999)\n", { ticks = 100000, budget = 1000 })
  assert(vm.error and vm.error:find("out of memory"), tostring(vm.error))
  -- shared objects are counted once
  vm = run("r = [0] * 99999\na = [r] * 99999\nb = [a] * 99999\nn = 0\nwhile n < 30000:\n    n += 1\n",
    { ticks = 100000, budget = 1000 })
  eq(vm.status, "halted", vm.error)
  assert(vm.mem and vm.mem < vm_mod.MAX_MEMORY, tostring(vm.mem))
end)

test("1.2.1 review: library names can't hold rich text", function()
  local lib = require("script.library")
  local name, e = lib.clean_name("loader [img=item/coal]")
  eq(name, nil)
  eq(e[1], "macroprocessor.lib-err-brackets")
  eq(lib.clean_name("  " .. string.rep(" ", 50000) .. "x  "), "x")
end)

-- References (ref(), spec 5.3) -------------------------------------------------

local function plain_log(vm)
  local l = {}
  for _, line in ipairs(vm.log) do l[#l + 1] = (line:gsub("^\2%[%d+%] ", "")) end
  return table.concat(l, "|")
end

test("ref: signal references read live and act like numbers", function()
  local vm = run(table.concat({
    "s = ref(input.red.A)",
    "w = ref(input.green)",
    "a = []",
    "for i in range(3):",
    "    a.append(s + 0)",
    "    wait()",
    "b = s * 2 + w.B",
    "c = s > 5 and w['B'] == 7",
    "d = [abs(-s), int(s), str(s), f'{s}', type(s), type(w), repr(s), repr(w)]",
    "e = sorted([w.B, s, 3])",
    "f = -s + (not s) + (+s)",
    "g = 'x' * w.B if s else 0",
    "h = [10, 20, 30, 40, 50, 60, 70, 80][w.B]",
    "print(s, w)",
  }, "\n"), { on_tick = function(t, h)
      h.red["virtual:signal-A"] = t
      h.green["virtual:signal-B"] = 7
    end })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "a"), "[0, 1, 2]")
  eq(var(vm, "b"), 3 * 2 + 7)
  eq(var(vm, "c"), false)
  eq(gshow(vm, "d"), "[3, 3, '3', '3', 'signal_ref', 'wire_ref', 'ref(input.red.A)', 'ref(input.green)']")
  eq(gshow(vm, "e"), "[ref(input.red.A), 3, ref(input.green.B)]") -- sorted by value, refs kept
  eq(var(vm, "f"), 0)
  eq(var(vm, "g"), "xxxxxxx")
  eq(var(vm, "h"), 80)
  eq(plain_log(vm), "3 {'signal-B': 7}")
end)

test("ref: functions take wires and signals", function()
  local vm = run(table.concat({
    "def total(w):",
    "    return w.A + w['iron-plate']",
    "def pick(s):",
    "    return s * 10",
    "x = total(ref(input.red))",
    "y = total(ref(input))",
    "z = pick(ref(input.green.A)) + pick(ref(input).green.A)",
    "n = 'iron-plate'",
    "q = pick(ref(input.red[n]))",
    "r = [v for k, v in ref(input.red)]",
    "l = len(ref(input))",
    "k = 'iron-plate' in ref(input.red)",
    "i = ref(input.red).items()",
    "red = ref(input).red",
    "f = abs",
    "m = [f(ref(input.red.A)), max([ref(input.red.A), 0]) + 0, '{}'.format(ref(input.green.A))]",
  }, "\n"), { inputs = { red = { ["virtual:signal-A"] = 1, ["item:iron-plate"] = 2 },
    green = { ["virtual:signal-A"] = 4 } } })
  eq(vm.status, "halted", vm.error)
  eq(var(vm, "x"), 3)
  eq(var(vm, "y"), 7)
  eq(var(vm, "z"), 80)
  eq(var(vm, "q"), 20)
  eq(gshow(vm, "r"), "[2, 1]")
  eq(var(vm, "l"), 2)
  eq(var(vm, "k"), true)
  eq(gshow(vm, "i"), "[('iron-plate', 2), ('signal-A', 1)]")
  eq(gshow(vm, "red"), "ref(input.red)")
  eq(gshow(vm, "m"), "[1, 1, '4']")
end)

test("ref: writes through output references", function()
  local vm = run(table.concat({
    "def drive(w, n):",
    "    w.A = n",
    "    w['iron-plate'] = n * 2",
    "    w.B += 5",
    "    w.set('C', 1.9)",
    "    return int(w.A)",
    "x = drive(ref(output.red), 3)",
    "s = ref(output.green.D)",
    "s.set(9)",
    "y = s + 1",
    "o = ref(output)",
    "o.green = {'E': 4}",
    "o.red.F = 6",
    "clear(ref(output.red)) if False else None",
  }, "\n"))
  eq(vm.status, "halted", vm.error)
  eq(var(vm, "x"), 3)
  eq(var(vm, "y"), 10)
  local red, green = vm.outputs.red, vm.outputs.green
  eq(red["virtual:signal-A@normal"], 3)
  eq(red["item:iron-plate@normal"], 6)
  eq(red["virtual:signal-B@normal"], 5)
  eq(red["virtual:signal-C@normal"], 1)
  eq(red["virtual:signal-F@normal"], 6)
  eq(green["virtual:signal-E@normal"], 4)
  eq(green["virtual:signal-D@normal"], nil) -- replaced by o.green = ...
  vm = run("o = ref(output.red)\no.A = 1\no.B = 2\nclear(o)\no.C = 3\n")
  eq(vm.status, "halted", vm.error)
  eq(vm.outputs.red["virtual:signal-A@normal"], nil)
  eq(vm.outputs.red["virtual:signal-C@normal"], 3)
end)

test("ref: input references can't be written, and errors are clear", function()
  local function err(src)
    local vm = run(src)
    eq(vm.status, "error", "no error for " .. src)
    return vm.error
  end
  assert(err("w = ref(input.red)\nw.A = 1"):find("can't write through ref%(input.red.A%): input wires are read%-only"))
  assert(err("w = ref(input)\nw['A'] = 1"):find("read%-only"))
  assert(err("s = ref(input.A)\ns.set(1)"):find("read%-only"))
  assert(err("clear(ref(input))"):find("only output can be cleared"))
  assert(err("x = [1]\ny = x.foo"):find("'list' object has no attribute 'foo'"))
  assert(err("x = 5\nx.A = 1"):find("'int' object has no attribute 'A'"))
  assert(err("x = ref(5)"):find("ref%(%) takes a wire or a signal"))
  assert(err("w = ref(input)\nx = w['bogus']"):find("unknown signal"))
  assert(err("w = ref(input)\nd = {w.A: 1}"):find("can't be a dict key"))
  assert(err("w = ref(output)\nw.A = 'x'"):find("signal values must be numbers"))
  assert(compile_err("x = ref(input, output)"):find("ref%(%) takes one wire or signal"))
  assert(compile_err("x = ref"):find("'ref' can't be used as a value"))
  assert(compile_err("x = random.foo"):find("is a function"))
  -- a program's own ref still wins
  local vm = run("def ref(x):\n    return x + 1\ny = ref(1)\n")
  eq(var(vm, "y"), 2)
  vm = run("ref = 3\ny = ref + 1\n")
  eq(var(vm, "y"), 4)
end)

test("ref: waits and handlers watch references", function()
  local vm = run(table.concat({
    "def watch(s, w):",
    "    on_gt(s, 5, lambda sig, v: print('gt', sig, v, tick()))",
    "    on_change(w, lambda ch: print('change', ch, tick()))",
    "watch(ref(input.red.A), ref(input.green))",
    "r = ref(input.red)",
    "print(wait_gt(r.B, 0), tick())",
    "print(wait_eq('C', 1, r), tick())",
    "print(wait_any('D', r.E, wire=r), tick())",
    "print(wait_lt(r.A, 3, timeout=0))",
    "wait(3)",
    "halt()",
  }, "\n"), { on_tick = function(t, h)
      if t == 2 then h.red["virtual:signal-A"] = 9; h.green["virtual:signal-A"] = 1 end
      if t == 4 then h.red["virtual:signal-B"] = 2 end
      if t == 6 then h.green["virtual:signal-C"] = 1 end -- wrong wire
      if t == 7 then h.red["virtual:signal-C"] = 1 end
      if t == 9 then h.red["virtual:signal-E"] = 4 end
    end })
  eq(vm.status, "halted", vm.error)
  eq(plain_log(vm), "gt signal-A 9 2|change [('signal-A', 1)] 2|('signal-B', 2) 4|change [('signal-C', 1)] 6|"
    .. "('signal-C', 1) 7|('signal-E', 4) 9|None")
  -- signals on different wires, and output references, are errors
  local function err(src)
    local v = run(src)
    eq(v.status, "error", "no error for " .. src)
    return v.error
  end
  assert(err("wait_gt(ref(input.red.A), 0, ref(input.green))"):find("all signals must be on the same wire"))
  assert(err("wait_any(ref(input.red.A), ref(input.green.B))"):find("all signals must be on the same wire"))
  assert(err("wait_gt(ref(input.red.A), 0, wire=input.green)"):find("all signals must be on the same wire"))
  assert(err("on_gt(ref(output.A), 0, print)"):find("watches input signals, not ref%(output.A%)"))
  assert(err("w = ref(output)\nwait_change(w)"):find("wire must be input, input.red or input.green, or a ref"))
  assert(err("w = 5\nwait_change(wire=w)"):find("wire must be"))
  assert(compile_err("wait_lt('A', 5, 3)"):find("wire must be"))
  assert(compile_err("w = ref(input)\nwait_gt('A', 1, input.red, wire=w)"):find("the wire is given twice"))
  assert(compile_err("w = ref(input)\nwait_power(w)"):find("takes"))
end)

test("ref: references survive save/load and count for memory", function()
  local src = table.concat({
    "def f(s, o):",
    "    while True:",
    "        o.A = s * 2",
    "        wait()",
    "f(ref(input.red.B), ref(output.green))",
  }, "\n")
  local prog = assert(compiler.compile(src, resolve))
  local vm = vm_mod.new(prog)
  local host = make_host()
  for t = 0, 5 do
    host.now = t
    host.red["virtual:signal-B"] = t
    vm_mod.wake(vm, t, host)
    vm_mod.run(vm, host, 100)
  end
  local restored = load("return " .. serialize(vm))()
  for t = 6, 8 do
    host.now = t
    host.red["virtual:signal-B"] = t
    vm_mod.wake(restored, t, host)
    vm_mod.run(restored, host, 100)
  end
  eq(restored.status, "waiting", restored.error)
  eq(restored.outputs.green["virtual:signal-A@normal"], 16)
  -- a handler watching a reference keeps watching after a load
  vm = vm_mod.new(assert(compiler.compile("s = ref(input.green.A)\non_gt(s, 0, lambda: print('hit', tick()))\n",
    resolve)))
  host = make_host()
  vm_mod.wake(vm, 0, host)
  vm_mod.run(vm, host, 100)
  restored = load("return " .. serialize(vm))()
  for t = 1, 4 do
    host.now = t
    if t == 3 then host.green["virtual:signal-A"] = 1 end
    vm_mod.wake(restored, t, host)
    if restored.status == "running" then vm_mod.run(restored, host, 100) end
  end
  eq(plain_log(restored), "end of program, waiting for events|hit 3")
  -- a reference counts as one item, however many signals its wire has
  vm = run("a = [ref(input.red.A)] * 1000\nb = [ref(input)] * 1000\nc = [ref(input.red[str('A')]) for i in range(1000)]\n")
  eq(vm.status, "halted", vm.error)
  local m = vm_mod.memory(vm)
  assert(m < 4100, tostring(m)) -- 3 lists of 1000, plus the 1000 refs in c
end)

test("ref: whole-wire reads through a reference cost like input", function()
  local inputs = { red = {} }
  for i = 1, 400 do inputs.red["item:thing-" .. i] = i end
  local function steps(src)
    local prog = assert(compiler.compile(src, resolve))
    local vm = vm_mod.new(prog)
    local host = make_host(inputs)
    return vm_mod.run(vm, host, 100000)
  end
  local direct = steps("x = len(input.red)\n")
  local via = steps("w = ref(input.red)\nx = len(w)\n")
  assert(direct >= 100, tostring(direct))
  assert(math.abs(via - direct) <= 4, direct .. " vs " .. via)
end)

test("ref: help", function()
  local help = require("script.help")
  assert(help.raw("ref"):find("^## ref%(x%)"))
  local vm = run("help(ref)\nhelp('ref')\n")
  eq(vm.status, "halted", vm.error)
  assert(table.concat(vm.log, "\n"):find("A live reference"))
end)

test("ref: existing programs compile to the same bytecode", function()
  -- the waits and attribute changes only add code paths for references
  local prog = assert(compiler.compile("on_lt(input.red.A, 5, lambda: 0)\nwait_gt('B', 1, input.green)\n"
    .. "wait_any('A', 'B', wire=input.red)\nx = input.red['A']\noutput.A = 1\n", resolve))
  for _, ins in ipairs(prog.code) do
    assert(ins[1] ~= "SREF" and ins[1] ~= "GETATTR" and ins[1] ~= "SETATTR" and ins[3] ~= "dyn", ins[1])
  end
end)

-- Imports (spec 6.5) -------------------------------------------------------------

local function lib_of(t) return function(name) return t[name] end end

-- Run with library programs t available to import.
local function run_lib(src, t, opts)
  opts = opts or {}
  local prog, err = compiler.compile(src, resolve, { modules = lib_of(t) })
  assert(prog, err)
  local vm = vm_mod.new(prog)
  local host = make_host(opts.inputs)
  for tk = 0, (opts.ticks or 100) do
    host.now = tk
    vm_mod.wake(vm, tk, host)
    if vm.status == "running" then vm_mod.run(vm, host, 100000) end
    if vm.status == "halted" or vm.status == "error" then break end
  end
  return vm, prog
end

local function lib_err(src, t)
  local prog, err = compiler.compile(src, resolve, { modules = lib_of(t) })
  assert(not prog, "expected compile error")
  return err
end

local HYST = [[
low = 10
high = 20
state = False

def setup(lo, hi):
    global low, high
    low, high = lo, hi

def update(v):
    global state
    if v < low:
        state = True
    elif v > high:
        state = False
    return state
]]

test("imports: import x and x.name", function()
  local vm = run_lib("import hysteresis\nhysteresis.setup(5, 50)\na = hysteresis.update(3)\n"
    .. "b = hysteresis.update(30)\nc = hysteresis.update(60)\nlo = hysteresis.low\n", { hysteresis = HYST })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "a"), "True")
  eq(gshow(vm, "b"), "True")
  eq(gshow(vm, "c"), "False")
  eq(gshow(vm, "lo"), "5")
  -- the module's globals live under its name, apart from the program's own
  eq(gshow(vm, "hysteresis.state"), "False")
end)

test("imports: from x import y, as, and the program's own names", function()
  local vm = run_lib("from hysteresis import setup, update as upd, high\nlow = 'mine'\n"
    .. "setup(1, 2)\na = upd(0)\nh = high\n", { hysteresis = HYST })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "a"), "True")
  eq(gshow(vm, "low"), "'mine'") -- the program's low is not the module's
  eq(gshow(vm, "hysteresis.low"), "1")
  eq(gshow(vm, "h"), "20") -- a variable is copied at the import, like Python
  -- keyword arguments and defaults work through the alias (it is the same function)
  vm = run_lib("from m import f\nx = f(b=2)\n", { m = "def f(a=1, b=0):\n    return a * 10 + b\n" })
  eq(gshow(vm, "x"), "12")
  -- import x as y, functions as values, lambdas and comprehensions in modules
  vm = run_lib("import m as k\ng = k.f\nx = g(3)\ny = k.sq\n", { m = "def f(n):\n    return [i * i for i in range(n)]\n"
    .. "sq = list(map_(lambda v: v + 1, f(3)))\n".. "def map_(fn, xs):\n    return [fn(x) for x in xs]\n" })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "x"), "[0, 1, 4]")
  eq(gshow(vm, "y"), "[1, 2, 5]")
end)

test("imports: module code runs once, where it is first imported", function()
  local lib = {
    a = "print('a')\nimport c\nn = c.n\n",
    b = "print('b')\nimport c\n",
    c = "print('c')\nn = 7\n",
  }
  local vm = run_lib("print('start')\nimport a\nimport b, c\nfrom a import n\nprint(n)\n", lib)
  eq(vm.status, "halted", vm.error)
  local out = {}
  for _, l in ipairs(vm.log) do out[#out + 1] = l:match("%] (.*)$") end
  eq(table.concat(out, ","), "start,a,c,b,7")
  -- nested access: a.c.n
  vm = run_lib("import a\nx = a.c.n\n", lib)
  eq(gshow(vm, "x"), "7")
end)

test("imports: modules can't see the program's names, or each other's", function()
  -- x is the program's, so m's x is a different (never assigned) name
  local e = lib_err("x = 1\nimport m\n", { m = "y = x\n" })
  assert(e:find("^2:1: in m, line 1:5: name 'x' is never assigned"), e)
  -- builtins, math, random and ref still work in a module
  local vm = run_lib("import m\nx = m.f()\n", { m = "def f():\n    return [abs(-1), math.floor(2.5), random.randint(3, 3), len('ab')]\n" })
  eq(gshow(vm, "x"), "[1, 2, 3, 2]")
  -- outputs and inputs are shared: they are the processor's wires
  vm = run_lib("import m\nm.go()\n", { m = "def go():\n    output.A = input.B + 1\n" }, { inputs = { red = { ["virtual:signal-B"] = 4 } } })
  eq(vm.status, "halted", vm.error)
  eq(vm.outputs.red["virtual:signal-A@normal"], 5)
end)

test("imports: errors", function()
  local lib = { h = HYST, bad = "x = (\n", cyc1 = "import cyc2\n", cyc2 = "import cyc1\n", self = "import self\n",
    rt = "def f():\n    return 1 // 0\n" }
  assert(lib_err("import nope\n", lib):find("^1:8: no program called 'nope' in My programs"))
  assert(lib_err("x = 1\nimport bad\n", lib):find("^2:1: in bad, line 1:1: unclosed bracket"))
  assert(lib_err("import cyc1\n", lib):find("import cycle: cyc1 %-> cyc2 %-> cyc1"))
  assert(lib_err("import self\n", lib):find("import cycle: self %-> self"))
  assert(lib_err("import h\nh.nope()\n", lib):find("^2:%d+: 'h' has no 'nope'"))
  assert(lib_err("from h import nope\n", lib):find("'h' has no 'nope'"))
  assert(lib_err("import h\nprint(h)\n", lib):find("'h' is a module"))
  assert(lib_err("import h\nh = 1\n", lib):find("imported and also assigned"))
  assert(lib_err("from h import setup\nsetup = 1\n", lib):find("imported and also assigned"))
  assert(lib_err("from h import setup\nfor setup in range(2): pass\n", lib):find("imported and also assigned"))
  assert(lib_err("from h import setup\ndef f():\n    global setup\n    setup = 1\n", lib):find("imported and also assigned"))
  -- a local of the same name hides the import, like Python
  eq(gshow(run_lib("from h import setup\ndef f():\n    setup = 2\n    return setup\nx = f()\n", lib), "x"), "2")
  assert(lib_err("import h as print\n", lib):find("built%-in name"))
  assert(lib_err("if True:\n    import h\n", lib):find("top level"))
  assert(lib_err("def f():\n    import h\n", lib):find("top level"))
  assert(lib_err("from h import *\n", lib):find("not supported"))
  assert(lib_err("from math import floor\n", lib):find("not supported"))
  assert(compile_err("import h\n"):find("only works in a program")) -- no library (console of a test)
  -- the size limits count imported code
  local big = string.rep("x = 1\n", 6000)
  assert(lib_err("import big\n", { big = big }):find("too long with its imports"))
  -- a runtime error in a module names it
  local vm = run_lib("import rt\nrt.f()\n", lib)
  eq(vm.status, "error")
  assert(vm.error:find("^line 2 of rt in rt%.f%(%)"), vm.error)
end)

test("imports: shared programs", function()
  local lib = {
    hyst = "def f():\n    return 'private'\n",
    ["shared.hyst"] = "def f():\n    return 'shared'\n",
    ["shared.util"] = "import shared.hyst\ndef g():\n    return shared.hyst.f() + '!'\n",
    ["shared.bad"] = "import hyst\n",
  }
  -- a private and a shared program of the same name are different modules
  local vm = run_lib("import hyst\nimport shared.hyst\na = hyst.f()\nb = shared.hyst.f()\n", lib)
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "a"), "'private'")
  eq(gshow(vm, "b"), "'shared'")
  -- import shared.x as y, from shared import x, from shared.x import f
  vm = run_lib("import shared.hyst as h\nfrom shared import util\nfrom shared.util import g\n"
    .. "a = h.f()\nb = util.g()\nc = g()\n", lib)
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "a") .. gshow(vm, "b") .. gshow(vm, "c"), "'shared''shared!''shared!'")
  -- the snapshot keys say which library each program came from
  local _, prog = run_lib("import hyst\nfrom shared import util\n", lib)
  assert(prog.imports.hyst and prog.imports["shared.util"] and prog.imports["shared.hyst"])
  -- only the shared programs that were imported are under shared.
  assert(lib_err("import shared.hyst\nx = shared.util.g()\n", lib):find("shared.util isn't imported here"))
  assert(lib_err("import shared\n", lib):find("import shared.name"))
  assert(lib_err("import a.b\n", lib):find("only shared.name can have a dot"))
  assert(lib_err("import shared.bad\n", lib):find("can only import shared programs"))
  assert(lib_err("import shared.nope\n", lib):find("no program called 'nope' in the Shared library"))
  -- shared is an ordinary name in a program that doesn't import it
  eq(gshow(run("shared = 3\n"), "shared"), "3")
end)

test("imports: help", function()
  local vm = run("help(import)\nhelp(from)\nhelp('import')\n")
  eq(vm.status, "halted", vm.error)
  local _, n = table.concat(vm.log, "\n"):gsub("Uses another library program", "")
  eq(n, 3)
  local help = require("script.help")
  for line in help.raw("import"):gmatch("[^\n]+") do assert(#line <= 80, line) end
  assert(help.raw(nil):find("help%(import%)"))
end)

test("imports: the snapshot and unchanged bytecode", function()
  local prog = assert(compiler.compile("from h import update\nx = update(1)\n", resolve, { modules = lib_of({ h = HYST }) }))
  eq(prog.imports.h, HYST)
  eq(prog.modules[1], "h")
  -- compiling again from the snapshot gives the same program
  local again = assert(compiler.compile("from h import update\nx = update(1)\n", resolve, { modules = lib_of(prog.imports) }))
  local function same(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return a == b end
    for k, v in pairs(a) do if not same(v, b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
  end
  assert(same(prog.code, again.code) and same(prog.consts, again.consts))
  -- a program without imports compiles exactly as before: no modules, no snapshot
  local plain = assert(compiler.compile("x = 1\n", resolve, { modules = lib_of({}) }))
  assert(plain.modules == nil and plain.imports == nil)
  -- a comment-only change to the module changes line numbers but not the bytecode
  local edited = assert(compiler.compile("from h import update\nx = update(1)\n", resolve,
    { modules = lib_of({ h = "# hysteresis\n" .. HYST }) }))
  assert(same(prog.code, edited.code))
  assert(not same(prog.lines, edited.lines))
  eq(compiler.LINE_BASE, vm_mod.LINE_BASE)
end)


test("imports: breakpoint(), ref in, and errors in a module's own names", function()
  -- breakpoint() is a builtin in a module too
  local prog = assert(compiler.compile("import m\nm.f()\n", resolve,
    { modules = lib_of({ m = "def f():\n    breakpoint()\n" }) }))
  local has_break = false
  for _, ins in ipairs(prog.code) do if ins[1] == "BREAK" then has_break = true end end
  assert(has_break)
  -- errors name a module's names as its author wrote them
  local e = lib_err("import m\n", { m = "a = 1\nb = nope\n" })
  assert(e:find("name 'nope' is never assigned", 1, true), e)
  e = lib_err("import shared.m\n", { ["shared.m"] = "def f():\n    return nope\n" })
  assert(e:find("in shared.m, line 2:12: name 'nope'", 1, true), e)
  -- a module's function can't be replaced from outside, where it is written; variables can
  e = lib_err("import m\nm.f = 3\n", { m = "def f():\n    return 1\n" })
  eq(e, "2:3: can't assign to 'f', it is a function of m")
  local vm = run_lib("import m\nm.x = 3\ny = m.get()\n", { m = "x = 1\ndef get():\n    return x\n" })
  eq(gshow(vm, "y"), "3")
  -- a function that is also assigned is reported at its def, not at 1:1
  local _, e2 = compiler.compile("x = 1\ndef f():\n    pass\nf = 2\n", resolve)
  eq(e2, "2:1: 'f' is both a function and a variable")
  -- a signal reference on the left of `in` is its value
  vm = run("x = ref(input.A) in {1, 2}\ny = ref(input.A) in [5]\n",
    { inputs = { red = { ["virtual:signal-A"] = 2 } } })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "x"), "True")
  eq(gshow(vm, "y"), "False")
end)

-- control.lua with stand-ins for the game, for the library and processor paths.
local function with_control(fn)
  local saved = {}
  for _, k in ipairs({ "defines", "script", "remote", "commands", "storage", "game", "prototypes", "settings" }) do
    saved[k] = _G[k]
  end
  local saved_gui = package.loaded["script.gui"]
  local function anything()
    local p
    p = setmetatable({}, { __index = function() return p end, __call = function() return p end })
    return p
  end
  local handlers, api = {}, nil
  _G.defines = setmetatable({}, { __index = function(_, k)
    return setmetatable({}, { __index = function(_, k2) return k .. "." .. k2 end })
  end })
  local reg = 0
  _G.script = { on_event = function(e, f) handlers[e] = f end, on_init = function(f) handlers.init = f end,
    on_configuration_changed = function(f) handlers.conf = f end, on_load = function() end,
    on_nth_tick = function() end, register_on_object_destroyed = function() reg = reg + 1 return reg end }
  _G.remote = { add_interface = function(_, t) api = t end }
  _G.commands = { add_command = function() end }
  _G.storage = {}
  local players = {}
  _G.game = { tick = 0, get_player = function(i) return players[i] end, players = players }
  _G.prototypes = anything()
  local forces = { { index = 1 }, { index = 2 } }
  local gui_stub = setmetatable({}, { __index = function() return function() end end })
  gui_stub.console_lines = function(proc)
    if proc.vm then return proc.vm.log end
    proc.console = proc.console or {}
    return proc.console
  end
  gui_stub.source_text = function(p) return p.text end
  gui_stub.library_current = function(p) return p.cur, p.cur_shared or false end
  gui_stub.set_library_current = function(p, n, sh) p.cur, p.cur_shared = n, sh end
  gui_stub.library_message = function(p, m) p.msg = m end
  gui_stub.library_name_field = function() return nil end
  package.loaded["script.gui"] = gui_stub
  local ok, e = pcall(function()
    assert(loadfile("control.lua"))()
    handlers.init()
    local unit = 100
    local h = { lib = require("script.library"), forces = forces, api = function() return api end }
    function h.player(i, force)
      players[i] = setmetatable({ index = i, name = "P" .. i, force = forces[force or 1], mod_settings = {} },
        { __index = anything() })
      return players[i]
    end
    function h.build(ev, force)
      unit = unit + 1
      local entity = setmetatable({ valid = true, unit_number = unit, name = "macroprocessor",
        force = forces[force or 1], position = { x = unit, y = 0 }, surface_index = 1 }, { __index = anything() })
      ev.entity = entity
      -- (what a blueprint can carry onto the entity before the event)
      if ev.combinator_description then entity.combinator_description, ev.combinator_description = ev.combinator_description, nil end
      if ev.last_user then entity.last_user, ev.last_user = ev.last_user, nil end
      handlers[defines.events.on_built_entity](ev)
      return storage.processors[unit], entity
    end
    function h.click(player, action, proc)
      storage.open_guis[player.index] = proc.entity.unit_number
      handlers[defines.events.on_gui_click]({ player_index = player.index,
        element = { valid = true, tags = { mp_action = action } } })
    end
    function h.console(player, proc, line)
      storage.open_guis[player.index] = proc.entity.unit_number
      handlers[defines.events.on_gui_confirmed]({ player_index = player.index, element = { valid = true,
        name = "mp_console_input", text = line, focus = function() end } })
    end
    function h.paste(player_index, src, dst)
      handlers[defines.events.on_entity_settings_pasted]({ player_index = player_index, source = src, destination = dst })
    end
    function h.imported(proc, name)
      local id = proc.import_ids and proc.import_ids[name]
      return id and storage.import_texts[id]
    end
    function h.tick(t) game.tick = t end
    function h.remove_player(i)
      players[i] = nil
      handlers[defines.events.on_player_removed]({ player_index = i })
    end
    function h.configuration_changed() handlers.conf() end
    fn(h)
  end)
  for k, v in pairs(saved) do _G[k] = v end
  package.loaded["script.gui"] = saved_gui
  if not ok then error(e, 0) end
end

local function says(proc, text)
  for _, line in ipairs(proc.vm and proc.vm.log or {}) do
    local s = type(line) == "table" and (line.text or line[1]) or line
    if tostring(s):find(text, 1, true) then return true end
  end
  return false
end

test("library: a processor keeps the imported text it carries", function()
  with_control(function(h)
    local lib, api = h.lib, h.api()
    local a, b = h.player(1), h.player(2)
    lib.save(lib.private(1), "helper", "def f():\n    return 'A'\n", "P1", 0)
    lib.save(lib.private(2), "helper", "def f():\n    return 'B'\n", "P2", 0)
    lib.save(lib.shared(1), "util", "def g():\n    return 'one'\n", "P1", 0)
    lib.save(lib.shared(2), "util", "def g():\n    return 'two'\n", "P1", 0)
    local prog = "import helper\nimport shared.util\nprint(helper.f(), shared.util.g())\n"
    local p1 = h.build({ player_index = 1 })
    eq(api.set_source(p1.entity.unit_number, prog, 1), nil)
    eq(p1.import_owner, 1)
    -- a teammate's Reset with the same text keeps A's texts, even with a helper of their own
    b.text = prog
    h.click(b, "reset", p1)
    eq(p1.vm.status, "running", p1.compile_error)
    eq(h.imported(p1, "helper"), "def f():\n    return 'A'\n")
    eq(p1.import_owner, 1)
    -- so does the owner's Reset after deleting it from My programs
    lib.delete(lib.private(1), "helper")
    a.text = prog
    h.click(a, "reset", p1)
    eq(p1.vm.status, "running", p1.compile_error)
    -- edited text takes the owner's library (whoever presses Run), then what it carried
    lib.save(lib.private(1), "helper", "def f():\n    return 'A2'\n", "P1", 0)
    a.text = prog .. "\n"
    h.click(a, "reset", p1)
    eq(h.imported(p1, "helper"), "def f():\n    return 'A2'\n")
    -- a teammate editing it gets the helper it carries: not their own, and not a newer one
    -- from A's My programs (only A can take those); A stays the owner
    lib.save(lib.private(1), "helper", "def f():\n    return 'A3'\n", "P1", 0)
    b.text = prog .. "\n\n"
    h.click(b, "reset", p1)
    eq(p1.vm.status, "running", p1.compile_error)
    eq(h.imported(p1, "helper"), "def f():\n    return 'A2'\n")
    eq(p1.import_owner, 1)
    lib.delete(lib.private(1), "helper")
    b.text = prog .. "\n\n\n"
    h.click(b, "reset", p1)
    eq(p1.vm.status, "running", p1.compile_error)
    eq(h.imported(p1, "helper"), "def f():\n    return 'A2'\n")
    eq(p1.import_owner, 1)
    -- a blueprint built by B, and a paste by B, run A's texts, not B's own or the library's
    lib.save(lib.private(2), "helper", "def f():\n    return 'B'\n", "P2", 0)
    lib.save(lib.shared(1), "util", "def g():\n    return 'saved, not deployed'\n", "P1", 0)
    local tags = { macroprocessor_source = p1.source, macroprocessor_imports = {
      helper = h.imported(p1, "helper"), ["shared.util"] = h.imported(p1, "shared.util") } }
    local p2 = h.build({ player_index = 2, tags = tags })
    eq(h.imported(p2, "helper"), "def f():\n    return 'A2'\n")
    eq(h.imported(p2, "shared.util"), "def g():\n    return 'one'\n")
    local p3 = h.build({ player_index = 2 })
    h.paste(2, p1.entity, p3.entity)
    eq(h.imported(p3, "helper"), "def f():\n    return 'A2'\n")
    eq(p3.import_owner, 1) -- owned like the original
    -- another force's blueprint keeps its texts too
    local p4 = h.build({ tags = tags }, 2)
    eq(h.imported(p4, "shared.util"), "def g():\n    return 'one'\n")
    -- a blueprint without a text it needs still takes it from the library
    local p5 = h.build({ player_index = 2, tags = { macroprocessor_source = "import shared.util\n" } })
    eq(h.imported(p5, "shared.util"), "def g():\n    return 'saved, not deployed'\n")
  end)
end)

test("library: Save and deploy checks the code and stays on the player's force", function()
  with_control(function(h)
    local lib, api = h.lib, h.api()
    local a, b = h.player(1), h.player(2)
    lib.save(lib.shared(1), "u", "x = 1\n", "P1", 0)
    lib.save(lib.private(1), "helper", "def f():\n    return 1\n", "P1", 0)
    local p1 = h.build({ player_index = 1 })
    api.set_source(p1.entity.unit_number, "import shared.u\nimport helper\nprint(shared.u.x, helper.f())\nwait(100)\n", 1)
    eq(p1.vm.status, "running", p1.compile_error)
    -- code that doesn't compile is neither saved nor deployed
    b.text, b.cur, b.cur_shared = "x = (\n", "u", true
    local vm = p1.vm
    h.click(b, "lib_deploy", p1)
    eq(b.msg[1], "macroprocessor.lib-deploy-error")
    eq(lib.get(lib.shared(1), "u").source, "x = 1\n")
    assert(p1.vm == vm)
    -- a good one is deployed
    b.text = "x = 2\n"
    h.click(b, "lib_deploy", p1)
    eq(b.msg[1], "macroprocessor.lib-deployed")
    eq(b.msg[3], 1)
    eq(h.imported(p1, "shared.u"), "x = 2\n")
    -- a player who moved to another force no longer deploys to the old one's processors
    a.force = h.forces[2]
    a.text, a.cur, a.cur_shared = "def f():\n    return 2\n", "helper", false
    vm = p1.vm
    h.click(a, "lib_deploy", p1)
    eq(a.msg[3], 0)
    assert(p1.vm == vm)
    eq(h.imported(p1, "helper"), "def f():\n    return 1\n")
  end)
end)

test("library: imported texts are kept once per map", function()
  with_control(function(h)
    local lib, api = h.lib, h.api()
    h.player(1)
    lib.save(lib.shared(1), "big", "x = 1\n" .. string.rep("# padding\n", 100), "P1", 0)
    local procs = {}
    for i = 1, 5 do
      procs[i] = h.build({ player_index = 1 })
      api.set_source(procs[i].entity.unit_number, "import shared.big\nprint(" .. i .. ")\n", 1)
    end
    local n = 0
    for _ in pairs(storage.import_texts) do n = n + 1 end
    eq(n, 1)
    eq(procs[1].import_ids["shared.big"], procs[5].import_ids["shared.big"])
    -- texts no processor uses any more go at the next sweep (here: a mod update)
    for i = 1, 5 do api.set_source(procs[i].entity.unit_number, "print(1)\n", 1) end
    h.configuration_changed()
    eq(next(storage.import_texts), nil)
    -- processors from development builds that kept the texts on the processor move over
    procs[1].import_ids, procs[1].imports = nil, { ["shared.big"] = "x = 5\n" }
    procs[1].source = "import shared.big\nprint(shared.big.x)\n"
    h.configuration_changed()
    eq(procs[1].imports, nil)
    eq(h.imported(procs[1], "shared.big"), "x = 5\n")
  end)
end)

test("library: every processor has an owner, and a removed owner leaves the carried copies", function()
  with_control(function(h)
    local lib, api = h.lib, h.api()
    local a, b = h.player(1), h.player(2)
    lib.save(lib.private(1), "helper", "def f():\n    return 'A'\n", "P1", 0)
    lib.save(lib.private(2), "helper", "def f():\n    return 'B'\n", "P2", 0)
    local prog = "import helper\nprint(helper.f())\nwait(100)\n"
    local p1 = h.build({ player_index = 1 })
    eq(p1.import_owner, nil)
    api.set_source(p1.entity.unit_number, prog, 1)
    eq(p1.import_owner, 1)
    -- a teammate's Run doesn't change it
    b.text = prog .. "\n"
    h.click(b, "reset", p1)
    eq(p1.import_owner, 1)
    -- a program without imports has an owner too
    local p2 = h.build({ player_index = 2, tags = { macroprocessor_source = "print(1)\n" } })
    eq(p2.import_owner, 2)
    -- the owner leaves the map: no owner, and it keeps running A's copy
    h.remove_player(1)
    eq(p1.import_owner, nil)
    b.text = p1.source
    h.click(b, "reset", p1)
    eq(p1.vm.status, "running", p1.compile_error)
    eq(h.imported(p1, "helper"), "def f():\n    return 'A'\n")
    -- whoever compiles it next owns it
    eq(p1.import_owner, 2)
  end)
end)

test("debug pane: the owner comes last", function()
  local gui = require("script.gui")
  local saved = { game = _G.game, settings = _G.settings, defines = _G.defines, storage = _G.storage }
  local ok, e = pcall(function()
    _G.storage = {}
    _G.game = { tick = 0, get_player = function(i) return i == 1 and { name = "Tekin" } or nil end }
    _G.settings = { global = { ["macroprocessor-instructions-per-tick"] = { value = 1000 } } }
    _G.defines = { wire_connector_id = { combinator_input_red = 1, combinator_input_green = 2 } }
    local function pane()
      local p = { children = {}, tags = {} }
      function p.add(spec)
        local el = { caption = spec.caption, style = {} }
        p.children[#p.children + 1] = el
        return el
      end
      function p.clear() p.children = {} end
      return p
    end
    local entity = { valid = true, unit_number = 1, get_signals = function() return {} end }
    local proc = { entity = entity, import_owner = 1 }
    local p = pane()
    gui.render_debug({ index = 1 }, p, proc)
    eq(p.children[#p.children - 1].caption, "Owner")
    eq(p.children[#p.children].caption, "Tekin")
    proc.import_owner = nil
    gui.render_debug({ index = 1 }, p, proc)
    eq(p.children[#p.children].caption, "(none yet)")
    proc.import_owner = 7 -- removed from the map
    p.tags = {}
    gui.render_debug({ index = 1 }, p, proc)
    eq(p.children[#p.children].caption, "(none yet)")
  end)
  for k, v in pairs(saved) do _G[k] = v end
  if not ok then error(e, 0) end
end)

test("locale: plurals use Factorio's __plural_for_parameter__N__{...}__ form", function()
  local n = 0
  for line in io.lines("locale/en/locale.cfg") do
    local rest = line
    while true do
      local s = rest:find("__plural", 1, true)
      if not s then break end
      local num, body, e = rest:match("^__plural_for_parameter__(%d+)__(%b{})__()", s)
      assert(num, "malformed plural: " .. line)
      assert(body:find("rest=", 1, true), "plural without rest=: " .. line)
      assert(line:find("__" .. num .. "__", 1, true), "plural for a parameter the line doesn't use: " .. line)
      n = n + 1
      rest = rest:sub(e)
    end
  end
  assert(n > 0)
end)

test("library sidebar: no My programs title, and header rows can't overflow", function()
  local gui = require("script.gui")
  local saved_log = _G.log
  _G.log = function() end
  local labels, heads = {}, {}
  local function element(spec)
    local e = { spec = spec or {}, style = {}, children = {} }
    function e.add(child_spec)
      local c = element(child_spec)
      e.children[#e.children + 1] = c
      if child_spec.type == "label" then labels[#labels + 1] = c end
      if child_spec.type == "flow" and child_spec.direction == "horizontal" then heads[#heads + 1] = c end
      return c
    end
    return e
  end
  local ok, e = pcall(gui.build_sidebar, element(), { index = 1 })
  _G.log = saved_log
  assert(ok, e)
  eq(#heads, 2)
  for _, h in ipairs(heads) do eq(h.style.width, 200 - 24) end
  for _, l in ipairs(labels) do
    local key = type(l.spec.caption) == "table" and l.spec.caption[1]
    assert(key ~= "macroprocessor.library-heading", "My programs still has a title")
    assert(l.style.horizontally_squashable, "a header caption can push the buttons out: " .. tostring(key))
  end
  eq(#labels, 1) -- only "Shared library"
end)

test("library: a teammate can't import the owner's other programs", function()
  with_control(function(h)
    local lib = h.lib
    local a, b = h.player(1), h.player(2)
    lib.save(lib.private(1), "secret", "KEY = 'A only'\n", "P1", 0)
    lib.save(lib.private(2), "mine", "X = 1\n", "P2", 0)
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = "print(1)\nwait(100)\n" } })
    eq(p.import_owner, 1)
    -- B's Run on edited text: plain names only from what it carries, and the error says why
    b.text = "import secret\nprint(secret.KEY)\n"
    h.click(b, "run", p)
    eq(p.vm, nil)
    assert(p.compile_error:find("no program called 'secret' on this processor: only its owner, P1, can import",
      1, true), p.compile_error)
    eq(h.imported(p, "secret"), nil)
    -- nor B's own programs (it is A's processor)
    b.text = "import mine\nprint(mine.X)\n"
    h.click(b, "run", p)
    assert(p.compile_error:find("no program called 'mine' on this processor", 1, true), p.compile_error)
    -- the failed text stays as the source: B's Reset of it, a paste by B, a clone and a
    -- mod update don't fill it from A's programs either
    b.text = "import secret\nprint(secret.KEY)\n"
    h.click(b, "run", p)
    h.click(b, "reset", p)
    eq(p.vm, nil)
    local q = h.build({ player_index = 2 })
    h.paste(2, p.entity, q.entity)
    eq(q.vm, nil)
    eq(h.imported(q, "secret"), nil)
    eq(q.import_owner, 1) -- owned like the original
    local c = h.build({ source = p.entity })
    eq(c.vm, nil)
    eq(c.import_owner, 1)
    h.configuration_changed()
    eq(p.vm, nil)
    eq(h.imported(p, "secret"), nil)
    -- B's console can't reach it either
    p.compile_error = nil
    h.console(b, p, "import secret")
    local found = false
    for _, l in ipairs(p.console or {}) do
      local t = type(l) == "table" and (l.text or l[1]) or l
      if tostring(t):find("only its owner, P1", 1, true) then found = true end
    end
    assert(found, "console error")
    eq(h.imported(p, "secret"), nil)
    -- A, the owner, can
    a.text = "import secret\nprint(secret.KEY)\nwait(100)\n"
    h.click(a, "run", p)
    eq(p.vm.status, "running", p.compile_error)
    eq(h.imported(p, "secret"), "KEY = 'A only'\n")
    -- and A's own paste of it fills a missing import from A's programs
    local r = h.build({ player_index = 1 })
    h.paste(1, p.entity, r.entity)
    eq(r.vm.status, "running", r.compile_error)
  end)
end)

test("library: copies of a processor without an owner have none", function()
  with_control(function(h)
    local a, b = h.player(1), h.player(2)
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(100)\n" } })
    h.remove_player(1)
    eq(p.import_owner, nil)
    local c = h.build({ source = p.entity, last_user = b })
    eq(c.vm.status, "running", c.compile_error)
    eq(c.import_owner, nil)
    local q = h.build({ player_index = 2, tags = { macroprocessor_source = "print(2)\n" } })
    eq(q.import_owner, 2)
    h.paste(2, p.entity, q.entity)
    eq(q.source, "wait(100)\n")
    eq(q.import_owner, nil)
  end)
end)

test("update: old processors get an owner once, and the development build's tooltip goes", function()
  with_control(function(h)
    local a, b = h.player(1), h.player(2)
    local dev = "Owner: P1\nPlain imports come from P1's My programs"
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(100)\n" } })
    local q = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(100)\n" } })
    p.import_owner, q.import_owner = nil, nil -- as a 1.2.0 save left them: no plain imports, no owner
    p.entity.last_user = setmetatable({ valid = true, index = 2 }, {})
    q.entity.last_user = false
    p.entity.combinator_description = dev
    q.entity.combinator_description = "a note of the player's own"
    storage.owners_given = nil
    h.configuration_changed()
    eq(p.import_owner, 2)
    eq(q.import_owner, nil)
    eq(p.entity.combinator_description, "")
    eq(q.entity.combinator_description, "a note of the player's own")
    -- once only: a processor that has lost its owner since stays without one
    h.remove_player(2)
    eq(p.import_owner, nil)
    h.configuration_changed()
    eq(p.import_owner, nil)
    -- a blueprint of a development build's processor brings the text: dropped on build
    local r = h.build({ player_index = 1, combinator_description = dev,
      tags = { macroprocessor_source = "wait(100)\n" } })
    eq(r.entity.combinator_description, "")
  end)
end)

print(string.format("%d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
