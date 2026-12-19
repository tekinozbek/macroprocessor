# Test 4: reading wires. Two constant combinators feed the input:
# red: signal-A = 5, signal-0 = 3, iron-plate = 10, stone-furnace = 2, water = 20
# green: signal-A = 7, signal-B = 1, signal-red = 4
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

wait(2)  # signals from a combinator built in the same tick arrive a tick later

# single signals
eq(input.red.A, 5, "input.red.A")
eq(input.green.A, 7, "input.green.A")
eq(input.A, 12, "input adds red and green")
eq(input.red["signal-A"], 5, "the long name")
eq(input.red["A"], 5, "a letter as a string")
eq(input.red.0, 3, "input.0")
eq(input["iron-plate"], 10, "item signal by name")
eq(input.red["water"], 20, "fluid signal by name")
eq(input.red["fluid:water"], 20, "type:name")
eq(input["stone-furnace"], 2, "stone-furnace is the item")
eq(input.red["item:stone-furnace"], 2, "item:stone-furnace")
eq(input.red["iron-plate@normal"], 10, "@normal")
eq(input.red.B, 0, "a missing signal is 0")
eq(input.green["signal-red"], 4, "the virtual signal called signal-red")
name = "iron-" + "plate"
eq(input[name], 10, "a name built at runtime")
eq(input.red[name], 10, "input.red[name]")

# whole wires
eq(len(input.red), 5, "len of the red wire")
eq(len(input), 7, "len of both wires")
eq(list(input.red), [("water", 20), ("iron-plate", 10), ("stone-furnace", 2), ("signal-0", 3),
   ("signal-A", 5)], "iterate the red wire: by type (fluid, item, virtual), then name")
eq([s for s, v in input.green], ["signal-A", "signal-B", "signal-red"], "iterate the green wire")
eq(dict(input), {"iron-plate": 10, "stone-furnace": 2, "water": 20, "signal-0": 3, "signal-A": 12,
   "signal-B": 1, "signal-red": 4}, "dict of both wires")
check("iron-plate" in input.red and "iron-plate" not in input.green, "in")
check("A" in input.green and "signal-A" in input.green, "in with a short name")
eq(input.red.keys(), ["water", "iron-plate", "stone-furnace", "signal-0", "signal-A"], "keys()")
eq(input.green.values(), [7, 1, 4], "values()")
eq(input.green.items()[0], ("signal-A", 7), "items()")
eq((input.red.get("water"), input.red.get("B"), input.red.get("B", 9)), (20, 0, 9), "get()")
eq(str(input.green), "{'signal-A': 7, 'signal-B': 1, 'signal-red': 4}", "print a wire")
eq(type(input.red), "signals", "type of a wire")
snap = input.red
check(snap.get("A") == 5 and snap.get("water") == 20 and len(snap) == 5, "a snapshot reads like the wire")

# arithmetic on whole wires gives signals values
eq(dict(input.red - input.green), {"iron-plate": 10, "stone-furnace": 2, "water": 20, "signal-0": 3,
   "signal-A": -2, "signal-B": -1, "signal-red": -4}, "red - green")
eq(dict(input.green * 2), {"signal-A": 14, "signal-B": 2, "signal-red": 8}, "wire * 2")
eq(dict(input.green // 2), {"signal-A": 3, "signal-red": 2}, "wire // 2 drops zeros")
eq(dict(input.green % 2), {"signal-A": 1, "signal-B": 1}, "wire % 2")
eq(dict(input.green & 6)["signal-A"], 6, "wire & 6")
eq(dict(input.green << 1)["signal-B"], 2, "wire << 1")
eq(dict(input.green - input.green), {}, "signals that cancel go away")
eq(sum(input.red.values()), 40, "sum of the values")
eq(max(input.red.items(), key=lambda p: p[1]), ("water", 20), "max over items")
eq(sorted(input.green, key=lambda p: -p[1])[0], ("signal-A", 7), "sort a wire's pairs")
eq(len(input.quality("normal")), 7, "quality(normal) keeps all normal signals")

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
