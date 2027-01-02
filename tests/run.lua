-- Plain-Lua tests. Run from the mod root:  lua tests/run.lua
-- This file has the unit tests of the lexer, parser, compiler, VM, library and editor text, and runs the
-- other test files at the end (see "Testing" in AGENTS.md).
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
compiler.strict = true -- (a mistake in the optimizer is an error)
local vm_mod = require("script.vm")

-- Every program the tests compile, for tests/releases.lua: { source, imports = the libraries it was
-- compiled with, name -> source }. The same program with other libraries is another one.
-- (opts.unrecorded: not this one)
local compiled, compiled_seen = {}, {}

-- The names in the import statements of a program, as opts.modules gets them.
local function import_names(source)
  local names = {}
  source = "\n" .. source
  for list in source:gmatch("\n[ \t]*import +([^\n#]+)") do
    for name in list:gmatch("[%w_.]+") do names[#names + 1] = name end
  end
  for from, list in source:gmatch("\n[ \t]*from +([%w_.]+) +import *([^\n]*)") do
    names[#names + 1] = from
    if from == "shared" then
      if list:sub(1, 1) == "(" then list = source:match("from +shared +import *(%b())") or list end
      for name in list:gmatch("[%w_]+") do names[#names + 1] = "shared." .. name end
    end
  end
  return names
end

do
  local real = compiler.compile
  compiler.compile = function(source, res, opts)
    local prog, err = real(source, res, opts)
    if type(source) == "string" and not (opts and (opts.repl or opts.unrecorded)) then
      local imports = prog and prog.imports
      if not prog and opts and opts.modules then
        -- it doesn't compile, but it may have in the last release: with all the libraries it can ask for
        imports = {}
        local function add(text)
          for _, name in ipairs(import_names(text)) do
            local lib = imports[name] == nil and opts.modules(name)
            if type(lib) == "string" then
              imports[name] = lib
              add(lib)
            end
          end
        end
        add(source)
      end
      local key, copy = { source }, nil
      for name, text in pairs(imports or {}) do
        copy = copy or {}
        copy[name] = text
        key[#key + 1] = name .. "\0" .. text
      end
      table.sort(key)
      key = source .. "\0\0" .. table.concat(key, "\0\0")
      if not compiled_seen[key] then
        compiled_seen[key] = true
        compiled[#compiled + 1] = { source = source, imports = copy }
      end
    end
    return prog, err
  end
end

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

-- Stub of the quality prototypes' levels (as in the base game, with a gap before legendary).
local QUALITY_LEVELS = { normal = 0, uncommon = 1, rare = 2, epic = 3, legendary = 5 }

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
        local base, quality = name:match("^(.*)@([^@]+)$") -- "item:iron-plate@rare"
        list[#list + 1] = { signal = { type = typ, name = base or name, quality = quality }, count = v }
      end
    end
    return list
  end
  h.resolve = resolve
  h.quality_level = function(name) return QUALITY_LEVELS[name] end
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
-- (a child process started by the determinism test runs only its probe)
local PROBE = arg and arg[1] == "--determinism-probe"
local function test(name, fn)
  if PROBE then return end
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

-- The error of a program that must not compile; `want` is text it must contain.
local function compile_err(src, want)
  local prog, err = compiler.compile(src, resolve)
  assert(not prog, "expected compile error")
  if want then assert(err:find(want, 1, true), "expected '" .. want .. "' in: " .. err) end
  return err
end

-- A program's console lines without their time stamps: one per line, or joined with "|".
local function joined(vm, sep)
  local l = {}
  for _, line in ipairs(vm.log) do l[#l + 1] = (line:gsub("^\2%[%d+%] ", "")) end
  return table.concat(l, sep)
end
local function lines(vm) return joined(vm, "\n") end
local function plain(vm) return joined(vm, "|") end

local function deepcopy(x, seen)
  if type(x) ~= "table" then return x end
  seen = seen or {}
  if seen[x] then return seen[x] end
  local r = {}
  seen[x] = r
  for k, v in pairs(x) do r[deepcopy(k, seen)] = deepcopy(v, seen) end
  return r
end

-- pcall(f), stopped with an error after about `max` Lua instructions. A hook that was there before (a
-- coverage tool's) is put back.
local function limited(max, f)
  local count = 0
  local hook, mask, every = debug.gethook()
  debug.sethook(function()
    count = count + 1000
    if count > max then error("took more than " .. max .. " Lua instructions", 0) end
  end, "", 1000)
  local ok, a, b = pcall(f)
  debug.sethook(hook, mask, every)
  return ok, a, b
end

-- Runs f() and fails when it takes more than `max` Lua instructions, or searches a long string
-- with a pattern that backtracks over spaces, like "%s+$" or "^%s*(.-)%s*$" (quadratic time).
-- Neither depends on the machine's speed.
local function bounded(max, f)
  local bad
  local saved = {}
  for _, name in ipairs({ "find", "match", "gmatch", "gsub" }) do
    local real = string[name]
    saved[name] = real
    string[name] = function(s, pattern, a, b, ...)
      if #tostring(s) > 10000 and not (name == "find" and b) then
        -- S: a run of spaces (or of anything)
        local p = pattern:gsub("%%s[%*%+%-]", "S"):gsub("%f[%%%.]%.[%*%+%-]", "S"):gsub("[()]", "")
        local _, runs = p:gsub("S", "")
        if runs > 1 or (runs == 1 and p:sub(1, 1) ~= "^" and p:sub(-1) ~= "S") then
          bad = bad or pattern
          error("slow pattern " .. pattern, 0) -- (now, not after a minute of searching)
        end
      end
      return real(s, pattern, a, b, ...)
    end
  end
  local ok, e = limited(max, f)
  for name, real in pairs(saved) do string[name] = real end
  if not ok then error(e, 0) end
  assert(not bad, "a pattern that backtracks on a long string: " .. tostring(bad))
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
  eq(show("round(2.5), round(3.5), round(2.675, 2), round(7)"), "(2, 4, 2.67, 7)")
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

test("chained assignment", function()
  local vm = run("a = b = c = 5\nx = y = [1]\ny.append(2)\nd = {}\nd['k'] = e = (1, 2)\np, q = r = (3, 4)\n"
    .. "output.A = n = 7\ndef f():\n    u = v = 1\n    v += 1\n    return (u, v)\nz = f()\n")
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "a") .. gshow(vm, "b") .. gshow(vm, "c"), "555")
  eq(gshow(vm, "x"), "[1, 2]") -- the same list
  eq(gshow(vm, "d") .. gshow(vm, "e"), "{'k': (1, 2)}(1, 2)")
  eq(gshow(vm, "p") .. gshow(vm, "q") .. gshow(vm, "r"), "34(3, 4)")
  eq(vm.outputs.red["virtual:signal-A@normal"], 7)
  eq(gshow(vm, "n") .. gshow(vm, "z"), "7(1, 2)")
  -- the value is computed once
  vm = run("n = 0\ndef f():\n    global n\n    n += 1\n    return n\na = b = f()\n")
  eq(gshow(vm, "a") .. gshow(vm, "b") .. gshow(vm, "n"), "111")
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

test("functions: comprehensions in parameter defaults", function()
  -- called with and without the argument, by name and through a function value
  local vm = run("def f(a=[i * 2 for i in range(3)]):\n    return a\nx = f()\ny = f([9])\ng = f\nz = g()\n")
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "x") .. gshow(vm, "y") .. gshow(vm, "z"), "[0, 2, 4][9][0, 2, 4]")
  -- a variable of the program with the same name isn't touched, and is still readable outside it
  vm = run("i = 7\nn = 2\ndef f(a=[i for i in range(n)], b=i):\n    return (a, b)\nx = f()\ng = f\ny = g()\nz = i\n")
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "x") .. gshow(vm, "y") .. gshow(vm, "z"), "([0, 1], 7)([0, 1], 7)7")
  -- nested ones with the same name, conditions, unpacking, dicts, sets and an outer first iterable
  vm = run("def f(a=[[i for i in range(i)] + [i] for i in range(3) if i], b={k: v for k, v in [('p', 1)]},\n"
    .. "      c={j for j in [1, 1]}):\n    return (a, b, c)\nx = f()\n")
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "x"), "([[0, 1], [0, 1, 2]], {'p': 1}, {1})")
  -- called from a function with locals of the same name, and with a lambda in the default
  vm = run("def f(a=[i for i in 'ab'], key=lambda i: [j + i for j in range(2)]):\n    return (a, key(5))\n"
    .. "def g():\n    i = 1\n    j = 2\n    r = f()\n    return (r, i, j)\nx = g()\n")
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "x"), "((['a', 'b'], [5, 6]), 1, 2)")
  -- the name exists only inside the comprehension
  assert(compile_err("def f(a=[i for i in range(3)]):\n    return i\nf()\n"):find("'i' is never assigned"))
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
  assert(help_text("help(wait)"):find("wait%(%[n%]%)"))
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
    return { mp_log_text = { valid = true, text = "", style = {}, tags = {} } }
  end
  local setting = { value = "game-time" }
  local player = { index = 1, mod_settings = { ["macroprocessor-console-time"] = setting } }
  local lines = { line, seq = 1 }
  local p = pane()
  gui.render_console(player, p, lines)
  eq(p.mp_log_text.text, "[01:02:03] hello")
  setting.value = "ticks"
  gui.render_console(player, p, lines)
  eq(p.mp_log_text.text, "[223380] hello")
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

test("console text box shows the log", function()
  local gui = require("script.gui")
  _G.storage = { console_follow = { [1] = true } }
  _G.game = { tick = 0 }
  local box = { valid = true, text = "", style = {}, tags = {} }
  local pane = { mp_log_text = box }
  local player = { index = 1 }
  local lines = {}
  vm_mod.append(lines, "a")
  vm_mod.append(lines, "")
  gui.render_console(player, pane, lines)
  eq(box.text, "a\n")
  eq(storage.pending_scroll[1], 1, "following: scroll to the new line")
  storage.pending_scroll = nil
  gui.render_console(player, pane, lines)
  eq(storage.pending_scroll, nil, "nothing new: no scroll")
  vm_mod.append(lines, string.rep("x", 200))
  gui.render_console(player, pane, lines)
  eq(box.text, "a\n\n" .. string.rep("x", 200))
  assert(box.style.width > gui.VIEW_W, "a long line widens the box")
  local old = vm_mod.LOG_LINES
  vm_mod.LOG_LINES = 3
  vm_mod.append(lines, "c")
  vm_mod.append(lines, "d")
  gui.render_console(player, pane, lines)
  eq(box.text, string.rep("x", 200) .. "\nc\nd")
  vm_mod.LOG_LINES = old
  vm_mod.clear_log(lines)
  vm_mod.append(lines, "\1Heading")
  gui.render_console(player, pane, lines)
  eq(box.text, "Heading", "help headings lose their marker")
  -- the box is as tall as its text, also with line breaks in a text: otherwise it gets a scroll bar of its own
  for i = 1, 30 do vm_mod.append(lines, "line " .. i) end
  gui.render_console(player, pane, lines)
  local plain = box.style.height
  vm_mod.append(lines, "one\ntwo\n\nfour")
  gui.render_console(player, pane, lines)
  eq(box.style.height, plain + 4 * 20)
  vm_mod.append(lines, string.rep("y", 60) .. "\n" .. string.rep("y", 60))
  gui.render_console(player, pane, lines)
  eq(box.style.height, plain + 6 * 20)
  assert(box.style.width < gui.VIEW_W, "only the longest line counts for the width")
  storage.console_follow[1] = nil
  storage.pending_scroll = nil
  vm_mod.append(lines, "e")
  gui.render_console(player, pane, lines)
  eq(storage.pending_scroll, nil, "not following: no scroll")
  _G.storage, _G.game = nil, nil
end)

test("limits: lists and dicts that hold themselves print and compare", function()
  -- self-referencing containers print and compare without crashing
  local vm = run("a = []\na.append(a)\nprint(a)\nb = a == a\nd = {}\nd['x'] = d\nprint(d)\n")
  eq(vm.status, "halted", vm.error)
  eq(vm.log[1], "\2[0] [[...]]")
  eq(vm.log[2], "\2[0] {'x': {...}}")
  -- two different self-referencing lists: error, not a Lua stack overflow
  vm = run("a = []\na.append(a)\nb = []\nb.append(b)\nc = a == b\n")
  eq(vm.status, "error")
  assert(vm.error:find("nesting depth"), vm.error)
end)

test("limits: strings, lists and operations that get too big are errors", function()
  -- a Lua error inside a builtin becomes a program error
  local vm = run("x = math.isclose(None, 1)\n")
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
end)

test("limits: big work costs steps, and one step can't do unbounded work", function()
  -- big work spreads over ticks instead of running in one
  local _, host = run('a = [[i] for i in range(20000)]\nb = [[i] for i in range(20000)]\nc = a == b\nhalt()\n', { budget = 64, ticks = 100000 })
  assert(host.now > 300, "deep compare should cost steps, took " .. host.now .. " ticks")
  _, host = run('a = list(range(50000))\ns = str(a)\nhalt()\n', { budget = 64, ticks = 100000 })
  assert(host.now > 100, "str() of a big list should cost steps, took " .. host.now .. " ticks")
  -- one step can't do unbounded work
  -- (rows shared, so the lists hold little memory but compare 300,000 elements)
  local vm = run('r = [0] * 1000\ns = [0] * 1000\na = [r] * 300\nb = [s] * 300\nc = a == b\n', { ticks = 200000 })
  assert(vm.error and vm.error:find("operation too large"), tostring(vm.error))
end)

test("limits: long str() output, errors and console lines are cut", function()
  -- str() output is capped
  local vm = run('s = str(list(range(50000)))\nn = len(s)\n', { ticks = 100000 })
  eq(var(vm, "n"), 100003)
  -- long error messages are cut
  vm = run('d = {}\nx = d["k" * 3000]\n')
  assert(#vm.error <= 520, #vm.error)
  -- console lines are cut
  vm = run('print("x" * 5000)\n')
  eq(#vm.log[1], vm_mod.MAX_LINE + 3)
end)

test("limits: deeply nested source is a compile error", function()
  -- deeply nested source is a compile error
  assert(compile_err("x = " .. string.rep("(", 500) .. "1" .. string.rep(")", 500) .. "\n"):find("nested too deeply"))
  assert(compile_err("x = " .. string.rep("-", 500) .. "1\n"):find("nested too deeply"))
end)

test("dict.get and setdefault with a default", function()
  eq(show('{"a": 1}.get("x", False)'), "False")
  eq(show('{"a": 1}.get("x")'), "None")
  local vm = run('d = {}\nr = d.setdefault("y", False)\n')
  eq(gshow(vm, "d"), "{'y': False}")
end)

test("functions: parameter defaults see top-level names, not the caller's", function()
  -- defaults see top-level names, not the caller's locals
  local vm = run("y = 1\ndef f(x=y):\n    return x\ndef g():\n    y = 99\n    return f()\nr = g()\n")
  eq(var(vm, "r"), 1)
end)

test("augmented assignment changes lists, sets and dicts in place", function()
  -- += changes lists / sets / dicts in place
  local vm = run("a = [1]\nb = a\na += [2]\na += (3,)\ns = {1}\nt = s\ns |= {2}\nd = {'k': 1}\ne = d\nd |= {'j': 2}\nn = 5\nm = n\nn += 1\n")
  eq(gshow(vm, "b"), "[1, 2, 3]")
  eq(gshow(vm, "t"), "{1, 2}")
  eq(gshow(vm, "e"), "{'k': 1, 'j': 2}")
  eq(var(vm, "m"), 5)
  vm = run("a = [[1]]\na[0] += [2]\n")
  eq(gshow(vm, "a"), "[[1, 2]]")
end)

test("strings: escapes", function()
  -- escapes
  eq(expr_val([["a\qb"]]), "a\\qb")
  eq(expr_val([["\x41\r"]]), "A\r")
  eq(show([["x\ry"]]), [['x\ry']])
end)

test("math edge cases, and comparing sets", function()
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
end)

test("print: end= and sep=", function()
  -- print end= and sep=
  local vm = run('print("a", end="")\nprint("b", "c", sep="-")\nprint("x", end="!\\n")\nprint("y")\n')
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
  -- also when it is too large for a 64-bit integer
  for _, s in ipairs({ "4294967296", "18446744073709551616", "0x100000000", "0x8000000000000000", "0x1" .. ("0"):rep(40),
    "0b1" .. ("0"):rep(64), "0o1" .. ("0"):rep(30), "1_0000_0000_0000_0000_0000" }) do
    -- (not compile_err: with Lua 5.4, 1.4.0 took these, and tests/releases.lua compares what is compiled here)
    local ok, e = pcall(require("script.lexer").tokenize, "x = " .. s .. "\n")
    assert(not ok)
    eq(type(e) == "table" and e.msg or e, "integer literal too large: " .. s)
  end
  for _, s in ipairs({ "4294967295", "0xFFFF_FFFF", "0x" .. ("0"):rep(30) .. "ffffffff", "0b" .. ("1"):rep(32), "0o37777777777" }) do
    eq(var(run("x = " .. s .. "\n"), "x"), -1, s)
  end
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

test("wait_until: the timeout holds while f() is blocked, nested or saved", function()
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
  for t = 0, 20 do
    host.now = t
    vm_mod.wake(v, t, host, 50)
    if v.status == "running" then vm_mod.run(v, host, 50) end
    v = deepcopy(v)
  end
  eq(lines(v), "None 7")
end)

test("waits: timeout=0 checks once without waiting", function()
  -- timeout=0 checks once without yielding, for every wait
  eq(lines(run("print(wait_change(timeout=0), tick())")), "None 0")
  eq(lines(run("print(wait_signal('signal-A', timeout=0), wait_until(lambda: 0, timeout=0), tick())")), "None None 0")
  eq(lines(run("print(wait_gt('signal-A', 5, timeout=0))", { inputs = { red = { ["virtual:signal-A"] = 9 } } })),
    "('signal-A', 9)")
end)

test("wait_any: a trailing wire, and lists of names", function()
  -- wait_any takes a trailing wire like the other waits
  local vm = run("print(wait_any('signal-A', 'signal-B', input.red, timeout=2))\nprint(wait_any('signal-A', input.green))",
    { inputs = { green = { ["virtual:signal-A"] = 5 } } })
  eq(lines(vm), "None\n('signal-A', 5)")
  -- wait_any takes a list or tuple of names too, alone or mixed with names, and with a wire
  vm = run("s = ['signal-A', 'signal-B']\nprint(wait_any(s), tick())", {
    on_tick = function(t, h) if t == 4 then h.red["virtual:signal-B"] = 7 end end })
  eq(lines(vm), "('signal-B', 7) 4")
  vm = run("print(wait_any(('signal-A', 'signal-B'), 'signal-C', input.red, timeout=2))\n"
    .. "print(wait_any(['signal-A', 'signal-C'], input.green))",
    { inputs = { red = { ["virtual:signal-C"] = 1 }, green = { ["virtual:signal-C"] = 2 } } })
  eq(lines(vm), "('signal-C', 1)\n('signal-C', 2)")
  vm = run("h = on_any(['signal-A'], print)\nwait(5)", {
    on_tick = function(t, h) if t == 2 then h.red["virtual:signal-A"] = 3 end end })
  assert(vm.log[1]:find("signal-A 3", 1, true), vm.log[1])
  vm = run("wait_any([])")
  assert(vm.error and vm.error:find("empty list"), tostring(vm.error))
  vm = run("wait_any(['signal-A', 5])")
  assert(vm.error and vm.error:find("signal names are strings"), tostring(vm.error))
end)

test("lambdas: a local that had no value yet says why", function()
  -- a lambda reading a def local that had no value when it was made says why
  local vm = run("def g():\n    f = lambda n: f(n - 1)\n    return f(3)\ng()")
  eq(vm.status, "error")
  assert(vm.error:find("had no value yet when this lambda was made"), vm.error)
end)

test("describe_wait: uses the namer it is given", function()
  -- describe_wait uses the namer it is given
  local prog = assert(compiler.compile("wait_gt('signal-A', 3)", resolve))
  local v = vm_mod.new(prog)
  vm_mod.run(v, make_host(), 100)
  eq(vm_mod.describe_wait(v.wait, function() return "A!" end), "A! > 3")
  eq(vm_mod.describe_wait(v.wait), "signal-A > 3")
  for call, want in pairs({ ["wait_gte('A', 3)"] = "signal-A >= 3", ["wait_lte('A', -2)"] = "signal-A <= -2",
      ["wait_gte(ANY_SIGNAL, 3)"] = "ANY_SIGNAL >= 3" }) do
    v = vm_mod.new(assert(compiler.compile(call, resolve)))
    vm_mod.run(v, make_host(), 100)
    eq(vm_mod.describe_wait(v.wait), want)
  end
end)

test("help: the or-equal waits and handlers have the topics of the others", function()
  local help = require("script.help")
  for a, b in pairs({ wait_lte = "wait_lt", wait_gte = "wait_gt", on_lte = "on_lt", on_gte = "on_gt" }) do
    eq(help.get(a), help.get(b))
    assert(help.get(a):find(a, 1, true), a)
    assert(help.get():find(a, 1, true), a)
  end
end)

test("help: every on_* handler's help explains wire=, and what it says is true", function()
  local help = require("script.help")
  for _, name in ipairs({ "on_change", "on_signal", "on_lt", "on_gt", "on_lte", "on_gte", "on_eq", "on_neq", "on_any",
      "on_power", "on_empty", "on_nonempty" }) do
    assert(help.get(name):find("wire=input", 1, true), name)
  end
  -- the same handler, with the wire written in each way (A is 20 on red and 10 on green)
  local inputs = { red = { ["virtual:signal-A"] = 20 }, green = { ["virtual:signal-A"] = 10 } }
  local function said(call)
    return lines(run("s = ref(input.red.A)\nw = ref(input.red)\n" .. call .. "\nwait(3)\nhalt()", { inputs = inputs }))
  end
  for _, call in ipairs({ "on_nonempty(print, wire=input.red)", "on_nonempty(input.red, print)", "on_nonempty(w, print)" }) do
    eq(said(call), "[('signal-A', 20)]", call)
  end
  eq(said("on_nonempty(print)"), "[('signal-A', 30)]")
  for _, call in ipairs({ "on_gt('A', 15, input.red, print)", "on_gt('A', 15, print, wire=input.red)",
      "on_gt(input.red.A, 15, print)", "on_gt(s, 15, print)" }) do
    eq(said(call), "signal-A 20", call)
  end
  assert(help.get("on_timer"):find("on_timer(n, f)", 1, true))
  eq(said("on_gt('A', 25, print)"), "signal-A 30")
  eq(said("on_gt('A', 25, input.red, print)"), "")
  assert(compile_err("on_power(input.red, print)"):find("takes no"))
  assert(compile_err("on_power(print, wire=input.red)"):find("takes no wire"))
  assert(compile_err("wait_power(input.red)"):find("takes no"))
  assert(compile_err("wait_until(print, wire=input.red)"):find("unexpected keyword"))
end)

test("waits: an error while checking a wait stops the program", function()
  -- an error raised while checking a wait stops the program with its message
  local prog = assert(compiler.compile("x = 1\nwait_change()", resolve))
  local v = vm_mod.new(prog)
  local host = make_host()
  vm_mod.run(v, host, 100)
  host.read_all = function() error({ vm_error = "boom" }, 0) end
  vm_mod.wake(v, 1, host, 100)
  eq(v.status, "error")
  eq(v.error, "line 2: boom")
end)

test("waits: a whole-wire wait that doesn't fire builds no signal tables", function()
  for _, call in ipairs({ "wait_change(input.red)", "wait_signal(ANY_SIGNAL, input.red)",
      "wait_gt(ANY_SIGNAL, 1000, input.red)", "wait_gt(EVERY_SIGNAL, 5, input.red)" }) do
    local host = make_host()
    local values, reads = { b = 7, a = 9, c = 3 }, 0
    host.read_all = function()
      local list = {}
      for name, count in pairs(values) do
        list[#list + 1] = { count = count, signal = setmetatable({}, { __index = function(_, k)
          if k == "name" then reads = reads + 1 return name end
          return k == "type" and "item" or nil
        end }) }
      end
      return list
    end
    local vm = vm_mod.new(assert(compiler.compile("x = " .. call .. "\n", resolve)))
    vm_mod.run(vm, host, 1000)
    eq(vm.status, "waiting", call)
    reads = 0
    vm_mod.wake(vm, 1, host, 1000)
    eq(vm.status, "waiting", call)
    eq(reads, 3, call) -- each name once, for its key
    -- and it fires with the right signals: the first in order, or all of them in order
    host.now = 2
    if call:find("1000") then values = { c = 2000, a = 1, b = 3000 } else values = { b = 8, a = 9, c = 30 } end
    vm_mod.wake(vm, 2, host, 1000)
    if vm.status == "running" then vm_mod.run(vm, host, 1000) end
    eq(gshow(vm, "x"), ({ wait_c = "[('b', 8), ('c', 30)]", wait_s = "('b', 8)",
      wait_g = call:find("ANY") and "('b', 3000)" or "[('a', 9), ('b', 8), ('c', 30)]" })[call:sub(1, 6)], call)
  end
end)

test("wait_change: checks of big wires are paid from the tick budget", function()
  -- wait_change pays for big wires out of the tick budget: checks get rarer, never free
  local prog = assert(compiler.compile("print(wait_change(), tick())", resolve))
  local v = vm_mod.new(prog)
  local host = make_host()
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
  assert(lib.save(lib.shared(1), "  Belt counter ", "x = 1", "P1", 10))
  assert(lib.save(lib.shared(1), "alarm", "y = 2", "sam", 11))
  assert(lib.save(lib.shared(1), "Zeta", "z = 3", "sam", 12))
  assert(lib.save(lib.shared(2), "alarm", "other force", "kim", 13))
  eq(table.concat(lib.names(lib.shared(1)), ","), "alarm,Belt counter,Zeta")
  eq(lib.get(lib.shared(1), "Belt counter").source, "x = 1")
  eq(lib.get(lib.shared(1), "Belt counter").by, "P1")
  eq(lib.get(lib.shared(2), "alarm").source, "other force") -- forces don't see each other's programs
  local ok, e = lib.save(lib.shared(1), "   ", "x")
  eq(not ok and e[1], "macroprocessor.lib-err-no-name") -- errors are LocalisedStrings
  ok, e = lib.save(lib.shared(1), string.rep("n", 41), "x")
  eq(not ok and e[1], "macroprocessor.lib-err-too-long")
  eq(e[2], 40)
  assert(lib.save(lib.shared(1), "alarm", "y = 3", "P1", 20)) -- overwrite (the GUI asks first)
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
  assert(lib.save(mine, "alarm", "private alarm", "P1", 30))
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

test("wildcard signals can't be read or written", function()
  -- wildcards can't be read or written, only waited on
  assert(run("x = input[ANY_SIGNAL]").error:find("wildcard"))
  assert(run("output[EVERY_SIGNAL] = 1").error:find("wildcard"))
  assert(compile_err("x = input['signal-each']"):find("wildcard")) -- a literal name: at compile time
end)

test("help(repr) is its own entry", function()
  -- help(repr) is its own entry, not str's
  local h = lines(run("help(repr)"))
  assert(h:find("repr%(\"hi\"%)"), h)
  assert(not h:find("methods: upper"), h)
end)

test("import math and import random are allowed", function()
  -- import math / import random: allowed, and do nothing (they are always available)
  eq(run("import math, random\nx = math.floor(2.5) + random.randint(1, 1)\n").status, "halted")
end)

test("steps are counted per run when a VM runs over several ticks", function()
  -- a VM run over several ticks reuses its ctx and still counts cost per run
  local prog = assert(compiler.compile("while True:\n    x = sorted(range(400))\n", resolve))
  local v = vm_mod.new(prog)
  local hst = make_host()
  local costs, total = {}, 0
  for _ = 1, 100 do
    local n = vm_mod.run(v, hst, 50)
    total = total + n
    if n > 100 then costs[#costs + 1] = n end -- (others only paid off debt, or jumped back)
  end
  assert(#costs >= 5, #costs)
  for i = 2, #costs do -- each sorted() costs the same: earlier ones aren't counted again
    assert(costs[i] <= costs[1] + 5, "sort " .. i .. " cost " .. costs[i] .. ", the first " .. costs[1])
  end
  assert(total <= 100 * 50 + costs[1], "over the budget: " .. total)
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

test("assert: a failed one shows its message and stops for the host to pause", function()
  local function go(src, o)
    local v = vm_mod.new(assert(compiler.compile(src, resolve)))
    for k, x in pairs(o or {}) do v[k] = x end
    vm_mod.run(v, make_host(), 1000)
    return v
  end
  local v = go("n = 0\ndef f():\n    global n\n    n += 1\n    return 'msg'\nassert 1 < 2, f()\nassert [0]\nx = n\n")
  eq(v.status .. #v.log, "halted0", "true ones do nothing")
  eq(v.vars[1], 0, "and don't evaluate the message")
  for _, c in ipairs({
    { "assert 1 > 2, 'too ' + 'low'", "too low" },
    { "assert 1 > 2, 5", "5" },
    { "assert  x[ 0 ]>2 and  'a b' == \"c\"   # why", "x[ 0 ]>2 and  'a b' == \"c\"" },
    { "assert (x[0] > 2 and  # one\n    x[0] < 9)", "(x[0] > 2 and x[0] < 9)" },
    { "if True: assert None; x = 2", "None" },
    { "assert 0, None", "None" },
    { "assert ()", "()" },
    { "assert 0, ('a'\n    + 'b')", "ab" }, -- (reported on the line of the assert)
    { "assert f'{x[0]}' == ''", "f'{x[0]}' == ''" },
    { "assert 0, 'x' * 600", ("x"):rep(500) .. "..." },
    { "assert 0, 'x' + '\195\169' * 300", "x" .. ("\195\169"):rep(249) .. "..." }, -- (no half character)
  }) do
    v = go("x = [1]\n" .. c[1] .. "\nprint('after')\n")
    eq(v.log[1], "\2[0] Assertion failure: " .. c[2])
    eq(v.assertion, "Assertion failure: " .. c[2])
    eq(v.hit_break, 2)
    eq(v.status .. #v.log .. v.sp, "running11", c[1])
    vm_mod.pause(v, 0)
    vm_mod.resume(v, 0)
    eq(v.assertion, nil)
    v.hit_break = nil
    vm_mod.run(v, make_host(), 1000)
    eq(v.status .. " " .. v.log[2], "halted \2[0] after", "it goes on after the assert")
  end
  -- an error in the condition or the message is a normal error
  assert(go("assert 1 // 0\n").error:find("line 1", 1, true))
  assert(go("assert 0, 1 // 0\n").error)
  -- the console doesn't pause
  v = go("assert 0, 'no'\nprint(1)\n", { no_break = true })
  eq(v.status .. #v.log .. tostring(v.assertion), "halted2nil")
  -- inside a function of a module
  local prog = assert(compiler.compile("import m\nm.f(1)\n", resolve,
    { modules = function() return "low = 3\ndef f(x):\n    assert x > low, f'{x} {low}'\n" end }))
  v = vm_mod.new(prog)
  vm_mod.run(v, make_host(), 1000)
  eq(v.assertion .. " " .. vm_mod.line_text(v, v.hit_break), "Assertion failure: 1 3 line 3 of m")
  compile_err("assert (1 > 2, 'low')", "can never fail")
  compile_err("assert", "expected an expression")
  compile_err("assert 1, 2, 3", "")
  compile_err("x = assert", "expected an expression")
  compile_err("assert = 1", "")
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
  eq(vm.error, "line 2 in <lambda>(): division by zero")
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

test("event handlers: a condition that stays true costs only its check, and fires again after it was false", function()
  local values = require("script.values")
  local all = "[('x1', 1), ('x2', 2), ('x3', 3), ('x4', 4), ('x5', 5), ('x6', 6), ('x7', 7), ('x8', 8), ('x9', 9),"
    .. " ('signal-A', 30)]"
  -- handler, the steps of a check of 16 signals while it's true, what is printed each time it fires,
  -- and whether it is also true on an empty wire
  for _, c in ipairs({ { "on_nonempty(WIRE, print)", 1, all }, { "on_empty(input.green, lambda: print('empty'))", 0, "empty" },
      { "on_gt(EVERY_SIGNAL, 0, WIRE, print)", 4, all, true }, { "on_gt(ANY_SIGNAL, 25, WIRE, print)", 4, "signal-A 30" },
      { "on_gt('A', 25, WIRE, print)", 0, "signal-A 30" }, { "on_any('A', WIRE, print)", 0, "signal-A 30" } }) do
    for _, wire in ipairs({ "input.red", "input" }) do
      local src = c[1]:gsub("WIRE", wire)
      local vm, host = vm_mod.new(assert(compiler.compile(src, resolve))), make_host()
      local function fill(n)
        host.red = { ["virtual:signal-A"] = 30 }
        for i = 1, n - 1 do host.red["item:x" .. i] = i end
      end
      local sorts, sorted_keys = 0, values.sorted_keys
      values.sorted_keys = function(...) sorts = sorts + 1 return sorted_keys(...) end
      local names = 0
      host.signal_name = function(key) names = names + 1 return values.short_signal(key) end
      local work, touch = 0, values.touch
      values.touch = function(n) work = work + n return touch(n) end
      local t = -1
      local function tick() -- returns the steps of the check
        t = t + 1
        host.now = t
        work = 0
        vm_mod.wake(vm, t, host, 1000)
        local cost = math.floor(work / 4)
        if vm.status == "running" then vm_mod.run(vm, host, 1000) end
        return cost
      end
      local function fired() -- what was printed since the last call
        local list = {}
        for _, line in ipairs(vm.log) do
          line = line:gsub("^\2%[%d+%] ", "")
          if not line:find("end of program", 1, true) then list[#list + 1] = line end
        end
        vm.log = {}
        return table.concat(list, "|")
      end
      local ok, e = pcall(function()
        fill(10)
        for _ = 1, 5 do tick() end
        eq(fired(), c[3], src .. ": the first time")
        fill(16)
        sorts, names = 0, 0
        for _ = 1, 100 do eq(tick(), c[2], src .. ": steps") end
        eq(fired() .. sorts .. names, "00", src .. ": while it stays true")
        if c[1]:find("on_empty", 1, true) then return end
        -- red and green that cancel out are an empty wire
        if wire == "input" then
          for k, v in pairs(host.red) do host.green[k] = -v end
        elseif c[4] then host.red = { ["virtual:signal-A"] = 0, ["item:x1"] = -1 }
        else host.red = {} end
        for _ = 1, 3 do tick() end
        eq(fired(), "", src .. ": no signals")
        host.green = {}
        if c[4] then -- (true on an empty wire too, so it needs a signal that fails)
          host.red = { ["item:x1"] = -1 }
          tick()
        end
        fill(10)
        for _ = 1, 3 do tick() end
        eq(fired(), c[3], src .. ": the second time")
      end)
      values.sorted_keys, values.touch = sorted_keys, touch
      if not ok then error(e, 0) end
    end
  end
end)

test("event handlers: steady signals whose checks cost all the steps don't stop the program", function()
  -- signals on the wire, steps per tick, steps that a check costs, the most ticks it may take
  for _, c in ipairs({ { 124, 32, 31, 700 }, { 128, 32, 32, 60 }, { 200, 32, 50, 60 }, { 252, 32, 63, 90 },
      { 1000, 32, 250, 300 }, { 4, 1, 1, 2000 }, { 40, 1, 10, 9000 } }) do
    local name = c[1] .. " signals at " .. c[2] .. " steps"
    local vm = vm_mod.new(assert(compiler.compile("fired = 0\ndef f():\n    global fired\n    fired += 1\n"
      .. "on_change(input.red, f)\nfor i in range(100):\n    pass\ndone = tick()\nwait(100000)", resolve)))
    local host = make_host()
    for i = 1, c[1] do host.red["item:x" .. i] = 1 end
    local reads, steps, read_all = 0, 0, host.read_all
    host.read_all = function(w) reads = reads + 1 return read_all(w) end
    local t = 0
    local function tick()
      t = t + 1
      host.now = t
      vm_mod.wake(vm, t, host, c[2])
      if vm.status == "running" then steps = steps + vm_mod.run(vm, host, c[2]) end
    end
    while vm.status ~= "waiting" and t < 10000 do tick() end
    eq(vm.status, "waiting", name)
    assert(t <= c[4], name .. ": " .. t .. " ticks")
    -- it still pays for every check in full
    assert(steps + (reads - 1) * c[3] <= t * c[2] + c[3] + 10, name .. ": " .. steps .. " steps, " .. reads .. " reads")
    -- a change still calls the handler, which gets to its end although the signals stay
    for n = 1, 2 do
      host.red["item:x1"] = n + 1
      for _ = 1, 400 do tick() end
      eq(var(vm, "fired"), n, name)
      eq(vm.status, "waiting", name)
    end
  end
end)

test("event handlers: checks that cost less than the steps are done every tick", function()
  local vm = vm_mod.new(assert(compiler.compile("on_change(input.red, print)\nwhile True:\n    pass", resolve)))
  local host = make_host()
  for i = 1, 100 do host.red["item:x" .. i] = 1 end
  local reads, read_all = 0, host.read_all
  host.read_all = function(w) reads = reads + 1 return read_all(w) end
  vm_mod.run(vm, host, 32)
  reads = 0
  for t = 1, 50 do
    host.now = t
    vm_mod.wake(vm, t, host, 32)
    vm_mod.run(vm, host, 32)
    eq(reads, t)
  end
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

test("output.set takes one (name, value) pair", function()
  local function wires(h)
    h.red["virtual:signal-A"] = 9; h.red["virtual:signal-B"] = 2; h.red["virtual:signal-C"] = 5
  end
  local vm = run("wait(1)\noutput.set(max(input.red, key=lambda p: p[1]))\n"
    .. "output.red.set(min(input.red, key=lambda p: p[1]))\nw = ref(output.green)\n"
    .. "w.set(wait_gt('C', 1, input.red))\nx = [output.set(['D', 1.9])]\n"
    .. "f = lambda p: output.set(p)\nprint(f(('E', 3)), x)", { on_tick = function(_, h) wires(h) end })
  eq(vm.status, "halted", vm.error)
  eq(vm.log[1], "\2[1] None [None]")
  local red, green = vm.outputs.red, vm.outputs.green
  eq(red["virtual:signal-A@normal"], 9); eq(green["virtual:signal-A@normal"], 9)
  eq(red["virtual:signal-B@normal"], 2); eq(green["virtual:signal-B@normal"], nil)
  eq(red["virtual:signal-C@normal"], nil); eq(green["virtual:signal-C@normal"], 5)
  eq(red["virtual:signal-D@normal"], 1); eq(green["virtual:signal-E@normal"], 3)
  -- anything that is not a pair
  local function err(src, want)
    local p = run(src)
    eq(p.status, "error", src)
    assert(p.error:find(want, 1, true), src .. ": " .. p.error)
  end
  for _, set in ipairs({ "output.set", "output.red.set", "ref(output).set" }) do
    err(set .. "(wait_gt('A', 1, timeout=1))", "one (name, value) pair, got NoneType")
    err(set .. "(('A', 1, 2))", "got a tuple of 3")
    err(set .. "([])", "got a list of 0")
    err(set .. "((1, 'A'))", "signal names are strings")
    err(set .. "(('bogus', 1))", "bogus")
    err(set .. "(('A', 'x'))", "")
  end
  err("s = 'A'\noutput.set(s)", "got str")
  err("ref(output.A).set(('A', 1))", "")
  assert(compile_err("output.set(5)"):find("takes a signal name and a value"))
  assert(compile_err("output.set()"):find("takes a signal name and a value"))
  assert(compile_err("input.set(('A', 1))"):find("can't be written"))
  err("ref(input).set(('A', 1))", "read-only")
end)

test("signals: a name that exists is looked up in the prototypes once", function()
  local saved, saved_module = prototypes, package.loaded["script.signals"]
  local reads = 0
  local groups = { item = { ["iron-plate"] = true }, quality = { normal = true, rare = true } }
  prototypes = setmetatable({}, { __index = function(_, k) reads = reads + 1 return groups[k] end })
  package.loaded["script.signals"] = nil
  local ok, e = pcall(function()
    local signals = require("script.signals")
    local key, sig = signals.resolve("iron-plate@rare")
    reads = 0
    local key2, sig2 = signals.resolve("iron-plate@rare")
    eq(reads, 0)
    eq(key2, key)
    eq(sig2.type .. sig2.name .. sig2.quality, "itemiron-platerare")
    assert(sig ~= sig2, "a new SignalID each time: programs keep them in storage")
    -- a name that doesn't exist isn't remembered
    for _ = 1, 2 do
      reads = 0
      local none, err = signals.resolve("nope")
      eq(none, nil)
      eq(err, "unknown signal 'nope'")
      assert(reads > 0)
    end
  end)
  prototypes, package.loaded["script.signals"] = saved, saved_module
  if not ok then error(e, 0) end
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
  -- a two-handler program: E turns on below 25 and off above 50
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

test("event handlers: programs that use unhook, off or on_* as their own names", function()
  -- 1.1.0 programs that use off, unhook / on_* as their own names still compile and run
  eq(plain(run("unhook = 0\nprint(unhook)")), "0")
  eq(plain(run("off = 1\nprint(off)")), "1") -- off is an ordinary name again
  eq(plain(run("def on_change(x):\n    return x * 2\nprint(on_change(2))")), "4")
  eq(plain(run("def f(unhook, on_gt):\n    return unhook + on_gt\nprint(f(1, 2), (lambda unhook: unhook)(3))")), "3 3")
  eq(plain(run("def g():\n    unhook = 5\n    return unhook\nprint(g())")), "5")
end)

test("event handlers: debt is paid once per tick", function()
  -- debt is paid once per tick while handlers are installed and the main program runs
  local vm = vm_mod.new(assert(compiler.compile("on_gt('signal-A', 0, print)\nx = 0\nwhile True:\n    x += 1", resolve)))
  local h = make_host()
  vm_mod.run(vm, h, 20)
  eq(vm.status, "running")
  vm.debt = 100
  vm_mod.wake(vm, 1, h, 30)
  vm_mod.run(vm, h, 30)
  eq(vm.debt, 70)
end)

test("event handlers: on_power fires again after a blackout", function()
  -- on_power fires again after a full blackout (no_power: the processor doesn't run)
  local vm = vm_mod.new(assert(compiler.compile("on_power(lambda: print('power', tick()))\nwait(100)", resolve)))
  local h = make_host()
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
end)

test("event handlers: on_timer calls its function every n ticks", function()
  local function said(src, opts)
    local vm = run(src, opts)
    assert(vm.status ~= "error", vm.error)
    return (plain(vm):gsub("|", "\n"))
  end
  eq(said("on_timer(5, lambda: print(tick()))\nwait(17)\nhalt()"), "5\n10\n15")
  eq(said("on_timer(2.9, lambda: print(tick()))\nwait(5)\nhalt()"), "2\n4") -- rounded down, like wait(n)
  eq(said("on_timer(1, lambda: print(tick()))\nwait(3)\nhalt()"):sub(1, 3), "1\n2")
  -- the handle: as the last argument, and from on_timer
  eq(said("def f(h):\n    print(tick())\n    unhook(h)\non_timer(3, f)\nwait(20)\nhalt()"), "3")
  eq(said("h = on_timer(3, lambda: print(tick()))\nwait(7)\nprint(unhook(h))\nwait(9)\nhalt()"), "3\n6\nTrue")
  -- two timers in one tick run in the order they were installed
  eq(said("on_timer(2, lambda: print('a', tick()))\non_timer(4, lambda: print('b', tick()))\nwait(5)\nhalt()"),
    "a 2\na 4\nb 4")
  -- a signal as the number of ticks is read once
  eq(said("on_timer(input.A, lambda: print(tick()))\nwait(7)\nhalt()", { inputs = { red = { ["virtual:signal-A"] = 3 } } }), "3\n6")
end)

test("event handlers: on_timer's errors", function()
  assert(compile_err("on_timer(print)"):find("on_timer() takes a number of ticks, then a handler function", 1, true))
  assert(compile_err("on_timer(1, 2, print)"):find("takes a number of ticks", 1, true))
  assert(compile_err("on_timer(5, input.red, print)"):find("takes no wire", 1, true))
  assert(compile_err("on_timer(5, print, wire=input.red)"):find("takes no wire", 1, true))
  assert(compile_err("on_timer()"):find("needs a handler function", 1, true))
  for value, msg in pairs({ ["0"] = "needs 1 tick or more, got 0", ["-5"] = "needs 1 tick or more, got -5", ["0.5"] = "needs 1 tick or more, got 0.5",
      ["'a'"] = "needs a number of ticks, got str", ["None"] = "needs a number of ticks, got NoneType",
      ["math.nan"] = "needs a number of ticks, got nan", ["math.inf"] = "needs a number of ticks, got inf" }) do
    local vm = run("on_timer(" .. value .. ", print)")
    eq(vm.status, "error", value)
    assert(vm.error:find(msg, 1, true), value .. ": " .. vm.error)
  end
  local vm = run("on_timer(2, lambda: wait(1))\nwait(9)")
  eq(vm.status, "error")
  assert(vm.error:find("handler", 1, true), vm.error)
end)

test("event handlers: on_timer keeps its beat when it is late, and stops while paused", function()
  local function play(src, budget, each)
    local vm = vm_mod.new(assert(compiler.compile(src, resolve)))
    local h = make_host()
    for t = 0, 40 do
      h.now = t
      if not (each and each(vm, t)) then
        vm_mod.wake(vm, t, h, budget)
        if vm.status == "running" and not vm.paused then vm_mod.run(vm, h, budget) end
      end
    end
    assert(vm.status ~= "error", vm.error)
    return (plain(vm):gsub("^end of program, waiting for events|", ""):gsub("|", "\n"))
  end
  local src = "on_timer(10, lambda: print(tick()))\n"
  eq(play(src, 32), "10\n20\n30\n40")
  -- no power from 15 to 33: one late call, then on time again
  eq(play(src, 32, function(vm, t) if t >= 15 and t <= 33 then vm_mod.unpowered(vm) return true end end), "10\n34\n40")
  -- the program was busy for several beats: one late call, then on time again
  local out = play("on_timer(5, lambda: print(tick()))\nwait(1)\nfor i in range(200): pass\nprint('free', tick())\nwait(99)\n", 32)
  local free, late = out:match("^free (%d+)\n(%d+)")
  free, late = tonumber(free), tonumber(late)
  assert(free and free > 15 and late > free and late <= free + 3, out)
  local want = { late }
  for t = (math.floor(late / 5) + 1) * 5, 40, 5 do want[#want + 1] = t end
  eq(out, "free " .. free .. "\n" .. table.concat(want, "\n"))
  -- a builtin as the handler goes the same way
  out = play("on_timer(5, print)\nwait(1)\nfor i in range(200): pass\nprint('free')\nwait(99)\n", 32)
  eq(select(2, out:gsub("\n", "")), #want, out)
  -- paused from 15 to 20: everything moves by 5 ticks
  eq(play(src, 32, function(vm, t)
    if t == 15 then vm_mod.pause(vm, t) elseif t == 20 then vm_mod.resume(vm, t) end
    return vm.paused
  end), "10\n25\n35")
  -- a slow handler never runs twice at once, and the calls it misses are not made up for
  local slow = play("n = [0]\ndef f():\n    n[0] += 1\n    a = tick()\n    for i in range(100): pass\n    print(n[0], a)\non_timer(3, f)\n", 32)
  local last = 0
  for n, at in slow:gmatch("(%d+) (%d+)") do
    eq(tonumber(n), last + 1)
    last = tonumber(n)
    assert(tonumber(at) >= 3 * last, slow)
  end
  assert(last >= 2 and last < 12, slow)
end)

test("event handlers: builtins without parameters work as handlers", function()
  -- builtins without parameters work as handlers
  local vm = run("print('x')\non_gt('signal-A', 0, cls)\non_gt('signal-A', 0, tick)\nwait(5)\nhalt()",
    { on_tick = function(t, hh) if t == 2 then hh.red["virtual:signal-A"] = 1 end end })
  eq(vm.status, "halted", vm.error)
  eq(#vm.log, 0)
end)

test("event handlers: unhook() in the console acts on the running program", function()
  -- unhook() in the console acts on the running program; a program at its end then finishes
  local vm = vm_mod.new(assert(compiler.compile("h = on_change(print)", resolve)))
  local h = make_host()
  vm_mod.run(vm, h, 100)
  eq(vm.status, "waiting")
  local c = vm_mod.new(assert(compiler.compile("print(unhook(1), unhook(1))", resolve)))
  c.no_handlers, c.program_vm = true, vm
  vm_mod.run(c, h, 100)
  eq(c.log[1], "\2[0] True False")
  vm_mod.wake(vm, 1, h, 32)
  eq(vm.status, "halted")
end)

test("\"A\" and \"signal-A\" name the same signal in set, reads and waits", function()
  -- "A" and "signal-A" name the same signal for set, reads and waits
  local vm = run("output.set('A', 1)\noutput.red.set('signal-B', 2)\nprint(output['signal-A'], output['B'], input['A'], "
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

test("limits: str.format is capped like f-strings", function()
  -- str.format is capped like f-strings
  local vm = run("x = ('{0}' * 30000).format('a' * 1000)")
  eq(vm.status, "error")
  assert(vm.error:find("string too large"), vm.error)
  eq(plain(run("print(len('{}-{}'.format('ab', 'c')), '{{}}'.format())")), "4 {}")
end)

test("repeating an empty sequence a huge number of times returns at once", function()
  -- repeating an empty sequence a huge number of times returns at once
  bounded(1000000, function()
    eq(plain(run("print(len('' * 2**30), len([] * 2**30), len(() * 2**30))\nx = []\nx *= 2**30\nprint(x)")), "0 0 0|[]")
  end)
end)

test("sum() over lists costs steps for the copying", function()
  -- sum() over lists charges for the copying, like +
  local prog = assert(compiler.compile("x = sum([[0] * 400 for i in range(50)], [])\nprint(len(x))", resolve))
  local vm = vm_mod.new(prog)
  local ticks = 0
  local h = make_host()
  while vm.status == "running" and ticks < 1000 do vm_mod.run(vm, h, 100); ticks = ticks + 1 end
  eq(vm.log[1], "\2[0] 20000")
  assert(ticks > 50, "sum ran in " .. ticks .. " ticks")
end)

test("round with a huge ndigits, the order of dict(**kw), and methods without arguments", function()
  -- round with a huge ndigits, dict(**kw) order, no-argument methods
  eq(plain(run("print(round(1.5, 400), round(123, -400), round(2.5, 10**6), round(-1.5, -400))")), "1.5 0 2.5 -0.0")
  eq(plain(run("print(dict(b=1, a=2, c=3))")), "{'b': 1, 'a': 2, 'c': 3}")
  local vm = run("x = ' a '.strip(1)")
  assert(vm.status == "error" and vm.error:find("strip() needs a string, not int", 1, true), vm.error)
  vm = run("x = {}.keys(1)")
  eq(vm.status, "error")
end)

test("a global named unhook is the builtin until it is assigned", function()
  -- a global named unhook is the builtin until it is assigned
  eq(plain(run("print(unhook(5))\nunhook = 3\nprint(unhook)")), "False|3")
end)

test("library: merged names stay within 40 characters", function()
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

test("text: trimming and long runs of spaces take linear time", function()
  local text = require("script.text")
  eq(text.trim("  a b \t\n"), "a b")
  eq(text.trim(" \t "), "")
  eq(text.rtrim("a  \n"), "a")
  eq(text.rtrim(""), "")
  -- a long run of spaces inside the string used to take quadratic time (seconds at 20,000)
  bounded(20000000, function()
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
  end)
end)

test("limits: program size", function()
  local _, e = compiler.compile(string.rep("x = 1\n", 12000), resolve)
  assert(e and e:find("program too long"), tostring(e))
  _, e = compiler.compile(string.rep("\n", 5000) .. "x = 1", resolve)
  assert(e and e:find("5000 lines"), tostring(e))
  assert(compiler.compile(string.rep("\n", 4998) .. "x = 1", resolve), "4999 lines compile")
end)

test("console: stamps can't be forged, and internal builtins stay internal", function()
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

test("sorting is correct and its work is counted", function()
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

test("limits: memory", function()
  local vm = run("a = []\nwhile True:\n    a.append([0] * 99999)\n", { ticks = 100000, budget = 1000 })
  assert(vm.error and vm.error:find("out of memory"), tostring(vm.error))
  -- shared objects are counted once
  vm = run("r = [0] * 99999\na = [r] * 99999\nb = [a] * 99999\nn = 0\nwhile n < 30000:\n    n += 1\n",
    { ticks = 100000, budget = 1000 })
  eq(vm.status, "halted", vm.error)
  assert(vm.mem and vm.mem < vm_mod.MAX_MEMORY, tostring(vm.mem))
end)

test("library: names can't hold rich text", function()
  local lib = require("script.library")
  local name, e = lib.clean_name("loader [img=item/coal]")
  eq(name, nil)
  eq(e[1], "macroprocessor.lib-err-brackets")
  eq(lib.clean_name("  " .. string.rep(" ", 50000) .. "x  "), "x")
end)

-- References (ref(), spec 5.3) -------------------------------------------------

-- Quality: w.quality(...) and quality_of() --------------------------------------

test("quality: w.quality() filters a wire by quality", function()
  local inputs = {
    red = { ["item:iron-plate"] = 1, ["item:iron-plate@uncommon"] = 2, ["item:iron-plate@rare"] = 3,
      ["item:gear@epic"] = 4, ["item:gear@legendary"] = 5, ["virtual:signal-A"] = 6 },
    green = { ["item:iron-plate@rare"] = 10, ["item:copper-plate@epic"] = 20 },
  }
  local vm = run([[
exact = dict(input.red.quality("rare"))
normal = input.red.quality("normal").keys()
ge = input.red.quality(">=", "rare").keys()
gt = input.red.quality(">", "epic").keys()
lt = input.red.quality("<", "rare").keys()
le = input.red.quality("<=", "uncommon").keys()
ne = len(input.red.quality("!=", "normal"))
eqop = input.red.quality("==", "epic").keys()
both = dict(input.quality(">=", "rare"))
q = "epic"
dyn = len(input.green.quality(q))
output = input.red.quality(">", "normal") * 2
o = dict(output.quality("legendary"))
w = ref(input.red)
viaref = dict(w.quality("rare"))
chain = input.red.quality(">=", "uncommon").quality("<=", "rare").keys()
]], { inputs = inputs })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "exact"), "{'iron-plate@rare': 3}")
  eq(gshow(vm, "normal"), "['iron-plate', 'signal-A']")
  eq(gshow(vm, "ge"), "['gear@epic', 'gear@legendary', 'iron-plate@rare']")
  eq(gshow(vm, "gt"), "['gear@legendary']")
  eq(gshow(vm, "lt"), "['iron-plate', 'iron-plate@uncommon', 'signal-A']")
  eq(gshow(vm, "le"), "['iron-plate', 'iron-plate@uncommon', 'signal-A']")
  eq(gshow(vm, "ne"), "4")
  eq(gshow(vm, "eqop"), "['gear@epic']")
  eq(gshow(vm, "both"), "{'copper-plate@epic': 20, 'gear@epic': 4, 'gear@legendary': 5, 'iron-plate@rare': 13}")
  eq(gshow(vm, "dyn"), "1")
  eq(gshow(vm, "o"), "{'gear@legendary': 10}")
  eq(gshow(vm, "viaref"), "{'iron-plate@rare': 3}")
  eq(gshow(vm, "chain"), "['iron-plate@rare', 'iron-plate@uncommon']")
  eq(vm.outputs.red["item:iron-plate@normal"], nil)
  eq(vm.outputs.red["item:iron-plate@uncommon"], 4)
end)

test("math.log2 and math.log10 are exact for powers", function()
  eq(show("math.log10(1000), math.log10(1e-3), math.log10(1)"), "(3.0, -3.0, 0.0)")
  eq(show("math.log2(1024), math.log2(2 ** 29), math.log2(0.125), math.log2(1)"), "(10.0, 29.0, -3.0, 0.0)")
  eq(show("type(math.log2(8))"), "'float'")
  -- other numbers, and log with a base, give what they gave before
  eq(show("math.log2(10) == math.log(10) / math.log(2)"), "True")
  eq(show("math.log(1000, 10)"), "2.9999999999999996")
  local vm = run("x = math.log10(0)")
  assert(vm.error:find("math domain error"), vm.error)
end)

test("x.A on a signals value reads signal-A, like input.A", function()
  local inputs = { red = { ["virtual:signal-A"] = 5, ["item:iron-plate"] = 3 } }
  local vm = run([[
snap = input.red
a = snap.A
b = (input.red * 2).A
c = snap.B
d = input.red.quality("normal").A
]], { inputs = inputs })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "a"), "5")
  eq(gshow(vm, "b"), "10")
  eq(gshow(vm, "c"), "0")
  eq(gshow(vm, "d"), "5")
  vm = run("snap = input.red\nx = snap.red", { inputs = inputs })
  assert(vm.error:find("has no .red wire"), vm.error)
  vm = run("x = [1].A")
  assert(vm.error:find("'list' object has no attribute 'A'"), vm.error)
end)

test("waits: wait_empty and wait_nonempty on both wires use the sum, like len(input)", function()
  local inputs = { red = { ["virtual:signal-A"] = 5 }, green = { ["virtual:signal-A"] = -5 } }
  local src = "n = len(input)\ne = wait_empty(timeout=3)\nf = wait_nonempty(timeout=3)\n"
  local vm = run(src, { inputs = inputs })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "n") .. " " .. gshow(vm, "e") .. " " .. gshow(vm, "f"), "0 True None")
  -- one wire alone still has its signal
  vm = run("e = wait_empty(input.red, timeout=3)\nf = wait_nonempty(input.green, timeout=3)\n", { inputs = inputs })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "e") .. " " .. gshow(vm, "f"), "None [('signal-A', -5)]")
  -- different sums, and a second signal that doesn't cancel
  inputs.green["virtual:signal-B"] = 1
  vm = run(src, { inputs = inputs })
  eq(gshow(vm, "n") .. " " .. gshow(vm, "e") .. " " .. gshow(vm, "f"), "1 None [('signal-B', 1)]")
end)

test("wait(math.nan) is an error, not an endless wait", function()
  local vm = run("wait(math.nan)\nx = 1\n")
  eq(vm.status, "error")
  assert(vm.error:find("line 1: wait() needs a number of ticks, got nan", 1, true), vm.error)
end)

test("help(events): the costs of wait_empty and wait_nonempty agree", function()
  local text = require("script.help").get("events")
  local line = text:match("[^\n]*anything / nothing there[^\n]*")
  assert(line and line:find("1 per 16 signals", 1, true), line)
end)

test("limits: slice assignment can't make a list longer than 100,000 items", function()
  local big = "a = [0] * 100000\nb = [1, 2]\n"
  local vm = run(big .. "a[0:1] = b\n", { budget = 1e7 })
  eq(vm.status, "error")
  assert(vm.error:find("line 3: list too long (over 100,000 items)", 1, true), vm.error)
  eq(var(vm, "a").n, 100000) -- unchanged
  eq(var(vm, "a")[1], 0)
  vm = run(big .. "a[5:5] = [1]\n", { budget = 1e7 })
  assert(vm.error and vm.error:find("list too long", 1, true), vm.error)
  -- exactly at the limit is fine
  vm = run(big .. "a[0:2] = b\nn = len(a)\n", { budget = 1e7 })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "n"), "100000")
end)

test("limits: len(range()) and enumerate() stay within 32-bit ints", function()
  eq(show("len(range(0, 2147483647)), len(range(-5, 5)), len(range(5, 0))"), "(2147483647, 10, 0)")
  local vm = run("n = len(range(-2147483648, 2147483647))\n")
  eq(vm.error, "line 1: range too large for len() (over 2147483647 items)")
  vm = run("n = len(range(2147483647, -2147483648, -1))\n")
  eq(vm.status, "error")
  -- the numbers wrap, like 2147483647 + 1
  eq(show("enumerate('abc', 2147483646)"), "[(2147483646, 'a'), (2147483647, 'b'), (-2147483648, 'c')]")
  eq(show("enumerate('ab', start=2147483647)"), "[(2147483647, 'a'), (-2147483648, 'b')]")
end)

test("w.0 on a wire reference or a signals value reads signal-0, like input.0", function()
  local inputs = { red = { ["virtual:signal-0"] = 7, ["virtual:signal-A"] = 2 } }
  local vm = run("w = ref(input.red)\ns = input.red\nx = (input.red.0, int(w.0), s.0, s.1, w.0 + w.A)\n"
    .. "def f(w):\n    return int(w.0)\ny = f(ref(input))\n", { inputs = inputs })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "x") .. gshow(vm, "y"), "(7, 7, 7, 0, 9)7")
  -- output references can be written the same way
  vm = run("o = ref(output)\no.0 = 4\no.9 = 1\no.0 += 1\n")
  eq(vm.status, "halted", vm.error)
  eq(vm.outputs.red["virtual:signal-0@normal"], 5)
  eq(vm.outputs.green["virtual:signal-9@normal"], 1)
  -- floats and other values are read as before
  eq(show("1.0 + .5, [1.5][0]"), "(1.5, 1.5)")
  assert(run("x = [1]\ny = x.0\n").status == "error")
end)

test("round(x, n) gives the same digits as Python", function()
  eq(show("round(2.675, 2), round(0.15, 1), round(0.25, 1), round(0.35, 1), round(1.005, 2)"), "(2.67, 0.1, 0.2, 0.3, 1.0)")
  eq(show("round(-2.675, 2), round(1.115, 2), round(5.015, 2), round(3.14159, 3)"), "(-2.67, 1.11, 5.01, 3.142)")
  eq(show("round(1e300, 20), round(1.7e308, 5), round(5e-324, 400) == 5e-324, round(1e-30, 25), round(1.5e-23, 23)"),
    "(1e+300, 1.7e+308, True, 0.0, 2e-23)")
  eq(show("round(1250.0, -2), round(1350.0, -2), round(1e300, -299), round(5e299, -300), round(-0.04, 1)"),
    "(1200.0, 1400.0, 1e+300, 1e+300, -0.0)")
  eq(show("round(1250, -2), round(1350, -2), round(-15, -1), round(7, 3), round(2147483647, -1)"),
    "(1200, 1400, -20, 7, -2147483646)")
  eq(show("round(math.inf, 2), round(math.nan, 2)"), "(inf, nan)")
  eq(run("x = round(1.7e308, -308)\n").error, "line 1: round() result is too large for a float")
end)

test("// and % on floats give the same results as Python", function()
  eq(show("1 % 0.1, 1 // 0.1, 1e17 % 3, 0.3 % 0.1"), "(0.09999999999999995, 9.0, 1.0, 0.09999999999999998)")
  eq(show("divmod(1, 0.1), divmod(-1, 0.1), divmod(-7.5, 2)"),
    "((9.0, 0.09999999999999995), (-10.0, 5.551115123125783e-17), (-4.0, 0.5))")
  eq(show("-7.5 % 2, 7.5 % -2, -7.5 % -2, -7.5 // -2, 7.5 // -2"), "(0.5, -0.5, -1.5, 3.0, -4.0)")
  -- infinity and signed zeros
  eq(show("5 % math.inf, -5 % math.inf, 5 % -math.inf, -5 // math.inf, 5 // math.inf"), "(5.0, inf, -inf, -1.0, 0.0)")
  eq(show("math.inf % 2, math.inf // 2, math.nan % 2"), "(nan, nan, nan)")
  eq(show("4.0 % 2, -4.0 % 2, 4.0 % -2, 0.0 // -3, -0.0 // 3, 0.0 // 3"), "(0.0, 0.0, -0.0, -0.0, -0.0, 0.0)")
  -- in variables and with augmented assignment
  local vm = run("a = 1\nb = 0.1\nc = a % b\nd = a // b\na %= b\ne = 1\ne //= b\n")
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "c") .. " " .. gshow(vm, "d") .. " " .. gshow(vm, "a") .. " " .. gshow(vm, "e"),
    "0.09999999999999995 9.0 0.09999999999999995 9.0")
  -- ints are as before
  eq(show("-7 // 2, -7 % 3, 7 % -3, divmod(-7, 2)"), "(-4, 2, -2, (-4, 1))")
  eq(run("x = 1.0 % 0\n").error, "line 1: modulo by zero")
  eq(run("x = 1.0 // 0.0\n").error, "line 1: division by zero")
end)

test("methods: str methods take the arguments Python takes", function()
  eq(show("'a,b'.split(sep=','), 'a,b,c'.split(',', 1), 'a,b,c'.split(sep=',', maxsplit=1), 'a,b'.split(',', 0)"),
    "(['a', 'b'], ['a', 'b,c'], ['a', 'b,c'], ['a,b'])")
  eq(show("' a b  c '.split(None, 1), ' a b '.split(maxsplit=0), 'a b'.split(maxsplit=-1), ''.split(), ''.split(',')"),
    "(['a', 'b  c '], ['a b '], ['a', 'b'], [], [''])")
  eq(show("'banana'.find('a', 2), 'banana'.find('a', 2, 3), 'banana'.find('a', -1), 'banana'.find('', 9), 'banana'.find('na', None, 4)"),
    "(3, -1, 5, -1, 2)")
  eq(show("'banana'.index('n'), 'banana'.index('n', 3), 'banana'.count('a'), 'banana'.count('a', 2), 'aaaa'.count('aa'), 'abc'.count('')"),
    "(2, 4, 3, 2, 2, 4)")
  eq(show("'abc'.startswith('b', 1), 'abc'.startswith('bc', 1, 2), 'abc'.endswith('b', 0, 2), 'abc'.startswith(('x', 'a')), 'abc'.endswith(())"),
    "(True, False, True, True, False)")
  eq(show("'aaa'.replace('a', 'b', 2), 'aaa'.replace('a', 'b', count=1), 'aaa'.replace('a', 'b', -1), 'ab'.replace('', '-'), 'ab'.replace('', '-', 1)"),
    "('bba', 'baa', 'bbb', '-a-b-', '-ab')")
  eq(show("'xxaxbx'.strip('x'), 'abcba'.strip('ab'), ' a '.strip(None)"), "('axb', 'c', 'a')")
  eq(run("x = 'abc'.index('z')\n").error, "line 1: substring not found")
  -- a reference acts as its value
  local vm = run("w = ref(input.red)\nx = ('banana'.find('a', w.A), 'a,b,c'.split(',', maxsplit=w.B))\n",
    { inputs = { red = { ["virtual:signal-A"] = 2, ["virtual:signal-B"] = 1 } } })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "x"), "(3, ['a', 'b,c'])")
end)

test("methods: list, tuple, dict and set methods take the arguments Python takes", function()
  eq(show("[1, 2, 1, 2].index(2, 2), [1, 2, 1].index(1, -1), (1, 2, 1, 2).index(1, 1, 3), (1, 1).count(1)"), "(3, 2, 2, 2)")
  assert(run("x = [1, 2].index(2, 0, 1)\n").error:find("2 is not in list", 1, true))
  assert(run("x = (1, 2).index(5)\n").error:find("5 is not in tuple", 1, true))
  eq(show("{1, 2, 3}.union([4], (5,)), {1, 2, 3}.intersection([1, 2], {2}), {1, 2, 3}.difference({1}, [2]), {1}.union()"),
    "({1, 2, 3, 4, 5}, {2}, {3}, {1})")
  local vm = run([[
d = {"a": 1}
d.update(c=3, b=2)
d.update({"a": 9}, z=0)
d.update()
xs = ["ccc", "a", "bb"]
ys = xs
xs.sort(key=len)
s1 = list(ys)
xs.sort(key=lambda s: s, reverse=True)
s2 = list(ys)
xs.sort(key=None)
s3 = list(ys)
r = xs.sort(key=len)
s = {1}
t = s.union()
t.add(2)
]])
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "d"), "{'a': 9, 'c': 3, 'b': 2, 'z': 0}")
  eq(gshow(vm, "s1") .. gshow(vm, "s2") .. gshow(vm, "s3"), "['a', 'bb', 'ccc']['ccc', 'bb', 'a']['a', 'bb', 'ccc']")
  eq(gshow(vm, "r") .. gshow(vm, "s"), "None{1}")
  assert(run("x = {}.sort(key=len)\n").error:find("'dict' object has no method 'sort'", 1, true))
  for _, value in ipairs({ "False", "True" }) do
    eq(run("x = " .. value .. "\nx.foo()\n").error, "line 2: 'bool' object has no method 'foo'")
  end
end)

test("methods: wrong arguments are errors, never ignored", function()
  local function err(e, want)
    local vm = run("d = {}\nxs = [1]\ns = {1}\nx = " .. e .. "\n")
    assert(vm.status == "error" and vm.error:find(want, 1, true), e .. ": " .. tostring(vm.error))
  end
  err("d.get('x', default=5)", "get() takes no keyword arguments")
  err("d.pop('x', default=5)", "pop() takes no keyword arguments")
  err("d.setdefault('x', default=5)", "setdefault() takes no keyword arguments")
  err("'a,b'.split(',', limit=1)", "split() got an unexpected keyword argument 'limit'")
  err("'a,b'.split(',', sep=',')", "split() got multiple values for argument 'sep'")
  err("'a,b'.split(maxsplit='1')", "split() maxsplit must be an int, not str")
  err("'a'.replace('a')", "replace() takes 2 to 3 argument(s), got 1")
  err("'a'.replace('a', 'b', old='c')", "replace() got an unexpected keyword argument 'old'")
  err("'a'.find()", "find() takes 1 to 3 argument(s), got 0")
  err("'a'.find('a', 0, 1, 2)", "find() takes 1 to 3 argument(s), got 4")
  err("'a'.find('a', start=1)", "find() takes no keyword arguments")
  err("'a'.startswith('a', 'b')", "startswith() start must be an int, not str")
  err("'a'.endswith(sub='a')", "endswith() takes 1 to 3 argument(s), got 0")
  err("'a'.upper(1)", "upper() takes 0 argument(s), got 1")
  err("'a'.join(iterable=['b'])", "join() takes 1 argument(s), got 0")
  err("xs.append(1, end=2)", "append() takes no keyword arguments")
  err("xs.insert(0, 1, at=2)", "insert() takes no keyword arguments")
  err("xs.clear(1)", "clear() takes 0 argument(s), got 1")
  err("xs.copy(deep=True)", "copy() takes no keyword arguments")
  err("xs.sort(True)", "sort() takes 0 argument(s), got 1")
  err("xs.sort(order=1)", "sort() got an unexpected keyword argument 'order'")
  err("xs.sort(key=lambda x: x, order=1)", "sort() got an unexpected keyword argument 'order'")
  err("s.add(1, 2)", "add() takes 1 argument(s), got 2")
  err("s.union([1], strict=True)", "union() takes no keyword arguments")
  err("d.keys(sort=True)", "keys() takes no keyword arguments")
  err("d.update({}, {})", "update() takes 0 to 1 argument(s), got 2")
  err("input.red.get('A', default=1)", "get() takes no keyword arguments")
  err("input.red.items(1)", "items() takes 0 argument(s), got 1")
  err("ref(input.red).values(all=1)", "values() takes no keyword arguments")
  -- every method says what it takes
  local b = require("script.builtins")
  for t, methods in pairs(b.METHODS) do
    for name in pairs(methods) do assert(b.TAKES[t][name], t .. "." .. name) end
  end
  -- output methods, which Python doesn't have
  assert(compile_err("output.set('A', 1, 2)"):find("set", 1, true))
  assert(compile_err("output.set('A', value=1)"):find("set", 1, true))
  assert(run("o = ref(output)\no.set('A', value=1)\n").status == "error")
end)

test("str.format reads references like f-strings, and takes '!' as a fill", function()
  local vm = run("s = ref(input.red.A)\nx = ('{:d}'.format(s), '{:05}'.format(s), '{}'.format(s), '{v:.1f}'.format(v=s), '{!r}'.format(s))\n"
    .. "y = (f'{s:d}', f'{s:05}', f'{s}', f'{s:.1f}', f'{s!r}')\nz = '{:>6}'.format(ref(input.red))\n",
    { inputs = { red = { ["virtual:signal-A"] = 7 } } })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "x"), gshow(vm, "y"))
  eq(gshow(vm, "x"), "('7', '00007', '7', '7.0', 'ref(input.red.A)')")
  eq(gshow(vm, "z"), "\"{'signal-A': 7}\"")
  eq(show("'{:!>5}'.format(3), '{0:!<4}'.format('a'), '{!r:!^5}'.format('a'), '{n:!=+4}'.format(n=2)"),
    "('!!!!3', 'a!!!', \"!'a'!\", '+!!2')")
  eq(run("x = '{!x}'.format(3)\n").error, "line 1: conversion must be !r or !s")
  eq(run("x = '{!r5}'.format(3)\n").error, "line 1: expected ':' after conversion specifier")
end)

test("quality: errors, compile-time checks and quality_of()", function()
  local function levels(name) return QUALITY_LEVELS[name] end
  local function cerr(src)
    local prog, err = compiler.compile(src, resolve, { quality_level = levels })
    assert(not prog, "expected compile error: " .. src)
    return err
  end
  assert(cerr('x = input.quality("rarest")'):find("unknown quality 'rarest'"))
  assert(cerr('x = input.red.quality(">=", "rarest")'):find("unknown quality 'rarest'"))
  assert(cerr('x = input.red.quality("=>", "rare")'):find("compares with"))
  assert(compiler.compile('x = input.quality(">=", "legendary")', resolve, { quality_level = levels }))
  -- names built at runtime are checked when they run
  local vm = run('q = "rar" + "est"\nx = input.quality(q)')
  eq(vm.status, "error")
  assert(vm.error:find("unknown quality 'rarest'"), vm.error)
  vm = run('op = "~"\nx = input.quality(op, "rare")')
  assert(vm.error:find("compares with"), vm.error)
  vm = run('x = input.quality(2)')
  assert(vm.error:find("quality names are strings"), vm.error)
  vm = run('x = input.quality()')
  assert(vm.error:find("takes 1 to 2 argument"), vm.error)
  vm = run('x = {}.quality("rare")')
  assert(vm.error:find("has no method 'quality'"), vm.error)
  -- quality_of()
  eq(show('quality_of("iron-plate@rare")'), "'rare'")
  eq(show('quality_of("iron-plate")'), "'normal'")
  eq(show('quality_of("fluid:water")'), "'normal'")
  eq(show('[quality_of(s) for s in input.keys()]'), "[]")
  vm = run("x = [quality_of(s) for s, v in input.red]", { inputs = { red = { ["item:gear@epic"] = 1, ["item:gear"] = 2 } } })
  eq(gshow(vm, "x"), "['epic', 'normal']") -- (in key order)
  vm = run('x = quality_of("bogus@rare")')
  assert(vm.error:find("unknown signal"), vm.error)
  vm = run('x = quality_of(5)')
  assert(vm.error:find("takes a signal name"), vm.error)
  -- older programs that use quality_of as their own name keep working
  eq(plain(run("quality_of = 3\nprint(quality_of)")), "3")
  eq(plain(run("def quality_of(s):\n    return 'mine'\nprint(quality_of('iron-plate@rare'))")), "mine")
  eq(plain(run("def f(quality_of):\n    return quality_of + 1\nprint(f(1))")), "2")
  -- and a quality method name on other values is only checked when it is a wire
  assert(compiler.compile('x = input.quality("rare")', resolve))
end)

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
  eq(plain(vm), "3 {'signal-B': 7}")
end)

test("ref: slice bounds and method arguments take a reference's value", function()
  local vm = run(table.concat({
    "s = ref(input.red.A)",
    "x = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]",
    "a = x[1:s]",
    "b = x[s:]",
    "c = x[::s]",
    "d = 'abcdefghij'[s:]",
    "e = (0, 1, 2, 3, 4, 5, 6, 7, 8)[s - 2:s]",
    "y = list(range(10))",
    "y[s:] = [70]",
    "y[0:s - 6] = []",
    "l = [0, 1, 2, 3, 4, 5, 6, 7, 8]",
    "p = l.pop(s)",
    "l.insert(s, 99)",
    "m = []",
    "m.extend(ref(input.red))",
    "m.append(s)",
  }, "\n"), { inputs = { red = { ["virtual:signal-A"] = 7 } } })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "a"), "[1, 2, 3, 4, 5, 6]")
  eq(gshow(vm, "b"), "[7, 8, 9]")
  eq(gshow(vm, "c"), "[0, 7]")
  eq(gshow(vm, "d"), "'hij'")
  eq(gshow(vm, "e"), "(5, 6)")
  eq(gshow(vm, "y"), "[1, 2, 3, 4, 5, 6, 70]")
  eq(var(vm, "p"), 7)
  eq(gshow(vm, "l"), "[0, 1, 2, 3, 4, 5, 6, 99, 8]")
  -- append keeps the reference itself, like a list literal does
  eq(gshow(vm, "m"), "[('signal-A', 7), ref(input.red.A)]")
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
  eq(plain(vm), "gt signal-A 9 2|change [('signal-A', 1)] 2|('signal-B', 2) 4|change [('signal-C', 1)] 6|"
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
  eq(plain(restored), "end of program, waiting for events|hit 3")
  -- a reference counts as one item, however many signals its wire has
  vm = run("a = [ref(input.red.A)] * 1000\nb = [ref(input)] * 1000\nc = [ref(input.red[str('A')]) for i in range(1000)]\n")
  eq(vm.status, "halted", vm.error)
  local m = vm_mod.memory(vm)
  assert(m < 4100, tostring(m)) -- 3 lists of 1000, plus the 1000 refs in c
end)

test("signal digits: a method call can follow, as in w.0.set(5)", function()
  local p = run("w = ref(output)\nw.0.set(5)\nw.1.set(6)\nx = [w.0 + w.1, 1.5, .5, 2., 1.e2]\n")
  eq(gshow(p, "x"), "[11, 1.5, 0.5, 2.0, 100.0]")
  eq(p.outputs.red["virtual:signal-0@normal"], 5)
  assert(compile_err("w = ref(output)\nw.0x.set(5)\n"):find("invalid number literal"))
end)

test("waits: input as the wire and a ref() to one wire don't fit", function()
  local msg = "all signals must be on the same wire"
  for _, line in ipairs({ "wait_lt(r, 5, input)", "wait_lt(r, 5, wire=input)", "wait_any(r, 'B', input)",
      "wait_any([r], input)", "on_lt(r, 5, input, lambda: print(1))" }) do
    local p = run("r = ref(input.red.A)\n" .. line .. "\n", { ticks = 3 })
    eq(p.status, "error", line)
    assert(p.error:find(msg, 1, true), p.error)
  end
  for _, line in ipairs({ "wait_lt(r, -5)", "wait_lt(r, -5, input.red)", "wait_lt(ref(input.A), -5, input)",
      "wait_lt('A', -5, input)", "wait_lt(n, -5, input)" }) do
    local p = run("r = ref(input.red.A)\nn = 'A'\n" .. line .. "\n", { ticks = 3 })
    eq(p.status, "waiting", tostring(p.error))
  end
  -- the bytecode is the same as in 1.3.1, so running programs carry on after an update
  local prog = compiler.compile("n = 'A'\nwait_lt(n, 5, input)\n", resolve)
  local found
  for pc, ins in ipairs(prog.code) do
    if ins[1] == "WAIT_EV" then found = pc eq(ins[3], "both") end
  end
  eq(prog.whole_waits[found], true)
end)

test("defaults: one that needs itself is an error, not an endless compile", function()
  compile_err("def f(x=f()):\n    return x\nf()\n", "1:9: the default of 'x' in f() calls f() again")
  compile_err("def f(x=g()):\n    return x\ndef g(y=f()):\n    return y\n", "again without")
  eq(gshow(run("def f(x=f(1)):\n    return x\ny = f()\n"), "y"), "1")
  eq(gshow(run("def f(x=lambda: f()):\n    return x\ny = f()\nz = y() == y\n"), "z"), "True")
  local src = "def f0(x=1):\n    return x\n"
  for i = 1, 24 do
    src = src .. ("def f%d(x=f%d() + f%d()):\n    return x\n"):format(i, i - 1, i - 1)
  end
  compile_err(src, "program too large")
end)

test("format: zeros are grouped, and a precision alone works as in Python", function()
  -- { value, spec, what Python gives }
  for _, c in ipairs({
    { "1234", "08,", "0,001,234" }, { "1234", "07,", "001,234" }, { "-1234", "09,", "-0,001,234" },
    { "1234", "0=8,", "0,001,234" }, { "1234", "0>8,", "0001,234" }, { "1234", "*=9,", "****1,234" },
    { "0", "04,", "0,000" }, { "1234567.5", "015,.1f", "0,001,234,567.5" }, { "255", "#010_x", "0x000_00ff" },
    { "12.0", "014,%", "01,200.000000%" }, { "1234", "8,", "   1,234" }, { "1234", "08", "00001234" },
    { "1.0", ".3", "1.0" }, { "123.0", ".3", "1.23e+02" }, { "123.0", ".4", "123.0" }, { "1e3", ".4", "1e+03" },
    { "0.5", ".1", "0.5" }, { "0.0001", ".2", "0.0001" }, { "0.00001234", ".2", "1.2e-05" },
    { "3.14159", ".3", "3.14" }, { "-2.0", ".5", "-2.0" }, { "100.0", ".3", "1e+02" },
  }) do
    eq(show("format(" .. c[1] .. ", '" .. c[2] .. "')"), "'" .. c[3] .. "'", c[1] .. " " .. c[2])
  end
end)

test("strings: searching very long repeating text gives the same results", function()
  local rep = string.rep
  local function same(s, q, from)
    local i, j = V.find_text(s, q, from)
    local a, b = s:find(q, from, true)
    eq(i, a)
    eq(j, b)
  end
  local s = rep("a", 20000) .. "b" .. rep("a", 9000)
  for _, q in ipairs({ rep("a", 9000) .. "b", rep("a", 4000) .. "b" .. rep("a", 4000), rep("a", 8000),
      rep("a", 9000) .. "c", rep("a", 20001), rep("ab", 4000), "b", "" }) do
    for _, from in ipairs({ 1, 500, 13000, 20002, #s, #s + 1 }) do same(s, q, from) end
  end
  local t = rep("abcab", 6000)
  for _, q in ipairs({ rep("abcab", 1500) .. "abcab", rep("abcab", 1200) .. "abd", rep("cabab", 1300) }) do
    for _, from in ipairs({ 1, 2, 7, 15000 }) do same(t, q, from) end
  end
  local p = run("s = 'a' * 30000\nq = 'a' * 9000\nx = [s.count(q), len(s.split(q)), len(s.replace(q, '-')), q in s,"
    .. " s.find(q + 'b'), s.startswith((q + 'b', q)), s.endswith(('b' + q, 'b')), s.index(q, 5)]\n")
  eq(gshow(p, "x"), "[3, 4, 3003, True, -1, True, False, 5]")
end)

test("strings: reading short text stays free, long text costs steps", function()
  local function steps(src)
    local prog = assert(compiler.compile("s = 'ab' * 40000\nt = 'ab' * 499\nwait()\n" .. src .. "\n", resolve))
    local vm, host = vm_mod.new(prog), make_host()
    host.now = 0
    vm_mod.run(vm, host, 1000000)
    host.now = 1
    vm_mod.wake(vm, 1, host)
    return vm_mod.run(vm, host, 1000000)
  end
  for _, op in ipairs({ "%s.find('c')", "%s.startswith(%s)", "%s.endswith((%s, 'x'))", "repr(%s)" }) do
    local base = steps((op:gsub("%%s", "'ab'")))
    eq(steps((op:gsub("%%s", "t"))), base, op)
    eq(steps((op:gsub("%%s", "s"))) >= 1250, true, op)
  end
  -- end= with many lines: the console keeps the last ones
  local p = run("print('x', end='\\n' * 5000 + 'y')\nprint('z')\n")
  eq(#p.log, 200)
  eq(p.log[200], "yz")
  eq(p.log.seq, 5001)
end)

test("sort: a long list with int keys keeps every item, in order", function()
  local builtins, V = require("script.builtins"), require("script.values")
  for _, reverse in ipairs({ false, true }) do
    for _, big in ipairs({ 0, 2147483647, -2147483648 }) do
      local n, items, keys = 140003, {}, {}
      for i = 1, n do items[i], keys[i] = i, big end
      keys[n] = big == 0 and 1 or 0
      local r = assert(builtins.keyed({}, "sort", V.list(items, n), V.list(keys, n), reverse and { reverse = true } or nil))
      local last_first = (keys[n] < big) ~= reverse -- the last item has another key than all others
      for i = 1, n do
        local want = last_first and (i == 1 and n or i - 1) or i
        if r[i] ~= want then error("item " .. i .. " is " .. tostring(r[i]) .. ", not " .. want) end
      end
    end
  end
  V.ops, V.steps = 0, 0
end)

test("limits: no list or tuple gets more than 100,000 items", function()
  local function ends(n, line)
    local prog = assert(compiler.compile("s = set(range(100000))\n" .. (n > 100000 and "s.add(-1)\n" or "") .. line .. "\n", resolve))
    local vm, host = vm_mod.new(prog), make_host()
    for now = 0, 400 do
      host.now = now
      if vm.status ~= "running" then break end
      vm_mod.run(vm, host, 100000)
    end
    return vm
  end
  for _, e in ipairs({ "list(s)", "tuple(s)", "sorted(s)", "sorted(s, key=abs)", "enumerate(s)", "zip(s, s)",
      "list(repr('a' * 99999) + '')", "reversed(repr('a' * 99999))", "DICT.keys()", "DICT.values()", "DICT.items()" }) do
    for _, n in ipairs({ 100000, 100001 }) do
      local line, size = "x = " .. e, n
      if e:find("DICT", 1, true) then
        line = "d = {}\nfor i in s: d[i] = i\n" .. line:gsub("DICT", "d")
      elseif e:find("repr", 1, true) then
        line = line:gsub("99999", n == 100000 and "99998" or "99999"):gsub(" %+ ''", "")
      end
      local vm = ends(size, line .. "\nprint(len(x))")
      if n == 100000 then
        eq(vm.status, "halted", e .. ": " .. tostring(vm.error))
        eq(vm.log[1]:match("%] (.*)"), "100000", e)
      else
        eq(vm.status, "error", e)
        assert(vm.error:find((e:find("tuple") and "tuple" or "list") .. " too long (over 100,000 items)", 1, true), e .. ": " .. vm.error)
      end
    end
  end
  -- going through a larger set is fine
  local vm = ends(100001, "n = 0\nfor x in s: n += 1\nprint(n, len(s), sum(s), max(s))")
  eq(vm.status, "halted", vm.error)
  eq(vm.log[1]:match("%] (.*)"), "100001 100001 704982703 99999")
end)

test("int: a text with many digits wraps like any other int", function()
  for _, x in ipairs({ { "9007199254740993", 1 }, { "-9007199254740993", -1 }, { "2147483648", -2147483648 },
      { "-2147483649", 2147483647 }, { "4294967296", 0 }, { "123456789012345678901234567890", 1312754386 },
      { "1_000_000", 1000000 }, { "0000000000000000000000000000012", 12 }, { " +42 ", 42 } }) do
    eq(expr_val("int('" .. x[1] .. "')"), x[2], x[1])
  end
  eq(expr_val("int('9' * 400) == int('9' * 32)"), true) -- (10 ** 32 is a multiple of 2 ** 32)
  eq(expr_val("int('-' + '9' * 50000) + int('9' * 50000)"), 0)
  for _, x in ipairs({ "", "-", "+-1", "1.5", "0x10", "1e3", "1 2" }) do
    eq(run("x = int('" .. x .. "')\n").status, "error", x)
  end
end)

test("calls: an argument given twice is an error", function()
  -- when it runs
  for _, x in ipairs({ { "print('a', 'b', sep='1', sep='2')", "print", "sep" }, { "enumerate(['a'], 2, start=9)", "enumerate", "start" },
      { "enumerate(['a'], start=2, start=9)", "enumerate", "start" }, { "sorted([1], reverse=True, reverse=False)", "sorted", "reverse" },
      { "sorted([1], key=abs, reverse=True, reverse=False)", "sorted", "reverse" }, { "dict(a=1, a=2)", "dict", "a" },
      { "{}.update(a=1, a=None)", "update", "a" }, { "'a-b'.split('-', sep='b')", "split", "sep" },
      { "'a-b'.split(sep='-', sep='b')", "split", "sep" }, { "max([], default=1, default=2)", "max", "default" } }) do
    local vm = run("x = 1\ny = " .. x[1] .. "\n")
    eq(vm.status, "error", x[1])
    eq(vm.error, "line 2: " .. x[2] .. "() got multiple values for argument '" .. x[3] .. "'", x[1])
  end
  -- when it compiles, for what the compiler handles itself
  for _, x in ipairs({ { "wait_gt('A', 1, timeout=1, timeout=2)", "wait_gt", "timeout" },
      { "wait_until(lambda: 1, timeout=1, timeout=2)", "wait_until", "timeout" }, { "sorted([1], key=abs, key=abs)", "sorted", "key" },
      { "max([1], key=abs, key=abs)", "max", "key" }, { "[1].sort(key=abs, key=abs)", "sort", "key" } }) do
    local prog, e = compiler.compile(x[1] .. "\n", resolve)
    assert(not prog and e:find(x[2] .. "() got multiple values for argument '" .. x[3] .. "'", 1, true), x[1] .. ": " .. tostring(e))
  end
  eq(run("x = list(enumerate(['a'], start=2))\nprint('a', 'b', sep='-', end='.')\n").status, "halted")
end)

test("steps: del of a list item costs 1 step per 4 items that move", function()
  local function steps(i)
    local prog = assert(compiler.compile("xs = [0, 1, 2, 3, 4]\ndel xs[" .. i .. "]\nwait()\n", resolve, { optimize = false }))
    return vm_mod.run(vm_mod.new(prog), make_host(), 1000)
  end
  eq(steps(4), 12)
  eq(steps(3), 12)
  eq(steps(0), 13)
end)

test("steps: every operation costs the steps it always did, on the same ticks", function()
  -- Programs rely on how long they take. Each line: a program (after the setup below), the steps
  -- it takes in all, and the tick it ends on with 7 steps
  -- per tick (never: it waits for something that doesn't happen). These are the counts from
  -- before the charging was moved to one place (script/values.lua, touch and charge). If one has
  -- to change, the timing of players' programs changes: ask first, and say so in the changelog.
  -- These are the steps without script/optimizer.lua, which running programs of older versions still have.
  local setup = "xs=list(range(40))\nys=[str(i) for i in xs]\nfs=[i*1.5 for i in xs]\nd={i:i for i in xs}\n"
    .. "s=set(xs)\nt=tuple(xs)\nst='abc,'*200\nps=[(40-i,i) for i in xs]\nM=0\n"
  local function measure(src, budget)
    local vm, host = vm_mod.new(assert(compiler.compile(setup .. src .. "\nM=1\n", resolve, { optimize = false }))), make_host()
    for i = 1, 60 do host.red["item:thing-" .. i] = i * 7 end
    host.red["virtual:signal-A"], host.green["virtual:signal-A"], host.green["item:w"] = 5, -5, 3
    local total = 0
    for now = 0, 4000 do
      host.now = now
      if now == 2 then
        host.red = { ["item:thing-1"] = 1 }
        for i = 1, 40 do host.red["item:q" .. i] = i end
      end
      vm_mod.wake(vm, now, host, budget)
      if vm.status == "running" then total = total + vm_mod.run(vm, host, budget) end
      if vm.status == "halted" or vm.status == "error" then return total, now, vm.error end
    end
  end
  local n = 0
  for src, steps, last in ([==[
x=xs+xs => 1235 176
x=t+t => 1235 176
x=xs*3 => 1245 177
x=3*t => 1245 177
x=s|{1,99} => 1237 176
x=s&{1,99} => 1227 175
x=s-{1} => 1235 176
x=s^{1,99} => 1237 176
x=d|{1:2,99:1} => 1239 176
x=st+st => 1240 177
x=st*3 => 1252 178
x='b' in st => 1227 175
x=30 in xs => 1222 174
x=30 in s => 1215 173
x=xs==list(xs) => 1236 176
x=d==dict(d) => 1246 177
x=s=={1} => 1216 173
x=xs<ys if False else xs<xs => 1227 175
x=input.red+input.red => 1275 179
x=input.red*2 => 1245 176
x=-input.red => 1244 176
x=input.red==input.red => 1275 179
x=input==input => 1275 179
x=len(input) => 1229 174
x=dict(input.red) => 1244 176
x=input.red.items() => 1244 176
x=input.red.keys() => 1244 176
x=input.red.values() => 1244 176
x=input.red.quality('normal') => 1245 176
x='x' in input.red => 1230 174
x=sorted(ps) => 1389 198
x=sorted(xs) => 1264 180
x=sorted(xs,key=lambda x:-x) => 1548 221
x=sorted(ys,reverse=True) => 1265 180
x=min(xs) => 1224 174
x=max(xs,key=lambda x:x) => 1468 209
x=sum(xs) => 1224 174
x=sum([[1,2],[3]]*9,[]) => 1236 176
x=sum(fs) => 1224 174
x=reversed(xs) => 1224 174
x=list(enumerate(xs)) => 1235 176
x=zip(xs,ys) => 1235 176
x=any(xs) => 1224 174
x=all(xs) => 1224 174
x=list(xs) => 1224 174
x=tuple(xs) => 1224 174
x=set(xs) => 1234 176
x=set(ps) => 1394 199
x=dict(ps) => 1234 176
x=dict(d,a=1) => 1235 176
x=str(xs) => 1224 174
x=repr(d) => 1234 176
x=f'{xs}{st}' => 1241 177
x=xs[2:30] => 1224 174
x=st[::2] => 1317 188
x=xs[::-1] => 1227 175
x=xs.copy() => 1224 174
x=xs.index(30) => 1232 175
x=xs.count(3) => 1235 176
x=t.index(30) => 1232 175
x=d.keys() => 1224 174
x=d.values() => 1224 174
x=d.items() => 1224 174
x=d.copy() => 1234 176
x=d.get(3) => 1215 173
x=s.copy() => 1234 176
x=s.union(xs) => 1275 182
x=s.union({1},[2]) => 1258 179
x=s.intersection({1}) => 1226 175
x=s.difference(xs) => 1255 179
x=st.split(',') => 1277 182
x=st.split() => 1226 175
x=','.join(ys) => 1226 175
x=st.strip() => 1226 175
x=st.strip('a') => 1227 175
x=st.count('a') => 1227 175
x=st.replace('a','b') => 1228 175
x='{}'.format(xs) => 1227 175
x='{} {}'.format(st,st) => 1241 177
x=format(5,'>20') => 1215 173
x=math.gcd(12,18) => 1215 173
x=random.choice(xs) => 1224 174
x={(i,i):i for i in xs} => 1696 242
x=(1,2) in set(ps) => 1402 200
x=divmod(7,2) => 1215 173
x=st<st => 1227 175
x=int('5') => 1214 173
xs+=xs => 1225 174
xs*=2 => 1235 176
s|={1,99,100} => 1239 176
s&={1,2} => 1218 173
s-={1,2} => 1236 176
s^={1,99} => 1237 176
d|={1:2,99:1} => 1219 174
xs.append(1) => 1215 173
xs.extend(xs) => 1225 174
xs.insert(0,1) => 1226 175
xs.pop() => 1214 173
xs.pop(0) => 1224 174
xs.remove(30) => 1231 175
xs.sort() => 1254 179
xs.sort(key=lambda x:-x) => 1550 221
ps.sort() => 1379 196
xs.reverse() => 1224 174
xs.clear() => 1214 173
d.update({1:5,77:1}) => 1220 174
d.pop(30) => 1225 174
d.setdefault(99,1) => 1216 173
s.add(99) => 1215 173
s.remove(30) => 1225 174
s.discard(1) => 1225 174
s.pop() => 1224 174
del xs[0] => 1223 174
del xs[-1] => 1214 173
del xs[-1]; del xs[-1]; del xs[-1]; z=xs+xs => 1242 177
del d[30] => 1224 174
xs[1:3]=ys => 1245 177
random.seed(1); random.shuffle(xs) => 1227 175
output=input.red => 1243 176
output={'A':1,'B':2,'C':3,'D':4} => 1223 174
output.red=input.red*2 => 1260 177
output=input.red; x=len(output) => 1261 177
clear(output) => 1213 173
for i in input.red: pass => 1427 193
for i in xs: pass => 1334 190
for c in st[:20]: pass => 1288 183
a,b=ps[0] => 1217 173
t+=t => 1235 176
st+=st => 1240 177
x=xs+xs; y=x+x; z=s|s => 1323 188
wait_change(input.red,timeout=3) => 1229 177
wait_gt(ANY_SIGNAL,9999999,timeout=3) => 1231 177
wait_gt(EVERY_SIGNAL,300,timeout=3) => 1231 177
wait_any(ANY_SIGNAL) => 1230 174
wait_nonempty() => 1233 175
wait_empty(timeout=2) => 1217 174
on_change(input.red,lambda c:c); wait(3); halt() => 1232 183
on_change(input.red,sorted); wait(5); halt() => 1230 185
on_nonempty(input.red,sorted); wait(5); halt() => 1215 204
wait_until(lambda: len(xs+xs)>999,timeout=3) => 1335 177
x=1 => 1213 173
x=-5 => 1213 173
x=y=1 => 1215 173
a,b=1,2 => 1217 173
a,(b,c)=1,(2,3) => 1221 174
x=xs[3] => 1215 173
x=d[3] => 1215 173
x=st[3] => 1215 173
xs[3]=1 => 1215 173
d[3]=1 => 1215 173
xs[3]+=1 => 1219 174
d[3]+=1 => 1219 174
x=0; x+=1 => 1217 173
x=-x if False else ~5 => 1216 173
x=not M => 1214 173
x=M and 1 => 1214 173
x=1 and M or 2 => 1219 174
x=1<2<3 => 1220 174
x=3<2<1 => 1218 173
x=1 if M else 2 => 1215 173
if M==0: x=1 => 1217 173
if M: x=1; else: x=2 => 1215 173
while M<5: M+=1 => 1260 179
while True: break => 1214 173
for i in range(5): pass => 1230 175
for i in range(9): continue => 1242 177
for a,b in ps[:3]: pass => 1233 176
def f(): pass; f() => 1215 173
def f(): return 1; x=f() => 1215 173
def f(a,b=2): return a+b; x=f(1); y=f(1,3); z=f(b=1,a=2) => 1235 176
def f(n): return n if n<2 else f(n-1)+f(n-2); x=f(7) => 1641 234
def f():;     global x;     x=1; f() => 1217 173
def f():;     a=1;     b=a;     del a;     return b; x=f() => 1220 174
f=lambda a: a+1; x=f(2) => 1221 174
fs=[abs,len]; x=fs[0](-3) => 1221 174
x=[i*i for i in xs if i%2] => 1556 222
x={i%7 for i in xs} => 1496 213
x={i:1 for i in ys} => 1456 207
x=[[0]*3 for _ in range(4)] => 1249 178
x=(1,2,'a',[3],{4:5},{6}) => 1223 174
x=f'{M}' => 1215 173
x=f'{M:>5} {st[:3]!r} {M=}' => 1226 175
x=input.A => 1213 173
x=input.red.A+input.green.A => 1215 173
x=input['iron-plate'] => 1213 173
x=input['iron-'+'plate'] => 1216 173
x=input.red => 1228 174
output.A=1 => 1213 173
output.red.A=1 => 1213 173
output.green['iron-'+'plate']=1 => 1216 173
output.A+=1 => 1215 173
output.red['iron-'+'plate']+=1 => 1220 174
x=output.A => 1213 173
x=output.red['iron-'+'plate'] => 1216 173
output.set('A',1) => 1215 173
x=ref(input.red.A); y=x+1 => 1217 173
w=ref(output.red); w.A=1; w['B']=2; w.A+=1; w.set('C',3) => 1232 175
x=input.red.get('A') => 1230 174
x='A' in input.red => 1230 174
print(1) => 1214 173
print('a','b',sep='-') => 1216 173
x=tick() => 1213 173
x=math.floor(2.5) => 1214 173
x=math.pi => 1213 173
wait() => 1214 173
wait(5) => 1214 177
halt() => 1209 172
del M; M=0 => 1214 173
random.seed(3); x=random.randint(1,6); y=random.random(); z=random.uniform(1,2) => 1224 174
wait_signal('A',timeout=3) => 1215 175
wait_lt('A',-5,timeout=3) => 1216 176
wait_gt('A',-5) => 1216 never
wait_any('A','B',timeout=3) => 1216 173
wait_power() => 1214 173
wait_until(lambda: False,timeout=3) => 1235 176
wait_until(lambda: 1) => 1220 174
]==]):gmatch("([^\n]+) => (%d+) (%w+)\n") do
    n = n + 1
    src = src:gsub("; ", "\n")
    local total, _, e = measure(src, 100000)
    eq(e, nil, src)
    eq(total, tonumber(steps), src .. ": steps")
    local _, now = measure(src, 7)
    eq(tostring(now or "never"), last, src .. ": last tick")
  end
  eq(n, 216)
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

test("bytecode: programs from before ref() compile to the bytecode they always had", function()
  -- Saved programs keep their state over a mod update only when their bytecode is the same.
  -- This is the bytecode of 1.3.0. If it has to change, running programs restart: say so in
  -- the changelog.
  -- (This is the plain bytecode, before script/optimizer.lua. That can change: see carry_on in control.lua.)
  local prog = assert(compiler.compile("on_lt(input.red.A, 5, lambda: 0)\nwait_gt('B', 1, input.green)\n"
    .. "wait_any('A', 'B', wire=input.red)\nx = input.red['A']\noutput.A = 1\nx += len([1, 'a'])\n"
    .. "if x > 2:\n    print(x)\n", resolve)).base
  local out = {}
  for i, ins in ipairs(prog.code) do
    local words = {}
    for j = 1, 6 do
      if ins[j] ~= nil then words[#words + 1] = tostring(ins[j]) end
    end
    out[i] = table.concat(words, " ")
  end
  eq(table.concat(out, "\n"), [[
PUSH virtual:signal-A
PUSH 5
MKFUNC 1 0
ON_EV lt red
POP
PUSH B
PUSH 1
PUSH_NONE
WAIT_EV gt green
POP
PUSH A
PUSH B
PUSH_NONE
WAIT_EV any red 2
POP
READ red 1
STORE_G 1
PUSH 1
WRITE 1 both
LOAD_G 1
PUSH 1
PUSH a
BUILD_LIST 2
CALL len 1
BIN_I +
STORE_G 1
LOAD_G 1
PUSH 2
CMP >
JZ 34
LOAD_G 1
CALL print 1
POP
HALT
PUSH 0
RET]])
  -- the waits and attribute changes only add code paths for references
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

test("imports: a function can assign a module's variables", function()
  local m = "x = 1\ny = 0\nlog = []\ndef get():\n    return x\ndef own():\n    x = 50\n    return x\n"
    .. "def set_global(v):\n    global x\n    x = v\n"
  local vm = run_lib("import m\ndef f():\n    m.x = 5\n    m.x += 2\n    return m.x\na = f()\nb = m.get()\n"
    .. "c = m.own()\nd = m.x\nm.set_global(9)\ne = m.x\n", { m = m })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "a") .. " " .. gshow(vm, "b"), "7 7", "the module sees the new value")
  eq(gshow(vm, "c") .. " " .. gshow(vm, "d"), "50 7", "a module's own function still makes a local")
  eq(gshow(vm, "e"), "9")
  -- += alone, and reading before the assignment
  vm = run_lib("import m\ndef f():\n    before = m.x\n    m.x += 1\n    return before\na = f()\n", { m = m })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "a") .. " " .. gshow(vm, "m.x"), "1 2")
  -- unpacking, chained assignment, for loops and comprehensions
  vm = run_lib("import m\ndef f():\n    m.x, k = 3, 4\n    m.y = z = k\n    m.log.append((m.x, m.y, z))\n"
    .. "    for m.x in range(3): pass\n    m.log.append(m.get())\n    r = [m.get() for m.x in [7, 8]]\n    return r\n"
    .. "a = f()\n", { m = m })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "m.log"), "[(3, 4, 4), 2]")
  eq(gshow(vm, "a"), "[7, 8]")
  -- in a lambda, through import ... as, a nested import and a shared program
  local lib = { m = m, n = "import m\ndef bump():\n    m.x += 10\n", ["shared.s"] = "v = 1\ndef get():\n    return v\n" }
  vm = run_lib("import n\nimport n as q\nimport shared.s\nfrom shared import s as t\ndef f():\n    n.m.x = 2\n    n.bump()\n"
    .. "    q.m.x += 1\n    shared.s.v = 6\n    t.v += 1\n    return [n.m.get(), shared.s.get()]\na = f()\n"
    .. "g = lambda: [n.m.get() for n.m.x in [4]]\nb = g()\nc = n.m.x\n", lib)
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "a") .. " " .. gshow(vm, "b") .. " " .. gshow(vm, "c"), "[13, 7] [4] 4")
  -- the same limits as at the top level: functions and modules can't be replaced, del takes no m.x
  assert(lib_err("import m\ndef f():\n    m.get = 1\n", lib):find("it is a function of m", 1, true))
  assert(lib_err("import n\ndef f():\n    n.m = 1\n", lib):find("it is a module", 1, true))
  assert(lib_err("import m\ndef f():\n    for m.get in [1]: pass\n", lib):find("it is a function of m", 1, true))
  assert(lib_err("import m\ndef f():\n    del m.x\n", lib):find("del only works on names and items", 1, true))
end)

test("imports: a comprehension in a module's parameter default", function()
  local vm = run_lib("import m\ni = 1\na = m.f()\nb = i\nc = m.i\n",
    { m = "i = 5\nk = 2\ndef f(a=[i * k for i in range(3)]):\n    return a\n" })
  eq(vm.status, "halted", vm.error)
  eq(gshow(vm, "a") .. gshow(vm, "b") .. gshow(vm, "c"), "[0, 2, 4]15")
end)

test("imports: errors", function()
  local lib = { h = HYST, bad = "x = (\n", cyc1 = "import cyc2\n", cyc2 = "import cyc1\n", self = "import self\n",
    rt = "def f():\n    return 1 // 0\n" }
  assert(lib_err("import nope\n", lib):find("^1:8: no program called 'nope' in your programs"))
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
  assert(lib_err("import a.b\n", lib):find("no mod adds a library called 'a'. Only shared.name and library.name can have a dot"))
  assert(lib_err("import shared.bad\n", lib):find("can only import shared programs"))
  assert(lib_err("import shared.nope\n", lib):find("no program called 'nope' in the Shared library"))
  -- shared is an ordinary name in a program that doesn't import it
  eq(gshow(run("shared = 3\n"), "shared"), "3")
end)

test("imports: programs of a library mod", function()
  local lib = {
    ["std.a"] = "def f():\n    return 'std'\n",
    ["std.b"] = "from std import a\nimport more.c\ndef g():\n    return a.f() + more.c.V\n",
    ["more.c"] = "V = '!'\n",
    ["std.bad"] = "import own\n",
    ["std.worse"] = "import shared.s\n",
    ["shared.s"] = "import std.a\nfrom std import b\ndef h():\n    return std.a.f() + b.g()\n",
    own = "V = 1\n",
  }
  local mods = { libraries = { std = true, more = true } }
  local function go(src, with, opts)
    local prog, err = compiler.compile(src, resolve, { modules = lib_of(with or lib), libraries = (opts or mods).libraries })
    assert(prog, err)
    local vm = vm_mod.new(prog)
    vm_mod.run(vm, make_host(), 1000)
    eq(vm.status, "halted", vm.error)
    return vm, prog
  end
  local function fails(src, want, with, opts)
    local prog, err = compiler.compile(src, resolve, { modules = lib_of(with or lib), libraries = (opts or mods).libraries })
    assert(not prog, "compiles: " .. src)
    assert(err:find(want, 1, true), err)
  end
  local USE = "import std.a\nimport std.a as x\nfrom std import b\nfrom std.b import g\nimport shared.s\n"
    .. "r = [std.a.f(), x.f(), b.g(), g(), shared.s.h()]\n"
  local vm, prog = go(USE)
  eq(gshow(vm, "r"), "['std', 'std', 'std!', 'std!', 'stdstd!']")
  -- the program carries them, and the copies are enough when the mod is gone
  vm = go(USE, prog.imports, {})
  eq(gshow(vm, "r"), "['std', 'std', 'std!', 'std!', 'stdstd!']")
  -- a player's own program called std was there first, but not for shared programs and library mods
  lib.std = "a = 5\nb = 6\n"
  eq(gshow(go("from std import a\nr = a\n"), "r"), "5")
  eq(gshow(go("import std\nr = std.b\n"), "r"), "6")
  eq(gshow(go("import shared.s\nr = shared.s.h()\n"), "r"), "'stdstd!'")
  lib.std = nil
  -- a program can use the name for its own things
  eq(gshow(go("std = 3\n"), "std"), "3")
  fails("import std\n", "import std.name or from std import name")
  fails("import std.nope\n", "no program called 'nope' in the std library")
  fails("from std import nope\n", "no program called 'nope' in the std library")
  fails("import std.a\nstd.b.g()\n", "std.b isn't imported here; add import std.b")
  fails("import std.a\nstd = 3\n", "imported and also assigned")
  fails("import std.bad\n", "can only import programs of library mods")
  fails("import std.worse\n", "can only import programs of library mods")
  fails("import std.a\n", "no mod adds a library called 'std'", {}, {})
  fails("from std import a\n", "no program called 'std' in your programs", {}, {})
  fails("import std.a.f\n", "'std.a.f': Only shared.name and library.name can have a dot")
end)

test("library mods: mistakes are found when the game starts", function()
  local function start(protos)
    local env = setmetatable({ data = { raw = { ["mod-data"] = protos } } }, { __index = _G })
    return pcall(assert(loadfile("data-final-fixes.lua", "t", env)))
  end
  local function lib(data) return { data_type = "macroprocessor-library", data = data } end
  local good = { prefix = "std", programs = { a = { source = "import own\n" } } }
  assert(start(nil))
  assert(start({ x = lib(good), other = { data_type = "something", data = {} }, plain = { data = {} } }))
  local function fails(data, want)
    local ok, err = start({ mylib = lib(data) })
    assert(not ok and err:find('library "mylib"', 1, true) and err:find(want, 1, true), tostring(err))
  end
  local ok = { a = { source = "" } }
  fails({ programs = ok }, "prefix must be")
  fails({ prefix = "my-lib", programs = ok }, "prefix must be")
  fails({ prefix = "shared", programs = ok }, "that is the Shared library")
  for _, name in ipairs({ "math", "random", "if", "assert", "input", "on_gt", "sum" }) do
    fails({ prefix = name, programs = ok }, "programs can't import")
  end
  fails({ prefix = "std" }, "programs must be")
  fails({ prefix = "std", programs = {} }, "programs must be")
  fails({ prefix = "std", programs = { ["a b"] = { source = "" } } }, "can't be the name")
  fails({ prefix = "std", programs = { "x" } }, "can't be the name")
  fails({ prefix = "std", programs = { ["while"] = { source = "" } } }, "programs can't import")
  fails({ prefix = "std", programs = { a = "x = 1" } }, "needs a source")
  fails({ prefix = "std", programs = { a = { source = ("#"):rep(compiler.MAX_SOURCE + 1) } } }, "is longer than")
  fails({ prefix = ("a"):rep(41), programs = ok }, "up to 40")
  -- what a newer version may know, and what only breaks one program, goes in the log
  local logged, old = {}, rawget(_G, "log")
  _G.log = function(line) logged[#logged + 1] = line end
  local started, why = start({ mylib = lib({ prefix = "std", extra = {}, programs = {
    a = { source = "x = = 1\n", extra = "" }, b = { source = "x = 1\n" } } }) })
  _G.log = old
  assert(started, why)
  eq(#logged, 3, table.concat(logged, "\n"))
  for _, want in ipairs({ 'library "mylib": it has an unknown field "extra"', 'program "a" has an unknown field "extra"',
    'program "a" doesn\'t compile: 1:5' }) do
    assert(table.concat(logged, "\n"):find(want, 1, true), want .. " in " .. table.concat(logged, "\n"))
  end
  local fine, err = start({ x = lib(good), y = lib(good) })
  assert(not fine and err:find('"x" already adds a library called "std"', 1, true), err)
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
  for _, k in ipairs({ "defines", "script", "remote", "commands", "storage", "game", "prototypes", "settings", "log", "helpers", "rendering",
      "table_size" }) do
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
  _G.rendering = { clear = function() end }
  _G.game = { tick = 0, get_player = function(i) return players[i] end, players = players }
  _G.prototypes = anything()
  _G.settings = { global = { ["macroprocessor-instructions-per-tick"] = { value = 1000 } } }
  _G.log = function() end
  _G.table_size = function(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
  end
  -- (helpers.create_profiler: the editor's timing, while an editor is open)
  _G.helpers = { create_profiler = function() return setmetatable({}, { __index = function() return function() end end }) end }
  local forces = { { index = 1, connected_players = {} }, { index = 2, connected_players = {} } }
  local gui_stub = setmetatable({}, { __index = function() return function() end end })
  gui_stub.console_lines = function(proc)
    if proc.vm then return proc.vm.log end
    proc.console = proc.console or {}
    return proc.console
  end
  gui_stub.source_text = function(p) return p.text end
  gui_stub.set_source_text = function(p, text) p.text = text end
  gui_stub.switch_program = gui_stub.set_source_text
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
        force = forces[force or 1], position = ev.position or { x = unit, y = 0 }, surface_index = 1, status = "working", is_freezable = false, frozen = false,
        red = {}, green = {}, wired = false }, { __index = anything() })
      -- circuit inputs: entity.red / entity.green = { [name] = count } (virtual signals), entity.wired
      local W = defines.wire_connector_id
      entity.get_circuit_network = function() return entity.wired or nil end
      entity.get_signal = function(sig, a, b)
        local n = 0
        for _, c in ipairs({ a, b }) do
          if c == W.combinator_input_red then n = n + (entity.red[sig.name] or 0) end
          if c == W.combinator_input_green then n = n + (entity.green[sig.name] or 0) end
        end
        return n
      end
      entity.get_signals = function(a, b)
        local list = {}
        for _, c in ipairs({ a, b }) do
          local t = c == W.combinator_input_red and entity.red or c == W.combinator_input_green and entity.green or {}
          local names = {}
          for name in pairs(t) do names[#names + 1] = name end
          table.sort(names)
          for _, name in ipairs(names) do list[#list + 1] = { signal = { type = "virtual", name = name }, count = t[name] } end
        end
        return #list > 0 and list or nil
      end
      ev.entity = entity
      -- (what a ghost can carry onto the entity before the event)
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
    h.handlers = handlers
    -- one game tick: the processors run, as on_tick does
    function h.on_tick(t)
      game.tick = t
      handlers[defines.events.on_tick]({ tick = t })
    end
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

test("library: Save on a loaded program saves it, and changes no processor", function()
  with_control(function(h)
    local lib, api = h.lib, h.api()
    local a, b = h.player(1), h.player(2)
    lib.save(lib.shared(1), "u", "x = 1\n", "P1", 0)
    lib.save(lib.private(1), "u", "mine = 1\n", "P1", 0)
    local user = h.build({ player_index = 1 })
    api.set_source(user.entity.unit_number, "import shared.u\nprint(shared.u.x)\nwait(100)\n", 1)
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    local vm, user_vm = p.vm, user.vm
    -- text that doesn't compile can be saved (only Save and deploy checks it)
    a.text, a.cur, a.cur_shared = "x = (\n", "u", true
    h.tick(77)
    h.click(a, "lib_save", p)
    eq(a.msg[1], "macroprocessor.lib-saved")
    eq(a.msg[2], "u")
    eq(lib.get(lib.shared(1), "u").source, "x = (\n")
    eq(lib.get(lib.private(1), "u").source, "mine = 1\n", "the other section's program of that name is left alone")
    eq(p.lib_name, "u")
    eq(p.lib_private, nil)
    assert(p.vm == vm and user.vm == user_vm, "saving restarts nothing")
    eq(h.imported(user, "shared.u"), "x = 1\n")
    -- a player's own program
    a.text, a.cur, a.cur_shared = "mine = 2\n", "u", false
    h.click(a, "lib_save", p)
    eq(lib.get(lib.private(1), "u").source, "mine = 2\n")
    eq(p.lib_private, true)
    eq(p.lib_owner, 1)
    -- nothing loaded, or a program that is gone: it asks for a name instead
    for _, name in ipairs({ false, "gone" }) do
      b.text, b.cur, b.cur_shared = "y = 1\n", name or nil, true
      h.click(b, "lib_save", p)
      eq(b.msg[1], "macroprocessor.lib-name-prompt")
    end
    eq(lib.get(lib.shared(1), "gone"), nil)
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

test("library: the admins-only map setting keeps others from changing the Shared library", function()
  with_control(function(h)
    local lib, api = h.lib, h.api()
    local admin, other = h.player(1), h.player(2)
    admin.admin, other.admin = true, false
    package.loaded["script.gui"].library_delete_armed = function(p) return p.cur end
    lib.save(lib.shared(1), "u", "x = 1\n", "P1", 0)
    lib.save(lib.shared(1), "v", "y = 1\n", "P1", 0)
    lib.save(lib.private(2), "mine", "z = 1\n", "P2", 0)
    local p = h.build({ player_index = 2 })
    -- off (the default): anyone on the force changes it, as before
    eq(settings.global["macroprocessor-shared-admins-only"], nil)
    other.text, other.cur, other.cur_shared = "x = 2\n", "u", true
    h.click(other, "lib_save", p)
    eq(lib.get(lib.shared(1), "u").source, "x = 2\n")
    -- on: a player who isn't an admin can't save, deploy, delete or share
    settings.global["macroprocessor-shared-admins-only"] = { value = true }
    for _, action in ipairs({ "lib_save", "lib_deploy" }) do
      other.text, other.cur, other.cur_shared, other.msg = "x = 3\n", "u", true, nil
      h.click(other, action, p)
      eq(other.msg[1], "macroprocessor.lib-shared-admins-only", action)
      eq(lib.get(lib.shared(1), "u").source, "x = 2\n", action)
    end
    other.cur, other.cur_shared = "v", true
    h.click(other, "lib_delete_shared", p)
    eq(other.msg[1], "macroprocessor.lib-shared-admins-only")
    assert(lib.get(lib.shared(1), "v"), "not deleted")
    other.cur, other.cur_shared = "mine", false
    h.click(other, "lib_share", p)
    eq(other.msg[1], "macroprocessor.lib-shared-admins-only")
    assert(lib.get(lib.private(2), "mine") and not lib.get(lib.shared(1), "mine"), "not shared")
    -- their own programs are theirs to change, and shared programs still import
    other.text, other.msg = "z = 2\n", nil
    h.click(other, "lib_save", p)
    eq(lib.get(lib.private(2), "mine").source, "z = 2\n")
    eq(api.set_source(p.entity.unit_number, "import shared.u\nprint(shared.u.x)\n", 2), nil)
    -- an admin can do all of it
    admin.text, admin.cur, admin.cur_shared = "x = 4\n", "u", true
    h.click(admin, "lib_deploy", p)
    eq(admin.msg[1], "macroprocessor.lib-deployed")
    eq(lib.get(lib.shared(1), "u").source, "x = 4\n")
    admin.cur, admin.cur_shared = "v", true
    h.click(admin, "lib_delete_shared", p)
    eq(lib.get(lib.shared(1), "v"), nil)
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

test("editor: two players in the same processor don't bring back old code", function()
  with_control(function(h)
    local a, b = h.player(1), h.player(2)
    local gui = package.loaded["script.gui"]
    gui.FRAME = "frame"
    gui.open = function(p, unit, proc) storage.open_guis[p.index], p.text = unit, proc.draft or proc.source end
    gui.close = function(p) storage.open_guis[p.index], p.text = nil, nil end
    local function open(p, entity) h.handlers[defines.events.on_gui_opened]({ player_index = p.index, entity = entity }) end
    local function close(p)
      h.handlers[defines.events.on_gui_closed]({ player_index = p.index, element = { valid = true, name = "frame" } })
    end
    local p, e = h.build({ player_index = 1, tags = { macroprocessor_source = "output.A = 1\n" } })
    open(a, e)
    open(b, e)
    -- b typed nothing: a's Run shows up there, and closing leaves no draft
    p.breakpoints = { [1] = true }
    a.text = "output.A = 2\n"
    h.click(a, "run", p)
    eq(b.text, "output.A = 2\n")
    eq(p.breakpoints and p.breakpoints[1], true)
    close(b)
    eq(p.draft, nil)
    -- a player who only looks doesn't drop the other's draft
    open(b, e)
    a.text = "output.A = 3\n"
    close(a)
    eq(p.draft, "output.A = 3\n")
    close(b)
    eq(p.draft, "output.A = 3\n")
    -- text b typed stays, as b's draft
    open(a, e)
    open(b, e)
    b.text = "output.A = 4\n"
    h.click(a, "run", p)
    eq(p.source, "output.A = 3\n")
    eq(b.text, "output.A = 4\n")
    close(b)
    eq(p.draft, "output.A = 4\n")
    -- typing back to the program drops the draft
    open(b, e)
    b.text = "output.A = 5\n"
    h.click(b, "stop", p)
    eq(p.draft, "output.A = 5\n")
    b.text = p.source
    close(b)
    eq(p.draft, nil)
  end)
end)

test("debug pane: the owner comes last", function()
  local gui = require("script.gui")
  local saved = { game = _G.game, settings = _G.settings, defines = _G.defines, storage = _G.storage }
  local ok, e = pcall(function()
    _G.storage = {}
    _G.game = { tick = 0, get_player = function(i) return i == 1 and { name = "P1" } or nil end }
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
    eq(p.children[#p.children].caption, "P1")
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
  eq(#heads, 3)
  for _, h in ipairs(heads) do eq(h.style.width, 260 - 24) end
  for _, l in ipairs(labels) do
    local key = type(l.spec.caption) == "table" and l.spec.caption[1]
    assert(key ~= "macroprocessor.library-heading", "My programs still has a title")
    assert(l.style.horizontally_squashable, "a header caption can push the buttons out: " .. tostring(key))
  end
  eq(#labels, 2) -- only "Shared library" and "My blueprints"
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

test("update: old processors have no owner until a player runs them", function()
  with_control(function(h)
    local a, b = h.player(1), h.player(2)
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(100)\n" } })
    local q = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(100)\n" } })
    p.import_owner, q.import_owner = nil, nil -- as a 1.2.1 save left them: no owner
    p.entity.last_user = setmetatable({ valid = true, index = 2 }, {})
    q.entity.combinator_description = "a note of the player's own"
    h.configuration_changed()
    eq(p.import_owner, nil, "the update gives no owner, not even the last user")
    eq(q.import_owner, nil)
    eq(q.entity.combinator_description, "a note of the player's own")
    -- the first player to press Run owns it, and keeps it
    b.text = "wait(100)\n"
    h.click(b, "reset", p)
    eq(p.import_owner, 2)
    a.text = "wait(100)\n"
    h.click(a, "reset", p)
    eq(p.import_owner, 2)
  end)
end)

-- Lifecycle: blueprints, ghosts, undo, clones, removal, circuit control, mod updates --------

local TAG = "macroprocessor_source"
local LOOP = "n = 0\nwhile True:\n    n += 1\n    wait()\n"

local function blueprint_of(h, entities, player_index)
  local tags = {}
  local bp = { set_blueprint_entity_tag = function(i, k, v)
    tags[i] = tags[i] or {}
    tags[i][k] = v
  end }
  h.handlers[defines.events.on_player_setup_blueprint]({ player_index = player_index or 1, stack = bp,
    mapping = { get = function() return entities end } })
  return tags
end

test("blueprint: tags carry the program, its stopped state, a shared link and its imports", function()
  with_control(function(h)
    local lib, api = h.lib, h.api()
    h.player(1); h.player(2)
    lib.save(lib.private(1), "helper", "V = 'v1'\n", "P1", 0)
    lib.save(lib.shared(1), "util", "W = 'w1'\n", "P1", 0)
    local src = "import helper\nimport shared.util\nprint(helper.V, shared.util.W)\nwait(1000)\n"
    local p = h.build({ player_index = 1 })
    eq(api.set_source(p.entity.unit_number, src, 1), nil)
    p.lib_name, p.lib_private, p.lib_owner = "mine", true, 1
    local q = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(1000)\n" } })
    api.stop(q.entity.unit_number)
    q.lib_name = "shared-one"
    local empty = h.build({ player_index = 1 })
    local tags = blueprint_of(h, { [1] = p.entity, [2] = q.entity, [3] = empty.entity })
    eq(tags[1][TAG], src)
    eq(tags[1].macroprocessor_stopped, nil, "a running program is blueprinted running")
    eq(tags[1].macroprocessor_library, nil, "a link to a player's own program is never carried")
    eq(tags[1].macroprocessor_imports.helper, "V = 'v1'\n")
    eq(tags[1].macroprocessor_imports["shared.util"], "W = 'w1'\n")
    eq(tags[2].macroprocessor_stopped, true)
    eq(tags[2].macroprocessor_library, "shared-one")
    eq(tags[3], nil, "an empty processor gets no tags")
    -- built from the blueprint by someone else, after the library moved on: the carried texts
    lib.save(lib.private(1), "helper", "V = 'v2'\n", "P1", 0)
    lib.save(lib.shared(1), "util", "W = 'w2'\n", "P1", 0)
    local b1 = h.build({ player_index = 2, tags = tags[1] })
    eq(b1.vm.status, "running", b1.compile_error)
    eq(h.imported(b1, "helper"), "V = 'v1'\n")
    eq(h.imported(b1, "shared.util"), "W = 'w1'\n")
    eq(b1.lib_name, nil)
    eq(b1.import_owner, 2) -- a build is owned by its builder
    local b2 = h.build({ player_index = 2, tags = tags[2] })
    eq(b2.vm.status, "halted")
    eq(b2.vm.stopped, true, "a stopped program is built stopped")
    eq(b2.lib_name, "shared-one")
    -- a robot build (no player) is owned by whoever placed the ghost
    local b3 = h.build({ tags = tags[2], last_user = h.player(2) })
    eq(b3.import_owner, 2)
    -- tags that aren't what this mod writes are ignored, not an error
    local b4 = h.build({ player_index = 1, tags = { macroprocessor_source = 42, macroprocessor_imports = "x" } })
    eq(b4.vm, nil)
    eq(b4.source, "")
  end)
end)

test("blueprint: imports carried in the tags stay when the program doesn't compile", function()
  with_control(function(h)
    local a = h.player(1)
    local src = "import helper\nprint(helper.V)\nx = 1 +\n"
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = src,
      macroprocessor_imports = { helper = "V = 'carried'\n", [7] = "not a name", bad = 5 } } })
    assert(p.compile_error, "the program has an error")
    eq(h.imported(p, "helper"), "V = 'carried'\n")
    eq(p.import_ids[7], nil)
    eq(p.import_ids.bad, nil)
    -- a blueprint of it still carries them, and fixed text runs with the carried copy
    -- (the player has no program called helper)
    local tags = blueprint_of(h, { p.entity })
    eq(tags[1].macroprocessor_imports.helper, "V = 'carried'\n")
    a.text = "import helper\nprint(helper.V)\n"
    h.click(a, "run", p)
    h.on_tick(1)
    assert(says(p, "carried"), "the carried copy")
  end)
end)

test("update: a program with math.nan keeps its state", function()
  with_control(function(h)
    h.player(1)
    local p = h.build({ player_index = 1,
      tags = { macroprocessor_source = "x = math.nan\nn = 0\nwhile True:\n    n += 1\n    wait()\n" } })
    for t = 1, 5 do h.on_tick(t) end
    local vm, n = p.vm, var(p.vm, "n")
    h.configuration_changed()
    assert(p.vm == vm, "same bytecode: the same VM")
    eq(var(p.vm, "n"), n)
  end)
end)

test("ghosts: a destroyed processor's ghost gets its program, once and only while remembered", function()
  with_control(function(h)
    local lib, api = h.lib, h.api()
    h.player(1)
    lib.save(lib.private(1), "helper", "V = 1\n", "P1", 0)
    local p = h.build({ player_index = 1 })
    api.set_source(p.entity.unit_number, "import helper\nwait(1000)\n", 1)
    p.lib_name, p.lib_private, p.lib_owner = "mine", true, 1
    local died = defines.events.on_entity_died
    local post = defines.events.on_post_entity_died
    local function ghost_after(e, tags)
      local ghost = { valid = true, tags = tags }
      h.handlers[post]({ prototype = { name = "macroprocessor" }, ghost = ghost, surface_index = 1, position = e.position })
      return ghost
    end
    h.tick(100)
    h.handlers[died]({ entity = p.entity })
    local g = ghost_after(p.entity)
    eq(g.tags[TAG], "import helper\nwait(1000)\n")
    eq(g.tags.macroprocessor_stopped, nil)
    eq(g.tags.macroprocessor_library, nil, "a private link isn't carried")
    eq(g.tags.macroprocessor_imports.helper, "V = 1\n")
    -- a link to a Shared program is carried
    p.lib_private, p.lib_owner = nil, nil
    h.handlers[died]({ entity = p.entity })
    eq(ghost_after(p.entity).tags.macroprocessor_library, "mine")
    -- a ghost that already has a program (a blueprint's) keeps it
    g = ghost_after(p.entity, { [TAG] = "print('mine')\n" })
    eq(g.tags[TAG], "print('mine')\n")
    -- other entities' ghosts and other positions are left alone
    g = { valid = true }
    h.handlers[post]({ prototype = { name = "arithmetic-combinator" }, ghost = g, surface_index = 1, position = p.entity.position })
    eq(g.tags, nil)
    g = ghost_after({ position = { x = -50, y = -50 } })
    eq(g.tags, nil)
    -- a stopped program's ghost is stopped
    local q = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(1000)\n" } })
    api.stop(q.entity.unit_number)
    h.handlers[died]({ entity = q.entity })
    eq(ghost_after(q.entity).tags.macroprocessor_stopped, true)
    -- after an hour the program is forgotten
    local r = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(1000)\n" } })
    h.handlers[died]({ entity = r.entity })
    h.tick(100 + 60 * 60 * 60 + 1)
    eq(ghost_after(r.entity).tags, nil)
    -- an empty processor leaves nothing to remember
    local e = h.build({ player_index = 1 })
    h.tick(200000)
    h.handlers[died]({ entity = e.entity })
    eq(ghost_after(e.entity).tags, nil)
  end)
end)

test("undo: mining tags the matching undo action, and undo tags the ghost", function()
  with_control(function(h)
    local api = h.api()
    local player = h.player(1)
    local p = h.build({ player_index = 1 })
    api.set_source(p.entity.unit_number, "wait(1000)\n", 1)
    local pos = p.entity.position
    local set = {}
    player.undo_redo_stack = {
      get_undo_item_count = function() return 1 end,
      get_undo_item = function() return {
        { type = "removed-entity", target = { name = "macroprocessor", position = { x = pos.x + 3, y = pos.y } } },
        { type = "removed-entity", target = { name = "macroprocessor", position = { x = pos.x, y = pos.y } } },
        { type = "built-entity", target = { name = "macroprocessor", position = { x = pos.x, y = pos.y } } },
      } end,
      set_undo_tag = function(i, ai, k, v) set[#set + 1] = { i, ai, k, v } end,
    }
    h.handlers[defines.events.on_player_mined_entity]({ entity = p.entity, player_index = 1 })
    eq(#set, 1, "only the removal of this processor is tagged")
    eq(set[1][2], 2)
    eq(set[1][3], TAG)
    eq(set[1][4], "wait(1000)\n")
    -- an undo that recreates the ghost (when the tag above didn't take) gives it the program
    local ghost = { valid = true, position = pos }
    game.get_surface = function() return { index = 1, find_entities_filtered = function() return { ghost } end } end
    h.handlers[defines.events.on_undo_applied]({ actions = { { type = "removed-entity", surface_index = 1,
      target = { name = "macroprocessor", position = pos } } } })
    eq(ghost.tags[TAG], "wait(1000)\n")
    -- mining with an empty undo stack, or by a robot, is fine
    player.undo_redo_stack = { get_undo_item_count = function() return 0 end }
    local q = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(5)\n" } })
    h.handlers[defines.events.on_player_mined_entity]({ entity = q.entity, player_index = 1 })
    h.handlers[defines.events.on_robot_mined_entity]({ entity = q.entity })
  end)
end)

test("clones: a copy runs what the original ran; stray hidden outputs are removed", function()
  with_control(function(h)
    local lib, api = h.lib, h.api()
    h.player(1)
    lib.save(lib.private(1), "helper", "V = 'v1'\n", "P1", 0)
    local p = h.build({ player_index = 1 })
    api.set_source(p.entity.unit_number, "import helper\nwait(1000)\n", 1)
    local q = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(1000)\n" } })
    api.stop(q.entity.unit_number)
    lib.save(lib.private(1), "helper", "V = 'v2'\n", "P1", 0)
    local c = h.build({ source = p.entity })
    eq(c.vm.status, "running", c.compile_error)
    eq(h.imported(c, "helper"), "V = 'v1'\n", "a clone doesn't take the library's newer text")
    eq(c.import_owner, 1)
    local d = h.build({ source = q.entity })
    eq(d.vm.status, "halted")
    eq(d.vm.stopped, true)
    -- clone_area also copies the hidden output combinators: the copy makes its own
    local destroyed = 0
    local out = { valid = true, name = "macroprocessor-output", destroy = function() destroyed = destroyed + 1 end }
    h.handlers[defines.events.on_entity_cloned]({ destination = out, source = { valid = true } })
    eq(destroyed, 1)
    h.handlers[defines.events.on_entity_cloned]({ destination = out })
    eq(destroyed, 1, "only a cloned one is removed")
    -- other entities are ignored
    h.handlers[defines.events.on_built_entity]({ entity = { valid = true, name = "iron-chest" } })
    h.handlers[defines.events.on_built_entity]({ entity = { valid = false } })
  end)
end)

test("removal: a destroyed processor is forgotten, its outputs go and its editor closes", function()
  with_control(function(h)
    local player = h.player(1)
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    local unit = p.entity.unit_number
    local reg
    for r, u in pairs(storage.by_registration) do if u == unit then reg = r end end
    assert(reg, "the processor is registered for on_object_destroyed")
    local gone = {}
    p.out_red = { valid = true, destroy = function() gone.red = true end }
    p.out_green = { valid = true, destroy = function() gone.green = true end }
    storage.open_guis[1] = unit
    local closed
    package.loaded["script.gui"].close = function(pl)
      closed = pl.index
      storage.open_guis[pl.index] = nil
    end
    h.handlers[defines.events.on_object_destroyed]({ registration_number = reg })
    eq(storage.processors[unit], nil)
    eq(storage.by_registration[reg], nil)
    assert(gone.red and gone.green, "hidden outputs destroyed")
    eq(closed, player.index)
    -- unknown and repeated registrations are ignored
    h.handlers[defines.events.on_object_destroyed]({ registration_number = reg })
    h.handlers[defines.events.on_object_destroyed]({ registration_number = 123456 })
    h.on_tick(1) -- and the tick doesn't trip over it
  end)
end)

test("circuit control: signals act on their rising edge, the strongest wins, the first ticks only look", function()
  with_control(function(h)
    h.player(1)
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    local e = p.entity
    e.wired = true
    e.red["macroprocessor-stop"] = 1 -- already on the wire when built
    local t = 0
    local function tick() t = t + 1 h.on_tick(t) end
    local function n() return var(p.vm, "n") end
    tick()
    eq(p.vm.status ~= "halted", true, "a signal already there when built isn't an edge")
    tick()
    eq(p.vm.stopped, nil, "holding stop does nothing")
    e.red["macroprocessor-stop"] = nil
    tick()
    e.red["macroprocessor-stop"] = 1
    tick()
    eq(p.vm.stopped, true, "stop on its edge")
    eq(p.vm.status, "halted")
    e.red["macroprocessor-stop"] = nil
    e.green["macroprocessor-run"] = 1 -- either wire
    tick()
    assert(p.vm.status == "running" or p.vm.status == "waiting", p.vm.status)
    assert(says(p, "started by circuit"))
    e.red["macroprocessor-pause"] = 1
    tick()
    eq(p.vm.paused, true)
    local held = n()
    e.red["macroprocessor-pause"] = nil
    tick(); tick()
    eq(p.vm.paused, true, "run still held: no new edge, stays paused")
    eq(n(), held, "a paused program doesn't run")
    e.green["macroprocessor-run"] = nil
    tick()
    e.green["macroprocessor-run"] = 1
    tick()
    assert(not p.vm.paused, "run resumes a paused program")
    assert(n() > held, "and it carries on from where it was")
    assert(says(p, "resumed by circuit"))
    -- several at once: reset beats stop beats pause beats run
    e.green["macroprocessor-run"] = nil
    tick(); tick(); tick()
    local before = n()
    assert(before > 3)
    p.draft = "unsaved text"
    e.red["macroprocessor-reset"], e.red["macroprocessor-stop"], e.red["macroprocessor-pause"] = 1, 1, 1
    e.red["macroprocessor-run"] = 1
    tick()
    assert(p.vm.status == "running" or p.vm.status == "waiting", p.vm.status)
    assert(n() < before, "reset starts over")
    eq(p.draft, "unsaved text", "a reset by circuit keeps the editor's unsaved text")
    for k in pairs(e.red) do e.red[k] = nil end
    tick()
    e.red["macroprocessor-stop"], e.red["macroprocessor-pause"], e.red["macroprocessor-run"] = 1, 1, 1
    tick()
    eq(p.vm.stopped, true, "stop beats pause and run")
    for k in pairs(e.red) do e.red[k] = nil end
    tick()
    e.red["macroprocessor-pause"], e.red["macroprocessor-run"] = 1, 1
    tick()
    eq(p.vm.stopped, true, "pause and run on a stopped program: pause wins, it stays stopped")
    -- a processor without a wire doesn't read the control signals
    e.wired = false
    tick()
    eq(p.ctl, nil)
    -- a program that failed to compile is compiled again by a reset signal (carried texts only)
    local q = h.build({ player_index = 1 })
    q.source, q.compile_error = "wait(1000)\n", "old error"
    q.draft = "unsaved too"
    q.entity.wired = true
    tick(); tick()
    q.entity.red["macroprocessor-reset"] = 1
    tick()
    eq(q.compile_error, nil)
    eq(q.draft, "unsaved too", "the compile keeps the editor's unsaved text")
    assert(q.vm and (q.vm.status == "running" or q.vm.status == "waiting"))
  end)
end)

test("circuit control: a signal from a combinator built in the same tick isn't an edge", function()
  with_control(function(h)
    h.player(1)
    local p, e = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    e.wired = true
    h.on_tick(1)
    e.red["macroprocessor-reset"] = 1 -- it shows one tick late
    h.on_tick(2)
    h.on_tick(3)
    assert(not says(p, "by circuit"), "it was reset")
    e.red["macroprocessor-reset"] = nil
    h.on_tick(4)
    e.red["macroprocessor-reset"] = 1
    h.on_tick(5)
    assert(says(p, "reset by circuit"), "turned off and on again it counts")
    -- and when the wire itself shows one tick late
    local q, qe = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    h.on_tick(6)
    qe.wired = true
    qe.red["macroprocessor-stop"] = 1
    h.on_tick(7)
    h.on_tick(8)
    eq(q.vm.stopped, nil)
  end)
end)

test("blueprint: pasted over a processor, it replaces another program", function()
  with_control(function(h)
    local a, b = h.player(1), h.player(2)
    h.lib.save(h.lib.private(1), "mine", "def f():\n    return 'secret'\n", "P1", 0)
    local function paste(e, tags, player_index)
      h.handlers[defines.events.on_blueprint_settings_pasted]({ entity = e, tags = tags, player_index = player_index })
    end
    local p, e = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP, macroprocessor_library = "loop" } })
    h.on_tick(1)
    h.on_tick(2)
    local vm = p.vm
    -- the same program carries on, whatever else the blueprint says
    paste(e, { macroprocessor_source = LOOP, macroprocessor_stopped = true }, 1)
    eq(p.vm, vm)
    -- one that was empty in the blueprint changes nothing
    paste(e, nil, 1)
    eq(p.vm, vm)
    -- another program: it runs, open editors show it, and typed text is mentioned
    storage.open_guis[1] = e.unit_number
    a.text = "typed = 1\n"
    p.breakpoints = { [1] = true }
    paste(e, { macroprocessor_source = "output.A = 7\n" }, 2)
    eq(p.source, "output.A = 7\n")
    eq(p.vm.status, "running")
    eq(a.text, "output.A = 7\n")
    eq(p.breakpoints, nil)
    eq(p.lib_name, nil)
    eq(p.import_owner, 2)
    assert(says(p, "a program was pasted here"))
    -- a stopped one is pasted stopped, with the imports it carries
    paste(e, { macroprocessor_source = "import util\n", macroprocessor_stopped = true,
      macroprocessor_imports = { util = "x = 1\n" } }, 2)
    eq(p.compile_error, nil)
    eq(p.vm.stopped, true)
    eq(h.imported(p, "util"), "x = 1\n")
    -- it can't take the first owner's own programs
    paste(e, { macroprocessor_source = "import mine\n" }, 2)
    assert(p.compile_error)
    paste(e, { macroprocessor_source = "import mine\nx = 1\n" })
    assert(p.compile_error)
    eq(p.import_owner, nil)
  end)
end)

test("upgrade: the new processor takes over the program, and it carries on", function()
  with_control(function(h)
    h.player(1)
    local b = h.player(2)
    local function replace(e, ticks)
      h.handlers[defines.events.on_robot_mined_entity]({ entity = e })
      e.valid = false
      game.tick = game.tick + (ticks or 0)
      return h.build({ position = e.position })
    end
    local p, e = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    for t = 1, 5 do h.on_tick(t) end
    local n = var(p.vm, "n")
    assert(n > 1)
    p.lib_name = "loop"
    p.breakpoints = { [3] = true }
    storage.open_guis[2] = e.unit_number
    b.text = "typed = 1\n"
    local q, qe = replace(e)
    eq(q.source, LOOP)
    eq(q.lib_name, "loop")
    eq(q.breakpoints[3], true)
    eq(q.draft, "typed = 1\n", "text in an open editor is kept")
    eq(q.vm.dirty, true, "the outputs are written again")
    q.breakpoints = nil
    h.on_tick(6)
    assert(var(q.vm, "n") > n, "it carries on")
    eq(p.vm, nil)
    -- a program that doesn't compile is kept too
    q.vm, q.compile_error, q.source = nil, "1:1: bad", "x = \n"
    local r, re = replace(qe)
    eq(r.source, "x = \n")
    eq(r.compile_error, "1:1: bad")
    -- one built there later is a new one
    local s = replace(re, 1)
    eq(s.source, "")
  end)
end)

test("outputs: a write that changes nothing skips the engine but costs the same steps", function()
  with_control(function(h)
    h.player(1)
    local writes
    local function build(src)
      local p = h.build({ player_index = 1, tags = { macroprocessor_source = src } })
      for _, wire in ipairs({ "red", "green" }) do
        local section = setmetatable({}, { __newindex = function(_, k, filters)
          if k == "filters" then
            if h.fail then error("no such signal") end
            writes[#writes + 1] = wire .. #filters
          end
        end })
        p["out_" .. wire] = { valid = true, get_or_create_control_behavior = function()
          return { get_section = function() return section end }
        end }
      end
      p.written = nil -- (these stand-ins are new)
      return p
    end
    local function ticks(from, to)
      writes = {}
      for t = from, to do h.on_tick(t) end
      return table.concat(writes, " ")
    end
    -- the same values every tick, also after a clear: written once
    local p = build("while True:\n    clear(output)\n    output.A = 3\n    wait()\n")
    eq(ticks(1, 5), "red1 green1")
    -- a mod update can drop signals from the outputs: written again
    h.configuration_changed()
    eq(ticks(6, 9), "red1 green1")
    h.click(h.player(1), "stop", p)
    -- only the wire that changed is written, down to an empty one
    p = build("for i in range(1, 4):\n    output.red.A = i\n    wait()\noutput.red.A = 0\nwait(100)\n")
    eq(ticks(10, 16), "red1 green0 red1 red1 red0")
    h.click(h.player(1), "stop", p)
    -- 40 signals on two wires: 5 steps a tick, whether or not they changed
    local set = "for i in range(40):\n    d['s' + str(i)] = %s\n"
    local debts = {}
    for i, value in ipairs({ "7", "n" }) do
      local q = build("d = {}\nn = 0\nwhile True:\n    n += 1\n    " .. set:format(value):gsub("\n    ", "\n        ")
        .. "    output = d\n    wait()\n")
      writes = {}
      for t = i * 100, i * 100 + 5 do h.on_tick(t) end
      debts[i] = q.vm.debt
      eq(#writes, i == 1 and 2 or 12)
      h.click(h.player(1), "stop", q)
    end
    eq(debts[1], 5)
    eq(debts[2], 5)
    -- a write that fails isn't remembered as done
    p = build("output.A = 1\nwait(100)\n")
    h.fail = true
    h.on_tick(300)
    eq(p.vm.status, "error")
    assert(p.vm.error:find("could not set outputs", 1, true), p.vm.error)
    h.fail = nil
    h.api().set_source(p.entity.unit_number, "output.A = 1\nwait(100)\n", 1)
    eq(ticks(301, 302), "red1 green1")
  end)
end)

test("tick: a sleeping program doesn't read its power or heat; an open editor does", function()
  with_control(function(h)
    h.player(1)
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(20)\nx = 1\nwait(100)\n" } })
    local e, reads, real = p.entity, 0, { status = "working", is_freezable = true, frozen = false }
    for k in pairs(real) do rawset(e, k, nil) end
    local old = getmetatable(e).__index
    setmetatable(e, { __index = function(_, k)
      if real[k] ~= nil then reads = reads + 1 return real[k] end
      return old[k]
    end })
    h.on_tick(1)
    reads = 0
    for t = 2, 20 do h.on_tick(t) end
    eq(reads, 0)
    -- without power when the wait is over: it goes on when the power is back
    real.status = defines.entity_status.no_power
    for t = 21, 25 do h.on_tick(t) end
    eq(p.no_power, true)
    eq(var(p.vm, "x"), nil)
    real.status = "working"
    h.on_tick(26)
    eq(var(p.vm, "x"), 1)
    -- asleep again, and frozen: the editor shows it
    real.frozen = true
    h.on_tick(29)
    eq(p.frozen, false)
    storage.open_guis[1] = e.unit_number
    h.on_tick(30)
    eq(p.frozen, true)
    real.frozen = false
    h.on_tick(40)
    eq(p.frozen, false)
  end)
end)

test("tick: a Lua error in one processor is its error; the game and the others carry on", function()
  with_control(function(h)
    h.player(1)
    local src = "n = 0\nwhile True:\n    n += input.A\n    wait()\n"
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = src } })
    local q = h.build({ player_index = 1, tags = { macroprocessor_source = src } })
    q.entity.red["signal-A"] = 1
    p.entity.get_signal = function() error("engine exploded") end
    -- (and outside the VM's own protection: the engine failing as on_tick looks at the entity)
    local x = h.build({ player_index = 1, tags = { macroprocessor_source = src } })
    rawset(x.entity, "status", nil)
    setmetatable(x.entity, { __index = function(_, k) if k == "status" then error("status exploded") end end })
    for t = 1, 12 do h.on_tick(t) end
    eq(p.vm.status, "error")
    assert(p.vm.error:find("engine exploded", 1, true), p.vm.error)
    assert(says(p, "error:"))
    eq(x.vm.status, "error")
    assert(x.vm.error:find("^internal: .*status exploded"), x.vm.error)
    assert(var(q.vm, "n") >= 10, "the other processor kept running")
    -- an editor that fails to refresh is logged, not raised
    local logged
    _G.log = function(m) logged = m end
    storage.open_guis[1] = q.entity.unit_number
    package.loaded["script.gui"].refresh = function() error("gui exploded") end
    h.on_tick(20)
    assert(logged and logged:find("gui exploded", 1, true), tostring(logged))
    storage.open_guis[1] = nil
    -- an unpowered processor doesn't run, and runs again when power returns
    local before = var(q.vm, "n")
    q.entity.status = defines.entity_status.no_power
    h.on_tick(21); h.on_tick(22)
    eq(var(q.vm, "n"), before)
    eq(q.no_power, true)
    q.entity.status = "working"
    h.on_tick(23)
    assert(var(q.vm, "n") > before)
    -- the budget setting caps each processor's steps per tick
    settings.global["macroprocessor-instructions-per-tick"].value = 5
    local r = h.build({ player_index = 1, tags = { macroprocessor_source = "k = 0\nwhile True:\n    k += 1\n" } })
    h.on_tick(30)
    local k1 = var(r.vm, "k")
    h.on_tick(31)
    local per_tick = var(r.vm, "k") - k1
    assert(per_tick >= 1 and per_tick <= 5, "steps per tick: " .. per_tick)
  end)
end)

test("heat: a processor needs the arithmetic combinator's heat with Space Age, whatever loads first", function()
  -- the data stage with stand-ins; returns the main and the hidden output prototypes
  local function data_stage(flags, set_heat, when)
    local saved = {}
    for _, k in ipairs({ "data", "feature_flags" }) do saved[k] = _G[k] end
    local saved_copy, saved_util = table.deepcopy, package.loaded.util
    local ok, main, output = pcall(function()
      table.deepcopy = deepcopy
      package.loaded.util = { draw_as_glow = function(s) return s end, empty_sprite = function() return {} end,
        by_pixel = function(x, y) return { x / 32, y / 32 } end }
      _G.feature_flags = flags
      local raw = { ["arithmetic-combinator"] = { ["arithmetic-combinator"] = { type = "arithmetic-combinator", sprites = {} } },
        ["constant-combinator"] = { ["constant-combinator"] = { type = "constant-combinator" } } }
      _G.data = { raw = raw, extend = function(_, list)
        for _, p in ipairs(list) do raw[p.type][p.name] = p end
      end }
      local function space_age()
        if not set_heat then return end
        for _, t in ipairs({ "arithmetic-combinator", "constant-combinator" }) do
          raw[t][t].heating_energy = "50kW"
          raw[t][t].frozen_patch = { sheet = {} }
        end
      end
      if when == "before" then space_age() end
      assert(loadfile("prototypes/entity.lua"))()
      if when == "after" then space_age() end
      assert(loadfile("data-updates.lua"))()
      return raw["arithmetic-combinator"]["macroprocessor"], raw["constant-combinator"]["macroprocessor-output"]
    end)
    for _, k in ipairs({ "data", "feature_flags" }) do _G[k] = saved[k] end
    table.deepcopy, package.loaded.util = saved_copy, saved_util
    assert(ok, main)
    return main, output
  end
  for _, when in ipairs({ "after", "before" }) do -- Space Age's data.lua runs after or before ours
    local main, output = data_stage({ freezing = true }, true, when)
    eq(main.heating_energy, "50kW", when)
    eq(main.frozen_patch, nil, when)
    eq(output.heating_energy, nil, when)
    eq(output.frozen_patch, nil, when)
  end
  -- without Space Age nothing is set, also where the flags don't exist
  for _, flags in ipairs({ { freezing = false }, false }) do
    local main, output = data_stage(flags or nil, false, "after")
    eq(main.heating_energy, nil)
    eq(output.heating_energy, nil)
  end
end)

test("frozen: a processor stops while frozen and goes on from where it was", function()
  with_control(function(h)
    h.player(1)
    local function build(src)
      local p = h.build({ player_index = 1, tags = { macroprocessor_source = src } })
      p.entity.is_freezable = true
      return p, p.entity
    end
    -- mid-program: nothing runs, the variables and outputs stay, and it goes on
    local p, e = build("n = 0\nwhile True:\n    n += 1\n    output.A = n\n    wait()\n")
    for t = 1, 5 do h.on_tick(t) end
    local n, vm = var(p.vm, "n"), p.vm
    e.frozen = true
    for t = 6, 20 do h.on_tick(t) end
    eq(p.frozen, true)
    eq(p.no_power, false)
    eq(var(p.vm, "n"), n)
    eq(p.vm.outputs.red["virtual:signal-A@normal"], n)
    e.frozen = false
    h.on_tick(21)
    eq(p.frozen, false)
    assert(p.vm == vm, "not restarted")
    eq(var(p.vm, "n"), n + 1)
    -- in a wait with a timeout: the time counts, as without power
    for _, how in ipairs({ "frozen", "no power" }) do
      local t0 = how == "frozen" and 100 or 200
      local q, qe = build("x = wait_gt('A', 0, timeout=10)\ny = tick()\n")
      h.on_tick(t0)
      if how == "frozen" then qe.frozen = true else qe.status = defines.entity_status.no_power end
      qe.red["signal-A"] = 1 -- comes and goes while it doesn't look
      for t = t0 + 1, t0 + 29 do h.on_tick(t) end
      eq(q.vm.status, "waiting", how)
      qe.red["signal-A"] = nil
      qe.frozen, qe.status = false, "working"
      h.on_tick(t0 + 30)
      eq(q.vm.status, "halted", how)
      eq(gshow(q.vm, "x") .. " " .. gshow(q.vm, "y"), "None " .. t0 + 30, how)
    end
    -- frozen, then also without power, then power but still frozen: it runs only when both are over
    p, e = build("n = 0\nwhile True:\n    n += 1\n    wait()\n")
    h.on_tick(300)
    n = var(p.vm, "n")
    e.frozen = true
    h.on_tick(301)
    e.status = defines.entity_status.no_power
    h.on_tick(302)
    eq(tostring(p.frozen) .. tostring(p.no_power), "truetrue")
    e.status = defines.entity_status.frozen
    h.on_tick(303)
    eq(tostring(p.frozen) .. tostring(p.no_power), "truefalse")
    e.frozen, e.status = false, defines.entity_status.no_power
    h.on_tick(304)
    eq(tostring(p.frozen) .. tostring(p.no_power), "falsetrue")
    eq(var(p.vm, "n"), n)
    e.status = "working"
    h.on_tick(305)
    eq(var(p.vm, "n"), n + 1)
    -- handlers don't fire while frozen; on_power fires when it thaws, as after a blackout
    p, e = build("log = []\non_gt('A', 0, lambda: log.append(('A', tick())))\non_power(lambda: log.append(('power', tick())))\n")
    h.on_tick(400); h.on_tick(401)
    e.frozen = true
    e.red["signal-A"] = 1
    for t = 402, 410 do h.on_tick(t) end
    eq(gshow(p.vm, "log"), "[]")
    e.frozen = false
    h.on_tick(411)
    eq(gshow(p.vm, "log"), "[('A', 411), ('power', 411)]")
    -- the circuit controls still work, as without power
    e.frozen, e.wired = true, true
    h.on_tick(412)
    e.red["macroprocessor-stop"] = 1
    h.on_tick(413)
    eq(p.vm.stopped, true)
    -- a processor that can't freeze is never asked whether it is frozen
    p, e = build("n = 0\nwhile True:\n    n += 1\n    wait()\n")
    e.is_freezable, e.frozen = false, true
    h.on_tick(500)
    eq(p.frozen, false)
    eq(var(p.vm, "n"), 1)
  end)
end)

test("update: unchanged bytecode keeps a program's state; changed bytecode restarts it as it was", function()
  with_control(function(h)
    local lib, api = h.lib, h.api()
    h.player(1)
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    for t = 1, 5 do h.on_tick(t) end
    local n = var(p.vm, "n")
    local vm = p.vm
    h.configuration_changed()
    assert(p.vm == vm, "same bytecode: the same VM")
    eq(var(p.vm, "n"), n)
    h.on_tick(6)
    eq(var(p.vm, "n"), n + 1, "and it carries on")
    -- different bytecode (as after a compiler change): a fresh VM, still running, console kept
    vm_mod.log(p.vm, "a line from before")
    p.vm.id = "of other code"
    h.configuration_changed()
    assert(p.vm ~= vm)
    assert(p.vm.status == "running", p.vm.status)
    assert(says(p, "a line from before") and says(p, "program reloaded after mod update"))
    h.on_tick(7)
    eq(var(p.vm, "n"), 1)
    -- a stopped program stays stopped, and so does a finished one
    local q = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    api.stop(q.entity.unit_number)
    q.vm.id = "of other code"
    local f = h.build({ player_index = 1, tags = { macroprocessor_source = "x = 1\n" } })
    h.on_tick(8)
    eq(f.vm.status, "halted")
    f.vm.id = "of other code"
    h.configuration_changed()
    eq(q.vm.status, "halted")
    eq(q.vm.stopped, true)
    eq(f.vm.status, "halted")
    eq(f.vm.stopped, true)
    -- a program that no longer compiles keeps its console and shows the error
    local b = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    vm_mod.log(b.vm, "kept")
    b.source = "x = (\n"
    h.configuration_changed()
    eq(b.vm, nil)
    assert(b.compile_error:find("unclosed", 1, true), b.compile_error)
    eq(b.console[#b.console], "kept")
    -- one that failed before and compiles now is loaded stopped
    b.source = "x = 2\n"
    h.configuration_changed()
    eq(b.compile_error, nil)
    eq(b.vm.status, "halted")
    eq(b.vm.stopped, true)
    -- one that never ran is left alone
    local e = h.build({ player_index = 1 })
    e.source = "x = 1\n"
    h.configuration_changed()
    eq(e.vm, nil)
    eq(e.compile_error, nil)
  end)
end)

test("update: a recompile uses the carried imports, never anyone's newer My programs", function()
  with_control(function(h)
    local lib, api = h.lib, h.api()
    h.player(1)
    lib.save(lib.private(1), "helper", "V = 'v1'\n", "P1", 0)
    lib.save(lib.shared(1), "util", "W = 'w1'\n", "P1", 0)
    local p = h.build({ player_index = 1 })
    api.set_source(p.entity.unit_number, "import helper\nimport shared.util\nwait(1000)\n", 1)
    lib.save(lib.private(1), "helper", "V = 'v2'\n", "P1", 0)
    lib.save(lib.shared(1), "util", "W = 'w2'\n", "P1", 0)
    p.vm.id = "of other code" -- force a real recompile
    h.configuration_changed()
    eq(p.compile_error, nil)
    eq(h.imported(p, "helper"), "V = 'v1'\n")
    eq(h.imported(p, "shared.util"), "W = 'w1'\n")
    -- an import it doesn't carry: the Shared library may fill it, the owner's own programs may not
    lib.save(lib.private(1), "extra", "Z = 1\n", "P1", 0)
    lib.save(lib.shared(1), "more", "Y = 1\n", "P1", 0)
    p.source = "import helper\nimport shared.more\nwait(1000)\n"
    h.configuration_changed()
    eq(p.compile_error, nil)
    eq(h.imported(p, "shared.more"), "Y = 1\n")
    p.source = "import extra\nwait(1000)\n"
    h.configuration_changed()
    eq(p.vm, nil)
    assert(p.compile_error and p.compile_error:find("extra", 1, true), tostring(p.compile_error))
    eq(h.imported(p, "extra"), nil)
  end)
end)

test("update: migrations from old saves run once", function()
  with_control(function(h)
    local api = h.api()
    local player = h.player(1)
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    -- consoles from before stamps had a marker
    vm_mod.log(p.vm, "[5] started")
    storage.stamps_marked = nil
    -- an editor left open in the save: closed, with its unsaved text kept as a draft
    storage.open_guis[1] = p.entity.unit_number
    player.text = "edited, not run"
    local closed = 0
    package.loaded["script.gui"].close = function(pl) closed = closed + 1 storage.open_guis[pl.index] = nil end
    -- a save from before storage.import_texts
    storage.import_texts = nil
    h.configuration_changed()
    eq(p.vm.log[#p.vm.log], "\2[5] started")
    eq(p.draft, "edited, not run")
    eq(closed, 1)
    assert(type(storage.import_texts) == "table")
    -- once: a line printed later that looks like a stamp stays printed text
    vm_mod.log(p.vm, "[6] printed")
    h.configuration_changed()
    eq(p.vm.log[#p.vm.log], "[6] printed")
    eq(storage.stamps_marked, true)
  end)
end)

test("players: a removed player's own links, per-player state and ownership go", function()
  with_control(function(h)
    local lib = h.lib
    h.player(1); h.player(2)
    lib.save(lib.private(1), "mine", "x = 1\n", "P1", 0)
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(1000)\n" } })
    local q = h.build({ player_index = 2, tags = { macroprocessor_source = "wait(1000)\n" } })
    p.lib_name, p.lib_private, p.lib_owner = "mine", true, 1
    q.lib_name, q.lib_private, q.lib_owner = "theirs", true, 2
    local s = h.build({ player_index = 2, tags = { macroprocessor_source = "wait(1000)\n" } })
    s.lib_name = "shared-one"
    for _, k in ipairs({ "editor_prev", "console_follow", "pending_scroll", "pending_editor_scroll" }) do
      storage[k] = { [1] = true, [2] = true }
    end
    storage.open_guis[1] = p.entity.unit_number
    h.remove_player(1)
    eq(p.lib_name, nil)
    eq(p.lib_private, nil)
    eq(p.import_owner, nil)
    assert(p.vm.status == "running" or p.vm.status == "waiting", "the program keeps running")
    eq(q.lib_name, "theirs")
    eq(q.import_owner, 2)
    eq(s.lib_name, "shared-one")
    eq(storage.open_guis[1], nil)
    for _, k in ipairs({ "editor_prev", "console_follow", "pending_scroll", "pending_editor_scroll" }) do
      eq(storage[k][1], nil, k)
      eq(storage[k][2], true, k)
    end
    eq(lib.get(lib.private(1), "mine"), nil, "their own programs go with them")
  end)
end)

test("forces merging: shared links follow programs renamed by the merge", function()
  with_control(function(h)
    local lib = h.lib
    h.player(1); h.player(2, 2)
    lib.save(lib.shared(1), "same", "x = 1\n", "P1", 0)
    lib.save(lib.shared(2), "same", "x = 1\n", "P2", 0)
    lib.save(lib.shared(1), "clash", "a = 1\n", "P1", 0)
    lib.save(lib.shared(2), "clash", "b = 2\n", "P2", 0)
    local p = h.build({ player_index = 2, tags = { macroprocessor_source = "wait(9)\n" } }, 2)
    local q = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(9)\n" } }, 1)
    local r = h.build({ player_index = 2, tags = { macroprocessor_source = "wait(9)\n" } }, 2)
    p.lib_name, q.lib_name, r.lib_name = "clash", "clash", "same"
    h.handlers[defines.events.on_forces_merging]({ source = h.forces[2], destination = h.forces[1] })
    eq(p.lib_name, "clash (2)")
    eq(q.lib_name, "clash", "the destination force's own link is untouched")
    eq(r.lib_name, "same", "identical programs merge into one")
    eq(lib.get(lib.shared(1), "clash (2)").source, "b = 2\n")
    eq(lib.get(lib.shared(1), "clash").source, "a = 1\n")
  end)
end)

test("paste: settings from a vanilla arithmetic combinator are cleared, the program kept", function()
  with_control(function(h)
    h.player(1)
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    local cb = { parameters = { operation = "+", first_signal = { name = "signal-A" } } }
    p.entity.get_control_behavior = function() return cb end
    local vm = p.vm
    h.paste(1, { valid = true, name = "arithmetic-combinator" }, p.entity)
    eq(next(cb.parameters), nil)
    assert(p.vm == vm and p.source == LOOP)
    -- pasting onto something that isn't a processor does nothing
    h.paste(1, p.entity, { valid = true, name = "arithmetic-combinator" })
    h.paste(1, p.entity, { valid = false, name = "macroprocessor" })
    -- a paste of a running program runs; of a stopped one, stops
    local q = h.build({ player_index = 1 })
    h.paste(1, p.entity, q.entity)
    eq(q.source, LOOP)
    eq(q.vm.status, "running")
    h.api().stop(p.entity.unit_number)
    h.paste(1, p.entity, q.entity)
    eq(q.vm.stopped, true)
  end)
end)

test("copies: a finished program runs in every kind of copy; stopped, paused and failed ones don't", function()
  with_control(function(h)
    local api = h.api()
    local player = h.player(1)
    local function finished(src)
      local p = h.build({ player_index = 1, tags = { macroprocessor_source = src } })
      for t = 1, 3 do h.on_tick(t) end
      eq(p.vm.status, "halted", p.vm.error)
      eq(p.vm.stopped, nil)
      return p
    end
    -- status and stopped of: blueprint, clone, paste, death ghost, undo tag, undo ghost
    local function copies(p)
      local out = {}
      local tags = blueprint_of(h, { [1] = p.entity })[1]
      out.blueprint = tags.macroprocessor_stopped
      local b = h.build({ player_index = 1, tags = tags })
      eq(b.vm and b.vm.stopped, out.blueprint)
      out.clone = h.build({ source = p.entity }).vm.stopped
      local q = h.build({ player_index = 1 })
      h.paste(1, p.entity, q.entity)
      out.paste = q.vm.stopped
      h.handlers[defines.events.on_entity_died]({ entity = p.entity })
      local ghost = { valid = true, position = p.entity.position }
      h.handlers[defines.events.on_post_entity_died]({ prototype = { name = "macroprocessor" }, ghost = ghost,
        surface_index = 1, position = p.entity.position })
      out.ghost = ghost.tags.macroprocessor_stopped
      local undo
      player.undo_redo_stack = { get_undo_item_count = function() return 1 end,
        get_undo_item = function() return { { type = "removed-entity",
          target = { name = "macroprocessor", position = p.entity.position } } } end,
        set_undo_tag = function(_, _, k, v) if k == "macroprocessor_stopped" then undo = v end end }
      h.handlers[defines.events.on_player_mined_entity]({ entity = p.entity, player_index = 1 })
      out.undo = undo
      local s = {}
      for _, k in ipairs({ "blueprint", "clone", "paste", "ghost", "undo" }) do s[#s + 1] = tostring(out[k]) end
      return table.concat(s, " ")
    end
    local RUNS, STAYS = "nil nil nil nil nil", "true true true true true"
    eq(copies(finished("output.A = 5\n")), RUNS, "ran off the end:")
    eq(copies(finished("output.A = 5\nhalt()\n")), RUNS, "halt():")
    -- the copy really runs
    local p = finished("output.A = 5\n")
    local c = h.build({ source = p.entity })
    eq(c.vm.status, "running")
    h.on_tick(10)
    eq(c.vm.status, "halted")
    eq(c.vm.outputs.red["virtual:signal-A@normal"], 5)
    -- stopped by the player, also after it had finished
    p = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(1000)\n" } })
    api.stop(p.entity.unit_number)
    eq(copies(p), STAYS, "stopped:")
    p = finished("x = 1\n")
    api.stop(p.entity.unit_number)
    eq(copies(p), STAYS, "finished, then stopped:")
    -- paused, and failed
    p = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(1000)\n" } })
    player.text = "wait(1000)\n"
    h.click(player, "pause", p)
    eq(p.vm.paused ~= nil and p.vm.paused ~= false, true)
    storage.open_guis = {}
    eq(copies(p), STAYS, "paused:")
    p = h.build({ player_index = 1, tags = { macroprocessor_source = "x = 1 / 0\n" } })
    h.on_tick(20)
    eq(p.vm.status, "error")
    eq(copies(p), STAYS, "failed:")
    -- an old blueprint with the stopped tag stays stopped
    eq(h.build({ player_index = 1, tags = { macroprocessor_source = "x = 1\n", macroprocessor_stopped = true } }).vm.stopped, true)
    -- restarted by a circuit signal, then finished: finished, not stopped
    p = finished("x = 1\n")
    p.entity.wired = true
    h.on_tick(21)
    p.entity.red["macroprocessor-reset"] = 1
    h.on_tick(22)
    h.on_tick(23)
    eq(p.vm.status, "halted")
    eq(p.vm.stopped, nil)
  end)
end)

test("ghosts: an empty processor's ghost doesn't get the program of an older one that stood there", function()
  with_control(function(h)
    h.player(1)
    local died, post = defines.events.on_entity_died, defines.events.on_post_entity_died
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(1000)\n" } })
    h.handlers[died]({ entity = p.entity })
    local e = h.build({ player_index = 1 })
    e.entity.position = p.entity.position
    h.handlers[died]({ entity = e.entity })
    local ghost = { valid = true }
    h.handlers[post]({ prototype = { name = "macroprocessor" }, ghost = ghost, surface_index = 1, position = p.entity.position })
    eq(ghost.tags, nil)
  end)
end)

test("undo: other actions, surfaces that are gone and ghosts with a program are left alone", function()
  with_control(function(h)
    h.player(1)
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = "wait(1000)\n" } })
    h.handlers[defines.events.on_robot_mined_entity]({ entity = p.entity })
    local pos = p.entity.position
    local ghost, searched = nil, 0
    game.get_surface = function(i)
      if i ~= 1 then return nil end
      return { index = 1, find_entities_filtered = function(f)
        searched = searched + 1
        eq(f.ghost_name, "macroprocessor")
        return { ghost }
      end }
    end
    local function undo(action, tags)
      ghost = { valid = true, position = pos, tags = tags }
      h.handlers[defines.events.on_undo_applied]({ actions = { action } })
      return ghost.tags and ghost.tags[TAG]
    end
    local target = { name = "macroprocessor", position = pos }
    eq(undo({ type = "built-entity", surface_index = 1, target = target }), nil)
    eq(undo({ type = "removed-entity", surface_index = 1, target = { name = "iron-chest", position = pos } }), nil)
    eq(undo({ type = "removed-entity", surface_index = 1, target = { name = "macroprocessor" } }), nil)
    eq(undo({ type = "removed-entity", surface_index = 1 }), nil)
    eq(undo({ type = "removed-entity", surface_index = 7, target = target }), nil)
    eq(searched, 0)
    eq(undo({ type = "removed-entity", surface_index = 1, target = target }, { [TAG] = "x = 1\n" }), "x = 1\n")
    eq(undo({ type = "removed-entity", surface_index = 1, target = target }), "wait(1000)\n")
    eq(searched, 2)
    h.handlers[defines.events.on_undo_applied]({}) -- no actions
  end)
end)

test("paste: old breakpoints go with the old text, and open editors show the new program", function()
  with_control(function(h)
    local a, b = h.player(1), h.player(2)
    h.lib.save(h.lib.shared(1), "loop", LOOP, "P1", 0)
    local src = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    src.lib_name = "loop"
    local function target() return h.build({ player_index = 1, tags = { macroprocessor_source = "x = 1\nwait(9)\n" } }) end
    -- no editor open
    local p = target()
    p.breakpoints = { [2] = true }
    h.paste(1, src.entity, p.entity)
    eq(p.breakpoints, nil)
    -- the same text: they stay
    p.breakpoints = { [2] = true }
    h.paste(1, src.entity, p.entity)
    eq(p.breakpoints[2], true)
    -- open in two editors, one of them with text that was never run; a third player has another one open
    p = target()
    local other = target()
    local c = h.player(3)
    a.text, b.text, c.text = p.source, "unsaved = 1\n", other.source
    storage.open_guis = { [1] = p.entity.unit_number, [2] = p.entity.unit_number, [3] = other.entity.unit_number }
    h.paste(1, src.entity, p.entity)
    eq(a.text, LOOP)
    eq(b.text, LOOP)
    eq(a.cur, "loop")
    eq(a.cur_shared, true)
    eq(c.text, other.source, "another processor's editor is left alone")
    eq(p.draft, nil)
    -- the console says that text was replaced
    assert(says(p, "replaced text in the editor that was never run"), "no console line")
    -- nothing unsaved, nothing to say; a draft from a closed editor counts as unsaved
    storage.open_guis = {}
    p = target()
    h.paste(1, src.entity, p.entity)
    assert(not says(p, "replaced text"))
    p = target()
    p.draft = "draft = 1\n"
    h.paste(1, src.entity, p.entity)
    assert(says(p, "replaced text"))
  end)
end)

test("console: assignments run as statements, and 1, 2 prints a tuple", function()
  with_control(function(h)
    local a = h.player(1)
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    local function console(line)
      p.vm.log = {}
      h.console(a, p, line)
      local out = {}
      for i = 2, #p.vm.log do out[#out + 1] = p.vm.log[i] end
      return table.concat(out, "|")
    end
    eq(console("x = 5"), "")
    eq(console("output = {'A': 5}"), "")
    eq(console("x = 5; print(x + 1)"):match("%S+$"), "6")
    eq(console("1, 2"), "(1, 2)")
    eq(console("1 + 2"), "3")
    eq(console("(1, 2)"), "(1, 2)")
    eq(console("'a' * 2"), "'aa'")
    eq(console("None"), "")
    eq(console("1 + 1 # a note"), "2")
    eq(console("'#' # a note"), "'#'")
    eq(console("x = 5 # a note"), "")
    eq(console("# a note"), "")
    assert(console("1 +"):find("col ", 1, true))
    assert(console("1 / 0"):find("division by zero", 1, true))
    -- a line has a budget of its own, and says so when it runs out
    eq(console("while True: pass"), "(stopped after 10000 instructions)")
    eq(console("[i for i in range(20000)]"), "(stopped after 10000 instructions)")
    eq(console("wait(5)"), "(a wait ends a console line)")
  end)
end)

test("forces merging: each processor follows one rename, not a chain of them", function()
  with_control(function(h)
    local lib = h.lib
    h.player(1); h.player(2, 2)
    -- "a" becomes "a (2)", and the old "a (2)" becomes something else
    lib.save(lib.shared(1), "a", "d1 = 1\n", "P1", 0)
    lib.save(lib.shared(2), "a", "s1 = 1\n", "P2", 0)
    lib.save(lib.shared(2), "a (2)", "s2 = 1\n", "P2", 0)
    lib.save(lib.shared(2), "a (2) (2)", "s3 = 1\n", "P2", 0)
    local procs = {}
    for name, src in pairs({ ["a"] = "s1 = 1\n", ["a (2)"] = "s2 = 1\n", ["a (2) (2)"] = "s3 = 1\n" }) do
      for i = 1, 3 do
        local p = h.build({ player_index = 2, tags = { macroprocessor_source = src } }, 2)
        p.lib_name = name
        procs[#procs + 1] = p
      end
    end
    h.handlers[defines.events.on_forces_merging]({ source = h.forces[2], destination = h.forces[1] })
    for _, p in ipairs(procs) do
      eq(lib.get(lib.shared(1), p.lib_name).source, p.source, p.lib_name .. ":")
    end
  end)
end)

test("cost: an editor closed before its first window ends leaves nothing behind", function()
  with_control(function(h)
    h.player(1); h.player(2)
    local p = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    local q = h.build({ player_index = 1, tags = { macroprocessor_source = LOOP } })
    local u = p.entity.unit_number
    for _, other in ipairs({ false, true }) do -- alone, and while another editor stays open
      local t0 = other and 1200 or 0
      storage.open_guis = { [1] = u, [2] = other and q.entity.unit_number or nil }
      for t = t0 + 5, t0 + 20 do h.on_tick(t) end
      local c = storage.cost
      eq(c.begun[u], t0 + 5)
      assert(c.steps[u] > 0)
      storage.open_guis[1] = nil
      h.on_tick(t0 + 21)
      eq(c.begun[u], nil)
      eq(c.steps[u], nil)
      -- opened again: timed from now
      storage.open_guis[1] = u
      h.on_tick(t0 + 50)
      eq(c.begun[u], t0 + 50)
      h.on_tick(t0 + 60)
      eq(c.ready[u], nil, "a part of a window isn't a readout")
      storage.open_guis = {}
      h.on_tick(t0 + 61)
      eq(next(c.begun), nil)
    end
  end)
end)

test("remote interface: bad calls are answered, never raised", function()
  with_control(function(h)
    local api = h.api()
    h.player(1)
    local p = h.build({ player_index = 1 })
    local unit = p.entity.unit_number
    eq(api.set_source(99999, "x = 1\n"), "no macroprocessor 99999")
    eq(api.set_source(unit, 5), "source must be a string, got number")
    assert(api.set_source(unit, "x = (\n"):find("unclosed", 1, true))
    eq(api.get_state(99999), nil)
    local st = api.get_state(unit)
    assert(st.compile_error and st.status == nil and st.paused == false)
    eq(api.set_source(unit, LOOP), nil)
    h.on_tick(1)
    eq(api.pause(unit), true)
    eq(api.pause(unit), false, "already paused")
    eq(api.get_state(unit).paused, true)
    eq(api.resume(unit), true)
    eq(api.resume(unit), false)
    api.stop(unit)
    eq(api.get_state(unit).status, "halted")
    eq(api.pause(99999), false)
    eq(api.resume(99999), false)
    api.stop(99999)
    api.console(99999, "1")
    api.console(unit, nil)
    api.console(unit, "1 +")
    api.console(unit, "6 * 7")
    api.console(unit, "while True: pass")
    local log = api.get_state(unit).log
    local all = table.concat(log, "\n")
    assert(all:find(">>> 6 * 7\n42", 1, true), all)
    assert(all:find("stopped after", 1, true), all)
    for _, line in ipairs(log) do assert(not line:find("\2", 1, true), "remote log lines are plain: " .. line) end
  end)
end)

test("storage: holds only what a save can keep", function()
  with_control(function(h)
    local lib, api = h.lib, h.api()
    local a = h.player(1)
    h.player(2)
    lib.save(lib.private(1), "helper", "def f():\n    return 1\n", "P1", 0)
    lib.save(lib.shared(1), "util", "X = 1\n", "P1", 0)
    local src = "import helper\nimport shared.util\nr = ref(input.A)\non_change(lambda c: print(c))\n"
      .. "d = {'k': helper.f}\ns = {1, 2}\ng = lambda x: x + shared.util.X\nwhile True:\n    output.B = g(r)\n    wait()\n"
    local p = h.build({ player_index = 1 })
    eq(api.set_source(p.entity.unit_number, src, 1), nil)
    p.entity.red["signal-A"] = 3
    for t = 1, 5 do h.on_tick(t) end
    local q = h.build({ player_index = 2 })
    h.paste(2, p.entity, q.entity)
    blueprint_of(h, { p.entity })
    a.text = src
    h.click(a, "pause", p)
    h.console(a, p, "x = [1, 2]")
    h.configuration_changed()
    for t = 6, 8 do h.on_tick(t) end
    -- game objects (here: tables with .valid) are fine; functions, coroutines and other
    -- metatables can't be saved and break the map
    local function walk(v, path, seen)
      local t = type(v)
      assert(t ~= "function" and t ~= "thread", "storage holds a " .. t .. " at " .. path)
      if t ~= "table" or seen[v] then return end
      seen[v] = true
      if getmetatable(v) ~= nil then
        assert(v.valid ~= nil, "storage holds a table with a metatable at " .. path)
        return
      end
      for k, x in pairs(v) do
        local tk = type(k)
        assert(tk == "string" or tk == "number" or tk == "boolean", "storage has a " .. tk .. " key at " .. path)
        walk(x, path .. "." .. tostring(k), seen)
      end
    end
    walk(storage, "storage", {})
  end)
end)

-- Locale, help coverage and the editor's layout ---------------------------------

local function read_file(path)
  local f = assert(io.open(path, "r"))
  local s = f:read("*a")
  f:close()
  return s
end

-- locale.cfg as { [section] = { [key] = value } }, failing on lines Factorio would misread.
local function load_locale()
  local sections, section = {}, nil
  local n = 0
  for line in io.lines("locale/en/locale.cfg") do
    n = n + 1
    assert(not line:find("[ \t]$"), "locale line " .. n .. " has trailing whitespace")
    assert(not line:find("\r", 1, true), "locale line " .. n .. " has a CR")
    if line == "" or line:find("^[;#]") then
      -- blank or comment
    elseif line:find("^%[") then
      section = assert(line:match("^%[([%w%-_]+)%]$"), "bad section line " .. n .. ": " .. line)
      assert(not sections[section], "section [" .. section .. "] appears twice")
      sections[section] = {}
    else
      local k, v = line:match("^([%w%-_%.]+)=(.*)$")
      assert(k, "locale line " .. n .. " isn't key=value: " .. line)
      assert(section, "key before any section: " .. k)
      assert(sections[section][k] == nil, "duplicate key " .. section .. "." .. k)
      assert(v ~= "", "empty value for " .. section .. "." .. k)
      sections[section][k] = v
    end
  end
  return sections
end

local MOD_FILES = { "control.lua", "data.lua", "data-final-fixes.lua", "settings.lua" }
for _, name in ipairs({ "builtins", "compiler", "cost", "gui", "help", "int32", "lexer", "library", "parser",
    "blueprints", "display", "doc", "packs", "signals", "text", "undo", "usage", "values", "vm" }) do MOD_FILES[#MOD_FILES + 1] = "script/" .. name .. ".lua" end
for _, name in ipairs({ "entity", "graphics", "gui", "item", "model", "recipe", "signals", "technology" }) do
  MOD_FILES[#MOD_FILES + 1] = "prototypes/" .. name .. ".lua"
end

test("locale: every key the mod uses exists, and none takes a parameter it isn't given", function()
  local loc = load_locale()
  local mp = assert(loc.macroprocessor)
  local used = 0
  for _, path in ipairs(MOD_FILES) do
    local src = read_file(path)
    for key in src:gmatch('"macroprocessor%.([%w%-_]+)"') do
      used = used + 1
      assert(mp[key], path .. " uses macroprocessor." .. key .. ", which locale.cfg lacks")
    end
    -- { "macroprocessor.key" } with no parameters: the text can't ask for one
    for key in src:gmatch('{%s*"macroprocessor%.([%w%-_]+)"%s*}') do
      assert(not mp[key]:find("__%d+__"), "macroprocessor." .. key .. " is used without parameters but has one")
    end
  end
  assert(used > 30, "found the keys in the source")
  -- the keys gui.lua builds from names
  for _, b in ipairs({ "run", "pause", "step", "stop", "reset" }) do
    assert(mp[b] and mp[b .. "-tooltip"], "macroprocessor." .. b .. "(-tooltip)")
  end
  for _, b in ipairs({ "scroll-to-end-tooltip", "clear-console-tooltip", "undo-tooltip", "redo-tooltip" }) do assert(mp[b], b) end
  -- parameters are numbered from 1 without gaps
  for section, keys in pairs(loc) do
    for k, v in pairs(keys) do
      local max, seen = 0, {}
      for d in v:gmatch("__(%d+)__") do
        d = tonumber(d)
        seen[d] = true
        if d > max then max = d end
      end
      for i = 1, max do assert(seen[i], section .. "." .. k .. " uses __" .. max .. "__ but not __" .. i .. "__") end
    end
  end
end)

test("locale: every prototype and setting has its names", function()
  local loc = load_locale()
  for _, n in ipairs({ "macroprocessor", "macroprocessor-output" }) do assert(loc["entity-name"][n], n) end
  assert(loc["entity-description"].macroprocessor and loc["item-name"].macroprocessor and loc["recipe-name"].macroprocessor)
  assert(loc["mod-name"].macroprocessor and loc["mod-description"].macroprocessor)
  for _, kind in ipairs({ "run", "pause", "stop", "reset" }) do
    assert(loc["virtual-signal-name"]["macroprocessor-" .. kind], kind)
    assert(loc["virtual-signal-description"]["macroprocessor-" .. kind], kind)
  end
  -- settings.lua: each setting's name and description, and a string setting's choices
  local defs
  local saved = _G.data
  _G.data = { extend = function(_, t) defs = t end }
  local ok, e = pcall(dofile, "settings.lua")
  _G.data = saved
  assert(ok, e)
  assert(#defs >= 4)
  for _, d in ipairs(defs) do
    assert(loc["mod-setting-name"][d.name], "mod-setting-name." .. d.name)
    assert(loc["mod-setting-description"][d.name], "mod-setting-description." .. d.name)
    for _, v in ipairs(d.allowed_values or {}) do
      assert(loc["string-mod-setting"][d.name .. "-" .. v], "string-mod-setting." .. d.name .. "-" .. v)
    end
  end
end)

test("help: every builtin a program can call has help", function()
  local help = require("script.help")
  local builtins = require("script.builtins")
  -- (none undocumented now; add a name here only with a reason)
  local UNDOCUMENTED = {}
  local names = {}
  for k in pairs(builtins.FUNCS) do if not k:find("^_") then names[#names + 1] = k end end
  table.sort(names)
  assert(#names > 40)
  for _, k in ipairs(names) do
    local missing = help.raw(k):find("^No help") ~= nil
    if UNDOCUMENTED[k] then
      assert(missing, k .. " has help now: take it off the UNDOCUMENTED list")
    else
      assert(not missing, "no help for the builtin " .. k)
    end
  end
  -- what the help for bool, divmod and pow says
  for _, e in ipairs({ "0", "0.0", "None", "''", "[]", "{}", "set()", "()" }) do eq(show("bool(" .. e .. ")"), "False", e) end
  for _, e in ipairs({ "1", "-1", "0.5", "'0'", "[0]", "{0: 0}", "{0}", "bool" }) do eq(show("bool(" .. e .. ")"), "True", e) end
  eq(show("divmod(7, 2)"), "(3, 1)")
  eq(show("divmod(-7, 2)"), "(-4, 1)")
  eq(show("pow(2, 10)"), show("2 ** 10"))
  -- every topic's text runs as a program's help() without error
  for _, t in ipairs(help.topics()) do
    if t:match("^[%a_][%w_]*$") then
      local vm = run("help('" .. t .. "')\n")
      eq(vm.status, "halted", t .. ": " .. tostring(vm.error))
    end
  end
end)

-- A stand-in for Factorio's GUI elements: enough for gui.open and gui.refresh.
local function gui_element(spec)
  local e = { children = {}, valid = true, tags = {}, visible = true, player_index = 1 }
  for k, v in pairs(spec or {}) do e[k] = v end
  e.style_name, e.style = e.style, {}
  e.text = e.text or ""
  e.caption = e.caption or ""
  function e.add(cs)
    local c = gui_element(cs)
    c.parent = e
    e.children[#e.children + 1] = c
    if cs.name then e[cs.name] = c end
    return c
  end
  function e.destroy() e.valid = false end
  function e.clear() e.children = {} end
  for _, m in ipairs({ "focus", "force_auto_center", "scroll_to_bottom", "scroll_to_top", "scroll_to_element",
      "select", "select_all", "scroll_to_left" }) do e[m] = function() end end
  return e
end

local function with_gui(fn)
  local saved = {}
  for _, k in ipairs({ "storage", "game", "settings", "defines", "log" }) do saved[k] = _G[k] end
  local ok, e = pcall(function()
    local gui = require("script.gui")
    _G.storage = { processors = {}, open_guis = {} }
    _G.game = { tick = 0, get_player = function() return nil end }
    _G.settings = { global = { ["macroprocessor-instructions-per-tick"] = { value = 100 } } }
    _G.defines = setmetatable({}, { __index = function(_, k)
      return setmetatable({}, { __index = function(_, k2) return k .. "." .. k2 end })
    end })
    _G.log = function() end
    local root = gui_element()
    local player = { index = 1, name = "P1", force = { index = 1 }, gui = { screen = root },
      mod_settings = setmetatable({}, { __index = function() return { value = true } end }) }
    local function find(el, name)
      if el.name == name then return el end
      for _, c in ipairs(el.children) do
        local r = find(c, name)
        if r then return r end
      end
    end
    fn(gui, player, function(name) return find(root, name) end)
  end)
  for k, v in pairs(saved) do _G[k] = v end
  if not ok then error(e, 0) end
end

test("editor: a frozen processor without a program opens", function()
  with_gui(function(gui, player, find)
    local entity = { valid = true, unit_number = 1, get_signals = function() end }
    local proc = { entity = entity, source = "", frozen = true }
    storage.processors[1] = proc
    gui.open(player, 1, proc)
    assert(find("mp_code"), "the editor is open")
    -- with a program, the state says that it is frozen
    proc.vm = { status = "running", log = {} }
    local text = gui.status_text(proc)
    eq(type(text) == "table" and text[4][1], "macroprocessor.status-frozen")
  end)
end)

test("editor: a long Library note or program name can't widen the centre column", function()
  with_gui(function(gui, player, find)
    local proc = { entity = { valid = true, unit_number = 1, get_signals = function() end }, source = "x = 1\n" }
    storage.processors[1] = proc
    gui.open(player, 1, proc)
    local title, note = find("mp_prog_title"), find("mp_note")
    assert(title and note, "header labels")
    local head = title.parent
    assert(head == note.parent, "title and note share the header row")
    eq(head.style.width, gui.VIEW_W, "the header row is exactly as wide as the editor")
    for _, l in ipairs({ title, note }) do
      eq(l.style.horizontally_squashable, true, l.name .. " squashes")
      eq(l.style.minimal_width, 0, l.name .. " can shrink to nothing")
    end
    assert(note.style.maximal_width and note.style.maximal_width < gui.VIEW_W, "the note has a maximal width")
    -- a note cut short shows its whole text in the tooltip, and clearing it clears both
    local long = string.rep("a very long note ", 20)
    gui.library_message(player, long)
    eq(note.caption, long)
    eq(note.tooltip, long)
    gui.clear_note(player)
    eq(note.caption, "")
    eq(note.tooltip, "")
  end)
end)

test("undo: any row of edits can be taken back and redone, step by step", function()
  local undo = require("script.undo")
  local rng = 7
  local function rand(n) rng = (rng * 1103515245 + 12345) % 2147483648 return math.floor(rng / 65536) % n + 1 end
  local bits = { "a", "b", " ", "\n", "    ", "\195\169", "\195\168", "aa", "x = 1\n" }
  for _ = 1, 200 do
    local h, text, seen, tick = undo.new(), "a b\n", { ["a b\n"] = true }, 0
    for _ = 1, 40 do
      local at = rand(#text + 1) - 1
      local cut = math.min(#text - at, rand(3) - 1)
      local new = text:sub(1, at) .. (rand(3) > 1 and bits[rand(#bits)] or "") .. text:sub(at + cut + 1)
      tick = tick + rand(200)
      undo.record(h, text, new, tick)
      text = new
      seen[text] = true
      if rand(6) == 1 then -- back and forth in between
        local back = undo.step(h, text)
        if back then eq(undo.step(h, back, true), text) end
      end
    end
    local last, n = text, #h.undo
    for _ = 1, n do
      text = undo.step(h, text)
      assert(seen[text], "a text that was there before")
    end
    eq(text, "a b\n")
    eq(undo.step(h, text), nil)
    for _ = 1, n do text = undo.step(h, text, true) end
    eq(text, last)
    eq(undo.step(h, text, true), nil)
  end
end)

test("undo: the history has a limit, and the newest step always stays", function()
  local undo = require("script.undo")
  local h, text = undo.new(), ""
  for i = 1, undo.MAX_STEPS + 50 do
    local new = text .. i .. "\n"
    undo.record(h, text, new, i)
    text = new
  end
  eq(#h.undo, undo.MAX_STEPS)
  local big = string.rep("x", undo.MAX_SIZE + 1)
  undo.record(h, text, big, 0)
  eq(#h.undo, 1)
  eq((undo.step(h, big)), text)
  -- a new edit drops what could be redone, and its size
  undo.record(h, text, text .. "y", 0)
  eq(#h.redo, 0)
  eq(h.size, 1)
  -- a text that changed behind its back: nothing is undone
  eq(undo.step(h, "other"), nil)
  eq(#h.undo, 0)
end)

test("undo: one history after another, a copy, and the limit for all of them", function()
  local undo = require("script.undo")
  local function typed(...)
    local h, list = undo.new(), { ... }
    for i = 2, #list do undo.record(h, list[i - 1], list[i], i * 1000) end
    return h, list[#list]
  end
  local a, b, text = typed("", "one\n", "two\n"), typed("x\n", "y\n", "z\n"), "z\n"
  text = undo.step(b, text) -- (one step undone)
  local c = undo.copy(b)
  a.text = "two\n"
  undo.append(a, b, text, 9000)
  eq(undo.step(c, text), "x\n", "the copy is its own")
  local seen = {}
  while true do
    local new = undo.step(a, text)
    if not new then break end
    text = new
    seen[#seen + 1] = text
  end
  eq(table.concat(seen, "|"), "x\n|two\n|one\n|")
  local size = 0
  for _, s in ipairs(a.redo) do size = size + #s.old + #s.new end
  eq(a.size, size)
  for _ = 1, 5 do text = undo.step(a, text, true) end
  eq(text, "z\n")
  -- what could be redone in the first one is gone, also when its text is where the second one starts
  a = typed("x\n", ("long "):rep(1000))
  a.text = undo.step(a, ("long "):rep(1000))
  b = typed("x\n", "y\n")
  undo.append(a, b, "y\n", 9000)
  eq(a.text, nil) eq(#a.redo, 0) eq(#a.undo, 1) eq(a.size, b.size)
  -- steps that don't fit their text are dropped
  a = typed("", "one\n")
  a.text = "one\n"
  undo.append(a, (typed("x\n", "y\n")), "other\n", 9000)
  eq(undo.step(a, "other\n"), "one\n")
  -- the ones that weren't used for the longest time go first, never the one to keep
  local function old(used, bytes)
    local h = undo.new()
    h.text, h.used = string.rep("x", bytes), used
    return h
  end
  local all = { a = old(3, 10), b = old(1, 10), c = old(2, 10), keep = old(0, undo.MAX_SIZE - 25) }
  undo.limit(all, "keep")
  eq((all.a and "a" or "") .. (all.b and "b" or "") .. (all.c and "c" or "") .. (all.keep and " keep" or ""), "ac keep")
  all.keep.text = string.rep("x", undo.MAX_SIZE + 1)
  undo.limit(all, "keep")
  eq(next(all), "keep") eq(next(all, "keep"), nil)
end)

test("editor: setting another text shows it and clears the breakpoints (paste)", function()
  with_gui(function(gui, player, find)
    game.get_player = function() return player end
    local entity = { valid = true, unit_number = 5, get_signals = function() end, status = 1,
      force = { index = 1 }, surface = {}, position = { x = 0, y = 0 } }
    local proc = { entity = entity, source = "a = 1\nb = 2\n", breakpoints = { [2] = true } }
    storage.processors[5] = proc
    gui.open(player, 5, proc)
    eq(find("mp_code").text, "a = 1\nb = 2\n")
    gui.set_source_text(player, "a = 1\nb = 2\n")
    eq(proc.breakpoints[2], true) -- the same text keeps them
    gui.set_source_text(player, "c = 3\n")
    eq(find("mp_code").text, "c = 3\n")
    eq(gui.source_text(player), "c = 3\n")
    eq(proc.breakpoints, nil)
  end)
end)

test("editor: an edit in a long program is found without going over every character", function()
  local gui = require("script.gui")
  local line = "    output.A = input.B  # x\n"
  local old = line:rep(2000)
  for _, at in ipairs({ 0, #line * 1000, #old - 1 }) do
    -- a tab typed at the start, in the middle and near the end
    bounded(20000, function()
      local text, caret = gui.edit_assist(old, old:sub(1, at) .. "\t" .. old:sub(at + 1))
      assert(text == old:sub(1, at) .. "    " .. old:sub(at + 1), "at " .. at)
      eq(caret, at + 4)
    end)
  end
  -- every small edit: the tab is found whatever is the same around it
  for _, a in ipairs({ "", "a", "aa", "aab", "abab", "\n\n", "a\n\na" }) do
    for at = 0, #a do
      for cut = 0, #a - at do
        local new = a:sub(1, at) .. "\t" .. a:sub(at + cut + 1)
        eq(gui.edit_assist(a, new), (new:gsub("\t", "    ")), "edit of " .. a)
      end
    end
  end
end)

test("editor: the status says frozen, not no power", function()
  with_gui(function(gui, player, find)
    local p = { entity = { valid = true, unit_number = 1, force = player.force, get_signals = function() return nil end },
      source = "wait(1000)\n", vm = run("wait(1000)\n", { ticks = 2 }), no_power = true }
    storage.processors[1] = p
    gui.open(player, 1, p)
    gui.refresh(player, p)
    local status = find("mp_status")
    assert(status.caption:find("(no power)", 1, true), status.caption)
    p.frozen = true -- and without power: frozen is what is shown
    gui.refresh(player, p)
    local c = status.caption
    eq(type(c), "table")
    eq(c[4][1], "macroprocessor.status-frozen")
    assert(c[2]:find("Running", 1, true) and not c[2]:find("no power", 1, true), c[2])
    -- a program that isn't running says only that
    p.vm.paused = true
    gui.refresh(player, p)
    assert(status.caption:find("Paused", 1, true))
    p.vm.paused, p.vm.status = nil, "halted"
    gui.refresh(player, p)
    assert(status.caption:find("Finished", 1, true))
    p.vm, p.compile_error = nil, "1:1: bad"
    gui.refresh(player, p)
    eq(type(status.caption), "string")
  end)
end)

test("editor: opens and refreshes for every state a program can be in", function()
  with_gui(function(gui, player, find)
    local function proc_with(src, ticks, setup)
      local vm = src and run(src, { ticks = ticks or 3 })
      local p = { entity = { valid = true, unit_number = 1, force = player.force, get_signals = function() return nil end },
        source = src or "", vm = vm }
      if setup then setup(p) end
      return p
    end
    local cases = {
      proc_with(nil),
      proc_with("n = 0\nwhile True:\n    n += 1\n    wait()\n"),
      proc_with("x = 1\n"),
      proc_with("x = 1 // 0\n"),
      proc_with("wait(1000)\n", 2, function(p) p.vm.paused = true end),
      proc_with("wait(1000)\n", 2, function(p) p.vm.status, p.vm.stopped = "halted", true end),
      proc_with(nil, nil, function(p) p.source, p.compile_error = "x = (\n", "1:5: unclosed bracket" end),
      proc_with("print('hi')\nwait(9)\n", 2, function(p) p.draft = "edited\n" p.no_power = true end),
      proc_with("on_change(print)\n", 3),
      proc_with("import_owner = 1\n", 1, function(p) p.import_owner = 1 p.import_error = "a library save failed" end),
    }
    for i, p in ipairs(cases) do
      storage.processors[1] = p
      local ok, e = pcall(gui.open, player, 1, p)
      assert(ok, "case " .. i .. ": open: " .. tostring(e))
      for t = 1, 3 do
        game.tick = t * 10
        ok, e = pcall(gui.refresh, player, p)
        assert(ok, "case " .. i .. ": refresh: " .. tostring(e))
      end
      local status = find("mp_status")
      assert(status and status.caption ~= nil, "case " .. i .. ": a status line")
      gui.close(player)
      eq(storage.open_guis[1], nil)
    end
  end)
end)

local function rows_text(rows)
  local out = {}
  for i, r in ipairs(rows) do out[i] = table.concat(r, " ") end
  return table.concat(out, "|")
end

test("editor: the Debug pane leaves out the compiler's own names", function()
  with_gui(function(gui, player, find)
    local vm = run("shown = 1\ndef f(a=[i for i in range(3)]):\n    return a\nx = f()\n")
    eq(rows_text(gui.variable_rows(vm)), "row shown 1|row x [0, 1, 2]")
  end)
end)

test("editor: the Debug pane shows whose variables they are, the innermost call first", function()
  with_gui(function(gui)
    eq(rows_text(gui.variable_rows(run("wait()\n", { ticks = 1 }))), "line (none yet)")
    local vm = run("a = 45\ndef g():\n    wait(100)\ndef f(z):\n    b = 'x\\ny'\n    g()\nf(1489)\n", { ticks = 3 })
    eq(rows_text(gui.variable_rows(vm)), "sub g()|line (none yet)|sub f()|row b 'x\\ny'|row z 1489|sub Globals|row a 45")
  end)
end)

test("README: the example program runs and does what its comments say", function()
  local src = read_file("README.md"):match("```python\n(.-)```")
  assert(src, "README has a python example")
  local vm = run(src, { ticks = 130, inputs = { red = { ["item:iron-plate"] = 100, ["item:copper-plate"] = 390,
    ["item:steel-plate"] = 0 } } })
  eq(vm.status, "waiting", vm.error)
  eq(vm.outputs.red["item:iron-plate@normal"], 300, "asks for the item furthest below its target")
  eq(vm.outputs.red["item:copper-plate@normal"], nil, "and only that one")
  local log = table.concat(vm.log, "\n")
  local _, n = log:gsub("Out of steel!", "")
  eq(n, 1, "the handler fires once while steel stays at 0")
  -- the README's claims about what isn't supported
  for _, bad in ipairs({ "class A: pass\n", "try:\n    x = 1\nexcept:\n    pass\n", "def g():\n    yield 1\n",
      "x = [i for i in (j for j in [1])]\n", "def f(*a): pass\n", "def f(a: int): pass\n", "@d\ndef f(): pass\n",
      "f = lambda a=1: a\n", "def f():\n    def g(): pass\n", "for i in []: pass\nelse: pass\n",
      "x = r'a'\n", "x = b'a'\n", "x = \"\"\"a\nb\"\"\"\n", "import os\n" }) do
    assert(not compiler.compile(bad, resolve), "compiles, but the README says it isn't supported: " .. bad)
  end
  eq(expr_val("2147483647 + 1"), -2147483648)
end)

-- Properties, fuzzing and determinism -------------------------------------------
-- These run many generated cases from a fixed seed, so a failure is reproducible.

-- Park-Miller PRNG: the same sequence on Lua 5.2 (doubles) and 5.4 (integers).
local function prng(seed)
  local s = seed
  return function(n) -- 1..n
    s = (s * 16807) % 2147483647
    return s % n + 1
  end
end

local EDGE_INTS = { 0, 1, -1, 2, -2, 3, -3, 7, 31, 32, -31, 255, 65535, 65536, -65536, 46340, 46341,
  -46341, 2147483647, -2147483648, 2147483646, -2147483647, 1073741824, -1073741824 }

local function rand_int(r)
  local k = r(4)
  if k == 1 then return EDGE_INTS[r(#EDGE_INTS)] end
  if k == 2 then return r(201) - 101 end
  return r(2147483647) * (r(2) == 1 and 1 or -1) + (r(2) - 1) -- full range, both signs
end

local function lit(n) return n < 0 and "(" .. n .. ")" or tostring(n) end

-- Reference int32 semantics from Lua 5.3+ native 64-bit integers (nil on Lua 5.2, where only
-- the constant-vs-runtime agreement below is checked).
local REF = _VERSION ~= "Lua 5.2" and load([[
  local function w(x) x = x & 0xFFFFFFFF if x >= 0x80000000 then x = x - 0x100000000 end return x end
  return {
    ["+"] = function(a, b) return w(a + b) end,
    ["-"] = function(a, b) return w(a - b) end,
    ["*"] = function(a, b) return w(a * b) end,
    ["//"] = function(a, b) if b == 0 then return nil end return w(a // b) end,
    ["%"] = function(a, b) if b == 0 then return nil end return w(a % b) end,
    ["&"] = function(a, b) return w(a & b) end,
    ["|"] = function(a, b) return w(a | b) end,
    ["^"] = function(a, b) return w(a ~ b) end,
    ["<<"] = function(a, b) if b < 0 or b > 31 then return nil end return w(a << b) end,
    [">>"] = function(a, b) if b < 0 or b > 31 then return nil end return w(a >> b | (a < 0 and ~(-1 >> b) or 0)) end,
    ["**"] = function(a, b)
      if b < 0 then return nil end
      local r = 1
      for _ = 1, b do r = w(r * a) end
      return r
    end,
    neg = function(a) return w(-a) end,
    inv = function(a) return w(~a) end,
  }
]])() or nil

local INT_DIGEST = 1376778885
local INT_OPS = { "+", "-", "*", "//", "%", "&", "|", "^", "<<", ">>", "**" }

test("property: int32 operators match 32-bit two's complement, folded or not", function()
  local r = prng(20261217)
  local cases, digest = {}, 7
  for _ = 1, 1200 do
    local op = INT_OPS[r(#INT_OPS)]
    local a, b = rand_int(r), rand_int(r)
    if op == "<<" or op == ">>" then b = r(32) - 1 end
    if op == "**" then b = r(40) - 1 end
    if (op == "//" or op == "%") and b == 0 then b = 7 end
    cases[#cases + 1] = { op, a, b }
  end
  -- the same cases three ways: literals (the compiler may fold them), through a function
  -- (computed at run time) and through augmented assignment
  for start = 1, #cases, 150 do
    local folded, runtime, aug = {}, { "def f(a, b, op):" }, {}
    local fns = {}
    for i = start, math.min(start + 149, #cases) do
      local c = cases[i]
      folded[#folded + 1] = "r" .. i .. " = " .. lit(c[2]) .. " " .. c[1] .. " " .. lit(c[3])
      aug[#aug + 1] = "q" .. i .. " = " .. lit(c[2]) .. "\nq" .. i .. " " .. c[1] .. "= " .. lit(c[3])
    end
    for k, op in ipairs(INT_OPS) do fns[#fns + 1] = "    if op == " .. k .. ": return a " .. op .. " b" end
    runtime = table.concat(runtime, "\n") .. "\n" .. table.concat(fns, "\n") .. "\n"
    for i = start, math.min(start + 149, #cases) do
      local c, k = cases[i], 0
      for j, op in ipairs(INT_OPS) do if op == c[1] then k = j end end
      runtime = runtime .. "s" .. i .. " = f(" .. lit(c[2]) .. ", " .. lit(c[3]) .. ", " .. k .. ")\n"
    end
    local v1 = run(table.concat(folded, "\n") .. "\n")
    local v2 = run(runtime)
    local v3 = run(table.concat(aug, "\n") .. "\n")
    eq(v1.status, "halted", v1.error)
    eq(v2.status, "halted", v2.error)
    eq(v3.status, "halted", v3.error)
    for i = start, math.min(start + 149, #cases) do
      local c = cases[i]
      local what = lit(c[2]) .. " " .. c[1] .. " " .. lit(c[3])
      local x, y, z = var(v1, "r" .. i), var(v2, "s" .. i), var(v3, "q" .. i)
      eq(x, y, what .. ": folded vs run time")
      eq(z, y, what .. ": augmented vs plain")
      assert(x == math.floor(x) and x >= -2147483648 and x <= 2147483647, what .. " left int32: " .. tostring(x))
      if REF then eq(x, REF[c[1]](c[2], c[3]), what .. ":") end
      digest = (digest * 31 + (x % 1000003)) % 2147483647
    end
  end
  -- Lua 5.2 (as in Factorio) has no 64-bit integers to check against: it must give exactly
  -- the results checked on 5.4 above. (Changing the cases changes this number: take the
  -- new one from a Lua 5.4 run, where every result is checked.)
  eq(digest, INT_DIGEST, "results digest")
  -- unary minus and ~ over the edges
  for _, a in ipairs(EDGE_INTS) do
    eq(expr_val("-" .. lit(a)), REF and REF.neg(a) or expr_val("0 - " .. lit(a)), "-" .. a)
    if REF then eq(expr_val("~" .. lit(a)), REF.inv(a), "~" .. a) end
  end
end)

test("property: arithmetic errors are program errors, never Lua errors", function()
  for _, src in ipairs({ "x = 1 // 0", "x = 1 % 0", "x = 1 << 32", "x = 1 >> -1", "x = 0 ** -1",
      "a = 0\nx = 5 // a", "a = 0\nx = 5 % a", "a = 40\nx = 1 << a", "a = 0\nx = 5 / a", "a = -1\nx = 0 ** a",
      "x = 1.5 // 0", "x = -2147483648 // -1 % 0" }) do
    local prog, err = compiler.compile(src .. "\n", resolve)
    if prog then
      local vm = run(src .. "\n")
      eq(vm.status, "error", src)
      assert(not vm.error:find("internal", 1, true), src .. ": " .. vm.error)
      assert(vm.error:find("^line %d"), src .. ": " .. vm.error)
    else
      assert(err:find("^%d+:%d+: "), src .. ": " .. err)
    end
  end
end)

-- Programs the fuzzers start from: every statement kind, collections, waits, handlers, refs.
local FUZZ_CORPUS = {
  "x = 1 + 2 * 3\nif x > 5:\n    output.A = x\nelse:\n    output.B = -x\n",
  "s = 0\nfor i in range(10):\n    if i % 2: continue\n    s += i\n    if s > 10: break\noutput.S = s\n",
  "def f(a, b=2):\n    return a * b\nprint(f(3), f(a=1, b=4))\n",
  "d = {'a': 1, 'b': 2}\nd['c'] = 3\ndel d['a']\nfor k, v in d.items():\n    print(k, v)\ns = {1, 2, 3} | {4}\nprint(sorted(s), len(d))\n",
  "xs = [i * i for i in range(8) if i % 3]\nys = xs[1:3] + xs[::-1]\nprint(xs, ys, (1, 2) + (3,), 'ab' * 3)\n",
  "n = 0\nwhile True:\n    n += 1\n    wait()\n    if n > 3:\n        halt()\n",
  "on_gt('signal-A', 0, lambda s, v: print(s, v))\nwait_gt('signal-B', 2)\nprint('b')\n",
  "r = ref(input.red.A)\no = ref(output.green)\no.B = r * 2\nfor sig, v in input:\n    output[sig] = v + 1\n",
  "output = input * 2\nprint(input.red, output.red)\nclear(output.green)\n",
  "x = 3.5\ny = math.floor(x) + int('12') + float('2.5')\nprint(f'{x:.2f} {y} {x!r}', str(y), abs(-x))\n",
  "random.seed(5)\nl = [random.randint(1, 6) for _ in range(5)]\nrandom.shuffle(l)\nprint(l, random.choice(l))\n",
  "def fib(n):\n    return n if n < 2 else fib(n - 1) + fib(n - 2)\noutput.F = fib(12)\n",
  "a, b = 1, 2\na, b = b, a\nt = (a, b)\nprint(t[0] < t[1], not a, a and b or 0, a if b else 0)\n",
  "x = 0\ndef inc():\n    global x\n    x += 1\nfor _ in range(5): inc()\nprint(x == 5, x)\n",
  "w = wait_any('signal-A', 'signal-B')\nprint(w)\nc = wait_change(input.red)\nprint(c)\n",
  "l = []\nl.append(1)\nl.extend([2, 3])\nl.insert(0, 9)\nl.pop()\nl.remove(9)\nprint(l.index(2), l.count(1), sum(l), min(l), max(l))\n",
  "s = 'Hello, World'\nprint(s.lower(), s.upper(), s.split(', '), s.find('o'), s.replace('l', 'L'), s[1:4], s.strip())\n",
  "for i, c in enumerate('abc'):\n    for j in range(i):\n        print(i, j, c)\nprint(list(zip([1, 2], 'xy')), any([0, 1]), all([]))\n",
}

local FUZZ_TOKENS = { "(", ")", "[", "]", "{", "}", ":", ",", ".", "=", "==", "+", "-", "*", "**", "/", "//",
  "%", "<<", ">>", "&", "|", "^", "~", "<", ">", "not ", " and ", " or ", " in ", "if ", "else", "elif ", "while ",
  "for ", "def ", "return ", "lambda ", "global ", "del ", "pass", "break", "continue", "import ", "from ", "\n",
  "    ", "\t", "'", '"', "f'", "{x}", "#", "\\", "0", "1", "-1", "1e9", "0x", "0b2", "3.", ".5", "x", "_", "None",
  "True", "input", "output", "ref(", "wait(", "on_change(", "halt()", "print(", "range(", "len(", "yield",
  "\0", "\255", "é", "@", "$", "?", ";", "!", "`", "class ", "try:", "with ", "*_", "**kw", "x[0]", "x.y" }

local SWAP_OPS = { "+", "-", "*", "//", "%", "&", "|", "^", "<<", ">>", "**", "/", "<", ">", "==", "!=", "<=", ">=" }

local function mutate(r, src)
  local n = r(3)
  for _ = 1, n do
    local kind = r(10)
    local pos = r(#src + 1)
    if kind >= 7 and kind <= 8 then -- another number (keeps the syntax)
      local i = 0
      local target = r(20)
      src = src:gsub("%f[%w_]%d+%f[^%w_]", function(d)
        i = i + 1
        if i == target then return lit(EDGE_INTS[r(#EDGE_INTS)]) end
      end)
    elseif kind >= 9 then -- another operator (keeps the syntax)
      local i = 0
      local target = r(10)
      src = src:gsub(" ([%+%-%*/%%&|%^<>=!]+) ", function(op)
        i = i + 1
        if i == target then return " " .. SWAP_OPS[r(#SWAP_OPS)] .. " " end
      end)
    elseif kind == 1 then -- delete a span
      src = src:sub(1, pos - 1) .. src:sub(pos + r(6))
    elseif kind == 2 or kind == 3 then -- insert a token
      src = src:sub(1, pos - 1) .. FUZZ_TOKENS[r(#FUZZ_TOKENS)] .. src:sub(pos)
    elseif kind == 4 then -- duplicate a span
      local len = r(20)
      src = src:sub(1, pos - 1) .. src:sub(pos, pos + len) .. src:sub(pos)
    elseif kind == 5 then -- replace a character
      src = src:sub(1, pos - 1) .. string.char(r(127)) .. src:sub(pos + 1)
    else -- swap two lines
      local lines = {}
      for l in (src .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = l end
      local i, j = r(#lines), r(#lines)
      lines[i], lines[j] = lines[j], lines[i]
      src = table.concat(lines, "\n")
    end
  end
  return src
end

-- Compile and run one source, failing on anything a player's map must never see: a Lua error
-- escaping the compiler or the VM, a malformed error, or an "internal" error.
local function fuzz_one(src, ticks, budget, inputs)
  local ok, prog, err = pcall(compiler.compile, src, resolve)
  if not ok then error("compiler raised a Lua error: " .. tostring(prog) .. "\n--- source:\n" .. src, 0) end
  if not prog then
    if type(err) ~= "string" or not err:find("^%d+:%d+: ") then
      error("bad compile error " .. tostring(err) .. "\n--- source:\n" .. src, 0)
    end
    return "compile"
  end
  local vm = vm_mod.new(prog)
  local host = make_host(inputs)
  for t = 0, ticks do
    host.now = t
    host.red["virtual:signal-A"] = t % 3
    local ok2, e = pcall(function()
      vm_mod.wake(vm, t, host, budget)
      if vm.status == "running" then
        local steps = vm_mod.run(vm, host, budget)
        assert(type(steps) == "number" and steps <= budget, "run() went over its budget: " .. tostring(steps))
      end
    end)
    if not ok2 then error("VM raised a Lua error: " .. tostring(e) .. "\n--- source:\n" .. src, 0) end
    if vm.status == "error" then
      if type(vm.error) ~= "string" or vm.error:find("internal error", 1, true) then
        error("internal VM error: " .. tostring(vm.error) .. "\n--- source:\n" .. src, 0)
      end
      return "error"
    end
    if vm.status == "halted" then return "halted" end
  end
  return vm.status
end

test("fuzz: every corpus program compiles and runs cleanly", function()
  for _, src in ipairs(FUZZ_CORPUS) do
    local res = fuzz_one(src, 20, 5000, { red = { ["virtual:signal-B"] = 3 } })
    if res == "compile" or res == "error" then
      local _, err = compiler.compile(src, resolve)
      error(res .. ": " .. tostring(err) .. "\n" .. src, 0)
    end
  end
end)

test("fuzz: mutated programs never raise Lua errors in the compiler or the VM", function()
  local r = prng(31415926)
  local seen = { compile = 0, error = 0, halted = 0, other = 0 }
  local corpus = { example("backup_power.py"), example("train_loader.py") }
  for _, s in ipairs(FUZZ_CORPUS) do corpus[#corpus + 1] = s end
  for _ = 1, 2500 do
    local src = mutate(r, corpus[r(#corpus)])
    local res = fuzz_one(src, 6, 3000, { red = { ["virtual:signal-B"] = 3 }, green = { ["item:iron-plate"] = -5 } })
    seen[res] = (seen[res] or 0) + 1
  end
  -- the mutations must exercise both sides, or this test proves nothing
  assert(seen.compile > 500 and (seen.halted + seen.error + (seen.waiting or 0) + (seen.running or 0)) > 500,
    string.format("compile %d, error %d, halted %d", seen.compile, seen.error, seen.halted))
end)

test("fuzz: random token soup never raises a Lua error in the compiler", function()
  local r = prng(7)
  for _ = 1, 1500 do
    local parts = {}
    for i = 1, r(25) do parts[i] = FUZZ_TOKENS[r(#FUZZ_TOKENS)] end
    local src = table.concat(parts, r(3) == 1 and " " or "")
    local ok, prog, err = pcall(compiler.compile, src, resolve)
    assert(ok, "compiler raised: " .. tostring(prog) .. "\n--- source:\n" .. src)
    assert(prog or (type(err) == "string" and err:find("^%d+:%d+: ")), tostring(err) .. "\n--- source:\n" .. src)
    if prog then fuzz_one(src, 2, 2000) end
  end
end)

test("fuzz: deep nesting is a compile error, not a stack overflow", function()
  for _, n in ipairs({ 50, 200, 1000, 5000 }) do
    for _, src in ipairs({ "x = " .. string.rep("(", n) .. "1" .. string.rep(")", n) .. "\n",
        "x = " .. string.rep("[", n) .. string.rep("]", n) .. "\n",
        "x = " .. string.rep("-", n) .. "1\n",
        "x = 1" .. string.rep(" + 1", n) .. "\n",
        "x = " .. string.rep("not ", n) .. "1\n",
        "x = " .. string.rep("lambda: ", n) .. "1\n" }) do
      local ok, prog, err = pcall(compiler.compile, src, resolve)
      assert(ok, "compiler raised at depth " .. n .. ": " .. tostring(prog))
      if prog then fuzz_one(src, 1, 100000) else assert(err:find("^%d+:%d+: "), err) end
    end
    local body = {}
    for i = 0, math.min(n, 300) - 1 do body[#body + 1] = string.rep("    ", i) .. "if True:" end
    body[#body + 1] = string.rep("    ", #body) .. "x = 1"
    local ok, prog, err = pcall(compiler.compile, table.concat(body, "\n") .. "\n", resolve)
    assert(ok, "compiler raised on nested blocks: " .. tostring(prog))
    assert(prog or err:find("^%d+:%d+: "), err)
  end
end)

-- Determinism -------------------------------------------------------------------
-- Factorio runs every client's copy of the mod in lockstep: a program's state must depend
-- only on its source, its inputs and the tick, never on table iteration order or memory
-- addresses. The probe below is run here and in a fresh Lua process (other string hash
-- seeds, other addresses) and must print the same.

local function canon(v, seen)
  local t = type(v)
  if t == "number" then
    if v == math.floor(v) and v >= -2^53 and v <= 2^53 then return string.format("%d", v) end
    return string.format("%.17g", v)
  end
  if t == "string" then return string.format("%q", v) end
  if t ~= "table" then return tostring(v) end
  seen = seen or {}
  if seen[v] then return "<cycle>" end
  seen[v] = true
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b)
    if type(a) ~= type(b) then return type(a) < type(b) end
    return a < b
  end)
  local parts = {}
  for _, k in ipairs(keys) do parts[#parts + 1] = canon(k, seen) .. "=" .. canon(v[k], seen) end
  seen[v] = nil
  return "{" .. table.concat(parts, ",") .. "}"
end

-- A host whose whole-wire reads come in a fixed (sorted) order, as the engine's do.
local function sorted_host(inputs)
  local h = make_host(inputs)
  local plain = h.read_all
  h.read_all = function(wire)
    local list = plain(wire)
    table.sort(list, function(a, b)
      return a.signal.type .. a.signal.name < b.signal.type .. b.signal.name
    end)
    return list
  end
  return h
end

local DETERMINISM_PROGRAMS = {
  "d = {}\nfor i in range(40):\n    d['k' + str(i * 7 % 40)] = i\nfor i in range(0, 40, 3):\n    del d['k' + str(i)]\n"
    .. "d['k0'] = -1\nprint(list(d), list(d.values()))\nprint(d)\n",
  "s = set()\nfor i in range(60):\n    s.add('v' + str(i * 13 % 60))\ns.discard('v5')\nprint(s)\nprint(list(s))\n"
    .. "t = {1, 'a', 2.5, (1, 2)}\nprint(t, t | {3}, t & {1, 'a'}, t - {1}, t ^ {9})\nfor x in t: print(x)\n",
  "for sig, v in input:\n    print(sig, v)\nprint(input, input.red, input.green)\noutput = input * 3\nprint(output)\n"
    .. "print(dict(input), set(input.red), list(input.green))\n",
  "random.seed(3)\nprint([random.randint(0, 100) for _ in range(10)], random.random(), random.uniform(1, 2))\n"
    .. "l = list(range(20))\nrandom.shuffle(l)\nprint(l, random.choice(l))\n",
  "print(random.randint(0, 1000000))\n",
  "x = dict(b=1, a=2, c=3)\nprint(x)\nprint(sorted({3: 'c', 1: 'a', 2: 'b'}.items()))\nprint({(1, 2): 1, (0, 5): 2})\n",
  "def f(a, b):\n    return a\nprint(f(1, 2, c=3, d=4, e=5))\n",
  "print(sorted([1], zz=1, aa=2, mm=3))\n",
  "print(dict(zip('abcdefghij', range(10))))\nprint({str(i): i for i in range(30)})\nprint({i % 7 for i in range(50)})\n",
  "on_change(input.red, lambda c: print('chg', c))\non_signal(input.red.A, print)\n"
    .. "on_any('signal-B', 'signal-A', 'signal-C', print)\nw = wait_change(input.green)\nprint('w', w)\nwait(4)\nhalt()\n",
  "output.green = {'Z': 1, 'A': 2, 'M': 3, 'iron-plate': 4}\nprint(output.green, output)\n"
    .. "print(f'{output.green}', str(input), repr(input.red))\n",
}

local function determinism_probe()
  local out = {}
  for i, src in ipairs(DETERMINISM_PROGRAMS) do
    local prog, err = compiler.compile(src, resolve)
    if not prog then
      out[#out + 1] = i .. " compile error " .. err
      goto continue
    end
    local vm = vm_mod.new(prog)
    local host = sorted_host({ red = { ["virtual:signal-A"] = 1, ["virtual:signal-B"] = 2, ["item:iron-plate"] = 3,
      ["fluid:water"] = 4, ["virtual:signal-Z"] = 5 }, green = { ["virtual:signal-C"] = 6, ["item:copper-plate"] = 7 } })
    host.rng_salt = function() return 1234 end
    for t = 0, 12 do
      host.now = t
      if t == 3 then host.red["virtual:signal-A"] = 9; host.green["item:copper-plate"] = 1 end
      if t == 5 then host.red["virtual:signal-C"] = 2; host.red["virtual:signal-B"] = nil end
      vm_mod.wake(vm, t, host, 10000)
      if vm.status == "running" then vm_mod.run(vm, host, 10000) end
      if vm.status == "halted" or vm.status == "error" then break end
    end
    out[#out + 1] = i .. " " .. tostring(vm.status) .. " " .. tostring(vm.error)
    for _, line in ipairs(vm.log) do out[#out + 1] = "  " .. line end
    out[#out + 1] = "  outputs " .. canon(vm.outputs)
    local names = {}
    for j, n in ipairs(vm.var_names) do names[#names + 1] = n .. "=" .. V.repr(vm.vars[j] == nil and V.none() or vm.vars[j]) end
    out[#out + 1] = "  vars " .. table.concat(names, " ")
    ::continue::
  end
  return table.concat(out, "\n")
end

if arg and arg[1] == "--determinism-probe" then
  io.write(determinism_probe())
  os.exit(0)
end

test("determinism: programs give the same state in a fresh Lua process", function()
  local here = determinism_probe()
  -- a second run in this process agrees with the first
  eq(determinism_probe(), here, "second run in-process:")
  -- the interpreter is the lowest index: options such as -e or -l (a coverage tool) come after it
  local at = 0
  while arg and arg[at - 1] do at = at - 1 end
  local lua = at < 0 and arg[at]
  if not lua then return end -- (embedded: no interpreter to start)
  for attempt = 1, 3 do
    -- churn the heap first so tables and strings land at other addresses
    local p = assert(io.popen(string.format("%s -e \"local t={} for i=1,%d do t[i]=tostring(i)..'x' end\" tests/run.lua --determinism-probe",
      lua, attempt * 5000)))
    local there = p:read("*a")
    p:close()
    if there ~= here then
      local a, b = {}, {}
      for l in (here .. "\n"):gmatch("([^\n]*)\n") do a[#a + 1] = l end
      for l in (there .. "\n"):gmatch("([^\n]*)\n") do b[#b + 1] = l end
      for i = 1, math.max(#a, #b) do
        if a[i] ~= b[i] then
          error(string.format("differs from a fresh process at line %d:\n  here:  %s\n  there: %s", i,
            tostring(a[i]), tostring(b[i])), 0)
        end
      end
    end
  end
end)

-- Rebuild a table with its keys inserted in a different order, as a save/load may. Like
-- Factorio's save, a table reached twice stays one table.
local function reload(v, rev, memo)
  if type(v) ~= "table" then return v end
  memo = memo or {}
  if memo[v] then return memo[v] end
  assert(getmetatable(v) == nil, "VM state has a metatable, which a save drops")
  local keys = {}
  for k in pairs(v) do
    local tk = type(k)
    assert(tk == "string" or tk == "number" or tk == "boolean", "VM state has a " .. tk .. " key")
    keys[#keys + 1] = k
  end
  table.sort(keys, function(a, b)
    if type(a) ~= type(b) then return type(a) < type(b) end
    if rev then return a > b end
    return a < b
  end)
  local t = {}
  memo[v] = t
  for _, k in ipairs(keys) do
    local x = v[k]
    local tx = type(x)
    assert(tx ~= "function" and tx ~= "userdata" and tx ~= "thread", "VM state holds a " .. tx .. " at " .. tostring(k))
    t[k] = reload(x, rev, memo)
  end
  return t
end

test("determinism: saving and loading every tick changes nothing", function()
  local src = table.concat({
    "seen = {}",
    "total = 0",
    "def on_a(sig, v):",
    "    global total",
    "    total += v",
    "    seen[str(tick())] = v",
    "on_signal(input.red.A, on_a)",
    "r = ref(input.red.B)",
    "o = ref(output.green)",
    "random.seed(11)",
    "def work(n):",
    "    acc = []",
    "    for i in range(n):",
    "        acc.append((i, random.randint(0, 9), r * 2))",
    "        o.X = len(acc)",
    "        if i % 4 == 0: wait()",
    "    return acc",
    "res = work(25)",
    "s = {x[1] for x in res}",
    "d = {str(k): v for k, v, _ in res}",
    "wait_gt('signal-C', 0)",
    "output.red = input.red * 2",
    "print(total, sorted(s), len(d), sum([x[2] for x in res]), seen)",
    "halt()",
  }, "\n")
  local function drive(roundtrip)
    local vm = vm_mod.new(assert(compiler.compile(src, resolve)))
    local host = sorted_host()
    host.rng_salt = function() return 99 end
    for t = 0, 80 do
      host.now = t
      host.red["virtual:signal-A"] = (t % 5 == 0) and t or nil
      host.red["virtual:signal-B"] = t
      host.red["virtual:signal-C"] = t >= 40 and 1 or nil
      vm_mod.wake(vm, t, host, 37)
      if vm.status == "running" then vm_mod.run(vm, host, 37) end
      if roundtrip then vm = reload(vm, t % 2 == 0) end
      if vm.status == "halted" or vm.status == "error" then break end
    end
    return vm
  end
  local plain, saved = drive(false), drive(true)
  eq(plain.status, "halted", plain.error)
  eq(canon(saved), canon(plain))
  assert(#plain.log > 0 and plain.log[#plain.log]:find("%[%d+%] %d+ %["), plain.log[#plain.log])
end)

-- The in-game test board (tests/ingame) and the examples must compile with the current compiler.
local function py_files(dir)
  local windows = package.config:sub(1, 1) == "\\"
  local p = io.popen(windows and ("dir /b " .. dir:gsub("/", "\\")) or ("ls " .. dir))
  local names = {}
  for line in p:lines() do
    if line:match("%.py$") then names[#names + 1] = dir .. "/" .. line end
  end
  p:close()
  table.sort(names)
  return names
end

local function read_file(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("*a"):gsub("\r\n", "\n")
  f:close()
  return s
end

test("in-game board: the programs that need no wires pass", function()
  for _, name in ipairs({ "01_values", "02_", "03_builtins", "09_imports", "12_" }) do
    local path
    for _, p in ipairs(py_files("tests/ingame")) do
      if p:find("/" .. name, 1, true) then path = p end
    end
    assert(path, name)
    local lib = {}
    for _, p in ipairs(py_files("tests/ingame/lib")) do lib[p:match("([^/]+)%.py$")] = read_file(p) end
    local prog = assert(compiler.compile(read_file(path), resolve, { modules = function(n) return lib[n] end,
      quality_level = function(q) return QUALITY_LEVELS[q] end }))
    local vm, host = vm_mod.new(prog), make_host()
    for t = 0, 5000 do
      host.now = t
      vm_mod.wake(vm, t, host)
      if vm.status == "running" then vm_mod.run(vm, host, 1000) end
      if vm.status == "halted" or vm.status == "error" then break end
    end
    local said = path .. ": " .. tostring(vm.error) .. "\n" .. lines(vm)
    eq(vm.status, "halted", said)
    eq(vm.outputs.red["virtual:signal-green@normal"], 1, said)
    eq(vm.outputs.red["virtual:signal-red@normal"], nil, said)
    assert(("\n" .. lines(vm)):find("\nPASS"), said)
  end
end)

test("in-game board and examples: every program compiles", function()
  local tests = {}
  for _, path in ipairs(py_files("tests/ingame")) do
    if path:match("/%d%d_[^/]+$") then tests[#tests + 1] = path end
  end
  assert(#tests > 0, "no test programs found in tests/ingame")
  local lib = {}
  for _, path in ipairs(py_files("tests/ingame/lib")) do
    lib[path:match("([^/]+)%.py$")] = read_file(path)
  end
  local opts = { modules = function(name) return lib[name] end,
                 quality_level = function(q) return QUALITY_LEVELS[q] end }
  local sources = {}
  for _, path in ipairs(tests) do sources[path] = read_file(path) end
  for _, path in ipairs(py_files("tests/ingame/helpers")) do sources[path] = read_file(path) end
  for _, path in ipairs(py_files("examples")) do sources[path] = read_file(path) end
  sources["tests/ingame/summary.py"] = read_file("tests/ingame/summary.py"):gsub("{tests}", tostring(#tests))
  local n = 0
  for path, src in pairs(sources) do
    local prog, e = compiler.compile(src, resolve, opts)
    assert(prog, path .. ": " .. tostring(e))
    n = n + 1
  end
  assert(n >= #tests + 3, "only " .. n .. " programs compiled")
end)

-- More tests, in files of their own ---------------------------------------------------------

local T = { test = test, eq = eq, run = run, show = show, gshow = gshow, lines = lines, compile_err = compile_err,
  make_host = make_host, resolve = resolve, quality_level = function(q) return QUALITY_LEVELS[q] end, limited = limited,
  py_files = py_files, compiled = compiled, World = dofile("tests/world.lua") }
-- ("releases" is last: it runs every program the other tests have compiled)
for _, name in ipairs({ "frozen", "language", "optimizer", "game", "releases" }) do
  assert(loadfile("tests/" .. name .. ".lua"))(T)
end

print(string.format("%d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
