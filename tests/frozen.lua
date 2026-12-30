-- Promises that must not change: names, limits, and what saves, blueprints and other mods refer to.
-- A failure here means players' programs or saves break. Don't change the lists to make a test pass:
-- ask first (AGENTS.md, Golden Rule). Run by tests/run.lua.
local T = ...
local test, eq, run, gshow = T.test, T.eq, T.run, T.gshow
local compiler = require("script.compiler")
local World = T.World

local function words(s)
  local t = {}
  for w in s:gmatch("%S+") do t[#t + 1] = w end
  return t
end

-- Names ----------------------------------------------------------------------------------------------

-- The names a program can't use for its own variables. This list has been the same since 1.0.0 and must
-- never grow: a program that uses the new name as a variable would stop compiling. New builtins and
-- keywords have to be soft: a program's own name hides them (SOFT and CALL_FORMS in script/compiler.lua).
local HARD = [[
  False None True abs all and any as assert async await bool break class clear cls continue def del dict
  divmod elif else enumerate except finally float for format from global halt help if import in input int is
  lambda len list math max min nonlocal not or pass pow print raise range repr return reversed round set
  sorted str sum tick try tuple type wait wait_any wait_change wait_empty wait_eq wait_gt wait_lt wait_neq
  wait_nonempty wait_power wait_signal wait_until while with yield zip ]]

-- Later builtins that are functions or signal constants can't be the name of a whole module. This list
-- must not grow either: `import NAME` of a player's own program would stop compiling.
local NO_MODULE = {}
for _, name in ipairs(words([[ ref breakpoint random quality_of unhook on_change on_signal on_lt on_gt on_eq on_neq
  on_any on_power on_empty on_nonempty ANY_SIGNAL EVERY_SIGNAL ]])) do NO_MODULE[name] = true end

test("names: no new name is taken from programs", function()
  local hard = {}
  for _, name in ipairs(words(HARD)) do hard[name] = true end
  -- every word in the code is tried, so a builtin or keyword can't be added without this seeing it
  local tried = {}
  for _, file in ipairs({ "lexer", "parser", "compiler", "builtins", "values", "vm", "help" }) do
    for name in World.read_file("script/" .. file .. ".lua"):gmatch("[%a_][%w_]*") do tried[name] = true end
  end
  local n = 0
  local opts = { modules = function() return "v = 1\n" end, unrecorded = true }
  for _, name in ipairs(World.sorted_keys(tried)) do
    n = n + 1
    if not hard[name] then
      for i, src in ipairs({ "NAME = 1\n", "def zz(NAME):\n    return NAME\n", "def NAME(zz):\n    return zz\n",
        "from m import v as NAME\n", "import NAME\nzz = NAME.v\n" }) do
        -- (output = 1 sets an output, and `import shared.x` is how the Shared library is imported)
        local own = not (i == 5 and NO_MODULE[name]) and not (i > 1 and name == "output")
          and not (i == 5 and name == "shared")
        if own and not compiler.compile((src:gsub("NAME", name)), T.resolve, opts) then
          error("programs with\n" .. src:gsub("NAME", name) .. "no longer compile. '" .. name .. "' has to be a soft name", 0)
        end
      end
    end
  end
  assert(n > 1500, n)
end)

-- Names that became builtins after 1.0.0, and names with a meaning only in some places.
local SOFT = [[ ref breakpoint random shared quality_of unhook on_change on_signal on_lt on_gt on_eq on_neq on_any
  on_power on_empty on_nonempty wait_lte wait_gte on_lte on_gte display on_timer red green output ANY_SIGNAL EVERY_SIGNAL match case self timeout wire key ]]

test("names: later builtins can still be a program's own names, everywhere", function()
  for _, name in ipairs(words(SOFT)) do
    if name ~= "output" then
      local vm = run((([==[
NAME = 5
a = NAME + 1
def f(NAME, k=2):
    NAME += k
    return NAME
b = f(10) + f(NAME=1)
def g():
    NAME = 7
    return [NAME for NAME in [NAME, 8]]
c = g()
for NAME in range(3):
    pass
d = NAME
e = (lambda NAME: NAME * 2)(4)
h = [NAME for NAME in "ab"]
NAME, i = 1, 2
def j():
    global NAME
    NAME = 9
j()
i = NAME
]==]):gsub("NAME", name)))
      eq(vm.status, "halted", name .. ": " .. tostring(vm.error))
      eq(gshow(vm, "a") .. gshow(vm, "b") .. gshow(vm, "c") .. gshow(vm, "d") .. gshow(vm, "e") .. gshow(vm, "h")
        .. gshow(vm, "i"), "615[7, 8]28['a', 'b']9", name)
      vm = run((("def NAME(x):\n    return x + 1\ny = NAME(1)\n"):gsub("NAME", name)))
      eq(vm.status == "halted" and gshow(vm, "y"), "2", "def " .. name .. ": " .. tostring(vm.error))
      -- as the name of an import
      local modules = function(m) return m == "m" and "v = 3\ndef f():\n    return 4\n" or nil end
      for i, src in ipairs({ "from m import v as NAME, f\nx = NAME + f()\n", "import m as NAME\nx = NAME.v + NAME.f()\n" }) do
        if i == 2 and NO_MODULE[name] then break end
        local prog, e = compiler.compile((src:gsub("NAME", name)), T.resolve, { modules = modules })
        assert(prog, name .. ": " .. tostring(e))
      end
    end
  end
end)

test("names: every builtin, constant and method there was still exists", function()
  local ok = [==[ abs(1) all([1]) any([1]) bool(1) dict() divmod(7,2) enumerate([1]) float(1) format(1) int(1) len([1])
    list([1]) max(1,2) min(1,2) pow(2,3) print(1) range(3) repr(1) reversed([1]) round(1.5) set([1]) sorted([1])
    str(1) sum([1]) tick() tuple([1]) type(1) zip([1],[2]) cls() quality_of("A") unhook() ref(input) ref(input.red.A)
    math.sqrt(4) math.sin(1) math.cos(1) math.tan(1) math.asin(1) math.acos(1) math.atan(1) math.atan2(1,2) math.exp(1)
    math.log(2) math.log(8,2) math.log2(8) math.log10(10) math.fabs(1) math.hypot(3,4) math.degrees(1) math.radians(1)
    math.isnan(1) math.isinf(1) math.isclose(1,1) math.gcd(4,6) math.floor(1.5) math.ceil(1.5) math.trunc(1.5)
    math.pi math.e math.tau math.inf math.nan ANY_SIGNAL EVERY_SIGNAL
    random.randint(1,2) random.random() random.uniform(1,2) random.choice([1]) random.shuffle([1]) random.seed(1) random.seed()
    [1].append(2) [1].extend([2]) [1].insert(0,2) [1].pop() [1].pop(0) [1].remove(1) [1].index(1) [1].index(1,0,1)
    [1].count(1) [1].sort(key=abs,reverse=True) [1].reverse() [1].clear() [1].copy() (1,).index(1) (1,).count(1)
    {1:2}.get(1) {1:2}.get(3,4) {1:2}.keys() {1:2}.values() {1:2}.items() {1:2}.pop(1) {1:2}.pop(3,4) {1:2}.setdefault(1)
    {1:2}.setdefault(3,4) {1:2}.update({3:4},a=1) {1:2}.clear() {1:2}.copy()
    {1}.add(2) {1}.remove(1) {1}.discard(1) {1}.pop() {1}.clear() {1}.copy() {1}.union([2]) {1}.intersection([1]) {1}.difference([1])
    "a".upper() "a".lower() "a".strip() "a".strip("a") "a".split() "a".split(sep="a",maxsplit=1) "a".join(["b"]) "a".find("a",0,1)
    "a".index("a") "a".count("a") "a".startswith("a") "a".endswith(("a","b")) "a".replace("a","b",count=1) "{}".format(1)
    input.items() input.red.keys() input.values() input.get("A") input.get("A",1) input.quality("normal") input.quality(">=","rare")
    output.set("A",1) output.red.set("A",1) wait() wait(1) wait_change(timeout=1) wait_signal("A",timeout=1) wait_lt("A",5,timeout=1)
    wait_gt("A",5,timeout=1) wait_eq("A",5,timeout=1) wait_neq("A",5,timeout=1) wait_any("A","B",timeout=1) wait_power(timeout=1)
    wait_empty(timeout=1) wait_nonempty(timeout=1) wait_until(tick,timeout=1) wait_gt("A",5,input.red,timeout=1)
    wait_gt("A",5,wire=input.green,timeout=1) wait_until(lambda:1) on_change(print) on_signal("A",print) on_lt("A",5,print)
    on_gt("A",5,print) on_eq("A",5,print) on_neq("A",5,print) on_any("A","B",print) on_power(cls) on_empty(cls) on_nonempty(print)
    on_gt("A",5,print,wire=input.red) wait_lte("A",5,timeout=1) wait_gte("A",5,input.red,timeout=1)
    on_lte("A",5,print) on_gte("A",5,print,wire=input.red) display(1,"a",sep="-",world=False,tag=True) display()
    on_timer(5,print) ]==]
  local n = 0
  for _, call in ipairs(words(ok)) do
    local vm = run("x = " .. call .. "\nunhook()\n", { ticks = 20 })
    eq(vm.status, "halted", call .. ": " .. tostring(vm.error))
    n = n + 1
  end
  for _, line in ipairs({ "halt()", "clear(output)", "clear(output.red)", "help()", "help(wait)", "breakpoint()" }) do
    local vm = run(line .. "\n")
    eq(vm.error, nil, line)
  end
  assert(n > 150, n)
end)

-- Limits ------------------------------------------------------------------------------------------------

test("limits: each one is where the documentation says, exactly", function()
  local LONG = "over 100,000"
  -- { a program for size n, the largest n that works, the error of n + 1 }
  local table_of = {
    { "call depth", 200, "maximum recursion depth", function(n)
      return "def f(n):\n    return 0 if n == 1 else f(n - 1)\nf(" .. n .. ")\n" end },
    { "arguments", 32, "too many arguments", function(n) return "x = max(" .. ("1,"):rep(n):sub(1, -2) .. ")\n" end },
    { "lines", 5000, "over 5000 lines", function(n) return ("\n"):rep(n - 1) .. "x = 1" end },
    { "source", 65536, "over 65536 characters", function(n) return "x = 1" .. ("#"):rep(n - 5) end },
    { "handlers", 100, "too many event handlers", function(n)
      return "for i in range(" .. n .. "):\n    on_gt('A', 1, print)\nhalt()\n" end },
    { "nested lists to compare", 100, "maximum nesting depth", function(n)
      return "a = []\nb = []\nfor i in range(" .. n .. "):\n    a = [a]\n    b = [b]\nc = a == b\n" end },
    { "nested tuples as a key", 99, "nested too deeply", function(n)
      return "a = (1,)\nfor i in range(" .. n .. "):\n    a = (a,)\nd = {a: 1}\n" end },
    { "brackets in brackets", 32, "nested too deeply", function(n) return "x = " .. ("("):rep(n) .. "1" .. (")"):rep(n) .. "\n" end },
    { "signs in a row", 97, "nested too deeply", function(n) return "x = " .. ("-"):rep(n) .. "1\n" end },
    { "a list", 100000, LONG, function(n) return "a = [0] * " .. n .. "\n" end },
    { "append", 99999, LONG, function(n) return "a = [0] * " .. n .. "\na.append(1)\n" end },
    { "insert", 99999, LONG, function(n) return "a = [0] * " .. n .. "\na.insert(5, 1)\n" end },
    { "extend", 50000, LONG, function(n) return "a = [0] * 50000\na.extend([1] * " .. n .. ")\n" end },
    { "list + list", 50000, LONG, function(n) return "a = [0] * 50000\nb = a + [1] * " .. n .. "\n" end },
    { "list += list", 50000, LONG, function(n) return "a = [0] * 50000\na += [1] * " .. n .. "\n" end },
    { "tuple * n", 100000, LONG, function(n) return "a = (0,) * " .. n .. "\n" end },
    { "list(range())", 100000, "too large", function(n) return "a = list(range(" .. n .. "))\n" end },
    { "sum of lists", 50000, LONG, function(n) return "a = sum([[0] * 50000, [0] * " .. n .. "], [])\n" end },
    { "a string", 100000, LONG, function(n) return "a = 'x' * " .. n .. "\n" end },
    { "string + string", 50000, LONG, function(n) return "a = 'x' * 50000\nb = a + 'y' * " .. n .. "\n" end },
    { "join", 49999, LONG, function(n) return "a = '-'.join(['x' * 50000, 'y' * " .. n .. "])\n" end },
    { "replace", 50000, LONG, function(n) return "a = ('x' * " .. n .. ").replace('x', 'yy')\n" end },
    { "f-string", 50000, LONG, function(n) return "a = 'x' * 50000\nb = f'{a}{\"y\" * " .. n .. "}'\n" end },
    { "format width", 200, "width or precision", function(n) return "a = format(1, '" .. n .. "')\n" end },
    { "format precision", 50, "width or precision", function(n) return "a = format(1.0, '." .. n .. "f')\n" end },
    { "an int", 4294967295, "integer literal too large", function(n) return "a = " .. string.format("%d", n) .. "\n" end },
    { "a shift", 31, "shift count", function(n) return "a = 1 << " .. n .. "\n" end },
    { "work in one step", 498, "operation too large", function(n)
      return "a = [[0] * 500] * " .. n .. "\nb = [[0] * 500] * " .. n .. "\nc = a == b\n" end },
  }
  for _, l in ipairs(table_of) do
    local function result(n)
      local prog, e = compiler.compile(l[4](n), T.resolve)
      if not prog then return e end
      return run(l[4](n), { ticks = 20 }).error
    end
    eq(result(l[2]), nil, l[1] .. " of " .. l[2] .. " has to work:")
    local e = result(l[2] + 1)
    assert(e and e:find(l[3], 1, true), l[1] .. " of " .. (l[2] + 1) .. " has to be an error, got " .. tostring(e))
  end
end)

test("limits: a program can hold 1,000,000 items, and compile to 500,000 instructions", function()
  -- (one big budget: the memory is counted once, at the end of it, with all the rows there)
  local function hold(n)
    return run("rows = [[0] * 9900 for _ in range(" .. n .. ")]\nfor i in range(12000): pass\nwait(5)\n", { budget = 1e8 })
  end
  eq(hold(100).error, nil, "990,000 items")
  local vm = hold(102)
  assert(vm.error and vm.error:find("out of memory"), "1,010,000 items: " .. tostring(vm.error))
  -- (defaults are compiled into every call, which is how a program within 65,536 characters gets this long)
  local function size(calls)
    local row = ("1,"):rep(1000)
    return compiler.compile("def f(x=[" .. row .. "]):\n    return x\n" .. ("f()\n"):rep(calls), T.resolve)
  end
  local prog, e = size(400)
  assert(prog, e)
  assert(#prog.code > 400000 and #prog.code <= 500000, #prog.code)
  prog, e = size(520)
  eq(prog, nil)
  assert(e:find("over 500,000 instructions", 1, true), e)
end)

test("limits: the library, the console and names", function()
  local w = World.new()
  local lib = w.library
  local shelf = lib.private(1)
  assert(lib.save(shelf, ("n"):rep(40), "", "P", 0))
  eq(lib.save(shelf, ("n"):rep(41), "", "P", 0), nil)
  for i = 2, 500 do assert(lib.save(shelf, "p" .. i, "", "P", 0), i) end
  local ok, e = lib.save(shelf, "one more", "", "P", 0)
  eq(ok, nil)
  eq(e[1], "macroprocessor.lib-err-full")
  assert(lib.save(shelf, "p2", "changed", "P", 0), "a full library still saves over a program")
  local vm = run("for i in range(300): print(i)\nprint('x' * 5000)\n")
  eq(#vm.log, 200)
  assert(#vm.log[200] >= 2000 and #vm.log[200] <= 2020, #vm.log[200])
end)

-- What saves, blueprints, settings and other mods refer to by name -----------------------------------------

local function data_stage(files)
  local raw = setmetatable({}, { __index = function(t, k) t[k] = {} return t[k] end })
  local util = { empty_sprite = function() return {} end, draw_as_glow = function(x) return x end,
    by_pixel = function(x, y) return { x / 32, y / 32 } end }
  local function combinator(kind) return { type = kind, sprites = {}, activity_led_sprites = {}, screen_light_offsets = {},
    activity_led_light_offsets = {}, input_connection_points = {}, output_connection_points = {}, active_energy_usage = "1kW" } end
  raw["arithmetic-combinator"]["arithmetic-combinator"] = combinator("arithmetic-combinator")
  raw["constant-combinator"]["constant-combinator"] = combinator("constant-combinator")
  raw.technology["circuit-network"] = { effects = {} }
  raw["gui-style"].default = {}
  local function deepcopy(x)
    if type(x) ~= "table" then return x end
    local r = {}
    for k, v in pairs(x) do r[k] = deepcopy(v) end
    return r
  end
  local env = World.lua_globals()
  env.data = { raw = raw, extend = function(_, list) for _, p in ipairs(list) do raw[p.type][p.name] = p end end }
  env.table = setmetatable({ deepcopy = deepcopy }, { __index = table }) -- (the game adds deepcopy to table here)
  local loaded = { util = util }
  env.require = function(name)
    if loaded[name] == nil then
      local path = name:gsub("%.", "/") .. ".lua"
      loaded[name] = assert(load(World.read_file(path), "@" .. path, "t", env))() or true
    end
    return loaded[name]
  end
  for _, f in ipairs(files) do assert(load(World.read_file(f), "@" .. f, "t", env))() end
  return raw
end

test("frozen: prototype names, and how the processor is made and unlocked", function()
  local raw = data_stage({ "data.lua", "data-updates.lua" })
  local main = raw["arithmetic-combinator"]["macroprocessor"]
  assert(main, "the entity")
  eq(main.minable.result, "macroprocessor")
  assert(raw["constant-combinator"]["macroprocessor-output"], "the hidden output")
  eq(raw["constant-combinator"]["macroprocessor-output"].minable, nil)
  local item = raw.item["macroprocessor"]
  eq(item.place_result, "macroprocessor")
  local recipe = raw.recipe["macroprocessor"]
  eq(#recipe.results, 1)
  eq(recipe.results[1].name .. recipe.results[1].amount, "macroprocessor1")
  local effect = raw.technology["circuit-network"].effects[1]
  eq(effect and effect.type .. " " .. effect.recipe, "unlock-recipe macroprocessor")
  for _, kind in ipairs({ "run", "pause", "stop", "reset" }) do
    assert(raw["virtual-signal"]["macroprocessor-" .. kind], kind)
  end
end)

test("frozen: settings keep their names, kinds, defaults and ranges", function()
  local raw = data_stage({ "settings.lua" })
  local got = {}
  for kind, list in pairs(raw) do
    for name, s in pairs(list) do
      if s.setting_type then
        got[#got + 1] = table.concat({ name, kind, s.setting_type, tostring(s.default_value), tostring(s.minimum_value),
          tostring(s.maximum_value), table.concat(s.allowed_values or {}, "/") }, " ")
      end
    end
  end
  table.sort(got)
  eq(table.concat(got, "\n"), [[
macroprocessor-alert-sound bool-setting runtime-per-user true nil nil ]] .. [[

macroprocessor-alerts bool-setting runtime-per-user true nil nil ]] .. [[

macroprocessor-console-time string-setting runtime-per-user game-time nil nil game-time/ticks
macroprocessor-editor-assist bool-setting runtime-per-user true nil nil ]] .. [[

macroprocessor-indent-width int-setting runtime-per-user 4 1 8 ]] .. [[

macroprocessor-instructions-per-tick int-setting runtime-global 32 1 1000 ]] .. [[

macroprocessor-shared-admins-only bool-setting runtime-global false nil nil ]])
end)

test("frozen: storage, blueprint tags, the remote interface and the command keep their names", function()
  local w = World.new()
  eq(table.concat(World.sorted_keys(w.remotes), " "), "macroprocessor")
  eq(table.concat(World.sorted_keys(w.remotes.macroprocessor), " "), "console get_state pause resume set_source stop")
  eq(table.concat(World.sorted_keys(w.commands), " "), "macroprocessor-stats")
  local p, e = w.build({ player = 1, tags = { macroprocessor_source = "import m\nimport shared.s\nwait(100)\n",
    macroprocessor_imports = { m = "", ["shared.s"] = "" }, macroprocessor_library = "prog", macroprocessor_stopped = true } })
  w.library.save(w.library.private(1), "x", "", "P1", 0)
  w.library.save(w.library.shared(1), "x", "", "P1", 0)
  eq(p.vm.stopped, true)
  -- a save has these: other names would lose what the players have
  for _, k in ipairs({ "processors", "by_registration", "open_guis", "import_texts", "library", "private_library" }) do
    assert(w.storage[k], "storage." .. k)
  end
  for _, k in ipairs({ "entity", "out_red", "out_green", "source", "vm", "import_ids", "import_owner", "lib_name" }) do
    assert(p[k] ~= nil, "processor." .. k)
  end
  -- the blueprint of it has the same tags
  local tags = {}
  w.raise("on_player_setup_blueprint", { player_index = 1, mapping = { get = function() return { e } end },
    stack = { set_blueprint_entity_tag = function(_, k, v) tags[k] = v end } })
  eq(table.concat(World.sorted_keys(tags), " "),
    "macroprocessor_imports macroprocessor_library macroprocessor_source macroprocessor_stopped")
end)

test("frozen: a program's bytecode version", function()
  -- Another version restarts every running program of every player.
  eq(compiler.VERSION, 4)
end)
