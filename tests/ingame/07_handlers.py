# Test 7: event handlers. A green wire loops the output back to the input, so a
# signal written now shows on input.green a tick later.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

hits = []

def note(sig, v):
    hits.append((sig, v))

def take():
    global hits
    got = hits
    hits = []
    return got

# on_gt is edge-triggered: it fires once, and again only after the value was low
h = on_gt(input.green.H, 10, note)
eq(type(h), "int", "a handle is an int")
output.green.H = 20
wait(3)
output.green.H = 30
wait(3)
eq(take(), [("signal-H", 20)], "on_gt fires once while it stays high")
output.green.H = 5
wait(3)
output.green.H = 40
wait(3)
eq(take(), [("signal-H", 40)], "on_gt fires again after going low")
eq(unhook(h), True, "unhook gives True")
eq(unhook(h), False, "unhook again gives False")
output.green.H = 0
wait(3)
output.green.H = 50
wait(3)
eq(take(), [], "an unhooked handler does not fire")
clear(output)
wait(2)

# the other single-signal handlers
h1 = on_lt("L", 0, input.green, note)
h2 = on_eq("Q", 3, note, wire=input.green)
h3 = on_neq(input.green.N, 0, note)
h4 = on_signal("S", input.green, note)
output.green.L = -1
output.green.Q = 3
output.green.N = 2
output.green.S = 7
wait(3)
eq(sorted(take()), [("signal-L", -1), ("signal-N", 2), ("signal-Q", 3), ("signal-S", 7)],
   "on_lt, on_eq, on_neq and on_signal")
output.green.S = 8
wait(3)
eq(take(), [("signal-S", 8)], "on_signal fires on every change")
unhook()
clear(output)
wait(3)
eq(take(), [], "unhook() removes every handler")

# on_any, on_change, on_empty, on_nonempty
on_any("signal-X", "Y", input.green, note)
output.green.Y = 4
wait(3)
eq(take(), [("signal-Y", 4)], "on_any")
unhook()
changes = []
on_change(input.green, lambda c: changes.append(c))
output.green.Y = 5
wait(3)
eq(changes, [[("signal-Y", 5)]], "on_change gets a list of changes")
unhook()
output.green.Y = 6
wait(2)
events = []
on_empty(input.green, lambda: events.append("empty"))
on_nonempty(input.green, lambda s: events.append(s))
wait(3)
eq(events, [[("signal-Y", 6)]], "on_nonempty fires at once when it already holds")
events = []
clear(output)
wait(3)
output.green.Z = 1
wait(3)
eq(events, ["empty", [("signal-Z", 1)]], "on_empty and on_nonempty")
unhook()
clear(output)
wait(2)

# a handler with one more parameter gets its own handle, and can remove itself
fired = []
def once(sig, v, h):
    fired.append(v)
    unhook(h)
on_gt("T", 0, input.green, once)
output.green.T = 1
wait(3)
output.green.T = 0
wait(3)
output.green.T = 2
wait(3)
eq(fired, [1], "a one-shot handler")
clear(output)
wait(2)

# handlers that fire in the same tick run in the order they were installed
order = []
on_gt("O", 0, input.green, lambda: order.append("first"))
on_gt("O", 0, input.green, lambda: order.append("second"))
output.green.O = 1
wait(3)
eq(order, ["first", "second"], "handlers run in install order")
unhook()

# a handler that takes no parameters, a builtin handler, and output.set in a lambda
on_gt("P", 0, input.green, lambda: output.green.set("W", 9))
output.green.P = 1
eq(wait_gt("W", 0, input.green, timeout=10), ("signal-W", 9), "output.set from a lambda handler")
unhook()
clear(output)
wait(2)

# the main program keeps going while handlers fire
count = 0
def tally(sig, v):
    global count
    count += 1
on_signal("C", input.green, tally)
for i in range(1, 6):
    output.green.C = i
    wait(2)
eq(count, 5, "a handler with global")
unhook()
clear(output)
wait(2)

# a program that ends with handlers keeps running them, and finishes after unhook()
done = []
def finish(sig, v):
    done.append(v)
    clear(output)
    if failed:
        output["signal-red"] = 1
    else:
        output["signal-green"] = 1
        print("PASS")
    unhook()
on_gt("F", 0, input.green, finish)
output.green.F = 1
