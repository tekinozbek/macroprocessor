# Macroprocessor language spec (v1.2)

A Python subset for programming a combinator. Programs are compiled to a flat stack-machine bytecode
and run a fixed number of steps per tick, so state survives save/load and one processor can never
stall the game. `help()` in the editor console prints a summary of everything below.

Editor: Enter keeps the indentation (one level more after a line ending in `:`), Backspace in leading
spaces removes one level, and tab characters (e.g. pasted) become 4 spaces. The console under the editor
runs one line at a time against the live inputs (`help()`, `input.red.A * 2`, `sorted(input)`); a bare
expression shows its `repr` like the Python REPL. The console keeps its last 200 lines across Run, Stop
and compile errors; only `cls()` empties it. Help text is wrapped to 80 columns. Lines are prefixed
with the game tick. The console is as tall as the program editor.
The console follows new lines while the **Scroll to end** button shows pressed (on when the editor
opens). Click it to stop following so you can scroll back, and click again to follow. Factorio reports
no scroll position or scroll events, so following can't switch itself off when you scroll.

## 1. Values

| Type | Notes |
|---|---|
| `int` | **32-bit signed**, like Factorio signals; arithmetic wraps on overflow (Python ints don't). |
| `float` | Lua double. `/` always gives a float (`7 / 2 == 3.5`), as in Python. |
| `bool` | `True` / `False`; act as 1 / 0 in arithmetic. |
| `str` | `'...'` or `"..."`, escapes `\n \t \\ \' \"`; adjacent literals concatenate. |
| `None` | Result of functions without `return`. Test with `is None`. |
| `list`, `tuple`, `dict`, `set` | As in Python. Dicts keep insertion order. Keys: int, float, bool, str, None, tuples of those. |
| `range` | `range(stop)`, `range(start, stop[, step])`. |
| `signals` | A whole set of signals, e.g. the value of `input.red` (see 5.2). |

Writing a value to a signal converts it: floats are **truncated toward zero**, bools become 1/0, then
the result wraps to 32 bits. Strings, lists etc. can't be written (runtime error).

Size limits: lists/tuples up to 100 000 items, strings up to 100 000 characters; call depth 200;
nesting depth 100 for comparing, printing and hashing (cycles print as `[...]`). `str()`/`repr()` output
is cut at 100 000 characters and console lines at 2 000. Work on big values (copying, comparing,
printing, joining, whole-wire operations) costs extra steps, about one per 4 elements or 64
characters; a single step that would do more than 250 000 elements of work stops the program with
"operation too large". Printing a wire (`print(input.red)`) shows it like a dict:
`{'iron-plate': 50, 'signal-A': 7}`, sorted by type then name.

## 2. Lexical rules

- Comments `#`; indentation blocks (INDENT/DEDENT); tabs and spaces may not be mixed in one file.
- Newlines inside `()`, `[]`, `{}` are ignored. `;` separates statements on one line.
- Ints: `123`, `0x1F`, `0b101`, `0o17`, `1_000` (up to `0xFFFFFFFF`, which is `-1`).
  Floats: `1.5`, `.5`, `1e9`, `2.5e-3`.
- Strings `'..'` / `".."` with `\n`, `\t`, `\\`, `\'`, `\"`; adjacent literals concatenate.
- f-strings `f"..."` / `F'...'`: `{expr}`, `{expr!r}` / `{expr!s}`, `{expr:spec}` (the spec may contain
  nested `{expr}`), `{expr=}` (self-documenting, shows `expr=` and the repr), `{{` / `}}` for braces.
  No triple-quoted or raw strings.
- Keywords: `if elif else while for in break continue pass def return global del and or not is
  True False None`. Reserved and rejected with a message: `class try except finally import
  from with yield nonlocal raise assert as async await`.

## 3. Statements and expressions

Supported, with Python semantics:

- Assignment `x = v`, chained `a = b = 0`, unpacking `a, b = b, a`, `for k, v in d.items()`,
  augmented `+= -= *= /= //= %= **= &= |= ^= <<= >>=`, item/slice assignment `a[i] = v`,
  `a[1:3] = [..]`, `del x`, `del a[i]`, `del d[k]`.
- `if/elif/else`, `while`, `for x in iterable`, `break`, `continue`, `pass`. No `else` on loops.
- `def f(a, b=1): ... return v`: top level only; positional and keyword arguments, defaults.
  Defaults are evaluated at each call (so `def f(x=[])` gets a fresh list every time).
  Names assigned in a function are local unless declared `global`. Recursion works (depth 200).
- Functions are values: `f = add`, `[abs, len]`, `{"+": lambda a, b: a + b}`, `g(f)`; builtins
  too (`key=len`). `lambda a, b: expr` makes an unnamed function (no default arguments). A lambda
  inside a `def` keeps a copy of the function's local variables it uses, taken when the lambda is
  made; globals are read live, so a top-level `fact = lambda n: ... fact(n - 1)` recurses. Calling a
  function value takes positional arguments only (defaults of a `def` still apply).
  Two consequences of the copy: inside a `def`, `[lambda: i for i in range(3)]` gives functions
  returning 0, 1 and 2 (at top level `i` is a global, so all three return 2), and a lambda can't
  call itself through a local name (`f = lambda n: f(n - 1)` inside a `def` stops with "'f' had no
  value yet when this lambda was made"); use a `def` for that.
- Expressions: `+ - * / // % **`, `& | ^ ~ << >>`, comparisons including chains (`0 < x < 10`),
  `in`, `not in`, `is`, `is not`, `and`/`or` (return an operand), `not`, `x if c else y`,
  indexing `a[i]` (negative ok), slicing `a[lo:hi:step]`, list/dict/set comprehensions
  (`[x*x for x in xs if x > 0]`, nested `for` allowed; the loop variable is not scoped to the
  comprehension), method calls `xs.append(1)`.
- Reading a variable before anything was assigned to it is a runtime error.

## 4. Builtins

`print(*args, sep=" ", end="\n")`, `len`, `range`, `abs`, `min`/`max` (args or iterable, `key=`, `default=`), `sum`,
`sorted(it, key=, reverse=)`, `reversed`, `enumerate(it, start=)`, `zip`, `any`, `all`, `list`, `tuple`,
`dict` (also `dict(a=1)`, `dict(pairs)`, `dict(input.red)`), `set`, `str`, `repr`, `int`, `float`,
`bool`, `round(x[, n])` (half to even), `divmod`, `pow`, `type` (returns the name as a string),
`format(x, spec="")`, `tick()`, `wait(n=1)`, the event waits in 6.1, `halt()`, `clear(x)`, `cls()` (clear the console),
`help([name])`.

Format specs (f-strings, `format`, `str.format`) follow Python's mini-language:
`[[fill]align][sign][#][0][width][,|_][.precision][type]`, align `< > ^ =`, sign `+ - space`,
types `d n b o x X c` for ints, `f F e E g G %` for numbers, `s` for anything (precision truncates).

`enumerate`, `zip`, `reversed`, `dict.keys/values/items` return lists rather than lazy views.

`math`: `sqrt sin cos tan asin acos atan atan2 exp log(x[, base]) log2 log10 fabs hypot degrees
radians isnan isinf isclose gcd` and `floor ceil trunc` (return ints); constants `pi e tau inf nan`.
No `import` needed.

Methods:
- list: `append extend insert pop remove index count sort(reverse=) reverse clear copy`
- dict: `get keys values items pop setdefault update clear copy`
- set: `add remove discard pop clear copy union intersection difference`, operators `| & - ^ <= >=`
- str: `upper lower strip split join startswith endswith find replace format` (`{}`, `{0}`, `{name}`,
  `{!r}`, `{:spec}`; no nested specs or attribute/index fields)
- signals: `items keys values get`

## 5. Circuit API

### 5.1 Single signals

| Expression | Meaning |
|---|---|
| `input.red["iron-plate"]` | value of a signal on the **red** input wire |
| `input.green["iron-plate"]` | value on the **green** input wire |
| `input["iron-plate"]` | red + green (what a vanilla combinator sees) |
| `output["iron-plate"] = 5` | set an output signal on **both** output wires; `= 0` removes it |
| `output.red.A = 5`, `output.green.A = 5` | set it on one output wire only |
| `output["iron-plate"]` | read back the current output value (`output.X` reads the red side) |
| `input.A`, `output.red.X`, `input.0` ... | shorthand for virtual `signal-A`, `signal-X`, `signal-0`, etc. |
| `input[name]`, `output[name] = v` | `name` can be any string expression (checked at runtime) |

Signal names: `"[type:]name[@quality]"`, type one of `item fluid virtual entity recipe space-location
asteroid-chunk quality`. Without a type the first match in that order wins (`"stone-furnace"` is the
item). Literal names are checked at compile time. `input.red` / `input.green` always mean the wire;
for the virtual signals with those names use `input["signal-red"]`. Wildcards (`signal-each` etc.)
are not supported.

### 5.2 Whole wires

`input`, `input.red`, `input.green`, `output`, `output.red`, `output.green` without a signal are a
**signals** value. Whole-set operations cost one step plus a little per signal:

```python
output = input                          # pass everything through, on both wires
output = input.red - input.green        # per-signal difference (+ and - between sets)
output = input * 2                      # * // % & | ^ << >> with a number (set on the left)
output.red = input.green                # swap wires
output += input.red
output.green = {"iron-plate": 10, "signal-A": 1}   # a dict of name -> number also works
clear(output.red)                       # clear(output) / clear(output.green)
```

Iterating a wire gives `(name, value)` pairs in a stable order (by type, then name), so `for sig, value in input.red:` works
directly; `name` is the shortest string that names the signal again (`"iron-plate"`, `"signal-A"`,
`"water"`, `"recipe:iron-plate"`, `"iron-plate@rare"`), so `output[sig] = value` round-trips.
Also: `len(input)`, `"iron-plate" in input.red`, `input.red.items()/keys()/values()/get(name, 0)`,
`dict(input.red)`, `x = input.red` (a snapshot).

## 6. Timing and tick semantics

- Each processor runs at most **N steps per tick** (`macroprocessor-instructions-per-tick`, map
  setting, default 32). A step is one bytecode instruction; a line is usually a few. Operations on
  collections also charge about one step per 4 elements they touch (sorting: one per element), so
  big data work is spread over several ticks instead of stalling the game. When the budget runs out,
  execution resumes at the same place next tick.
- `wait(n)` yields immediately and resumes `n` ticks later. `wait()` = next tick.
- Event waits yield until something happens on the input. The engine checks them once per
  tick, before the program would run, and the checks cost no steps, except `wait_change` on a
  busy wire (see 6.1).
- **Inputs** reflect the network as of the previous tick (like any combinator).
- **Outputs** are buffered and flushed to the hidden output combinators (one per output wire)
  once at the end of the processor's slice; they appear on the network the following tick.
- Reaching the end of the program halts it (like `halt()`). Outputs keep their values.
- An unpowered processor does not run (state is kept). Runtime errors halt the program and show
  the message with the line (and function) in the editor.

```python
# Keep a chest topped up: request plates when below 200.
threshold = 200
while True:
    have = input["iron-plate"]
    if have < threshold:
        output.R = threshold - have
    elif have > threshold * 2:
        output.R = 0
        print("overfull", have)
    else:
        output.R = 0
    wait()
```

### 6.1 Event waits

`wait_until(f, timeout=None)` calls `f()` right away and then once per tick until it returns
something truthy, and returns that value (`None` on timeout). Its steps count like any other code,
so keep the function short. `wait_until(lambda: input.A > 5 and input.B == 0)`. The timeout holds
even if `f()` is still running when it passes (because it is long or is itself waiting): that call
is abandoned and `wait_until` returns `None`.

The engine-checked waits below cost no steps while waiting. The exception is `wait_change`, which
reads the whole wire each tick and pays 1 step per 4 signals out of that tick's budget; on a wire
with more than 4 × (steps per tick) signals it checks less often than every tick.

Each takes an optional `timeout=` in ticks and returns `None` when it runs out. For every wait,
including `wait_until`, `timeout=0` checks once and returns `None` right away, without yielding,
if nothing holds. `wire=` (or a
trailing positional `input`, `input.red`, `input.green`) picks the wire; the default is `input`
(red + green). A signal is a name string (`"iron-plate"`, `"A"`, computed at run time is fine) or a
signal reference such as `input.red.A`, which also picks the wire.

| Call | Fires when | Returns |
|---|---|---|
| `wait_change()` | any signal on the wire changes | list of `(sig, v)` for every changed signal, sorted |
| `wait_signal(sig)` | that signal's value changes (to anything, including 0) | `(sig, v)` |
| `wait_lt(sig, x)` / `wait_gt` / `wait_eq` / `wait_neq` | the value is `<` / `>` / `==` / `!=` x | `(sig, v)` |
| `wait_any(sig, ...)` | any of them is non-zero (first in argument order wins) | `(sig, v)` |
| `wait_power()` | the processor has full power (not in a brownout) | `True` |

Thresholds, `wait_any` and `wait_power` return at once, without yielding, if they already hold.
`wait_change` and `wait_signal` compare with the values at the moment of the call. `sig` in the
result is the short name used by `print(input)` (e.g. `'iron-plate'`, `'signal-A'`). A rising edge is
`wait_eq(s, 0)` then `wait_neq(s, 0)`.

```python
r = wait_gt("iron-plate", 100, timeout=600)
if r is None:
    print("no plates after 10 s")
else:
    sig, v = r
    print(f"{sig} reached {v}")
```

### 6.2 Circuit control

Three mod signals (Signals tab: Macroprocessor run, stop, reset) on the input wires control the
program. Each acts on the tick it turns non-zero; holding it has no further effect, so the editor's
Run and Stop buttons still work while one is held. A signal that is already on the wire when the
processor is built, placed from a blueprint, cloned or brought back by undo doesn't count; it has
to turn off and on again.

- **run**: starts a stopped, halted or errored program from the top. No effect if it is running.
- **stop**: stops the program and clears its outputs (like the Stop button), including the outputs
  a halted or errored program left set.
- **reset**: restarts the program from the top with variables and outputs cleared, even if it is
  running.

When several turn on in the same tick: reset, then stop, then run (so reset + stop leaves a cleared,
stopped program). They are handled before the program runs that tick and run the last saved program
(text still being edited is kept as a draft). Whole-wire reads (`input`, `for s, v in input`,
`wait_change`) leave them out; reading one by name still works.

## 7. Compilation and VM

Pipeline (all Lua 5.2, control stage, deterministic): lexer (INDENT/DEDENT) -> recursive-descent
parser (AST with line/col) -> compiler (scopes, slots, signal constants, flat code with absolute
jumps; functions are appended after the main program) -> VM.

Instructions are `{op, a, b, c}` with a parallel `lines` array. Main groups:

```
PUSH v  PUSH_NONE  POP  DUP  DUP2  SWAP  ROT3
LOAD_G/STORE_G/DEL_G slot   LOAD_L/STORE_L/DEL_L slot
BIN op  BIN_I op (augmented, in place)  UN op  CMP op  CMPK op (chains)  JMP  JZ  JZ_KEEP  JNZ_KEEP
BUILD_LIST/TUPLE/SET n  BUILD_DICT n  LIST_APPEND/SET_ADD/MAP_ADD depth (comprehensions)
GETITEM  SETITEM  DELITEM  SLICE  SETSLICE  UNPACK n  GETITER  FORITER exit
CALL builtin,argc,kwnames  CALLM method,argc,kwnames  CALLF fn,argc  RET
READ wire,sig  READ_DYN wire  OUT_READ sig,wire  OUT_READ_DYN wire  WRITE sig,wire  WRITE_DYN wire
VREAD wire  VWRITE wire  CLEAR_OUT wire  WAIT  WAIT_EV kind wire n  HALT
MKFUNC fi ncap  PUSH_FN name  LOAD_LN slot  CALLV argc  JSET target slot
KEYS_BEGIN  KEYS_NEXT target  KEYS_STORE  KEYS_END name kw  WU_BEGIN  WU_CALL  WU_TEST target
```

VM state per processor is plain tables in `storage.processors[unit].vm` (code, consts, `pc`, value
stack, globals, call frames with locals, iterators, outputs per wire, log, step debt), so a save
continues mid-program exactly where it stopped. Values are Lua numbers/strings/booleans or tables
tagged with `t` (see `script/values.lua`).

- **Mod updates**: `on_configuration_changed` recompiles every processor from its `source`; if the
  bytecode changed, the program restarts (or shows the compile error).
- **Blueprints/copy-paste/clones** carry the source, never the VM state.
