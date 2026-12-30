-- The help of library programs, taken from their comments: help(name) and help(name.function).
--   * a program: the comment at its top, then its functions
--   * a function: the comment right above its def, or the one its body starts with
-- It reads the text, so a program that doesn't compile has its help too.

local M = {}

-- The comment lines from line i on, without "# ". only_indented: the comment of a function's body.
local function comment(lines, i, only_indented)
  local out = {}
  while lines[i] do
    local text = lines[i]:match(only_indented and "^%s+#+ ?(.*)$" or "^#+ ?(.*)$")
    if not text then break end
    out[#out + 1] = text
    i = i + 1
  end
  -- (lines of dashes and empty lines around the text are decoration)
  local function empty(s) return s and not s:find("[%w\128-\255]") end
  while empty(out[#out]) do out[#out] = nil end
  while empty(out[1]) do table.remove(out, 1) end
  return out
end

local function lines_of(source)
  local lines = {}
  for line in (source:gsub("\r", "") .. "\n"):gmatch("([^\n]*)\n") do
    lines[#lines + 1] = line:gsub("\t", "    "):gsub("%c", "")
  end
  return lines
end

-- The comment at the top of a program, as lines, and whether it is right above a def: then it is the comment of
-- that function too.
local function top(lines)
  local i = 1
  while lines[i] and not lines[i]:find("%S") do i = i + 1 end
  local n = i
  while lines[n] and lines[n]:find("^#") do n = n + 1 end
  return comment(lines, i), lines[n] ~= nil and lines[n]:find("^def%s") ~= nil
end

-- The def that starts in line i: its name, "name(parameters)", and its last line.
local function signature(lines, i)
  local name = lines[i]:match("^def%s+([%a_][%w_]*)%s*%(")
  if not name then return nil end
  local out, depth, quote = {}, 0, nil
  local line, at = i, lines[i]:find("(", 1, true)
  while lines[line] do
    local s = lines[line]
    while at <= #s do
      local c = s:sub(at, at)
      if quote then
        if c == "\\" then
          out[#out + 1] = c
          at = at + 1
          c = s:sub(at, at)
        elseif c == quote then quote = nil end
      elseif c == "#" then break
      elseif c == "'" or c == '"' then quote = c
      elseif c == "(" or c == "[" or c == "{" then depth = depth + 1
      elseif c == ")" or c == "]" or c == "}" then depth = depth - 1
      end
      out[#out + 1] = c
      if depth == 0 then return name, name .. table.concat(out), line end
      at = at + 1
    end
    quote = nil -- (a string ends with its line)
    while out[#out] == " " do out[#out] = nil end
    if out[#out] == "," then out[#out + 1] = " " end
    line = line + 1
    at = lines[line] and lines[line]:find("%S") or 1
  end
end

-- The functions of a program that aren't inside something else: { name, signature, comment = lines } each.
local function functions(lines)
  local list, by_name = {}, {}
  for i = 1, #lines do
    local name, text, last = signature(lines, i)
    if name then
      local first = i
      while first > 1 and lines[first - 1]:find("^#") do first = first - 1 end
      local about = first < i and comment(lines, first) or {}
      if not about[1] then about = comment(lines, last + 1, true) end
      local f = by_name[name]
      if not f then -- (the last def of a name counts)
        f = { name = name }
        by_name[name] = f
        list[#list + 1] = f
      end
      f.signature, f.comment = text, about
    end
  end
  return list, by_name
end

-- The first line of a program's help, or nil.
function M.summary(source) return (top(lines_of(source)))[1] end

-- help(name): title is the name that programs import it by.
function M.program(title, source)
  local lines = lines_of(source)
  local about, of_first = top(lines)
  local out = { "## " .. title }
  for _, l in ipairs(about) do out[#out + 1] = l end
  local shown = {}
  for _, f in ipairs((functions(lines))) do
    if f.name:sub(1, 1) ~= "_" then shown[#shown + 1] = f end
  end
  if shown[1] then
    if about[1] then out[#out + 1] = "" end
    out[#out + 1] = "## Functions"
    for _, f in ipairs(shown) do
      out[#out + 1] = "  " .. f.signature
      if f.comment[1] and not (of_first and f.comment[1] == about[1]) then out[#out + 1] = "      " .. f.comment[1] end
    end
    out[#out + 1] = ""
    out[#out + 1] = "help(" .. title .. "." .. shown[1].name .. ") explains one of them."
  elseif not about[1] then
    out[#out + 1] = "It has no help. Write a comment at the top of the program, and it shows here."
  end
  return table.concat(out, "\n")
end

-- help(name.function), or nil if the program has no such function.
function M.func(title, source, name)
  local _, by_name = functions(lines_of(source))
  local f = by_name[name]
  if not f then return nil end
  local module = title:match("([^.]+)$")
  return "## " .. title .. "." .. f.signature .. "\n" .. (f.comment[1] and table.concat(f.comment, "\n")
    or "It has no help. Write a comment right above def " .. name .. " in " .. module .. ", and it shows here.")
end

-- help(topic) for a program or a function of one. get(name): the text of the program that is imported by that
-- name, or nil. Returns the help, or nil and what is wrong (nil: there is no such program).
function M.find(topic, get)
  local source = get(topic)
  if source then return M.program(topic, source) end
  local title, name = topic:match("^(.+)%.([%a_][%w_]*)$")
  source = title and get(title)
  if not source then return nil end
  local text = M.func(title, source, name)
  if text then return text end
  return nil, "The program " .. title .. " has no function called '" .. name .. "'. Try help(" .. title .. ")."
end

return M
