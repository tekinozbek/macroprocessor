-- Source text -> token list, with NEWLINE / INDENT / DEDENT like Python.
-- Token: { type = "NAME"|"INT"|"FLOAT"|"STRING"|"FSTRING"|"OP"|"KW"|"NEWLINE"|"INDENT"|"DEDENT"|"EOF",
--          value = ..., raw = string, line = n, col = n }

local M = {}

local KEYWORDS = {
  ["if"] = true, ["elif"] = true, ["else"] = true, ["while"] = true,
  ["break"] = true, ["continue"] = true, ["pass"] = true,
  ["and"] = true, ["or"] = true, ["not"] = true,
  ["True"] = true, ["False"] = true, ["None"] = true,
  ["def"] = true, ["return"] = true, ["for"] = true, ["in"] = true, ["is"] = true,
  ["global"] = true, ["del"] = true, ["lambda"] = true,
  ["assert"] = true,
  -- reserved, not supported
  ["class"] = true, ["try"] = true, ["except"] = true, ["finally"] = true,
  ["import"] = true, ["from"] = true, ["with"] = true, ["yield"] = true, ["nonlocal"] = true,
  ["raise"] = true, ["as"] = true, ["async"] = true, ["await"] = true,
}
M.KEYWORDS = KEYWORDS

-- Longest first.
local OPS = {
  "//=", "<<=", ">>=", "**=",
  "**", "//", "<<", ">>", "<=", ">=", "==", "!=", "->",
  "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=",
  "+", "-", "*", "/", "%", "&", "|", "^", "~", "<", ">", "=",
  "(", ")", "[", "]", "{", "}", ":", ",", ".", ";",
}

local MAX_LITERAL = 4294967295

local function err(line, col, msg)
  error({ compile_error = true, line = line, col = col, msg = msg }, 0)
end
M.err = err

-- The number that the digits are in this base, or nil. At most MAX_LITERAL + 1: Lua 5.4 has 64-bit
-- integers, so there tonumber(s, base) wraps for a long number.
local function digits(s, base)
  local v = s ~= "" and 0 or nil
  for c in s:gmatch(".") do
    local d = tonumber(c, base)
    if not d then return nil end
    v = math.min(v * base + d, MAX_LITERAL + 1)
  end
  return v
end

local function parse_int(raw, line, col)
  local s = raw:gsub("_", "")
  local v
  local prefix = s:sub(1, 2):lower()
  if prefix == "0x" then
    v = digits(s:sub(3), 16)
  elseif prefix == "0b" then
    v = digits(s:sub(3), 2)
  elseif prefix == "0o" then
    v = digits(s:sub(3), 8)
  else
    if #s > 1 and s:sub(1, 1) == "0" and s:find("[1-9]") then
      err(line, col, "leading zeros are not allowed in integers (use 0o for octal)")
    end
    v = digits(s, 10)
  end
  if not v or raw:find("__") or raw:sub(-1) == "_" then
    err(line, col, "invalid integer literal '" .. raw .. "'")
  end
  if v > MAX_LITERAL then
    err(line, col, "integer literal too large: " .. raw)
  end
  -- Values above int32 max wrap, so 0xFFFFFFFF == -1.
  if v >= 2147483648 then v = v - 4294967296 end
  return math.floor(v)
end

-- Scans a quoted string starting at text[i] (the quote); returns value and index of closing quote.
local function scan_string(text, i, line, col)
  local q = text:sub(i, i)
  local j = i + 1
  local buf = {}
  while true do
    local d = text:sub(j, j)
    if d == "" then err(line, col, "unterminated string") end
    if d == q then break end
    if d == "\\" then
      local e = text:sub(j + 1, j + 1)
      if e == "" then err(line, col, "unterminated string") end
      local simple = ({ n = "\n", t = "\t", r = "\r", ["0"] = "\0", ["\\"] = "\\", ["'"] = "'", ['"'] = '"' })[e]
      if simple then
        buf[#buf + 1] = simple
        j = j + 2
      elseif e == "x" then
        local hex = text:match("^%x%x", j + 2)
        if not hex then err(line, col, "invalid \\x escape: needs two hex digits") end
        buf[#buf + 1] = string.char(tonumber(hex, 16))
        j = j + 4
      else
        -- unknown escapes keep the backslash, like Python
        buf[#buf + 1] = "\\" .. e
        j = j + 2
      end
    else
      buf[#buf + 1] = d
      j = j + 1
    end
  end
  return table.concat(buf), j
end

function M.tokenize(src)
  src = src:gsub("\r\n", "\n"):gsub("\r", "\n")
  if src:sub(-1) ~= "\n" then src = src .. "\n" end

  local tokens = { text = src } -- (the text: assert shows its condition as it is written)
  local function push(type, value, raw, line, col)
    tokens[#tokens + 1] = { type = type, value = value, raw = raw, line = line, col = col }
  end

  local indents = { 0 }
  local indent_char = nil -- " " or "\t", fixed by first indented line
  local depth = 0         -- bracket nesting
  local line = 0
  local pos = 1
  local len = #src

  while pos <= len do
    local nl = src:find("\n", pos, true)
    local text = src:sub(pos, nl - 1)
    pos = nl + 1
    line = line + 1

    local i = 1
    if depth == 0 then
      local ws = text:match("^[ \t]*")
      local rest = text:sub(#ws + 1)
      if rest == "" or rest:sub(1, 1) == "#" then
        goto continue_line -- blank or comment-only line
      end
      if ws ~= "" then
        if ws:find(" ") and ws:find("\t") then
          err(line, 1, "indentation mixes tabs and spaces")
        end
        local c = ws:sub(1, 1)
        if indent_char == nil then
          indent_char = c
        elseif indent_char ~= c then
          err(line, 1, "indentation mixes tabs and spaces")
        end
      end
      local level = #ws
      if level > indents[#indents] then
        indents[#indents + 1] = level
        push("INDENT", nil, ws, line, 1)
      else
        while level < indents[#indents] do
          indents[#indents] = nil
          push("DEDENT", nil, "", line, 1)
        end
        if level ~= indents[#indents] then
          err(line, 1, "unindent does not match any outer indentation level")
        end
      end
      i = #ws + 1
    end

    local n = #text
    while i <= n do
      local c = text:sub(i, i)
      local col = i
      if c == " " or c == "\t" then
        i = i + 1
      elseif c == "#" then
        break
      elseif c:match("[A-Za-z_]") then
        local word = text:match("^[A-Za-z_][A-Za-z0-9_]*", i)
        local q = text:sub(i + #word, i + #word)
        if (word == "f" or word == "F") and (q == '"' or q == "'") then
          -- f-string: the parser splits the text into literal parts and {expressions}
          local v, j = scan_string(text, i + 1, line, col)
          push("FSTRING", v, text:sub(i, j), line, col)
          i = j + 1
          goto continue_char
        end
        if KEYWORDS[word] then
          push("KW", word, word, line, col)
        else
          push("NAME", word, word, line, col)
        end
        i = i + #word
      elseif c:match("%d") or (c == "." and text:sub(i + 1, i + 1):match("%d")
          and not (tokens[#tokens] and (tokens[#tokens].type == "NAME" or tokens[#tokens].value == ")"
            or tokens[#tokens].value == "]"))) then
        -- after a dot it is a signal's digit, never a float: w.0.set(5) is (w.0).set(5)
        local prev = tokens[#tokens]
        local after_dot = prev and prev.type == "OP" and prev.value == "."
        local fraw = not after_dot and (text:match("^%d[%d_]*%.[%d_]*[eE][+-]?%d+", i) or text:match("^%d[%d_]*[eE][+-]?%d+", i)
          or text:match("^%d[%d_]*%.[%d_]*", i) or text:match("^%.%d[%d_]*[eE][+-]?%d+", i)
          or text:match("^%.%d[%d_]*", i))
        if fraw and not text:match("^0[xXbBoO]", i) then
          local after = text:sub(i + #fraw, i + #fraw)
          if after:match("[A-Za-z0-9_.]") then err(line, col, "invalid number literal") end
          local v = tonumber((fraw:gsub("_", "")))
          if not v then err(line, col, "invalid number literal '" .. fraw .. "'") end
          push("FLOAT", v, fraw, line, col)
          i = i + #fraw
          goto continue_char
        end
        local raw = text:match("^0[xX][%x_]+", i) or text:match("^0[bB][01_]+", i)
          or text:match("^0[oO][0-7_]+", i) or text:match("^[%d_]+", i)
        local after = text:sub(i + #raw, i + #raw)
        if after:match("[A-Za-z0-9_]") then
          err(line, col, "invalid number literal")
        end
        push("INT", parse_int(raw, line, col), raw, line, col)
        i = i + #raw
      elseif c == '"' or c == "'" then
        local v, j = scan_string(text, i, line, col)
        push("STRING", v, text:sub(i, j), line, col)
        i = j + 1
      else
        local op
        for _, o in ipairs(OPS) do
          if text:sub(i, i + #o - 1) == o then op = o break end
        end
        if not op then err(line, col, "unexpected character '" .. c .. "'") end
        if op == "(" or op == "[" or op == "{" then
          depth = depth + 1
        elseif op == ")" or op == "]" or op == "}" then
          depth = depth - 1
          if depth < 0 then err(line, col, "unmatched '" .. op .. "'") end
        end
        push("OP", op, op, line, col)
        i = i + #op
      end
      ::continue_char::
    end

    if depth == 0 then
      local last = tokens[#tokens]
      if last and last.type ~= "NEWLINE" and last.type ~= "INDENT" and last.type ~= "DEDENT" then
        push("NEWLINE", nil, "", line, n + 1)
      end
    end
    ::continue_line::
  end

  if depth > 0 then err(line, 1, "unclosed bracket at end of program") end
  while #indents > 1 do
    indents[#indents] = nil
    push("DEDENT", nil, "", line + 1, 1)
  end
  push("EOF", nil, "", line + 1, 1)
  return tokens
end

return M
