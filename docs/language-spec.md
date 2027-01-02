# Macroprocessor language spec

The Macroprocessor runs a subset of Python. Programs are compiled to a flat stack-machine bytecode
and run a fixed number of steps per tick. That way the program state survives save/load, and a long
calculation takes more ticks and doesn't freeze the game. Type `help()` in the editor console for a summary of everything
below.

In the editor, Enter keeps the indentation (one level more after a line ending in `:`), Backspace in
leading spaces removes one level, and tab characters (from pasted text, say) become one level of
spaces. A level is 4 spaces, or what the Editor indent width per-player setting says (1 to 8). The
editor does this by rewriting its text, so in multiplayer with lag, keys typed in the meantime can
be lost. The Editor auto-indent per-player setting turns it off.

The Undo and Redo buttons, to the left of Save, take back your last edits and bring them back. Typing
is undone word by word, and a pause of 2 seconds also starts a new step. This changes only the text in
the editor: the program that runs doesn't change until you press Run.

Every program has its own undo steps, so Undo never goes to another program. If you load another program and
come back, you can still undo your edits. If you left without saving, the saved program is loaded, and Undo
brings your changes back. Code without a name has its own steps too: to get it back, press + and then Undo.
The steps stay with a program that you rename, share, or save under another name. If you delete the loaded
program, its code stays in the editor as code without a name, with its steps.

Each player has their own steps, at most 500 for a program and 2000 for all of them, with 512 KB of text. If
there are too many, the programs you haven't used for the longest time lose theirs, and then Undo can't bring
back their unsaved changes. So save code that you want to keep. All steps are gone when you close the editor.

The console under the editor runs one line at a time against the live inputs, for example `help()`,
`input.red.A * 2` or `sorted(input)`. A bare expression shows its `repr`, like the Python REPL. Each
line runs on its own. It can't see the program's variables, it doesn't keep its own, and it doesn't
change the outputs. It stops after 10 000 steps, and a wait ends it. The console keeps its last 200
lines across Run, Stop and compile errors, and only `cls()` or the Clear button empties it. You can
select the console's text and copy it with Ctrl+C. New lines clear the selection, so copy while the
program is quiet or paused. Lines are prefixed with the elapsed game time as `[HH:MM:SS]` (hours
grow past 99 as needed), or with the game tick as `[1234]` if the per-player "Console time stamps"
mod setting says so. The program's own lines say when it started, paused, resumed, stopped, finished
(ran off the end or called `halt()`) or failed. Help text fits in 80 columns, and the editor is wide
enough to show 80 columns of code. The console is as tall as the program editor.

The console scrolls to the end when something new is printed. If you scroll up, it stays there until
then. This is on while the follow button (the arrow at the right end of the command line, below the
console) shows pressed, which it does when the editor opens. If the program prints often, click the
button to turn it off, so you can read older lines. Click it again to go back to the end and follow
new lines. Factorio doesn't tell the mod when you scroll, so this can't turn itself off.

## 1. Values

| Type | Notes |
|---|---|
| `int` | 32-bit signed, like Factorio signals. Arithmetic wraps on overflow (Python ints don't). |
| `float` | Lua double. `/` always gives a float (`7 / 2 == 3.5`), as in Python. |
| `bool` | `True` / `False`. They act as 1 / 0 in arithmetic. |
| `str` | `'...'` or `"..."`, with escapes (see section 2). Adjacent literals are joined. Text is counted in bytes, so `len("é")` is 2. |
| `None` | Result of functions without `return`. Test with `is None`. |
| `list`, `tuple`, `dict`, `set` | As in Python. Dicts keep insertion order. Keys can be int, float, bool, str, None, or tuples of those. |
| `range` | `range(stop)`, `range(start, stop[, step])`. |
| `signals` | A whole set of signals, such as the value of `input.red` (see 5.2). |
| `wire_ref`, `signal_ref` | A live reference to a wire or one signal, made by `ref()` (see 5.3). |

Writing a value to a signal converts it. Floats are truncated toward zero, bools become 1/0, and
the result wraps to 32 bits. Strings, lists and other values can't be written (that's a runtime
error).

Size limits:

- Lists and tuples hold up to 100 000 items, strings up to 100 000 characters (counted in bytes,
  like `len()`). A set or dict can hold more, but not be made into a list or tuple then.
- Call depth is 200.
- Nesting depth is 100 for comparing, printing and hashing. Cycles print as `[...]`.
- `str()`/`repr()` output of lists and other collections is cut at 100 000 characters, with `...` after it. The
  `repr()` of a string isn't cut, so with its quotes and escapes it can be longer. Console lines are cut at 2 000.
- A program's source is at most 65 536 characters and 5 000 lines, and it can compile to at most
  500 000 instructions.
- A call takes at most 32 arguments.
- All the values a program holds together (its variables, call frames and handlers) come to at most
  1 000 000 items: one per list or tuple item, dict entry or set item, about 6 per signal of a saved
  wire (`x = input.red`), one per float, and one per 16 characters of a string. An object that
  several names refer to counts once. The processor counts every so often, and past the limit the
  program stops with "out of memory".

Work on big values (copying, comparing, printing, joining, sorting, whole-wire operations) costs
extra steps, about one per 4 elements or 64 characters. Slicing a string, or turning it into a list,
costs 1 step per 4 characters. A tuple used as a dict key or set item costs 2 steps per element, and
a sort by comparison (of lists, tuples, mixed types, or by string or float keys) 1 step per
comparison. Sorting plain ints, floats or strings, or by int keys, is cheaper. If a single step
would do more than 250 000 elements of work, the program stops with "operation too large": for
example `sorted()` of more than about 4 500 lists or tuples in random order, or `set()` of more than
about 15 000 pairs in one call (adding them one by one works).

`find`, `index`, `startswith`, `endswith`, `repr` and `print(end=)` cost 1 extra step per 64
characters when they have to look at 1 000 characters or more. `find` and `index` count from the
start position. `startswith` and `endswith` count only the start or end you look for.

Printing a wire (`print(input.red)`) shows it like a dict, sorted by type (in alphabetical order)
and then name: `{'iron-plate': 50, 'signal-A': 7}`. The name is compared together with its quality,
as in `stone@normal`. So a name that goes on with a `-` or a digit comes before the shorter
name: `stone-brick` is before `stone`. The qualities of one signal are in alphabetical order (`stone@epic`,
then `stone`, which is normal, then `stone@rare`). This is the iteration order everywhere below.

## 2. Lexical rules

- Comments start with `#`. Blocks are set by indentation (INDENT/DEDENT). Tabs and spaces can't be
  mixed in one file.
- Newlines inside `()`, `[]`, `{}` are ignored. `;` separates statements on one line.
- Ints: `123`, `0x1F`, `0b101`, `0o17`, `1_000` (up to `0xFFFFFFFF`, which is `-1`).
  Floats: `1.5`, `.5`, `1e9`, `2.5e-3`.
- Strings `'..'` / `".."` with `\n`, `\t`, `\r`, `\0`, `\\`, `\'`, `\"` and `\xNN` (two hex digits).
  Any other `\` stays as it is. Adjacent literals are joined.
- f-strings `f"..."` / `F'...'`: `{expr}`, `{expr!r}` / `{expr!s}`, `{expr:spec}` (the spec may contain
  nested `{expr}`), `{expr=}` (shows `expr=` followed by the repr), and `{{` / `}}` for braces.
  No triple-quoted or raw strings.
- Keywords: `if elif else while for in break continue pass def return global del lambda assert import
  from as and or not is True False None`. These are reserved and give an error message if used:
  `class try except finally with yield nonlocal raise async await`.

## 3. Statements and expressions

These work as in Python:

- Assignment `x = v`, chained `a = b = 0`, unpacking `a, b = b, a`, `for k, v in d.items()`,
  augmented `+= -= *= /= //= %= **= &= |= ^= <<= >>=`, item/slice assignment `a[i] = v`,
  `a[1:3] = [..]`, `del x`, `del a[i]`, `del d[k]` (but not `del a[1:3]`).
- `if/elif/else`, `while`, `for x in iterable`, `break`, `continue`, `pass`. No `else` on loops.
- `assert cond` and `assert cond, message`. Unlike in Python, a failed one isn't an error: the console
  shows `Assertion failure: message` and the program pauses on that line, as at a `breakpoint()`
  (6.3). Run and Step continue after it. Without a message it shows the condition as it is written.
  The message is only evaluated when the condition is false. In the console a failed `assert` shows
  its message and doesn't pause. `assert (cond, message)` can never fail, so it doesn't compile.
- `def f(a, b=1): ... return v`, at the top level only, with positional and keyword arguments and
  defaults. Defaults are evaluated at each call, so `def f(x=[])` gets a fresh list every time.
  A comprehension in a default keeps its loop variables to itself. In a call of a `def`, named
  arguments are evaluated in the order of the parameters, not in the order you write them.
  Names assigned in a function are local unless declared `global`. Recursion works (depth 200).
- Functions are values: `f = add`, `[abs, len]`, `{"+": lambda a, b: a + b}`, `g(f)`. Builtins
  are too (`key=len`), except `halt`, `help`, `clear`, `ref`, `breakpoint`, `wait` and the `wait_*`
  and `on_*` calls. Put those in a lambda: `lambda: halt()`. `lambda a, b: expr` makes an unnamed
  function (without default arguments). Calling a function value takes positional arguments only,
  though the defaults of a `def` still apply.
- A lambda inside a `def` keeps a copy of the function's local variables that it uses, taken when
  the lambda is made. Globals are read live, so a top-level `fact = lambda n: ... fact(n - 1)`
  recurses. The copy has two effects. Inside a `def`, `[lambda: i for i in range(3)]` gives
  functions that return 0, 1 and 2 (at the top level `i` is a global, so all three return 2). And a
  lambda can't call itself through a local name: `f = lambda n: f(n - 1)` inside a `def` stops with
  "'f' had no value yet when this lambda was made". Use a `def` for that.
- Expressions: `+ - * / // % **`, `& | ^ ~ << >>`, comparisons including chains (`0 < x < 10`),
  `in`, `not in`, `is`, `is not`, `and`/`or` (return an operand), `not`, `x if c else y`,
  indexing `a[i]` (negative is fine), slicing `a[lo:hi:step]`, list/dict/set comprehensions
  (`[x*x for x in xs if x > 0]`, nested `for` allowed, and the loop variable is not local to the
  comprehension), and method calls such as `xs.append(1)`.
- Shift counts must be 0 to 31, so `1 << 32` is an error.
- Reading a variable before anything was assigned to it is a runtime error.
- Unlike in Python, builtin names such as `sum`, `max`, `list` or `tick` can't be used for your own
  variables, functions or parameters. Names that were added later still can: `ref`, `breakpoint`,
  `random`, `quality_of`, `unhook`, `display`, `wait_lte`, `wait_gte` and the `on_*` names. Two functions
  can't have the same name, and a parameter or variable can't have the name of one of the program's
  functions.

## 4. Builtins

`print(*args, sep=" ", end="\n")`, `len`, `range`, `abs`, `min`/`max` (args or iterable, `key=`, `default=`), `sum`,
`sorted(it, key=, reverse=)`, `reversed`, `enumerate(it, start=)`, `zip`, `any`, `all`, `list`, `tuple`,
`dict` (also `dict(a=1)`, `dict(pairs)`, `dict(input.red)`), `set`, `str`, `repr`, `int`, `float`,
`bool`, `round(x[, n])` (half to even, on the exact value as in Python: `round(2.675, 2)` is `2.67`), `divmod`, `pow`, `type` (returns the name as a string),
`format(x[, spec])`, `tick()`, `wait([n])` (n is 1 or more, and 1 if left out), the `random` module
(`random.randint` and friends, see below), the event waits in 6.1, the event handlers in 6.2
(`on_gt(...)`, `unhook(h)` and friends), `halt()`, `clear(x)`, `cls()` (clears the console),
`help([name])`, `quality_of(sig)` (see 5.2), `ref(x)` (see 5.3), `breakpoint()` (see 6.3) and
`display(*args, sep=" ", world=True, tag=False)`.

`display(...)` shows a text above the processor in the game while Alt-mode is on, for example
`display(f"Accumulator: {input.A}%")`. It joins its arguments like `print`. Each call replaces the
text before it, and `display()` or an empty text takes it away. The text is always one line: a `\n` in
it shows as ` | `. It is cut to 200 characters (letters outside ASCII count as 2 or more, and the
brackets of icons count too). Like the outputs, the text stays when the program ends, pauses or fails,
and is kept in the save. Stop, Reset and running other code take it away. Every player who can see the
processor sees the text. In the console, `display()` changes the text too, also when the processor has
no program. A program can still use `display` as its own name, and a library program called `display`
can still be imported.

A signal name in brackets is drawn as its icon: `display(f"[iron-plate]: {input['iron-plate']}")`. It
takes the names of 5.1, such as `[water]`, `[signal-A]` or `[recipe:iron-gear-wheel]`, but not the
short names of one letter or digit, so that `display([5])` shows `[5]`. The game's own rich text tags,
such as `[item=iron-plate]` and `[color=red]`, work as well. Other text in brackets shows as typed.

The text has the same size on the screen at every zoom and grows with your interface scale, like the
game's own floating texts.

`tag=True` also shows the text on the map, as a map tag that your force sees. The Tags button of the map
view turns all map tags off or on. `world=False` leaves out the text above the processor, so
`display("Low power", tag=True, world=False)` shows it on the map only. Each call sets both: after a
`display("OK")` the tag is gone. If you edit or delete the tag, the next new text puts it back. Where the
map isn't charted yet, the tag comes when it is.

Format specs (f-strings, `format`, `str.format`) follow Python's mini-language:
`[[fill]align][sign][#][0][width][,|_][.precision][type]`, align `< > ^ =`, sign `+ - space`,
types `d n b o x X c` for ints, `f F e E g G %` for numbers, `s` for anything (precision truncates).
The width can be at most 200 and the precision at most 50. A `0` before the width fills numbers with
zeros and text with spaces: `format('ab', '04')` is `'ab  '` (Python 3.10 and later give `'ab00'`).

`enumerate`, `zip`, `reversed` and `dict.keys/values/items` return lists, not lazy views.

`math`: `sqrt sin cos tan asin acos atan atan2 exp log(x[, base]) log2 log10 fabs hypot degrees
radians isnan isinf isclose gcd`, plus `floor ceil trunc`, which return ints. Constants: `pi e tau inf
nan`. The functions take no keyword arguments. You don't need to `import` it.

Methods (they take the arguments Python takes, and wrong ones are an error):
- list: `append(x) extend(it) insert(i, x) pop([i]) remove(x) index(x[, start[, end]]) count(x)
  sort(key=, reverse=) reverse() clear() copy()`
- tuple: `index(x[, start[, end]]) count(x)`
- dict: `get(k[, default]) keys() values() items() pop(k[, default]) setdefault(k[, default])
  update([d], name=value ...) clear() copy()`, operator `|`. As in Python, `default` has no keyword
  form.
- set: `add(x) remove(x) discard(x) pop() clear() copy()`, `union intersection difference` with any
  number of collections, operators `| & - ^ < > <= >=`
- str: `upper() lower() strip([chars]) split(sep=None, maxsplit=-1) join(it)
  find index count startswith endswith` (all `(text[, start[, end]])`, and `startswith` and
  `endswith` also take a tuple of texts), `replace(old, new, count=-1)`, `format` (`{}`, `{0}`,
  `{name}`, `{!r}`, `{:spec}`, but no nested specs or attribute/index fields)
- signals: `items() keys() values() get(name[, default]) quality([op, ]name)`

`random` works like Python's module, and you don't need to import it. It has `random.randint(a, b)`
(both ends included), `random.random()` in [0, 1), `random.uniform(a, b)`, `random.choice(seq)`,
`random.shuffle(list)` (in place) and `random.seed(n)`.

Each processor has its own xorshift32 stream. Its state is a plain number kept with the program's
state, so it is the same on every multiplayer client and survives save/load. If you don't seed it,
it is seeded from the tick of the first draw and the processor's unit number. `random.seed(n)` makes
the numbers repeat exactly (n must be a finite number), and `random.seed()` goes back to the tick-based seed. A program can still
use `random` as its own variable name, but that hides the module.

## 5. Circuit API

### 5.1 Single signals

| Expression | Meaning |
|---|---|
| `input.red["iron-plate"]` | value of a signal on the red input wire |
| `input.green["iron-plate"]` | value on the green input wire |
| `input["iron-plate"]` | red + green (what a vanilla combinator sees) |
| `output["iron-plate"] = 5` | set an output signal on both output wires (`= 0` removes it) |
| `output.red.A = 5`, `output.green.A = 5` | set it on one output wire only |
| `output.set("E", 1)`, `output.red.set(name, v)` | the same write as an expression that returns `None`, for use in a lambda: `on_lt("A", 25, lambda: output.set("E", 1))` |
| `output.set(pair)`, `output.red.set(pair)` | the same with one `(name, value)` pair (a tuple or list), as from a wait or `min`/`max` of a wire: `output.set(max(input, key=lambda p: p[1]))`. Anything else, such as the `None` of a wait that timed out, stops the program with an error |
| `output["iron-plate"]` | read back the current output value (`output.X` reads the red side) |
| `input.A`, `output.red.X`, `input.0` ... | shorthand for virtual `signal-A`, `signal-X`, `signal-0`, etc. |
| `input[name]`, `output[name] = v` | `name` can be any string expression (checked at runtime) |

Signal names look like `"[type:]name[@quality]"`, where type is one of `item fluid virtual entity
recipe space-location asteroid-chunk quality`. Without a type, the first match in that order wins
(`"stone-furnace"` is the item). A single capital letter or digit is the virtual signal, as in `input.A`:
`"E"` is `"signal-E"`. Literal names are checked at compile time. `input.red` and
`input.green` always mean the wire. For the virtual signals with those names, use
`input["signal-red"]`. Wildcards such as `signal-each` are not supported.

### 5.2 Whole wires

`input`, `input.red`, `input.green`, `output`, `output.red` and `output.green` without a signal
give a `signals` value. Operations on a whole set cost a few steps plus a little per signal:

```python
output = input                          # pass everything through, on both wires
output = input.red - input.green        # per-signal difference (+ and - between sets)
output = input * 2                      # * / // % ** & | ^ << >> with a number (2 * input works too)
output.red = input.green                # swap wires
output += input.red
output.green = {"iron-plate": 10, "signal-A": 1}   # a dict of name -> number also works
clear(output.red)                       # clear(output) / clear(output.green)
```

Iterating a wire gives `(name, value)` pairs in a stable order (by type, then name, see section 1),
so `for sig, value in input.red:` works directly. `name` is the shortest string that names
the signal again (`"iron-plate"`, `"signal-A"`, `"water"`, `"recipe:iron-plate"`,
`"iron-plate@rare"`), so `output[sig] = value` gives back the same signal. You can also use
`len(input)`, `"iron-plate" in input.red`, `input.red.items()/keys()/values()/get(name, 0)`,
`dict(input.red)`, and `x = input.red` (which takes a snapshot). A snapshot, and any other `signals`
value such as `input * 2`, reads like the wire: `x.A`, `x["iron-plate"]`. It has no wires, so
`x.red` and `x.green` are errors (use `x["signal-red"]` for the virtual signal).

`w.quality(name)` gives the signals of a whole wire with that quality, and `w.quality(op, name)`
compares qualities, with `op` one of `==`, `!=`, `<`, `<=`, `>`, `>=`. The result is a snapshot,
like `x = input.red`, so it works with everything above, and it costs a few steps plus a little per
signal:

```python
output = input.red.quality("rare")          # exactly rare
output = input.red.quality(">=", "rare")    # rare, epic and legendary
output = input.quality("<", "epic")         # both wires, below epic
```

Qualities are ordered by the `level` of the game's quality prototypes, so qualities added by other
mods fit in. A signal without `@quality` is `normal`. A quality name written as a literal is checked
when the program compiles, like a signal name. A name built at runtime is checked when it runs.

`quality_of(sig)` gives the quality of a signal name as a string: `quality_of("iron-plate@rare")` is
`"rare"`, and `quality_of("iron-plate")` is `"normal"`. Signal names stay plain strings, so this
works on names from a wire and on names you build yourself. A program that already uses
`quality_of` as its own name keeps that meaning.

### 5.3 References: ref()

`input.red.A` and `input.red` are read where they are written: passing `input.red.A` to a function
passes its value at that moment, and `x = input.red` takes a snapshot. `ref()` makes a reference
instead, which can be stored and passed around and reads its wire or signal each time it is used.

```python
def low(sig, v):
    print(sig, "is low")

def watch(s, f):
    on_lt(s, 10, f)                 # s is a live signal: the handler watches it

watch(ref(input.red.A), low)
watch(ref(input.green.B), low)

def drive(src, dst):
    dst.A = src.A * 2               # dst.A = ... writes the output
    dst["iron-plate"] = src["iron-plate"]

drive(ref(input.red), ref(output.green))
```

- `ref(input)`, `ref(input.red)`, `ref(input.green)` and the same for `output` make a wire
  reference. `ref(input.red.A)`, `ref(input.red["iron-plate"])` and `ref(input.red[name])` make a
  signal reference. The name is checked when the reference is made.
- On a wire reference `w`, `w.A`, `w.0` and `w["iron-plate"]` give a signal reference, with the
  same names as `input.A`, `input.0` and `input["iron-plate"]`. On a reference to both wires, `w.red` and `w.green`
  give the one wire, so `ref(input).red.A` is `ref(input.red.A)`.
- A signal reference acts as its current value in arithmetic, comparisons, `if` and `while`, as an
  index, and as an argument of a builtin: `s + 1`, `s > 5`, `abs(s)`, `print(s)`, `f"{s}"`. On an
  output it reads the value the program wrote (the red side for `output`). Storing it keeps the
  reference: `x = s` and `return w.A` stay live, so use `int(s)` (or `+s`) for the value at that
  moment. A reference can't be a dict key or set item.
- A wire reference acts as the whole wire where a `signals` value is used: `for sig, v in w`,
  `len(w)`, `"A" in w`, `dict(w)`, `w.items()`, `w * 2`, `print(w)`, `output = w`.
- Writes work through output references only: `w.A = 1`, `w["A"] = 1`, `w.A += 1`,
  `w.set("A", 1)`, `w.set(pair)`, `w.red = {...}` (on `ref(output)`), `clear(w)`, and `s.set(1)` on a signal
  reference. On an input reference they stop the program with an error.
- The waits and handlers take signal references as signals and wire references as the wire:
  `on_lt(s, 10, f)`, `wait_change(w)`, `wait_gt("A", 5, w)`, `wait_any(w.A, w.B)`,
  `on_change(w, f)`, or `wire=w`. A signal reference picks the wire, like `input.red.A`,
  and every signal of one call must be on the same wire. `input` as the wire means both wires, so
  `wait_lt(ref(input.red.A), 5, input)` is an error. Leave `input` out. They watch input references
  only. A reference used as the value to compare with (`wait_gt(s, t)`) is read once, when the call
  is made.
- `type()` gives `'wire_ref'` or `'signal_ref'`, and `repr()` shows the reference, such as
  `ref(input.red.A)`. Lists show the references they hold the same way.

References are plain values, so they survive save/load. Reading one costs what reading the wire or
signal directly costs, and programs that don't call `ref()` don't pay anything for them.

## 6. Timing and tick semantics

- Each processor runs at most N steps per tick, set by the `macroprocessor-instructions-per-tick`
  map setting (default 32). A step is one bytecode instruction, and a line is usually a few.
  The compiler joins some of them (see 7), so a later version can need fewer steps for the same program.
  Operations on collections also charge about one step per 4 elements they touch (sorting charges
  one per element), so big data work is spread over several ticks instead of stalling the game.
  When the budget runs out, the program continues from the same place on the next tick.
- `wait(n)` yields right away and resumes `n` ticks later. `wait()` resumes next tick.
- Event waits yield until something happens on the input. The engine checks them once per tick,
  before the program would run. Most checks cost no steps. The ones that read the whole wire pay
  for it (see 6.1).
- Inputs show the network as it was on the previous tick, like any combinator.
- Outputs are buffered and sent to the hidden output combinators (one per output wire) once, at
  the end of the processor's turn. They appear on the network the following tick. Writing outputs
  costs 1 step per 16 output signals (red and green together) out of the next tick's budget, so
  fewer than 16 are free. This also counts when `output = ...` sets the same values again.
- Reaching the end of the program ends it, like `halt()`, unless event handlers are installed (see
  6.2). Outputs keep their values.
- An unpowered or frozen processor doesn't run, but its state is kept, and it goes on from there
  when power or heat returns. Ticks still count in the meantime: a `wait(n)` or a timeout can be
  over when it runs again. With Space Age it needs heat on Aquilo, like the other
  combinators (50 kW), and freezes without a heat pipe nearby. A runtime error halts the program and
  shows the message, with the line (and function), in the editor.

```python
# Keep 200 to 400 iron plates in a chest.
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

`wait_until(f, timeout=None)` calls `f()` right away, then once per tick until it returns something
truthy, and returns that value (or `None` on timeout). For example:
`wait_until(lambda: input.A > 5 and input.B == 0)`. `timeout=` must be written by name.

`f()` runs every tick for the whole wait, and its steps come out of the processor's per-tick budget
like any other code, so keep it short. A short lambda costs a few steps a tick. One that loops over
a wire pays for that loop every tick, and one that needs more than a tick's budget is checked less
often. The waits below are checked by the engine and cost no steps, so use them when one signal or
"any change" is enough, and keep `wait_until` for combined conditions. The timeout holds even if
`f()` is still running when it passes (because it is long, or is itself waiting). In that case the
call is dropped and `wait_until` returns `None`.

The engine also checks a `wait_until` whose function is a lambda on the same line that compares one
input signal with a whole number, such as `wait_until(lambda: input.A > 5)` or
`wait_until(lambda: not input.A)`. Then waiting costs no steps. The lambda has to be written in the call,
the result must not be used, and a `timeout=` has to be a number, `None` or a variable.

Most engine-checked waits below cost no steps while waiting. `wait_change` reads the whole wire
each tick and pays 1 step per 4 signals out of that tick's budget (others that read the whole wire
are listed under "Choosing a wait" below). On a wire
with more than 4 × (steps per tick) signals, it checks less often than every tick.

Each wait takes an optional `timeout=` in ticks and returns `None` when it runs out. For every wait,
including `wait_until`, `timeout=0` checks once and, if nothing holds, returns `None` right away
without yielding. `wire=` (or a trailing positional `input`, `input.red` or `input.green`) picks the
wire. The default is `input` (red + green). A signal is either a name string (`"iron-plate"`, `"A"`,
which can be computed at run time) or a signal such as `input.red.A`, which also picks
the wire. A `ref()` to a signal or a wire works there too, and is the way to pass one to a function
(see 5.3).

| Call | Fires when | Returns |
|---|---|---|
| `wait_change()` | any signal on the wire changes | list of `(sig, v)` for every changed signal, sorted |
| `wait_signal(sig)` | that signal's value changes (to anything, including 0) | `(sig, v)` |
| `wait_lt(sig, x)` / `wait_gt` / `wait_lte` / `wait_gte` / `wait_eq` / `wait_neq` | the value is `<` / `>` / `<=` / `>=` / `==` / `!=` x | `(sig, v)` |
| `wait_any(sig, ...)` | any of them is non-zero (first in argument order wins). A list or tuple of names counts as its names, so `wait_any(["A", "B"])` is `wait_any("A", "B")` | `(sig, v)` |
| `wait_power()` | the processor has full power (not in a brownout) | `True` |
| `wait_empty()` | the wire has no signals (on both wires: every red + green sum is 0) | `True` |
| `wait_nonempty()` | the wire has at least one signal | list of `(sig, v)` on the wire, sorted |

Thresholds, `wait_any`, `wait_power`, `wait_empty` and `wait_nonempty` return at once, without
yielding, if they already hold. `wait_empty` and `wait_nonempty` are cheap while waiting (they
only look for one signal, so they cost 1 step per 16 signals on the wire), so use them rather
than `wait_eq(EVERY_SIGNAL, 0)` or `wait_neq(ANY_SIGNAL, 0)`. `wait_change` and `wait_signal` compare against the values at the moment
of the call.

`ANY_SIGNAL`, used in place of a signal, checks every signal on the wire. The vanilla Anything
signal (`"signal-anything"`) works too. `wait_neq(ANY_SIGNAL, 0, input.red)` fires as soon as
anything is on the red wire, `wait_gt(ANY_SIGNAL, 100)` fires when any signal goes over 100,
`wait_signal(ANY_SIGNAL)` fires when any signal changes, and `wait_any(ANY_SIGNAL)` works like
`wait_neq(ANY_SIGNAL, 0)`. Only signals present on the wire (non-zero) count, so
`wait_eq(ANY_SIGNAL, 0)` is an error. When several match, it returns the first in iteration order
(type, then name, as in `for sig, v in input`). Like `wait_change`, an `ANY_SIGNAL` wait reads the
whole wire each tick and pays 1 step per 4 signals. `ANY_SIGNAL` only means something in these waits
(`input[ANY_SIGNAL]` and `output[ANY_SIGNAL] = 1` are errors).

`EVERY_SIGNAL` (or `"signal-everything"`) works with `wait_lt`, `wait_gt`, `wait_lte`,
`wait_gte`, `wait_eq` and `wait_neq`. It fires when every signal on the wire passes the comparison,
for example `wait_gt(EVERY_SIGNAL, 0, input.red)`. Like vanilla Everything, it is true on an empty wire, so
`wait_eq(EVERY_SIGNAL, 0)` waits for the wire to be empty. It returns the whole wire as a list of
`(sig, v)` in iteration order. For an empty wire that is `[]`, which is falsy, so check for a timeout
with `is None`. It costs the same as `ANY_SIGNAL`. `sig` in the result is the short name that
`print(input)` uses (`'iron-plate'`, `'signal-A'`).

To wait for a rising edge, use `wait_eq(s, 0)` and then `wait_neq(s, 0)`.

Choosing a wait: while waiting, the single-signal waits (`wait_signal`, `wait_lt` / `gt` / `lte` /
`gte` / `eq` / `neq`, and `wait_any` with named signals) and `wait_power` cost 0 steps. `wait_empty` and
`wait_nonempty` cost 1 step per 16 signals on the wire. When `wait_nonempty` ends, it costs 1 step per 4
signals more, once. `wait_change`, `ANY_SIGNAL` and
`EVERY_SIGNAL` read the whole wire, which costs 1 step per 4 signals a tick from that tick's budget.
`wait_until(f)` costs all of `f()` every tick, and a `while` loop with `wait()` costs its whole
body every tick. Often several of these can express the same condition, for example `wait_nonempty()`, `wait_neq(ANY_SIGNAL, 0)` and
`wait_until(lambda: len(input) > 0)`. Pick the most specific one, since it is the cheapest, and use
`wait_until` only for conditions the others can't express.

```python
r = wait_gt("iron-plate", 100, timeout=600)
if r is None:
    print("no plates after 10 s")
else:
    sig, v = r
    print(f"{sig} reached {v}")
```

The editor numbers its lines. When the program is paused, or has stopped on an error or a compile
error, its line number is marked with a ▶ (yellow for paused, red for an error), as long as the editor
still shows the code that ran. The code box grows with the text and the editor scrolls around it,
so the numbers and the code always scroll together. After an edit it scrolls to the edited line.
Factorio doesn't tell mods where the caret is, so moving the caret past the edge with the arrow
keys doesn't scroll. Use the mouse wheel or the scroll bar.

### 6.2 Event handlers

An event handler is a function the engine calls when something happens on the input, while the
rest of the program keeps doing its own work. Each `on_*` call takes the same arguments as the
matching wait in 6.1, without `timeout=`, followed by the handler:

```python
def low(sig, v):
    output.R = 200 - v              # top up the chest

def high(sig, v):
    output.R = 0

on_lt("iron-plate", 100, low)
on_gt("iron-plate", 400, high)
on_change(input.red, print)         # log every change on the red wire
```

| Call | Fires when | Handler is called with |
|---|---|---|
| `on_change(f)` | any signal on the wire changes | `f(changes)`, a sorted list of `(sig, v)` |
| `on_signal(sig, f)` | that signal's value changes | `f(sig, v)` |
| `on_lt(sig, x, f)` / `on_gt` / `on_lte` / `on_gte` / `on_eq` / `on_neq` | the value becomes `<` / `>` / `<=` / `>=` / `==` / `!=` x | `f(sig, v)` |
| `on_any(sig, ..., f)` | one of them becomes non-zero (none was) | `f(sig, v)` of the first non-zero one |
| `on_power(f)` | full power returns after a brownout or a blackout, or the processor thaws with full power (not at install) | `f()` |
| `on_empty(f)` | the wire becomes empty | `f()` |
| `on_nonempty(f)` | the wire gets its first signal | `f(signals)`, a sorted list of `(sig, v)` |
| `on_timer(n, f)` | every `n` ticks, the first time `n` ticks after the call | `f()` |

- **The handler** is a `def`, a `lambda` or a builtin (`on_change(print)`), but not `halt` or the
  others listed in section 3, which need a lambda: `on_gt("A", 25, lambda: halt())`. A handler that
  takes no parameters is called with none, so `on_gt("A", 25, lambda: print("A is high"))` works,
  and so do the builtins that take none (`tick`, `cls`). Otherwise the arguments must fit, or the
  program stops with an error when the handler is first called.
- **The handler's own handle.** A handler with one parameter more than its event passes gets its
  handle (see below) as the last argument: `f(sig, v, h)`, `f(signals, h)` for `on_change`,
  `on_nonempty` and `EVERY_SIGNAL`, and `f(h)` for `on_power`, `on_empty` and `on_timer`. This also applies to
  a `def` whose extra parameter has a default. Builtin handlers never get it.
- **Writing outputs from a lambda.** A lambda holds an expression, not an assignment, so use
  `output.set(sig, v)` (or `output.red.set` / `output.green.set`, see 5.1):
  `on_lt("A", 25, lambda: output.set("E", 1))`. A `def` can use `output.E = 1` as usual.
- **`sig`** is the name `print(input)` shows, so a letter signal arrives as `"signal-A"`. Wherever
  a signal name is taken (`output.set`, `input[...]`, the waits and handlers), `"A"` and
  `"signal-A"` both work, but to compare `sig` with a name, use the long one: `sig == "signal-A"`.
- **The wire** is picked as in the waits: `wire=`, a signal such as `input.red.A` or a `ref()`, or
  `input`, `input.red` or `input.green` just before the handler (`on_change(input.red, f)`).
  The default is `input` (red + green). `on_power` and `on_timer` take no wire, and neither does `wait_power`.
  `ANY_SIGNAL` and `EVERY_SIGNAL` work as in the waits. `on_gt(EVERY_SIGNAL, 0, f)` calls
  `f(signals)` with the whole wire, like `wait_gt(EVERY_SIGNAL, 0)` returns it.
- **The handle.** `on_*()` returns a handle (an int). `unhook(h)` removes that handler and returns
  `True`, or `False` if it was already removed. `unhook()` removes every handler. A handler can
  remove itself, which makes a one-shot:

  ```python
  def once(sig, v, h):
      print("A went over 25")
      unhook(h)
  on_gt("A", 25, once)
  ```
- **Edge-triggered.** A condition handler (`on_lt`/`gt`/`lte`/`gte`/`eq`/`neq`, `on_any`, `on_power`,
  `on_empty`, `on_nonempty`) fires when its condition becomes true, once, and not again until the
  condition has been false at a check. If the condition already holds when the handler is installed,
  it fires at the first check, except `on_power`, which only fires when power comes back. `on_change` and `on_signal` fire on every change, compared with the
  values when they last fired (or were installed).
- **Timers.** `on_timer(n, f)` needs `n >= 1` and rounds it down, like `wait(n)`. It keeps its beat:
  the time `f` takes doesn't move the next call. When calls are late, because the program is busy
  or has no power, they become one call, and the next one is on time again. Pausing the processor
  pauses its timers too. `on_timer` came after 1.4.0, so a program may still use the name for its
  own things.
- **When handlers run.** The engine checks every handler once per tick, at the start of the
  processor's turn, before the main program. Handlers that fire in the same tick are queued in the
  order they were installed, and the queue is run in order. Handler calls only run while the main
  program is waiting (in `wait()`, an event wait or between `wait_until` checks) or has reached its
  end. A main program in the middle of a long computation finishes it first, up to its next wait, so a
  handler never cuts into a statement of the main program. (A wait inside an expression, like
  `x = x + wait_gt("A", 0)[1]`, is the one place where a handler runs between parts of a statement.
  `x` was read before the wait, so a handler that changes `x` there is overwritten.)
- **The main program resumes** once the queue is empty, in the same tick if steps are left. Its own
  wait is checked then, with the same inputs as at the start of the tick. Time spent in handlers
  counts towards its `wait(n)` and `timeout=`.
- **One call at a time.** A handler isn't checked while its call is queued or running. It never runs
  twice at once, and the queue holds at most one call per handler. An edge that comes and goes
  during that time is missed. Changes made during that time are reported by `on_change` and
  `on_signal` at their next check.
- **Handlers can't wait.** Everything else works in a handler: printing, writing outputs, setting
  globals (with `global` in a `def`), calling functions, installing and removing handlers, and
  `halt()`. A `wait()`, event wait or `wait_until()` in a handler, or in a function it calls, stops
  the program with an error.
- **Cost.** Handler code spends the processor's steps per tick, like any other code. A handler that
  runs out of steps continues on the next tick, and the main program waits for it. The checks cost what
  the matching waits cost while waiting (see "Choosing a wait" in 6.1): 0 steps for one named
  signal, `on_power` and `on_timer`, 1 step per 16 signals for `on_empty` and `on_nonempty`, and 1 step per 4
  signals for `on_change`, `ANY_SIGNAL` and `EVERY_SIGNAL`. `on_nonempty` costs 1 step per 4 signals more
  in the check that calls its function. If one check of all handlers costs all the
  steps of a tick or more, the program gets one or two ticks for itself before the next check. A change that
  comes and goes in that time is missed. In game time, a one-signal handler costs
  one circuit read per tick. A processor with an input wire already makes four (for the run, pause,
  stop and reset signals). A processor can have up to 100 handlers.
- **Errors.** An error in a handler stops the program like any runtime error, showing the
  handler's line and function.
- **The end of the program.** A program that reaches its end with handlers installed keeps running,
  the console says "end of program, waiting for events", and its handlers keep firing. It finishes
  when the last handler is removed. `halt()` ends the program and its handlers at once, from the
  main program or from a handler.
- **Run, pause, stop and reset** act on the whole program. Pause stops the checks and the calls,
  and a handler call in progress freezes where it is. After a pause, a condition that became true
  fires at the next check, and `on_change` reports what changed. Stop and reset remove all handlers,
  since the program starts again from the top and installs them again. A program waiting for events
  counts as running, so run does nothing to it.
- **Save/load.** The handlers, the queue and a handler call in progress are part of the program's
  state, and a loaded save continues with them. After a mod update that changes the compiled
  program, a running program restarts from the top and installs its handlers again, and any other is
  stopped (see 7).
- **Debugging.** Step and breakpoints work inside handlers, and the Debug pane shows a handler call
  like any other function call.
- **The console** can't install handlers (`on_*()` there is an error), since the console's line ends
  right away. `unhook(h)` and `unhook()` typed in the console remove the running program's
  handlers. If the program had reached its end, it then finishes.
- **Names.** A program can still use `unhook`, `wait_lte`, `wait_gte` and the `on_*` names for its own
  variables, functions and parameters (programs written before these existed keep working). Its own
  name then hides the builtin: a `def`, a parameter or a local hides it everywhere it is visible. A global variable
  called `unhook` hides it only once it has been assigned (in a library program too), but one called `on_gt` (say) hides
  `on_gt()` in the whole program, since the wait and `on_*` calls are compiled specially. A library
  program called `wait_lte`, `wait_gte`, `on_lte`, `on_gte` or `on_timer` can still be imported, and hides the
  builtin in the program that imports it. A program's own name never hides the builtin in the library
  programs it imports (6.5).

### 6.3 Circuit control

The editor has Run, Pause, Stop and Reset buttons (with the same ▶ ❚❚ ■ ↻ symbols as the signals),
and the mod adds four signals of the same names (Macroprocessor run, pause, stop and reset, in the
Signals tab). They work like a media player. On the input wires, each signal acts on the tick it
turns non-zero. Keeping it on does nothing more, so the editor's buttons still work while one is
on. A signal that is already on the wire when the processor is built, placed from a blueprint,
cloned or brought back by undo doesn't count, and neither does one from a combinator built in the
same tick. It has to turn off and on again.

- run: a paused program continues where it was. A stopped, finished or failed program starts from
  the top. It does nothing if the program is running. The Run button also starts from the top when
  the code in the editor was changed.
- pause: freezes the program where it is, with its variables and outputs as they are. Time spent
  paused doesn't count towards `wait(n)` or any `timeout=`: a `wait(600)` paused halfway still has
  300 ticks to go when it runs again. Event waits are checked again once it runs (a `wait_change`
  sees changes made during the pause). Pausing a program that isn't running does nothing.
- stop: ends the program, rewinds it to the top and clears its outputs. This includes outputs left
  set by a finished or failed program. Run then starts it from the top.
- reset: stop, then run. The program restarts from the top with variables and outputs cleared, even
  if it is running or paused.

The editor also has a Step button (there is no Step signal). On a paused program it runs up to the
next source line, into a function call if the line calls one, and pauses there. Stepping over a
`wait()` takes as long as the wait. A running program pauses, and a stopped, finished or failed
program, or edited code, starts paused at its first line.

Clicking a line number sets a breakpoint (a red dot), and clicking it again clears it. The program
pauses just before it runs a line with a breakpoint, and the console says so. `breakpoint()` in the
code pauses there too (it does nothing in the console). Breakpoints belong to the processor and are
kept in the save. They move with their lines as you edit, a line you delete loses its breakpoint
(Undo brings it back),
and loading another program into the editor or pasting one onto the processor clears them. If you load the
program again before you close the editor, its breakpoints are back. A breakpoint is checked when the program moves
onto its line, so a loop that stays on one line (`while x < 10: x += 1`) stops there only once.

When a program stops on an error or a failed `assert`, the players of its force get an alert, like a
programmable speaker's. For an error it has the message. For an `assert` it only says that one failed,
and the editor's status shows the message and the line, such as `line 3 of alarms` in an imported
program. Clicking the alert shows the processor on the map. Each player can turn these alerts off with
the Alerts for failed programs setting. A sound plays with an alert, at most once a second. The Sound
for failed programs setting turns off only the sound. A compile error gives no alert.

The Debug pane on the right of the editor shows the live input and output signals as tiles in
their wire's colour, with the value in the corner and the name as the tooltip. While the program is paused or stopped on an error it also shows its variables
(globals, plus the locals of each function call in progress), read-only. Its Cost section shows the
program steps the processor runs per tick (out of the Instructions per tick setting) and the script
time it takes per tick, averaged over the last second while the editor is open, and the memory it
uses, as a percentage of the most it can hold (see the size limits in section 1). Point at a row to see what it
means, and at Memory for the number of items. Last, Owner names the player whose own programs
the program's plain imports come from (6.5), or says "(none yet)".

The `/macroprocessor-stats [ticks]` chat command times the processors of your force for 300 ticks
(or the given number, up to 18000) and lists the ten that run the most steps, with their time per tick
and a map link. Admins see the processors of all forces. The times are measured on your computer and differ between players, so the list is ranked by
steps.

The buttons grey out when they would do nothing: Run while the editor's code is already running,
Pause unless the program is running, and Stop once it is stopped.

If several turn on in the same tick, only the strongest acts: reset, then stop, then pause, then
run. They are handled before the program runs that tick. The signals act on the last program that
was run (text still being edited is kept as a draft), while the buttons use the editor's text. Whole-wire reads (`input`,
`for s, v in input`, `wait_change`) leave them out, but reading one by name still works.

### 6.4 Program library

The Library sidebar, always shown on the left of the editor, keeps named programs in the map's
save. It has these sections:

- **Your own programs** (top, the untitled list under the +, copy, rename, delete and share buttons).
  Only you see them, on any force.
- **Shared library**: programs shared by every player on the same force. Teammates see and
  can change them, and other forces don't see them. The map setting "Only admins change the Shared
  library" (off by default) lets only admins save, deploy, share or delete programs there. Everyone
  can still load and import them.
- **Library mods**: the programs of all your library mods, by the name that imports them, such as
  `std.network`. They come with the mods, so they are the same in every save, and nobody can change them.
  Without such a mod there is no section.
- **My blueprints** (bottom): your programs in the game's blueprint library, which you have in every save
  (see below).

Click a name in any list but My blueprints to load that program into the editor. It stays highlighted, and its
name shows in the "Program: name" line above the code, as "name (shared)" for a shared one and "name (std)"
for one of the library mod `std`, with a dot after the name while the editor text differs from the saved copy. The running program doesn't
change until you press Run. Short notes (saved, loaded, deleted, ...) show to the left of Undo and
fade after a few seconds.

- Save (to the right of that line) writes the editor text back to the loaded program, mine or
  shared, or asks for a name (a new program of your own) if none is loaded or you can't change it. Processors that
  import it keep the version they were compiled with.
- Save and deploy saves the same way, then updates every processor that imports the program (6.5). Nothing imports a
  program with a dot in its name: `std.network` always means the one of the library mod.
- + starts a new, empty program in the editor. The processor keeps running its program until you press
  Run. If the code in the editor isn't saved, it first asks if you want to save it.
- The copy button next to + saves the text in the editor under a new name in your own list. The program that
  was loaded stays as it was saved.
- The rename button renames the highlighted program in your own list.
- The share button moves the highlighted program from your own list to the Shared library. It
  refuses if the Shared library already has a program with that name.
- The copy button of the Shared library copies the highlighted program to your own list. Shift-click
  copies all of them. The shared ones stay as they are.
- The programs of library mods are read-only: you can read and run their code, but not type in it. When you run
  one, its imports work as in a program of your own: `from std import x` looks for your own program called `std`
  first (see 6.5). To change one,
  press the copy button of that section. It copies the highlighted program to your own list and opens the copy.
  Shift-click copies all programs of the same mod. If a processor has a changed or an older version of such a
  program, you can still edit it there, and Save asks for a name.
- The first two sections have their own delete button.

The number at the right of each row is how many processors on your force are running that program now,
either as their own program or because they import it, directly or through another program. It is
updated every second.

- A processor counts while its program is running or waiting, also without power. A paused, stopped,
  finished or failed one doesn't count.
- A processor that still runs an older version of a program, or a version edited in its editor, counts
  for the program too, until another one is loaded into its editor. The loaded one counts once you
  press Run.
- A processor built from a blueprint has no link to one of your own programs. It counts only while its
  program is exactly the saved one.

If you changed the code and close the editor (with Escape, E or the X) before you save it, a window asks
if you want to save it. Code that belongs to no library program counts as unsaved only until you run it.
The code of a program that you just deleted counts as unsaved only if you changed it.
Save writes it to the loaded program, or asks for a name if there is none or you can't change it. "Don't
save", or Escape again, closes the editor: the code still stays in that processor as a draft, and you see
it when you open the editor again. Cancel goes back to the editor. If you open another building or
window instead, the editor closes and the code stays as a draft too.

The same window comes up when you load another program over unsaved code. There, "Don't save" removes the
code from the editor, and Escape goes back to the editor. To get the code back, load its program again and
press Undo, or press + and then Undo if it has no name.

To take your own programs to other saves, press the book button next to **My blueprints**. It closes the
editor and puts a blueprint book with all of them in your hand. Drop the book into My blueprints in the
blueprint library. The list then shows these programs in every save. "new" means that you don't have the
program in this save. "newer" and "older" compare the blueprint with your own program: "newer" means that
only the blueprint has changed, and "older" that only your own program has. "differs" means that both have
changed, or that the mod can't tell.

- Click a program to copy it to your own list and load it. Your own programs that it imports are copied
  too, if you have none with these names. The copy button copies all programs. Your own program is
  replaced at once if the blueprint is newer, and otherwise only after a second click.
- A mod can't change My blueprints. After you change a program, press the book button again, drop the new
  book in and delete the old one. Programs that are only in My blueprints, or newer there, go into the new
  book too, so none is lost. If a program differs, the new book has your own, and a message in the chat
  names it. If both books are there, the newest one of each program counts.
- A program that you delete or rename in this save stays in My blueprints under its old name. To remove it
  there, delete its blueprint from the book.
- On a server, the game can take a moment to load your blueprints, and they appear in the list by themselves.
  The book button then asks for a second click. Don't delete the old book after that: the new one can lack
  programs.
- The names of the book and its blueprints don't matter, and neither does where they are in My blueprints.
  Each blueprint in the book is also a normal one: it builds a processor that runs the program.
- Shared programs aren't in the book. Copy them to your own list first. If you load a program that imports
  `shared.name` into the editor of another save, it needs that program in the Shared library there. A processor
  that you build from its blueprint doesn't, because the blueprint carries the text. A new book keeps the
  texts of imports that the save doesn't have.

Some actions ask you to repeat them. Saving a new program over a different one with the same name needs a
second Enter. Delete turns into a red "Delete?" button, and clicking that deletes the program.

Names can be up to 40 characters (letters such as `é` count as two or more), and each library (yours, or your force's shared one) can keep 500
programs. When forces merge, their shared libraries merge too. If a name clashes and the text
differs, the incoming program is kept as `name (2)`, shortened if needed to stay within 40
characters. A merge keeps every program, even past 500, and saving new ones then waits until some
are deleted. A player's own programs are removed with the player.

Maps from before players had their own programs had one library per force. It is the Shared library now, so
every program stays where the whole force can see it.

### 6.5 Imports

A program can use another library program by its name, in any of these ways:

```python
# use one of these
import hysteresis                  # one of your programs: hysteresis.setup(10, 20)
import shared.hysteresis           # the Shared library: shared.hysteresis.setup(10, 20)
import shared.hysteresis as h      # h.setup(10, 20)
from shared import hysteresis      # hysteresis.setup(10, 20)
import std.network                  # a library mod called std: std.network.send(...)
from std import network             # network.send(...)
from hysteresis import setup, update as upd
from shared.hysteresis import (low,  # parentheses let the list run over several lines
                               high)
```

- A plain name is one of the programs of the processor's owner: the player who first compiled a
  program on it (pressed Run, Step or Reset, or built it from a blueprint). A processor from an
  older version has no owner until a player presses Run, Step or Reset on it. After that, the owner
  changes only when you paste another processor's settings onto it (it takes that processor's
  owner), when you paste a blueprint with a different program over it (you become the owner, also if
  the program doesn't compile yet), or
  when the owner is removed from the map. Only the owner takes plain imports from their own
  programs. A teammate who edits the program and presses Run (or types in its console) gets only the
  plain imports the processor already carries, never their own programs or the owner's others, so
  the owner's programs stay private. Copy-paste and clones keep the original's owner, or its lack of
  one. The Debug pane names the owner, at the bottom. When the owner is removed from the map, the
  processor has no owner and keeps running the copies it carries. The next player to compile it
  becomes its owner. `shared.name` is always the force's Shared library. A program of each kind with
  the same name are two different modules, and one never stands in for the other. A program in the
  Shared library can only import shared programs and those of library mods, so it means the same to
  everyone.
- `std.name` is a program of the library mod that calls itself `std`, for everyone on the map. These
  programs can only import programs of library mods. If you have a program of your own called `std`, then
  `import std` and `from std import x` mean that one. Use `import std.x` or `from std.x import y` for the
  library mod. A processor that already imports from the library mod isn't affected, until you edit its
  code.
- When a library mod is updated, processors keep the version they carry, as with a program that was only
  saved: a processor takes the new one when you press Run on edited text. When the mod is removed, they
  still run, and only code that imports something they don't carry stops compiling.
- The name must be a library program whose name is a valid identifier (`hysteresis`, `my_lib`),
  and is matched exactly, capitals included. Programs with spaces in their names can't be imported.
  Neither can ones named like a keyword (section 2), such as `assert`, or your own programs called
  `math`, `random` or `shared`. The Library tells you when you save, rename or share one.
  `shared` alone isn't a module: write `shared.name`. In a program that doesn't import a shared
  program, `shared` is an ordinary name.
- Imports are resolved when the program is compiled. The imported code is copied into the program,
  so a processor never reads the library while it runs, and blueprints and copies carry everything
  they need.
- Each imported program is a module with its own names. Its top-level variables and functions are
  `hysteresis.name` to the importer, and they never clash with the importer's names or other
  modules' names. Code in a module sees its own names, its own imports and the builtins, never the
  importer's variables or functions. That includes builtins whose names a program may use for its own
  things: if the importer has its own `on_gt`, a module that calls `on_gt(...)` still gets the builtin.
  And the parameters and variables in a module's functions can have the names of the importer's functions. `input` and `output` are the processor's wires in every module.
- A module's top-level code runs once, at the place where the program first imports it, directly
  or through another module. Later imports of the same module only bind names.
- `from m import f` makes `f` another name for `m`'s function `f` (keyword arguments and defaults
  work). For a variable, `from m import x` copies its value at the import, as Python does. To
  share a variable that changes, read it as `m.x`. `m.x = v` assigns to the module's variable,
  inside a `def` too, without `global`.
- `import math` and `import random` are allowed and do nothing, since both are always available.
  `from m import *` isn't supported.
- `import` and `from` must be at the top level of the program, not inside a block or a `def`.
- Errors: a missing program, a name the module doesn't have, assigning to an imported module or
  function at the top level, and import cycles (`a -> b -> a`) are compile errors. An error inside a
  module is reported at the importing line, e.g. `2:1: in hysteresis, line 5:9: ...`. Runtime
  errors in module code say `line 5 of hysteresis`. Breakpoints and the current-line mark only
  apply to the program's own lines.
- The program and everything it imports count together toward the limits of 65,536 characters
  and 5,000 lines.

The processor keeps the text of every program it imported, and which player's programs its plain
imports came from. Whenever it compiles the same program again, it uses those copies: Run, Step
or Reset with unchanged text (by anyone), a circuit reset, a mod update, and a build from a
blueprint, copy-paste, undo or a clone, which carry the copies. So a processor moves to a newer
version of a module only when you press Run on edited text, or when the module is deployed. The
library is used only for an import the processor doesn't carry: shared names from the force's
Shared library, and plain names from the owner's programs when the owner presses the button or
pastes, or from the builder's for a new processor built from a blueprint (whoever placed the
ghost, for a robot), or from the player who pastes a blueprint over a processor. A circuit reset, a
mod update, a clone and a teammate use only the copies for plain names. Edited text takes each
module from the library (plain names from the owner's programs only when the owner pressed Run), and
falls back to the copy the processor had.

The copies travel with the program: blueprints, copy-paste and undo carry the full text of every
imported program, your own programs included. Your own list is private, but not secret: anyone
who gets a blueprint of your processor, or opens a processor that imports your programs, can read
what it imports. Each text is kept once per map however many processors import it.

Save only saves: processors that import the program keep running the version they were compiled
with. Save and deploy first checks that the program compiles (with your library), and refuses,
saving nothing, if it doesn't. It then compiles again every processor that imports it, directly or through
another module. For a shared program that is every such processor of the force. For one of your own
programs it is the processors on your force whose plain imports came from your programs. Other
players' and other forces' processors aren't affected. For each processor:

- If its bytecode and the parameters of its functions are unchanged (only comments or spacing changed, for
  example), it keeps running as it was.
- Otherwise it restarts from the top with the new code: running if it was running, paused at the
  top if it was paused, and stopped if it was stopped, finished or failed. Variables, waits and
  handlers start over.
- If it no longer compiles, it keeps running the previous version. Its console says why, and so does its
  status, until you press Run or Reset, or until a later deploy works for it. A mod update doesn't remove the
  note, because the processor still has the old version.

The compiler checks the arguments of a direct call, such as `m.f(1)`. It can't check a call through a variable,
such as `g = m.f` and then `g(1)`. If `f` needs another argument in the new version, that program restarts and
then stops with an error at the call.

Sharing a program moves it, so programs that imported it as `import name` keep running their
copy, but need `import shared.name` to compile again. Editing a library program doesn't affect a
processor that loaded that program's text into its editor. Only imports are linked.

## 7. Compilation and VM

The pipeline is all Lua 5.2, runs in the control stage, and is deterministic: lexer (INDENT/DEDENT)
-> recursive-descent parser (AST with line/col) -> compiler (scopes, slots, signal constants, flat
code with absolute jumps, with functions appended after the main program) -> optimizer -> VM.

Instructions are `{op, a, b, c, d}`, with a parallel `lines` array. The main groups are:

```
PUSH v  PUSH_NONE  POP  DUP  DUP2  SWAP  ROT3
LOAD_G/STORE_G/DEL_G slot   LOAD_L/STORE_L/DEL_L slot
BIN op  BIN_I op (augmented, in place)  UN op  CMP op  CMPK op (chains)  JMP  JZ  JZ_KEEP  JNZ_KEEP
BUILD_LIST/TUPLE/SET n  BUILD_DICT n  LIST_APPEND/SET_ADD/MAP_ADD depth (comprehensions)
GETITEM  SETITEM  DELITEM  SLICE  SETSLICE  UNPACK n  GETITER  FORITER exit
CALL builtin,argc,kwnames  CALLM method,argc,kwnames  CALLF fn,argc  RET
READ wire,sig  READ_DYN wire  OUT_READ sig,wire  OUT_READ_DYN wire  WRITE sig,wire  WRITE_DYN wire
VREAD wire  VWRITE wire  CLEAR_OUT wire  WAIT  WAIT_EV kind wire n  ON_EV kind wire n  HALT
SREF side,wire  REF  GETATTR name  SETATTR name   (references; WAIT_EV/ON_EV wire "dyn")
MKFUNC fi ncap  PUSH_FN name  LOAD_LN slot  CALLV argc  JSET target slot
KEYS_BEGIN  KEYS_NEXT target  KEYS_STORE  KEYS_END name kw  WU_BEGIN  WU_CALL  WU_TEST target
```

The optimizer (`script/optimizer.lua`) turns this plain code into code that does the same in fewer
steps. It works out constant ints and bools (`60 * 5`), leaves out tests and jumps that aren't needed,
tests a `while` again at the end of its loop, and lets the engine check simple `wait_until` calls
(6.1). It also joins instructions of the same line into these:

```
BINC op const  BINC_I op const  CMPC op const      (the right side is a constant)
JCMP target op when  JCMPC target op when const  JNZ target      (compare and jump)
INC_L/INC_G slot op const inplace      (x = x + 1, x += 1)      COPY wire,sig sig,wire      (output.A = input.B)
```

Errors keep their text and line, and breakpoints and Step stop on the same lines. Only a `wait_until` that
the engine checks is like the other engine waits here: they stop on its line when it starts, and not again
each time an event handler has run. Floats are never
worked out in advance, because their last digits can differ between computers.

A program remembers a fingerprint of its plain code (`id`), and which plain instruction each of its
instructions comes from (`origin`). The VM still runs every instruction that an older version made.

Each processor's VM state is plain tables in `storage.processors[unit].vm` (code, consts, `pc`,
value stack, globals, call frames with locals, iterators, outputs per wire, log, step debt). A
loaded save continues mid-program exactly where it stopped. Values are Lua numbers, strings and
booleans, or tables tagged with `t` (see `script/values.lua`).

- Mod updates: `on_configuration_changed` recompiles every processor from its `source`. If the plain
  bytecode and the parameters of its functions are the same, the program carries on with the code it
  has, even if this version would optimize it differently. It gets the new code when it is compiled
  again, for example with Run. Stop, Reset and Run by circuit signals keep the code it has. If they changed, a running program restarts from the top,
  and any other is stopped. If the
  program no longer compiles, the editor shows the compile error.
- Blueprints, copy-paste and clones carry the source and the imported programs' text (6.5), never
  the VM state. A copy starts from the top if the original was running or had finished (reached its
  end or called `halt()`). If it was stopped, paused or failed, the copy is stopped. Undo and the
  ghosts of destroyed processors work the same way.
- A blueprint pasted over a processor that is already there gives it the blueprint's program, which
  starts as in a new copy. If the processor has the same program already, it carries on and keeps
  the imports it has. A processor that was empty in the blueprint changes nothing.
- A quality upgrade (upgrade planner) keeps the whole program: it carries on in the new processor,
  with its variables, outputs and console.
- Imports are linked before compiling: each module's names are prefixed with its name
  (`hysteresis.setup`), and its lines are numbered `i * 100000 + line` for the i-th module, so
  errors and the VM can name the module. A program without imports compiles exactly as before.
