# Test 1: the language. Plain code, no wires.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

check(7 // 2 == 3 and -7 // 2 == -4, "floor division")
check(7 / 2 == 3.5, "true division")
check(2147483647 + 1 == -2147483648, "32-bit ints wrap around")
check(abs(math.sqrt(2) ** 2 - 2) < 0.000001, "math.sqrt")
xs = [3, 1, 2]
check(sorted(xs) == [1, 2, 3] and xs == [3, 1, 2], "sorted")
check(sorted(xs, key=lambda x: -x) == [3, 2, 1], "sorted with key=")
d = {"a": 1}
d["b"] = 2
check(sorted(d.keys()) == ["a", "b"], "dict")
check("x={} y={}".format(1, 2) == "x=1 y=2", "str.format")
check([x * x for x in range(4)] == [0, 1, 4, 9], "list comprehension")
a, b = 1, 2
a, b = b, a
check((a, b) == (2, 1), "swap with tuple unpacking")
check(divmod(7, 2) == (3, 1) and pow(2, 10) == 1024, "divmod and pow")

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
