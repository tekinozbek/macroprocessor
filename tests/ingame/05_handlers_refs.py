# Test 5: event handlers and ref(). A green wire loops the output back to the input.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

hits = []

def high(sig, v):
    hits.append(v)

h = on_gt(input.green.H, 10, high)
output.H = 20
wait(3)
check(hits == [20], "on_gt fires once")
unhook(h)

s = ref(input.green.H)
check(s == 20 and s + 1 == 21, "a signal ref reads its value")
o = ref(output.green)
o.H = 7
wait(2)
check(s == 7, "writing through an output ref")
w = ref(input.green)
check(w.H == 7, "a wire ref")
clear(output)

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
