-- Token list -> AST (recursive descent, Python-like precedence).
--
-- Expressions (every node has line, col):
--   {k="int", value} {k="float", value} {k="str", value} {k="bool", value} {k="none"}
--   {k="name", name}
--   {k="port", side="input"|"output", chan="both"|"red"|"green", label}       whole signal set
--   {k="sig", side, chan, label, signal=string | key=expr}                     one signal
--   {k="bin", op, l, r} {k="un", op="neg"|"pos"|"~"|"not", e}
--   {k="cmp", ops, operands} {k="and"|"or", l, r} {k="ifexp", cond, a, b}
--   {k="call", func=expr, args={...}, kwargs={{name, value}...}}
--   {k="attr", obj, name} {k="index", obj, index} {k="slice", obj, lo, hi, step}
--   {k="list"|"tuple"|"set", items} {k="dict", keys, vals}
--   {k="fstr", parts={ {lit=s} | {e=expr, conv="r"|"s"|nil, spec=parts|nil} }}
--   {k="comp", kind="list"|"set"|"dict", elt, key, val, gens={{target, iter, conds}}}
-- Statements:
--   {k="assign", targets={...}, value}  (a = b = v gives two targets)
--   {k="aug", op, target, value} {k="expr", e} {k="pass"} {k="break"} {k="continue"}
--   {k="return", value|nil} {k="global", names} {k="del", targets}
--   {k="if", branches={{cond, body}...}, orelse} {k="while", cond, body}
--   {k="for", target, iter, body} {k="def", name, params={{name, default}...}, body}
--   {k="assert", cond, msg|nil, text}  (text: the condition as it is written)
--   {k="import", items={{module, alias|nil, line, col}...}}
--   {k="from", module, names={{name, alias|nil, line, col}...}}    (see compiler.lua, link)

local lexer = require("script.lexer")
local text = require("script.text")
local err = lexer.err

local M = {}

local PORTS = { input = true, output = true }

local AUG_OPS = {
  ["+="] = "+", ["-="] = "-", ["*="] = "*", ["/="] = "/", ["//="] = "//", ["%="] = "%",
  ["**="] = "**", ["&="] = "&", ["|="] = "|", ["^="] = "^", ["<<="] = "<<", [">>="] = ">>",
}

local CMP_OPS = { ["<"] = true, ["<="] = true, [">"] = true, [">="] = true, ["=="] = true, ["!="] = true }

local UNSUPPORTED = {
  class = "classes", try = "try/except", except = "try/except", finally = "try/finally",
  with = "with", yield = "generators",
  nonlocal = "nonlocal", raise = "raise", as = "as", async = "async", await = "await",
}

-- Re-anchors every node of an f-string sub-expression at the f-string token.
local function relocate(n, t, seen)
  if type(n) ~= "table" or seen[n] then return end
  seen[n] = true
  if n.k then n.line = t.line n.col = t.col end
  for _, v in pairs(n) do relocate(v, t, seen) end
end

local function parse_sub(src, t)
  src = text.trim(src)
  local ok, res = pcall(function() return M.parse(lexer.tokenize(src), true) end)
  if not ok then
    if type(res) == "table" and res.compile_error then
      err(t.line, t.col, "in f-string: " .. res.msg)
    end
    error(res, 0)
  end
  relocate(res, t, {})
  return res
end

-- Splits f-string text into { {lit=s} | {e=node, conv="r"|"s"|nil, spec=parts|nil} }.
function M.fstring_parts(s, t)
  local parts = {}
  local buf = {}
  local i, n = 1, #s
  local function flush()
    if #buf > 0 then
      parts[#parts + 1] = { lit = table.concat(buf) }
      buf = {}
    end
  end
  while i <= n do
    local c = s:sub(i, i)
    if c == "{" and s:sub(i + 1, i + 1) == "{" then
      buf[#buf + 1] = "{"
      i = i + 2
    elseif c == "}" and s:sub(i + 1, i + 1) == "}" then
      buf[#buf + 1] = "}"
      i = i + 2
    elseif c == "}" then
      err(t.line, t.col, "f-string: single '}' is not allowed (use '}}')")
    elseif c == "{" then
      -- find the end of the expression: '!', ':' or '}' outside brackets and quotes
      local j = i + 1
      local depth, quote = 0, nil
      local stop
      while j <= n do
        local d = s:sub(j, j)
        if quote then
          if d == quote then quote = nil end
        elseif d == "'" or d == '"' then
          quote = d
        elseif d == "(" or d == "[" or d == "{" then
          depth = depth + 1
        elseif (d == ")" or d == "]" or d == "}") and depth > 0 then
          depth = depth - 1
        elseif depth == 0 and (d == "}" or d == ":" or (d == "!" and s:sub(j + 1, j + 1) ~= "=")) then
          stop = d
          break
        end
        j = j + 1
      end
      if not stop then err(t.line, t.col, "f-string: expecting '}'") end
      local src = s:sub(i + 1, j - 1)
      local self_doc
      -- f"{x=}": the expression, then "=" and optional spaces (a linear scan, see script/text.lua)
      local trimmed = text.rtrim(src)
      local before = trimmed:sub(-1) == "=" and trimmed:sub(1, -2) or nil
      if before and not before:match("[=!<>]$") then
        self_doc = src
        src = before
      end
      if not src:find("%S") then err(t.line, t.col, "f-string: empty expression not allowed") end
      local part = { e = parse_sub(src, t) }
      i = j
      if stop == "!" then
        part.conv = s:sub(i + 1, i + 1)
        if part.conv ~= "r" and part.conv ~= "s" then
          err(t.line, t.col, "f-string: conversion must be !r or !s")
        end
        i = i + 2
        stop = s:sub(i, i)
        if stop ~= ":" and stop ~= "}" then err(t.line, t.col, "f-string: expecting '}'") end
      end
      if stop == ":" then
        -- format spec up to the matching '}', may contain nested {expr}
        local k = i + 1
        local nest = 0
        while k <= n do
          local d = s:sub(k, k)
          if d == "{" then nest = nest + 1
          elseif d == "}" then
            if nest == 0 then break end
            nest = nest - 1
          end
          k = k + 1
        end
        if k > n then err(t.line, t.col, "f-string: expecting '}'") end
        part.spec = M.fstring_parts(s:sub(i + 1, k - 1), t)
        i = k
      end
      if self_doc then
        buf[#buf + 1] = self_doc
        if not part.conv and not part.spec then part.conv = "r" end
      end
      flush()
      parts[#parts + 1] = part
      i = i + 1
    else
      buf[#buf + 1] = c
      i = i + 1
    end
  end
  flush()
  return parts
end

function M.parse(tokens, expr_only)
  local p = 1

  local function advance()
    local t = tokens[p]
    p = p + 1
    return t
  end
  local function is_op(v, t)
    t = t or tokens[p]
    return t.type == "OP" and t.value == v
  end
  local function is_kw(v, t)
    t = t or tokens[p]
    return t.type == "KW" and t.value == v
  end
  local function describe(t)
    if t.type == "NEWLINE" then return "end of line" end
    if t.type == "INDENT" then return "indent" end
    if t.type == "DEDENT" then return "dedent" end
    if t.type == "EOF" then return "end of program" end
    return "'" .. t.raw .. "'"
  end
  local function fail(t, msg) err(t.line, t.col, msg) end
  local function expect_op(v)
    local t = tokens[p]
    if not is_op(v, t) then fail(t, "expected '" .. v .. "', got " .. describe(t)) end
    return advance()
  end
  local function expect_name()
    local t = tokens[p]
    if t.type ~= "NAME" then fail(t, "expected a name, got " .. describe(t)) end
    return advance()
  end
  local function node(k, t, fields)
    fields = fields or {}
    fields.k = k
    fields.line = t.line
    fields.col = t.col
    return fields
  end
  local function check_unsupported(t)
    if t.type == "KW" and UNSUPPORTED[t.value] then
      fail(t, UNSUPPORTED[t.value] .. " is not supported")
    end
  end

  local expr, or_test, exprlist, target_list

  -- comprehension tail: for target in iter [if cond]...
  local function comp_gens()
    local gens = {}
    while is_kw("for") do
      advance()
      local target = target_list()
      if not is_kw("in") then fail(tokens[p], "expected 'in', got " .. describe(tokens[p])) end
      advance()
      local iter = or_test()
      local conds = {}
      while is_kw("if") do
        advance()
        conds[#conds + 1] = or_test()
      end
      gens[#gens + 1] = { target = target, iter = iter, conds = conds }
    end
    return gens
  end

  local function call_args()
    local args, kwargs = {}, {}
    while not is_op(")") do
      local t = tokens[p]
      if t.type == "NAME" and is_op("=", tokens[p + 1]) then
        advance()
        advance()
        kwargs[#kwargs + 1] = { name = t.value, value = expr(), line = t.line, col = t.col }
      else
        if #kwargs > 0 then fail(t, "positional argument after keyword argument") end
        if is_op("*") or is_op("**") then fail(t, "*args is not supported") end
        args[#args + 1] = expr()
        if is_kw("for") then
          fail(tokens[p], "generator expressions are not supported, use a list: [x for x in ...]")
        end
      end
      if not is_op(",") then break end
      advance()
    end
    expect_op(")")
    return args, kwargs
  end

  local function subscript(obj, t)
    -- obj[ index ] or obj[ lo:hi:step ]
    local lo, hi, step
    local is_slice = false
    if not is_op(":") then lo = expr() end
    if is_op(":") then
      is_slice = true
      advance()
      if not is_op("]") and not is_op(":") then hi = expr() end
      if is_op(":") then
        advance()
        if not is_op("]") then step = expr() end
      end
    elseif is_op(",") then
      local items = { lo }
      while is_op(",") do
        advance()
        if is_op("]") then break end
        items[#items + 1] = expr()
      end
      lo = node("tuple", t, { items = items })
    end
    expect_op("]")
    if is_slice then return node("slice", t, { obj = obj, lo = lo, hi = hi, step = step }) end
    return node("index", t, { obj = obj, index = lo })
  end

  -- input / output [.red|.green] [ ["sig"] | .X ]
  local function port(t)
    local chan = "both"
    if is_op(".") and tokens[p + 1].type == "NAME"
      and (tokens[p + 1].value == "red" or tokens[p + 1].value == "green") then
      advance()
      chan = advance().value
    end
    local label = t.value .. (chan ~= "both" and ("." .. chan) or "")
    if is_op("[") then
      advance()
      local idx = expr()
      expect_op("]")
      if idx.k == "str" then
        return node("sig", t, { side = t.value, chan = chan, label = label, signal = idx.value })
      end
      return node("sig", t, { side = t.value, chan = chan, label = label, key = idx })
    elseif is_op(".") and not is_op("(", tokens[p + 2]) then
      advance()
      local s = tokens[p]
      if s.type ~= "NAME" and s.type ~= "INT" and s.type ~= "KW" then
        fail(s, "expected signal letter after '.', e.g. " .. label .. ".A")
      end
      advance()
      return node("sig", s, { side = t.value, chan = chan, label = label, signal = "virtual:signal-" .. s.raw })
    end
    return node("port", t, { side = t.value, chan = chan, label = label })
  end

  local function atom()
    local t = tokens[p]
    check_unsupported(t)
    if t.type == "INT" then
      advance()
      return node("int", t, { value = t.value })
    elseif t.type == "FLOAT" then
      advance()
      return node("float", t, { value = t.value })
    elseif t.type == "STRING" or t.type == "FSTRING" then
      -- implicit concatenation, plain and f-strings mixed
      local parts = {}
      while tokens[p].type == "STRING" or tokens[p].type == "FSTRING" do
        local s = advance()
        if s.type == "STRING" then
          parts[#parts + 1] = { lit = s.value }
        else
          for _, part in ipairs(M.fstring_parts(s.value, s)) do parts[#parts + 1] = part end
        end
      end
      local merged = {}
      for _, part in ipairs(parts) do
        local last = merged[#merged]
        if part.lit and last and last.lit then last.lit = last.lit .. part.lit
        elseif part.lit then merged[#merged + 1] = { lit = part.lit }
        else merged[#merged + 1] = part end
      end
      if #merged == 0 then return node("str", t, { value = "" }) end
      if #merged == 1 and merged[1].lit then return node("str", t, { value = merged[1].lit }) end
      return node("fstr", t, { parts = merged })
    elseif is_kw("True", t) or is_kw("False", t) then
      advance()
      return node("bool", t, { value = t.value == "True" })
    elseif is_kw("None", t) then
      advance()
      return node("none", t)
    elseif t.type == "NAME" then
      advance()
      if PORTS[t.value] then return port(t) end
      return node("name", t, { name = t.value })
    elseif is_op("(", t) then
      advance()
      if is_op(")") then
        advance()
        return node("tuple", t, { items = {} })
      end
      local first = expr()
      if is_kw("for") then
        fail(tokens[p], "generator expressions are not supported, use a list: [x for x in ...]")
      end
      if is_op(",") then
        local items = { first }
        while is_op(",") do
          advance()
          if is_op(")") then break end
          items[#items + 1] = expr()
        end
        expect_op(")")
        local tup = node("tuple", t, { items = items })
        tup.paren = true
        return tup
      end
      expect_op(")")
      first.paren = true
      return first
    elseif is_op("[", t) then
      advance()
      local items = {}
      if not is_op("]") then
        local first = expr()
        if is_kw("for") then
          local gens = comp_gens()
          expect_op("]")
          return node("comp", t, { kind = "list", elt = first, gens = gens })
        end
        items[1] = first
        while is_op(",") do
          advance()
          if is_op("]") then break end
          items[#items + 1] = expr()
        end
      end
      expect_op("]")
      return node("list", t, { items = items })
    elseif is_op("{", t) then
      advance()
      if is_op("}") then
        advance()
        return node("dict", t, { keys = {}, vals = {} })
      end
      local first = expr()
      if is_op(":") then
        advance()
        local v = expr()
        if is_kw("for") then
          local gens = comp_gens()
          expect_op("}")
          return node("comp", t, { kind = "dict", key = first, val = v, gens = gens })
        end
        local keys, vals = { first }, { v }
        while is_op(",") do
          advance()
          if is_op("}") then break end
          keys[#keys + 1] = expr()
          expect_op(":")
          vals[#vals + 1] = expr()
        end
        expect_op("}")
        return node("dict", t, { keys = keys, vals = vals })
      end
      if is_kw("for") then
        local gens = comp_gens()
        expect_op("}")
        return node("comp", t, { kind = "set", elt = first, gens = gens })
      end
      local items = { first }
      while is_op(",") do
        advance()
        if is_op("}") then break end
        items[#items + 1] = expr()
      end
      expect_op("}")
      return node("set", t, { items = items })
    end
    fail(t, "expected an expression, got " .. describe(t))
  end

  local function postfix()
    local e = atom()
    while true do
      local t = tokens[p]
      if is_op("(", t) then
        advance()
        local args, kwargs
        local kt = tokens[p]
        if e.k == "name" and e.name == "help" and kt.type == "KW" and is_op(")", tokens[p + 1]) then
          -- help(for), help(while): keywords as topics
          advance()
          advance()
          args, kwargs = { node("str", kt, { value = kt.value }) }, {}
        else
          args, kwargs = call_args()
        end
        e = node("call", t, { func = e, args = args, kwargs = kwargs })
        e.line, e.col = e.func.line, e.func.col
      elseif is_op("[", t) then
        advance()
        e = subscript(e, t)
      elseif is_op(".", t) then
        advance()
        local nt = tokens[p]
        if nt.type == "INT" then advance() else nt = expect_name() end -- w.0 is signal-0, like input.0
        e = node("attr", nt, { obj = e, name = nt.raw })
      else
        return e
      end
    end
  end

  local factor

  local function power()
    local base = postfix()
    if is_op("**") then
      local t = advance()
      return node("bin", t, { op = "**", l = base, r = factor() })
    end
    return base
  end

  local nesting = 0
  local MAX_NESTING = 100
  local function nested(f)
    return function()
      nesting = nesting + 1
      if nesting > MAX_NESTING then fail(tokens[p], "expression nested too deeply") end
      local r = f()
      nesting = nesting - 1
      return r
    end
  end

  factor = function()
    local t = tokens[p]
    if is_op("-", t) or is_op("+", t) or is_op("~", t) then
      advance()
      local nt = tokens[p]
      local e = factor()
      -- fold negative literals (so -2147483648 works), but not -2 ** 2
      if t.value == "-" and (e.k == "int" or e.k == "float") and not e.paren
        and (nt.type == "INT" or nt.type == "FLOAT") and e.line == nt.line and e.col == nt.col then
        local v = e.value
        if e.k == "int" then
          v = v == -2147483648 and -2147483648 or 0 - v
        else
          v = -v
        end
        return node(e.k, t, { value = v })
      end
      return node("un", t, { op = t.value == "-" and "neg" or (t.value == "+" and "pos" or "~"), e = e })
    end
    return power()
  end
  factor = nested(factor)

  local function binary_level(next_level, ops)
    return function()
      local l = next_level()
      while tokens[p].type == "OP" and ops[tokens[p].value] do
        local t = advance()
        l = node("bin", t, { op = t.value, l = l, r = next_level() })
      end
      return l
    end
  end

  local term = binary_level(factor, { ["*"] = true, ["/"] = true, ["//"] = true, ["%"] = true })
  local sum = binary_level(term, { ["+"] = true, ["-"] = true })
  local shift = binary_level(sum, { ["<<"] = true, [">>"] = true })
  local bit_and = binary_level(shift, { ["&"] = true })
  local bit_xor = binary_level(bit_and, { ["^"] = true })
  local bit_or = binary_level(bit_xor, { ["|"] = true })

  local function cmp_op()
    local t = tokens[p]
    if t.type == "OP" and CMP_OPS[t.value] then advance() return t.value end
    if is_kw("in", t) then advance() return "in" end
    if is_kw("not", t) and is_kw("in", tokens[p + 1]) then advance() advance() return "not in" end
    if is_kw("is", t) then
      advance()
      if is_kw("not") then advance() return "is not" end
      return "is"
    end
  end

  local function comparison()
    local first = bit_or()
    local t0 = tokens[p]
    local op = cmp_op()
    if not op then return first end
    local ops, operands = { op }, { first, bit_or() }
    while true do
      op = cmp_op()
      if not op then break end
      ops[#ops + 1] = op
      operands[#operands + 1] = bit_or()
    end
    return node("cmp", t0, { ops = ops, operands = operands })
  end

  local not_test
  not_test = nested(function()
    if is_kw("not") then
      local t = advance()
      return node("un", t, { op = "not", e = not_test() })
    end
    return comparison()
  end)

  local function and_test()
    local l = not_test()
    while is_kw("and") do
      local t = advance()
      l = node("and", t, { l = l, r = not_test() })
    end
    return l
  end

  or_test = function()
    local l = and_test()
    while is_kw("or") do
      local t = advance()
      l = node("or", t, { l = l, r = and_test() })
    end
    return l
  end

  expr = function()
    if is_kw("lambda") then
      -- lambda [a, b, ...]: expr
      local t = advance()
      local params = {}
      if not is_op(":") then
        repeat
          local nt = expect_name()
          params[#params + 1] = node("param", nt, { name = nt.value })
        until not is_op(",") or not advance() or is_op(":")
      end
      expect_op(":")
      return node("lambda", t, { params = params, body = expr() })
    end
    local e = or_test()
    if is_kw("if") then
      local t = advance()
      local cond = or_test()
      if not is_kw("else") then fail(tokens[p], "expected 'else' in conditional expression") end
      advance()
      return node("ifexp", t, { cond = cond, a = e, b = expr() })
    end
    return e
  end
  expr = nested(expr)

  -- expr {, expr} [,]  -> single expr or tuple
  exprlist = function()
    local t = tokens[p]
    local first = expr()
    if not is_op(",") then return first end
    local items = { first }
    while is_op(",") do
      advance()
      local nt = tokens[p]
      if nt.type == "NEWLINE" or nt.type == "EOF" or is_op("=", nt) or is_op(";", nt) or is_op(":", nt) then break end
      items[#items + 1] = expr()
    end
    return node("tuple", t, { items = items })
  end

  -- for-loop / comprehension targets: names, subscripts, tuples of them
  target_list = function()
    local t = tokens[p]
    local first = bit_or()
    if not is_op(",") then return first end
    local items = { first }
    while is_op(",") do
      advance()
      if is_kw("in") then break end
      items[#items + 1] = bit_or()
    end
    return node("tuple", t, { items = items })
  end

  local function expect_newline()
    local t = tokens[p]
    if t.type == "NEWLINE" then advance() return end
    if is_op(";", t) then
      advance()
      if tokens[p].type == "NEWLINE" then advance() end
      return
    end
    if t.type == "EOF" or t.type == "DEDENT" then return end
    fail(t, "expected end of line, got " .. describe(t))
  end

  local function check_target(e, t)
    local k = e.k
    if k == "name" or k == "index" or k == "slice" then return e end
    if (k == "sig" or k == "port") then
      if e.side == "output" then return e end
      fail(t, "cannot assign to '" .. e.label .. "', only to output")
    end
    if k == "tuple" or k == "list" then
      for _, item in ipairs(e.items) do check_target(item, t) end
      return e
    end
    if k == "attr" then return e end -- w.A = v through a wire reference (checked when it runs)
    if k == "call" then fail(t, "cannot assign to a function call") end
    fail(t, "cannot assign to this expression")
  end

  -- The program's text of tokens a to b, on one line and without comments.
  local lines
  local function text_of(a, b)
    if not lines then
      lines = {}
      for l in tokens.text:gmatch("([^\n]*)\n") do lines[#lines + 1] = l end
    end
    local parts = {}
    while a <= b do
      local first, last = tokens[a], tokens[a]
      while a <= b and tokens[a].line == first.line do
        last = tokens[a]
        a = a + 1
      end
      parts[#parts + 1] = lines[first.line]:sub(first.col, last.col + #last.raw - 1)
    end
    return table.concat(parts, " ")
  end

  local function simple_statement()
    local t = tokens[p]
    check_unsupported(t)
    if is_kw("pass", t) then advance() expect_newline() return node("pass", t) end
    if is_kw("break", t) then advance() expect_newline() return node("break", t) end
    if is_kw("continue", t) then advance() expect_newline() return node("continue", t) end
    if is_kw("return", t) then
      advance()
      local value
      local nt = tokens[p]
      if nt.type ~= "NEWLINE" and nt.type ~= "EOF" and nt.type ~= "DEDENT" and not is_op(";", nt) then
        value = exprlist()
      end
      expect_newline()
      return node("return", t, { value = value })
    end
    if is_kw("assert", t) then
      advance()
      local from = p
      local cond = expr()
      if cond.k == "tuple" and #cond.items > 0 then
        fail(t, "this assert can never fail: write assert condition, message without the brackets")
      end
      local shown, msg = text_of(from, p - 1), nil
      if is_op(",") then
        advance()
        msg = expr()
      end
      expect_newline()
      return node("assert", t, { cond = cond, msg = msg, text = shown })
    end
    if is_kw("global", t) then
      advance()
      local names = { expect_name().value }
      while is_op(",") do
        advance()
        names[#names + 1] = expect_name().value
      end
      expect_newline()
      return node("global", t, { names = names })
    end
    -- a module path: name or name.name (shared.hysteresis)
    local function module_path()
      local mt = expect_name()
      local path = mt.value
      while is_op(".") do
        advance()
        path = path .. "." .. expect_name().value
      end
      return path, mt
    end
    if is_kw("import", t) then
      -- import a [as b], c ...
      advance()
      local items = {}
      repeat
        local path, mt = module_path()
        local item = { module = path, line = mt.line, col = mt.col }
        if is_kw("as") then
          advance()
          item.alias = expect_name().value
        end
        items[#items + 1] = item
      until not is_op(",") or not advance()
      expect_newline()
      return node("import", t, { items = items })
    end
    if is_kw("from", t) then
      -- from a import x [as y], z ...   (the names may be in parentheses)
      advance()
      local module = module_path()
      if not is_kw("import") then fail(tokens[p], "expected 'import', got " .. describe(tokens[p])) end
      advance()
      if is_op("*") then fail(tokens[p], "from " .. module .. " import * is not supported; name what you need") end
      local paren = is_op("(")
      if paren then advance() end
      local names = {}
      repeat
        if paren and is_op(")") then break end
        local nt = expect_name()
        local item = { name = nt.value, line = nt.line, col = nt.col }
        if is_kw("as") then
          advance()
          item.alias = expect_name().value
        end
        names[#names + 1] = item
      until not is_op(",") or not advance()
      if paren then expect_op(")") end
      if #names == 0 then fail(tokens[p], "expected a name, got " .. describe(tokens[p])) end
      expect_newline()
      return node("from", t, { module = module, names = names })
    end
    if is_kw("del", t) then
      advance()
      local e = exprlist()
      local targets = (e.k == "tuple" and not e.paren) and e.items or { e }
      for _, x in ipairs(targets) do
        if x.k ~= "index" and x.k ~= "name" then fail(t, "del only works on names and items, e.g. del d[key]") end
      end
      expect_newline()
      return node("del", t, { targets = targets })
    end

    local e = exprlist()
    local nt = tokens[p]
    if is_op("=", nt) then
      local targets = { check_target(e, nt) }
      advance()
      local value = exprlist()
      while is_op("=") do
        local at = advance()
        targets[#targets + 1] = check_target(value, at)
        value = exprlist()
      end
      expect_newline()
      return node("assign", t, { targets = targets, value = value })
    elseif nt.type == "OP" and AUG_OPS[nt.value] then
      advance()
      local target = check_target(e, nt)
      if target.k == "tuple" or target.k == "list" or target.k == "slice" then
        fail(nt, "augmented assignment needs a single target")
      end
      local value = exprlist()
      expect_newline()
      return node("aug", t, { op = AUG_OPS[nt.value], target = target, value = value })
    end
    expect_newline()
    return node("expr", t, { e = e })
  end

  local statement

  local function block()
    expect_op(":")
    if tokens[p].type ~= "NEWLINE" then
      -- single-line suite: if x: y = 1; z = 2
      local body = { simple_statement() }
      while tokens[p - 1].type ~= "NEWLINE" and tokens[p].type ~= "EOF" and tokens[p].type ~= "DEDENT" do
        body[#body + 1] = simple_statement()
      end
      return body
    end
    advance()
    local t = tokens[p]
    if t.type ~= "INDENT" then fail(t, "expected an indented block") end
    advance()
    local body = {}
    while tokens[p].type ~= "DEDENT" and tokens[p].type ~= "EOF" do
      body[#body + 1] = statement()
    end
    if tokens[p].type == "DEDENT" then advance() end
    return body
  end

  statement = function()
    local t = tokens[p]
    if t.type == "INDENT" then fail(t, "unexpected indent") end
    if is_kw("if", t) then
      advance()
      local branches = { { cond = expr(), body = block() } }
      local orelse
      while is_kw("elif") do
        advance()
        branches[#branches + 1] = { cond = expr(), body = block() }
      end
      if is_kw("else") then
        advance()
        orelse = block()
      end
      return node("if", t, { branches = branches, orelse = orelse })
    elseif is_kw("while", t) then
      advance()
      local cond = expr()
      local body = block()
      if is_kw("else") then fail(tokens[p], "while/else is not supported") end
      return node("while", t, { cond = cond, body = body })
    elseif is_kw("for", t) then
      advance()
      local target = target_list()
      check_target(target, t)
      if not is_kw("in") then fail(tokens[p], "expected 'in', got " .. describe(tokens[p])) end
      advance()
      local iter = exprlist()
      local body = block()
      if is_kw("else") then fail(tokens[p], "for/else is not supported") end
      return node("for", t, { target = target, iter = iter, body = body })
    elseif is_kw("def", t) then
      advance()
      local name = expect_name()
      expect_op("(")
      local params = {}
      local seen_default = false
      while not is_op(")") do
        if is_op("*") or is_op("**") then fail(tokens[p], "*args and **kwargs are not supported") end
        local pn = expect_name()
        local default
        if is_op(":") then fail(tokens[p], "type annotations are not supported") end
        if is_op("=") then
          advance()
          default = expr()
          seen_default = true
        elseif seen_default then
          fail(pn, "parameter without a default follows a parameter with a default")
        end
        params[#params + 1] = { name = pn.value, default = default, line = pn.line, col = pn.col }
        if not is_op(",") then break end
        advance()
      end
      expect_op(")")
      if is_op("->") then fail(tokens[p], "type annotations are not supported") end
      local body = block()
      return node("def", t, { name = name.value, params = params, body = body })
    elseif is_kw("elif", t) or is_kw("else", t) then
      fail(t, "'" .. t.value .. "' without a matching 'if'")
    end
    return simple_statement()
  end

  if expr_only then
    local e = exprlist()
    while tokens[p].type == "NEWLINE" do advance() end
    if tokens[p].type ~= "EOF" then fail(tokens[p], "unexpected " .. describe(tokens[p])) end
    return e
  end

  local program = {}
  while tokens[p].type ~= "EOF" do
    if tokens[p].type == "NEWLINE" then
      advance()
    else
      program[#program + 1] = statement()
    end
  end
  return program
end

return M
