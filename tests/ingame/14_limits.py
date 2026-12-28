# Test 14: the waits and handlers with "or equal": wait_lte, wait_gte, on_lte and on_gte.
# A green wire loops the output back to the input, so a signal written now shows on
# input.green a tick later.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

# waits: the value itself counts, the next one does not
output.green.B = 5
eq(wait_gte("B", 5, input.green, timeout=10), ("signal-B", 5), "wait_gte at the value")
eq(wait_lte("B", 5, input.green, timeout=10), ("signal-B", 5), "wait_lte at the value")
eq(wait_gte("B", 6, input.green, timeout=2), None, "wait_gte one below the value")
eq(wait_lte("B", 4, input.green, timeout=2), None, "wait_lte one above the value")
eq(wait_gte(input.green.B, 4.5, timeout=0), ("signal-B", 5), "wait_gte with a float")
eq(wait_lte(ref(input.green.B), 5, timeout=0), ("signal-B", 5), "wait_lte with a ref")

# ANY_SIGNAL and EVERY_SIGNAL
output.green.A = 9
eq(wait_gte(ANY_SIGNAL, 9, input.green, timeout=10), ("signal-A", 9), "wait_gte(ANY_SIGNAL)")
eq(wait_lte(ANY_SIGNAL, 5, input.green, timeout=0), ("signal-B", 5), "wait_lte(ANY_SIGNAL)")
eq(wait_gte(EVERY_SIGNAL, 5, input.green, timeout=0), [("signal-A", 9), ("signal-B", 5)], "wait_gte(EVERY_SIGNAL)")
eq(wait_lte(EVERY_SIGNAL, 8, input.green, timeout=2), None, "wait_lte(EVERY_SIGNAL) times out")
clear(output)
wait(2)

# handlers fire once, and again only after the condition was false
hits = []
h = on_gte("H", 10, input.green, lambda sig, v: hits.append(v))
output.green.H = 9
wait(3)
eq(hits, [], "on_gte does not fire below the value")
output.green.H = 10
wait(3)
output.green.H = 11
wait(3)
eq(hits, [10], "on_gte fires once at the value")
output.green.H = 9
wait(3)
output.green.H = 12
wait(3)
eq(hits, [10, 12], "on_gte fires again after going low")
unhook(h)
hits = []
on_lte(input.green.H, 3, lambda sig, v: hits.append(v))
output.green.H = 4
wait(3)
output.green.H = 3
wait(3)
output.green.H = 2
wait(3)
eq(hits, [3], "on_lte fires once at the value")
unhook()
clear(output)
wait(2)

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
