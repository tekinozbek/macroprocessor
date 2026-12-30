-- String helpers that run in linear time.
--
-- Lua patterns such as "%s+$" or "^%s*(.-)%s*$" backtrack: on a long run of
-- whitespace that isn't at the end of the string they take quadratic time
-- (a 100,000-character string took tens of seconds). Programs, the compiler
-- and the editor trim text through these instead.

local M = {}

local byte = string.byte

-- Lua's %s: space, \t, \n, \v, \f, \r
local function is_space(b)
  return b == 32 or (b >= 9 and b <= 13)
end
M.is_space = is_space

-- Without trailing whitespace.
function M.rtrim(s)
  local j = #s
  while j > 0 and is_space(byte(s, j)) do j = j - 1 end
  return s:sub(1, j)
end

-- Without leading and trailing whitespace.
function M.trim(s)
  local i = s:find("%S") -- a single character class: no backtracking
  if not i then return "" end
  local j = #s
  while is_space(byte(s, j)) do j = j - 1 end
  return s:sub(i, j)
end

-- At most n bytes, with "..." after a text that is cut, and never cut inside a UTF-8 character.
function M.cut(s, n)
  if #s <= n then return s end
  while n > 0 and byte(s, n + 1) >= 128 and byte(s, n + 1) < 192 do n = n - 1 end
  return s:sub(1, n) .. "..."
end

-- How many bytes a and b share at the start. Halves the range and compares pieces: going
-- byte by byte took milliseconds per key press in a long program.
function M.common_prefix(a, b)
  local lo, hi = 0, math.min(#a, #b) -- the first lo bytes are equal; hi is the most there can be
  while lo < hi do
    local mid = math.floor((lo + hi + 1) / 2)
    if a:sub(lo + 1, mid) == b:sub(lo + 1, mid) then lo = mid else hi = mid - 1 end
  end
  return lo
end

-- The same at the end, at most `limit` bytes.
function M.common_suffix(a, b, limit)
  local lo, hi = 0, limit
  while lo < hi do
    local mid = math.floor((lo + hi + 1) / 2)
    if a:sub(#a - mid + 1, #a - lo) == b:sub(#b - mid + 1, #b - lo) then lo = mid else hi = mid - 1 end
  end
  return lo
end

-- Where two texts differ: the bytes before the change, the text it removed and the text it put there.
function M.diff(old, new)
  local pre = M.common_prefix(old, new)
  local suf = M.common_suffix(old, new, math.min(#old, #new) - pre)
  return pre, old:sub(pre + 1, #old - suf), new:sub(pre + 1, #new - suf)
end

return M
