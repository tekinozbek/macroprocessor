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

return M
