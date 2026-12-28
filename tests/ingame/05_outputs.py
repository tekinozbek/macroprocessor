# Test 5: writing outputs. A green wire loops the output back to the input, so
# input.green shows what output.green wrote, one tick later.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

def seen():
    wait(2)
    return dict(input.green)

# single signals
output.red.E = 1
output.green.F = 2
output.G = 3
eq(seen(), {"signal-F": 2, "signal-G": 3}, "output.green and output write the green wire")
eq((output.red.E, output.G, output.green.F, output.red.F), (1, 3, 2, 0), "read outputs back")
output.G = 0
eq(seen(), {"signal-F": 2}, "writing 0 removes a signal")
clear(output)
output["iron-plate"] = 7
output.green["water"] = 8
output.green.set("H", 9)
r = output.set("signal-1", 1)
eq(r, None, "output.set gives None")
eq(seen(), {"iron-plate": 7, "water": 8, "signal-1": 1, "signal-H": 9}, "items, fluids and set()")
output.green.set(("H", 4))
output.set(max({"I": 6, "J": 5}.items(), key=lambda p: p[1]))
eq((output.green.H, output.red.H, output.I, output.J), (4, 0, 6, 0), "set() with a pair")
clear(output)

# values are converted when written
output.green.A = 2.9
output.green.B = -2.9
output.green.C = True
output.green.D = 2147483647
output.green.D += 1
eq(seen(), {"signal-A": 2, "signal-B": -2, "signal-C": 1, "signal-D": -2147483648},
   "floats are cut toward zero, True is 1, ints wrap")
eq(len(input.green.quality("normal")), 4, "w.quality(name)")
eq(len(input.green.quality(">=", "normal")), 4, "w.quality(>=)")
eq(len(input.green.quality("<", "normal")), 0, "w.quality(<)")
eq(quality_of("signal-F"), "normal", "quality_of")
clear(output.green)
eq(seen(), {}, "clear(output.green)")

# whole wires
output.green = {"iron-plate": 10, "signal-A": 1}
eq(seen(), {"iron-plate": 10, "signal-A": 1}, "assign a dict")
output.green += input.green
eq(seen(), {"iron-plate": 20, "signal-A": 2}, "+= a wire")
output.green = input.green * 3
eq(seen(), {"iron-plate": 60, "signal-A": 6}, "assign a wire * 3")
output.green = input.green // 7
eq(seen(), {"iron-plate": 8}, "a signal that drops to 0 goes away")
output.green.X = 5
output.green = {"signal-Y": 1}
eq(seen(), {"signal-Y": 1}, "assigning a whole wire replaces it")
output.red = {"signal-Z": 1}
eq(dict(output), {"signal-Z": 1}, "output reads the red side")
eq(dict(output.green), {"signal-Y": 1}, "output.green reads its side")
clear(output)
eq(seen(), {}, "clear(output)")
check(len(output) == 0, "outputs are empty after clear")

# a negative value, and a big set of signals
output.G = -5
eq(seen(), {"signal-G": -5}, "negative output")
clear(output)
letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
for i in range(len(letters)):
    output.green[letters[i]] = i + 1
got = seen()
eq(len(got), 26, "26 signals at once")
eq(got["signal-Z"], 26, "the last of them")
clear(output)
wait(2)

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
