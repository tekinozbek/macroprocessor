-- AST -> flat stack-machine code. See docs/language-spec.md section 7.
--
-- compile(source, resolve_signal[, opts]) returns a program table:
--   { version, code = {{op, a, b, c}, ...}, lines = {...}, consts = {...},
--     var_names = {...}, functions = {{name, entry, nparams, nlocals, local_names}...} }
-- or nil, "line:col: message".
--
-- resolve_signal(str) -> key, SignalID   or   nil, error message
-- consts[i] = { key = "item:iron-plate@normal", signal = SignalID }
-- opts.repl: the console's line, which may call the internal _repl(). It isn't optimized.
-- opts.optimize = false: only the plain code, as script/optimizer.lua gets it.
-- opts.quality_level(name) -> level | nil: checks literal names in w.quality(...) (optional).

local lexer = require("script.lexer")
local parser = require("script.parser")
local builtins = require("script.builtins")
local optimizer = require("script.optimizer")
local err = lexer.err

local M = {}

M.VERSION = 4

M.MAX_ARGS = 32
-- Longest program: compiling, blueprints and the editor all scale with its size.
M.MAX_SOURCE = 65536
M.MAX_LINES = 5000
M.MAX_CODE = 500000 -- instructions a program can compile to

-- compile-time handled builtins
local SPECIAL = { wait = true, halt = true, help = true, clear = true }
-- Event waits: the engine checks them each tick without spending steps.
local WAIT_EVENTS = {
  wait_change = "change", wait_signal = "signal", wait_lt = "lt", wait_gt = "gt", wait_eq = "eq",
  wait_neq = "neq", wait_lte = "lte", wait_gte = "gte", wait_any = "any", wait_power = "power",
  wait_empty = "empty", wait_nonempty = "nonempty",
}
for name in pairs(WAIT_EVENTS) do SPECIAL[name] = true end
SPECIAL.wait_until = true
-- Event handlers: on_gt(sig, x, f) etc. take a wait's arguments plus the handler (spec 6.2).
local ON_EVENTS = {}
for name, kind in pairs(WAIT_EVENTS) do
  local on = "on_" .. name:sub(6)
  ON_EVENTS[on] = kind
  SPECIAL[on] = true
end
ON_EVENTS.on_timer = "timer" -- on_timer(ticks, f): no wait does this, wait(n) is close
SPECIAL.on_timer = true
-- Names added after 1.1.0: a program may still use them for its own variables, functions and
-- parameters, which then hide the builtin (so older programs keep compiling).
local SOFT = { unhook = true, quality_of = true, wait_lte = true, wait_gte = true, display = true }
for name in pairs(ON_EVENTS) do SOFT[name] = true end
-- Names added after 1.3.2: an import may use them too, so a program called on_lte can still be imported.
local IMPORTABLE = { wait_lte = true, wait_gte = true, on_lte = true, on_gte = true, display = true, on_timer = true }

local RESERVED = { input = true, output = true, math = true }
-- Calls the compiler handles itself that are neither SPECIAL nor builtins.FUNCS (a
-- program may still use these names for its own variables and functions).
local CALL_FORMS = { ref = true, breakpoint = true }

-- Builtins whose names start with "_" (_join, _repl, _help) are internal: the
-- compiler emits them, and programs can't call them or see them as builtins.
local function is_builtin(name)
  if SOFT[name] or name:find("^_") then return false end
  return SPECIAL[name] or builtins.FUNCS[name] ~= nil
end

local function err_at(n, msg) err(n.line, n.col, msg) end

-- Every name read anywhere inside node (nested lambdas included).
local function free_names(node, set)
  if type(node) ~= "table" then return end
  if node.k == "name" then set[node.name] = true end
  for key, v in pairs(node) do
    if type(v) == "table" and key ~= "paren" then free_names(v, set) end
  end
end

---------------------------------------------------------------------------
-- Name collection
---------------------------------------------------------------------------

local function add_target_names(t, set)
  if t.k == "name" then
    set[t.name] = true
  elseif t.k == "tuple" or t.k == "list" then
    for _, item in ipairs(t.items) do add_target_names(item, set) end
  end
end

-- Walk any AST table, collecting assigned names; doesn't descend into defs.
local function collect(node, set, globals_decl)
  if type(node) ~= "table" then return end
  local k = node.k
  if k == "def" or k == "lambda" then return end
  if k == "assign" then
    for _, t in ipairs(node.targets) do add_target_names(t, set) end
  elseif k == "aug" or k == "for" then
    add_target_names(node.target, set)
  elseif k == "comp" then
    for _, g in ipairs(node.gens) do add_target_names(g.target, set) end
  elseif k == "global" and globals_decl then
    for _, n in ipairs(node.names) do globals_decl[n] = true end
  end
  for key, v in pairs(node) do
    if type(v) == "table" and key ~= "paren" then collect(v, set, globals_decl) end
  end
end

-- A name with a dot is a module's variable (link() writes m.x as the name "m.x"), so assigning
-- it inside a function never makes a local.
local function is_module_name(name) return name:find(".", 1, true) ~= nil end

-- Parameter defaults run with only the top-level names in sight, so the loop variables of a
-- comprehension in one can't be locals. They get a name no program can write instead, one per
-- comprehension: they never overwrite a variable of the program.
local function hide_default_names(ast)
  local fname, count
  local rename
  local function children(node, map, in_lambda)
    -- in a fixed order: the names below must be the same on every computer
    local keys = {}
    for key, v in pairs(node) do if type(v) == "table" then keys[#keys + 1] = key end end
    table.sort(keys, function(a, b)
      if type(a) ~= type(b) then return type(a) == "number" end
      return a < b
    end)
    for _, key in ipairs(keys) do rename(node[key], map, in_lambda) end
  end
  rename = function(node, map, in_lambda)
    if node.k == "name" then
      node.name = map[node.name] or node.name
    elseif node.k == "lambda" then
      -- its parameters and its own comprehensions' variables are its locals
      local own, inner = {}, {}
      for _, prm in ipairs(node.params) do own[prm.name] = true end
      collect(node.body, own)
      for name, hidden in pairs(map) do if not own[name] then inner[name] = hidden end end
      rename(node.body, inner, true)
    elseif node.k == "comp" and not in_lambda then
      count = count + 1
      local targets, inner = {}, {}
      for _, g in ipairs(node.gens) do add_target_names(g.target, targets) end
      for name, hidden in pairs(map) do inner[name] = hidden end
      for name in pairs(targets) do inner[name] = name .. " (" .. fname .. " default " .. count .. ")" end
      for i, g in ipairs(node.gens) do
        rename(g.iter, i == 1 and map or inner) -- the first iterable is outside the comprehension
        rename(g.target, inner)
        children(g.conds, inner)
      end
      for _, key in ipairs({ "elt", "key", "val" }) do
        if node[key] then rename(node[key], inner) end
      end
    else
      children(node, map, in_lambda)
    end
  end
  for _, s in ipairs(ast) do
    if s.k == "def" then
      fname, count = s.name, 0
      for _, prm in ipairs(s.params) do if prm.default then rename(prm.default, {}) end end
    end
  end
  return ast
end

---------------------------------------------------------------------------
-- Compiler
---------------------------------------------------------------------------

local function compile_ast(ast, resolve_signal, opts)
  opts = opts or {}
  local code, lines, consts = {}, {}, {}
  -- { [pc] = true }: waits and handlers given both wires as `input`, whose signal can turn out to be
  -- a reference to one wire (an error). Kept beside the bytecode, so that is the same as before.
  local whole_waits
  local const_index = {}
  local gslots, gnames = {}, {}

  -- functions
  local funcs, func_index = {}, {}
  local lambdas = {} -- compiled after the defs; function index = #funcs + i
  local in_lambda -- the entry of lambdas being compiled
  for _, s in ipairs(ast) do
    if s.k == "def" then
      if func_index[s.name] then err_at(s, "function '" .. s.name .. "' is defined twice") end
      if RESERVED[s.name] or is_builtin(s.name) then err_at(s, "'" .. s.name .. "' is a built-in name") end
      funcs[#funcs + 1] = { name = s.name, node = s }
      func_index[s.name] = #funcs
    end
  end

  -- global names: assigned at top level, or declared global in a function
  local assigned_global = {}
  collect(ast, assigned_global)
  for _, f in ipairs(funcs) do
    local decl, assigned = {}, {}
    collect(f.node.body, assigned, decl)
    for name in pairs(decl) do
      if assigned[name] then assigned_global[name] = true end
    end
    f.global_decl = decl
    for _, prm in ipairs(f.node.params) do collect(prm.default, assigned_global) end -- (see hide_default_names)
  end
  for name in pairs(assigned_global) do
    if func_index[name] then
      err_at(funcs[func_index[name]].node, "'" .. name .. "' is both a function and a variable")
    end
  end

  local cur_line = 1
  local function emit(op, a, b, c)
    if #code >= M.MAX_CODE then
      -- (each call compiles the defaults it needs, so defaults that call each other can multiply)
      err_at({ line = cur_line, col = 1 }, "program too large (over 500,000 instructions)")
    end
    code[#code + 1] = { op, a, b, c }
    lines[#code] = cur_line
    return #code
  end
  local function here() return #code + 1 end
  local function patch(at, target) code[at][2] = target end

  local function gslot(name)
    local s = gslots[name]
    if not s then
      s = #gnames + 1
      gslots[name] = s
      gnames[s] = name
    end
    return s
  end

  local function const_of(signal_str, n)
    local key, sig = resolve_signal(signal_str)
    if not key then err_at(n, sig or ("unknown signal '" .. signal_str .. "'")) end
    local i = const_index[key]
    if not i then
      i = #consts + 1
      consts[i] = { key = key, signal = sig }
      const_index[key] = i
    end
    return i
  end

  -- current scope: nil at top level, else { locals = {name -> slot}, names = {}, globals = {} }
  local scope = nil
  local uses_refs = false -- the program calls ref()

  -- n.in_module: a name in an imported module that is a local variable there or a builtin (see link). It
  -- is never the program's own function or variable of that name.
  local function check_name_usable(name, n)
    if RESERVED[name] then err_at(n, "'" .. name .. "' is a reserved name") end
    if func_index[name] and not n.in_module then
      err_at(n, "'" .. name .. "' is a function; call it with " .. name .. "(...)")
    end
    if is_builtin(name) then err_at(n, "'" .. name .. "' is a built-in function; call it with " .. name .. "(...)") end
  end

  local function load_name(n)
    local name = n.name
    if scope and scope.locals[name] and not scope.globals[name] then
      emit("LOAD_L", scope.locals[name])
      return
    end
    if assigned_global[name] and not n.in_module then
      emit("LOAD_G", gslot(name))
      return
    end
    -- functions as values
    if func_index[name] and not n.in_module then
      emit("MKFUNC", func_index[name], 0)
      return
    end
    if builtins.FUNCS[name] and not name:find("^_") then
      emit("PUSH_FN", name)
      return
    end
    if name == "ANY_SIGNAL" or name == "EVERY_SIGNAL" then
      -- some / all signals on the wire, for the event waits (see vm.ANY_NAMES, vm.EVERY_NAMES)
      emit("PUSH", name == "ANY_SIGNAL" and "signal-anything" or "signal-everything")
      return
    end
    if SPECIAL[name] or name == "ref" then err_at(n, "'" .. name .. "' can't be used as a value; call it with " .. name .. "(...)") end
    check_name_usable(name, n)
    err_at(n, "name '" .. name .. "' is never assigned")
  end

  local function store_name(n)
    local name = n.name
    check_name_usable(name, n)
    if scope and scope.locals[name] and not scope.globals[name] then
      emit("STORE_L", scope.locals[name])
    else
      emit("STORE_G", gslot(name))
    end
  end

  local expr, scalar_ctx
  local store_target

  local function kwargs_table(kwargs)
    local names = {}
    for i, kw in ipairs(kwargs) do names[i] = kw.name end
    return names
  end

  -- call of a function value: callee, then args, then CALLV
  local function callv(n)
    if #n.kwargs > 0 then
      err_at(n.kwargs[1], "keyword arguments can't be used when calling a function value")
    end
    expr(n.func)
    for _, a in ipairs(n.args) do expr(a) end
    cur_line = n.line
    emit("CALLV", #n.args)
  end

  -- lambda: pushes the enclosing locals it uses (copied now), then MKFUNC
  local function lambda_expr(n)
    local caps = {}
    if scope then
      local refs, params = {}, {}
      free_names(n.body, refs)
      for _, prm in ipairs(n.params) do params[prm.name] = true end
      for name in pairs(refs) do
        if not params[name] and scope.locals[name] and not scope.globals[name] then caps[#caps + 1] = name end
      end
      table.sort(caps)
      for _, name in ipairs(caps) do emit("LOAD_LN", scope.locals[name]) end
    end
    -- a default like def f(x=lambda: f()) comes back to the same lambda inside itself: use that one
    local around = in_lambda
    while around and around.node ~= n do around = around.outer end
    if around then
      cur_line = n.line
      emit("MKFUNC", around.index, 0)
      return
    end
    lambdas[#lambdas + 1] = { node = n, caps = caps, index = #funcs + #lambdas + 1, outer = in_lambda }
    cur_line = n.line
    emit("MKFUNC", #funcs + #lambdas, #caps)
  end

  -- key=f for sorted / min / max and xs.sort: the items are on the stack as a list
  local function sort_by_key(n, name, key_kw, rest)
    expr(key_kw.value)
    cur_line = n.line
    emit("KEYS_BEGIN")
    local loop = here()
    local j = emit("KEYS_NEXT")
    emit("CALLV", 1)
    emit("KEYS_STORE")
    emit("JMP", loop)
    patch(j, here())
    for _, kw in ipairs(rest) do expr(kw.value) end
    cur_line = n.line
    emit("KEYS_END", name, #rest > 0 and kwargs_table(rest) or nil)
  end

  local in_default = {} -- parameters whose default is being compiled into a call
  local function call(n)
    local f = n.func
    local args, kwargs = n.args, n.kwargs
    if #args + #kwargs > M.MAX_ARGS then err_at(n, "too many arguments (a call can have up to " .. M.MAX_ARGS .. ")") end

    if f.k == "name" then
      local name = f.name
      -- user function
      local fi = not f.in_module and func_index[name]
      if fi then
        local fn = funcs[fi].node
        local params = fn.params
        if #args > #params then
          err_at(n, name .. "() takes " .. #params .. " argument(s), got " .. #args)
        end
        local given = {}
        for i, a in ipairs(args) do given[i] = a end
        for _, kw in ipairs(kwargs) do
          local found
          for i, prm in ipairs(params) do
            if prm.name == kw.name then found = i end
          end
          if not found then err_at(kw, name .. "() got an unexpected keyword argument '" .. kw.name .. "'") end
          if given[found] then err_at(kw, name .. "() got multiple values for argument '" .. kw.name .. "'") end
          given[found] = kw.value
        end
        for i, prm in ipairs(params) do
          if given[i] then
            expr(given[i])
          elseif prm.default then
            if in_default[prm] then
              err_at(prm.default, "the default of '" .. prm.name .. "' in " .. name .. "() calls " .. name
                .. "() again without '" .. prm.name .. "', which never ends")
            end
            -- defaults see top-level names, not the caller's locals (like Python)
            local saved = scope
            scope, in_default[prm] = nil, true
            expr(prm.default)
            scope, in_default[prm] = saved, nil
          else
            err_at(n, name .. "() missing argument '" .. prm.name .. "'")
          end
        end
        cur_line = n.line
        emit("CALLF", fi, #params)
        return
      end
      if (scope and scope.locals[name] and not scope.globals[name]) or (assigned_global[name] and not f.in_module) then
        callv(n)
        return
      end
      if name == "ref" then
        -- ref(input.red), ref(output.A), ref(input[name]): a reference to a wire or signal (spec 5.3)
        if #args ~= 1 or #kwargs > 0 then
          err_at(n, "ref() takes one wire or signal, e.g. ref(input.red) or ref(input.red.A)")
        end
        local a = args[1]
        uses_refs = true -- references can only come from ref(), so the VM checks for them only then
        if a.k == "port" then
          cur_line = n.line
          emit("PUSH", { t = "wireref", side = a.side, chan = a.chan })
        elseif a.k == "sig" and a.signal then
          local c = consts[const_of(a.signal, a)]
          cur_line = n.line
          emit("PUSH", { t = "sigref", side = a.side, chan = a.chan, key = c.key, sig = c.signal })
        elseif a.k == "sig" then
          expr(a.key)
          cur_line = n.line
          emit("SREF", a.side, a.chan)
        else
          expr(a)
          cur_line = n.line
          emit("REF")
        end
        return
      end
      if name == "wait_until" then
        local timeout
        for _, kw in ipairs(kwargs) do
          if kw.name == "timeout" then
            if timeout then err_at(kw, name .. "() got multiple values for argument 'timeout'") end
            timeout = kw.value
          else err_at(kw, "wait_until() got an unexpected keyword argument '" .. kw.name .. "'") end
        end
        if #args ~= 1 then err_at(n, "wait_until() takes a function, e.g. wait_until(lambda: input.A > 5)") end
        expr(args[1])
        if timeout then expr(timeout) else emit("PUSH_NONE") end
        cur_line = n.line
        emit("WU_BEGIN")
        local loop = here()
        emit("WU_CALL")
        emit("CALLV", 0)
        emit("WU_TEST", loop)
        return
      end
      local key_kw
      if name == "sorted" or name == "min" or name == "max" then
        for _, kw in ipairs(kwargs) do
          if kw.name == "key" then
            if key_kw then err_at(kw, name .. "() got multiple values for argument 'key'") end
            key_kw = kw
          end
        end
      end
      if key_kw then
        -- key=: compute every key by calling the function from bytecode, then sort / pick
        local rest = {}
        for _, kw in ipairs(kwargs) do if kw ~= key_kw then rest[#rest + 1] = kw end end
        if #args == 0 then err_at(n, name .. "() expected at least 1 argument") end
        if name == "sorted" and #args ~= 1 then err_at(n, "sorted() takes 1 positional argument") end
        if #args == 1 then
          expr(args[1])
          cur_line = n.line
          emit("CALL", "list", 1)
        else
          for _, a in ipairs(args) do expr(a) end
          emit("BUILD_LIST", #args)
        end
        sort_by_key(n, name, key_kw, rest)
        return
      end
      if WAIT_EVENTS[name] or ON_EVENTS[name] then
        local kind = WAIT_EVENTS[name] or ON_EVENTS[name]
        local is_on = ON_EVENTS[name] ~= nil
        local chan, timeout
        local dyn -- a wire given as a value, such as a ref(input.red) in a variable
        local function set_chan(c, where)
          if chan and chan ~= c then err_at(where, name .. "(): all signals must be on the same wire") end
          if dyn and c then err_at(where, name .. "(): the wire is given twice") end
          chan = c
        end
        local function wire_of(a)
          if a.k ~= "port" or a.side ~= "input" then
            err_at(a, name .. "(): wire must be input, input.red or input.green")
          end
          return a.chan
        end
        local function set_dyn(a)
          if dyn or (chan and a) then err_at(a, name .. "(): the wire is given twice") end
          dyn = a
        end
        local function wire_arg(a)
          -- input.red as written, or any other expression: a wire reference when it runs
          if a.k == "port" or a.k == "sig" or a.k == "str" or a.k == "int" or a.k == "float" or a.k == "lambda" then
            set_chan(wire_of(a), a)
          else
            set_dyn(a)
          end
        end
        for _, kw in ipairs(kwargs) do
          if kw.name == "wire" then wire_arg(kw.value)
          elseif kw.name == "timeout" and not is_on then
            if timeout then err_at(kw, name .. "() got multiple values for argument 'timeout'") end
            timeout = kw.value
          else err_at(kw, name .. "() got an unexpected keyword argument '" .. kw.name .. "'") end
        end
        local pos = {}
        for _, a in ipairs(args) do pos[#pos + 1] = a end
        -- on_*(): the handler is the last positional argument
        local handler
        if is_on then
          handler = pos[#pos]
          if not handler or handler.k == "port" then
            err_at(n, name .. "() needs a handler function as its last argument, e.g. "
              .. name .. "(..., lambda: print(\"fired\"))")
          end
          pos[#pos] = nil
        end
        local as_value -- a signal is given by an expression, which can be a reference
        local want = ({ change = 0, power = 0, empty = 0, nonempty = 0, signal = 1, lt = 2, gt = 2, lte = 2, gte = 2,
          eq = 2, neq = 2, timer = 1 })[kind]
        local no_wire = kind == "power" or kind == "timer"
        -- a trailing input / input.red / input.green is the wire, and so is one argument
        -- more than the call takes (a wire reference, checked when it runs)
        local last = pos[#pos]
        if last and last.k == "port" then
          set_chan(wire_of(last), last)
          pos[#pos] = nil
        elseif last and want and #pos == want + 1 and not no_wire then
          wire_arg(last)
          pos[#pos] = nil
        end
        local sig_chan -- with a wire value, signals written as input.red.A are references to check
        local function signal_arg(a)
          if a.k == "sig" then
            if a.side ~= "input" then err_at(a, name .. (is_on and "() watches input signals" or "() waits on input signals")) end
            if dyn then
              if sig_chan and sig_chan ~= a.chan then err_at(a, name .. "(): all signals must be on the same wire") end
              sig_chan = a.chan
            else
              set_chan(a.chan, a)
            end
            if a.signal then
              local c = consts[const_of(a.signal, a)] -- checks the name now
              if dyn then
                emit("PUSH", { t = "sigref", side = a.side, chan = a.chan, key = c.key, sig = c.signal })
              else
                emit("PUSH", a.signal)
              end
            else
              expr(a.key)
              if dyn then emit("SREF", a.side, a.chan) end
            end
          else
            if a.k ~= "str" then as_value = true end
            expr(a)
          end
        end
        if kind == "any" then
          if #pos == 0 then err_at(n, name .. "() needs at least one signal name") end
          for _, a in ipairs(pos) do signal_arg(a) end
        else
          if #pos ~= want then
            local hint = ({ [0] = "no signal arguments", "a signal name", "a signal name and a value" })[want]
            if kind == "timer" then hint = "a number of ticks" end
            if is_on then
              err_at(n, name .. "() takes " .. hint .. (no_wire and "" or " (plus optional wire)")
                .. ", then a handler function")
            end
            err_at(n, name .. "() takes " .. hint .. (no_wire and "" or " (plus optional wire, timeout=)"))
          end
          if kind == "timer" then expr(pos[1]) elseif want >= 1 then signal_arg(pos[1]) end
          if want == 2 then expr(pos[2]) end
        end
        if no_wire and (chan or dyn) then err_at(n, name .. "() takes no wire") end
        if dyn then
          uses_refs = true
          expr(dyn)
          chan = "dyn" -- the wire is on the stack, below the timeout or handler
        end
        if is_on then expr(handler) elseif timeout then expr(timeout) else emit("PUSH_NONE") end
        cur_line = n.line
        local at = emit(is_on and "ON_EV" or "WAIT_EV", kind, chan or "both", kind == "any" and #pos or nil)
        if chan == "both" and as_value then
          whole_waits = whole_waits or {}
          whole_waits[at] = true
        end
        return
      elseif name == "wait" then
        if #kwargs > 0 or #args > 1 then err_at(n, "wait() takes at most 1 argument") end
        if args[1] then expr(args[1]) else emit("PUSH", 1) end
        cur_line = n.line
        emit("WAIT")
        return
      elseif name == "halt" then
        if #args > 0 or #kwargs > 0 then err_at(n, "halt() takes no arguments") end
        emit("HALT")
        return
      elseif name == "breakpoint" then
        if #args > 0 or #kwargs > 0 then err_at(n, "breakpoint() takes no arguments") end
        cur_line = n.line
        emit("BREAK")
        emit("PUSH_NONE")
        return
      elseif name == "help" then
        if #args > 1 or #kwargs > 0 then err_at(n, "help() takes at most 1 argument") end
        local topic
        local a = args[1]
        if a then
          if a.k == "name" then topic = a.name
          elseif a.k == "str" then topic = a.value
          elseif a.k == "port" or a.k == "sig" then topic = a.side
          elseif a.k == "attr" then -- math.sqrt, shared.alarms.ring
            local e = a
            while e.k == "attr" do
              topic = topic and e.name .. "." .. topic or e.name
              e = e.obj
            end
            topic = e.k == "name" and e.name .. "." .. topic or nil
          end
          if not topic then err_at(a, "help() takes a name, e.g. help(wait) or help(\"for\")") end
        end
        cur_line = n.line
        -- the text is looked up when it runs, so a help wording change doesn't change the bytecode
        if topic then emit("PUSH", topic) else emit("PUSH_NONE") end
        emit("CALL", "_help", 1)
        return
      elseif name == "clear" then
        if #args ~= 1 or #kwargs > 0 then err_at(n, "clear() takes 1 argument, e.g. clear(output)") end
        local a = args[1]
        if a.k == "port" then
          if a.side ~= "output" then err_at(a, "only output can be cleared") end
          cur_line = n.line
          emit("CLEAR_OUT", a.chan)
          return
        end
        expr(a)
        cur_line = n.line
        emit("CALLM", "clear", 0)
        return
      end
      local spec = builtins.FUNCS[name]
      if name:find("^_") and not (opts.repl and name == "_repl") then spec = nil end
      if not spec then err_at(f, "unknown function '" .. name .. "'") end
      for _, a in ipairs(args) do expr(a) end
      for _, kw in ipairs(kwargs) do expr(kw.value) end
      cur_line = n.line
      emit("CALL", name, #args, #kwargs > 0 and kwargs_table(kwargs) or nil)
      return
    end

    if f.k == "attr" then
      -- random.x(...): the random module, unless the program has its own variable called random
      if f.obj.k == "name" and f.obj.name == "random" and not (scope and scope.locals.random)
          and (f.obj.in_module or not assigned_global.random) then
        local fname = "random." .. f.name
        if not builtins.FUNCS[fname] then err_at(f, "random has no function '" .. f.name .. "'") end
        if #kwargs > 0 then err_at(n, "random functions take no keyword arguments") end
        for _, a in ipairs(args) do expr(a) end
        cur_line = n.line
        emit("CALL", fname, #args)
        return
      end
      if f.obj.k == "name" and f.obj.name == "math" then
        local fname = "math." .. f.name
        if not builtins.FUNCS[fname] then err_at(f, "math has no function '" .. f.name .. "'") end
        for _, a in ipairs(args) do expr(a) end
        if #kwargs > 0 then err_at(n, "math functions take no keyword arguments") end
        cur_line = n.line
        emit("CALL", fname, #args)
        return
      end
      if f.obj.k == "port" and f.name == "set" then
        -- output.set(sig, v): output[sig] = v as an expression (for lambdas), returns None
        local label = f.obj.label
        if f.obj.side ~= "output" then err_at(f, label .. " can't be written; use output.set(sig, v)") end
        local one = #args == 1 and args[1].k
        if (#args ~= 2 and (not one or one == "str" or one == "int" or one == "float")) or #kwargs > 0 then
          err_at(n, label .. ".set() takes a signal name and a value, e.g. " .. label .. ".set(\"E\", 1)")
        end
        if one then
          -- output.set(pair): the pair is only known when it runs, so this is ref(output).set(pair)
          uses_refs = true
          emit("PUSH", { t = "wireref", side = "output", chan = f.obj.chan })
          expr(args[1])
          cur_line = n.line
          emit("CALLM", "set", 1)
          return
        end
        local sig = args[1]
        expr(args[2])
        if sig.k == "str" then
          cur_line = n.line
          emit("WRITE", const_of(sig.value, sig), f.obj.chan)
        else
          expr(sig)
          cur_line = n.line
          emit("WRITE_DYN", f.obj.chan)
        end
        emit("PUSH_NONE")
        return
      end
      if f.name == "quality" and #kwargs == 0 and (#args == 1 or #args == 2) then
        -- w.quality("rare"), w.quality(">=", "rare"): literal names are checked now, like signal names
        local op, q = nil, args[#args]
        if #args == 2 then op = args[1] end
        if op and op.k == "str" and not builtins.QUALITY_OPS[op.value] then
          err_at(op, "quality() compares with ==, !=, <, <=, > or >=, e.g. w.quality(\">=\", \"rare\")")
        end
        if q.k == "str" and opts.quality_level and opts.quality_level(q.value) == nil then
          err_at(q, "unknown quality '" .. q.value .. "'")
        end
      end
      if f.name == "sort" and #args == 0 then
        -- xs.sort(key=f): sorted(xs, key=f), then put in xs
        local key_kw, rest = nil, {}
        for _, kw in ipairs(kwargs) do
          if kw.name == "key" then
            if key_kw then err_at(kw, "sort() got multiple values for argument 'key'") end
            key_kw = kw
          else
            rest[#rest + 1] = kw
          end
        end
        if key_kw then
          expr(f.obj)
          cur_line = n.line
          emit("DUP")
          emit("CALL", "list", 1)
          sort_by_key(n, "sort", key_kw, rest)
          emit("CALLM", "sort(key)", 1)
          return
        end
      end
      expr(f.obj)
      for _, a in ipairs(args) do expr(a) end
      for _, kw in ipairs(kwargs) do expr(kw.value) end
      cur_line = n.line
      emit("CALLM", f.name, #args, #kwargs > 0 and kwargs_table(kwargs) or nil)
      return
    end
    callv(n)
  end

  -- f"..." -> each part as a string, then joined
  local function fstring(parts, n)
    for _, part in ipairs(parts) do
      if part.lit then
        emit("PUSH", part.lit)
      else
        expr(part.e)
        cur_line = n.line
        if part.conv == "r" then emit("CALL", "repr", 1)
        elseif part.conv == "s" then emit("CALL", "str", 1) end
        if part.spec then
          fstring(part.spec, n)
          cur_line = n.line
          emit("CALL", "format", 2)
        elseif part.conv == nil then
          emit("CALL", "str", 1)
        end
      end
    end
    cur_line = n.line
    if #parts ~= 1 or not parts[1].lit then emit("CALL", "_join", #parts) end
  end

  -- comprehension: container on stack, then nested for/if, then add
  local function comprehension(n)
    local kind = n.kind
    cur_line = n.line
    emit(kind == "list" and "BUILD_LIST" or (kind == "set" and "BUILD_SET" or "BUILD_DICT"), 0)
    local exits = {}
    local starts = {}
    for gi, g in ipairs(n.gens) do
      expr(g.iter)
      cur_line = n.line
      emit("GETITER")
      starts[gi] = here()
      exits[gi] = emit("FORITER", 0)
      store_target(g.target)
      for _, c in ipairs(g.conds) do
        expr(c)
        emit("JZ", starts[gi])
      end
    end
    local depth = #n.gens + 1
    if kind == "dict" then
      expr(n.key)
      expr(n.val)
      cur_line = n.line
      emit("MAP_ADD", depth)
    else
      expr(n.elt)
      cur_line = n.line
      emit(kind == "list" and "LIST_APPEND" or "SET_ADD", depth)
    end
    for gi = #n.gens, 1, -1 do
      emit("JMP", starts[gi])
      patch(exits[gi], here())
    end
  end

  expr = function(n)
    cur_line = n.line
    local k = n.k
    if k == "int" or k == "str" or k == "bool" then
      emit("PUSH", n.value)
    elseif k == "float" then
      emit("PUSH", { t = "float", v = n.value })
    elseif k == "none" then
      emit("PUSH_NONE")
    elseif k == "lambda" then
      lambda_expr(n)
    elseif k == "name" then
      if n.name == "math" then err_at(n, "use math.something, e.g. math.sqrt(x) or math.pi") end
      load_name(n)
    elseif k == "port" then
      emit("VREAD", n.side == "output" and ("out_" .. n.chan) or n.chan)
    elseif k == "sig" then
      if n.signal then
        local c = const_of(n.signal, n)
        if n.side == "output" then emit("OUT_READ", c, n.chan) else emit("READ", n.chan, c) end
      else
        expr(n.key)
        cur_line = n.line
        emit(n.side == "output" and "OUT_READ_DYN" or "READ_DYN", n.chan)
      end
    elseif k == "bin" then
      expr(n.l)
      expr(n.r)
      cur_line = n.line
      emit("BIN", n.op)
    elseif k == "un" then
      expr(n.e)
      cur_line = n.line
      emit("UN", n.op)
    elseif k == "cmp" then
      -- a < b < c  ==>  a; b; CMPK <; JZ_KEEP fail; POP; c; CMP <; JMP end; fail: SWAP; POP; end:
      local ops, xs = n.ops, n.operands
      expr(xs[1])
      local fails = {}
      for i = 1, #ops do
        expr(xs[i + 1])
        cur_line = n.line
        if i < #ops then
          emit("CMPK", ops[i])
          fails[#fails + 1] = emit("JZ_KEEP", 0)
          emit("POP")
        else
          emit("CMP", ops[i])
        end
      end
      if #fails > 0 then
        local jend = emit("JMP", 0)
        for _, f in ipairs(fails) do patch(f, here()) end
        emit("SWAP")
        emit("POP")
        patch(jend, here())
      end
    elseif k == "and" or k == "or" then
      expr(n.l)
      cur_line = n.line
      local j = emit(k == "and" and "JZ_KEEP" or "JNZ_KEEP", 0)
      emit("POP")
      expr(n.r)
      patch(j, here())
    elseif k == "ifexp" then
      expr(n.cond)
      cur_line = n.line
      local jz = emit("JZ", 0)
      expr(n.a)
      local jend = emit("JMP", 0)
      patch(jz, here())
      expr(n.b)
      patch(jend, here())
    elseif k == "call" then
      call(n)
    elseif k == "attr" then
      if n.obj.k == "name" and n.obj.name == "math" then
        local v = builtins.MATH_CONSTS[n.name]
        if v == nil then
          if builtins.FUNCS["math." .. n.name] then err_at(n, "math." .. n.name .. " is a function; call it") end
          err_at(n, "math has no attribute '" .. n.name .. "'")
        end
        emit("PUSH", { t = "float", v = v })
      elseif n.obj.k == "name" and n.obj.name == "random" and not (scope and scope.locals.random)
          and (n.obj.in_module or not assigned_global.random) then
        err_at(n, "random." .. n.name .. " is a function; call it, e.g. random.random()")
      else
        -- w.A / w.red on a wire reference (spec 5.3); other values have no attributes
        expr(n.obj)
        cur_line = n.line
        emit("GETATTR", n.name)
      end
    elseif k == "index" then
      expr(n.obj)
      expr(n.index)
      cur_line = n.line
      emit("GETITEM")
    elseif k == "slice" then
      expr(n.obj)
      if n.lo then expr(n.lo) else emit("PUSH_NONE") end
      if n.hi then expr(n.hi) else emit("PUSH_NONE") end
      if n.step then expr(n.step) else emit("PUSH_NONE") end
      cur_line = n.line
      emit("SLICE")
    elseif k == "list" or k == "tuple" or k == "set" then
      for _, item in ipairs(n.items) do expr(item) end
      cur_line = n.line
      emit(k == "list" and "BUILD_LIST" or (k == "tuple" and "BUILD_TUPLE" or "BUILD_SET"), #n.items)
    elseif k == "dict" then
      for i = 1, #n.keys do
        expr(n.keys[i])
        expr(n.vals[i])
      end
      cur_line = n.line
      emit("BUILD_DICT", #n.keys)
    elseif k == "comp" then
      comprehension(n)
    elseif k == "fstr" then
      fstring(n.parts, n)
    else
      err_at(n, "internal: unknown expression " .. tostring(k))
    end
  end

  -- Store the value on top of the stack into target t.
  store_target = function(t)
    cur_line = t.line
    local k = t.k
    if k == "name" then
      store_name(t)
    elseif k == "index" then
      expr(t.obj)
      expr(t.index)
      cur_line = t.line
      emit("SETITEM")
    elseif k == "slice" then
      if t.step then err_at(t, "assigning to a slice with a step is not supported") end
      expr(t.obj)
      if t.lo then expr(t.lo) else emit("PUSH_NONE") end
      if t.hi then expr(t.hi) else emit("PUSH_NONE") end
      cur_line = t.line
      emit("SETSLICE")
    elseif k == "sig" then
      if t.signal then
        emit("WRITE", const_of(t.signal, t), t.chan)
      else
        expr(t.key)
        cur_line = t.line
        emit("WRITE_DYN", t.chan)
      end
    elseif k == "port" then
      emit("VWRITE", t.chan)
    elseif k == "attr" then
      expr(t.obj)
      cur_line = t.line
      emit("SETATTR", t.name)
    elseif k == "tuple" or k == "list" then
      emit("UNPACK", #t.items)
      for _, item in ipairs(t.items) do store_target(item) end
    else
      err_at(t, "cannot assign to this expression")
    end
  end

  local loops = {} -- stack of { kind, start, breaks = {} }
  local block

  local function statement(s)
    cur_line = s.line
    local k = s.k
    if k == "assign" then
      expr(s.value)
      for i, t in ipairs(s.targets) do
        if i < #s.targets then emit("DUP") end
        store_target(t)
      end
    elseif k == "aug" then
      local t = s.target
      if t.k == "name" then
        load_name(t)
        expr(s.value)
        cur_line = s.line
        emit("BIN_I", s.op)
        store_name(t)
      elseif t.k == "index" then
        expr(t.obj)
        expr(t.index)
        emit("DUP2")
        emit("GETITEM")
        expr(s.value)
        cur_line = s.line
        emit("BIN_I", s.op)
        emit("ROT3")
        emit("SETITEM")
      elseif t.k == "sig" then
        if t.signal then
          local c = const_of(t.signal, t)
          emit("OUT_READ", c, t.chan)
          expr(s.value)
          cur_line = s.line
          emit("BIN", s.op)
          emit("WRITE", c, t.chan)
        else
          expr(t.key)
          emit("DUP")
          emit("OUT_READ_DYN", t.chan)
          expr(s.value)
          cur_line = s.line
          emit("BIN", s.op)
          emit("SWAP")
          emit("WRITE_DYN", t.chan)
        end
      elseif t.k == "port" then
        emit("VREAD", "out_" .. t.chan)
        expr(s.value)
        cur_line = s.line
        emit("BIN", s.op)
        emit("VWRITE", t.chan)
      elseif t.k == "attr" then
        -- w.A += 1 through a wire reference
        expr(t.obj)
        emit("DUP")
        cur_line = t.line
        emit("GETATTR", t.name)
        expr(s.value)
        cur_line = s.line
        emit("BIN", s.op)
        emit("SWAP")
        emit("SETATTR", t.name)
      else
        err_at(s, "augmented assignment needs a single target")
      end
    elseif k == "expr" then
      expr(s.e)
      emit("POP")
    elseif k == "pass" then
      -- nothing
    elseif k == "assert" then
      expr(s.cond)
      cur_line = s.line
      local failed = emit("JZ", 0)
      local fine = emit("JMP", 0)
      patch(failed, here())
      if s.msg then expr(s.msg) else emit("PUSH", s.text) end
      cur_line = s.line
      emit("ASSERT")
      emit("POP") -- (on the same line, so the program stops on this one and not on the next)
      patch(fine, here())
    elseif k == "global" then
      if not scope then err_at(s, "'global' is only used inside a function") end
    elseif k == "del" then
      for _, t in ipairs(s.targets) do
        cur_line = t.line
        if t.k == "name" then
          if scope and scope.locals[t.name] and not scope.globals[t.name] then
            emit("DEL_L", scope.locals[t.name])
          elseif assigned_global[t.name] and not t.in_module then
            emit("DEL_G", gslot(t.name))
          else
            err_at(t, "name '" .. t.name .. "' is never assigned")
          end
        else
          expr(t.obj)
          expr(t.index)
          cur_line = t.line
          emit("DELITEM")
        end
      end
    elseif k == "break" or k == "continue" then
      local loop = loops[#loops]
      if not loop then err_at(s, "'" .. k .. "' outside of a loop") end
      if k == "break" then
        if loop.kind == "for" then emit("POP") end
        loop.breaks[#loop.breaks + 1] = emit("JMP", 0)
      else
        emit("JMP", loop.start)
      end
    elseif k == "return" then
      if not scope then err_at(s, "'return' outside of a function") end
      if s.value then expr(s.value) else emit("PUSH_NONE") end
      cur_line = s.line
      emit("RET")
    elseif k == "if" then
      local ends = {}
      for i, b in ipairs(s.branches) do
        expr(b.cond)
        cur_line = b.cond.line
        local jz = emit("JZ", 0)
        block(b.body)
        if i < #s.branches or s.orelse then
          ends[#ends + 1] = emit("JMP", 0)
        end
        patch(jz, here())
      end
      if s.orelse then block(s.orelse) end
      for _, e in ipairs(ends) do patch(e, here()) end
    elseif k == "while" then
      local start = here()
      local loop = { kind = "while", start = start, breaks = {} }
      expr(s.cond)
      cur_line = s.line
      local jz = emit("JZ", 0)
      loops[#loops + 1] = loop
      block(s.body)
      loops[#loops] = nil
      cur_line = s.line
      emit("JMP", start)
      patch(jz, here())
      for _, b in ipairs(loop.breaks) do patch(b, here()) end
    elseif k == "for" then
      expr(s.iter)
      cur_line = s.line
      emit("GETITER")
      local start = here()
      local exit = emit("FORITER", 0)
      local loop = { kind = "for", start = start, breaks = {} }
      store_target(s.target)
      loops[#loops + 1] = loop
      block(s.body)
      loops[#loops] = nil
      cur_line = s.line
      emit("JMP", start)
      patch(exit, here())
      for _, b in ipairs(loop.breaks) do patch(b, here()) end
    elseif k == "def" then
      -- compiled after the main program
    else
      err_at(s, "internal: unknown statement " .. tostring(k))
    end
  end

  local nest = 0
  block = function(stmts)
    nest = nest + 1
    for _, s in ipairs(stmts) do
      if s.k == "def" and (scope or nest > 1) then
        err_at(s, "functions can only be defined at the top level")
      end
      statement(s)
    end
    nest = nest - 1
  end

  -- main program
  block(ast)
  emit("HALT")
  local main_end = #code -- the HALT that ends the main program (handlers keep it alive, spec 6.2)

  -- functions
  local fn_table = {}
  for fi, f in ipairs(funcs) do
    local fn = f.node
    local assigned = {}
    collect(fn.body, assigned)
    local locals, names = {}, {}
    local function add_local(name, n)
      if not locals[name] then
        names[#names + 1] = name
        locals[name] = #names
      elseif n then
        err_at(n, "duplicate parameter '" .. name .. "'")
      end
    end
    for _, prm in ipairs(fn.params) do
      if RESERVED[prm.name] or is_builtin(prm.name) or (func_index[prm.name] and not prm.in_module) then
        err_at(prm, "'" .. prm.name .. "' can't be used as a parameter name")
      end
      if f.global_decl[prm.name] then err_at(prm, "'" .. prm.name .. "' is a parameter and global") end
      add_local(prm.name, prm)
    end
    for name in pairs(assigned) do
      if not f.global_decl[name] and not is_module_name(name) then add_local(name) end
    end
    -- sort non-param locals for deterministic slot order
    local extra = {}
    for i = #fn.params + 1, #names do extra[#extra + 1] = names[i] end
    table.sort(extra)
    for i, name in ipairs(extra) do
      names[#fn.params + i] = name
      locals[name] = #fn.params + i
    end
    scope = { locals = locals, globals = f.global_decl }
    cur_line = fn.line
    local entry = here()
    block(fn.body)
    emit("PUSH_NONE")
    emit("RET")
    -- entry for calls through a function value: fill in missing defaults first
    local entry_v, defaults = entry, nil
    for i, prm in ipairs(fn.params) do
      if prm.default then
        if not defaults then
          defaults = {}
          entry_v = here()
          scope = nil
        end
        defaults[i] = true
        local j = emit("JSET", nil, i)
        expr(prm.default)
        emit("STORE_L", i)
        patch(j, here())
      end
    end
    if defaults then emit("JMP", entry) end
    fn_table[fi] = { name = f.name, entry = entry, entry_v = entry_v, defaults = defaults,
      nparams = #fn.params, nlocals = #names, local_names = names }
    scope = nil
  end

  -- lambdas (compiling one can add more)
  local li = 1
  while lambdas[li] do
    local lam = lambdas[li]
    local n = lam.node
    in_lambda = lam
    local locals, names = {}, {}
    for _, prm in ipairs(n.params) do
      if RESERVED[prm.name] or is_builtin(prm.name) or (func_index[prm.name] and not prm.in_module) then
        err_at(prm, "'" .. prm.name .. "' can't be used as a parameter name")
      end
      if locals[prm.name] then err_at(prm, "duplicate parameter '" .. prm.name .. "'") end
      names[#names + 1] = prm.name
      locals[prm.name] = #names
    end
    for _, name in ipairs(lam.caps) do
      names[#names + 1] = name
      locals[name] = #names
    end
    local assigned, extra = {}, {}
    collect(n.body, assigned)
    for name in pairs(assigned) do
      if not locals[name] and not is_module_name(name) then extra[#extra + 1] = name end
    end
    table.sort(extra)
    for _, name in ipairs(extra) do
      names[#names + 1] = name
      locals[name] = #names
    end
    scope = { locals = locals, globals = {} }
    cur_line = n.line
    local entry = here()
    expr(n.body)
    emit("RET")
    fn_table[#funcs + li] = { name = "<lambda>", entry = entry, entry_v = entry, nparams = #n.params,
      ncaps = #lam.caps, nlocals = #names, local_names = names }
    scope = nil
    li = li + 1
  end

  return {
    version = M.VERSION,
    uses_refs = uses_refs or nil,
    code = code,
    lines = lines,
    consts = consts,
    var_names = gnames,
    functions = fn_table,
    main_end = main_end,
    whole_waits = whole_waits,
  }
end

---------------------------------------------------------------------------
-- Imports (spec 6.5)
---------------------------------------------------------------------------
-- import h / from h import f take other programs from the library when the
-- program is compiled: h is one of the compiling player's own programs, and
-- shared.h (import shared.h, from shared import h) one of the force's Shared
-- library (opts.modules("h" or "shared.h") -> source or nil). std.h is one of a
-- library mod that calls itself std (script/packs.lua). Their
-- code becomes part of this program, so a processor never looks anything up
-- while it runs and a blueprint carries everything it needs.
--
-- link() turns the program and its imports into one AST that compile_ast
-- compiles as usual:
--   * each module's top-level code takes the place of its first import, so it
--     runs once, where it is first imported (later imports only bind names);
--   * a module's own names get its name in front: setup in hysteresis becomes
--     "hysteresis.setup", which no program can write, so modules can't clash;
--     h.setup in the importer becomes that same name;
--   * the names in a module that don't get its name in front, which are its functions' parameters and
--     local variables and the builtins, are marked (node.in_module), so they are never mixed up with
--     the program's own functions and variables;
--   * from h import f makes f another name for h's function f; for a variable,
--     f = h.f is assigned at the import, like Python;
--   * a module's line numbers become i * LINE_BASE + line (module i), so
--     errors and the VM can say which module a line is in.
-- A program without imports gives exactly the AST it gave before.

M.LINE_BASE = 100000 -- more than MAX_LINES; also in script/vm.lua

-- Names that always mean the builtin in a module that doesn't assign them itself.
local function is_global_builtin(name)
  return is_builtin(name) or SPECIAL[name] or SOFT[name] or RESERVED[name] or CALL_FORMS[name] or name == "random"
    or name == "ANY_SIGNAL" or name == "EVERY_SIGNAL"
end

local ALWAYS = { math = true, random = true } -- import math / import random: nothing to do
local SHARED = "shared" -- shared.name: a program of the force's Shared library

-- "shared.h" -> "shared", "h"; "std.h" -> "std", "h". nil for a plain name.
local function split_path(path) return path:match("^([%a_][%w_]*)%.([%a_][%w_]*)$") end

local function contains_import(node)
  if type(node) ~= "table" then return nil end
  if node.k == "import" or node.k == "from" then return node end
  for key, v in pairs(node) do
    if type(v) == "table" and key ~= "paren" then
      local found = contains_import(v)
      if found then return found end
    end
  end
  return nil
end

local function shift_lines(node, by, seen)
  if type(node) ~= "table" or seen[node] then return end
  seen[node] = true
  if type(node.line) == "number" then node.line = node.line + by end
  for _, v in pairs(node) do shift_lines(v, by, seen) end
end

local function copy_set(t)
  local c = {}
  for k, v in pairs(t or {}) do c[k] = v end
  return c
end

local function link(main_ast, main_source, opts, info)
  local has = false
  for _, s in ipairs(main_ast) do
    if s.k == "import" or s.k == "from" then has = true break end
  end
  if not has then
    -- no imports at the top level; one inside a block is an error
    local nested = contains_import(main_ast)
    if nested then err_at(nested, "import must be at the top level of the program, not inside a block") end
    return main_ast, nil
  end
  local get = opts.modules
  local libraries = opts.libraries or {}
  local modules, by_name = {}, {} -- modules[i] = unit; by_name[name] = unit
  info.at = modules -- for error messages (format_error)
  local total_chars = #main_source
  local _, total_lines = main_source:gsub("\n", "")

  local function in_name(name, u)
    if u.prefix then return u.prefix .. "." .. name end
    return name
  end

  local load_unit

  -- A unit is the program or one module: its AST and what its names mean.
  --   own[name] = true      assigned at its top level (a global of this unit)
  --   funcs[name] = true    def'd at its top level
  --   mods[alias] = module  import h [as alias]
  --   fns[alias] = full     from h import f [as alias], f a function: its full name
  local function prepare(ast, prefix, stack, at)
    local u = { ast = ast, prefix = prefix, own = {}, funcs = {}, mods = {}, fns = {} }
    for _, s in ipairs(ast) do
      if s.k == "def" then u.funcs[s.name] = true
      elseif s.k ~= "import" and s.k ~= "from" then
        local nested = contains_import(s)
        if nested then err_at(nested, "import must be at the top level of the program, not inside a block") end
      end
    end
    collect(ast, u.own)
    for _, s in ipairs(ast) do
      if s.k == "def" then
        local decl, assigned = {}, {}
        collect(s.body, assigned, decl)
        for name in pairs(decl) do
          if assigned[name] then u.own[name] = true end
        end
      end
    end
    local bound = {} -- alias -> what it was bound to, to refuse two meanings
    local function bind(alias, what, n)
      if is_global_builtin(alias) and not IMPORTABLE[alias] then
        err_at(n, "can't import as '" .. alias .. "', it is a built-in name")
      end
      if u.own[alias] or u.funcs[alias] then
        err_at(n, "'" .. alias .. "' is imported and also assigned or defined in this program")
      end
      if bound[alias] and bound[alias] ~= what then err_at(n, "'" .. alias .. "' is imported twice") end
      bound[alias] = what
    end
    -- A module path is a name in the importing player's own programs, or
    -- shared.name in the force's Shared library. A shared program can only
    -- import shared programs: it must mean the same to everyone who compiles it.
    -- std.name is a program of a library mod. Those can be imported by any program, and
    -- import only each other, for the same reason.
    local home = u.prefix and split_path(u.prefix) -- "shared" or a library mod, nil: a player's own
    local function check_path(path, n)
      if path == SHARED then
        err_at(n, "import shared.name or from shared import name to use a program of the Shared library")
      end
      local from = split_path(path)
      -- (a processor can carry a copy of a library mod that isn't there any more)
      local of_mod = from and from ~= SHARED and (libraries[from] or get and get(path) ~= nil)
      if path:find(".", 1, true) and from ~= SHARED and not of_mod then
        err_at(n, "'" .. path .. "': " .. (from and "no mod adds a library called '" .. from .. "'. "
          or "") .. "Only shared.name and library.name can have a dot, where library is the name of a library mod")
      end
      if home == SHARED and not from then
        err_at(n, "a program in the Shared library can only import shared programs and programs of library mods, e.g. import shared."
          .. path)
      elseif home and home ~= SHARED and not of_mod then
        err_at(n, "a program of a library mod can only import programs of library mods, e.g. import "
          .. home .. ".name")
      end
      if not from and libraries[path] and not (get and get(path)) then
        err_at(n, "import " .. path .. ".name or from " .. path .. " import name to use a program of the "
          .. path .. " library")
      end
    end
    -- from std import x: does std mean the library mod? A program of the player with that name wins,
    -- because it was there first (shared programs and library mods can't import those).
    local function is_library(s)
      if s.module == SHARED then return true end
      if s.module:find(".", 1, true) or ALWAYS[s.module] then return false end
      if not home and get and get(s.module) then return false end
      if libraries[s.module] then return true end
      for _, item in ipairs(s.names) do
        if get and get(s.module .. "." .. item.name) then return true end
      end
      return false
    end
    -- import shared.x binds shared: a package of the shared modules this unit imported
    local function package(from)
      local key = from .. "@" .. (u.prefix or "")
      if not by_name[key] then
        by_name[key] = { name = key, pkg = from, mods = {}, funcs = {}, own = {}, fns = {} }
      end
      return by_name[key], key
    end
    for _, s in ipairs(ast) do
      if s.k == "import" then
        for _, item in ipairs(s.items) do
          if ALWAYS[item.module] then
            if item.alias then err_at(item, item.module .. " is always available as " .. item.module) end
          else
            check_path(item.module, item)
            local m = load_unit(item.module, stack, at or s, item)
            item.unit = m
            local from, member = split_path(item.module)
            if member and not item.alias then
              local pkg, key = package(from)
              bind(from, "module " .. key, item)
              u.mods[from] = key
              pkg.mods[member] = item.module
            else
              local alias = item.alias or item.module
              bind(alias, "module " .. item.module, item)
              u.mods[alias] = item.module
            end
          end
        end
      elseif s.k == "from" and is_library(s) then
        -- from shared import x [as y]: the shared program x as a module
        for _, item in ipairs(s.names) do
          local path = s.module .. "." .. item.name
          check_path(path, item)
          item.unit = load_unit(path, stack, at or s, item)
          local alias = item.alias or item.name
          bind(alias, "module " .. path, item)
          u.mods[alias] = path
        end
      elseif s.k == "from" then
        if ALWAYS[s.module] then
          err_at(s, "from " .. s.module .. " import ... is not supported; write " .. s.module .. ".name")
        end
        check_path(s.module, s)
        local m = load_unit(s.module, stack, at or s, s)
        s.unit = m
        for _, item in ipairs(s.names) do
          local alias = item.alias or item.name
          local name = item.name
          if m.funcs[name] then
            bind(alias, "fn " .. in_name(name, m), item)
            u.fns[alias] = in_name(name, m)
          elseif m.fns[name] then
            bind(alias, "fn " .. m.fns[name], item)
            u.fns[alias] = m.fns[name]
          elseif m.mods[name] then
            bind(alias, "module " .. m.mods[name], item)
            u.mods[alias] = m.mods[name]
          elseif m.own[name] then
            if bound[alias] or u.funcs[alias] then err_at(item, "'" .. alias .. "' is imported twice") end
            bound[alias] = "var"
            item.var = in_name(name, m) -- assigned at the import: alias = h.name
          else
            err_at(item, "'" .. s.module .. "' has no '" .. name .. "'")
          end
        end
        for _, item in ipairs(s.names) do
          if item.var then u.own[item.alias or item.name] = true end
        end
      end
    end
    return u
  end

  load_unit = function(name, stack, at, n)
    if by_name[name] then
      for i = #stack, 1, -1 do
        if stack[i] == name then
          local chain = {}
          for j = i, #stack do chain[#chain + 1] = stack[j] end
          chain[#chain + 1] = name
          err_at(n, "import cycle: " .. table.concat(chain, " -> "))
        end
      end
      return by_name[name]
    end
    local source = get and get(name)
    if type(source) ~= "string" then
      if not get then err_at(n, "import only works in a program on a Macroprocessor") end
      local shared_name = name:match("^" .. SHARED .. "%.(.+)$")
      if shared_name then err_at(n, "no program called '" .. shared_name .. "' in the Shared library") end
      local from, member = split_path(name)
      if from then err_at(n, "no program called '" .. member .. "' in the " .. from .. " library") end
      if opts.owner_name then
        -- someone else's processor: plain names come only from the copies it carries
        err_at(n, "no program called '" .. name .. "' on this processor: only its owner, " .. opts.owner_name
          .. ", can import their own programs (use shared." .. name .. " for the Shared library)")
      end
      err_at(n, "no program called '" .. name .. "' in your programs (use shared." .. name .. " for the Shared library)")
    end
    total_chars = total_chars + #source
    local _, nl = source:gsub("\n", "")
    total_lines = total_lines + nl + 1
    if total_chars > M.MAX_SOURCE then
      err_at(at, "program too long with its imports (over " .. M.MAX_SOURCE .. " characters)")
    end
    if total_lines > M.MAX_LINES then
      err_at(at, "program too long with its imports (over " .. M.MAX_LINES .. " lines)")
    end
    local index = #modules + 1
    local base = index * M.LINE_BASE
    local placeholder = { name = name, at = at, source = source }
    modules[index] = placeholder
    by_name[name] = placeholder
    local ok, ast = pcall(function() return hide_default_names(parser.parse(lexer.tokenize(source))) end)
    if not ok then
      if type(ast) == "table" and ast.compile_error then err(ast.line + base, ast.col, ast.msg) end
      error(ast, 0)
    end
    shift_lines(ast, base, {})
    stack[#stack + 1] = name
    local u = prepare(ast, name, stack, at)
    stack[#stack] = nil
    for k, v in pairs(u) do placeholder[k] = v end
    return placeholder
  end

  local main = prepare(main_ast, nil, {}, nil)

  -- Renaming ---------------------------------------------------------------

  -- What a name means in unit u, given the local names: nil (leave it), or
  -- "module", module name, or the full name.
  local function resolve(u, name, locals)
    if locals and locals[name] then return nil end
    if u.mods[name] then return "module", u.mods[name] end
    if u.fns[name] then return "name", u.fns[name] end
    if u.own[name] or u.funcs[name] then return "name", in_name(name, u) end
    if u.prefix and not is_global_builtin(name) then return "name", in_name(name, u) end
    return nil
  end

  -- The module an expression names (h, or h.k when h imports k), or nil.
  local function module_of(u, e, locals)
    if e.k == "name" then
      local kind, m = resolve(u, e.name, locals)
      if kind == "module" then return m end
    elseif e.k == "attr" then
      local m = module_of(u, e.obj, locals)
      local mu = m and by_name[m]
      if mu and mu.mods[e.name] then return mu.mods[e.name] end
    end
    return nil
  end

  local function check_target(u, t, locals)
    if t.k == "name" then
      local kind = resolve(u, t.name, locals)
      if kind == "module" then err_at(t, "can't assign to '" .. t.name .. "', it is an imported module") end
      if u.fns[t.name] and not (locals and locals[t.name]) then
        err_at(t, "can't assign to '" .. t.name .. "', it is an imported function")
      end
    elseif t.k == "attr" then
      -- h.x = v sets a module's variable; its functions and modules can't be replaced
      local m = module_of(u, t.obj, locals)
      local mu = m and by_name[m]
      if mu and (mu.funcs[t.name] or mu.fns[t.name]) then
        err_at(t, "can't assign to '" .. t.name .. "', it is a function of " .. m)
      elseif mu and mu.mods[t.name] then
        err_at(t, "can't assign to '" .. t.name .. "', it is a module")
      end
    elseif t.k == "tuple" or t.k == "list" then
      for _, item in ipairs(t.items) do check_target(u, item, locals) end
    end
  end

  local walk
  walk = function(u, node, locals)
    if type(node) ~= "table" then return end
    local k = node.k
    if k == "name" then
      local kind, v = resolve(u, node.name, locals)
      if kind == "module" then
        err_at(node, "'" .. node.name .. "' is a module; use one of its names, e.g. " .. node.name .. ".name")
      end
      if v then
        node.name = v
      else
        node.in_module = u.prefix ~= nil
      end
      return
    elseif k == "attr" then
      local m = module_of(u, node.obj, locals)
      if m then
        local mu = by_name[m]
        local member = node.name
        if mu.pkg and not mu.mods[member] then
          local path = mu.pkg .. "." .. member
          err_at(node, path .. " isn't imported here; add import " .. path)
        end
        if mu.mods[member] then
          err_at(node, "'" .. member .. "' is a module; use one of its names")
        end
        local full
        if mu.fns[member] then full = mu.fns[member]
        elseif mu.funcs[member] or mu.own[member] then full = in_name(member, mu)
        else err_at(node, "'" .. m .. "' has no '" .. member .. "'") end
        node.obj, node.k, node.name = nil, "name", full
        return
      end
    elseif k == "lambda" then
      local inner = copy_set(locals)
      for _, prm in ipairs(node.params) do inner[prm.name], prm.in_module = true, u.prefix ~= nil end
      collect(node.body, inner)
      walk(u, node.body, inner)
      return
    elseif k == "def" then
      for _, prm in ipairs(node.params) do walk(u, prm.default, nil) end
      local decl, inner = {}, {}
      collect(node.body, inner, decl)
      for _, prm in ipairs(node.params) do inner[prm.name], prm.in_module = true, u.prefix ~= nil end
      for name in pairs(decl) do inner[name] = nil end
      node.name = in_name(node.name, u)
      walk(u, node.body, inner)
      return
    elseif k == "global" then
      for i, name in ipairs(node.names) do
        local kind, v = resolve(u, name, nil)
        if kind == "module" or u.fns[name] then err_at(node, "'" .. name .. "' is imported; it can't be global") end
        if v then node.names[i] = v end
      end
      return
    elseif k == "assign" then
      for _, t in ipairs(node.targets) do check_target(u, t, locals) end
    elseif k == "aug" or k == "for" then
      check_target(u, node.target, locals)
    end
    for key, v in pairs(node) do
      if type(v) == "table" and key ~= "paren" then walk(u, v, locals) end
    end
  end

  -- Output: the units' statements, each module's in place of its first import.
  local out, emitted = {}, {}
  local function emit_unit(u)
    for _, s in ipairs(u.ast) do
      if s.k == "import" then
        for _, item in ipairs(s.items) do
          local m = item.unit
          if m and not emitted[m.name] then
            emitted[m.name] = true
            emit_unit(m)
          end
        end
      elseif s.k == "from" then
        local m = s.unit
        if m and not emitted[m.name] then
          emitted[m.name] = true
          emit_unit(m)
        end
        for _, item in ipairs(s.names) do
          local mi = item.unit -- from shared import x
          if mi and not emitted[mi.name] then
            emitted[mi.name] = true
            emit_unit(mi)
          end
          if item.var then
            local alias = item.alias or item.name
            out[#out + 1] = { k = "assign", line = s.line, col = s.col,
              targets = { { k = "name", name = in_name(alias, u), line = item.line, col = item.col } },
              value = { k = "name", name = item.var, line = item.line, col = item.col } }
          end
        end
      else
        walk(u, s, nil)
        out[#out + 1] = s
      end
    end
  end
  emit_unit(main)

  local names, sources = {}, {}
  for i, m in ipairs(modules) do
    names[i] = m.name
    sources[m.name] = m.source
  end
  return out, { modules = names, imports = sources, at = modules }
end

local function format_error(e, info)
  if type(e) == "table" and e.compile_error then
    if e.line >= M.LINE_BASE and info then
      local m = info.at[math.floor(e.line / M.LINE_BASE)]
      if m then
        -- the module's own names are "m.name" inside; say them as the module's author wrote them
        local msg = e.msg:gsub("'" .. m.name:gsub("%p", "%%%0") .. "%.", "'")
        return m.at.line .. ":" .. m.at.col .. ": in " .. m.name .. ", line " .. (e.line % M.LINE_BASE) .. ":"
          .. e.col .. ": " .. msg
      end
    end
    return e.line .. ":" .. e.col .. ": " .. e.msg
  end
  return "internal compiler error: " .. tostring(e)
end

-- opts.modules(name) -> source or nil: the programs `import` can use.
-- opts.libraries: { [prefix] = anything }, the library mods (script/packs.lua).
-- opts.owner_name: set when a player compiles on a processor someone else owns
-- (a missing plain name is then not "in My programs" but not carried). The
-- result then has modules = { name, ... } (module i's lines are numbered
-- i * LINE_BASE + line) and imports = { [name] = source } for every program
-- it imported, directly or not, to compile it again later without the library.
function M.compile(source, resolve_signal, opts)
  if #source > M.MAX_SOURCE then
    return nil, "1:1: program too long (over " .. M.MAX_SOURCE .. " characters)"
  end
  local _, newlines = source:gsub("\n", "")
  if newlines >= M.MAX_LINES then
    return nil, "1:1: program too long (over " .. M.MAX_LINES .. " lines)"
  end
  opts = opts or {}
  local info = {}
  local ok, result = pcall(function()
    local tokens = lexer.tokenize(source)
    local ast = hide_default_names(parser.parse(tokens))
    local linked
    ast, linked = link(ast, source, opts, info)
    local prog = compile_ast(ast, resolve_signal, opts)
    if linked then
      prog.modules, prog.imports = linked.modules, linked.imports
    end
    if opts.repl or opts.optimize == false then return prog end
    -- (a mistake in the optimizer must not stop anyone's program. M.strict: the tests want to see it)
    local fine, best = pcall(optimizer.optimize, prog)
    if fine then return best end
    if M.strict then error(best, 0) end
    return optimizer.plain(prog)
  end)
  if not ok then return nil, format_error(result, info) end
  return result
end

-- Whether a text has no syntax errors: true, or false and the first one. (That its names and signals exist only
-- shows when it is compiled.)
function M.parses(source)
  local ok, e = pcall(function() return parser.parse(lexer.tokenize(source)) end)
  if ok then return true end
  return false, format_error(e, {})
end

return M
