-- Text for help() / help(topic). Shown in the editor console.

local packs = require("script.packs")
local doc = require("script.doc")

local M = {}

-- Layout: a line "## Title" is a heading (its "## " becomes HEADING below and
-- isn't shown), entries are indented two spaces with descriptions in an
-- aligned column, and sections are separated by a blank line.

local OVERVIEW = [[
## Macroprocessor help
help(name) explains one thing: help(wait), help(events), help(input),
help(list), help(f), help(for) ...
It also explains your programs: help(name) and help(name.function), where
name is what you import, such as shared.alarms. See help(help).

## Circuit
  input  input.red  input.green  output  output.red  output.green
  clear(output)                      see help(input), help(output)
  ref(input.red)  ref(input.red.A)   live wire / signal, see help(ref)

## Control flow
  if elif else   while   for x in ...   break  continue  pass
  assert  def  return  global  del  lambda
  import m   from m import f       library programs, see help(import)

## Types
  int (32-bit, wraps)  float  bool  str  None
  list  tuple  dict  set  range

## Builtins
  print len range abs min max sum sorted reversed enumerate zip any all
  list tuple dict set str int float bool round divmod pow type repr
  format tick halt breakpoint clear cls help quality_of display

## Waiting
  wait(n)                            see help(wait)
  wait_change  wait_signal  wait_lt  wait_gt  wait_lte  wait_gte
  wait_eq  wait_neq  wait_any  wait_power  wait_empty  wait_nonempty
  ANY_SIGNAL  EVERY_SIGNAL           see help(events)
  wait_until(f)                      see help(wait_until)
  run / pause / stop / reset         see help(control)

## Event handlers
  on_change  on_signal  on_lt  on_gt  on_lte  on_gte  on_eq  on_neq
  on_any  on_power  on_empty  on_nonempty  on_timer  unhook
                                     see help(handlers)

## Strings
  f"x = {x}  {y:.2f}"   "{} {}".format(a, b)   see help(f), help(str)

## Random
  random.randint(a, b)  random.random()  random.uniform(a, b)
  random.choice(seq)  random.shuffle(list)  random.seed(n)   see help(random)

## Math
  math.sqrt sin cos tan asin acos atan atan2 exp log log2 log10
  floor ceil trunc hypot gcd degrees radians fabs isnan isinf isclose
  math.pi  math.e  math.tau  math.inf  math.nan

## Operators
  + - * / // % **   & | ^ ~ << >>   == != < <= > >=
  in  is  not  and  or   x if c else y

Each processor runs a fixed number of steps per tick (a map setting),
and wait() ends the tick early. The Library sidebar in the editor saves
programs by name. The top list is your own programs, and the Shared
library is shared with your force. Both are kept with the map. The book
button puts your own programs in a blueprint book. Drop it into My
blueprints to have them in your other saves too.]]

local TOPICS = {
  input = [[
## input
Signals arriving on the processor's input side (read-only).

  input["iron-plate"]     red + green, what a vanilla combinator sees
  input.red.A             only the red wire (input.green for green)
  input.A                 shorthand for signal-A (also input.0, input.red.dot)
  input["A"]              the same: a letter or digit name is that signal
  input[name]             name can be any string expression
  input["fluid:water"]    type prefix; input["iron-plate@rare"] for quality
  input, input.red        the whole signal set: output = input * 2

## Whole wire
  for sig, value in input.red:    every signal, by type (A to Z), then name
  input.red.items()  .keys()  .values()  .get(name, default)
  input.red.quality(">=", "rare")   only some qualities, see help(quality)
  len(input)  dict(input.red)]],
  output = [[
## output
Signals sent from the processor's output side. They stay set until you
change them.

  output.A = 5                on both wires (floats truncate toward zero)
  output.red.A = 5            red wire only (output.green for green)
  output["iron-plate"] = 0    0 removes the signal
  output[name] = v            name can be any string expression
  output.A += 1               reading output.X gives the red-wire value
  output = input * 2          set every signal at once (a few steps,
                              more with many signals)
  output.red = {"iron-plate": 10, "signal-A": 1}
  clear(output)               also clear(output.red), clear(output.green)
  output.set("E", 1)          output.E = 1 as an expression, for lambdas:
                              on_lt("A", 25, lambda: output.set("E", 1))
  output.red.set(name, v)     one wire (or output.green.set)
  output.set(pair)            pair is (name, value), as from a wait:
                              output.set(wait_any("A", "B"))
                              For the largest signal, see help(max)]],
  ref = [[
## ref(x)
A live reference to a wire or one signal. input.red.A passes its value
at that moment. ref(input.red.A) can be stored and passed to functions,
and it reads the signal again each time it is used.

  w = ref(input.red)          a wire: also ref(input), ref(output.green)
  s = ref(input.red.A)        a signal: also ref(input.red[name])
  w.A   w["iron-plate"]       a signal on w (w.red / w.green on ref(input))
  s + 1   s > 5   abs(s)      a signal acts as its current value
  for sig, v in w: ...        a wire acts as the whole wire (len, in, ...)
  int(s)                      the value now (x = s keeps the reference)

## Writing (output references only)
  o = ref(output.red)
  o.A = 5   o["iron-plate"] = 1   o.A += 1   o.set("A", 5)   clear(o)
  ref(output.B).set(3)        one signal

## In waits and handlers
A signal ref is the signal to watch, and picks its wire. A wire ref is
the wire:
  def alarm(s):
      on_gt(s, 100, lambda sig, v: print(sig, "is high"))
  alarm(ref(input.red.A))
  wait_change(ref(input.green))]],
  clear = [[
## clear
  clear(output)       remove every output signal
  clear(output.red)   one wire (or output.green)
  clear(x)            empty a list, dict or set (same as x.clear())

To clear the console, use cls().]],
  cls = "cls(): clear the console (like its Clear button).\n"
    .. "Otherwise the console is kept across Run and Stop.",
  wait = [[
## wait([n])
Pause this program for n game ticks (n >= 1), then continue. n is 1 if
left out.

wait() ends the current tick and resumes on the next one. Outputs written
before the wait are on the wire from the next tick. A loop without wait()
also stops after N steps each tick, but it stops wherever it happens to be.

## Example: run once per tick
  while True:
      output.A = input.A * 2
      wait()

To wait for the input instead, see help(events) and help(wait_until).]],
  events = [[
## Event waits
These pause until something happens on the input. The engine checks them
once a tick, before the program runs. See Cost below.

  wait_change()            any signal changes      -> [(sig, v), ...]
  wait_signal(sig)         sig's value changes     -> (sig, v)
  wait_lt(sig, x)          value < x               -> (sig, v)
  wait_gt(sig, x)          value > x               -> (sig, v)
  wait_lte(sig, x)         value <= x              -> (sig, v)
  wait_gte(sig, x)         value >= x              -> (sig, v)
  wait_eq(sig, x)          value == x              -> (sig, v)
  wait_neq(sig, x)         value != x              -> (sig, v)
  wait_any(sig, sig, ...)  one becomes non-zero    -> (sig, v) of the first
  wait_power()             full power (no brownout) -> True
  wait_empty()             no signals on the wire  -> True
  wait_nonempty()          any signal on the wire  -> [(sig, v), ...]
  wait_until(f)            f() is truthy (costs steps, see help(wait_until))

## Options
  timeout=n      give up after n ticks and return None (0: check once)
  wire=input     or input.red / input.green; a last argument works too:
                 wait_gt("A", 5, input.red)
                 Without it, a wait sees both wires added together.
                 wait_power and wait_until take no wire.
  ref()s         a ref(input.red.A) is a signal, a ref(input.red) a wire:
                 wait_gt(s, 5), wait_change(w), see help(ref)

sig is a name ("iron-plate", "A") or a reference like input.red.A.
wait_any and on_any take a list too: wait_any(["A", "B"]).
Thresholds, wait_any, wait_power, wait_empty and wait_nonempty return at
once if they already hold.
wait_change and wait_signal count changes from the moment of the call.

## ANY_SIGNAL and EVERY_SIGNAL: any / all signals on the wire
  wait_neq(ANY_SIGNAL, 0, input.red)  anything on the red wire -> (sig, v)
  wait_gt(ANY_SIGNAL, 100)            some signal over 100     -> (sig, v)
  wait_signal(ANY_SIGNAL)             some signal changes      -> (sig, v)
  wait_gt(EVERY_SIGNAL, 0)            every signal positive    -> [(sig, v)]
  wait_eq(EVERY_SIGNAL, 0)            the wire is empty        -> []

ANY_SIGNAL returns the first match, in order of type (A to Z) and then
name. Only signals on the wire count, so wait_eq(ANY_SIGNAL, 0) is an error.
EVERY_SIGNAL works with wait_lt/gt/lte/gte/eq/neq and, like vanilla
Everything, is true on an empty wire. It returns the whole wire, and []
is falsy: check for a timeout with `is None`. To wait for an empty or
non-empty wire, wait_empty() and wait_nonempty() are cheaper (1 step
per 16 signals).

## Cost (steps per tick while waiting, out of the processor's budget)
  0                     wait_signal, wait_lt/gt/lte/gte/eq/neq, wait_any
                        (named signals), wait_power
  1 per 16 signals      wait_empty, wait_nonempty. When wait_nonempty
                        ends, it costs 1 per 4 signals more, once.
  1 per 4 signals       wait_change, ANY_SIGNAL, EVERY_SIGNAL: they read
                        the whole wire. Over a tick's budget, they check
                        less often than every tick.
  all of f()            wait_until(f): f runs every tick, with one exception:
                        see help(wait_until)
When a wait ends, the program goes on in the same tick with the steps left.

## Which wait should I use?
Often several waits can do the same job. Use the most specific one,
because it costs the least:
  wait for one signal        wait_gt("A", 5)                    free
  anything / nothing there   wait_nonempty(), wait_empty()  1 per 16 signals
  a threshold on any signal  wait_gt(ANY_SIGNAL, 100)           per signal
  or on all of them          wait_gt(EVERY_SIGNAL, 0)           per signal
  anything else              wait_until(lambda: input.A > input.B)
                                                       f() every tick
A while loop with wait() costs its whole body every tick, so use it only
when you do work every tick anyway.

## Example
  r = wait_gt("iron-plate", 100, timeout=600)
  if r is None:
      print("timed out")
  else:
      sig, v = r
      print(f"{sig} reached {v}")]],
  handlers = [[
## Event handlers
on_*() takes the arguments of the matching wait (no timeout=), then a
function. The engine calls the function when the event happens, and your
program keeps doing its own work:

  def low(sig, v):
      output.R = 200 - v
  h = on_lt("iron-plate", 100, low)
  on_change(input.red, print)
  on_gt("A", 25, lambda: print("A is high"))

  on_change(f)             any signal changes      f([(sig, v), ...])
  on_signal(sig, f)        sig's value changes     f(sig, v)
  on_lt(sig, x, f)         value becomes < x       f(sig, v)
  on_gt / on_lte / on_gte  the same way            f(sig, v)
  on_eq / on_neq           the same way            f(sig, v)
  on_any(sig, ..., f)      one becomes non-zero    f(sig, v)
  on_power(f)              power returns           f()  (after an outage,
                           or after it was frozen)
  on_empty(f)              the wire empties        f()
  on_nonempty(f)           a signal arrives        f([(sig, v), ...])
  on_timer(n, f)           every n ticks           f()
  unhook(h)                remove one handler (unhook() removes all)

## Options
  wire=input     or input.red / input.green. Without it, a handler sees both
                 wires added together. These two do the same:
                 on_nonempty(f, wire=input.red)
                 on_nonempty(input.red, f)
                 With a signal and a value: on_gt("A", 25, input.red, f)
  ref()s         a ref(input.red.A) is a signal, a ref(input.red) a wire:
                 on_gt(s, 25, f), on_change(w, f), see help(ref)
on_power and on_timer take no wire.
A signal like input.red.A picks its wire itself.

A handler without parameters is called with none. With one extra
parameter it also gets its own handle, so it can remove itself:
  on_gt("A", 25, lambda sig, v, h: unhook(h))
sig arrives as the long name ("signal-A"), but "A" and "signal-A" both
work wherever a signal name is taken. A lambda can't assign, so write
outputs with output.set("E", 1) (see help(output)).

## Timers
  on_timer(60, lambda: print(input.A))      once a second
The first call comes after n ticks. If the program is busy or has no power,
it makes up for the missed calls with one call. Then it is on time again.
Pausing the processor also pauses its timers.

## How they run
- They fire once when the condition becomes true (at the next check if it
  holds already, except on_power), and again only after it has been false.
- The engine checks them at the start of each tick. Their calls run in
  order, only while the main program waits (wait, wait_*, wait_until) or
  has reached its end, so they never interrupt a statement.
- A handler isn't checked again until its call has finished.
- Handlers can't wait. An error in one stops the program.
- A program that reaches its end keeps running while handlers are
  installed. halt() ends it and its handlers.
- Checks cost what the matching wait costs (see help(events)), and the
  handler's own code spends steps like any other code. on_nonempty costs
  1 step per 4 signals more in the check that calls its function.]],
  control = [[
## Run, Pause, Stop, Reset
The editor's buttons and the Macroprocessor signals of the same names
(Signals tab, on the input) work like a media player:

  run      continue after a pause, or else start from the top
           (after Stop, the end of the program, an error or a code edit)
  pause    freeze where it is: outputs stay, waits and timeouts stop
           counting until it runs again
  stop     end it and clear its outputs. Run starts again from the top
  reset    stop, then run: from the top with variables and outputs cleared

The editor also has Step (button only): run a paused program up to its
next line and pause again. Click a line number to set a breakpoint there:
the program pauses just before it runs that line (or call breakpoint()).
The Debug pane on the right shows the inputs, the outputs, and the
variables while the program is paused.

A signal acts on the tick it turns non-zero. Keeping it on does nothing more.
If several turn on in the same tick, only the strongest acts: reset, then
stop, then pause, then run. Whole-wire reads (input, for x in input) leave
these signals out.]],
  halt = "halt(): end the program. Outputs keep their values. Press Run to start it again.",
  breakpoint = [[
breakpoint(): pause the program here, like a click on the line's number
in the editor. The Debug pane then shows its variables. Step and Run
continue from there. In the console it does nothing.]],
  print = [[
## print(x, ..., sep=" ", end="\n")
Write to the console, prefixed with the game time (or the game tick, per
the Console time stamps setting). With end="", the next print continues
the same line.

  print("plates", input["iron-plate"])    [00:01:02] plates 50
  print(input.red)                        [00:01:02] {'iron-plate': 50}
  print(f"{input['iron-plate']:>6}")      formatting: see help(f)

The console keeps the last 200 lines. cls() clears it.]],
  display = [[
## display(x, ..., sep=" ", world=True, tag=False)
Show a text above the processor in the game while Alt-mode is on. Each call
replaces the text before it. display() takes the text away.

  display(f"Accumulator: {input.A}%")
  display("Iron:", input["iron-plate"])

It can be up to 200 characters, on one line. The text stays when the program
ends or pauses. Stop, Reset and running new code take it away.

A name in brackets is drawn as an icon: display(f"[iron-plate]: {n}")

tag=True also shows it on the map, as a map tag. world=False leaves out the
text above the processor:

  display("Low power", tag=True, world=False)    on the map only

The Tags button in the map view turns the tags off or on.]],
  tick = "tick(): the current game tick (60 per second), wrapped to 32 bits.",
  abs = "abs(x): absolute value.",
  min = [[
## min(a, b, ..., key=f), min(iterable, key=f, default=...)
The smallest value. key=f compares f(x) instead of x. An empty iterable
is an error, unless you give default=.

A wire gives (name, value) pairs, and pairs compare by name first. To get
the signal with the smallest value, compare the values with key=:

  sig, v = min(input.red, key=lambda p: p[1])
  output.set(min(input.red, key=lambda p: p[1]))]],
  max = [[
## max(a, b, ..., key=f), max(iterable, key=f, default=...)
The largest value. key=f compares f(x) instead of x. An empty iterable
is an error, unless you give default=.

A wire gives (name, value) pairs, and pairs compare by name first. To get
the signal with the largest value, compare the values with key=:

  sig, v = max(input.red, key=lambda p: p[1])
  output.set(max(input.red, key=lambda p: p[1]))]],
  sum = "sum(iterable[, start]): the total of all the items, plus start.",
  len = "len(x): length of a str, list, tuple, dict, set or range, or the\n"
    .. "number of signals on a wire.",
  range = [[
## range(stop), range(start, stop), range(start, stop, step)
A sequence of integers, mostly used with for:

  for i in range(10): ...           0 1 2 ... 9
  for i in range(10, 0, -2): ...    10 8 6 4 2]],
  sorted = [[
## sorted(iterable, key=None, reverse=False)
Returns a new sorted list. key is a function that gives the value to sort by:

  sorted(words, key=len)                  shortest first
  sorted(input, key=lambda p: p[1])       signals by value
  sorted(xs, reverse=True)                largest first]],
  lambda = [[
## lambda a, b: expr
A small unnamed function. Functions are values, so you can store them in
variables, lists and dicts, and pass them to other functions.

  sq = lambda x: x * x      sq(4) -> 16
  f = abs                   f(-3) -> 3 (def'd functions work the same way)

Inside a def, a lambda keeps the values the def's variables had when the
lambda was made (globals are read live). This means a lambda in a def can't
call itself through a local variable. Use a def for recursion.]],
  wait_until = [[
## wait_until(f, timeout=None)
Calls f() now, then once per tick until it returns something truthy,
and returns that value (None on timeout). The timeout also ends a call
of f() that is still running. timeout= must be written by name.

  wait_until(lambda: input["iron-plate"] > 100)
  v = wait_until(lambda: input.A > 0 and input.A, timeout=600)

## Cost
f() runs every tick for as long as you wait, and its steps come out of
the processor's steps per tick (a map setting), like any other code. A
short lambda costs a few steps a tick. One that loops over the wire costs
that loop every tick. If f() needs more than a tick's steps, it is checked
less often.

The event waits (wait_gt, wait_eq, wait_any, wait_change ...) are checked
by the engine and cost (almost) no steps while waiting. Use them when one
signal or "anything changed" is enough, and keep wait_until for conditions
they can't express, like wait_until(lambda: input.A > 5 and input.B == 0).
The engine also checks a lambda that only compares one input signal with a
whole number, and then waiting costs no steps:
  wait_until(lambda: input.A > 5)
Write the lambda in the call, all on one line, and don't use the result. A
timeout has to be a number or a variable.
See help(events).]],
  reversed = "reversed(seq): a new list in reverse order.",
  enumerate = "enumerate(iterable, start=0): a list of (index, item) pairs.\n"
    .. "  for i, x in enumerate(items): ...",
  zip = "zip(a, b, ...): a list of tuples that pair up the items.\n  for x, y in zip(xs, ys): ...",
  any = "any(iterable): True if any item is true.\nall(iterable): True if every item is true.",
  int = "int(x): convert to a 32-bit int (floats truncate toward zero,\n"
    .. "strings are parsed).",
  float = "float(x): convert to float. float('inf') and float('nan') work too.",
  bool = "bool(x): True or False. 0, 0.0, None and anything empty (text, list,\n"
    .. "tuple, dict, set, range, wire) are False. A signal reference counts as\n"
    .. "its value. Everything else is True.",
  str = [[
## str
'text' or "text". str(x) gives the text form of x. repr(x) adds quotes.

  s + t   s * 3   s[0]   s[1:3]   x in s   len(s)
  methods: upper lower strip(chars) split(sep, maxsplit) join
           find index count startswith endswith: (text, start, end)
           replace(old, new, count)
           format ("{} and {:.2f}".format(a, b))
  f"x = {x}" fills in values: see help(f)]],
  repr = [[
## repr
repr(x): x written the way you would type it in code. It differs from
str(x) only for strings, which come out quoted, and for a ref(), which
shows as ref(...):
  str("hi")   -> hi        repr("hi")   -> 'hi'
  str(5)      -> 5         repr(5)      -> 5
Useful for debugging, to see '' or ' x ' clearly: print(repr(s)).
f"{x!r}" is the same as repr(x). Lists, dicts and tuples always show
their items this way: str(["a"]) -> ['a'].
The console shows a bare expression with repr, so typing "hi" shows 'hi'.]],
  round = "round(x): nearest int (halves go to even).\n"
    .. "round(x, n): float with n decimals. As in Python, round(2.675, 2) is 2.67,\n"
    .. "because the float 2.675 is a little less than 2.675.",
  type = "type(x): the type name as a string, e.g. 'int', 'list'.",
  quality = [[
## quality
w.quality(name) keeps only the signals of a whole wire with that quality.
w.quality(op, name) compares qualities, with == != < <= > or >=.
The result is a snapshot, like x = input.red, and costs a few steps
plus a little per signal.

  output = input.red.quality("rare")        only rare signals
  output = input.red.quality(">=", "rare")  rare, epic and legendary
  output = input.quality("<", "epic")       both wires, below epic
  n = len(input.quality("!=", "normal"))

Qualities are ordered by their level in the game, so qualities from
other mods fit in. Signals without @quality are "normal".

quality_of(sig) gives the quality of a signal name:
  quality_of("iron-plate@rare")   -> 'rare'
  quality_of("iron-plate")        -> 'normal'
  for sig, v in input.red:
      if quality_of(sig) == "legendary": ...]],
  divmod = "divmod(a, b): the tuple (a // b, a % b). divmod(7, 2) is (3, 1).",
  pow = "pow(a, b): a to the power of b, the same as a ** b.",
  math = [[
## math
  math.sqrt(x)  sin cos tan asin acos atan atan2(y, x)  exp  log(x, base)
  log2  log10  floor ceil trunc (give ints)  fabs  hypot  gcd
  degrees  radians  isnan  isinf  isclose
  constants: math.pi  math.e  math.tau  math.inf  math.nan]],
  random = [[
## random
  random.randint(a, b)     an int from a to b, both included
  random.random()          a float in [0, 1)
  random.uniform(a, b)     a float between a and b
  random.choice(seq)       one item of a list, tuple, str, range ...
  random.shuffle(lst)      shuffle a list in place
  random.seed(n)           restart the numbers: the same n gives the same
                           numbers every run. random.seed() undoes it

Each processor has its own stream, seeded from the processor and the game
tick of its first draw. The numbers are the same for every player in
multiplayer, and they continue the same way after a save and load.]],
  list = [[
## list
[1, 2, 3]

  a[0]  a[-1]  a[1:3]  a[::-1]  len(a)  x in a  a + b  a * 3
  methods: append extend insert pop remove reverse clear copy
           index(x, start, end) count sort(key=, reverse=)
  [x * 2 for x in a if x > 0]   builds a new list]],
  tuple = "tuple: (1, 2) or 1, 2. Like a list, but it can't be changed, and it\n"
    .. "can be a dict key. a, b = b, a swaps two values.",
  dict = [[
## dict
{"a": 1, "b": 2}. Keys keep insertion order.

  d[key]  d[key] = v  del d[key]  key in d  len(d)
  methods: get(k, default) keys values items pop(k, default)
           setdefault(k, default) update(d, a=1) clear copy
  for k in d: ...    for k, v in d.items(): ...    {k: v for k, v in pairs}]],
  set = [[
## set
{1, 2, 3} (empty: set())

  x in s  len(s)  a | b  a & b  a - b  a ^ b
  methods: add remove discard pop clear copy
           union intersection difference (of any number of collections)]],
  f = [[
## f-strings
f"text {expr} more {expr:spec}" puts values into text.

  f"{x}"            str(x)
  f"{x!r}"          repr(x)
  f"{x=}"           x=<repr of x>
  f"{{"             a literal {
  f"{v:.2f}"        2 decimals
  f"{v:8.3f}"       width 8, 3 decimals
  f"{n:>6}"         right-align (< left, ^ center)
  f"{s:*^10}"       center, filled with *
  f"{n:06}"         zero-pad
  f"{n:+}"          always show the sign
  f"{n:,}"          1,234,567
  f"{n:x}"          hex (b binary, o octal, #x 0x...)
  f"{r:.1%}"        percent
  f"{v:e}"          exponent (g: general)
  f"{v:{w}.{p}f}"   width and precision from variables

Same specs work in format(x, spec) and "{} {:>5}".format(a, b).]],
  ["for"] = [[
## for x in iterable:
Runs the block once for each item. break and continue work.

  for i in range(10): ...
  for x in [3, 1, 2]: ...
  for k, v in d.items(): ...
  for sig, value in input.red: ...     every signal on the red input wire]],
  def = [[
## def name(a, b=1):
Defines a function. Only allowed at the top level.

  return x      send a value back (None without one)
  global x      assign a top-level variable (other names are local)

Defaults are evaluated at each call. Recursion works (up to 200 deep).
Functions are values too: see help(lambda).]],
  import = [[
## import
Uses another library program as a module.

  import hysteresis              one of your programs: hysteresis.setup(10, 20)
  import shared.hysteresis       the Shared library: shared.hysteresis.f()
  import shared.hysteresis as h  h.setup(10, 20)
  from shared import hysteresis  hysteresis.setup(10, 20)
  from std import network        network.send(...)
  from hysteresis import setup   setup(10, 20)
  from hysteresis import update as upd, low

A plain name is one of the programs of the processor's owner: usually the
player who first ran it, shown in the Debug pane. On a teammate's processor you
get only the plain imports it already has. shared.name is one of your force's
Shared library, and std.name one of the library mod called std: help(std)
lists what it has. A shared program can't import players' own programs.

A module keeps its own names: its variables and functions are m.name to
you, and it can't see yours. Its top-level code runs once, where it is
first imported. from m import x copies a variable's value at the import;
read m.x to see it change.

The code is copied in when you press Run on new text, and the processor
keeps that copy: Reset, blueprints and copies use it, anywhere. Blueprints
carry the text of your own programs too. Save keeps processors on the
version they have. Save and deploy (only for code that compiles) also
updates the processors on your force that import the program. For your own
program, those are the ones that import it from you. If their code changed,
running programs restart, and paused and stopped ones stay so. One that
doesn't compile keeps its old version.

Only names that are valid identifiers and not reserved words (like assert)
can be imported, and only at the top level. import math and import random
do nothing: both are always there.]],
  help = [[
## help(name)
help() lists everything. help(name) explains one builtin or type.

## Your own programs
In the console it explains the programs of the Library too, by the name that
imports them:

  help(alarms)               one of your programs, and its functions
  help(alarms.ring)          one of its functions
  help(shared)               the programs of the Shared library
  help(shared.alarms.ring)   a function of a shared program

The text comes from the comments in the saved program:

  # Rings when something is missing.     the program: at its top

  # Rings n times. n: a whole number     a function: right above its def
  def ring(n):
      ...

Functions whose names start with _ are left out of the list.]],
  ["while"] = "while cond:  repeats the block while cond is true.\n"
    .. "  'break' leaves the loop, 'continue' goes to the next round.",
  ["if"] = "if cond: ... elif cond: ... else: ...\n"
    .. "  Also: x if cond else y. Comparisons chain: 0 < x < 10.",
  ["and"] = "a and b / a or b: short-circuit, and return one of the operands\n"
    .. "like Python. not x gives True/False.",
  is = "a is b / a is not b: True if both are the very same object. Mostly used to\n"
    .. "test for None: x is None. Use == to compare values.",
  assert = "assert cond, message: checks that cond is true. If it isn't, the console\n"
    .. "shows 'Assertion failure: message', the program pauses there like at a\n"
    .. "breakpoint(), and your force gets an alert. The editor's status shows the\n"
    .. "message and the line. Run and Step continue after it.\n"
    .. "Without a message it shows the condition. In the console it doesn't pause.\n"
    .. "  assert input.A >= 0, f\"A is {input.A}\"",
  pass = "pass: does nothing. Use it where a block needs at least one line.",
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
TOPICS["from"] = TOPICS["import"]
TOPICS["as"] = TOPICS["import"]
TOPICS["all"] = TOPICS["any"]
TOPICS["in"] = TOPICS["for"]
TOPICS["fstring"] = TOPICS["f"]
TOPICS["format"] = TOPICS["f"]
TOPICS["ANY_SIGNAL"] = TOPICS["events"]
TOPICS["pause"] = TOPICS["control"]
TOPICS["stop"] = TOPICS["control"]
TOPICS["quality_of"] = TOPICS["quality"]
TOPICS["reset"] = TOPICS["control"]
TOPICS["run"] = TOPICS["control"]
TOPICS["step"] = TOPICS["control"]
TOPICS["del"] = TOPICS["dict"]
TOPICS["EVERY_SIGNAL"] = TOPICS["events"]

local LATER = { class = true, try = true, map = true, filter = true,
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

-- library: the programs that help can explain, or nil. { get = function(name) -> the text of the program that is
-- imported by that name, or nil; shared = function() -> the names in the Shared library, or nil }
local function shared_library(library)
  local names, out = library.shared(), { "## The Shared library" }
  for _, name in ipairs(names) do
    local about = doc.summary(library.get("shared." .. name) or "")
    out[#out + 1] = "  shared." .. name .. (about and ": " .. about or "")
  end
  if not names[1] then out[#out + 1] = "It has no programs yet." end
  return table.concat(out, "\n")
end

local function lookup(topic, library)
  if not topic then return OVERVIEW end
  -- everything that has that name: a player can call a program like a topic, such as control
  local found = { TOPICS[topic] }
  local of_mod, wrong_mod = packs.help(topic)
  found[#found + 1] = of_mod
  local own, wrong
  if library and topic == "shared" then own = shared_library(library)
  elseif library and of_mod and topic:find(".", 1, true) then
    -- std.network: also the function network of a program of the player called std, which "from std import network" gives
    local name = topic:match("^([%a_][%w_]*)%.[%a_][%w_]*$")
    own = doc.find(topic, function(n) return n == name and library.get(n) or nil end)
    if own then own = "In your own program " .. name .. ":\n" .. own end
  elseif library then own, wrong = doc.find(topic, library.get) end
  found[#found + 1] = own
  if found[1] then return table.concat(found, "\n\n") end
  if wrong or wrong_mod then return wrong or wrong_mod end
  local base = topic:match("^([%a_]+)") or topic
  if TOPICS[base] then return TOPICS[base] end
  if base:match("^wait_") then return TOPICS.events end
  if base:match("^on_") or base == "unhook" then return TOPICS.handlers end
  if LATER[topic] then return topic .. " is not supported. See help() for what is." end
  return "No help for '" .. topic .. "'. Try help()."
end

-- Marks a heading at the start of a console line. The console shows the line without it.
M.HEADING = "\1"

-- The help text before wrapping, and every topic name (tests check both).
M.raw = lookup
function M.topics()
  local names = {}
  for k in pairs(TOPICS) do names[#names + 1] = k end
  table.sort(names)
  return names
end

function M.get(topic, library)
  local text = wrap(lookup(topic, library))
  return (text:gsub("^## ", M.HEADING):gsub("\n## ", "\n" .. M.HEADING))
end

return M
