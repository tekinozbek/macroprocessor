-- 32-bit signed integer arithmetic on Lua 5.2 numbers (doubles), matching
-- Factorio signal values. Results wrap on overflow. Division and modulo floor
-- toward negative infinity, as in Python.

local bit32 = bit32

local M = {}

local TWO32 = 4294967296
local TWO31 = 2147483648

local floor = math.floor

local function wrap(x)
  x = floor(x) % TWO32
  if x >= TWO31 then x = x - TWO32 end
  return x
end
M.wrap = wrap

function M.add(a, b) return wrap(a + b) end
function M.sub(a, b) return wrap(a - b) end
function M.neg(a) return wrap(-a) end

-- Exact a*b mod 2^32: split one operand into 16-bit halves so no partial
-- product exceeds 2^53.
local function mul(a, b)
  local ua, ub = a % TWO32, b % TWO32
  local al = ua % 65536
  local ah = (ua - al) / 65536
  local hi = (ah * ub) % 65536
  return wrap(al * ub + hi * 65536)
end
M.mul = mul

-- Returns result, or nil + error message.
function M.floordiv(a, b)
  if b == 0 then return nil, "division by zero" end
  return wrap(floor(a / b))
end

function M.mod(a, b)
  if b == 0 then return nil, "modulo by zero" end
  local q = floor(a / b)
  return wrap(a - b * q)
end

function M.pow(a, e)
  if e < 0 then return nil, "negative exponent" end
  local result = 1
  while e > 0 do
    if e % 2 == 1 then result = mul(result, a) end
    a = mul(a, a)
    e = floor(e / 2)
  end
  return result
end

function M.band(a, b) return wrap(bit32.band(a % TWO32, b % TWO32)) end
function M.bor(a, b) return wrap(bit32.bor(a % TWO32, b % TWO32)) end
function M.bxor(a, b) return wrap(bit32.bxor(a % TWO32, b % TWO32)) end
function M.bnot(a) return wrap(bit32.bnot(a % TWO32)) end

function M.shl(a, n)
  if n < 0 or n > 31 then return nil, "shift count out of range: " .. n end
  return wrap(bit32.lshift(a % TWO32, n))
end

function M.shr(a, n)
  if n < 0 or n > 31 then return nil, "shift count out of range: " .. n end
  return wrap(bit32.arshift(a % TWO32, n))
end

return M
