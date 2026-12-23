# Test 8: references made by ref(). A green wire loops the output back to the
# input, so a signal written now shows on input.green a tick later.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

# signal references read their signal each time
s = ref(input.green.H)
eq(type(s), "signal_ref", "type of a signal ref")
eq(repr(s), "ref(input.green.H)", "repr of a signal ref")
output.green.H = 20
wait(2)
check(s == 20 and s + 1 == 21 and s > 5 and abs(s) == 20, "a signal ref acts as its value")
eq(f"{s}", "20", "a signal ref in an f-string")
now = int(s)
output.green.H = 7
wait(2)
eq((s, now), (7, 20), "the ref follows the wire, int() keeps the value")
name = "iron-plate"
eq(repr(ref(input.red[name])), "ref(input.red['iron-plate'])", "ref with a name")

# wire references
w = ref(input.green)
eq(type(w), "wire_ref", "type of a wire ref")
eq((w.H, w["H"]), (7, 7), "signals of a wire ref")
eq(len(w), 1, "len of a wire ref")
check("H" in w, "in on a wire ref")
eq(dict(w), {"signal-H": 7}, "dict of a wire ref")
eq([(k, v) for k, v in w], [("signal-H", 7)], "iterate a wire ref")
eq(dict(w * 2), {"signal-H": 14}, "arithmetic on a wire ref")
both = ref(input)
eq(both.green.H, 7, "ref(input).green.H")
eq(repr(both.green.H), "ref(input.green.H)", "ref(input).green.H is ref(input.green.H)")

# writing through output references
o = ref(output.green)
o.A = 3
o["B"] = 4
o.A += 1
o.set("C", 5)
c = o.D
c.set(6)
wait(2)
eq(dict(input.green), {"signal-H": 7, "signal-A": 4, "signal-B": 4, "signal-C": 5, "signal-D": 6},
   "writes through an output ref")
eq(o.A, 4, "an output ref reads what was written")
clear(o)
wait(2)
eq(len(input.green), 0, "clear(ref)")
out = ref(output)
out.green = {"signal-E": 1}
wait(2)
eq(dict(input.green), {"signal-E": 1}, "ref(output).green = {...}")
clear(output)

# references passed to functions
def drive(src, dst):
    dst.X = src.X * 2

def watch(sig, seen):
    return on_gt(sig, 10, lambda name, v: seen.append(v))

output.green.X = 3
wait(2)
drive(ref(input.green), ref(output.green))
wait(2)
eq(input.green.X, 6, "a function that takes wire refs")
seen = []
h = watch(ref(input.green.X), seen)
output.green.X = 11
wait(3)
eq(seen, [11], "a handler on a signal ref")
unhook(h)
eq(wait_gt(ref(input.green.X), 10, timeout=10), ("signal-X", 11), "a wait on a signal ref")
eq(wait_gt("X", 10, ref(input.green), timeout=10), ("signal-X", 11), "a wait on a wire ref")
refs = [ref(input.green.X), ref(input.red)]
eq(repr(refs), "[ref(input.green.X), ref(input.red)]", "a list of refs")
w = ref(output.green)
w.0.set(5)
wait(2)
eq(input.green.0, 5, "w.0.set(5)")
clear(output)
wait(2)

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
