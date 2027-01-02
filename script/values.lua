-- Runtime values. Everything is a plain Lua value or table so VM state can
-- live in `storage` (Lua 5.2, all numbers are doubles).
--
--   int      Lua number, integral, int32 range (wraps)
--   bool     Lua true / false
--   str      Lua string
--   float    { t = "float", v = number }
--   None     { t = "none" }                      (compare with is_none)
--   list     { t = "list",  n = count, [1..n] = values }
--   tuple    { t = "tuple", n = count, [1..n] = values }
--   dict     { t = "dict",  n = count, keys = {enc -> key}, vals = {enc -> value}, order = {enc...} }
--   set      { t = "set",   n = count, keys = {enc -> key}, order = {enc...} }
--   range    { t = "range", start, stop, step }
--   signals  { t = "vec",   v = {sigkey -> int}, s = {sigkey -> SignalID} }   (a wire's signal set)
--   iterator { t = "iter", ... }
--   wire ref { t = "wireref", side = "input"|"output", chan = "both"|"red"|"green" }   (ref(input.red))
--   sig ref  { t = "sigref", side, chan, key = sigkey, sig = SignalID }                (ref(input.red.A))
--
-- A reference reads its wire or signal live each time it is used (see M.deref). It acts
-- as its value in arithmetic, comparisons and truth tests, and as a watch in the waits.

local int32 = require("script.int32")
local text = require("script.text")

local M = {}

local floor = math.floor
local wrap = int32.wrap

-- Work accounting: the one place where operations add extra steps to an instruction's own one.
--   touch(n)   n small units of work, 4 to a step. One instruction may not do more than MAX_OPS.
--   charge(n)  n whole steps, for work a length limit already bounds (copying a list, ...).
-- The VM adds both to the steps it ran and resets them (script/vm.lua). When it does so decides on
-- which tick a program goes on, so moving work from one to the other changes programs' timing
-- (the "steps:" tests hold today's counts).
M.steps = 0
M.ops = 0
M.MAX_OPS = 250000
M.MAX_STR = 100000   -- longest string a program can build
M.MAX_LEN = 100000   -- most items in a list / tuple
M.MAX_DEPTH = 100    -- nesting depth for comparing / printing / hashing
M.TUPLE_KEY_WORK = 8 -- work per element of a tuple used as a dict key or set item (see enc)

local function throw(msg) error({ vm_error = msg }, 0) end
M.throw = throw

local function touch(n)
  local ops = M.ops + n
  M.ops = ops
  if ops > M.MAX_OPS then throw("operation too large (more than 250,000 elements of work in one step)") end
end
M.touch = touch

local function charge(n) M.steps = M.steps + n end
M.charge = charge

-- Reading a long string that no other step count covers: 1 step per 64 characters. Free below
-- 1,000 characters, so it changes nothing for ordinary programs.
function M.charge_text(n)
  if n >= 1000 then charge(floor(n / 64)) end
end

-- s:find(q, from, true). string.find starts over at every position, which takes 50 ms on repeating
-- text of 100,000 characters with a search text half as long. When both are that long this uses
-- Knuth-Morris-Pratt, which looks at each character about once.
function M.find_text(s, q, from)
  local m, n = #q, #s - from + 1
  if m > n then return nil end
  if m * (n - m + 1) <= 2500 * (n + m) then return s:find(q, from, true) end
  local byte = string.byte
  local pat, back = {}, { 0 } -- back[i]: length of the longest start of q that also ends q:sub(1, i)
  for i = 1, m do pat[i] = byte(q, i) end
  local k = 0
  for i = 2, m do
    local c = pat[i]
    while k > 0 and pat[k + 1] ~= c do k = back[k] end
    if pat[k + 1] == c then k = k + 1 end
    back[i] = k
  end
  k = 0
  for i = from, #s do
    local c = byte(s, i)
    while k > 0 and pat[k + 1] ~= c do k = back[k] end
    if pat[k + 1] == c then k = k + 1 end
    if k == m then return i - m + 1, i end
  end
  return nil
end

-- Names signals in str()/repr() of a wire; the VM points this at the host's namer.
M.name_of = nil

-- `deref(ref)` -> the live value of a wire or signal reference: a "vec" for a wire, an int
-- for a signal. The VM sets it while it runs (like name_of). Values that are not references
-- never reach it, so code without references doesn't pay for it.
M.deref = nil

local function is_ref(x)
  if type(x) ~= "table" then return false end
  local t = x.t
  return t == "sigref" or t == "wireref"
end
M.is_ref = is_ref

local function deref(x)
  local d = M.deref
  if not d then throw("a reference can't be read here") end
  return d(x)
end

local function none() return { t = "none" } end
M.none = none

local function F(v) return { t = "float", v = v } end
M.float = F

local function is_none(x) return type(x) == "table" and x.t == "none" end
M.is_none = is_none

function M.typename(x)
  local ty = type(x)
  if ty == "number" then return "int" end
  if ty == "boolean" then return "bool" end
  if ty == "string" then return "str" end
  if ty == "table" then
    local t = x.t
    if t == "none" then return "NoneType" end
    if t == "vec" then return "signals" end
    if t == "iter" then return "iterator" end
    if t == "func" then return x.builtin and "builtin_function" or "function" end
    if t == "sigref" then return "signal_ref" end
    if t == "wireref" then return "wire_ref" end
    return t
  end
  return ty
end
local typename = M.typename

-- int-like: int or bool
local function intlike(x)
  local ty = type(x)
  return ty == "number" or ty == "boolean"
end
M.intlike = intlike

local function is_float(x) return type(x) == "table" and x.t == "float" end
M.is_float = is_float

local function is_numeric(x) return intlike(x) or is_float(x) end
M.is_numeric = is_numeric

-- numeric value as a Lua number
local function num(x)
  local ty = type(x)
  if ty == "number" then return x end
  if ty == "boolean" then return x and 1 or 0 end
  return x.v
end
M.num = num

function M.list(items, n)
  items = items or {}
  items.t = "list"
  items.n = n or #items
  return items
end

function M.tuple(items, n)
  items = items or {}
  items.t = "tuple"
  items.n = n or #items
  return items
end

---------------------------------------------------------------------------
-- Formatting
---------------------------------------------------------------------------

local function fmt_float(v)
  if v ~= v then return "nan" end
  if v == math.huge then return "inf" end
  if v == -math.huge then return "-inf" end
  local s
  for p = 15, 17 do
    s = string.format("%." .. p .. "g", v)
    if tonumber(s) == v then break end
  end
  if not s:find("[%.eEn]") then s = s .. ".0" end
  -- Python style exponent: 1e+20, 1e-05
  s = s:gsub("e([+-])0*(%d%d)", "e%1%2")
  return s
end
M.fmt_float = fmt_float

local repr

-- Display name for a signal key "type:name@quality".
function M.short_signal(key)
  local typ, name, quality = key:match("^([^:]+):(.+)@([^@]+)$")
  if not typ then return key end
  local s = name
  if typ ~= "item" and typ ~= "fluid" and typ ~= "virtual" then s = typ .. ":" .. name end
  if quality ~= "normal" then s = s .. "@" .. quality end
  return s
end

-- "ref(input.red.A)", "ref(output['iron-plate'])", "ref(input.green)"
function M.ref_label(r)
  local w = r.side .. (r.chan ~= "both" and ("." .. r.chan) or "")
  if r.t == "wireref" then return "ref(" .. w .. ")" end
  local name = (M.name_of or function(k) return M.short_signal(k) end)(r.key, r.sig)
  local letter = name:match("^signal%-([A-Z0-9])$")
  if letter then return "ref(" .. w .. "." .. letter .. ")" end
  return "ref(" .. w .. "[" .. repr(name) .. "])"
end

local function sorted_keys(t)
  local ks = {}
  for k in pairs(t) do ks[#ks + 1] = k end
  table.sort(ks)
  return ks
end
M.sorted_keys = sorted_keys

local function repr_string(x)
  local q = x:find("'", 1, true) and not x:find('"', 1, true) and '"' or "'"
  local body = x:gsub("\\", "\\\\"):gsub("\n", "\\n"):gsub("\t", "\\t"):gsub("\r", "\\r")
  if q == "'" then body = body:gsub("'", "\\'") end
  return q .. body .. q
end

-- Builds str()/repr() text. Collections: one unit of work per element, output
-- capped at MAX_STR characters ("..." marks the cut), cycles shown as [...].
local function render(x, top_str)
  local out, len = {}, 0
  local full = false
  local seen = {}
  local function put(s)
    if full then return end
    if len + #s > M.MAX_STR then
      out[#out + 1] = s:sub(1, M.MAX_STR - len) .. "..."
      full = true
      return
    end
    out[#out + 1] = s
    len = len + #s
  end
  local function walk(v, depth, as_str)
    if full then return end
    touch(1)
    local ty = type(v)
    if ty == "string" then
      if as_str then put(v) else put(repr_string(v)) end
      return
    end
    if ty == "number" then put(string.format("%d", v)) return end
    if ty == "boolean" then put(v and "True" or "False") return end
    if ty ~= "table" then put(tostring(v)) return end
    local t = v.t
    if t == "float" then put(fmt_float(v.v)) return end
    if t == "none" then put("None") return end
    if t == "range" then
      if v.step == 1 then put("range(" .. v.start .. ", " .. v.stop .. ")")
      else put("range(" .. v.start .. ", " .. v.stop .. ", " .. v.step .. ")") end
      return
    end
    if t == "func" then
      if v.builtin then put("<built-in function " .. v.builtin .. ">")
      else put("<function " .. tostring(v.name) .. ">") end
      return
    end
    if t == "sigref" or t == "wireref" then
      -- str() of a reference is its value; repr() shows what it refers to
      if as_str and M.deref then walk(M.deref(v), depth, true) return end
      put(M.ref_label(v))
      return
    end
    local open, close
    if t == "list" then open, close = "[", "]"
    elseif t == "tuple" then open, close = "(", ")"
    elseif t == "dict" or t == "set" or t == "vec" then open, close = "{", "}"
    else put("<" .. typename(v) .. ">") return end
    if t == "set" and v.n == 0 then put("set()") return end
    if seen[v] or depth > M.MAX_DEPTH then put(open .. "..." .. close) return end
    seen[v] = true
    put(open)
    if t == "list" or t == "tuple" then
      for i = 1, v.n do
        if full then break end
        if i > 1 then put(", ") end
        walk(v[i], depth + 1)
      end
      if t == "tuple" and v.n == 1 then put(",") end
    elseif t == "dict" then
      for i, e in ipairs(v.order) do
        if full then break end
        if i > 1 then put(", ") end
        walk(v.keys[e], depth + 1)
        put(": ")
        walk(v.vals[e], depth + 1)
      end
    elseif t == "set" then
      for i, e in ipairs(v.order) do
        if full then break end
        if i > 1 then put(", ") end
        walk(v.keys[e], depth + 1)
      end
    else -- wire signals, like a dict in stable (type, name) order
      local name_of = M.name_of or function(k) return M.short_signal(k) end
      for i, k in ipairs(sorted_keys(v.v)) do
        if full then break end
        touch(1)
        if i > 1 then put(", ") end
        put(repr_string(name_of(k, v.s[k])) .. ": " .. string.format("%d", v.v[k]))
      end
    end
    put(close)
    seen[v] = nil
  end
  walk(x, 0, top_str)
  return table.concat(out)
end

local function str(x)
  local ty = type(x)
  if ty == "string" then return x end
  if ty == "number" then return string.format("%d", x) end
  if ty == "boolean" then return x and "True" or "False" end
  return render(x, true)
end
M.str = str

repr = function(x)
  if type(x) == "string" then return repr_string(x) end
  return render(x, false)
end
M.repr = repr

---------------------------------------------------------------------------
-- Truth, equality, hashing
---------------------------------------------------------------------------

function M.truthy(x)
  local ty = type(x)
  if ty == "boolean" then return x end
  if ty == "number" then return x ~= 0 end
  if ty == "string" then return x ~= "" end
  local t = x.t
  if t == "float" then return x.v ~= 0 end
  if t == "none" then return false end
  if t == "list" or t == "tuple" or t == "dict" or t == "set" then return x.n > 0 end
  if t == "vec" then return next(x.v) ~= nil end
  if t == "range" then return M.range_len(x) > 0 end
  if t == "sigref" or t == "wireref" then return M.truthy(deref(x)) end
  return true
end
local truthy = M.truthy

local eq
local function eq_deep(a, b, depth)
  if is_numeric(a) and is_numeric(b) then return num(a) == num(b) end
  local ta, tb = type(a), type(b)
  if (ta == "table" and (a.t == "sigref" or a.t == "wireref"))
      or (tb == "table" and (b.t == "sigref" or b.t == "wireref")) then
    -- two wire refs are equal when they name the same wire; otherwise compare the values
    if ta == tb and a.t == "wireref" and b.t == "wireref" then return a.side == b.side and a.chan == b.chan end
    return eq_deep(is_ref(a) and deref(a) or a, is_ref(b) and deref(b) or b, depth)
  end
  if ta ~= "table" or tb ~= "table" then return a == b end
  if a.t ~= b.t then return false end
  local t = a.t
  if t == "none" then return true end
  if t == "float" or t == "range" then
    if t == "float" then return a.v == b.v end
    return a.start == b.start and a.stop == b.stop and a.step == b.step
  end
  if t == "func" then
    return rawequal(a, b) or (a.builtin ~= nil and a.builtin == b.builtin)
      or (a.fi ~= nil and a.fi == b.fi and not a.caps and not b.caps)
  end
  if rawequal(a, b) then return true end -- containers: identity implies equality, like Python
  if depth > M.MAX_DEPTH then throw("maximum nesting depth exceeded in comparison") end
  touch(1)
  if t == "list" or t == "tuple" then
    if a.n ~= b.n then return false end
    for i = 1, a.n do
      local x, y = a[i], b[i]
      if not rawequal(x, y) and not eq_deep(x, y, depth + 1) then return false end
      touch(1)
    end
    return true
  end
  if t == "dict" then
    if a.n ~= b.n then return false end
    for e, v in pairs(a.vals) do
      touch(1)
      if b.keys[e] == nil or not (rawequal(v, b.vals[e]) or eq_deep(v, b.vals[e], depth + 1)) then return false end
    end
    return true
  end
  if t == "set" then
    if a.n ~= b.n then return false end
    touch(a.n)
    for e in pairs(a.keys) do
      if b.keys[e] == nil then return false end
    end
    return true
  end
  if t == "vec" then
    for k, v in pairs(a.v) do touch(1) if b.v[k] ~= v then return false end end
    for k in pairs(b.v) do touch(1) if a.v[k] == nil then return false end end
    return true
  end
  return false
end
eq = function(a, b) return eq_deep(a, b, 0) end
M.eq = eq

-- Key encoding for dicts and sets. Returns enc or nil, error.
local function enc(k, depth)
  local ty = type(k)
  if ty == "number" then return k end
  if ty == "boolean" then return k and 1 or 0 end
  if ty == "string" then return "s" .. k end
  local t = k.t
  if t == "float" then
    local v = k.v
    if v == floor(v) and v >= -2147483648 and v <= 2147483647 then return v end
    return "f" .. fmt_float(v)
  end
  if t == "none" then return "n" end
  if t == "sigref" or t == "wireref" then
    return nil, "a reference can't be a dict key or set item (its value changes); use int(x)"
  end
  if t == "tuple" then
    depth = (depth or 0) + 1
    if depth > M.MAX_DEPTH then return nil, "tuple nested too deeply to use as a key" end
    -- building and interning the key string costs about ten times a plain element's
    -- work (a 2-tuple takes about 3 microseconds), so it is charged as 8 per element
    touch(M.TUPLE_KEY_WORK * k.n)
    local parts, m = { "t" }, 1
    for i = 1, k.n do
      local x = k[i]
      local e, err
      if type(x) == "number" then e = x else e, err = enc(x, depth) end
      if e == nil then return nil, err end
      -- %d writes 1, 1.0 and True's 1 alike, and -0.0 as 0, so they are the same key, as in Python
      if type(e) == "number" then e = "i" .. string.format("%d", e) end
      parts[m + 1], parts[m + 2], parts[m + 3] = #e, ":", e
      m = m + 3
    end
    return table.concat(parts)
  end
  return nil, "unhashable type: '" .. typename(k) .. "'"
end
M.enc = enc

function M.new_dict() return { t = "dict", n = 0, keys = {}, vals = {}, order = {} } end
function M.new_set() return { t = "set", n = 0, keys = {}, order = {} } end

-- Returns true or nil, error.
function M.dict_set(d, k, v)
  local e, err = enc(k)
  if e == nil then return nil, err end
  touch(1)
  if d.keys[e] == nil then
    d.n = d.n + 1
    d.order[#d.order + 1] = e
    d.keys[e] = k
  end
  d.vals[e] = v
  return true
end

-- A copy of a dict or set, reusing its encoded keys (no hashing again).
function M.copy_keyed(x)
  touch(x.n)
  local keys, order = {}, {}
  for i, e in ipairs(x.order) do order[i] = e; keys[e] = x.keys[e] end
  local r = { t = x.t, n = x.n, keys = keys, order = order }
  if x.vals then
    local vals = {}
    for _, e in ipairs(x.order) do vals[e] = x.vals[e] end
    r.vals = vals
  end
  return r
end

-- Returns value, or nil (missing) / nil, error.
function M.dict_get(d, k)
  local e, err = enc(k)
  if e == nil then return nil, err end
  return d.vals[e]
end

local function remove_order(order, e)
  touch(#order) -- scan + shift
  for i = 1, #order do
    if order[i] == e then table.remove(order, i) return end
  end
end

-- Returns removed value or nil.
function M.dict_del(d, k)
  local e, err = enc(k)
  if e == nil then return nil, err end
  local v = d.vals[e]
  if v == nil then return nil end
  d.keys[e], d.vals[e] = nil, nil
  d.n = d.n - 1
  remove_order(d.order, e)
  return v
end

function M.set_add(s, k)
  local e, err = enc(k)
  if e == nil then return nil, err end
  touch(1)
  if s.keys[e] == nil then
    s.keys[e] = k
    s.n = s.n + 1
    s.order[#s.order + 1] = e
  end
  return true
end

function M.set_del(s, k)
  local e, err = enc(k)
  if e == nil then return nil, err end
  if s.keys[e] == nil then return false end
  s.keys[e] = nil
  s.n = s.n - 1
  remove_order(s.order, e)
  return true
end

function M.range_len(r)
  local n
  if r.step > 0 then
    n = floor((r.stop - r.start + r.step - 1) / r.step)
  else
    n = floor((r.start - r.stop - r.step - 1) / -r.step)
  end
  return n > 0 and n or 0
end

---------------------------------------------------------------------------
-- Conversions
---------------------------------------------------------------------------

-- float -> int, truncating toward zero, wrapping to int32
local function trunc(v)
  if v ~= v or v == math.huge or v == -math.huge then return nil, "cannot convert " .. fmt_float(v) .. " to int" end
  if v >= 0 then return wrap(floor(v)) end
  return wrap(-floor(-v))
end
M.trunc = trunc

-- Value to an int for a signal. Returns int or nil, error.
function M.to_signal_int(x)
  local ty = type(x)
  if ty == "number" then return x end
  if ty == "boolean" then return x and 1 or 0 end
  if is_float(x) then return trunc(x.v) end
  if is_ref(x) then return M.to_signal_int(deref(x)) end
  return nil, "signal values must be numbers, got " .. typename(x)
end

-- Python-like int(x).
function M.to_int(x)
  if intlike(x) then return num(x) end
  if is_float(x) then return trunc(x.v) end
  if type(x) == "string" then
    local s = text.trim((x:gsub("_", "")))
    local sign, digits = s:match("^([+-]?)(%d+)$")
    if digits then
      -- a few digits at a time: a number with more than 15 doesn't fit in a Lua number exactly
      local v = 0
      for i = 1, #digits, 6 do
        local part = digits:sub(i, i + 5)
        v = (v * 10 ^ #part + tonumber(part, 10)) % 4294967296
      end
      M.charge_text(#digits)
      return wrap(sign == "-" and -v or v)
    end
    return nil, "invalid literal for int(): " .. repr(x)
  end
  return nil, "int() can't convert " .. typename(x)
end

function M.to_float(x)
  if is_numeric(x) then return F(num(x)) end
  if type(x) == "string" then
    local s = text.trim(x):lower()
    if s == "inf" or s == "+inf" then return F(math.huge) end
    if s == "-inf" then return F(-math.huge) end
    if s == "nan" then return F(0 / 0) end
    local v = tonumber(s)
    if v and not s:find("^0[xX]") then return F(v) end
    return nil, "could not convert string to float: " .. repr(x)
  end
  return nil, "float() can't convert " .. typename(x)
end

-- Materialize an iterable into a Lua array {n = count, ...} of values.
-- `name_of(key, SignalID)` names signals when iterating a wire.
function M.to_array(x, name_of)
  if is_ref(x) then x = deref(x) end -- l.extend(w): a reference acts as its value
  local ty = type(x)
  if ty == "string" then
    local r = { n = #x }
    for i = 1, #x do r[i] = x:sub(i, i) end
    return r
  end
  if ty ~= "table" then return nil, "'" .. typename(x) .. "' object is not iterable" end
  local t = x.t
  if t == "list" or t == "tuple" then
    local r = { n = x.n }
    for i = 1, x.n do r[i] = x[i] end
    return r
  end
  if t == "dict" or t == "set" then
    local r = { n = #x.order }
    for i, e in ipairs(x.order) do r[i] = x.keys[e] end
    return r
  end
  if t == "range" then
    local n = M.range_len(x)
    if n > 100000 then return nil, "range too large to make a collection from" end
    local r = { n = n }
    for i = 1, n do r[i] = x.start + (i - 1) * x.step end
    return r
  end
  if t == "vec" then
    local keys = sorted_keys(x.v)
    local r = { n = #keys }
    for i, k in ipairs(keys) do
      r[i] = M.tuple({ name_of(k, x.s[k]), x.v[k] }, 2)
    end
    return r
  end
  if t == "iter" then
    return nil, "iterators can't be converted here"
  end
  return nil, "'" .. typename(x) .. "' object is not iterable"
end

---------------------------------------------------------------------------
-- Operators
---------------------------------------------------------------------------

local INT_OPS = {
  ["+"] = int32.add, ["-"] = int32.sub, ["*"] = int32.mul,
  ["//"] = int32.floordiv, ["%"] = int32.mod,
  ["&"] = int32.band, ["|"] = int32.bor, ["^"] = int32.bxor,
  ["<<"] = int32.shl, [">>"] = int32.shr,
}

-- a // b and a % b for floats, step by step as Python does it: fmod is exact, while
-- a - b * floor(a / b) rounds (1 % 0.1 would be 0.0). b is not 0.
local function float_divmod(a, b)
  local mod
  if (b == math.huge or b == -math.huge) and a == a and a ~= math.huge and a ~= -math.huge then
    mod = a
  else
    mod = math.fmod(a, b)
  end
  local div = (a - mod) / b
  if mod ~= 0 then
    if (b < 0) ~= (mod < 0) then -- the result takes the sign of b
      mod = mod + b
      div = div - 1
    end
  else
    mod = b < 0 and -0.0 or 0.0
  end
  if div == 0 then -- a zero with the sign of a / b
    local q = a / b
    return (q < 0 or (q == 0 and 1 / q < 0)) and -0.0 or 0.0, mod
  end
  local q = floor(div)
  if div - q > 0.5 then q = q + 1 end
  return q, mod
end

local function float_op(op, a, b)
  if op == "+" then return F(a + b) end
  if op == "-" then return F(a - b) end
  if op == "*" then return F(a * b) end
  if op == "/" then
    if b == 0 then return nil, "division by zero" end
    return F(a / b)
  end
  if op == "//" then
    if b == 0 then return nil, "division by zero" end
    return F((float_divmod(a, b)))
  end
  if op == "%" then
    if b == 0 then return nil, "modulo by zero" end
    local _, mod = float_divmod(a, b)
    return F(mod)
  end
  if op == "**" then
    if a < 0 and b ~= floor(b) then return nil, "math domain error (negative number to a fractional power)" end
    if a == 0 and b < 0 then return nil, "0.0 cannot be raised to a negative power" end
    return F(a ^ b)
  end
  return nil, "unsupported operand type(s) for " .. op .. ": 'float'"
end

local function bad_operands(op, a, b)
  return nil, "unsupported operand type(s) for " .. op .. ": '" .. typename(a) .. "' and '" .. typename(b) .. "'"
end

local function concat_seq(a, b, t)
  if a.n + b.n > M.MAX_LEN then return nil, t .. " too long (over 100,000 items)" end
  local r = { t = t, n = a.n + b.n }
  for i = 1, a.n do r[i] = a[i] end
  for i = 1, b.n do r[a.n + i] = b[i] end
  charge(floor(r.n / 4))
  return r
end

local function repeat_seq(a, k, t)
  local r = { t = t, n = 0 }
  if k <= 0 or a.n == 0 then return r end -- [] * 10**9 is [], without looping
  if a.n * k > M.MAX_LEN then return nil, t .. " too long (over 100,000 items)" end
  for _ = 1, k do
    for i = 1, a.n do
      r.n = r.n + 1
      r[r.n] = a[i]
    end
  end
  charge(floor(r.n / 4))
  return r
end

-- whole-wire arithmetic: value per signal truncated to int
local function vec_op(op, a, b, swapped)
  local rv, rs = {}, {}
  if type(b) == "table" and b.t == "vec" then
    if op ~= "+" and op ~= "-" then
      return nil, "only + and - work between two signal sets"
    end
    for k, x in pairs(a.v) do rv[k] = x; rs[k] = a.s[k]; touch(1) end
    for k, y in pairs(b.v) do
      touch(1)
      local r = op == "+" and int32.add(rv[k] or 0, y) or int32.sub(rv[k] or 0, y)
      if r == 0 then rv[k], rs[k] = nil, nil else rv[k] = r; rs[k] = rs[k] or b.s[k] end
    end
    return { t = "vec", v = rv, s = rs }
  end
  if not is_numeric(b) then return bad_operands(op, a, b) end
  if swapped and op ~= "*" and op ~= "&" and op ~= "|" and op ~= "^" and op ~= "+" then
    return nil, "put the signal set on the left of '" .. op .. "'"
  end
  if op == "+" or op == "-" then
    return nil, "'" .. op .. "' between signals and a number is not supported"
  end
  for k, x in pairs(a.v) do
    touch(1)
    local r, e = M.binop(op, x, b)
    if r == nil then return nil, e end
    r, e = M.to_signal_int(r)
    if r == nil then return nil, e end
    if r ~= 0 then rv[k] = r; rs[k] = a.s[k] end
  end
  return { t = "vec", v = rv, s = rs }
end

local function set_op(op, a, b)
  local r = M.new_set()
  if op == "|" then
    for _, e in ipairs(a.order) do M.set_add(r, a.keys[e]) end
    for _, e in ipairs(b.order) do M.set_add(r, b.keys[e]) end
  elseif op == "&" then
    for _, e in ipairs(a.order) do if b.keys[e] ~= nil then M.set_add(r, a.keys[e]) end end
  elseif op == "-" then
    for _, e in ipairs(a.order) do if b.keys[e] == nil then M.set_add(r, a.keys[e]) end end
  elseif op == "^" then
    for _, e in ipairs(a.order) do if b.keys[e] == nil then M.set_add(r, a.keys[e]) end end
    for _, e in ipairs(b.order) do if a.keys[e] == nil then M.set_add(r, b.keys[e]) end end
  else
    return bad_operands(op, a, b)
  end
  return r
end

-- Returns value or nil, error.
function M.binop(op, a, b)
  if intlike(a) and intlike(b) then
    a, b = num(a), num(b)
    if op == "/" then
      if b == 0 then return nil, "division by zero" end
      return F(a / b)
    end
    if op == "**" then
      if b < 0 then
        if a == 0 then return nil, "0 cannot be raised to a negative power" end
        return F(a ^ b)
      end
      return int32.pow(a, b)
    end
    return INT_OPS[op](a, b)
  end
  if is_numeric(a) and is_numeric(b) then
    if op == "&" or op == "|" or op == "^" or op == "<<" or op == ">>" then
      return bad_operands(op, a, b)
    end
    return float_op(op, num(a), num(b))
  end
  if is_ref(a) or is_ref(b) then
    return M.binop(op, is_ref(a) and deref(a) or a, is_ref(b) and deref(b) or b)
  end
  local ta, tb = typename(a), typename(b)
  if ta == "signals" then return vec_op(op, a, b, false) end
  if tb == "signals" then return vec_op(op, b, a, true) end
  if op == "+" then
    if ta == "str" and tb == "str" then
      local n = #a + #b
      if n > M.MAX_STR then return nil, "string too large (over 100,000 characters)" end
      touch(floor(n / 16))
      return a .. b
    end
    if ta == tb and (ta == "list" or ta == "tuple") then
      return concat_seq(a, b, ta)
    end
  elseif op == "*" then
    if ta == "str" and intlike(b) then
      local n = #a * num(b)
      if n > M.MAX_STR then return nil, "string too large (over 100,000 characters)" end
      if n <= 0 then return "" end -- "" * 10**9 is "", without looping
      touch(floor(n / 16))
      return string.rep(a, num(b))
    end
    if tb == "str" and intlike(a) then return M.binop(op, b, a) end
    if (ta == "list" or ta == "tuple") and intlike(b) then
      return repeat_seq(a, num(b), ta)
    end
    if (tb == "list" or tb == "tuple") and intlike(a) then return M.binop(op, b, a) end
  elseif op == "|" and ta == "dict" and tb == "dict" then
    local r = M.new_dict()
    for _, e in ipairs(a.order) do M.dict_set(r, a.keys[e], a.vals[e]) end
    for _, e in ipairs(b.order) do M.dict_set(r, b.keys[e], b.vals[e]) end
    charge(floor(r.n / 4))
    return r
  end
  if ta == "set" and tb == "set" then
    local r, e = set_op(op, a, b)
    if r then charge(floor((a.n + b.n) / 4)) end
    return r, e
  end
  return bad_operands(op, a, b)
end

-- Augmented assignment (a += b ...). Lists, sets and dicts are changed in
-- place like Python, so other names for the same object see the change.
function M.inplace(op, a, b)
  local ta, tb = typename(a), typename(b)
  if ta == "list" and op == "+" then
    local arr, e = M.to_array(b, M.name_of or function(k) return M.short_signal(k) end)
    if not arr then return nil, e end
    if a.n + arr.n > M.MAX_LEN then return nil, "list too long (over 100,000 items)" end
    for i = 1, arr.n do a[a.n + i] = arr[i] end
    a.n = a.n + arr.n
    charge(floor(arr.n / 4))
    return a
  end
  if ta == "list" and op == "*" and intlike(b) then
    local r, e = repeat_seq(a, num(b), "list")
    if not r then return nil, e end
    for i = r.n + 1, a.n do a[i] = nil end
    for i = 1, r.n do a[i] = r[i] end
    a.n = r.n
    return a
  end
  if ta == "set" and tb == "set" and (op == "|" or op == "&" or op == "-" or op == "^") then
    local r, e = set_op(op, a, b)
    if not r then return nil, e end
    a.keys, a.order, a.n = r.keys, r.order, r.n
    charge(floor((a.n + b.n) / 4)) -- (a is the result here)
    return a
  end
  if ta == "dict" and tb == "dict" and op == "|" then
    for _, e in ipairs(b.order) do M.dict_set(a, b.keys[e], b.vals[e]) end
    charge(floor(b.n / 4))
    return a
  end
  return M.binop(op, a, b)
end

local unop
function M.unop(op, a)
  if op == "not" then return not truthy(a) end
  if is_ref(a) then return unop(op, deref(a)) end
  return unop(op, a)
end

unop = function(op, a)
  if op == "neg" then
    if intlike(a) then return int32.neg(num(a)) end
    if is_float(a) then return F(-a.v) end
    if type(a) == "table" and a.t == "vec" then
      local rv = {}
      for k, x in pairs(a.v) do rv[k] = int32.neg(x); touch(1) end
      return { t = "vec", v = rv, s = a.s }
    end
    return nil, "bad operand type for unary -: '" .. typename(a) .. "'"
  end
  if op == "~" then
    if intlike(a) then return int32.bnot(num(a)) end
    return nil, "bad operand type for unary ~: '" .. typename(a) .. "'"
  end
  if op == "pos" then
    if is_numeric(a) then return intlike(a) and num(a) or a end
    return nil, "bad operand type for unary +: '" .. typename(a) .. "'"
  end
end

local function ordered(op, a, b)
  if op == "<" then return a < b end
  if op == "<=" then return a <= b end
  if op == ">" then return a > b end
  return a >= b
end

local function less(op, a, b, depth)
  if is_numeric(a) and is_numeric(b) then return ordered(op, num(a), num(b)) end
  if is_ref(a) or is_ref(b) then
    return less(op, is_ref(a) and deref(a) or a, is_ref(b) and deref(b) or b, depth)
  end
  local ta, tb = typename(a), typename(b)
  if ta == "str" and tb == "str" then
    touch(floor(math.min(#a, #b) / 16))
    return ordered(op, a, b)
  end
  if ta == tb and (ta == "list" or ta == "tuple") then
    depth = (depth or 0) + 1
    if depth > M.MAX_DEPTH then throw("maximum nesting depth exceeded in comparison") end
    local n = math.min(a.n, b.n)
    for i = 1, n do
      touch(1)
      if not eq(a[i], b[i]) then return less(op, a[i], b[i], depth) end
    end
    return ordered(op, a.n, b.n)
  end
  if ta == "set" and tb == "set" then
    local x, y = a, b
    if op == ">=" or op == ">" then x, y = b, a end
    touch(x.n)
    for e in pairs(x.keys) do if y.keys[e] == nil then return false end end
    if op == "<" or op == ">" then return x.n < y.n end -- proper subset
    return true
  end
  return nil, "'" .. op .. "' not supported between '" .. ta .. "' and '" .. tb .. "'"
end

-- Membership. `resolve(name)` -> key for signal names (wires).
function M.contains(container, x, resolve)
  if is_ref(container) then container = deref(container) end
  if is_ref(x) then x = deref(x) end
  local t = typename(container)
  if t == "str" then
    if type(x) ~= "string" then return nil, "'in <string>' requires a string" end
    touch(floor(#container / 16))
    return M.find_text(container, x, 1) ~= nil
  end
  if t == "list" or t == "tuple" then
    for i = 1, container.n do
      touch(1)
      if rawequal(container[i], x) or eq(container[i], x) then return true end
    end
    return false
  end
  if t == "dict" or t == "set" then
    local e, err = enc(x)
    if e == nil then return nil, err end
    return container.keys[e] ~= nil
  end
  if t == "range" then
    if not intlike(x) and not is_float(x) then return false end
    local v = num(x)
    if v ~= floor(v) then return false end
    local r = container
    if r.step > 0 then
      if v < r.start or v >= r.stop then return false end
    else
      if v > r.start or v <= r.stop then return false end
    end
    return (v - r.start) % r.step == 0
  end
  if t == "signals" then
    if type(x) ~= "string" then return false end
    local key = resolve(x)
    return key ~= nil and container.v[key] ~= nil
  end
  return nil, "argument of type '" .. t .. "' is not iterable"
end

-- Comparisons. Returns boolean or nil, error.
function M.compare(op, a, b, resolve)
  if op == "==" then return eq(a, b) end
  if op == "!=" then return not eq(a, b) end
  if op == "is" or op == "is not" then
    local same
    if type(a) == "table" and type(b) == "table" then
      same = rawequal(a, b) or (a.t == "none" and b.t == "none")
    else
      same = a == b
    end
    if op == "is" then return same end
    return not same
  end
  if op == "in" or op == "not in" then
    local r, e = M.contains(b, a, resolve)
    if r == nil then return nil, e end
    if op == "in" then return r end
    return not r
  end
  return less(op, a, b)
end

return M
