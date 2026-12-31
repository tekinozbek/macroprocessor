# Test 19: a wire with so many signals that checking its handlers costs all the steps of a tick. The program
# still goes on. A green wire loops the output back to the input. (With more steps per tick than usual this
# passes too, but doesn't test much.)
failed = []

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

calls = 0

def changed():
    global calls
    calls += 1

for c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789":
    output.green[c] = 1
wait(3)
handles = [on_change(input.green, changed) for i in range(5)]
n = 0
for i in range(100):
    n += i
eq(n, 4950, "the program goes on while the signals stay the same")
wait(30)
eq(calls, 0, "no change, no call")
output.green.A = 2
wait(60)
eq(calls, 5, "a change calls every handler")
for h in handles:
    unhook(h)

# Handlers whose condition stays true cost only the check. (This loop takes 34 ticks, and took 52 in 1.4.1.)
handles = [on_nonempty(input.green, lambda: changed()) for i in range(5)]
calls = 0
wait(20)
eq(calls, 5, "on_nonempty fires once while there are signals")
start = tick()
for i in range(100):
    n += i
eq(tick() - start < 43, True, "on_nonempty costs little while there are signals")
for h in handles:
    unhook(h)
clear(output)
wait(3)

if failed:
    output["signal-red"] = 1
    print("FAIL:", len(failed), "checks failed")
else:
    output["signal-green"] = 1
    print("PASS")
