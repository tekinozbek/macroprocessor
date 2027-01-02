-- Makes compiled programs need fewer steps. See docs/language-spec.md section 7.
--
-- optimize(program) takes what script/compiler.lua made (the plain program) and returns a program that
-- does the same. The plain one stays in program.base, and program.id is a fingerprint of it: a running
-- program keeps its old code when only the optimizer changed (control.lua, carry_on). So the compiler
-- has to go on making the same plain code, and the VM has to go on running every old instruction. The
-- optimizer can change freely.
--
-- What has to stay the same:
--   * errors happen when the program runs, on the same line: only instructions of one line are joined,
--     and something that fails isn't worked out in advance;
--   * a line that has instructions keeps at least one, so breakpoints and Step stop there;
--   * every player's game makes the same code: only ints and bools are worked out in advance, since
--     the last digits of a float can differ between computers.

local V = require("script.values")

local M = {}

M.MAX_TEST = 12 -- longest loop test, in instructions, that is repeated at the end of the loop

-- Instructions with a jump target in their first field.
local JUMPS = { JMP = true, JZ = true, JNZ = true, JZ_KEEP = true, JNZ_KEEP = true, FORITER = true, KEYS_NEXT = true,
  WU_TEST = true, JSET = true, JCMP = true, JCMPC = true }
-- Jumps that take their condition off the stack.
local TESTS = { JZ = true, JNZ = true, JCMP = true, JCMPC = true }
-- Comparisons that can be worked out in advance and that the engine's waits have, and the same with the sides swapped.
local WAIT_KINDS = { ["<"] = "lt", [">"] = "gt", ["<="] = "lte", [">="] = "gte", ["=="] = "eq", ["!="] = "neq" }
local SWAPPED = { ["<"] = ">", [">"] = "<", ["<="] = ">=", [">="] = "<=", ["=="] = "==", ["!="] = "!=" }

---------------------------------------------------------------------------
-- Fingerprint of the plain program
---------------------------------------------------------------------------

local function encode(v)
  local t = type(v)
  if t == "string" then return #v .. ":" .. v end
  if t == "number" then
    if v ~= v then return "nan" end
    if v == math.huge then return "inf" elseif v == -math.huge then return "-inf" end
    if v == math.floor(v) and v > -2 ^ 31 - 1 and v < 2 ^ 31 then return string.format("%d", v) end
    return string.format("%.17g", v)
  end
  if t ~= "table" then return tostring(v) end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b)
    if type(a) ~= type(b) then return type(a) == "number" end
    return a < b
  end)
  local out = {}
  for i, k in ipairs(keys) do out[i] = encode(k) .. "=" .. encode(v[k]) end
  return "{" .. table.concat(out, ",") .. "}"
end

-- Everything a running program depends on. Not the names and lines: those can change under it.
function M.fingerprint(prog)
  local known = {} -- text -> its two hashes (most instructions are in a program many times)
  local h1, h2, n = 7, 11, 0
  local function add(text)
    local k = known[text]
    if not k then
      local a, b = 1, 2
      for i = 1, #text do
        local c = text:byte(i)
        a = (a * 263 + c) % 2147483647
        b = (b * 65599 + c) % 2147483629
      end
      k = { a, b }
      known[text] = k
    end
    h1 = (h1 * 1048573 + k[1]) % 2147483647
    h2 = (h2 * 2097143 + k[2]) % 2147483629
    n = n + 1
  end
  for _, ins in ipairs(prog.code) do add(encode(ins)) end
  for _, c in ipairs(prog.consts) do add(encode(c)) end
  for _, f in ipairs(prog.functions) do
    add(encode({ f.nparams, f.entry, f.entry_v or f.entry, f.defaults or {} }))
  end
  return string.format("%d:%.0f:%.0f:%.0f", prog.version, n, h1, h2)
end

---------------------------------------------------------------------------
-- The instructions as a list of nodes { op, a, b, c, d, line =, org =, tgt =, refs = }
---------------------------------------------------------------------------
-- org: the instruction of the plain program it comes from. tgt: the node a jump goes to (instead of a).
-- refs: how many jumps and functions go to this node. A node with refs can't be joined to the one before.

local function aim(n, tgt)
  if n.tgt then n.tgt.refs = n.tgt.refs - 1 end
  n.tgt = tgt
  if tgt then tgt.refs = tgt.refs + 1 end
end

local function kill(n)
  aim(n, nil)
  n.dead = true
end

local function set(n, op, a, b, c, d)
  n[1], n[2], n[3], n[4], n[5] = op, a, b, c, d
end

local function compact(list)
  local out = {}
  for _, n in ipairs(list) do
    if not n.dead then
      out[#out + 1] = n
      n.i = #out
    end
  end
  return out
end

local function to_nodes(prog)
  local list = {}
  for i, ins in ipairs(prog.code) do
    list[i] = { ins[1], ins[2], ins[3], ins[4], line = prog.lines[i], org = i, i = i, refs = 0 }
  end
  for i, n in ipairs(list) do
    if JUMPS[n[1]] then
      aim(n, list[n[2]])
      n[2] = nil
    elseif n[1] == "WU_BEGIN" then
      -- a timeout can go on after the WU_TEST (script/vm.lua, expire_untils)
      list[i + 4].refs = list[i + 4].refs + 1
    end
  end
  return list
end

local function is_plain(v) -- a constant that an instruction can hold
  return type(v) ~= "table" or v.t == "float"
end

local function is_int(v) return type(v) == "number" or type(v) == "boolean" end

---------------------------------------------------------------------------
-- Passes. Each returns the new list, and whether it changed anything.
---------------------------------------------------------------------------

-- Joins n to the node before it (p), and maybe the one before that (pp). Returns how many nodes at the
-- end of the list are gone (n counts as one), or nil. What is left is changed in place.
local function join(pp, p, n, after)
  local op, pop = n[1], p[1]
  if pop == "PUSH" and is_plain(p[2]) then
    local k = p[2]
    if op == "BIN" or op == "BIN_I" or op == "CMP" then
      if pp and pp[1] == "PUSH" and p.refs == 0 and pp.line == p.line and is_int(k) and is_int(pp[2])
          and (op ~= "CMP" or WAIT_KINDS[n[2]]) then
        local r
        if op == "CMP" then r = V.compare(n[2], pp[2], k) else r = V.binop(n[2], pp[2], k) end
        if is_int(r) then -- (an error or a float is left for when it runs)
          set(pp, "PUSH", r)
          return 2
        end
      end
      set(p, op == "BIN" and "BINC" or op == "BIN_I" and "BINC_I" or "CMPC", n[2], k)
      p.org = n.org -- (the part that can fail: control.lua, carry_on, gets the line of an error from it)
      return 1
    elseif op == "UN" and is_int(k) then
      local r = V.unop(n[2], k)
      if is_int(r) then
        set(p, "PUSH", r)
        return 1
      end
    elseif op == "JZ" or op == "JNZ" then
      aim(p, V.truthy(k) == (op == "JNZ") and n.tgt or after)
      set(p, "JMP")
      return 1
    end
  elseif op == "JZ" or op == "JNZ" then
    if pop == "UN" and p[2] == "not" then
      set(p, op == "JZ" and "JNZ" or "JZ")
    elseif pop == "CMP" then
      set(p, "JCMP", nil, p[2], op == "JNZ")
    elseif pop == "CMPC" then
      set(p, "JCMPC", nil, p[2], op == "JNZ", p[3])
    else
      return nil
    end
    aim(p, n.tgt)
    return 1
  elseif (op == "STORE_L" or op == "STORE_G") and (pop == "BINC" or pop == "BINC_I") then
    if pp and pp[1] == (op == "STORE_L" and "LOAD_L" or "LOAD_G") and pp[2] == n[2] and p.refs == 0 and pp.line == p.line then
      set(pp, op == "STORE_L" and "INC_L" or "INC_G", n[2], p[2], p[3], pop == "BINC_I")
      pp.org = p.org
      return 2
    end
  elseif op == "WRITE" and pop == "READ" then
    set(p, "COPY", p[2], p[3], n[2], n[3])
    return 1
  end
  return nil
end

local function join_all(list)
  local out, changed = {}, false
  for i, n in ipairs(list) do
    local size = #out
    local p = out[size]
    out[size + 1] = n
    while p and n.refs == 0 and p.line == n.line do
      local gone = join(out[size - 1], p, n, list[i + 1])
      if not gone then break end
      changed = true
      for j = size + 1, size + 2 - gone, -1 do
        kill(out[j])
        out[j] = nil
      end
      -- what is left may join the one before it
      size = size - gone
      n, p = out[size + 1], out[size]
    end
  end
  return compact(out), changed
end

local function invert(n)
  if n[1] == "JZ" then n[1] = "JNZ"
  elseif n[1] == "JNZ" then n[1] = "JZ"
  else n[4] = not n[4] end
end

-- Jumps that only lead to other jumps, and the values that `and` and `or` keep for a test.
local function shorten(list)
  local changed = false
  for i, n in ipairs(list) do
    local op, t = n[1], n.tgt
    if n.dead or not t then -- nothing
    elseif op == "JZ_KEEP" or op == "JNZ_KEEP" then
      local pop = list[i + 1]
      if t.line == n.line and pop[1] == "POP" and pop.refs == 0 and not pop.dead then
        local truth = op == "JNZ_KEEP" -- of the value, when the jump is taken
        local top = t[1]
        local dest
        if top == "JZ" or top == "JNZ" then
          dest = truth == (top == "JNZ") and t.tgt or list[t.i + 1]
        elseif top == "JZ_KEEP" or top == "JNZ_KEEP" then
          if truth == (top == "JNZ_KEEP") then
            aim(n, t.tgt)
            changed = true
          elseif list[t.i + 1][1] == "POP" and not list[t.i + 1].dead then
            dest = list[t.i + 2]
          end
        end
        if dest then
          set(n, truth and "JNZ" or "JZ")
          aim(n, dest)
          kill(pop)
          changed = true
        end
      end
    else
      if op ~= "WU_TEST" then
        for _ = 1, 10 do
          t = n.tgt
          -- (the line of the jump that is left out must still be seen: on the way in, or right after)
          if t[1] ~= "JMP" or t.tgt == t or t == n or not (t.line == n.line or t.tgt.line == t.line) then break end
          aim(n, t.tgt)
          changed = true
        end
      end
      local jmp = list[i + 1]
      if TESTS[op] and jmp[1] == "JMP" and not jmp.dead and jmp.refs == 0 and jmp.line == n.line and n.tgt == list[i + 2] then
        invert(n)
        aim(n, jmp.tgt)
        kill(jmp)
        changed = true
      end
    end
  end
  return compact(list), changed
end

local function simplify(list)
  for _ = 1, 20 do
    local a, b
    list, a = join_all(list)
    list, b = shorten(list)
    if not (a or b) then break end
  end
  return list
end

-- The input signal that a function with the nodes from n on tests against an int, as
-- `lambda: input.A > 5` does: chan, const, kind, value. Or nil.
local function signal_test(list, n)
  local i, line = n.i, n.line
  local a, b, c, d = list[i], list[i + 1], list[i + 2], list[i + 3]
  local function at(x, op) return x and x[1] == op and x.line == line end
  if at(a, "READ") then
    if at(b, "RET") then return a[2], a[3], "neq", 0 end
    if at(b, "UN") and b[2] == "not" and at(c, "RET") then return a[2], a[3], "eq", 0 end
    if at(b, "CMPC") and type(b[3]) == "number" and WAIT_KINDS[b[2]] and at(c, "RET") then
      return a[2], a[3], WAIT_KINDS[b[2]], b[3]
    end
  elseif at(a, "PUSH") and type(a[2]) == "number" and at(b, "READ") and at(c, "CMP") and SWAPPED[c[2]] and at(d, "RET") then
    return b[2], b[3], WAIT_KINDS[SWAPPED[c[2]]], a[2]
  end
  return nil
end

local TIMEOUTS = { PUSH = true, PUSH_NONE = true, LOAD_L = true, LOAD_G = true }

-- wait_until(lambda: input.A > 5) as a statement: let the engine check the signal, like wait_gt("A", 5).
-- Not when its value is used: wait_gt gives another one.
local function engine_waits(list, prog, entries)
  local changed = false
  for i, n in ipairs(list) do
    if n[1] == "MKFUNC" and n[3] == 0 and list[i + 2] and list[i + 2][1] == "WU_BEGIN" and TIMEOUTS[list[i + 1][1]]
        and list[i + 6][1] == "POP" and prog.functions[n[2]].nparams == 0 then
      local one = true
      for j = 1, 6 do
        if list[i + j].line ~= n.line or (j < 3 and list[i + j].refs > 0) then one = false end
      end
      local entry = entries[n[2]]
      local chan, const, kind, value
      if one and entry.line == n.line then chan, const, kind, value = signal_test(list, entry) end
      if chan then
        local c, timeout = prog.consts[const], list[i + 1]
        set(n, "PUSH", { t = "sigref", side = "input", chan = chan, key = c.key, sig = c.signal })
        set(list[i + 2], timeout[1], timeout[2])
        set(timeout, "PUSH", value)
        set(list[i + 3], "WAIT_EV", kind, chan, nil, "until")
        kill(list[i + 4])
        kill(list[i + 5])
        list[i + 6].refs = list[i + 6].refs - 1 -- (the WU_BEGIN's)
        changed = true
      end
    end
  end
  return compact(list), changed
end

-- while: test again at the end of the loop, and not with a jump back to the test at the start.
local function turn_loops(list)
  local out = {}
  for i, n in ipairs(list) do
    local s = n.tgt
    local last
    if n[1] == "JMP" and s.i < i and s.line == n.line then
      for j = s.i, math.min(s.i + M.MAX_TEST - 1, i - 1) do
        local x = list[j]
        local op = x[1]
        if x.line ~= n.line or op == "JMP" or op == "RET" or op == "HALT" or op:find("^WU_") then break end
        if TESTS[op] then last = j break end
      end
    end
    if last then
      for j = s.i, last do
        local x = list[j]
        local c = { x[1], x[2], x[3], x[4], x[5], line = x.line, org = x.org, refs = 0 }
        aim(c, x.tgt)
        out[#out + 1] = c
        -- jumps to the old jump (continue) come to the first of these
        if j == s.i then n.now = c end
      end
      local c, x = out[#out], list[last]
      invert(c)
      aim(c, list[last + 1])
      if x.tgt ~= list[i + 1] then
        local leave = { "JMP", line = n.line, org = n.org, refs = 0 }
        aim(leave, x.tgt)
        out[#out + 1] = leave
      end
    else
      out[#out + 1] = n
    end
  end
  for _, n in ipairs(out) do
    if n.tgt and n.tgt.now then aim(n, n.tgt.now) end
  end
  return compact(out)
end

---------------------------------------------------------------------------

-- prog with its plain code, for when the optimizer fails.
function M.plain(prog)
  local r = {}
  for k, v in pairs(prog) do r[k] = v end
  r.origin = {}
  for i = 1, #prog.code do r.origin[i] = i end
  r.base, r.id = prog, M.fingerprint(prog)
  return r
end

function M.optimize(prog)
  local list = to_nodes(prog)
  local main_end = list[prog.main_end]
  main_end.refs = main_end.refs + 1
  local entries, entries_v = {}, {}
  for i, f in ipairs(prog.functions) do
    entries[i], entries_v[i] = list[f.entry], list[f.entry_v or f.entry]
    entries[i].refs = entries[i].refs + 1
    entries_v[i].refs = entries_v[i].refs + 1
  end

  list = simplify(list)
  local changed
  list, changed = engine_waits(list, prog, entries)
  if changed then list = simplify(list) end
  list = turn_loops(list)

  local code, lines, origin, whole_waits = {}, {}, {}, nil
  for i, n in ipairs(list) do
    code[i] = { n[1], n.tgt and n.tgt.i or n[2], n[3], n[4], n[5] }
    lines[i], origin[i] = n.line, n.org
    if prog.whole_waits and prog.whole_waits[n.org] then
      whole_waits = whole_waits or {}
      whole_waits[i] = true
    end
  end
  local functions = {}
  for i, f in ipairs(prog.functions) do
    local g = {}
    for k, v in pairs(f) do g[k] = v end
    g.entry, g.entry_v = entries[i].i, entries_v[i].i
    functions[i] = g
  end
  local r = {}
  for k, v in pairs(prog) do r[k] = v end
  r.code, r.lines, r.origin, r.functions, r.whole_waits, r.main_end = code, lines, origin, functions, whole_waits, main_end.i
  r.base, r.id = prog, M.fingerprint(prog)
  return r
end

return M
