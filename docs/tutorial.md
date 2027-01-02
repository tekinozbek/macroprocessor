# Macroprocessor tutorial

This tutorial shows how to use the parts of the language that are special to the Macroprocessor:
signals, whole wires, waits, event handlers and references. It is not a Python tutorial. If you
know a little about variables, `if`, `while` and functions, you know enough. Some samples also use
`lambda` (a small function without a name) and f-strings (text with values in it). Type
`help(lambda)` or `help(f)` in the console to read about them.

Every sample is a full program unless the text says otherwise. Paste it into the editor, press
**Run**, and change it. The exact rules for everything here are in the
[language reference](language-spec.md), and `help(name)` in the console gives a short version, for
example `help(ref)`.

1. [How a program runs](#1-how-a-program-runs)
2. [Single signals](#2-single-signals)
3. [Whole wires](#3-whole-wires)
4. [Waiting for events](#4-waiting-for-events)
5. [Event handlers](#5-event-handlers)
6. [References](#6-references)
7. [Sharing code with import](#7-sharing-code-with-import)
8. [A full example: one assembler, many items](#8-a-full-example-one-assembler-many-items)
9. [Finding problems](#9-finding-problems)

## 1. How a program runs

A normal combinator calculates its whole result again on every tick. A Macroprocessor runs your
program from top to bottom, a few steps per tick (32 by default). If you want it to keep working,
write a loop:

```python
while True:
    output.B = input.A * 2
    wait()
```

- `input.A` reads the signal A. `output.B = ...` sends the signal B.
- An output stays on until you change it. You don't have to send it again every tick.
- `wait()` stops until the next tick. `wait(60)` stops for 60 ticks, which is one second.

Always put a wait in a loop like this. Without it the program uses all its steps on every tick
for nothing, because the input stays the same until the next tick.

**Pause** freezes the program, and **Run** continues it. **Stop** ends it and clears its outputs.
When you change the code and press **Run**, the program starts from the top and its variables are
empty again. Saving and loading the game changes nothing: the program goes on where it was. There
are also signals for run, pause, stop and reset, so other combinators can control a processor. See
`help(control)`.

## 2. Single signals

One capital letter or digit is short for a virtual signal. For everything else, write the name in
brackets:

```python
output.A = input["iron-plate"]              # red + green, like a normal combinator
output.B = input.red["iron-plate"]          # only the red wire
output.C = input.green["iron-plate"]        # only the green wire

output.red.D = 1                            # send only on the red wire
output.green.D = 2                          # send something else on the green wire

name = "copper-plate"
output[name] = 5                            # the name can be in a variable
output[name] = 0                            # 0 removes the signal
```

A signal that isn't on the wire reads as 0. You can also read back what you sent: `output.A`.

`output.A = 1` sends 1 on the red wire and 1 on the green wire. A machine that is connected to both
wires adds them and sees 2. So connect only one wire, or use a condition such as `A > 0` in the
machine.

To find the name of a signal, connect it to the input and type `input` in the console. You can also
hold the mouse over the signal in the Debug pane.

This program has no loop, so it runs once and ends. Its outputs stay on.

## 3. Whole wires

`input`, `input.red` and `input.green` without a signal name mean every signal on the wire. You can
calculate with all of them at once:

```python
while True:
    output.red = input.red * 2                # every red signal, times 2
    output.green = input.red - input.green    # the difference, signal by signal
    wait()
```

`output = ...` replaces everything that was on the output. `clear(output)` removes everything.

### Go through the signals one by one

A `for` loop over a wire gives the name and the value of each signal. Here a constant combinator on
the green wire says how much you want, and the red wire says how much you have. The program sends
what is missing:

```python
while True:
    missing = input.green - input.red
    output = {sig: v for sig, v in missing if v > 0}
    wait(30)
```

You can set a wire from a dict, as here. The keys are signal names and the values are numbers.

You can also look at a wire without a loop:

```python
print(len(input.red), "different signals on red")
if "iron-plate" in input.red:
    print("there is iron")

# the three biggest signals (p is a (name, value) pair, so p[1] is the value)
top = sorted(input.red, key=lambda p: p[1], reverse=True)[:3]
for sig, v in top:
    print(f"{sig}: {v}")
```

### Set many outputs at the same time

A long loop can need more steps than one tick has. The program then goes on in the next tick, and
other machines can see outputs that are only half done:

```python
# Not so good: the outputs can appear a few at a time.
clear(output)
for sig, v in input.red:
    output[sig] = v // 2 + 1
```

Build a dict first, then set the whole wire in one go:

```python
# Better: all outputs change on the same tick.
result = {}
for sig, v in input.red:
    result[sig] = v // 2 + 1
output = result
```

### Keep a copy of a wire

`x = input.red` takes a snapshot: a copy of the wire at that moment. It doesn't change when the wire
changes. This program shows how much each item went up or down in 10 seconds:

```python
while True:
    before = input.red
    wait(600)
    output = input.red - before
```

### Filter by quality

`quality()` keeps only the signals of some qualities. You can give one quality, or compare with `<`,
`<=`, `>`, `>=`, `==` and `!=`. With the quality mod you can use names such as `"rare"` too. Signals
without a quality, such as letters and fluids, count as normal.

```python
while True:
    output.red = input.quality("normal")          # normal signals on the red wire
    output.green = input.quality(">", "normal")   # everything better on the green wire
    wait(30)
```

## 4. Waiting for events

You can check a signal on every tick in a loop. It is simpler, and costs less, to let the game wake
your program when something happens. This is what the `wait_...` functions do.

### Do one step after another

This program fills a chest with 1000 plates, then empties it, and starts again. Connect the chest to
the input, and the inserters to the output. Set the inserters that fill the chest to work when
F > 0, and the ones that empty it when E > 0.

```python
while True:
    output = {"F": 1}
    wait_gte("iron-plate", 1000)    # until there are 1000 or more
    output = {"E": 1}
    wait_eq("iron-plate", 0)        # until the chest is empty
```

`wait_lt` and `wait_gt` mean less than and greater than. `wait_lte` and `wait_gte` mean less than or
equal, and greater than or equal. `wait_eq` and `wait_neq` mean equal and not equal.
If the condition is already true, the program goes on at once.

They look at red + green. To watch one wire, write the signal as `input.red["iron-plate"]`, or put
the wire at the end: `wait_gte("iron-plate", 1000, input.red)`.

### Give up after some time

Every `wait_...` function can have a `timeout=` in ticks. If the time runs out, the result is
`None`. If the event comes first, a wait for one signal gives you its name and value:

```python
r = wait_gte("iron-plate", 1000, timeout=60 * 30)
if r is None:
    print("Still not full after 30 seconds")
    output.W = 1                    # turn on a warning lamp
else:
    sig, v = r
    print(f"Full: {v} of {sig}")
```

### Count button presses

Here A comes from a button. That can be a constant combinator that you turn on and off, or a button
from another mod. `wait_neq("A", 0)` goes on at once while A is on. To count each press only once,
first wait until A is off:

```python
count = 0
while True:
    wait_eq("A", 0)
    wait_neq("A", 0)
    count += 1
    output.C = count
```

### Wait for any of several signals

```python
while True:
    sig, v = wait_any("A", "B", "C")        # if several are on: the first in this list
    print(f"{sig} is on")
    wait_until(lambda: input.A == 0 and input.B == 0 and input.C == 0)
```

The last line waits until all three are off. You can read more about `wait_until` below.

The name you get is the long one, such as `signal-A`. So write `if sig == "signal-A":`, not
`if sig == "A":`.

### Wait for the whole wire

- `wait_change()` waits until any signal changes. You get a list of (name, value) pairs, one for
  each signal that changed. It only sees changes that come after the call. If your loop needs more
  than one tick, it can miss a change. Then use `wait()` instead.
- `wait_nonempty()` and `wait_empty()` wait until there is something, or nothing, on the wire.
- `ANY_SIGNAL` in place of a name means "at least one signal". `EVERY_SIGNAL` means "all of them",
  and it works only with `wait_lt`, `wait_gt`, `wait_lte`, `wait_gte`, `wait_eq` and `wait_neq`.

This program shows the first signal that goes over 5000. It keeps showing that one until every
signal is low again:

```python
while True:
    sig, v = wait_gt(ANY_SIGNAL, 5000)
    print(f"Too much {sig}: {v}")
    output = {sig: 1}
    wait_lt(EVERY_SIGNAL, 5000)     # until all of them are low
    clear(output)
```

### Wait for your own condition

`wait_until` takes a function and calls it on every tick until the result is true. Use it when the
other waits can't say what you want:

```python
wait_until(lambda: input["iron-plate"] > input["copper-plate"] and input.S == 0)
output.G = 1
```

The function uses steps on every tick, so keep it short. A wait for one signal, such as `wait_gt`,
uses no steps at all. `wait_until(lambda: input.A > 5)` uses none either, because its lambda only
compares one input signal with a whole number.

## 5. Event handlers

A wait stops your program until something happens. A handler is a function that the game calls when
something happens, while your program does other work. The names are like the waits: `wait_lt` and
`on_lt`, `wait_change` and `on_change`, and so on. Only `wait_until` has no handler. Handlers don't
take a `timeout=`.

### Turn on below 10, turn off above 90

```python
on_lt("A", 10, lambda: output.set("E", 1))
on_gt("A", 90, lambda: output.set("E", 0))
```

This is the full program. It turns on your backup power. Connect **one** accumulator to the input.
It sends its charge as A, from 0 to 100. (The signals of several accumulators are added together, so
the numbers would be too high.) Connect a power switch to the output, and set it to work when E > 0.

The program reaches its end, but it keeps running because it has handlers.

A `lambda` can't use `=`, so it writes with `output.set("E", 1)`. `output.set()` also takes one
(name, value) pair, such as the result of a wait: `output.set(wait_any("A", "B"))`. In a `def` you
can write `output.E = 1` as usual. To change a variable of the main program in a `def`, name it with
`global` first:

```python
count = 0

def press():
    global count
    count += 1
    output.C = count

on_neq("A", 0, press)
```

### Do something every few seconds

`on_timer` calls your function again and again. The first number is the time between two calls, in
ticks. 60 ticks are one second:

```python
on_timer(60, lambda: print("Iron:", input["iron-plate"]))
```

The first call comes after 60 ticks. The timer runs next to your other handlers and your main
program, so you don't need a loop with `wait()` for it.

### Watch one wire

Handlers look at red + green, like the waits. To watch one wire, use `wire=`, or put the wire just
before the function. These two lines do the same:

```python
on_nonempty(print, wire=input.red)
on_nonempty(input.red, print)
```

For one signal, you can also write `on_gt(input.red.A, 90, print)`. Only `on_power` and `on_timer` take no wire.

### When a handler is called

A handler for a condition is called once, when the condition becomes true. It is called again only
after the condition was false in between. `on_lt("A", 10, f)` doesn't call `f` on every tick while A
is low.

If the condition is already true when you add the handler, the handler is called right away. Only
`on_power` waits for the next time.

`on_change` and `on_signal` are called on every change.

### Get the signal in the handler

What your function gets depends on the handler:

| Handler | Your function gets |
|---|---|
| `on_lt`, `on_gt`, `on_lte`, `on_gte`, `on_eq`, `on_neq`, `on_any`, `on_signal` | the name and the value |
| `on_change`, `on_nonempty`, or any handler with `EVERY_SIGNAL` | one list of (name, value) pairs |
| `on_empty`, `on_power`, `on_timer` | nothing |

A function without parameters works with all of them. This one takes the name and the value:

```python
def low(sig, v):
    print(f"{sig} is low: only {v} left")

for item in ["iron-plate", "copper-plate", "steel-plate"]:
    on_lt(item, 100, low)

# The main program does its own work.
while True:
    output.L = 1 - output.L         # blink a lamp
    wait(30)
```

Use `sig` in the function, not `item`. When the handler is called, the loop is over, and `item` is
always the last name in the list.

### Remove a handler

Each `on_...` call gives you a number. `unhook(number)` removes that handler:

```python
h = on_change(input.red, print)     # show every change on the red wire
wait(600)
unhook(h)                           # stop after 10 seconds
```

A handler with one more parameter gets its own number, so it can remove itself. This one is called
only once:

```python
def first(sig, v, h):
    print("The first space science pack is here")
    unhook(h)

on_gt("space-science-pack", 0, first)
```

### Handlers can't wait

A `wait` in a handler stops the program with an error. Let the handler write down what to do, and
let the main program do the slow part. Here each button press starts a 2 second job. Presses that
come during a job are kept for later:

```python
jobs = []
on_neq("A", 0, lambda: jobs.append("X"))
on_neq("B", 0, lambda: jobs.append("Y"))

while True:
    wait_until(lambda: len(jobs) > 0)
    job = jobs.pop(0)
    output[job] = 1
    wait(120)
    output[job] = 0
    wait(10)                        # a short gap between two jobs
```

Handlers are called only while the main program waits, so they never change your variables in the
middle of a calculation. It also means that a main program that never waits never lets them run.

### Show something above the processor

`display()` shows a text above the Macroprocessor while Alt-mode is on, so you can see how things are
without opening it. Each call replaces the last text:

```python
while True:
    display(f"Accumulator: {input.A}%")
    wait(60)
```

A signal name in brackets is drawn as its icon:

```python
display(f"[iron-plate]: {input['iron-plate']}")
```

With `tag=True` the text is also a tag on the map. Add `world=False` to show it only there:

```python
display("Low power", tag=True, world=False)
```

The Tags button in the map view turns the tags off or on.

## 6. References

`input.red.A` gives you a number: the value of the signal now. Often that is what you want. But if
you pass it to a function, the function gets only the number and can't see later changes.

`ref()` gives you the signal itself. It reads the wire again each time you use it:

```python
now = input.A           # a number, it stays the same
live = ref(input.A)     # follows the signal

while True:
    print(f"it was {now}, and now it is {live}")
    wait(60)
```

You can use a reference like a number: `live + 1`, `live > 5`, `max(live, 10)`. `x = live` is still
the same reference. To keep the value it has now, use `int(live)`.

### One function for many signals

This is the main reason to use references. `alarm` works for any signal on any wire:

```python
def alarm(sig, limit, lamp):
    on_lt(sig, limit, lambda: lamp.set(1))
    on_gt(sig, limit * 2, lambda: lamp.set(0))

alarm(ref(input.red["iron-plate"]), 100, ref(output.I))
alarm(ref(input.red["copper-plate"]), 100, ref(output.C))
alarm(ref(input.green["water"]), 5000, ref(output.W))
```

`sig` is a reference to an input, so the handlers can watch it. `lamp` is a reference to an output,
so `lamp.set(1)` writes it. Without `ref()`, `on_lt` would get a number such as 250, and the program
would stop with an error.

### References to a whole wire

`ref(input.red)` is a wire that you can pass to a function. In the function, use it like the wire:

```python
def double(src, dst):
    dst.A = src.A * 2
    dst["iron-plate"] = src["iron-plate"] * 2

def biggest(wire):
    return max(wire, key=lambda p: p[1], default=None)

while True:
    double(ref(input.red), ref(output.red))
    double(ref(input.green), ref(output.green))
    top = biggest(ref(input))
    output.T = top[1] if top is not None else 0     # the biggest value on the input
    wait()
```

You can only write to references to an output. The input is always read-only.

### References in a list

References can be in lists, tuples and dict values. This program controls three pumps with one loop.
Each pump runs while its tank is below its limit:

```python
tanks = [
    (ref(input["water"]), 20000, ref(output.A)),
    (ref(input["crude-oil"]), 10000, ref(output.B)),
    (ref(input["petroleum-gas"]), 5000, ref(output.C)),
]

while True:
    for level, limit, pump in tanks:
        pump.set(1 if level < limit else 0)
    wait(30)
```

## 7. Sharing code with import

A function that you need often can go in the Library. Save this program with the name `alarms`
(a name with spaces can't be imported):

```python
def alarm(sig, limit, lamp):
    on_lt(sig, limit, lambda: lamp.set(1))
    on_gt(sig, limit * 2, lambda: lamp.set(0))
```

Then use it in any processor:

```python
from alarms import alarm

alarm(ref(input["iron-plate"]), 100, ref(output.I))
alarm(ref(input["coal"]), 50, ref(output.C))
```

References and imports work well together: the library function doesn't need to know which signals
or wires you use.

If the program is in the Shared library, write `from shared.alarms import alarm`. When you change a
library program, press **Save and deploy** to update the processors on your force that import it. For one of
your own programs, those are the ones that import it from you. If the new version changes the code of a running
processor, its program starts again from the top. Paused and stopped ones stay paused or stopped.

Some mods add programs to the Library too. They are in the list **Library mods**. Type `help(std)` in
the console to see what a library called `std` has. You import from
it by that name: `from std.network import send`.

The console explains your own programs too. Write a comment at the top of a program, and one right above each
function:

```python
# Alarms for the train station.

# Rings n times.
def ring(n):
    for i in range(n):
        output.A = 1
        wait(15)
        output.A = 0
        wait(45)
```

When the program is saved as `alarms`, `help(alarms)` shows the first comment and the functions, and
`help(alarms.ring)` shows the comment of that function. `help(shared)` lists the Shared library.

To use your programs in another save, press the book button in the Library and drop the blueprint book
into My blueprints. The Library then lists them in every save, and a click copies one.

## 8. A full example: one assembler, many items

One assembler makes many different items. The program always picks the item that is most missing.

- Red input: what is in the storage chest.
- Green input: a constant combinator with how much you want of each item.
- Output: to the assembler, with "Set recipe" turned on.

An inserter puts the finished items in the storage chest. The program doesn't bring ingredients, so
you need another way to do that, for example a requester chest.

```python
BATCH = 20                  # make this many before choosing again
item = None
skip = set()                # items that did not work the last time

def report():
    print(f"making {item}, skipping {skip}")

on_neq(input.green.S, 0, report)    # send S on green to see what it does

while True:
    missing = {}
    for sig, v in input.green - input.red:
        if v > 0 and sig != "signal-S" and sig not in skip:
            missing[sig] = v

    if not missing:
        item = None
        clear(output)
        skip = set()                # try them again later
        wait_change(timeout=600)
        continue

    item = max(missing, key=lambda s: missing[s])
    output = {item: 1}              # set the recipe
    have = input.red[item]
    goal = have + min(BATCH, missing[item])
    # Wait 1 minute. Use more if one item takes longer than that to make.
    r = wait_gte(item, goal, input.red, timeout=60 * 60)
    if r is None and input.red[item] <= have:       # not even one was made
        print(f"{item} does not work, trying something else")
        skip.add(item)
```

It uses most of this tutorial:

- `input.green - input.red` compares two whole wires.
- `output = {item: 1}` replaces the old recipe in one go.
- `wait_gte` with a `timeout=` waits for the items, but not forever.
- `on_neq` answers a question while the main program waits.

## 9. Finding problems

- **Try it in the console.** Type `input.red` or `sorted(input)` below the editor to see what is on
  the wires right now.
- **Print.** `print(f"{item=} {goal=}")` shows names and values.
- **Stop and look.** Click a line number to set a breakpoint, or write `breakpoint()`. The program
  pauses there, and the Debug pane shows its variables. **Step** runs one line.
- **Check what must be true.** `assert input.A >= 0, "A is negative"` does nothing while that holds.
  When it doesn't, the program pauses there and you get an alert. The editor shows the message and the line.

Some common mistakes:

| What you see | Why, and what to do |
|---|---|
| The program runs once and stops | It reached its end. Use `while True:` with a wait, or handlers. |
| `if sig == "A":` is never true | The names you get from waits, handlers and loops are long. Use `"signal-A"`. |
| A handler is called only once | The condition stayed true. It must become false before the handler is called again. |
| A handler is never called | The main program never waits. Put a `wait()` in its loop. |
| `x = input.red` doesn't change | It is a snapshot. Read `input.red` again, or use `ref(input.red)`. |
| You connected the output to the input, and you read the old value | A new output is not on the wire in the same tick. Use `wait(2)` before you read it. |
| A machine sees 2 when you send 1 | It is connected to both wires, and the output goes out on both. Connect one wire, or use `output.red` or `output.green`. |
| `wait_until(...)` uses many steps | It runs your function on every tick. Use `wait_gt` or another wait if you can. |
