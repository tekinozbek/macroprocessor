# Test 2: reading wires. Two constant combinators feed the input:
# red: A = 5, iron-plate = 10, water = 20. green: A = 7, B = 1.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

wait(2)  # signals from a combinator built in the same tick arrive a tick later
check(input.red.A == 5, "input.red.A")
check(input.green.A == 7, "input.green.A")
check(input.A == 12, "input adds red and green")
check(input["iron-plate"] == 10, "item signal by name")
check(input.red["water"] == 20, "fluid signal by name")
check(input.red.B == 0, "a missing signal is 0")
check(len(list(input.red)) == 3, "iterate the red wire")
check(sorted([s for s, v in input.green]) == ["signal-A", "signal-B"], "iterate the green wire")

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
