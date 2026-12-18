# Test 3: writing outputs. A green wire loops the output back to the input.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

output.red.E = 1
output.green.F = 2
output.G = 3
wait(2)
check(input.green.F == 2, "output.green")
check(input.green.G == 3, "output writes both wires")
check(input.green.E == 0, "output.red stays off the green wire")
check(len(input.green.quality("normal")) == 2, "w.quality(name)")
check(len(input.green.quality(">=", "normal")) == 2, "w.quality(>=)")
check(len(input.green.quality("<", "normal")) == 0, "w.quality(<)")
check(quality_of("signal-F") == "normal", "quality_of")
output.G = -5
wait(2)
check(input.green.G == -5, "negative output")
clear(output)
wait(2)
check(len(list(input.green)) == 0, "clear(output)")

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
