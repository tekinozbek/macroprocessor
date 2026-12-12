-- Text for help() / help(topic). Shown in the editor console.

local M = {}

local OVERVIEW = [[
Macroprocessor help. help(name) for details, e.g. help(wait), help(input),
help(list), help(math), help(for), help(f).
Circuit:   input  input.red  input.green  output  output.red  output.green
           clear(output)
Control:   if elif else  while  for x in ...  break continue pass
           def return global  del
Types:     int (32-bit, wraps)  float  bool  str  None  list  tuple  dict  set
           range
Builtins:  print len range abs min max sum sorted reversed enumerate zip any
           all list tuple dict set str int float bool round divmod pow type
           repr format tick wait halt clear cls help
Events:    wait_until(lambda: ...)  wait_change wait_signal wait_lt wait_gt wait_eq wait_neq
           wait_any wait_power   (help(events); circuit control: help(control))
Strings:   f"x = {x}  {y:.2f}"   "{} {}".format(a, b)
Math:      math.sqrt sin cos tan asin acos atan atan2 exp log log2 log10
           floor ceil trunc hypot gcd degrees radians fabs isnan isinf
           isclose  math.pi e tau inf nan
Operators: + - * / // % ** & | ^ ~ << >>  == != < <= > >= in is not and or
           x if c else y
Each processor runs a fixed number of steps per tick (mod setting);
wait() ends the tick.]]

local TOPICS = {
  input = [[
input: signals arriving on the processor's input side (read-only).
  input["iron-plate"]   red + green, what a vanilla combinator sees
  input.red.A           only the red wire (input.green for green)
  input.A               shorthand for the virtual signal-A (also input.0, input.red.dot ...)
  input[name]           name can be any string expression
  input["fluid:water"], input["iron-plate@rare"]   type and quality
  input, input.red      the whole signal set: output = input * 2 is one step
  for sig, value in input.red:   every signal on the wire
                                 (stable order: type, then name)
  input.red.items() / .keys() / .values() / .get(name, default)
  len(input), dict(input.red)]],
  output = [[
output: signals sent from the processor's output side.
They stay set until changed.
  output.A = 5               on both wires (floats truncate toward zero)
  output.red.A = 5           red wire only (output.green for green)
  output["iron-plate"] = 0   0 removes the signal
  output[name] = v           name can be any string expression
  output.A += 1              reading output.X gives the red-wire value
  output = input * 2         set every signal at once (one step)
  output.red = {"iron-plate": 10, "signal-A": 1}
  clear(output), clear(output.red), clear(output.green)]],
  clear = [[
clear(output) removes all output signals.
clear(output.red) / clear(output.green) clear one wire.
clear(x) also empties a list, dict or set (same as x.clear()).
To clear the console, use cls().]],
  cls = "cls(): clear the console. The console is otherwise kept across Run/Stop.",
  wait = [[
wait(n=1): pause this program for n game ticks (n >= 1), then continue.
  wait() ends the current tick: the program resumes next tick. Outputs
  written before the wait are on the wire from the next tick. Use it in a
  'while True:' loop to run once per tick:
    while True:
        output.A = input.A * 2
        wait()
  Without wait() a loop still only runs N steps per tick, but it does not
  line up with ticks.]],
  events = [[
Event waits pause until something happens on the input. They cost no steps
while waiting (wait_change: 1 step per 4 signals on the wire each tick).
Each takes timeout=ticks and returns None on timeout (0: check once). wire=
(or a last argument) picks input, input.red or input.green; default input.
  wait_change()             any input signal changes -> list of (sig, v)
  wait_signal(sig)          that signal's value changes -> (sig, v)
  wait_lt(sig, x)           value < x  -> (sig, v)    (also wait_gt >,
  wait_eq(sig, x)           value == x -> (sig, v)     wait_neq !=)
  wait_any(sig, sig, ...)   one becomes non-zero -> (sig, v) of the first
  wait_power()              full power (no brownout) -> True
Thresholds and wait_any return at once if already true; changes count from
the moment of the call. sig is a name ("iron-plate", "A") or input.red.A.
  r = wait_gt("iron-plate", 100, timeout=600)
  if r is None: print("timed out")
  else:
      sig, v = r
      print(f"{sig} reached {v}")]],
  control = [[
Circuit control: the signals Macroprocessor run, stop and reset (in the
signals tab) on the input act when they turn non-zero:
  run    starts a stopped or halted program (from the top)
  stop   stops it and clears its outputs
  reset  restarts it from the top with variables and outputs cleared
Holding a signal does nothing more. On the same tick: reset, then stop,
then run. Whole-wire reads (input, for x in input) leave these signals out.]],
  halt = "halt(): stop the program. Outputs keep their values. Run restarts.",
  print = [[
print(x, ..., sep=" ", end="\n"): write to the console, prefixed with the
game tick. end="" makes the next print continue the same line.
  print("plates", input["iron-plate"])   ->   [1234] plates 50
  print(f"plates: {input['iron-plate']:>6}")   see help(f)
  print(input.red)   ->   [1234] {'iron-plate': 50, 'signal-A': 7}
The console keeps the last 200 lines; cls() clears it.]],
  tick = "tick(): the current game tick (60 per second), wrapped to 32 bits.",
  abs = "abs(x): absolute value.",
  min = "min(a, b, ..., key=f) or min(iterable, key=f, default=...): smallest value.",
  max = "max(a, b, ..., key=f) or max(iterable, key=f, default=...): largest value.",
  sum = "sum(iterable, start=0): add everything up.",
  len = "len(x): length of a str, list, tuple, dict, set or range, or the\n"
    .. "number of signals on a wire.",
  range = [[
range(stop), range(start, stop), range(start, stop, step): integers, used with for:
  for i in range(10): ...        0..9
  for i in range(10, 0, -2): ... 10 8 6 4 2]],
  sorted = [[
sorted(iterable, key=None, reverse=False): a new sorted list. key is a
function giving the value to sort by: sorted(words, key=len),
sorted(input, key=lambda p: p[1]) (signals by value).]],
  lambda = [[
lambda a, b: expr   a small unnamed function. Functions are values: store
them in variables, lists and dicts, pass them to other functions.
  sq = lambda x: x * x      sq(4) -> 16
  f = abs; f(-3) -> 3       def'd functions work the same way
Inside a def, a lambda keeps the values the function's variables had when
the lambda was made (globals are read live). So inside a def a lambda can't
call itself through a local variable; use a def for recursion.]],
  wait_until = [[
wait_until(f, timeout=None): call f() every tick until it returns something
truthy, and return that value (None on timeout, in ticks). Its steps count
like any other code. Checks right away first. The timeout also ends a call
of f() that is still running.
  wait_until(lambda: input["iron-plate"] > 100)
  v = wait_until(lambda: input.A > 0 and input.A, timeout=600)]],
  reversed = "reversed(seq): a new list in reverse order.",
  enumerate = "enumerate(iterable, start=0): list of (index, item) pairs.\n"
    .. "  for i, x in enumerate(items): ...",
  zip = "zip(a, b, ...): list of tuples pairing up items.\n  for x, y in zip(xs, ys): ...",
  any = "any(iterable): True if any item is true.  all(iterable): True if every item is true.",
  int = "int(x): convert to a 32-bit int (floats truncate toward zero,\n"
    .. "strings are parsed).",
  float = "float(x): convert to float. float('inf'), float('nan') work.",
  str = [[
str(x): text form of x. repr(x) adds quotes to strings.
str: 'text' or "text". s + t, s * 3, s[0], s[1:3], x in s, len(s)
  methods: upper lower strip split join startswith endswith find replace
           format ("{} and {:.2f}".format(a, b), see help(f))
  f"..." strings fill in values: f"x = {x}", see help(f)]],
  round = "round(x): nearest int (halves go to even).\n"
    .. "round(x, n): float with n decimals.",
  type = "type(x): the type name as a string, e.g. 'int', 'list'.",
  math = [[
math: math.sqrt(x) sin cos tan asin acos atan atan2(y, x) exp log(x, base)
      log2 log10 floor ceil trunc (give ints) fabs hypot gcd degrees
      radians isnan isinf isclose
      constants math.pi math.e math.tau math.inf math.nan]],
  list = [[
list: [1, 2, 3]. a[0], a[-1], a[1:3], a[::-1], len(a), x in a, a + b, a * 3
  methods: append extend insert pop remove index count sort(reverse=)
           reverse clear copy
  [x * 2 for x in a if x > 0] builds a new list]],
  tuple = "tuple: (1, 2) or 1, 2. Like a list but can't be changed; usable as\n"
    .. "dict keys. a, b = b, a swaps.",
  dict = [[
dict: {"a": 1, "b": 2}. d[key], d[key] = v, del d[key], key in d, len(d)
  methods: get(k, default) keys values items pop setdefault update clear copy
  for k in d: ...   for k, v in d.items(): ...   {k: v for k, v in pairs}
  keys keep insertion order]],
  set = [[
set: {1, 2, 3} (empty: set()). x in s, len(s), a | b, a & b, a - b, a ^ b
  methods: add remove discard pop clear copy union intersection difference]],
  f = [[
f-strings: f"text {expr} more {expr:spec}" puts values into text.
  f"{x}"         str(x)            f"{x!r}"     repr(x)
  f"{x=}"        x=<repr of x>     f"{{"        a literal {
  f"{v:.2f}"     2 decimals        f"{v:8.3f}"  width 8, 3 decimals
  f"{n:>6}"      right-align       f"{n:<6}" left    f"{n:^6}" center
  f"{n:06}"      zero-pad          f"{n:+}"     always show the sign
  f"{n:,}"       1,234,567         f"{n:x}" hex  f"{n:b}" binary  f"{n:#x}" 0x..
  f"{r:.1%}"     percent           f"{v:e}"     exponent   f"{v:g}" general
  f"{s:*^10}"    fill with *       f"{v:{w}.{p}f}"  nested width/precision
Same specs work in format(x, spec) and "{} {:>5}".format(a, b).]],
  ["for"] = [[
for x in iterable:  run the block for each item; break / continue work.
  for i in range(10): ...
  for x in [3, 1, 2]: ...
  for k, v in d.items(): ...
  for sig, value in input.red: ...   every signal on the red input wire]],
  def = [[
def name(a, b=1):  define a function at the top level.
  return sends a value back (None without one).
  Names assigned inside are local; 'global x' assigns a top-level variable.
  Default values are evaluated at each call. Recursion works (up to 200 deep).]],
  help = "help() lists everything; help(name) explains one builtin or type.",
  ["while"] = "while cond:  repeat the block while cond is true.\n"
    .. "  'break' leaves the loop, 'continue' starts the next round.",
  ["if"] = "if cond: ... elif cond: ... else: ...\n"
    .. "  Also: x if cond else y. Comparisons chain: 0 < x < 10.",
  ["and"] = "a and b / a or b: short-circuit; return one of the operands like\n"
    .. "Python. not x gives True/False.",
  ["None"] = "None: no value. Functions without return give None. Test with x is None.",
}
TOPICS["or"] = TOPICS["and"]
TOPICS["not"] = TOPICS["and"]
TOPICS["elif"] = TOPICS["if"]
TOPICS["else"] = TOPICS["if"]
TOPICS["break"] = TOPICS["while"]
TOPICS["continue"] = TOPICS["while"]
TOPICS["return"] = TOPICS["def"]
TOPICS["global"] = TOPICS["def"]
TOPICS["all"] = TOPICS["any"]
TOPICS["repr"] = TOPICS["str"]
TOPICS["in"] = TOPICS["for"]
TOPICS["fstring"] = TOPICS["f"]
TOPICS["format"] = TOPICS["f"]

local LATER = { class = true, import = true, try = true, map = true, filter = true,
  open = true, input_ = true }

M.WIDTH = 80

-- Safety net: wraps any line over WIDTH at a space, indenting continuations.
local function wrap(text)
  local out = {}
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    local indent = line:match("^ *")
    while #line > M.WIDTH do
      local cut
      for k = M.WIDTH + 1, #indent + 2, -1 do
        if line:sub(k, k) == " " then cut = k break end
      end
      if not cut then break end
      out[#out + 1] = line:sub(1, cut - 1):gsub(" +$", "")
      line = indent .. "    " .. line:sub(cut + 1):gsub("^ +", "")
    end
    out[#out + 1] = line
  end
  return table.concat(out, "\n")
end

local function lookup(topic)
  if not topic then return OVERVIEW end
  if TOPICS[topic] then return TOPICS[topic] end
  local base = topic:match("^([%a_]+)") or topic
  if TOPICS[base] then return TOPICS[base] end
  if base:match("^wait_") then return TOPICS.events end
  if LATER[topic] then return topic .. " is not supported. See help() for what is." end
  return "No help for '" .. topic .. "'. Try help()."
end

function M.get(topic)
  return wrap(lookup(topic))
end

return M
