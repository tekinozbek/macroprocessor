# Test 6: waits, with real game ticks. A green wire loops the output back to the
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

t = tick()
wait(30)
eq(tick() - t, 30, "wait(30) takes 30 ticks")
t = tick()
wait()
eq(tick() - t, 1, "wait() takes one tick")

# thresholds
output.green.B = 5
eq(wait_gt("B", 4, input.green, timeout=10), ("signal-B", 5), "wait_gt")
t = tick()
eq(wait_lt("B", 0, input.green, timeout=5), None, "timeout= gives None")
eq(tick() - t, 5, "the timeout takes its ticks")
eq(wait_gt("B", 4, input.green, timeout=0), ("signal-B", 5), "timeout=0 when it already holds")
eq(wait_lt("B", 4, input.green, timeout=0), None, "timeout=0 when it does not hold")
wait()
t = tick()
r = wait_lt("B", 4, input.green, timeout=0)
eq(tick() - t, 0, "timeout=0 does not wait")
eq(wait_gt(input.green.B, 4, timeout=10), ("signal-B", 5), "the signal picks the wire")
eq(wait_gt("B", 4, wire=input.green, timeout=10), ("signal-B", 5), "wire=")
eq(wait_neq("B", 0, input.green, timeout=10), ("signal-B", 5), "wait_neq")
eq(wait_gt("B", 4, timeout=10), ("signal-B", 5), "the default wire is input")
output.green.B = 0
eq(wait_eq("B", 0, input.green, timeout=10), ("signal-B", 0), "wait_eq")

# wait_signal and wait_change
output.green.C = 3
eq(wait_signal("C", input.green, timeout=10), ("signal-C", 3), "wait_signal")
output.green.C = 4
output.green.D = 1
wait_change(input.green, timeout=10)
output.green.C = 0
eq(wait_change(input.green, timeout=10), [("signal-C", 0)], "wait_change lists what changed")
eq(wait_change(input.green, timeout=3), None, "wait_change times out when nothing changes")

# wait_any, wait_nonempty, wait_empty
output.green.E = 2
eq(wait_any("signal-F", "E", input.green, timeout=10), ("signal-E", 2), "wait_any")
eq(wait_any(["signal-F", "E"], input.green, timeout=10), ("signal-E", 2), "wait_any with a list")
eq(wait_nonempty(input.green, timeout=10), [("signal-D", 1), ("signal-E", 2)], "wait_nonempty")
clear(output)
eq(wait_empty(input.green, timeout=10), True, "wait_empty")
eq(wait_nonempty(input.green, timeout=3), None, "wait_nonempty times out")

# ANY_SIGNAL and EVERY_SIGNAL
output.green["iron-plate"] = 50
output.green.A = 200
eq(wait_gt(ANY_SIGNAL, 100, input.green, timeout=10), ("signal-A", 200), "ANY_SIGNAL")
eq(wait_neq("signal-anything", 0, input.green, timeout=10), ("iron-plate", 50), "signal-anything, first in order")
eq(wait_gt(EVERY_SIGNAL, 10, input.green, timeout=10), [("iron-plate", 50), ("signal-A", 200)], "EVERY_SIGNAL")
eq(wait_gt(EVERY_SIGNAL, 100, input.green, timeout=3), None, "EVERY_SIGNAL times out")
eq(wait_signal(ANY_SIGNAL, input.green, timeout=3), None, "wait_signal(ANY_SIGNAL) with no change")
clear(output)
eq(wait_eq(EVERY_SIGNAL, 0, input.green, timeout=10), [], "EVERY_SIGNAL on an empty wire")

# wait_until and wait_power
eq(wait_power(timeout=5), True, "wait_power (is the board powered?)")
start = tick()
eq(wait_until(lambda: tick() - start >= 7, timeout=20), True, "wait_until")
eq(tick() - start, 7, "wait_until checks every tick")
eq(wait_until(lambda: False, timeout=4), None, "wait_until times out")
output.green.K = 1
eq(wait_until(lambda: input.green.K, timeout=10), 1, "wait_until returns the value")
clear(output)
wait(2)

# a rising edge
output.green.R = 0
wait_eq("R", 0, input.green, timeout=10)
output.green.R = 1
eq(wait_neq("R", 0, input.green, timeout=10), ("signal-R", 1), "a rising edge")
r = wait_gt("R", 0, input.green, timeout=10)
if r is not None:
    sig, v = r
    eq((sig, v), ("signal-R", 1), "unpack a wait's result")
clear(output)
wait(2)

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
