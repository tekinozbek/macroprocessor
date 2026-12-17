# Test 4: waits, with real game ticks. A green wire loops the output back to the input.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

t = tick()
wait(30)
check(tick() - t == 30, "wait(30) takes 30 ticks")
output.B = 5
check(wait_gt("B", 4, input.green, timeout=10) == ("signal-B", 5), "wait_gt")
check(wait_lt("B", 0, input.green, timeout=5) is None, "timeout= returns None")
output.C = 1
check(wait_any(["signal-D", "C"], input.green, timeout=10) == ("signal-C", 1), "wait_any with a list")
check(wait_power(timeout=5) == True, "wait_power (is the board powered?)")
output.B = 0
check(wait_eq("B", 0, input.green, timeout=10) == ("signal-B", 0), "wait_eq")
clear(output)
check(wait_empty(input.green, timeout=10) == True, "wait_empty")

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
