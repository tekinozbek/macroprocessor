-- Native builtins, math functions and methods.
-- Each function: f(ctx, args, nargs, kw) -> value  or  nil, error message.
--   ctx = { vm, host, name_of = function(key, SignalID) -> string, resolve = function(str) }
--   args[1..nargs] positional, kw = { name -> value } or nil
-- Functions charge steps for work proportional to collection sizes (V.touch, V.charge).

local V = require("script.values")
local int32 = require("script.int32")
local text = require("script.text")
local help = require("script.help")

local M = {}

local floor = math.floor
local F = V.float
local num, intlike, is_float, is_numeric = V.num, V.intlike, V.is_float, V.is_numeric
local typename = V.typename

-- The quality of a wire's signal: from its SignalID, else from its key.
local function signal_quality(key, sig)
  return (sig and sig.quality) or key:match("@([^@]+)$") or "normal"
end

local function argn(name, nargs, lo, hi)
  if nargs < lo or (hi and nargs > hi) then
    local want
    if hi == nil then want = "at least " .. lo
    elseif lo == hi then want = tostring(lo)
    else want = lo .. " to " .. hi end
    return name .. "() takes " .. want .. " argument(s), got " .. nargs
  end
end

local function no_kw(name, kw)
  if kw and next(kw) then return name .. "() takes no keyword arguments" end
end

local function kw_only(name, kw, allowed)
  if not kw then return end
  local bad
  for k in pairs(kw) do -- (the first in sorted order, so the message never depends on table order)
    if not allowed[k] and (bad == nil or k < bad) then bad = k end
  end
  if bad then return name .. "() got an unexpected keyword argument '" .. bad .. "'" end
end

local function check_int(name, x, what)
  if V.is_ref(x) then x = V.deref(x) end -- l.pop(s): a reference acts as its value
  if not intlike(x) then
    return nil, name .. "() " .. (what or "argument") .. " must be an int, not " .. typename(x)
  end
  return num(x)
end

local function array_of(ctx, x)
  local arr, e = V.to_array(x, ctx.name_of)
  if not arr then return nil, e end
  V.charge(floor(arr.n / 4))
  return arr
end
M.array_of = array_of

local TOO_LONG = "list too long (over 100,000 items)"

-- A list (or tuple) of what array_of gives, or nil and the error. A set, a dict and repr() of a text can
-- have more items than a list.
local function list_from_array(arr, t)
  if arr.n > V.MAX_LEN then return nil, (t or "list") .. " too long (over 100,000 items)" end
  local r = { t = "list", n = arr.n }
  for i = 1, arr.n do r[i] = arr[i] end
  return r
end

local function to_lua_number(name, x)
  if is_numeric(x) then return num(x) end
  return nil, name .. "() needs a number, not " .. typename(x)
end

-- sort helper: stable merge sort with a comparison that can fail
-- With keys, arr holds indices into keys and those are compared.
--
-- Every comparison in the merge sort is charged as work (V.touch), so one sort can't
-- run past MAX_OPS. Sorts of plain ints or strings, and sorts by int keys, use
-- table.sort instead: it compares in C, about ten times faster, and needs no Lua
-- comparison function.
local TIE = 2097152 -- 2^21: an int key and a position packed into one exact number (below 2^53)
local SORT_COMPARE = 4 -- work units per comparison in the merge sort (about 1 microsecond)

local function sort_fast(arr, n, reverse, keys)
  local t = {}
  if keys then
    if n > TIE then return false end -- (a position would not fit)
    -- int keys: sort key * TIE + position, which keeps equal keys in their order (stable)
    for i = 1, n do
      local k = keys[arr[i]]
      if type(k) ~= "number" or k ~= floor(k) or k >= 2147483648 or k < -2147483648 then return false end
      t[i] = k * TIE + (reverse and (n - i) or (i - 1))
    end
    table.sort(t)
    local items = {}
    for i = 1, n do items[i] = arr[i] end
    for i = 1, n do
      local e = reverse and t[n - i + 1] or t[i]
      local pos = e % TIE
      arr[i] = items[reverse and (n - pos) or (pos + 1)]
    end
    return true
  end
  -- plain values: all ints, all floats (no NaN) or all strings. Equal ones can't be told
  -- apart, so stability doesn't matter.
  local first = arr[1]
  local ty = type(first)
  local floats = ty == "table" and first.t == "float"
  if ty ~= "number" and ty ~= "string" and not floats then return false end
  for i = 1, n do
    local v = arr[i]
    if floats then
      -- NaN breaks table.sort; -0.0 and 0.0 compare equal but print differently
      if type(v) ~= "table" or v.t ~= "float" or v.v ~= v.v or (v.v == 0 and 1 / v.v < 0) then return false end
      t[i] = v.v
    elseif type(v) ~= ty then
      return false
    else
      t[i] = v
    end
  end
  table.sort(t)
  for i = 1, n do
    local v = reverse and t[n - i + 1] or t[i]
    arr[i] = floats and { t = "float", v = v } or v
  end
  return true
end

local function sort_values(arr, n, reverse, keys)
  if n < 2 then return nil end
  if sort_fast(arr, n, reverse, keys) then return nil end
  local err
  local function lt(a, b)
    if err then return false end
    V.touch(SORT_COMPARE)
    if keys then a, b = keys[a], keys[b] end
    local r, e = V.compare("<", a, b)
    if r == nil then err = e return false end
    return r
  end
  -- insertion/merge sort (stable)
  local function merge_sort(lo, hi, tmp)
    if hi - lo < 1 then return end
    local mid = floor((lo + hi) / 2)
    merge_sort(lo, mid, tmp)
    merge_sort(mid + 1, hi, tmp)
    local i, j, k = lo, mid + 1, lo
    while i <= mid and j <= hi do
      local take_right
      if reverse then take_right = lt(arr[i], arr[j]) else take_right = lt(arr[j], arr[i]) end
      if take_right then tmp[k] = arr[j]; j = j + 1 else tmp[k] = arr[i]; i = i + 1 end
      k = k + 1
    end
    while i <= mid do tmp[k] = arr[i]; i = i + 1; k = k + 1 end
    while j <= hi do tmp[k] = arr[j]; j = j + 1; k = k + 1 end
    for x = lo, hi do arr[x] = tmp[x] end
  end
  merge_sort(1, n, {})
  return err
end

local FUNCS = {}
M.FUNCS = FUNCS
-- Builtins that take no arguments: as event handlers they are called with none (vm.lua).
M.NO_ARGS = { tick = true, cls = true }

FUNCS.print = function(ctx, args, nargs, kw)
  local e = kw_only("print", kw, { sep = true, ["end"] = true })
  if e then return nil, e end
  local sep = kw and kw.sep
  if V.is_none(sep) then sep = nil end
  if sep ~= nil and type(sep) ~= "string" then return nil, "print() sep must be a string" end
  local ending = kw and kw["end"]
  if V.is_none(ending) then ending = nil end
  if ending ~= nil and type(ending) ~= "string" then return nil, "print() end must be a string" end
  local parts = {}
  for i = 1, nargs do parts[i] = V.str(args[i]) end
  local text = table.concat(parts, sep or " ")
  -- end="" (or any end without a newline) joins the next print onto the same console line
  ctx.print(text, ending)
  return V.none()
end

-- display(x, ...) sets the text shown above the processor and on the map (script/display.lua draws it).
-- Without a text it is taken away. world=False: not above the processor. tag=True: on the map too.
local cut = require("script.text").cut
M.MAX_DISPLAY = 200 -- bytes, a longer text is cut
FUNCS.display = function(ctx, args, nargs, kw)
  local e = kw_only("display", kw, { sep = true, world = true, tag = true })
  if e then return nil, e end
  local sep = kw and kw.sep
  if V.is_none(sep) then sep = nil end
  if sep ~= nil and type(sep) ~= "string" then return nil, "display() sep must be a string" end
  local parts = {}
  for i = 1, nargs do parts[i] = V.str(args[i]) end
  local text = table.concat(parts, sep or " ")
  text = cut(text, M.MAX_DISPLAY)
  local vm = ctx.vm.program_vm or ctx.vm -- in the console: the running program
  text = text:find("[^\n]") and text or nil
  vm.display = (not kw or kw.world == nil or V.truthy(kw.world)) and text or nil
  vm.display_map = kw and kw.tag ~= nil and V.truthy(kw.tag) and text or nil
  return V.none()
end

-- unhook(h) removes the event handler an on_*() call returned; unhook() removes them all (spec 6.2)
FUNCS.unhook = function(ctx, args, nargs, kw)
  local e = argn("unhook", nargs, 0, 1) or no_kw("unhook", kw)
  if e then return nil, e end
  local vm = ctx.vm.program_vm or ctx.vm -- in the console: the running program
  if nargs == 0 then
    vm.handlers, vm.hq = nil, nil
    return V.none()
  end
  local id = args[1]
  if type(id) ~= "number" or id ~= floor(id) then
    return nil, "unhook() needs a handle from an on_*() call, got " .. V.typename(id)
  end
  local hs = vm.handlers
  for i = 1, hs and #hs or 0 do
    if hs[i].id == id then
      table.remove(hs, i)
      local q = vm.hq
      for j = q and #q or 0, 1, -1 do
        if q[j].id == id then table.remove(q, j) end
      end
      return true
    end
  end
  return false
end

FUNCS.tick = function(ctx, args, nargs, kw)
  local e = argn("tick", nargs, 0, 0) or no_kw("tick", kw)
  if e then return nil, e end
  return int32.wrap(ctx.host.tick())
end

-- quality_of(sig): the quality of a signal name, "normal" when it has no @quality
FUNCS.quality_of = function(ctx, args, nargs, kw)
  local e = argn("quality_of", nargs, 1, 1) or no_kw("quality_of", kw)
  if e then return nil, e end
  local name = args[1]
  if type(name) ~= "string" then
    return nil, "quality_of() takes a signal name, e.g. quality_of(\"iron-plate@rare\"), not " .. typename(name)
  end
  local key, sig = ctx.resolve(name)
  if not key then return nil, sig end
  return signal_quality(key, sig)
end

FUNCS.len = function(ctx, args, nargs, kw)
  local e = argn("len", nargs, 1, 1) or no_kw("len", kw)
  if e then return nil, e end
  local x = args[1]
  local t = typename(x)
  if t == "str" then return #x end
  if t == "list" or t == "tuple" or t == "dict" or t == "set" then return x.n end
  if t == "range" then
    local n = V.range_len(x)
    if n > 2147483647 then return nil, "range too large for len() (over 2147483647 items)" end
    return n
  end
  if t == "signals" then
    local n = 0
    for _ in pairs(x.v) do n = n + 1 end
    return n
  end
  return nil, "object of type '" .. t .. "' has no len()"
end

FUNCS.range = function(ctx, args, nargs, kw)
  local e = argn("range", nargs, 1, 3) or no_kw("range", kw)
  if e then return nil, e end
  local vals = {}
  for i = 1, nargs do
    local v, err = check_int("range", args[i])
    if v == nil then return nil, err end
    vals[i] = v
  end
  local start, stop, step = 0, vals[1], 1
  if nargs >= 2 then start, stop = vals[1], vals[2] end
  if nargs == 3 then step = vals[3] end
  if step == 0 then return nil, "range() step must not be zero" end
  return { t = "range", start = start, stop = stop, step = step }
end

FUNCS.abs = function(ctx, args, nargs, kw)
  local e = argn("abs", nargs, 1, 1) or no_kw("abs", kw)
  if e then return nil, e end
  local x = args[1]
  if intlike(x) then return int32.wrap(math.abs(num(x))) end
  if is_float(x) then return F(math.abs(x.v)) end
  return nil, "bad operand type for abs(): '" .. typename(x) .. "'"
end

local function minmax(name, want_less)
  return function(ctx, args, nargs, kw)
    local e = kw_only(name, kw, { default = true })
    if e then return nil, e end
    if nargs == 0 then return nil, name .. "() expected at least 1 argument" end
    local arr
    if nargs == 1 then
      local err
      arr, err = array_of(ctx, args[1])
      if not arr then return nil, err end
      if arr.n == 0 then
        if kw and kw.default ~= nil then return kw.default end
        return nil, name .. "() arg is an empty sequence"
      end
    else
      arr = { n = nargs }
      for i = 1, nargs do arr[i] = args[i] end
    end
    local best = arr[1]
    for i = 2, arr.n do
      local r, err = V.compare(want_less and "<" or ">", arr[i], best)
      if r == nil then return nil, err end
      if r then best = arr[i] end
    end
    return best
  end
end
FUNCS.min = minmax("min", true)
FUNCS.max = minmax("max", false)

FUNCS.sum = function(ctx, args, nargs, kw)
  local e = argn("sum", nargs, 1, 2) or no_kw("sum", kw)
  if e then return nil, e end
  local arr, err = array_of(ctx, args[1])
  if not arr then return nil, err end
  local total = 0
  if nargs >= 2 then total = args[2] end
  if type(total) == "string" then return nil, "sum() can't sum strings, use ''.join(seq) instead" end
  local tt = typename(total)
  if tt == "list" or tt == "tuple" then
    -- sum(lists, []): append into one new list instead of copying it again for every +
    local r = { t = tt, n = 0 }
    for i = 1, total.n do r[i] = total[i] end
    r.n = total.n
    for i = 1, arr.n do
      local item = arr[i]
      if typename(item) ~= tt then
        local _, e2 = V.binop("+", r, item) -- the same error + gives
        return nil, e2 or ("can only concatenate " .. tt)
      end
      if r.n + item.n > V.MAX_LEN then return nil, tt .. " too long (over 100,000 items)" end
      for j = 1, item.n do r[r.n + j] = item[j] end
      r.n = r.n + item.n
      V.touch(item.n)
    end
    V.touch(total.n)
    return r
  end
  for i = 1, arr.n do
    if type(arr[i]) == "string" then return nil, "sum() can't sum strings, use ''.join(seq) instead" end
    local r, e2 = V.binop("+", total, arr[i])
    if r == nil then return nil, e2 end
    total = r
  end
  return total
end

FUNCS.sorted = function(ctx, args, nargs, kw)
  local e = argn("sorted", nargs, 1, 1) or kw_only("sorted", kw, { reverse = true })
  if e then return nil, e end
  local arr, err = array_of(ctx, args[1])
  if not arr then return nil, err end
  if arr.n > V.MAX_LEN then return nil, TOO_LONG end
  V.charge(arr.n)
  local serr = sort_values(arr, arr.n, kw and kw.reverse and V.truthy(kw.reverse))
  if serr then return nil, serr end
  return list_from_array(arr)
end

-- sorted / min / max (and xs.sort, as "sort") with key=: the VM computed keys[i] for items[i].
function M.keyed(ctx, name, items, keys, kw)
  local n = items.n
  if name == "sorted" or name == "sort" then
    local e = kw_only(name, kw, { reverse = true })
    if e then return nil, e end
    local idx = {}
    for i = 1, n do idx[i] = i end
    V.charge(n)
    local serr = sort_values(idx, n, kw and kw.reverse and V.truthy(kw.reverse), keys)
    if serr then return nil, serr end
    local out = {}
    for i = 1, n do out[i] = items[idx[i]] end
    return V.list(out, n)
  end
  local e = kw_only(name, kw, { default = true })
  if e then return nil, e end
  if n == 0 then
    if kw and kw.default ~= nil then return kw.default end
    return nil, name .. "() arg is an empty sequence"
  end
  local best = 1
  for i = 2, n do
    local r, err = V.compare(name == "min" and "<" or ">", keys[i], keys[best])
    if r == nil then return nil, err end
    if r then best = i end
  end
  return items[best]
end

FUNCS.reversed = function(ctx, args, nargs, kw)
  local e = argn("reversed", nargs, 1, 1) or no_kw("reversed", kw)
  if e then return nil, e end
  local t = typename(args[1])
  if t == "dict" or t == "set" or t == "signals" then return nil, "'" .. t .. "' object is not reversible" end
  local arr, err = array_of(ctx, args[1])
  if not arr then return nil, err end
  if arr.n > V.MAX_LEN then return nil, TOO_LONG end
  local r = { t = "list", n = arr.n }
  for i = 1, arr.n do r[i] = arr[arr.n - i + 1] end
  return r
end

FUNCS.enumerate = function(ctx, args, nargs, kw)
  local e = argn("enumerate", nargs, 1, 2) or kw_only("enumerate", kw, { start = true })
  if e then return nil, e end
  if nargs >= 2 and kw and kw.start ~= nil then
    return nil, "enumerate() got multiple values for argument 'start'"
  end
  local arr, err = array_of(ctx, args[1])
  if not arr then return nil, err end
  local start = 0
  if nargs >= 2 then start = args[2] elseif kw and kw.start ~= nil then start = kw.start end
  if not intlike(start) then return nil, "enumerate() start must be an int" end
  start = num(start)
  if arr.n > V.MAX_LEN then return nil, TOO_LONG end
  local r = { t = "list", n = arr.n }
  for i = 1, arr.n do r[i] = V.tuple({ int32.wrap(start + i - 1), arr[i] }, 2) end
  return r
end

FUNCS.zip = function(ctx, args, nargs, kw)
  local e = no_kw("zip", kw)
  if e then return nil, e end
  local arrays, n = {}, nil
  for i = 1, nargs do
    local arr, err = array_of(ctx, args[i])
    if not arr then return nil, err end
    arrays[i] = arr
    if n == nil or arr.n < n then n = arr.n end
  end
  n = n or 0
  if n > V.MAX_LEN then return nil, TOO_LONG end
  local r = { t = "list", n = n }
  for i = 1, n do
    local tup = { t = "tuple", n = nargs }
    for j = 1, nargs do tup[j] = arrays[j][i] end
    r[i] = tup
  end
  return r
end

local function anyall(name, want)
  return function(ctx, args, nargs, kw)
    local e = argn(name, nargs, 1, 1) or no_kw(name, kw)
    if e then return nil, e end
    local arr, err = array_of(ctx, args[1])
    if not arr then return nil, err end
    for i = 1, arr.n do
      if V.truthy(arr[i]) == want then return want end
    end
    return not want
  end
end
FUNCS.any = anyall("any", true)
FUNCS.all = anyall("all", false)

FUNCS.list = function(ctx, args, nargs, kw)
  local e = argn("list", nargs, 0, 1) or no_kw("list", kw)
  if e then return nil, e end
  if nargs == 0 then return V.list() end
  local arr, err = array_of(ctx, args[1])
  if not arr then return nil, err end
  return list_from_array(arr)
end

FUNCS.tuple = function(ctx, args, nargs, kw)
  local e = argn("tuple", nargs, 0, 1) or no_kw("tuple", kw)
  if e then return nil, e end
  if nargs == 0 then return V.tuple() end
  local arr, err = array_of(ctx, args[1])
  if not arr then return nil, err end
  local r, long = list_from_array(arr, "tuple")
  if not r then return nil, long end
  r.t = "tuple"
  return r
end

FUNCS.set = function(ctx, args, nargs, kw)
  local e = argn("set", nargs, 0, 1) or no_kw("set", kw)
  if e then return nil, e end
  local s = V.new_set()
  if nargs == 0 then return s end
  local arr, err = array_of(ctx, args[1])
  if not arr then return nil, err end
  for i = 1, arr.n do
    local ok, e2 = V.set_add(s, arr[i])
    if not ok then return nil, e2 end
  end
  return s
end

FUNCS.dict = function(ctx, args, nargs, kw)
  local e = argn("dict", nargs, 0, 1)
  if e then return nil, e end
  local d = V.new_dict()
  local x = args[1]
  if x ~= nil then
    local t = typename(x)
    if t == "dict" then
      d = V.copy_keyed(x)
      V.charge(floor(x.n / 4))
    elseif t == "signals" then
      for _, k in ipairs(V.sorted_keys(x.v)) do V.dict_set(d, ctx.name_of(k, x.s[k]), x.v[k]) end
    else
      local arr, err = array_of(ctx, x)
      if not arr then return nil, err end
      for i = 1, arr.n do
        local pair = arr[i]
        local pt = typename(pair)
        if (pt ~= "tuple" and pt ~= "list") or pair.n ~= 2 then
          return nil, "dict() needs pairs of (key, value)"
        end
        local ok, e2 = V.dict_set(d, pair[1], pair[2])
        if not ok then return nil, e2 end
      end
    end
  end
  if kw then
    -- in the order they were written (the VM passes it in ctx.kw_order)
    local names = ctx.kw_order
    if not names then
      names = {}
      for k in pairs(kw) do names[#names + 1] = k end
      table.sort(names)
    end
    for _, k in ipairs(names) do V.dict_set(d, k, kw[k]) end
  end
  return d
end

FUNCS.str = function(ctx, args, nargs, kw)
  local e = argn("str", nargs, 0, 1) or no_kw("str", kw)
  if e then return nil, e end
  if nargs == 0 then return "" end
  return V.str(args[1])
end

FUNCS.repr = function(ctx, args, nargs, kw)
  local e = argn("repr", nargs, 1, 1) or no_kw("repr", kw)
  if e then return nil, e end
  local s = V.repr(args[1])
  if type(args[1]) == "string" then V.charge_text(#args[1]) end -- (a collection pays per element)
  return s
end

---------------------------------------------------------------------------
-- format(): Python's format mini-language
--   [[fill]align][sign][#][0][width][,|_][.precision][type]
---------------------------------------------------------------------------

local ALIGN = { ["<"] = true, [">"] = true, ["^"] = true, ["="] = true }

local function parse_spec(spec)
  local f = {}
  local i = 1
  if #spec >= 2 and ALIGN[spec:sub(2, 2)] then
    f.fill, f.align, i = spec:sub(1, 1), spec:sub(2, 2), 3
  elseif ALIGN[spec:sub(1, 1)] then
    f.align, i = spec:sub(1, 1), 2
  end
  local c = spec:sub(i, i)
  if c == "+" or c == "-" or c == " " then f.sign, i = c, i + 1 end
  if spec:sub(i, i) == "#" then f.alt, i = true, i + 1 end
  if spec:sub(i, i) == "0" then f.zero, i = true, i + 1 end
  local w = spec:match("^%d+", i)
  if w then f.width, i = tonumber(w), i + #w end
  c = spec:sub(i, i)
  if c == "," or c == "_" then f.group, i = c, i + 1 end
  if spec:sub(i, i) == "." then
    local pr = spec:match("^%d+", i + 1)
    if not pr then return nil, "format precision missing in '" .. spec .. "'" end
    f.prec, i = tonumber(pr), i + 1 + #pr
  end
  if i <= #spec then
    f.type, i = spec:sub(i, i), i + 1
  end
  if i <= #spec then return nil, "invalid format specifier '" .. spec .. "'" end
  if (f.width or 0) > 200 or (f.prec or 0) > 50 then return nil, "format width or precision too large (up to 200 and 50)" end
  return f
end

-- min: the zeros of a zero-filled width are digits too, so they are grouped: f"{1234:08,}" is 0,001,234
local function group_digits(digits, sep, every, min)
  local k = #digits
  while k + floor((k - 1) / every) < min do k = k + 1 end
  digits = string.rep("0", k - #digits) .. digits
  local out = digits
  local n = #digits
  if n <= every then return digits end
  local parts = {}
  local first = n % every
  if first > 0 then parts[1] = digits:sub(1, first) end
  for k = first + 1, n, every do parts[#parts + 1] = digits:sub(k, k + every - 1) end
  out = table.concat(parts, sep)
  return out
end

local function to_base(v, base)
  if v == 0 then return "0" end
  local digits = "0123456789abcdef"
  local out = {}
  while v > 0 do
    local d = v % base
    out[#out + 1] = digits:sub(d + 1, d + 1)
    v = (v - d) / base
  end
  return string.reverse(table.concat(out))
end

local function float_body(v, ty, prec, alt)
  if v ~= v then return "nan" end
  if v == math.huge then return "inf" end
  if ty == "f" or ty == "F" or ty == "%" then
    return string.format("%" .. (alt and "#" or "") .. "." .. (prec or 6) .. "f", v)
  elseif ty == "e" or ty == "E" then
    local s = string.format("%" .. (alt and "#" or "") .. "." .. (prec or 6) .. "e", v)
    return (s:gsub("e([+-])0*(%d%d)", "e%1%2"))
  elseif ty == "g" or ty == "G" then
    local p = prec or 6
    if p == 0 then p = 1 end
    local s = string.format("%" .. (alt and "#" or "") .. "." .. p .. "g", v)
    return (s:gsub("e([+-])0*(%d%d)", "e%1%2"))
  else -- no type: like str(), or general format when a precision is given
    if prec then
      -- as in Python: like "g", but a number without an exponent keeps a digit after the point
      local p = math.max(prec, 1)
      local hash = alt and "#" or ""
      local exp = tonumber(string.format("%." .. (p - 1) .. "e", v):match("e(.+)$"))
      if exp >= -4 and exp < p - 1 then
        local s = string.format("%" .. hash .. "." .. p .. "g", v)
        return s:find(".", 1, true) and s or s .. ".0"
      end
      local mantissa, e = string.format("%" .. hash .. "." .. (p - 1) .. "e", v):match("^(.-)(e.*)$")
      if not alt and mantissa:find(".", 1, true) then mantissa = mantissa:gsub("0+$", ""):gsub("%.$", "") end
      return mantissa .. e:gsub("e([+-])0*(%d%d)", "e%1%2")
    end
    return V.fmt_float(v)
  end
end

-- the width left for the digits of a zero-filled number, 0 without zero fill
local function zero_width(f, used)
  local zeros = f.align == "=" and f.fill == "0" or not f.align and f.zero and (f.fill or "0") == "0"
  return zeros and (f.width or 0) - used or 0
end

local function pad(f, sign, body, default_align)
  local align = f.align
  local fill = f.fill or " "
  if not align and f.zero and default_align == ">" then align, fill = "=", (f.fill or "0") end
  align = align or default_align
  local text = sign .. body
  local w = f.width or 0
  local need = w - #text
  if need <= 0 then return text end
  if align == "<" then return text .. string.rep(fill, need) end
  if align == ">" then return string.rep(fill, need) .. text end
  if align == "^" then
    local l = floor(need / 2)
    return string.rep(fill, l) .. text .. string.rep(fill, need - l)
  end
  return sign .. string.rep(fill, need) .. body -- "=": padding after the sign
end

function M.format_value(x, spec)
  if spec == "" then return V.str(x) end
  local f, e = parse_spec(spec)
  if not f then return nil, e end
  local ty = f.type
  local tn = typename(x)
  local numeric = intlike(x) or is_float(x)
  if not numeric or ty == "s" then
    if ty and ty ~= "s" then
      return nil, "unknown format code '" .. ty .. "' for " .. tn
    end
    if f.sign or f.group or f.alt then return nil, "sign, ',' and '#' are not allowed for " .. tn end
    local s = V.str(x)
    if f.prec then s = s:sub(1, f.prec) end
    if f.align == "=" then return nil, "'=' alignment not allowed for " .. tn end
    return pad(f, "", s, "<")
  end
  local v = num(x)
  if intlike(x) and (ty == nil or ty == "d" or ty == "n" or ty == "b" or ty == "o"
      or ty == "x" or ty == "X" or ty == "c") then
    if f.prec then return nil, "precision not allowed in integer format specifier" end
    if ty == "c" then
      if v < 0 or v > 255 then return nil, "%c arg not in range(256)" end
      return pad(f, "", string.char(v), "<")
    end
    local neg = v < 0
    local a = neg and -v or v
    local sign = neg and "-" or (f.sign == "+" and "+" or (f.sign == " " and " " or ""))
    local body, prefix, every
    if ty == "b" then body, prefix, every = to_base(a, 2), "0b", 4
    elseif ty == "o" then body, prefix, every = to_base(a, 8), "0o", 4
    elseif ty == "x" or ty == "X" then body, prefix, every = to_base(a, 16), "0x", 4
    else body, prefix, every = string.format("%d", a), "", 3 end
    if f.group then
      if f.group == "," and every == 4 then return nil, "cannot use ',' with '" .. ty .. "'" end
      body = group_digits(body, f.group, every, zero_width(f, #sign + (f.alt and #prefix or 0)))
    end
    if ty == "X" then body, prefix = body:upper(), "0X" end
    return pad(f, sign .. (f.alt and prefix or ""), body, ">")
  end
  if ty and not (ty == "f" or ty == "F" or ty == "e" or ty == "E" or ty == "g" or ty == "G" or ty == "%") then
    return nil, "unknown format code '" .. ty .. "' for float"
  end
  if ty == "%" then v = v * 100 end
  local neg = v < 0 or (v == 0 and 1 / v < 0)
  local sign = neg and "-" or (f.sign == "+" and "+" or (f.sign == " " and " " or ""))
  local body = float_body(neg and -v or v, ty, f.prec, f.alt)
  if f.group and body:match("^%d") then
    local ip, rest = body:match("^(%d+)(.*)$")
    body = group_digits(ip, f.group, 3, zero_width(f, #sign + #rest + (ty == "%" and 1 or 0))) .. rest
  end
  if ty == "F" or ty == "E" or ty == "G" then body = body:upper() end
  if ty == "%" then body = body .. "%" end
  return pad(f, sign, body, ">")
end

FUNCS.format = function(ctx, args, nargs, kw)
  local e = argn("format", nargs, 1, 2) or no_kw("format", kw)
  if e then return nil, e end
  local spec = args[2]
  if nargs < 2 then spec = "" end
  if type(spec) ~= "string" then return nil, "format() spec must be a string" end
  return M.format_value(args[1], spec)
end

-- joins the pieces of an f-string (all strings already)
FUNCS._join = function(ctx, args, nargs)
  local n = 0
  for i = 1, nargs do n = n + #args[i] end
  if n > V.MAX_STR then return nil, "string too large (over 100,000 characters)" end
  V.charge(floor(n / 64))
  return table.concat(args, "", 1, nargs)
end

FUNCS.cls = function(ctx, args, nargs, kw)
  local e = argn("cls", nargs, 0, 0) or no_kw("cls", kw)
  if e then return nil, e end
  ctx.clear_log()
  return V.none()
end

-- console: show an expression's value like a Python REPL (repr, None hidden)
FUNCS._repl = function(ctx, args, nargs)
  if nargs ~= 1 then return nil, "expected one expression" end
  if not V.is_none(args[1]) then ctx.print_raw(V.repr(args[1])) end
  return V.none()
end

-- help(topic): prints the help text without the time stamp. The compiler pushes the
-- topic (None for help()); the text is looked up here, so it isn't part of the bytecode.
-- vm.help_library: the programs the console can explain (control.lua, run_console).
FUNCS._help = function(ctx, args, nargs)
  local topic = args[1]
  if type(topic) ~= "string" then topic = nil end
  for line in (help.get(topic, ctx.vm.help_library) .. "\n"):gmatch("([^\n]*)\n") do ctx.print_raw(line) end
  return V.none()
end

FUNCS.int = function(ctx, args, nargs, kw)
  local e = argn("int", nargs, 0, 1) or no_kw("int", kw)
  if e then return nil, e end
  if nargs == 0 then return 0 end
  return V.to_int(args[1])
end

FUNCS.float = function(ctx, args, nargs, kw)
  local e = argn("float", nargs, 0, 1) or no_kw("float", kw)
  if e then return nil, e end
  if nargs == 0 then return F(0) end
  return V.to_float(args[1])
end

FUNCS.bool = function(ctx, args, nargs, kw)
  local e = argn("bool", nargs, 0, 1) or no_kw("bool", kw)
  if e then return nil, e end
  if nargs == 0 then return false end
  return V.truthy(args[1])
end

FUNCS.type = function(ctx, args, nargs, kw)
  local e = argn("type", nargs, 1, 1) or no_kw("type", kw)
  if e then return nil, e end
  return typename(args[1])
end

-- |x| rounded to nd decimals, exactly as Python does it: the double nearest to the exact
-- decimal value, halves to even. x >= 0 and finite. nil when the result is too large.
local function round_digits(x, nd)
  if x == 0 or nd > 323 then return x end
  if nd >= 0 and nd <= 22 then
    -- 10^nd is exact here; p + err is exactly x * 10^nd (Dekker's product)
    local m = 10.0 ^ nd
    local p = x * m
    if p >= 9007199254740992 then return x end -- x has no digits after the nd-th decimal
    local c = 134217729 * x
    local xh = c - (c - x)
    local xl = x - xh
    c = 134217729 * m
    local mh = c - (c - m)
    local ml = m - mh
    local err = ((xh * mh - p) + xh * ml + xl * mh) + xl * ml
    local n = floor(p)
    local d = p - n - 0.5
    if p == n and err < 0 then n, d = n - 1, 0.5 end
    if d > -err or (d == -err and n % 2 == 1) then n = n + 1 end
    return n / m
  end
  if nd < 0 and nd >= -22 then
    local m = 10.0 ^ -nd
    local r = math.fmod(x + 0.0, m)
    local up = r > m / 2 or (r == m / 2 and math.fmod(x + 0.0, 2 * m) >= m)
    if up then return x + (m - r) end
    return x - r
  end
  -- 10^nd isn't exact: let string.format round to the digits that stay
  -- (and x stays when half of 10^-nd is less than the step between doubles near x)
  local scaled = nd > 0 and x * 10.0 ^ math.min(nd, 300) * 10.0 ^ math.max(nd - 300, 0) or x / 10.0 ^ math.min(-nd, 308)
  if scaled >= 9007199254740992 then return x end
  local digits, exp = string.format("%.60e", x):match("^(.-)e(.*)$")
  local keep = nd + tonumber(exp) + 1
  if keep < 0 then return 0.0 end
  local r
  if keep == 0 then
    if digits <= "5." .. string.rep("0", 60) then return 0.0 end
    r = tonumber("1e" .. -nd)
  else
    r = tonumber(string.format("%." .. (keep - 1) .. "e", x))
  end
  if r == math.huge then return nil end
  return r
end

-- Python's round: half to even; ndigits -> float
FUNCS.round = function(ctx, args, nargs, kw)
  local e = argn("round", nargs, 1, 2) or no_kw("round", kw)
  if e then return nil, e end
  local x = args[1]
  if not is_numeric(x) then return nil, "round() needs a number, not " .. typename(x) end
  local v = num(x)
  local function half_even(y)
    local f = floor(y)
    local d = y - f
    if d > 0.5 then return f + 1 end
    if d < 0.5 then return f end
    if f % 2 == 0 then return f end
    return f + 1
  end
  if nargs == 1 or V.is_none(args[2]) then
    if intlike(x) then return v end
    local r, err = V.trunc(half_even(v))
    if r == nil then return nil, err end
    return r
  end
  local nd, err = check_int("round", args[2], "ndigits")
  if nd == nil then return nil, err end
  if intlike(x) and nd >= 0 then return v end
  if v ~= v or v == math.huge or v == -math.huge then return F(v) end
  local r = round_digits(math.abs(v), nd)
  if r == nil then return nil, "round() result is too large for a float" end
  if v < 0 then r = -r end
  if intlike(x) then return V.trunc(r) end
  if v == 0 then r = v end -- (-0.0 stays -0.0)
  return F(r)
end

FUNCS.divmod = function(ctx, args, nargs, kw)
  local e = argn("divmod", nargs, 2, 2) or no_kw("divmod", kw)
  if e then return nil, e end
  local q, e1 = V.binop("//", args[1], args[2])
  if q == nil then return nil, e1 end
  local r, e2 = V.binop("%", args[1], args[2])
  if r == nil then return nil, e2 end
  return V.tuple({ q, r }, 2)
end

FUNCS.pow = function(ctx, args, nargs, kw)
  local e = argn("pow", nargs, 2, 2) or no_kw("pow", kw)
  if e then return nil, e end
  return V.binop("**", args[1], args[2])
end

---------------------------------------------------------------------------
-- random: a per-program xorshift32 stream. Its state is one number in
-- vm.rng (save-safe, the same on every multiplayer client). Unless the
-- program calls random.seed(n), it is seeded on first use from the game tick
-- and the processor (host.rng_salt), so processors differ but replays match.
---------------------------------------------------------------------------

local TWO32 = 4294967296

-- (a * b) % 2^32 for 0 <= a, b < 2^32, exact: a plain a * b can pass 2^53 and lose the low bits.
local function mul32(a, b)
  local alo, ahi = a % 65536, floor(a / 65536)
  return (alo * b + (ahi * (b % 65536) % 65536) * 65536) % TWO32
end
M.mul32 = mul32

-- n: an integer in [0, 2^32)
local function mix(n)
  -- spread a seed over 32 bits (golden-ratio multiply, then xorshift rounds)
  local x = (mul32(floor(n) % TWO32, 2654435761) + 2654435769) % TWO32
  if x == 0 then x = 0x9E3779B9 end
  for _ = 1, 4 do
    x = bit32.bxor(x, bit32.lshift(x, 13))
    x = bit32.bxor(x, bit32.rshift(x, 17))
    x = bit32.bxor(x, bit32.lshift(x, 5))
  end
  return x
end

local function next_u32(ctx)
  local vm = ctx.vm
  local x = vm.rng
  if not x then
    local host = ctx.host
    local salt = host.rng_salt and host.rng_salt() or 0
    x = mix(((host.tick() % TWO32) * 7919 + salt) % TWO32)
  end
  x = bit32.bxor(x, bit32.lshift(x, 13))
  x = bit32.bxor(x, bit32.rshift(x, 17))
  x = bit32.bxor(x, bit32.lshift(x, 5))
  vm.rng = x
  return x
end

-- uniform int in [0, n), without modulo bias
local function below(ctx, n)
  local limit = TWO32 - (TWO32 % n)
  while true do
    local x = next_u32(ctx)
    if x < limit then return x % n end
  end
end

FUNCS["random.random"] = function(ctx, args, nargs)
  local e = argn("random.random", nargs, 0, 0)
  if e then return nil, e end
  return F(next_u32(ctx) / TWO32)
end

FUNCS["random.uniform"] = function(ctx, args, nargs)
  local e = argn("random.uniform", nargs, 2, 2)
  if e then return nil, e end
  local a, ea = to_lua_number("random.uniform", args[1])
  if a == nil then return nil, ea end
  local b, eb = to_lua_number("random.uniform", args[2])
  if b == nil then return nil, eb end
  return F(a + (b - a) * (next_u32(ctx) / TWO32))
end

FUNCS["random.randint"] = function(ctx, args, nargs)
  local e = argn("random.randint", nargs, 2, 2)
  if e then return nil, e end
  if not (V.intlike(args[1]) and V.intlike(args[2])) then return nil, "random.randint(a, b) needs two ints" end
  local a, b = V.num(args[1]), V.num(args[2])
  if b < a then return nil, "random.randint(a, b) needs a <= b, got " .. a .. ", " .. b end
  local n = b - a + 1
  if n > TWO32 then return nil, "random.randint range is too large" end
  return a + below(ctx, n)
end

FUNCS["random.choice"] = function(ctx, args, nargs)
  local e = argn("random.choice", nargs, 1, 1)
  if e then return nil, e end
  local arr, err = array_of(ctx, args[1])
  if not arr then return nil, err end
  if arr.n == 0 then return nil, "random.choice() from an empty sequence" end
  return arr[below(ctx, arr.n) + 1]
end

FUNCS["random.shuffle"] = function(ctx, args, nargs)
  local e = argn("random.shuffle", nargs, 1, 1)
  if e then return nil, e end
  local l = args[1]
  if V.typename(l) ~= "list" then return nil, "random.shuffle() needs a list, got " .. V.typename(l) end
  for i = l.n, 2, -1 do
    local j = below(ctx, i) + 1
    l[i], l[j] = l[j], l[i]
  end
  V.charge(floor(l.n / 4))
  return V.none()
end

FUNCS["random.seed"] = function(ctx, args, nargs)
  local e = argn("random.seed", nargs, 0, 1)
  if e then return nil, e end
  local a = args[1]
  if nargs == 0 or V.is_none(a) then
    ctx.vm.rng = nil -- back to the tick-based seed
    return V.none()
  end
  if not (V.intlike(a) or V.is_float(a)) then return nil, "random.seed(n) needs a number" end
  local n = V.num(a)
  -- inf / nan would reach bit32, whose result for them can differ between machines (a desync)
  if n ~= n or n == math.huge or n == -math.huge then return nil, "random.seed(n) needs a finite number" end
  ctx.vm.rng = mix(floor(n) % TWO32)
  return V.none()
end

---------------------------------------------------------------------------
-- math
---------------------------------------------------------------------------

M.MATH_CONSTS = {
  pi = math.pi, e = math.exp(1), tau = 2 * math.pi, inf = math.huge, nan = 0 / 0,
}

local function math1(name, f, domain)
  FUNCS["math." .. name] = function(ctx, args, nargs, kw)
    local e = argn("math." .. name, nargs, 1, 1)
    if e then return nil, e end
    local x, err = to_lua_number("math." .. name, args[1])
    if x == nil then return nil, err end
    if domain and not domain(x) then return nil, "math domain error" end
    return F(f(x))
  end
end

math1("sqrt", math.sqrt, function(x) return x >= 0 end)
math1("sin", math.sin)
math1("cos", math.cos)
math1("tan", math.tan)
math1("asin", math.asin, function(x) return x >= -1 and x <= 1 end)
math1("acos", math.acos, function(x) return x >= -1 and x <= 1 end)
math1("atan", math.atan)
math1("exp", math.exp)
-- log2 and log10 are exact for powers of 2 and 10, as in Python (log10(1000) is 3.0, not
-- 2.9999999999999996). math.log(x, 10) is C's log10 in Lua 5.2. Lua 5.2 has no log2, so a power
-- of 2 is checked for and given exactly. Other numbers keep log(x) / log(2).
local LOG2 = math.log(2)
math1("log2", function(x)
  local r = math.log(x) / LOG2
  local n = math.floor(r + 0.5)
  if n >= -1074 and n <= 1023 and 2 ^ n == x then return n * 1.0 end
  return r
end, function(x) return x > 0 end)
math1("log10", function(x) return math.log(x, 10) end, function(x) return x > 0 end)
math1("fabs", math.abs)
math1("degrees", function(x) return x * 180 / math.pi end)
math1("radians", function(x) return x * math.pi / 180 end)

FUNCS["math.log"] = function(ctx, args, nargs, kw)
  local e = argn("math.log", nargs, 1, 2)
  if e then return nil, e end
  local x, err = to_lua_number("math.log", args[1])
  if x == nil then return nil, err end
  if x <= 0 then return nil, "math domain error" end
  if nargs == 2 then
    local b, err2 = to_lua_number("math.log", args[2])
    if b == nil then return nil, err2 end
    if b <= 0 or b == 1 then return nil, "math domain error" end
    return F(math.log(x) / math.log(b))
  end
  return F(math.log(x))
end

FUNCS["math.atan2"] = function(ctx, args, nargs, kw)
  local e = argn("math.atan2", nargs, 2, 2)
  if e then return nil, e end
  local y, e1 = to_lua_number("math.atan2", args[1])
  if y == nil then return nil, e1 end
  local x, e2 = to_lua_number("math.atan2", args[2])
  if x == nil then return nil, e2 end
  -- atan2 via atan, for Lua builds without math.atan2
  local r
  if x > 0 then r = math.atan(y / x)
  elseif x < 0 and y >= 0 then r = math.atan(y / x) + math.pi
  elseif x < 0 then r = math.atan(y / x) - math.pi
  elseif y > 0 then r = math.pi / 2
  elseif y < 0 then r = -math.pi / 2
  else r = 0 end
  return F(r)
end

FUNCS["math.hypot"] = function(ctx, args, nargs, kw)
  local s = 0
  for i = 1, nargs do
    local v, e = to_lua_number("math.hypot", args[i])
    if v == nil then return nil, e end
    s = s + v * v
  end
  return F(math.sqrt(s))
end

local function rounding(name, f)
  FUNCS["math." .. name] = function(ctx, args, nargs, kw)
    local e = argn("math." .. name, nargs, 1, 1)
    if e then return nil, e end
    if intlike(args[1]) then return num(args[1]) end
    local x, err = to_lua_number("math." .. name, args[1])
    if x == nil then return nil, err end
    return V.trunc(f(x))
  end
end
rounding("floor", math.floor)
rounding("ceil", math.ceil)
rounding("trunc", function(x) return x end)

FUNCS["math.gcd"] = function(ctx, args, nargs, kw)
  local g = 0
  for i = 1, nargs do
    local v, e = check_int("math.gcd", args[i])
    if v == nil then return nil, e end
    local a, b = math.abs(g), math.abs(v)
    while b ~= 0 do a, b = b, a % b end
    g = a
  end
  return int32.wrap(g)
end

FUNCS["math.isnan"] = function(ctx, args, nargs, kw)
  local e = argn("math.isnan", nargs, 1, 1)
  if e then return nil, e end
  local x, err = to_lua_number("math.isnan", args[1])
  if x == nil then return nil, err end
  return x ~= x
end

FUNCS["math.isinf"] = function(ctx, args, nargs, kw)
  local e = argn("math.isinf", nargs, 1, 1)
  if e then return nil, e end
  local x, err = to_lua_number("math.isinf", args[1])
  if x == nil then return nil, err end
  return x == math.huge or x == -math.huge
end

FUNCS["math.isclose"] = function(ctx, args, nargs, kw)
  local e = argn("math.isclose", nargs, 2, 2)
  if e then return nil, e end
  local a, err = to_lua_number("math.isclose", args[1])
  if a == nil then return nil, err end
  local b, err2 = to_lua_number("math.isclose", args[2])
  if b == nil then return nil, err2 end
  if a == b then return true end
  if a ~= a or b ~= b or math.abs(a) == math.huge or math.abs(b) == math.huge then return false end
  return math.abs(a - b) <= math.max(1e-9 * math.max(math.abs(a), math.abs(b)), 0)
end

---------------------------------------------------------------------------
-- Methods: METHODS[type][name](ctx, self, args, nargs, kw)
-- call_method has checked the arguments against TAKES (below) and put keyword arguments
-- that have a position in args.
---------------------------------------------------------------------------

local METHODS = { list = {}, dict = {}, set = {}, str = {}, signals = {}, tuple = {} }
M.METHODS = METHODS

-- An optional int argument: its value, or nil when it isn't given (or None, where allowed).
local function opt_int(name, x, what, none_ok)
  if x == nil or (none_ok and V.is_none(x)) then return nil end
  return check_int(name, x, what)
end

-- start and end arguments as in Python: positions 0..n, negative ones count from the end.
-- Returns start, end (0-based, end not included; start can be past n), or nil, error.
local function span(name, n, lo, hi, none_ok)
  local a, e = opt_int(name, lo, "start", none_ok)
  if e then return nil, e end
  local b, e2 = opt_int(name, hi, "end", none_ok)
  if e2 then return nil, e2 end
  a, b = a or 0, b or n
  if a < 0 then a = math.max(a + n, 0) end
  if b < 0 then b = math.max(b + n, 0) end
  return a, math.min(b, n)
end

local function norm_index(i, n)
  if i < 0 then i = i + n end
  return i
end

-- list
METHODS.list.append = function(ctx, self, args, nargs)
  if self.n >= V.MAX_LEN then return nil, "list too long (over 100,000 items)" end
  self.n = self.n + 1
  self[self.n] = args[1]
  return V.none()
end

METHODS.list.extend = function(ctx, self, args, nargs)
  local arr, err = array_of(ctx, args[1])
  if not arr then return nil, err end
  if self.n + arr.n > V.MAX_LEN then return nil, "list too long (over 100,000 items)" end
  for i = 1, arr.n do self[self.n + i] = arr[i] end
  self.n = self.n + arr.n
  return V.none()
end

METHODS.list.insert = function(ctx, self, args, nargs)
  local i, err = check_int("insert", args[1], "index")
  if i == nil then return nil, err end
  if self.n >= V.MAX_LEN then return nil, "list too long (over 100,000 items)" end
  i = norm_index(i, self.n)
  if i < 0 then i = 0 end
  if i > self.n then i = self.n end
  for j = self.n, i + 1, -1 do self[j + 1] = self[j] end
  self[i + 1] = args[2]
  self.n = self.n + 1
  V.charge(floor((self.n - i) / 4))
  return V.none()
end

METHODS.list.pop = function(ctx, self, args, nargs)
  if self.n == 0 then return nil, "pop from empty list" end
  local i = self.n - 1
  if nargs == 1 then
    local err
    i, err = check_int("pop", args[1], "index")
    if i == nil then return nil, err end
    i = norm_index(i, self.n)
  end
  if i < 0 or i >= self.n then return nil, "pop index out of range" end
  local v = self[i + 1]
  for j = i + 1, self.n - 1 do self[j] = self[j + 1] end
  self[self.n] = nil
  self.n = self.n - 1
  V.charge(floor((self.n - i) / 4))
  return v
end

METHODS.list.remove = function(ctx, self, args, nargs)
  for i = 1, self.n do
    V.touch(1)
    if V.eq(self[i], args[1]) then
      for j = i, self.n - 1 do self[j] = self[j + 1] end
      self[self.n] = nil
      self.n = self.n - 1
      V.charge(floor(self.n / 4))
      return V.none()
    end
  end
  return nil, "list.remove(x): x not in list"
end

local function seq_index(ctx, self, args, nargs)
  local a, b = span("index", self.n, args[2], args[3])
  if not a then return nil, b end
  V.charge(floor(self.n / 4))
  for i = a + 1, b do
    V.touch(1)
    if V.eq(self[i], args[1]) then return i - 1 end
  end
  return nil, V.repr(args[1]) .. " is not in " .. self.t
end
METHODS.list.index = seq_index
METHODS.tuple.index = seq_index

local function seq_count(ctx, self, args, nargs)
  V.charge(floor(self.n / 4))
  local c = 0
  for i = 1, self.n do
    V.touch(1)
    if V.eq(self[i], args[1]) then c = c + 1 end
  end
  return c
end
METHODS.list.count = seq_count
METHODS.tuple.count = seq_count

METHODS.list.sort = function(ctx, self, args, nargs, kw)
  local e = kw_only("sort", kw, { reverse = true }) -- (the compiler handles key=)
  if e then return nil, e end
  V.charge(self.n)
  local arr = { n = self.n }
  for i = 1, self.n do arr[i] = self[i] end
  local serr = sort_values(arr, arr.n, kw and kw.reverse and V.truthy(kw.reverse))
  if serr then return nil, serr end
  for i = 1, self.n do self[i] = arr[i] end
  return V.none()
end

-- xs.sort(key=f): the compiler sorts a copy with the bytecode of sorted(xs, key=f), then
-- calls this with it. (No program can write this name.)
METHODS.list["sort(key)"] = function(ctx, self, args)
  local sorted = args[1]
  if sorted.n ~= self.n then return nil, "list changed size while it was sorted" end
  for i = 1, self.n do self[i] = sorted[i] end
  return V.none()
end

METHODS.list.reverse = function(ctx, self, args, nargs)
  local n = self.n
  for i = 1, floor(n / 2) do self[i], self[n - i + 1] = self[n - i + 1], self[i] end
  V.charge(floor(n / 4))
  return V.none()
end

METHODS.list.clear = function(ctx, self, args, nargs)
  for i = 1, self.n do self[i] = nil end
  self.n = 0
  return V.none()
end

METHODS.list.copy = function(ctx, self, args, nargs)
  local r = { t = "list", n = self.n }
  for i = 1, self.n do r[i] = self[i] end
  V.charge(floor(self.n / 4))
  return r
end

-- dict
METHODS.dict.get = function(ctx, self, args, nargs)
  local v, err = V.dict_get(self, args[1])
  if err then return nil, err end
  if v == nil then
    if nargs >= 2 then return args[2] end
    return V.none()
  end
  return v
end

METHODS.dict.keys = function(ctx, self)
  if self.n > V.MAX_LEN then return nil, TOO_LONG end
  local r = { t = "list", n = self.n }
  for i, en in ipairs(self.order) do r[i] = self.keys[en] end
  V.charge(floor(self.n / 4))
  return r
end

METHODS.dict.values = function(ctx, self)
  if self.n > V.MAX_LEN then return nil, TOO_LONG end
  local r = { t = "list", n = self.n }
  for i, en in ipairs(self.order) do r[i] = self.vals[en] end
  V.charge(floor(self.n / 4))
  return r
end

METHODS.dict.items = function(ctx, self)
  if self.n > V.MAX_LEN then return nil, TOO_LONG end
  local r = { t = "list", n = self.n }
  for i, en in ipairs(self.order) do r[i] = V.tuple({ self.keys[en], self.vals[en] }, 2) end
  V.charge(floor(self.n / 4))
  return r
end

METHODS.dict.pop = function(ctx, self, args, nargs)
  local v, err = V.dict_del(self, args[1])
  if err then return nil, err end
  if v == nil then
    if nargs == 2 then return args[2] end
    return nil, "KeyError: " .. V.repr(args[1])
  end
  return v
end

METHODS.dict.setdefault = function(ctx, self, args, nargs)
  local v, err = V.dict_get(self, args[1])
  if err then return nil, err end
  if v ~= nil then return v end
  if nargs >= 2 then v = args[2] else v = V.none() end
  V.dict_set(self, args[1], v)
  return v
end

METHODS.dict.update = function(ctx, self, args, nargs, kw)
  local other, err = FUNCS.dict(ctx, args, nargs, kw)
  if not other then return nil, err end
  for _, en in ipairs(other.order) do V.dict_set(self, other.keys[en], other.vals[en]) end
  return V.none()
end

METHODS.dict.clear = function(ctx, self)
  self.keys, self.vals, self.order, self.n = {}, {}, {}, 0
  return V.none()
end

METHODS.dict.copy = function(ctx, self)
  local r = V.copy_keyed(self)
  V.charge(floor(self.n / 4))
  return r
end

-- set
METHODS.set.add = function(ctx, self, args, nargs)
  local ok, err = V.set_add(self, args[1])
  if not ok then return nil, err end
  return V.none()
end

METHODS.set.remove = function(ctx, self, args, nargs)
  local ok, err = V.set_del(self, args[1])
  if ok == nil then return nil, err end
  if not ok then return nil, "KeyError: " .. V.repr(args[1]) end
  return V.none()
end

METHODS.set.discard = function(ctx, self, args, nargs)
  local ok, err = V.set_del(self, args[1])
  if ok == nil then return nil, err end
  return V.none()
end

METHODS.set.pop = function(ctx, self)
  if self.n == 0 then return nil, "pop from an empty set" end
  local en = self.order[1]
  local k = self.keys[en]
  V.set_del(self, k)
  return k
end

METHODS.set.clear = function(ctx, self)
  self.keys, self.order, self.n = {}, {}, 0
  return V.none()
end

METHODS.set.copy = function(ctx, self)
  local r = V.copy_keyed(self)
  V.charge(floor(self.n / 4))
  return r
end

local function set_method(op, name)
  METHODS.set[name] = function(ctx, self, args, nargs)
    if nargs == 0 then return METHODS.set.copy(ctx, self) end
    local r = self
    for i = 1, nargs do
      local other = args[i]
      if typename(other) ~= "set" then
        local err
        other, err = FUNCS.set(ctx, { other }, 1)
        if not other then return nil, err end
      end
      r = V.binop(op, r, other)
    end
    return r
  end
end
set_method("|", "union")
set_method("&", "intersection")
set_method("-", "difference")

-- str
local function str_check(name, x)
  if type(x) ~= "string" then return nil, name .. "() needs a string, not " .. typename(x) end
  return x
end

METHODS.str.upper = function(ctx, self) return self:upper() end
METHODS.str.lower = function(ctx, self) return self:lower() end
METHODS.str.strip = function(ctx, self, args)
  local chars = args[1]
  V.touch(floor(#self / 16))
  if chars == nil or V.is_none(chars) then return text.trim(self) end
  local s, err = str_check("strip", chars)
  if not s then return nil, err end
  local drop = {}
  for i = 1, #s do drop[s:byte(i)] = true end
  local i, j = 1, #self
  while i <= j and drop[self:byte(i)] do i = i + 1 end
  while j >= i and drop[self:byte(j)] do j = j - 1 end
  return self:sub(i, j)
end

METHODS.str.split = function(ctx, self, args, nargs)
  local r = { t = "list", n = 0 }
  local sep = args[1]
  local max, e = opt_int("split", args[2], "maxsplit")
  if e then return nil, e end
  if max == nil or max < 0 then max = math.huge end
  if sep == nil or V.is_none(sep) then
    V.touch(floor(#self / 16))
    local pos = self:find("%S")
    while pos do
      if r.n >= max then
        r.n = r.n + 1
        r[r.n] = self:sub(pos)
        break
      end
      local stop = self:find("%s", pos) or #self + 1
      r.n = r.n + 1
      r[r.n] = self:sub(pos, stop - 1)
      pos = self:find("%S", stop)
    end
  else
    local s, err = str_check("split", sep)
    if not s then return nil, err end
    if s == "" then return nil, "empty separator" end
    local pos = 1
    V.touch(floor(#self / 16))
    while true do
      local i, j
      if r.n < max then i, j = V.find_text(self, s, pos) end
      r.n = r.n + 1
      if r.n > V.MAX_LEN then return nil, "split() result too long (over 100,000 items)" end
      if not i then r[r.n] = self:sub(pos) break end
      r[r.n] = self:sub(pos, i - 1)
      pos = j + 1
    end
  end
  V.charge(floor(r.n / 4))
  return r
end

METHODS.str.join = function(ctx, self, args, nargs)
  local arr, err = array_of(ctx, args[1])
  if not arr then return nil, err end
  local parts = {}
  local total = arr.n > 0 and #self * (arr.n - 1) or 0
  for i = 1, arr.n do
    if type(arr[i]) ~= "string" then return nil, "join() needs strings, found " .. typename(arr[i]) end
    parts[i] = arr[i]
    total = total + #arr[i]
    if total > V.MAX_STR then return nil, "string too large (over 100,000 characters)" end
  end
  V.touch(floor(total / 16))
  return table.concat(parts, self)
end

-- startswith / endswith: a string, or a tuple of strings of which one must fit
local function affix(name, at_end)
  return function(ctx, self, args)
    local a, b = span(name, #self, args[2], args[3], true)
    if not a then return nil, b end
    local list = args[1]
    if typename(list) ~= "tuple" then list = { n = 1, args[1] } end
    local read, found = 0, false
    for i = 1, list.n do
      local s, err = str_check(name, list[i])
      if not s then return nil, err end
      read = read + 1
      if a + #s <= b then
        local from = at_end and b - #s or a
        -- (its ends first: that is enough for most texts that don't fit)
        if s == "" or self:byte(from + 1) == s:byte(1) and self:byte(from + #s) == s:byte(#s) then
          read = read + #s
          if self:sub(from + 1, from + #s) == s then found = true break end
        end
      end
    end
    V.charge_text(read)
    return found
  end
end
METHODS.str.startswith = affix("startswith", false)
METHODS.str.endswith = affix("endswith", true)

local function find_in(name, self, args)
  local s, err = str_check(name, args[1])
  if not s then return nil, err end
  local a, b = span(name, #self, args[2], args[3], true)
  if not a then return nil, b end
  if a > b then return -1 end
  V.charge_text(#self - a)
  local i, j = V.find_text(self, s, a + 1)
  return i and j <= b and (i - 1) or -1
end

METHODS.str.find = function(ctx, self, args) return find_in("find", self, args) end

METHODS.str.index = function(ctx, self, args)
  local i, err = find_in("index", self, args)
  if i == -1 then return nil, "substring not found" end
  return i, err
end

METHODS.str.count = function(ctx, self, args)
  local s, err = str_check("count", args[1])
  if not s then return nil, err end
  local a, b = span("count", #self, args[2], args[3], true)
  if not a then return nil, b end
  if a > b then return 0 end
  if s == "" then return b - a + 1 end
  V.touch(floor(#self / 16))
  local c, pos = 0, a + 1
  while true do
    local i, j = V.find_text(self, s, pos)
    if not i or j > b then return c end
    c = c + 1
    pos = j + 1
  end
end

METHODS.str.replace = function(ctx, self, args, nargs)
  local a, err = str_check("replace", args[1])
  if not a then return nil, err end
  local b, err2 = str_check("replace", args[2])
  if not b then return nil, err2 end
  local max, e = opt_int("replace", args[3], "count")
  if e then return nil, e end
  V.touch(floor(#self / 16))
  local out, pos = {}, 1
  local size = #self
  if max == nil or max < 0 then max = math.huge end
  if a == "" then -- as in Python: b goes before each character and at the end
    local k = math.min(max, #self + 1)
    if size + k * #b > V.MAX_STR then return nil, "string too large (over 100,000 characters)" end
    for i = 1, k do
      out[#out + 1] = b
      out[#out + 1] = self:sub(i, i)
    end
    out[#out + 1] = self:sub(k + 1)
    return table.concat(out)
  end
  local done = 0
  while done < max do
    done = done + 1
    local i, j = V.find_text(self, a, pos)
    if not i then break end
    size = size + #b - #a
    if size > V.MAX_STR then return nil, "string too large (over 100,000 characters)" end
    out[#out + 1] = self:sub(pos, i - 1)
    out[#out + 1] = b
    pos = j + 1
  end
  out[#out + 1] = self:sub(pos)
  return table.concat(out)
end

METHODS.str.format = function(ctx, self, args, nargs, kw)
  local out = {}
  local size = 0 -- characters so far: the result is capped at MAX_STR like f-strings and join
  local function add(piece)
    size = size + #piece
    if size > V.MAX_STR then return false end
    out[#out + 1] = piece
    return true
  end
  local too_large = "string too large (over 100,000 characters)"
  local auto = 0
  local i, n = 1, #self
  while i <= n do
    local c = self:sub(i, i)
    if c == "{" and self:sub(i + 1, i + 1) == "{" then
      if not add("{") then return nil, too_large end
      i = i + 2
    elseif c == "}" and self:sub(i + 1, i + 1) == "}" then
      if not add("}") then return nil, too_large end
      i = i + 2
    elseif c == "}" then
      return nil, "single '}' encountered in format string"
    elseif c == "{" then
      local j = self:find("}", i + 1, true)
      if not j then return nil, "single '{' encountered in format string" end
      local field = self:sub(i + 1, j - 1)
      -- name, then !r or !s, then :spec; after the first ":" a "!" is part of the spec
      local name, rest = field:match("^([^!:]*)(.*)$")
      local conv, spec = "", rest:sub(2)
      if rest:sub(1, 1) == "!" then
        conv, spec = rest:match("^!([rs])(.*)$")
        if not conv then return nil, "conversion must be !r or !s" end
        if spec ~= "" and spec:sub(1, 1) ~= ":" then return nil, "expected ':' after conversion specifier" end
        spec = spec:sub(2)
      end
      local v
      if name == "" then
        auto = auto + 1
        if auto > nargs then return nil, "replacement index " .. (auto - 1) .. " out of range" end
        v = args[auto]
      elseif name:match("^%d+$") then
        local k = tonumber(name) + 1
        if k > nargs then return nil, "replacement index " .. name .. " out of range" end
        v = args[k]
      else
        v = kw and kw[name]
        if v == nil then return nil, "format() missing keyword argument '" .. name .. "'" end
      end
      if V.is_ref(v) and conv ~= "r" then v = V.deref(v) end -- a reference acts as its value, as in f-strings
      if conv == "r" then v = V.repr(v) elseif conv == "s" then v = V.str(v) end
      local s, e = M.format_value(v, spec)
      if not s then return nil, e end
      if not add(s) then return nil, too_large end
      i = j + 1
    else
      local j = self:find("[{}]", i)
      j = j and j - 1 or n
      if not add(self:sub(i, j)) then return nil, too_large end
      i = j + 1
    end
  end
  V.charge(floor(size / 64))
  return table.concat(out)
end

-- signals (a wire)
METHODS.signals.items = function(ctx, self)
  local r = { t = "list", n = 0 }
  for _, k in ipairs(V.sorted_keys(self.v)) do
    r.n = r.n + 1
    r[r.n] = V.tuple({ ctx.name_of(k, self.s[k]), self.v[k] }, 2)
  end
  V.charge(floor(r.n / 4))
  return r
end

METHODS.signals.keys = function(ctx, self)
  local r = { t = "list", n = 0 }
  for _, k in ipairs(V.sorted_keys(self.v)) do
    r.n = r.n + 1
    r[r.n] = ctx.name_of(k, self.s[k])
  end
  V.charge(floor(r.n / 4))
  return r
end

METHODS.signals.values = function(ctx, self)
  local r = { t = "list", n = 0 }
  for _, k in ipairs(V.sorted_keys(self.v)) do
    r.n = r.n + 1
    r[r.n] = self.v[k]
  end
  V.charge(floor(r.n / 4))
  return r
end

-- w.quality(name) / w.quality(op, name): the signals of w whose quality matches (spec 5.2).
-- The order of qualities is their prototype's level, so modded qualities fit in.
local QUALITY_OPS = { ["=="] = true, ["!="] = true, ["<"] = true, ["<="] = true, [">"] = true, [">="] = true }
M.QUALITY_OPS = QUALITY_OPS

local function quality_level(ctx, name)
  local level = ctx.quality_level and ctx.quality_level(name)
  if level == nil then return nil, "unknown quality '" .. name .. "'" end
  return level
end

METHODS.signals.quality = function(ctx, self, args, nargs, kw)
  local op, name = "==", args[1]
  if nargs == 2 then op, name = args[1], args[2] end
  if nargs == 2 and (type(op) ~= "string" or not QUALITY_OPS[op]) then
    return nil, "quality() compares with ==, !=, <, <=, > or >=, e.g. w.quality(\">=\", \"rare\")"
  end
  if type(name) ~= "string" then return nil, "quality names are strings, e.g. w.quality(\"rare\")" end
  local want, err = quality_level(ctx, name)
  if want == nil then return nil, err end
  local v, s, n = {}, {}, 0
  for k, value in pairs(self.v) do
    n = n + 1
    local sig = self.s[k]
    local q = signal_quality(k, sig)
    local keep
    if op == "==" then keep = q == name
    elseif op == "!=" then keep = q ~= name
    else
      local level = ctx.quality_level(q)
      if level ~= nil then
        if op == "<" then keep = level < want
        elseif op == "<=" then keep = level <= want
        elseif op == ">" then keep = level > want
        else keep = level >= want end
      end
    end
    if keep then v[k], s[k] = value, sig end
  end
  V.charge(floor(n / 4))
  return { t = "vec", v = v, s = s }
end

METHODS.signals.get = function(ctx, self, args, nargs)
  if type(args[1]) ~= "string" then return nil, "signal names are strings" end
  local key, err = ctx.resolve(args[1])
  if not key then return nil, err end
  local v = self.v[key]
  if v == nil then
    if nargs >= 2 then return args[2] end
    return 0
  end
  return v
end

-- What each method takes, as in Python: the fewest and most positional arguments (no most:
-- any number), then the names that can also be written as keywords, by their position.
-- kw = true: the method checks its keyword arguments itself.
local TAKES = {
  list = { append = { 1, 1 }, extend = { 1, 1 }, insert = { 2, 2 }, pop = { 0, 1 }, remove = { 1, 1 },
    index = { 1, 3 }, count = { 1, 1 }, sort = { 0, 0, kw = true }, ["sort(key)"] = { 1, 1 },
    reverse = { 0, 0 }, clear = { 0, 0 }, copy = { 0, 0 } },
  tuple = { index = { 1, 3 }, count = { 1, 1 } },
  dict = { get = { 1, 2 }, keys = { 0, 0 }, values = { 0, 0 }, items = { 0, 0 }, pop = { 1, 2 },
    setdefault = { 1, 2 }, update = { 0, 1, kw = true }, clear = { 0, 0 }, copy = { 0, 0 } },
  set = { add = { 1, 1 }, remove = { 1, 1 }, discard = { 1, 1 }, pop = { 0, 0 }, clear = { 0, 0 }, copy = { 0, 0 },
    union = { 0 }, intersection = { 0 }, difference = { 0 } },
  str = { upper = { 0, 0 }, lower = { 0, 0 }, strip = { 0, 1 }, split = { 0, 2, names = { sep = 1, maxsplit = 2 } },
    join = { 1, 1 }, startswith = { 1, 3 }, endswith = { 1, 3 }, find = { 1, 3 }, index = { 1, 3 },
    count = { 1, 3 }, replace = { 2, 3, names = { count = 3 } }, format = { 0, kw = true } },
  signals = { items = { 0, 0 }, keys = { 0, 0 }, values = { 0, 0 }, get = { 1, 2 }, quality = { 1, 2 } },
}
M.TAKES = TAKES

-- Checks a method's arguments and puts keyword arguments in their positions.
-- Returns args, nargs, kw, or nil, error.
local function method_args(name, takes, args, nargs, kw)
  local e = argn(name, nargs, takes[1], takes[2])
  if e then return nil, e end
  if takes.kw or not kw or next(kw) == nil then return args, nargs, kw end
  local names = takes.names
  e = names and kw_only(name, kw, names) or not names and no_kw(name, kw)
  if e then return nil, e end
  local all = {}
  for i = 1, nargs do all[i] = args[i] end
  local n = nargs
  for k, v in pairs(kw) do
    local i = names[k]
    if i <= nargs then return nil, name .. "() got multiple values for argument '" .. k .. "'" end
    all[i] = v
    if i > n then n = i end
  end
  return all, n, nil
end

function M.call_method(ctx, obj, name, args, nargs, kw)
  local t = typename(obj)
  local tbl = METHODS[t]
  local f = tbl and tbl[name]
  if not f then
    if name == "clear" and t == "signals" then
      return nil, "only output can be cleared: clear(output), clear(output.red)"
    end
    return nil, "'" .. t .. "' object has no method '" .. (name == "sort(key)" and "sort" or name) .. "'"
  end
  local all, n, rest = method_args(name, TAKES[t][name], args, nargs, kw)
  if not all then return nil, n end
  return f(ctx, obj, all, n, rest)
end

return M
