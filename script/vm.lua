-- Stack VM for compiled Macroprocessor programs. All state lives in a plain
-- table (storage-safe); nothing is kept in upvalues between calls.
--
-- host = {
--   read = function(wire, SignalID) -> int            -- wire: "red" | "green" | "both"
--   read_all = function(wire) -> array of {signal = SignalID, count = int} | nil
--   resolve = function(name) -> key, SignalID  or  nil, error   (signal name at runtime)
--   signal_name = function(key, SignalID) -> string     (optional; name shown to programs)
--   quality_level = function(name) -> int | nil         (a quality's level; nil if there is none)
--   tick = function() -> int
-- }
--
-- Values: see script/values.lua. Outputs: vm.outputs.red / .green = {signal key -> int}.
-- vm.display, vm.display_map: the text that display() shows above the processor and on the map (nil: none).

local int32 = require("script.int32")
local V = require("script.values")
local builtins = require("script.builtins")
local cut = require("script.text").cut

local M = {}

M.LOG_LINES = 200
M.MAX_DEPTH = 200
M.MAX_HANDLERS = 100 -- event handlers per processor (spec 6.2)
-- Builtins added after 1.1.0 that a program may also use as its own global name
-- (see compiler SOFT): until the program assigns it, the name is still the builtin.
M.SOFT_BUILTINS = { unhook = true, quality_of = true, display = true }

local floor = math.floor
local typename = V.typename
local truthy = V.truthy

function M.new(program)
  return {
    version = program.version,
    code = program.code,
    lines = program.lines,
    consts = program.consts,
    var_names = program.var_names,
    functions = program.functions or {},
    whole_waits = program.whole_waits,
    main_end = program.main_end, -- pc of the HALT that ends the main program
    id = program.id, -- of the code before script/optimizer.lua, and where in it each instruction is from
    origin = program.origin, -- (no id: a program from before the optimizer, or the console's)
    refs = program.uses_refs, -- the program uses ref(): builtins get references' values
    modules = program.modules, -- imported programs, for M.line_text (script/compiler.lua, link)
    pc = 1,
    stack = {},
    sp = 0,
    vars = {},
    frames = {},
    wake_tick = nil,
    outputs = { red = {}, green = {} }, -- per output wire: signal key -> value (non-zero only)
    out_signals = {},  -- signal key -> SignalID (for every key on either wire)
    dirty = true,
    status = "running",
    error = nil,
    log = {},
    debt = 0,
  }
end

-- Console lines. lines.seq counts every line ever added and lines.clears
-- every cls(), so the GUI can tell when its text box is out of date.
M.MAX_LINE = 2000 -- console lines are cut at this many characters

function M.append(log, line)
  if #line > M.MAX_LINE then line = line:sub(1, M.MAX_LINE) .. "..." end
  log.open = nil
  log[#log + 1] = line
  log.seq = (log.seq or 0) + 1
  while #log > M.LOG_LINES do table.remove(log, 1) end
end

function M.clear_log(log)
  for i = #log, 1, -1 do log[i] = nil end
  log.clears = (log.clears or 0) + 1
end

function M.log(vm, line)
  M.append(vm.log, line)
end

-- Console line prefix: STAMP and the game tick, as "\2[1234]". The console
-- shows it per player as game time or ticks (show_line), so the marker tells
-- a stamp from printed text that happens to start with "[123]".
M.STAMP = "\2"
function M.stamp(tick)
  return M.STAMP .. "[" .. tick .. "]"
end

-- The marker bytes start only the lines the mod writes: help() headings ("\1",
-- see script/help.lua) and stamps. Text a program prints can't start with one.
function M.plain(text)
  return (text:gsub("^[\1\2]+", ""))
end

-- Elapsed game time at 60 ticks per second: "[HH:MM:SS]", hours unbounded.
function M.game_time(tick)
  if not (tick >= 0 and tick < 2 ^ 53) then tick = 0 end -- string.format("%d") refuses huge numbers
  local s = math.floor(tick / 60)
  return string.format("[%02d:%02d:%02d]", math.floor(s / 3600), math.floor(s / 60) % 60, s % 60)
end

-- Consoles saved by older versions have "[1234] ..." lines without the marker.
function M.mark_old_stamps(log)
  for i = 1, #log do
    if log[i]:match("^%[%d+%] ") then log[i] = M.STAMP .. log[i] end
  end
end

-- A console line as shown: the stamp as game time ("game-time") or ticks.
function M.show_line(line, mode)
  if line:sub(1, 1) ~= M.STAMP then return line end
  if mode == "ticks" then return line:sub(2) end
  local tick, rest = line:match("^\2%[(%d+)%](.*)$")
  if not tick or #tick > 15 then return line:sub(2) end
  return M.game_time(tonumber(tick)) .. rest
end

local function signal_key(sig)
  return (sig.type or "item") .. ":" .. sig.name .. "@" .. (sig.quality or "normal")
end
M.signal_key = signal_key

local function table_size(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n
end

local function copy(t)
  local r = {}
  for k, v in pairs(t) do r[k] = v end
  return r
end

-- While the handlers are checked, whole-wire reads are shared between them: one
-- engine read per wire per tick (see check_handlers). Nothing here is saved.
local caching, all_cache = false, nil

local function read_all(host, wire)
  if caching then
    all_cache = all_cache or {}
    local entries = all_cache[wire]
    if entries == nil then
      entries = host.read_all(wire) or false
      all_cache[wire] = entries
    end
    return entries or nil
  end
  return host.read_all(wire)
end

-- An input wire's values: { [signal key] = value }, without zeros. Also returns the entries
-- they came from and each entry's key, for wire_signals.
local function wire_values(host, wire)
  local entries = read_all(host, wire) or {}
  V.touch(#entries)
  local v, keys = {}, {}
  for i, entry in ipairs(entries) do
    local key = signal_key(entry.signal)
    keys[i] = key
    local value = int32.wrap((v[key] or 0) + entry.count)
    if value == 0 then v[key] = nil else v[key] = value end
  end
  return v, entries, keys
end

-- The signals value of what wire_values returned. Its SignalID tables are most of the work of
-- reading a wire, so a wait builds them only when it fires.
local function wire_signals(v, entries, keys)
  local s = {}
  for i, entry in ipairs(entries) do
    local key, sig = keys[i], entry.signal
    if v[key] then
      s[key] = { type = sig.type or "item", name = sig.name, quality = sig.quality or "normal" }
    end
  end
  return { t = "vec", v = v, s = s }
end

local function vec_read(vm, host, wire)
  if wire == "out_both" or wire == "out_red" or wire == "out_green" then
    V.touch(table_size(vm.out_signals))
  end
  if wire == "out_both" or wire == "out_red" then
    return { t = "vec", v = copy(vm.outputs.red), s = copy(vm.out_signals) }
  elseif wire == "out_green" then
    return { t = "vec", v = copy(vm.outputs.green), s = copy(vm.out_signals) }
  end
  return wire_signals(wire_values(host, wire))
end

-- Set one output signal on one wire table; returns true if it changed.
local function set_out(wire_tbl, key, v)
  local old = wire_tbl[key]
  if v == 0 then
    if old ~= nil then wire_tbl[key] = nil return true end
  elseif old ~= v then
    wire_tbl[key] = v
    return true
  end
  return false
end

local function write_signal(vm, chan, key, sig, v)
  local outs = vm.outputs
  local changed = false
  if chan ~= "green" then changed = set_out(outs.red, key, v) end
  if chan ~= "red" then changed = set_out(outs.green, key, v) or changed end
  if changed then
    vm.dirty = true
    if v ~= 0 then
      vm.out_signals[key] = sig
    elseif outs.red[key] == nil and outs.green[key] == nil then
      vm.out_signals[key] = nil
    end
  end
end

local function rebuild_out_signals(vm, extra)
  local sigs = {}
  for _, w in ipairs({ vm.outputs.red, vm.outputs.green }) do
    for k in pairs(w) do sigs[k] = (extra and extra[k]) or vm.out_signals[k] end
  end
  vm.out_signals = sigs
end

-- index helpers -----------------------------------------------------------

local function seq_index(obj, idx, n)
  if V.is_ref(idx) then idx = V.deref(idx) end
  if not V.intlike(idx) then
    return nil, typename(obj) .. " indices must be integers, not " .. typename(idx)
  end
  local i = V.num(idx)
  if i < 0 then i = i + n end
  if i < 0 or i >= n then return nil, typename(obj) .. " index out of range" end
  return i + 1
end

local function slice_indices(n, lo, hi, step)
  local function int_or_none(x, what)
    if V.is_none(x) then return nil end
    if not V.intlike(x) then return false, "slice " .. what .. " must be an int" end
    return V.num(x)
  end
  local s, e = int_or_none(step, "step")
  if s == false then return nil, e end
  s = s or 1
  if s == 0 then return nil, "slice step cannot be zero" end
  local a, e1 = int_or_none(lo, "start")
  if a == false then return nil, e1 end
  local b, e2 = int_or_none(hi, "stop")
  if b == false then return nil, e2 end
  local function clamp(x, default, low, high)
    if x == nil then return default end
    if x < 0 then x = x + n end
    if x < low then return low end
    if x > high then return high end
    return x
  end
  local idx = {}
  if s > 0 then
    a = clamp(a, 0, 0, n)
    b = clamp(b, n, 0, n)
    local i = a
    while i < b do idx[#idx + 1] = i + 1; i = i + s end
  else
    a = clamp(a, n - 1, -1, n - 1)
    b = clamp(b, -1, -1, n - 1)
    local i = a
    while i > b do idx[#idx + 1] = i + 1; i = i + s end
  end
  return idx
end

local get_item

-- References (ref(), spec 5.3) ------------------------------------------------

-- A reference to the signal `name` (checked now) on a wire.
local function sig_ref(ctx, side, chan, name)
  if type(name) ~= "string" then
    return nil, "signal names are strings, e.g. \"iron-plate\", got " .. typename(name)
  end
  local key, sig = ctx.resolve(name)
  if not key then return nil, sig end
  return { t = "sigref", side = side, chan = chan, key = key, sig = sig }
end

-- w.A / w.red on a wire reference, like input.A / input.red
local function ref_attr(ctx, obj, name)
  if type(obj) == "table" and obj.t == "wireref" then
    if obj.chan == "both" and (name == "red" or name == "green") then
      return { t = "wireref", side = obj.side, chan = name }
    end
    return sig_ref(ctx, obj.side, obj.chan, "virtual:signal-" .. name)
  end
  return nil, "'" .. typename(obj) .. "' object has no attribute '" .. name .. "'"
end

-- x.A on a signals value (a snapshot such as x = input.red, or input * 2): the value of
-- virtual signal-A, like input.A. It has no wires, so x.red and x.green are errors.
local function signals_attr(ctx, obj, name)
  if name == "red" or name == "green" then
    return nil, "a signals value has no ." .. name .. " wire; for the virtual signal, use x[\"signal-"
      .. name .. "\"]"
  end
  local key, e = ctx.resolve("virtual:signal-" .. name)
  if not key then return nil, e end
  return obj.v[key] or 0
end

local function read_only(r)
  return "can't write through " .. V.ref_label(r) .. ": input wires are read-only"
end

-- The live value of a reference: a signals value for a wire, an int for a signal.
local function deref(vm, host, r)
  if r.t == "sigref" then
    if r.side == "output" then
      return (r.chan == "green" and vm.outputs.green or vm.outputs.red)[r.key] or 0
    end
    return host.read(r.chan, r.sig) or 0
  end
  return vec_read(vm, host, r.side == "output" and ("out_" .. r.chan) or r.chan)
end

local function clear_out(vm, chan)
  local outs = vm.outputs
  if chan ~= "green" and next(outs.red) ~= nil then outs.red = {}; vm.dirty = true end
  if chan ~= "red" and next(outs.green) ~= nil then outs.green = {}; vm.dirty = true end
  rebuild_out_signals(vm)
end

-- Methods of references: w.set(name, v), w.set((name, v)), w.clear(), s.set(v); the rest act on the value.
local function ref_method(ctx, obj, name, args, nargs, kw)
  local vm = ctx.vm
  if name == "set" then
    if kw and next(kw) then return nil, "set() takes no keyword arguments" end
    if obj.side ~= "output" then return nil, read_only(obj) end
    local r, sig, value = obj, args[1], args[2]
    if obj.t == "wireref" then
      if nargs == 1 then
        -- one (name, value) pair, as the waits and min(wire) give
        local t = typename(sig)
        if (t ~= "tuple" and t ~= "list") or sig.n ~= 2 then
          return nil, "set() takes a signal name and a value, or one (name, value) pair, got "
            .. ((t == "tuple" or t == "list") and ("a " .. t .. " of " .. sig.n) or t)
        end
        sig, value = sig[1], sig[2]
      elseif nargs ~= 2 then
        return nil, "set() takes a signal name and a value, e.g. w.set(\"E\", 1)"
      end
      local e
      r, e = sig_ref(ctx, obj.side, obj.chan, sig)
      if not r then return nil, e end
    else
      if nargs ~= 1 then return nil, "set() takes a value, e.g. s.set(1)" end
      value = args[1]
    end
    local v, e = V.to_signal_int(value)
    if v == nil then return nil, e end
    write_signal(vm, r.chan, r.key, r.sig, v)
    return V.none()
  end
  if name == "clear" and obj.t == "wireref" then
    if nargs > 0 or (kw and next(kw)) then return nil, "clear() takes no arguments" end
    if obj.side ~= "output" then return nil, "only output can be cleared: clear(output), clear(output.red)" end
    clear_out(vm, obj.chan)
    return V.none()
  end
  return builtins.call_method(ctx, deref(vm, ctx.host, obj), name, args, nargs, kw)
end

get_item = function(ctx, obj, idx)
  local t = typename(obj)
  if t == "list" or t == "tuple" then
    local i, e = seq_index(obj, idx, obj.n)
    if not i then return nil, e end
    return obj[i]
  elseif t == "str" then
    local i, e = seq_index(obj, idx, #obj)
    if not i then return nil, e end
    return obj:sub(i, i)
  elseif t == "dict" then
    local v, e = V.dict_get(obj, idx)
    if e then return nil, e end
    if v == nil then return nil, "KeyError: " .. V.repr(idx) end
    return v
  elseif t == "range" then
    local n = V.range_len(obj)
    local i, e = seq_index(obj, idx, n)
    if not i then return nil, e end
    return obj.start + (i - 1) * obj.step
  elseif t == "signals" then
    if type(idx) ~= "string" then return nil, "signal names are strings, e.g. \"iron-plate\"" end
    local key, e = ctx.resolve(idx)
    if not key then return nil, e end
    return obj.v[key] or 0
  elseif t == "wire_ref" then
    return sig_ref(ctx, obj.side, obj.chan, idx)
  end
  return nil, "'" .. t .. "' object is not subscriptable"
end

local function set_item(obj, idx, value, ctx)
  local t = typename(obj)
  if t == "list" then
    local i, e = seq_index(obj, idx, obj.n)
    if not i then return nil, e end
    obj[i] = value
    return true
  elseif t == "dict" then
    return V.dict_set(obj, idx, value)
  elseif t == "wire_ref" then
    if obj.side ~= "output" then return nil, read_only(obj) end
    local r, e = sig_ref(ctx, obj.side, obj.chan, idx)
    if not r then return nil, e end
    local v, e2 = V.to_signal_int(value)
    if v == nil then return nil, e2 end
    write_signal(ctx.vm, r.chan, r.key, r.sig, v)
    return true
  end
  return nil, "'" .. t .. "' object does not support item assignment"
end

local function del_item(obj, idx)
  local t = typename(obj)
  if t == "list" then
    local i, e = seq_index(obj, idx, obj.n)
    if not i then return nil, e end
    V.charge(floor((obj.n - i) / 4)) -- (the items after it move)
    for j = i, obj.n - 1 do obj[j] = obj[j + 1] end
    obj[obj.n] = nil
    obj.n = obj.n - 1
    return true
  elseif t == "dict" then
    local v, e = V.dict_del(obj, idx)
    if e then return nil, e end
    if v == nil then return nil, "KeyError: " .. V.repr(idx) end
    return true
  end
  return nil, "'" .. t .. "' object does not support item deletion"
end

-- A reference as a slice bound acts as its value: x[1:s]
local function bound(x)
  if V.is_ref(x) then return V.deref(x) end
  return x
end

local function get_slice(ctx, obj, lo, hi, step)
  lo, hi, step = bound(lo), bound(hi), bound(step)
  local t = typename(obj)
  local n
  if t == "list" or t == "tuple" then n = obj.n
  elseif t == "str" then n = #obj
  else return nil, "'" .. t .. "' object can't be sliced" end
  local idx, e = slice_indices(n, lo, hi, step)
  if not idx then return nil, e end
  V.charge(floor(#idx / 4))
  if t == "str" then
    local parts = {}
    for k, i in ipairs(idx) do parts[k] = obj:sub(i, i) end
    return table.concat(parts)
  end
  local r = { t = t, n = #idx }
  for k, i in ipairs(idx) do r[k] = obj[i] end
  return r
end

local function set_slice(ctx, obj, lo, hi, value)
  lo, hi = bound(lo), bound(hi)
  if typename(obj) ~= "list" then return nil, "only lists support slice assignment" end
  local idx, e = slice_indices(obj.n, lo, hi, V.none())
  if not idx then return nil, e end
  local arr, e2 = builtins.array_of(ctx, value)
  if not arr then return nil, e2 end
  if obj.n - #idx + arr.n > V.MAX_LEN then return nil, "list too long (over 100,000 items)" end
  local first = idx[1]
  if not first then
    -- empty range: insert at the clamped start
    local a = V.is_none(lo) and 0 or V.num(lo)
    if a < 0 then a = a + obj.n end
    if a < 0 then a = 0 end
    if a > obj.n then a = obj.n end
    first = a + 1
  end
  local new = { }
  for i = 1, first - 1 do new[#new + 1] = obj[i] end
  for i = 1, arr.n do new[#new + 1] = arr[i] end
  for i = first + #idx, obj.n do new[#new + 1] = obj[i] end
  for i = 1, obj.n do obj[i] = nil end
  for i, v in ipairs(new) do obj[i] = v end
  obj.n = #new
  V.charge(floor(obj.n / 4))
  return true
end

local function make_iter(ctx, x)
  if V.is_ref(x) then x = V.deref(x) end
  local t = typename(x)
  if t == "list" or t == "tuple" then return { t = "iter", k = "list", src = x, i = 0 } end
  if t == "range" then return { t = "iter", k = "range", cur = x.start, stop = x.stop, step = x.step } end
  local arr, e = builtins.array_of(ctx, x)
  if not arr then return nil, e end
  return { t = "iter", k = "arr", a = arr, i = 0 }
end

-- Signal value from a dict / signals value for VWRITE.
local function to_output_table(ctx, value)
  if V.is_ref(value) then value = V.deref(value) end
  local t = typename(value)
  if t == "signals" then
    V.touch(table_size(value.v))
    return value.v, value.s
  end
  if t == "dict" then
    local v, s = {}, {}
    for _, en in ipairs(value.order) do
      local name = value.keys[en]
      if type(name) ~= "string" then return nil, "output dict keys must be signal names (strings)" end
      local key, sig = ctx.resolve(name)
      if not key then return nil, sig end
      local n, e = V.to_signal_int(value.vals[en])
      if n == nil then return nil, e end
      n = int32.wrap((v[key] or 0) + n)
      if n == 0 then v[key], s[key] = nil, nil else v[key], s[key] = n, sig end
    end
    V.charge(floor(value.n / 4))
    return v, s
  end
  return nil, "output needs a set of signals (e.g. input * 2) or a dict like {\"iron-plate\": 5}"
end

-- output = value, output.red = value: replaces every signal on the wire(s).
local function write_wire(ctx, chan, value)
  local v, s = to_output_table(ctx, value)
  if not v then return nil, s end
  local vm = ctx.vm
  local outs = vm.outputs
  if chan ~= "green" then outs.red = copy(v) end
  if chan ~= "red" then outs.green = copy(v) end
  rebuild_out_signals(vm, s)
  vm.dirty = true
  return true
end

---------------------------------------------------------------------------
-- Run
---------------------------------------------------------------------------

local MAX_ERROR = 500

-- Builtins that are given references as they are; the rest get their values.
local SEES_REFS = { type = true, repr = true }

-- Lines of imported code are numbered module * LINE_BASE + line (compiler.LINE_BASE).
M.LINE_BASE = 100000

-- "line 12", or "line 3 of hysteresis" for a line of an imported program.
function M.line_text(vm, line)
  if type(line) == "number" and line >= M.LINE_BASE then
    local m = vm.modules and vm.modules[math.floor(line / M.LINE_BASE)]
    if m then return "line " .. (line % M.LINE_BASE) .. " of " .. m end
  end
  return "line " .. tostring(line)
end

local function fail(vm, pc, msg, host)
  msg = cut(tostring(msg), MAX_ERROR)
  vm.status = "error"
  vm.pc = pc
  local line = vm.lines[pc]
  local where = M.line_text(vm, line)
  local frame = vm.frames[#vm.frames]
  if frame then where = where .. " in " .. vm.functions[frame.fi].name .. "()" end
  vm.error = where .. ": " .. msg
  M.log(vm, M.stamp(host.tick()) .. " error: " .. vm.error)
end

-- One ctx per (vm, host), reused every tick instead of building its closures again. Weak keys:
-- a VM that is dropped (or replaced after a load) lets its ctx go. Nothing here is saved.
local ctx_cache = setmetatable({}, { __mode = "k" })

local build_ctx

local function make_ctx(vm, host)
  V.name_of = host.signal_name
  local ctx = ctx_cache[vm]
  V.steps = 0
  if ctx and ctx.host == host then
    V.deref = ctx.deref
    return ctx
  end
  ctx = build_ctx(vm, host)
  ctx_cache[vm] = ctx
  V.deref = ctx.deref
  return ctx
end

build_ctx = function(vm, host)
  local ctx = { vm = vm, host = host }
  ctx.deref = function(r) return deref(vm, host, r) end
  ctx.resolve = function(name)
    if host.resolve then return host.resolve(name) end
    return nil, "signal names can't be resolved here"
  end
  ctx.quality_level = function(name)
    if host.quality_level then return host.quality_level(name) end
    return nil
  end
  ctx.name_of = function(key, sig)
    if host.signal_name then return host.signal_name(key, sig) end
    return V.short_signal(key)
  end
  -- Adds text to the last console line. A line that doesn't start with a marker
  -- byte is the program's own text, and stays without one (see M.plain).
  local function continue_line(log, text)
    local last = log[#log]
    local line = last .. text
    if not last:find("^[\1\2]") then line = M.plain(line) end
    if #line > M.MAX_LINE then line = line:sub(1, M.MAX_LINE) .. "..." end
    log[#log] = line
    log.edits = (log.edits or 0) + 1 -- changed in place: the GUI redraws
  end
  ctx.print = function(text, ending)
    -- print(..., end=""): the next print continues the same console line
    local log = vm.log
    if log.open and #log > 0 then
      continue_line(log, text)
    else
      M.log(vm, M.stamp(host.tick()) .. " " .. text)
    end
    log.open = nil
    if ending ~= nil then
      V.charge_text(#ending)
      local lines = {}
      for l in (ending .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = l end
      -- text after the last newline in `end` starts the next line; no newline keeps it open
      continue_line(log, lines[1])
      -- the lines after a newline in `end` are the program's text: no marker bytes at their start
      -- (lines that later ones would push out of the console right away are only counted)
      local first = math.max(2, #lines - 1 - M.LOG_LINES)
      log.seq = (log.seq or 0) + first - 2
      for i = first, #lines - 1 do M.append(log, M.plain(lines[i])) end
      if #lines == 1 then log.open = true
      elseif lines[#lines] ~= "" then M.append(log, M.plain(lines[#lines])); log.open = true end
    end
  end
  ctx.clear_log = function() M.clear_log(vm.log) end
  ctx.print_raw = function(text)
    M.log(vm, text)
  end
  return ctx
end

-- The keyword arguments on the stack, or nil and the error when one is given twice.
local function kw_from_stack(stack, sp, names, fname)
  -- names[i] values are the top #names stack entries, in order
  local kw = {}
  local n = #names
  for i = 1, n do
    if kw[names[i]] ~= nil then return nil, fname .. "() got multiple values for argument '" .. names[i] .. "'" end
    kw[names[i]] = stack[sp - n + i]
  end
  return kw
end

-- Event arguments ---------------------------------------------------------

-- The waits and handlers that compare a signal with a value.
local CMP = {
  lt = function(a, b) return a < b end, gt = function(a, b) return a > b end,
  lte = function(a, b) return a <= b end, gte = function(a, b) return a >= b end,
  eq = function(a, b) return a == b end, neq = function(a, b) return a ~= b end,
}

-- Reads the arguments of an event wait or handler from the stack: the signal
-- names (and the value to compare with), the last of them at stack[last].
-- Returns the wait table and the stack index just below the first argument,
-- or nil and an error message. prefix is "wait_" or "on_", for messages.
-- chan "dyn": the wire is a value (a wire reference) at stack[last], below the arguments.
-- Signal references among the names pick the wire too (spec 5.3).
-- whole: both wires were given as `input` (see whole_waits in script/compiler.lua).
local function read_event(ctx, stack, last, kind, chan, count, prefix, whole)
  if kind == "timer" then -- on_timer(ticks, f)
    local n = stack[last]
    if V.is_ref(n) then n = ctx.deref(n) end
    if not (V.intlike(n) or V.is_float(n)) then
      return nil, "on_timer() needs a number of ticks, got " .. typename(n)
    end
    local shown = V.str(n)
    n = V.num(n)
    if n ~= n or n == math.huge then return nil, "on_timer() needs a number of ticks, got " .. shown end
    if n < 1 then return nil, "on_timer() needs 1 tick or more, got " .. shown end
    return { kind = kind, every_ticks = floor(n) }, last - 1
  end
  local nnames = (kind == "any" and count) or ((kind == "change" or kind == "power" or kind == "empty" or kind == "nonempty") and 0) or 1
  local nvals = CMP[kind] and 1 or 0 -- the value to compare with
  local fixed = whole or chan ~= "both" -- the wire was given, so signal references must be on it
  local wire_err = prefix .. kind .. "(): the wire must be input, input.red or input.green, or a ref() to one"
  if chan == "dyn" then
    local r = stack[last]
    if type(r) ~= "table" or r.t ~= "wireref" or r.side ~= "input" then
      return nil, wire_err .. ", got " .. (V.is_ref(r) and V.ref_label(r) or typename(r))
    end
    chan = r.chan
    last = last - 1
  end
  local first = last - nvals - nnames
  local function set_chan(c)
    if fixed and c ~= chan then return prefix .. kind .. "(): all signals must be on the same wire" end
    chan, fixed = c, true
  end
  if kind == "any" and nnames > 1 then
    -- wait_any(a, b, w): a wire reference as the last argument is the wire
    local r = stack[first + nnames]
    if type(r) == "table" and r.t == "wireref" then
      if r.side ~= "input" then return nil, wire_err .. ", got " .. V.ref_label(r) end
      local e = set_chan(r.chan)
      if e then return nil, e end
      nnames = nnames - 1
    end
  end
  local w = { kind = kind, sigs = {} }
  local names = {}
  for i = 1, nnames do
    local a = stack[first + i]
    local t = typename(a)
    if kind == "any" and (t == "list" or t == "tuple") then
      -- wait_any(["A", "B"]): the names in a list or tuple count as separate arguments
      for j = 1, a.n do names[#names + 1] = a[j] end
    else
      names[#names + 1] = a
    end
  end
  if kind == "any" and #names == 0 then
    return nil, prefix .. "any() needs at least one signal name, got an empty list"
  end
  for i = 1, #names do
    local name = names[i]
    if type(name) == "table" and name.t == "sigref" then
      if name.side ~= "input" then
        return nil, prefix .. kind .. (prefix == "on_" and "() watches" or "() waits on")
          .. " input signals, not " .. V.ref_label(name)
      end
      local e = set_chan(name.chan)
      if e then return nil, e end
      w.sigs[#w.sigs + 1] = { key = name.key, sig = name.sig }
      name = nil
    elseif type(name) ~= "string" then
      return nil, "signal names are strings, e.g. \"iron-plate\", got " .. typename(name)
    end
    if name == nil then -- a signal reference, done above
    elseif M.ANY_NAMES[name] then
      w.any = true -- ANY_SIGNAL: some signal on the wire (see check_any)
    elseif M.EVERY_NAMES[name] then
      if nvals ~= 1 then
        return nil, "EVERY_SIGNAL works with " .. prefix .. "lt, " .. prefix .. "gt, " .. prefix .. "lte, "
          .. prefix .. "gte, " .. prefix .. "eq and " .. prefix .. "neq"
      end
      w.every = true -- EVERY_SIGNAL: all signals on the wire (see check_every)
    else
      local key, sig = ctx.resolve(name)
      if not key then return nil, sig end
      w.sigs[#w.sigs + 1] = { key = key, sig = sig }
    end
  end
  if w.any or w.every then w.sigs = {} end
  w.chan = chan
  if nvals == 1 then
    local v = stack[last]
    if V.is_ref(v) then v = ctx.deref(v) end
    if not (V.intlike(v) or V.is_float(v)) then
      return nil, "the value to compare with must be a number, got " .. typename(v)
    end
    w.value = V.num(v)
    if w.any and kind == "eq" and w.value == 0 then
      return nil, prefix .. "eq(ANY_SIGNAL, 0) never fires, because ANY_SIGNAL only sees signals on the wire,"
        .. " and those are never 0 (use " .. prefix .. "change() or wait_until)"
    end
  end
  return w, first
end

-- wait_change / wait_signal (and their handlers) compare with the values at the call.
local function snapshot(vm, host, w)
  if w.kind == "change" or (w.kind == "signal" and w.any) then
    local now = vec_read(vm, host, w.chan)
    w.snap, w.snap_s = now.v, now.s
  elseif w.kind == "signal" then
    w.snap = host.read(w.chan, w.sigs[1].sig) or 0
  elseif w.kind == "timer" then
    w.next = host.tick() + w.every_ticks
  end
end

-- Event handlers (spec 6.2) -------------------------------------------------
--
-- vm.handlers: array of installed handlers, in install order. Each is a wait table
--   (see read_event) plus id, f (the function value), pc (of its on_*() call),
--   prev (condition held at the last check), pending (a call is queued or running).
-- vm.hq: queued calls, { id = handler id, r = what the matching wait would return }.
-- vm.hmain: while handler calls run, the main program's parked state (pc, status,
--   wait, wake_tick, until_wait, idle). The calls run as frames above the main
--   program's stack, so its stack and frames are left as they were.
-- vm.idle: the main program reached its end with handlers installed.

local function find_handler(vm, id)
  local hs = vm.handlers
  if not hs then return nil end
  for i = 1, #hs do
    if hs[i].id == id then return hs[i], i end
  end
end
M.find_handler = find_handler

-- The arguments a handler is called with, from the value the matching wait returns.
local function handler_args(h, r)
  local kind = h.kind
  if h.every or kind == "change" or kind == "nonempty" then return { r }, 1 end
  if kind == "empty" or kind == "power" or kind == "timer" then return {}, 0 end
  return { r[1], r[2] }, 2
end

-- Checks every handler that has no call pending and queues the ones that fire.
-- Condition handlers fire on a rising edge; on_change / on_signal on every change.
local function check_handlers(vm, host)
  local hs = vm.handlers
  for i = 1, #hs do
    local h = hs[i]
    if h and not h.pending then
      local r = M.check_wait(vm, host, h, false, h.prev)
      local hit
      if h.kind == "change" or h.kind == "signal" or h.kind == "timer" then
        hit = r ~= nil
      else
        hit = r ~= nil and not h.prev
        h.prev = r ~= nil
      end
      if hit then
        h.pending = true
        local q = vm.hq or {}
        q[#q + 1] = { id = h.id, r = r }
        vm.hq = q
      end
    end
  end
end

-- Starts the next queued handler call. Builtin handlers (print) run right here.
-- Returns true when a handler's frame was entered (vm.pc is its first
-- instruction), false when the queue is empty, or nil, pc, message on an error.
local function enter_handlers(vm, ctx)
  local q = vm.hq
  while q and q[1] do
    local item = table.remove(q, 1)
    local h = find_handler(vm, item.id)
    if h then -- else removed by unhook() while queued
      if h.kind == "timer" then M.check_wait(vm, ctx.host, h, false) end -- this call makes up for the ones missed since
      local args, argc = handler_args(h, item.r)
      local fv = h.f
      local what = "on_" .. h.kind .. "()'s handler"
      if fv.builtin then
        if builtins.NO_ARGS[fv.builtin] then argc = 0 end -- cls, tick: called with no arguments
        local r, e = builtins.FUNCS[fv.builtin](ctx, args, argc, nil)
        h.pending = nil
        if r == nil then return nil, h.pc, what .. ": " .. (e or (fv.builtin .. "() failed")) end
      else
        local fd = vm.functions[fv.fi]
        local np = fd.nparams
        if np == 0 then argc = 0 end -- a handler without parameters gets no arguments
        if np == argc + 1 then -- one parameter more than the event's: it gets the handle (for unhook)
          argc = argc + 1
          args[argc] = h.id
        end
        if argc > np then
          return nil, h.pc, what .. " " .. fd.name .. "() takes " .. np .. " argument(s), but on_" .. h.kind
            .. "() passes " .. argc
        end
        local entry = fd.entry
        if argc < np then
          for i = argc + 1, np do
            if not (fd.defaults and fd.defaults[i]) then
              return nil, h.pc, what .. " " .. fd.name .. "() needs argument '" .. fd.local_names[i]
                .. "', but on_" .. h.kind .. "() passes " .. argc .. " argument(s) (" .. (argc + 1)
                .. " with the handle)"
            end
          end
          entry = fd.entry_v
        end
        if #vm.frames >= M.MAX_DEPTH then return nil, h.pc, "maximum recursion depth exceeded" end
        local locals = {}
        for i = 1, argc do locals[i] = args[i] end
        if fv.caps then
          for i = 1, fv.caps.n do locals[np + i] = fv.caps[i] end
        end
        vm.frames[#vm.frames + 1] = { locals = locals, base = vm.sp, fi = fv.fi, handler = h.id }
        vm.pc = entry
        return true
      end
    end
  end
  return false
end

local function suspend_main(vm)
  vm.hmain = { pc = vm.pc, status = vm.status, wait = vm.wait, wake_tick = vm.wake_tick,
    until_wait = vm.until_wait, idle = vm.idle }
  vm.wait, vm.wake_tick, vm.until_wait, vm.idle = nil, nil, nil, nil
  vm.status = "running"
end

-- Back to the main program once the queue is empty. A main program that had
-- reached its end finishes if no handlers are left.
local function restore_main(vm)
  local m = vm.hmain
  vm.hmain = nil
  vm.pc, vm.status, vm.wait, vm.wake_tick, vm.until_wait, vm.idle =
    m.pc, m.status, m.wait, m.wake_tick, m.until_wait, m.idle
  if vm.idle and not (vm.handlers and vm.handlers[1]) then
    vm.idle = nil
    vm.status = "halted"
  end
end

local expire_untils, wake_main -- below

local run_inner

-- Memory ----------------------------------------------------------------------
--
-- Each list, string and dict is capped, but a program could keep making more of them
-- and grow the save without limit. Every so often (see check_memory) the VM counts the
-- values its variables, stack, call frames and handlers hold, in "items": one per list
-- or tuple item, dict entry, set item or wire signal, one per float, and one per 16
-- characters of a string. Each object is counted once, however many names refer to it.
-- Past MAX_MEMORY the program stops with an error. The count stops as soon as it passes
-- the limit, and runs after at least max(MEMORY_CHECK_STEPS, last count) steps, so it
-- costs at most about one item visited per step.
M.MAX_MEMORY = 1000000
M.MEMORY_CHECK_STEPS = 20000

function M.memory(vm, limit)
  limit = limit or M.MAX_MEMORY
  local seen = {}
  local todo, n = {}, 0
  local units = 0
  local function add(x)
    local ty = type(x)
    if ty == "table" then
      if not seen[x] then seen[x] = true; n = n + 1; todo[n] = x end
    elseif ty == "string" then
      if #x >= 16 and not seen[x] then seen[x] = true; units = units + floor(#x / 16) end
    end
  end
  add(vm.vars)
  for i = 1, vm.sp do add(vm.stack[i]) end
  for _, f in ipairs(vm.frames) do add(f.locals) end
  add(vm.handlers)
  add(vm.hq)
  add(vm.hmain)
  while n > 0 do
    local t = todo[n]
    todo[n] = nil
    n = n - 1
    local kind = t.t
    if kind == "list" or kind == "tuple" then
      units = units + t.n
      for i = 1, t.n do add(t[i]) end
    elseif kind == "dict" or kind == "set" then
      units = units + t.n
      for _, e in ipairs(t.order) do
        add(t.keys[e])
        if t.vals then add(t.vals[e]) end
      end
    elseif kind == "float" or kind == "none" or kind == "range" or kind == "sigref" or kind == "wireref" then
      units = units + 1
    elseif kind == "func" then
      units = units + 1
      if t.caps then add(t.caps) end
    else -- wires ("vec"), iterators and the VM's own tables: every slot
      for k, v in pairs(t) do
        units = units + 1
        add(k)
        add(v)
      end
    end
    if units > limit then return units end
  end
  return units
end

local function check_memory(vm, steps, host)
  vm.mem_steps = (vm.mem_steps or 0) + steps
  if vm.mem_steps < math.max(M.MEMORY_CHECK_STEPS, vm.mem or 0) then return end
  vm.mem_steps = 0
  vm.mem = M.memory(vm)
  if vm.mem > M.MAX_MEMORY and vm.status ~= "error" then
    fail(vm, vm.cur or vm.pc, "out of memory: the program's variables hold more than "
      .. M.MAX_MEMORY .. " items (a list item, a dict entry, a float or 16 characters of text each)", host)
  end
end

-- Runs up to `budget` instruction steps. Returns the number executed.
-- Errors raised deep inside an operation (too much work, too deep nesting,
-- or a Lua error) stop the program with a message instead of escaping.
function M.run(vm, host, budget)
  if vm.paused or vm.status ~= "running" then return 0 end
  local total = 0
  while true do
    V.ops = 0
    local ok, r = pcall(run_inner, vm, host, budget - total)
    V.ops = 0
    V.name_of, V.deref = nil, nil
    if not ok then
      local msg
      if type(r) == "table" and r.vm_error then
        msg = r.vm_error
      else
        msg = "internal error: " .. tostring(r)
      end
      vm.debt = 0
      vm.resume_main = nil
      fail(vm, vm.cur or vm.pc, msg, host)
      return budget
    end
    total = total + r
    check_memory(vm, r, host)
    if vm.status == "error" then break end
    -- the handler calls are done: the main program's wait is checked now and,
    -- if it fires, the program goes on with the steps that are left
    if not vm.resume_main then break end
    vm.resume_main = nil
    if vm.paused or total >= budget then break end
    local now = host.tick()
    expire_untils(vm, now)
    if vm.status == "waiting" then wake_main(vm, now, host, false, true) end
    if vm.status ~= "running" then break end
  end
  return total
end

-- The error for a local variable without a value.
local function unset_local(vm, frame, slot)
  local fd = vm.functions[frame.fi]
  local name = fd.local_names[slot]
  if fd.ncaps and slot > fd.nparams and slot <= fd.nparams + fd.ncaps then
    return "'" .. name .. "' had no value yet when this lambda was made (a lambda inside a def copies"
      .. " the def's variables when it is made)"
  end
  return "local variable '" .. name .. "' used before it was assigned"
end

-- The value of a global variable that has none yet: a builtin, or nil and the error.
local function unset_global(vm, slot)
  -- a program's own global called unhook hides the builtin only once it is assigned (that of a
  -- library program m is called "m.unhook" here)
  local name = vm.var_names[slot]:match("[^.]+$")
  if M.SOFT_BUILTINS[name] then return { t = "func", builtin = name } end
  return nil, "name '" .. vm.var_names[slot] .. "' is not defined yet"
end

-- Comparisons and sums of two plain ints. Most comparisons and sums are about those, and
-- this is much faster than V.compare and V.binop, which look at every type first.
local INT_TESTS = {
  ["<"] = function(a, b) return a < b end, [">"] = function(a, b) return a > b end,
  ["<="] = function(a, b) return a <= b end, [">="] = function(a, b) return a >= b end,
  ["=="] = function(a, b) return a == b end, ["!="] = function(a, b) return a ~= b end,
}
local INT_SUMS = { ["+"] = int32.add, ["-"] = int32.sub }

run_inner = function(vm, host, budget)
  if vm.status ~= "running" then return 0 end
  budget = budget - (vm.debt or 0)
  if budget <= 0 then
    vm.debt = -budget
    return 0
  end
  vm.debt = 0

  local code, consts, vars, stack = vm.code, vm.consts, vm.vars, vm.stack
  local frames = vm.frames
  local pc, sp = vm.pc, vm.sp
  local frame = frames[#frames]
  local locals = frame and frame.locals
  local ctx = make_ctx(vm, host)
  local refs = vm.refs
  local executed = 0
  -- Step and breakpoints: stop when the source line changes to a different line
  -- than vm.step_line (see M.step), or to a line in vm.breakpoints (a set of
  -- line numbers), before running it. vm.stepped is then set (vm.hit_break = the
  -- breakpoint's line) and the VM is still "running" for the host to pause.
  local step_line, lines = vm.step_line, vm.lines
  local bp = vm.breakpoints
  if bp and next(bp) == nil then bp = nil end
  local watch = step_line or bp
  local last = watch and lines[vm.cur or 0]

  local function err_out(msg)
    vm.sp = sp
    fail(vm, pc, msg, host)
  end

  while executed < budget do
    if V.steps > 0 then
      executed = executed + V.steps
      V.steps = 0
    end
    local w = V.ops
    if w > 0 then
      executed = executed + floor(w / 4)
      V.ops = 0
    end
    if watch then
      local ln = lines[pc]
      if ln and ln ~= last then
        if bp and bp[ln] then
          vm.step_line, vm.stepped, vm.hit_break = nil, true, ln
          vm.cur = pc
          break
        elseif step_line and ln ~= step_line then
          vm.step_line, vm.stepped = nil, true
          vm.cur = pc
          break
        end
        last = ln
      end
    end
    vm.cur = pc
    local ins = code[pc]
    executed = executed + 1
    if not ins then
      vm.status = "halted"
      break
    end
    local op = ins[1]

    -- In about the order of how often programs use them: each one is compared with all above it.
    -- JCMPC, JCMP, JNZ, INC_L, INC_G, BINC, BINC_I, CMPC and COPY are only made by script/optimizer.lua: each
    -- does the work of two to four others.
    if op == "PUSH" then
      sp = sp + 1
      stack[sp] = ins[2]
      pc = pc + 1
    elseif op == "LOAD_G" then
      local v = vars[ins[2]]
      if v == nil then
        local e
        v, e = unset_global(vm, ins[2])
        if v == nil then
          err_out(e)
          return executed
        end
      end
      sp = sp + 1
      stack[sp] = v
      pc = pc + 1
    elseif op == "LOAD_L" then
      local v = locals[ins[2]]
      if v == nil then
        err_out(unset_local(vm, frame, ins[2]))
        return executed
      end
      sp = sp + 1
      stack[sp] = v
      pc = pc + 1
    elseif op == "STORE_G" then
      vars[ins[2]] = stack[sp]
      stack[sp] = nil
      sp = sp - 1
      pc = pc + 1
    elseif op == "STORE_L" then
      locals[ins[2]] = stack[sp]
      stack[sp] = nil
      sp = sp - 1
      pc = pc + 1
    elseif op == "JCMPC" then -- value -> ; jumps if (value op constant) is ins[4]
      local a, b = stack[sp], ins[5]
      local quick = type(a) == "number" and type(b) == "number" and INT_TESTS[ins[3]]
      local r, e
      if quick then r = quick(a, b) else r, e = V.compare(ins[3], a, b, ctx.resolve) end
      if r == nil then
        err_out(e)
        return executed
      end
      stack[sp] = nil
      sp = sp - 1
      if r == ins[4] then pc = ins[2] else pc = pc + 1 end
    elseif op == "JMP" then
      pc = ins[2]
    elseif op == "JZ" then
      local v = stack[sp]
      stack[sp] = nil
      sp = sp - 1
      if truthy(v) then pc = pc + 1 else pc = ins[2] end
    elseif op == "INC_L" or op == "INC_G" then -- variable = variable op constant
      local slot, v = ins[2], nil
      if op == "INC_L" then
        v = locals[slot]
        if v == nil then
          err_out(unset_local(vm, frame, slot))
          return executed
        end
      else
        v = vars[slot]
        if v == nil then
          local e
          v, e = unset_global(vm, slot)
          if v == nil then
            err_out(e)
            return executed
          end
        end
      end
      local before = V.steps
      local quick = type(v) == "number" and type(ins[4]) == "number" and INT_SUMS[ins[3]]
      local r, e
      if quick then r = quick(v, ins[4])
      elseif ins[5] then r, e = V.inplace(ins[3], v, ins[4]) else r, e = V.binop(ins[3], v, ins[4]) end
      if r == nil then
        err_out(e)
        return executed
      end
      if V.steps ~= before then -- counts now, before the check of the budget
        executed = executed + V.steps - before
        V.steps = before
      end
      if op == "INC_L" then locals[slot] = r else vars[slot] = r end
      pc = pc + 1
    elseif op == "POP" then
      stack[sp] = nil
      sp = sp - 1
      pc = pc + 1
    elseif op == "READ" then
      local c = consts[ins[3]]
      sp = sp + 1
      stack[sp] = host.read(ins[2], c.signal) or 0
      pc = pc + 1
    elseif op == "CALL" or op == "CALLM" then
      local name, argc, kwnames = ins[2], ins[3], ins[4]
      local nkw = kwnames and #kwnames or 0
      local kw, twice
      if kwnames then kw, twice = kw_from_stack(stack, sp, kwnames, name) end
      if twice then
        err_out(twice)
        return executed
      end
      local args = {}
      local first = sp - nkw - argc
      for i = 1, argc do args[i] = stack[first + i] end
      local obj -- (can be False)
      if op == "CALLM" then obj = stack[first] end
      local r, e
      ctx.kw_order = kwnames -- dict(a=1, b=2) and d.update(a=1, b=2) keep the order they were written in
      if op == "CALL" then
        if refs and not SEES_REFS[name] then
          -- a builtin gets the values of references (abs(w.A), len(w)), not the references
          for i = 1, argc do
            local a = args[i]
            if type(a) == "table" and (a.t == "sigref" or a.t == "wireref") then args[i] = deref(vm, host, a) end
          end
          if kw then
            for k, a in pairs(kw) do
              if type(a) == "table" and (a.t == "sigref" or a.t == "wireref") then kw[k] = deref(vm, host, a) end
            end
          end
        end
        r, e = builtins.FUNCS[name](ctx, args, argc, kw)
      elseif refs and type(obj) == "table" and (obj.t == "sigref" or obj.t == "wireref") then
        r, e = ref_method(ctx, obj, name, args, argc, kw)
      else
        r, e = builtins.call_method(ctx, obj, name, args, argc, kw)
      end
      ctx.kw_order = nil
      if r == nil then
        err_out(e or (name .. "() failed"))
        return executed
      end
      local base = op == "CALLM" and first or first + 1
      for i = base, sp do stack[i] = nil end
      sp = base
      stack[sp] = r
      pc = pc + 1
    elseif op == "BINC" or op == "BINC_I" then -- value -> value op constant
      local before = V.steps
      local a = stack[sp]
      local quick = type(a) == "number" and type(ins[3]) == "number" and INT_SUMS[ins[2]]
      local r, e
      if quick then r = quick(a, ins[3])
      elseif op == "BINC" then r, e = V.binop(ins[2], a, ins[3]) else r, e = V.inplace(ins[2], a, ins[3]) end
      if r == nil then
        err_out(e)
        return executed
      end
      if V.steps ~= before then -- counts now, before the check of the budget
        executed = executed + V.steps - before
        V.steps = before
      end
      stack[sp] = r
      pc = pc + 1
    elseif op == "BIN" then
      local b = stack[sp]
      stack[sp] = nil
      sp = sp - 1
      local before = V.steps
      local a = stack[sp]
      local quick = type(a) == "number" and type(b) == "number" and INT_SUMS[ins[2]]
      local r, e
      if quick then r = quick(a, b) else r, e = V.binop(ins[2], a, b) end
      if r == nil then
        err_out(e)
        return executed
      end
      if V.steps ~= before then -- counts now, before the check of the budget
        executed = executed + V.steps - before
        V.steps = before
      end
      stack[sp] = r
      pc = pc + 1
    elseif op == "FORITER" then
      local it = stack[sp]
      local k, v = it.k, nil
      if k == "list" then
        local i = it.i + 1
        if i <= it.src.n then it.i = i; v = it.src[i] end
      elseif k == "range" then
        local cur = it.cur
        if (it.step > 0 and cur < it.stop) or (it.step < 0 and cur > it.stop) then
          v = cur
          it.cur = cur + it.step
        end
      else
        local i = it.i + 1
        if i <= it.a.n then it.i = i; v = it.a[i] end
      end
      if v == nil then
        stack[sp] = nil
        sp = sp - 1
        pc = ins[2]
      else
        sp = sp + 1
        stack[sp] = v
        pc = pc + 1
      end
    elseif op == "CMP" then
      local b = stack[sp]
      stack[sp] = nil
      sp = sp - 1
      local a = stack[sp]
      local quick = type(a) == "number" and type(b) == "number" and INT_TESTS[ins[2]]
      local r, e
      if quick then r = quick(a, b) else r, e = V.compare(ins[2], a, b, ctx.resolve) end
      if r == nil then
        err_out(e)
        return executed
      end
      stack[sp] = r
      pc = pc + 1
    elseif op == "CALLF" then
      if #frames >= M.MAX_DEPTH then
        err_out("maximum recursion depth exceeded")
        return executed
      end
      local fi, n = ins[2], ins[3]
      local new_locals = {}
      for i = n, 1, -1 do
        new_locals[i] = stack[sp]
        stack[sp] = nil
        sp = sp - 1
      end
      frame = { ret = pc + 1, locals = new_locals, base = sp, fi = fi }
      frames[#frames + 1] = frame
      locals = new_locals
      pc = vm.functions[fi].entry
    elseif op == "RET" then
      local v = stack[sp]
      local f = frames[#frames]
      frames[#frames] = nil
      for i = f.base + 1, sp do stack[i] = nil end
      if f.handler then
        -- an event handler returned: its value is dropped; run the next queued call
        -- or go back to the main program
        sp = f.base
        vm.sp = sp
        local h = find_handler(vm, f.handler)
        if h then h.pending = nil end
        local ok, epc, e = enter_handlers(vm, ctx)
        if ok == nil then
          fail(vm, epc, e, host)
          return executed
        end
        frame = frames[#frames]
        locals = frame and frame.locals
        if ok then
          pc, sp = vm.pc, vm.sp
        else
          restore_main(vm)
          pc = vm.pc
          vm.resume_main = vm.status == "waiting" or nil
          break
        end
      else
        sp = f.base + 1
        stack[sp] = v
        pc = f.ret
        frame = frames[#frames]
        locals = frame and frame.locals
      end
    elseif op == "WRITE" then
      local c = consts[ins[2]]
      local v, e = V.to_signal_int(stack[sp])
      if v == nil then
        err_out(e)
        return executed
      end
      stack[sp] = nil
      sp = sp - 1
      write_signal(vm, ins[3], c.key, c.signal, v)
      pc = pc + 1
    elseif op == "GETITEM" then
      local idx = stack[sp]
      stack[sp] = nil
      sp = sp - 1
      local r, e = get_item(ctx, stack[sp], idx)
      if r == nil then
        err_out(e)
        return executed
      end
      stack[sp] = r
      pc = pc + 1
    elseif op == "JCMP" then -- a b -> ; jumps if (a op b) is ins[4]
      local a, b = stack[sp - 1], stack[sp]
      local quick = type(a) == "number" and type(b) == "number" and INT_TESTS[ins[3]]
      local r, e
      if quick then r = quick(a, b) else r, e = V.compare(ins[3], a, b, ctx.resolve) end
      if r == nil then
        err_out(e)
        return executed
      end
      stack[sp], stack[sp - 1] = nil, nil
      sp = sp - 2
      if r == ins[4] then pc = ins[2] else pc = pc + 1 end
    elseif op == "JNZ" then
      local v = stack[sp]
      stack[sp] = nil
      sp = sp - 1
      if truthy(v) then pc = ins[2] else pc = pc + 1 end
    elseif op == "BIN_I" then
      -- augmented assignment: lists, sets and dicts change in place (a += [x])
      local b = stack[sp]
      stack[sp] = nil
      sp = sp - 1
      local before = V.steps
      local r, e = V.inplace(ins[2], stack[sp], b)
      if r == nil then
        err_out(e)
        return executed
      end
      if V.steps ~= before then -- counts now, before the check of the budget
        executed = executed + V.steps - before
        V.steps = before
      end
      stack[sp] = r
      pc = pc + 1
    elseif op == "JZ_KEEP" then
      if truthy(stack[sp]) then pc = pc + 1 else pc = ins[2] end
    elseif op == "JNZ_KEEP" then
      if truthy(stack[sp]) then pc = ins[2] else pc = pc + 1 end
    elseif op == "PUSH_NONE" then
      sp = sp + 1
      stack[sp] = V.none()
      pc = pc + 1
    elseif op == "OUT_READ" then
      local wire_tbl = ins[3] == "green" and vm.outputs.green or vm.outputs.red
      sp = sp + 1
      stack[sp] = wire_tbl[consts[ins[2]].key] or 0
      pc = pc + 1
    elseif op == "COPY" then -- output signal = input signal
      local c = consts[ins[4]]
      write_signal(vm, ins[5], c.key, c.signal, host.read(ins[2], consts[ins[3]].signal) or 0)
      pc = pc + 1
    elseif op == "CMPC" then -- value -> (value op constant)
      local r, e = V.compare(ins[2], stack[sp], ins[3], ctx.resolve)
      if r == nil then
        err_out(e)
        return executed
      end
      stack[sp] = r
      pc = pc + 1
    elseif op == "UN" then
      local r, e = V.unop(ins[2], stack[sp])
      if r == nil then
        err_out(e)
        return executed
      end
      stack[sp] = r
      pc = pc + 1
    elseif op == "SETITEM" then
      -- value obj idx
      local idx, obj, value = stack[sp], stack[sp - 1], stack[sp - 2]
      stack[sp], stack[sp - 1], stack[sp - 2] = nil, nil, nil
      sp = sp - 3
      local ok, e = set_item(obj, idx, value, ctx)
      if not ok then
        err_out(e)
        return executed
      end
      pc = pc + 1
    elseif op == "LIST_APPEND" then
      local lst = stack[sp - ins[2]]
      if lst.n >= 100000 then
        err_out("list too long")
        return executed
      end
      lst.n = lst.n + 1
      lst[lst.n] = stack[sp]
      stack[sp] = nil
      sp = sp - 1
      pc = pc + 1
    elseif op == "CALLV" then
      local argc = ins[2]
      local first = sp - argc
      local fv = stack[first]
      if type(fv) ~= "table" or fv.t ~= "func" then
        err_out("'" .. typename(fv) .. "' object is not callable")
        return executed
      end
      if fv.builtin then
        local args = {}
        for i = 1, argc do args[i] = stack[first + i] end
        if refs and not SEES_REFS[fv.builtin] then
          for i = 1, argc do
            local a = args[i]
            if type(a) == "table" and (a.t == "sigref" or a.t == "wireref") then args[i] = deref(vm, host, a) end
          end
        end
        local r, e = builtins.FUNCS[fv.builtin](ctx, args, argc, nil)
        if r == nil then
          err_out(e or (fv.builtin .. "() failed"))
          return executed
        end
        for i = first + 1, sp do stack[i] = nil end
        sp = first
        stack[sp] = r
        pc = pc + 1
      else
        if #frames >= M.MAX_DEPTH then
          err_out("maximum recursion depth exceeded")
          return executed
        end
        local fd = vm.functions[fv.fi]
        local np = fd.nparams
        if argc > np then
          err_out(fd.name .. "() takes " .. np .. " argument(s), got " .. argc)
          return executed
        end
        local entry = fd.entry
        if argc < np then
          for i = argc + 1, np do
            if not (fd.defaults and fd.defaults[i]) then
              err_out(fd.name .. "() missing argument '" .. fd.local_names[i] .. "'")
              return executed
            end
          end
          entry = fd.entry_v
        end
        local new_locals = {}
        for i = 1, argc do new_locals[i] = stack[first + i] end
        if fv.caps then
          for i = 1, fv.caps.n do new_locals[np + i] = fv.caps[i] end
        end
        for i = first, sp do stack[i] = nil end
        sp = first - 1
        frame = { ret = pc + 1, locals = new_locals, base = sp, fi = fv.fi }
        frames[#frames + 1] = frame
        locals = new_locals
        pc = entry
      end
    elseif op == "CMPK" then
      -- a b -> b result
      local a, b = stack[sp - 1], stack[sp]
      local r, e = V.compare(ins[2], a, b, ctx.resolve)
      if r == nil then
        err_out(e)
        return executed
      end
      stack[sp - 1] = b
      stack[sp] = r
      pc = pc + 1
    elseif op == "DUP" then
      sp = sp + 1
      stack[sp] = stack[sp - 1]
      pc = pc + 1
    elseif op == "DUP2" then
      stack[sp + 1] = stack[sp - 1]
      stack[sp + 2] = stack[sp]
      sp = sp + 2
      pc = pc + 1
    elseif op == "SWAP" then
      stack[sp], stack[sp - 1] = stack[sp - 1], stack[sp]
      pc = pc + 1
    elseif op == "ROT3" then
      -- a b c -> c a b
      local c = stack[sp]
      stack[sp] = stack[sp - 1]
      stack[sp - 1] = stack[sp - 2]
      stack[sp - 2] = c
      pc = pc + 1
    elseif op == "GETITER" then
      local it, e = make_iter(ctx, stack[sp])
      if not it then
        err_out(e)
        return executed
      end
      stack[sp] = it
      pc = pc + 1
    elseif op == "GETATTR" then
      -- w.A, w.red on a wire reference (spec 5.3), x.A on a signals value (5.2)
      local r, e
      if typename(stack[sp]) == "signals" then
        r, e = signals_attr(ctx, stack[sp], ins[2])
      else
        r, e = ref_attr(ctx, stack[sp], ins[2])
      end
      if r == nil then
        err_out(e)
        return executed
      end
      stack[sp] = r
      pc = pc + 1
    elseif op == "SETATTR" then
      -- value obj: w.A = value on an output wire reference
      local obj, value = stack[sp], stack[sp - 1]
      stack[sp], stack[sp - 1] = nil, nil
      sp = sp - 2
      local r, e = ref_attr(ctx, obj, ins[2])
      if r and r.side ~= "output" then r, e = nil, read_only(r) end
      if r and r.t == "wireref" then
        r, e = write_wire(ctx, r.chan, value) -- w.red = ... on ref(output)
      elseif r then
        local v
        v, e = V.to_signal_int(value)
        if v == nil then r = nil else write_signal(vm, r.chan, r.key, r.sig, v) end
      end
      if r == nil then
        err_out(e)
        return executed
      end
      pc = pc + 1
    elseif op == "SREF" then
      -- ref(input.red[name]): name -> signal reference
      local r, e = sig_ref(ctx, ins[2], ins[3], stack[sp])
      if r == nil then
        err_out(e)
        return executed
      end
      stack[sp] = r
      pc = pc + 1
    elseif op == "REF" then
      -- ref(x) of a value: only a reference passes
      if not V.is_ref(stack[sp]) then
        err_out("ref() takes a wire or a signal, e.g. ref(input.red) or ref(output.A), got "
          .. typename(stack[sp]))
        return executed
      end
      pc = pc + 1
    elseif op == "DELITEM" then
      local idx, obj = stack[sp], stack[sp - 1]
      stack[sp], stack[sp - 1] = nil, nil
      sp = sp - 2
      local ok, e = del_item(obj, idx)
      if not ok then
        err_out(e)
        return executed
      end
      pc = pc + 1
    elseif op == "SLICE" then
      local step, hi, lo = stack[sp], stack[sp - 1], stack[sp - 2]
      stack[sp], stack[sp - 1], stack[sp - 2] = nil, nil, nil
      sp = sp - 3
      local r, e = get_slice(ctx, stack[sp], lo, hi, step)
      if r == nil then
        err_out(e)
        return executed
      end
      stack[sp] = r
      pc = pc + 1
    elseif op == "SETSLICE" then
      -- value obj lo hi
      local hi, lo, obj, value = stack[sp], stack[sp - 1], stack[sp - 2], stack[sp - 3]
      for i = sp - 3, sp do stack[i] = nil end
      sp = sp - 4
      local ok, e = set_slice(ctx, obj, lo, hi, value)
      if not ok then
        err_out(e)
        return executed
      end
      pc = pc + 1
    elseif op == "UNPACK" then
      local n = ins[2]
      local arr, e = builtins.array_of(ctx, stack[sp])
      if not arr then
        err_out("cannot unpack: " .. e)
        return executed
      end
      if arr.n ~= n then
        err_out(arr.n < n and ("not enough values to unpack (expected " .. n .. ", got " .. arr.n .. ")")
          or ("too many values to unpack (expected " .. n .. ")"))
        return executed
      end
      sp = sp - 1
      for i = n, 1, -1 do
        sp = sp + 1
        stack[sp] = arr[i]
      end
      pc = pc + 1
    elseif op == "BUILD_LIST" or op == "BUILD_TUPLE" then
      local n = ins[2]
      local r = { t = op == "BUILD_LIST" and "list" or "tuple", n = n }
      for i = 1, n do
        r[i] = stack[sp - n + i]
        stack[sp - n + i] = nil
      end
      sp = sp - n + 1
      stack[sp] = r
      pc = pc + 1
    elseif op == "BUILD_SET" then
      local n = ins[2]
      local r = V.new_set()
      for i = 1, n do
        local ok, e = V.set_add(r, stack[sp - n + i])
        if not ok then
          err_out(e)
          return executed
        end
        stack[sp - n + i] = nil
      end
      sp = sp - n + 1
      stack[sp] = r
      pc = pc + 1
    elseif op == "BUILD_DICT" then
      local n = ins[2]
      local r = V.new_dict()
      local base = sp - 2 * n
      for i = 1, n do
        local ok, e = V.dict_set(r, stack[base + 2 * i - 1], stack[base + 2 * i])
        if not ok then
          err_out(e)
          return executed
        end
      end
      for i = base + 1, sp do stack[i] = nil end
      sp = base + 1
      stack[sp] = r
      pc = pc + 1
    elseif op == "SET_ADD" then
      local ok, e = V.set_add(stack[sp - ins[2]], stack[sp])
      if not ok then
        err_out(e)
        return executed
      end
      stack[sp] = nil
      sp = sp - 1
      pc = pc + 1
    elseif op == "MAP_ADD" then
      local ok, e = V.dict_set(stack[sp - 1 - ins[2]], stack[sp - 1], stack[sp])
      if not ok then
        err_out(e)
        return executed
      end
      stack[sp], stack[sp - 1] = nil, nil
      sp = sp - 2
      pc = pc + 1
    elseif op == "READ_DYN" then
      local name = stack[sp]
      if type(name) ~= "string" then
        err_out("signal names are strings, e.g. \"iron-plate\", got " .. typename(name))
        return executed
      end
      local key, sig = ctx.resolve(name)
      if not key then
        err_out(sig)
        return executed
      end
      stack[sp] = host.read(ins[2], sig) or 0
      pc = pc + 1
    elseif op == "OUT_READ_DYN" then
      local name = stack[sp]
      if type(name) ~= "string" then
        err_out("signal names are strings, e.g. \"iron-plate\", got " .. typename(name))
        return executed
      end
      local key, sig = ctx.resolve(name)
      if not key then
        err_out(sig)
        return executed
      end
      local wire_tbl = ins[2] == "green" and vm.outputs.green or vm.outputs.red
      stack[sp] = wire_tbl[key] or 0
      pc = pc + 1
    elseif op == "WRITE_DYN" then
      -- value name
      local name = stack[sp]
      if type(name) ~= "string" then
        err_out("signal names are strings, e.g. \"iron-plate\", got " .. typename(name))
        return executed
      end
      local key, sig = ctx.resolve(name)
      if not key then
        err_out(sig)
        return executed
      end
      local v, e = V.to_signal_int(stack[sp - 1])
      if v == nil then
        err_out(e)
        return executed
      end
      stack[sp], stack[sp - 1] = nil, nil
      sp = sp - 2
      write_signal(vm, ins[2], key, sig, v)
      pc = pc + 1
    elseif op == "VREAD" then
      sp = sp + 1
      stack[sp] = vec_read(vm, host, ins[2])
      pc = pc + 1
    elseif op == "VWRITE" then
      local ok, e = write_wire(ctx, ins[2], stack[sp])
      if not ok then
        err_out(e)
        return executed
      end
      stack[sp] = nil
      sp = sp - 1
      pc = pc + 1
    elseif op == "CLEAR_OUT" then
      clear_out(vm, ins[2])
      sp = sp + 1
      stack[sp] = V.none()
      pc = pc + 1
    elseif op == "LOAD_LN" then
      -- may push nil: a lambda capturing a local that isn't assigned yet
      sp = sp + 1
      stack[sp] = locals[ins[2]]
      pc = pc + 1
    elseif op == "MKFUNC" then
      local fi, ncap = ins[2], ins[3]
      local fv = { t = "func", fi = fi, name = vm.functions[fi].name }
      if ncap > 0 then
        local caps = { n = ncap }
        for i = 1, ncap do caps[i] = stack[sp - ncap + i]; stack[sp - ncap + i] = nil end
        sp = sp - ncap
        fv.caps = caps
      end
      sp = sp + 1
      stack[sp] = fv
      pc = pc + 1
    elseif op == "PUSH_FN" then
      sp = sp + 1
      stack[sp] = { t = "func", builtin = ins[2] }
      pc = pc + 1
    elseif op == "JSET" then
      if locals[ins[3]] ~= nil then pc = ins[2] else pc = pc + 1 end
    elseif op == "KEYS_BEGIN" then
      -- stack: items(list) keyfn -> state
      local f = stack[sp]
      stack[sp] = nil
      sp = sp - 1
      local nokey = V.is_none(f)
      if not nokey and (type(f) ~= "table" or f.t ~= "func") then
        err_out("key must be a function, e.g. key=lambda x: x[1], not " .. typename(f))
        return executed
      end
      stack[sp] = { t = "keys", items = stack[sp], keys = {}, i = 0, f = f, nokey = nokey or nil }
      pc = pc + 1
    elseif op == "KEYS_NEXT" then
      local st = stack[sp]
      if st.nokey or st.i >= st.items.n then
        pc = ins[2]
      else
        st.i = st.i + 1
        stack[sp + 1] = st.f
        stack[sp + 2] = st.items[st.i]
        sp = sp + 2
        pc = pc + 1
      end
    elseif op == "KEYS_STORE" then
      local r = stack[sp]
      stack[sp] = nil
      sp = sp - 1
      local st = stack[sp]
      st.keys[st.i] = r
      pc = pc + 1
    elseif op == "KEYS_END" then
      local name, kwnames = ins[2], ins[3]
      local kw, twice
      if kwnames then kw, twice = kw_from_stack(stack, sp, kwnames, name) end
      if twice then
        err_out(twice)
        return executed
      end
      if kwnames then
        for i = sp - #kwnames + 1, sp do stack[i] = nil end
        sp = sp - #kwnames
      end
      local st = stack[sp]
      local r, e = builtins.keyed(ctx, name, st.items, st.nokey and st.items or st.keys, kw)
      if r == nil then
        err_out(e)
        return executed
      end
      stack[sp] = r
      pc = pc + 1
    elseif op == "WU_BEGIN" then
      -- stack: fn timeout -> state
      if vm.hmain then
        err_out("wait_until() can't be used in an event handler (handlers can't wait)")
        return executed
      end
      local timeout, f = stack[sp], stack[sp - 1]
      if type(f) ~= "table" or f.t ~= "func" then
        err_out("wait_until() needs a function, e.g. wait_until(lambda: input.A > 5), got " .. typename(f))
        return executed
      end
      local st = { t = "until", f = f }
      if V.is_ref(timeout) then timeout = deref(vm, host, timeout) end
      if not V.is_none(timeout) then
        if not (V.intlike(timeout) or V.is_float(timeout)) then
          err_out("timeout must be a number of ticks")
          return executed
        end
        st.deadline = host.tick() + math.max(0, floor(V.num(timeout)))
      end
      stack[sp] = nil
      sp = sp - 1
      stack[sp] = st
      if st.deadline then
        -- tracked so wake() can enforce the timeout while f() is still running (see expire_untils)
        -- layout: WU_BEGIN, WU_CALL (loop), CALLV, WU_TEST, exit
        vm.untils = vm.untils or {}
        local n = #vm.untils + 1
        vm.untils[n] = { deadline = st.deadline, depth = #frames, sp = sp, loop = pc + 1, exit = pc + 4 }
        st.ui = n
      end
      pc = pc + 1
    elseif op == "WU_CALL" then
      stack[sp + 1] = stack[sp].f
      sp = sp + 1
      pc = pc + 1
    elseif op == "WU_TEST" then
      local r = stack[sp]
      stack[sp] = nil
      sp = sp - 1
      local st = stack[sp]
      local done = truthy(r) or (st.deadline and host.tick() >= st.deadline)
      if done then
        stack[sp] = truthy(r) and r or V.none()
        vm.until_wait = nil
        if st.ui and vm.untils then
          for j = #vm.untils, st.ui, -1 do vm.untils[j] = nil end
        end
        pc = pc + 1
      else
        -- check again next tick
        pc = ins[2]
        vm.status = "waiting"
        vm.wake_tick = host.tick() + 1
        vm.until_wait = true
        break
      end
    elseif op == "DEL_L" then
      locals[ins[2]] = nil
      pc = pc + 1
    elseif op == "DEL_G" then
      vars[ins[2]] = nil
      pc = pc + 1
    elseif op == "WAIT" then
      if vm.hmain then
        err_out("wait() can't be used in an event handler (handlers can't wait)")
        return executed
      end
      local n = stack[sp]
      if V.is_ref(n) then n = deref(vm, host, n) end
      if not V.intlike(n) and not V.is_float(n) then
        err_out("wait() needs a number of ticks")
        return executed
      end
      n = V.num(n)
      if n ~= n then
        err_out("wait() needs a number of ticks, got nan")
        return executed
      end
      n = floor(n)
      if n < 1 then
        err_out("wait() needs n >= 1, got " .. n)
        return executed
      end
      stack[sp] = V.none()
      pc = pc + 1
      vm.status = "waiting"
      vm.wake_tick = host.tick() + n
      vm.until_wait = nil
      break
    elseif op == "WAIT_EV" then
      -- args: [names... | name [value]] timeout ; see M.check_wait
      local kind, chan, count = ins[2], ins[3], ins[4]
      if vm.hmain then
        -- (ins[5]: the program says wait_until, see engine_waits in script/optimizer.lua)
        err_out("wait_" .. (ins[5] or kind) .. "() can't be used in an event handler (handlers can't wait)")
        return executed
      end
      local timeout = stack[sp]
      local w, first = read_event(ctx, stack, sp - 1, kind, chan, count, "wait_", vm.whole_waits and vm.whole_waits[pc])
      if not w then
        err_out(first)
        return executed
      end
      if V.is_ref(timeout) then timeout = deref(vm, host, timeout) end
      if not V.is_none(timeout) then
        if not (V.intlike(timeout) or V.is_float(timeout)) then
          err_out("timeout must be a number of ticks")
          return executed
        end
        w.deadline = host.tick() + math.max(0, floor(V.num(timeout)))
      end
      for i = first + 1, sp do stack[i] = nil end
      sp = first + 1
      stack[sp] = V.none()
      pc = pc + 1
      snapshot(vm, host, w)
      local r = M.check_wait(vm, host, w, true)
      if r == nil and w.deadline and host.tick() >= w.deadline then r = V.none() end -- timeout=0: check once
      if r ~= nil then
        stack[sp] = r
      else
        vm.wait = w
        vm.status = "waiting"
        vm.wake_tick = nil
        break
      end
    elseif op == "ON_EV" then
      -- args: [names... | name [value]] handler ; installs an event handler (spec 6.2)
      local kind, chan, count = ins[2], ins[3], ins[4]
      local name = "on_" .. kind
      local f = stack[sp]
      if vm.no_handlers then
        err_out(name .. "() works in a program, not in the console")
        return executed
      end
      if type(f) ~= "table" or f.t ~= "func" then
        err_out(name .. "() needs a function as its last argument, got " .. typename(f))
        return executed
      end
      local hs = vm.handlers or {}
      if #hs >= M.MAX_HANDLERS then
        err_out("too many event handlers (" .. M.MAX_HANDLERS .. "), remove some with unhook(h)")
        return executed
      end
      local w, first = read_event(ctx, stack, sp - 1, kind, chan, count, "on_", vm.whole_waits and vm.whole_waits[pc])
      if not w then
        err_out(first)
        return executed
      end
      snapshot(vm, host, w)
      vm.hseq = (vm.hseq or 0) + 1
      w.id, w.f, w.pc, w.h = vm.hseq, f, pc, true
      if kind == "power" then w.prev = true end -- fires when power comes back, not at install
      hs[#hs + 1] = w
      vm.handlers = hs
      for i = first + 1, sp do stack[i] = nil end
      sp = first + 1
      stack[sp] = w.id
      pc = pc + 1
    elseif op == "BREAK" then -- breakpoint(): stop here for the host to pause
      pc = pc + 1
      if not vm.no_break then
        vm.stepped, vm.hit_break = true, lines[pc - 1] or 0
        vm.cur = pc
        break
      end
    elseif op == "ASSERT" then -- a failed assert: its message is on the stack. Stops like breakpoint()
      local msg = "Assertion failure: " .. cut(V.str(stack[sp]), MAX_ERROR)
      pc = pc + 1
      M.log(vm, M.stamp(host.tick()) .. " " .. msg)
      if not vm.no_break then
        vm.assertion = msg -- until it goes on
        vm.stepped, vm.hit_break = true, lines[pc - 1] or 0
        vm.cur = pc
        break
      end
    elseif op == "HALT" then
      if pc == vm.main_end and not vm.hmain and vm.handlers and vm.handlers[1] then
        -- the end of the main program: its event handlers keep it running (spec 6.2)
        vm.status = "waiting"
        vm.idle = true
        vm.wake_tick = nil
        M.log(vm, M.stamp(host.tick()) .. " end of program, waiting for events")
        break
      end
      vm.status = "halted"
      pc = pc + 1
      break
    else
      err_out("internal: bad opcode " .. tostring(op))
      return executed
    end
  end

  vm.pc, vm.sp = pc, sp
  executed = executed + V.steps + floor(V.ops / 4)
  V.ops = 0
  if executed > budget then vm.debt = executed - budget end
  return executed
end

-- Names a wait accepts for "some signal on the wire": ANY_SIGNAL in programs, or the
-- vanilla Anything signal by name.
M.ANY_NAMES = { ["signal-anything"] = true, ["virtual:signal-anything"] = true }
-- ... and for "all signals on the wire": EVERY_SIGNAL, or the vanilla Everything signal.
M.EVERY_NAMES = { ["signal-everything"] = true, ["virtual:signal-everything"] = true }

local function sig_result(host, key, sig, v)
  local name = host.signal_name and host.signal_name(key, sig) or V.short_signal(key)
  return V.tuple({ name, v }, 2)
end

-- What changed on a wire since w.snap: the wire now and the changed keys, sorted, or nil.
local function changes(host, w)
  local v, entries, ekeys = wire_values(host, w.chan)
  local keys = {}
  for k, value in pairs(v) do if w.snap[k] ~= value then keys[#keys + 1] = k end end
  for k in pairs(w.snap) do if v[k] == nil then keys[#keys + 1] = k end end
  if #keys == 0 then return nil end
  table.sort(keys)
  return wire_signals(v, entries, ekeys), keys
end

-- Checks an event wait. Returns the value wait_*() gives back when it fires,
-- or nil to keep waiting. `first` is the check made when the call starts:
-- thresholds, wait_any and wait_power can fire at once, changes can't.
local function check_any(host, w, first, held)
  local kind = w.kind
  if kind == "signal" then
    if first then return nil end
    local now, keys = changes(host, w)
    if not now then return nil end
    local k = keys[1]
    local r = sig_result(host, k, now.s[k] or w.snap_s[k], now.v[k] or 0)
    if w.h then w.snap, w.snap_s = now.v, now.s end
    return r
  end
  local v, entries, ekeys = wire_values(host, w.chan)
  local cmp = CMP[kind]
  local first_key -- of those that pass, in iteration order
  for k, value in pairs(v) do
    if (kind == "any" or cmp(value, w.value)) and (first_key == nil or k < first_key) then first_key = k end
  end
  if not first_key then return nil end
  if held then return true end
  return sig_result(host, first_key, wire_signals(v, entries, ekeys).s[first_key], v[first_key])
end

-- EVERY_SIGNAL: fires when every signal on the wire passes the comparison, and
-- (like vanilla Everything) at once on an empty wire. Returns the list of
-- (sig, v) on the wire, in iteration order ([] when it was empty).
local function check_every(host, w, held)
  local v, entries, ekeys = wire_values(host, w.chan)
  local cmp = CMP[w.kind]
  for _, value in pairs(v) do
    if not cmp(value, w.value) then return nil end
  end
  if held then return true end
  local now = wire_signals(v, entries, ekeys)
  local keys = V.sorted_keys(v)
  local out = {}
  for i, k in ipairs(keys) do out[i] = sig_result(host, k, now.s[k], now.v[k]) end
  return V.list(out, #keys)
end

-- `held`: w is a handler whose condition was true at the last check too. It can't fire, so instead of the
-- value for its call (a sorted list of the whole wire, for some) this returns only true.
function M.check_wait(vm, host, w, first, held)
  local kind = w.kind
  if w.any then return check_any(host, w, first, held) end
  if w.every then return check_every(host, w, held) end
  if kind == "empty" or kind == "nonempty" then
    -- cheap while waiting: only looks for the first non-zero entry, no per-signal work, but the
    -- engine still hands over the whole wire, so a check costs 1 step per 16 signals
    local entries = read_all(host, w.chan)
    local has = false
    if entries then
      V.touch(floor(#entries / 4))
      for i = 1, #entries do
        if entries[i].count ~= 0 then has = true break end
      end
      if has and w.chan == "both" then
        -- a signal that is +5 on red and -5 on green isn't there, as in len(input)
        local sum = {}
        for i = 1, #entries do
          local key = signal_key(entries[i].signal)
          sum[key] = int32.wrap((sum[key] or 0) + entries[i].count)
        end
        has = false
        for _, v in pairs(sum) do if v ~= 0 then has = true break end end
      end
    end
    if kind == "empty" then return (not has) or nil end
    if not has then return nil end
    if held then return true end
    -- fired: return the wire, like wait_change (V.touch is only paid now)
    local now = vec_read(vm, host, w.chan)
    local out = {}
    local keys = V.sorted_keys(now.v)
    for i, k in ipairs(keys) do out[i] = sig_result(host, k, now.s[k], now.v[k]) end
    if #keys == 0 then return nil end -- red and green cancel out
    return V.list(out, #keys)
  end
  if kind == "timer" then
    -- keeps its beat: a late call (busy program, no power) is made once, and the ones after it are on time
    local late = host.tick() - w.next
    if late < 0 then return nil end
    w.next = w.next + (floor(late / w.every_ticks) + 1) * w.every_ticks
    return true
  elseif kind == "power" then
    if host.full_power == nil or host.full_power() then return true end
    return nil
  elseif kind == "change" then
    if first then return nil end
    local now, keys = changes(host, w)
    if not now then return nil end
    local changed = {}
    for i, k in ipairs(keys) do
      local sig = now.s[k] or w.snap_s and w.snap_s[k]
      local name = (sig and host.signal_name) and host.signal_name(k, sig) or V.short_signal(k)
      changed[i] = V.tuple({ name, now.v[k] or 0 }, 2)
    end
    if w.h then w.snap, w.snap_s = now.v, now.s end
    return V.list(changed, #keys)
  elseif kind == "signal" then
    if first then return nil end
    local s = w.sigs[1]
    local v = host.read(w.chan, s.sig) or 0
    if v ~= w.snap then
      if w.h then w.snap = v end
      return sig_result(host, s.key, s.sig, v)
    end
    return nil
  elseif kind == "any" then
    for _, s in ipairs(w.sigs) do
      local v = host.read(w.chan, s.sig) or 0
      if v ~= 0 then return held or sig_result(host, s.key, s.sig, v) end
    end
    return nil
  else
    local s = w.sigs[1]
    local v = host.read(w.chan, s.sig) or 0
    if CMP[kind](v, w.value) then return held or sig_result(host, s.key, s.sig, v) end
    return nil
  end
end

-- namer(key, SignalID) -> string is optional (the GUI passes signals.name_of).
local function describe_wait(w, namer)
  local names = {}
  for i, s in ipairs(w.sigs or {}) do
    names[i] = namer and namer(s.key, s.sig) or V.short_signal(s.key)
  end
  if w.any then names = { "ANY_SIGNAL" } end
  if w.every then names = { "EVERY_SIGNAL" } end
  local what = ({ change = "any input change", power = "full power", signal = "a change of ",
    empty = "an empty wire", nonempty = "a signal on the wire",
    any = "any of ", lt = "< ", gt = "> ", lte = "<= ", gte = ">= ", eq = "== ", neq = "!= " })[w.kind]
  if w.kind == "signal" or w.kind == "any" then return what .. table.concat(names, ", ") end
  if w.value then return names[1] .. " " .. what .. tostring(w.value) end
  return what
end
M.describe_wait = describe_wait

-- A wait_until with a timeout whose f() is still running when the deadline
-- passes (f is long, or blocked in another wait) is abandoned: f's frames
-- and stack are dropped and wait_until returns None. One parked between
-- checks (waiting in WU_TEST for the next tick) is left to WU_TEST, which
-- calls f once more on the deadline tick.
expire_untils = function(vm, now)
  local us = vm.untils
  if not us then return end
  for i = 1, #us do
    local u = us[i]
    if now >= u.deadline then
      local parked = vm.status == "waiting" and not vm.wait and #vm.frames == u.depth and vm.pc == u.loop
      if not parked then
        local frames, stack = vm.frames, vm.stack
        for j = #frames, u.depth + 1, -1 do frames[j] = nil end
        for j = vm.sp, u.sp + 1, -1 do stack[j] = nil end
        vm.sp = u.sp
        stack[u.sp] = V.none()
        vm.pc = u.exit
        for j = #us, i, -1 do us[j] = nil end
        vm.wait, vm.wake_tick, vm.until_wait = nil, nil, nil
        vm.status = "running"
        return
      end
    end
  end
end

-- The processor has no power or is frozen this tick, so it doesn't run or check its handlers.
-- on_power fires again when it runs with full power again (spec 6.2).
function M.unpowered(vm)
  local hs = vm.handlers
  for i = 1, hs and #hs or 0 do
    if hs[i].kind == "power" then hs[i].prev = false end
  end
end

-- Pause / resume. A paused VM keeps its place, variables and outputs; the
-- host just doesn't step it (see M.wake / M.run). Every tick deadline it
-- holds (wait(n), on_timer, timeout= of the event waits and of wait_until) is moved
-- later by the paused time on resume, so a pause doesn't eat into them.
function M.pause(vm, now)
  if vm.paused or (vm.status ~= "running" and vm.status ~= "waiting") then return false end
  vm.paused = true
  vm.paused_at = now
  vm.step_line, vm.stepped = nil, nil
  return true
end

-- Step: resume a paused VM until it reaches another source line. run() stops
-- there with vm.stepped set; the host then pauses it again (M.pause). The
-- step can span ticks when the line waits.
function M.step(vm, now)
  if not vm.paused then return false end
  M.resume(vm, now)
  vm.step_line = vm.lines[vm.pc] or 0
  return true
end

function M.resume(vm, now)
  if not vm.paused then return false end
  local d = now - (vm.paused_at or now)
  vm.paused, vm.paused_at, vm.assertion = nil, nil, nil
  vm.step_line, vm.stepped = nil, nil
  if d > 0 then
    if vm.wake_tick then vm.wake_tick = vm.wake_tick + d end
    if vm.wait and vm.wait.deadline then vm.wait.deadline = vm.wait.deadline + d end
    for _, u in ipairs(vm.untils or {}) do u.deadline = u.deadline + d end
    for _, h in ipairs(vm.handlers or {}) do
      if h.next then h.next = h.next + d end -- on_timer
    end
    local m = vm.hmain -- a handler call was running: the main program's wait moves too
    if m then
      if m.wake_tick then m.wake_tick = m.wake_tick + d end
      if m.wait and m.wait.deadline then m.wait.deadline = m.wait.deadline + d end
    end
    for i = 1, vm.sp do -- wait_until states on the stack
      local x = vm.stack[i]
      if type(x) == "table" and x.t == "until" and x.deadline then x.deadline = x.deadline + d end
    end
  end
  return true
end

-- Checks the main program's own wait: wait(n)'s tick, or an event wait. Event
-- checks add their cost (wait_change reads the whole wire) to vm.debt. paying:
-- still paying off earlier checks, so the event isn't checked this tick (the
-- timeout still is). charge: add the cost to vm.debt. Returns true if an event was checked.
wake_main = function(vm, now, host, paying, charge)
  local w = vm.wait
  if not w then
    if vm.wake_tick and now >= vm.wake_tick then
      vm.status = "running"
      vm.wake_tick = nil
    end
    return false
  end
  if not host then return false end
  local r
  if not paying then
    V.ops = 0
    local ok, res = pcall(M.check_wait, vm, host, w, false)
    local cost = floor(V.ops / 4)
    V.ops = 0
    if not ok then
      local msg = type(res) == "table" and res.vm_error or ("internal error: " .. tostring(res))
      vm.wait = nil
      fail(vm, vm.pc - 1, msg, host)
      return false
    end
    r = res
    if charge then vm.debt = (vm.debt or 0) + cost end
  end
  if r == nil and w.deadline and now >= w.deadline then r = V.none() end
  if r ~= nil then
    vm.stack[vm.sp] = r
    vm.wait = nil
    vm.status = "running"
  end
  return not paying
end

-- Called each tick before run(): checks the event handlers and starts their
-- queued calls (spec 6.2), wakes a waiting VM when its time has come or its
-- event fired, and enforces wait_until timeouts. Event checks need `host`.
-- They cost no steps, except that whole-wire reads (wait_change, ANY_SIGNAL,
-- ...) pay 1 step per 4 signals out of this tick's `budget`: a check that
-- costs more than the budget leaves debt, and checks are skipped until it is
-- paid off. Without `budget` (tests) checks are free.
-- A check of the handlers that costs a whole tick's budget leaves a running
-- program no steps. If that happens at two checks in a row (vm.heavy: the last
-- one did), a steady input could stop the program forever. So from then on the
-- next check waits until the program had a tick with all of its steps, or two
-- ticks with some (vm.starved: how many ticks are left).
function M.wake(vm, now, host, budget)
  if vm.paused or (vm.status ~= "running" and vm.status ~= "waiting") then return end
  local hs = vm.handlers
  local has_handlers = hs ~= nil and hs[1] ~= nil
  local paying = false
  if budget and (vm.debt or 0) >= budget and (has_handlers or (vm.wait and not vm.hmain)) then
    paying = true -- still paying for earlier checks: skip them this tick
    -- a VM that runs this tick pays in run() (run_inner takes the debt off its budget)
    if vm.status ~= "running" then vm.debt = vm.debt - budget end
  end
  if vm.starved and not paying then
    if vm.status == "running" and has_handlers then
      paying = true
      vm.starved = (vm.debt or 0) > 0 and vm.starved > 1 and vm.starved - 1 or nil
    else
      vm.starved = nil
    end
  end
  local checked = false
  if not vm.hmain then expire_untils(vm, now) end
  if vm.idle and not vm.hmain and not has_handlers then
    -- reached its end, and its last handler was removed (unhook() in the console)
    vm.idle = nil
    vm.status = "halted"
    return
  end
  if host and has_handlers and not paying then
    V.ops = 0
    caching = true
    local ok, res = pcall(check_handlers, vm, host)
    caching, all_cache = false, nil
    local cost = floor(V.ops / 4)
    V.ops = 0
    if not ok then
      local msg = type(res) == "table" and res.vm_error or ("internal error: " .. tostring(res))
      fail(vm, vm.pc, msg, host)
      return
    end
    if budget then
      vm.debt = (vm.debt or 0) + cost
      if cost < budget then vm.heavy = nil
      elseif vm.status == "running" then
        if vm.heavy then vm.starved = 2 end
        vm.heavy = true
      end
    end
    checked = true
  end
  if host and not paying and not vm.hmain and vm.status == "waiting" and vm.hq and vm.hq[1] then
    -- the main program is parked in a wait: run the queued handler calls first
    suspend_main(vm)
    local ctx = make_ctx(vm, host)
    V.ops = 0
    local ok, entered, epc, e = pcall(enter_handlers, vm, ctx)
    local cost = V.steps + floor(V.ops / 4)
    V.ops = 0
    V.name_of, V.deref = nil, nil
    if budget then vm.debt = (vm.debt or 0) + cost end
    if not ok then
      epc, e = vm.pc, type(entered) == "table" and entered.vm_error or ("internal error: " .. tostring(entered))
      entered = nil
    end
    if entered == nil then
      fail(vm, epc, e, host)
      return
    end
    if not entered then restore_main(vm) end -- only builtin handlers: done already
  end
  if not vm.hmain and vm.status == "waiting" then
    if wake_main(vm, now, host, paying, budget ~= nil) then checked = true end
  end
  if checked and budget and vm.status ~= "running" then
    vm.debt = math.max(0, (vm.debt or 0) - budget) -- not running this tick: the budget pays off debt
  end
end

return M
