# Test 3: builtins, math, random, formatting and methods. Plain code, no wires.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

# builtins
eq(len([1, 2]) + len({"a": 1}) + len({1}) + len(range(4)), 8, "len")
eq((abs(-3), abs(-2.5)), (3, 2.5), "abs")
eq((min(3, 1, 2), max([3, 1, 2]), min([], default=7)), (1, 3, 7), "min and max")
eq(max(["aa", "b"], key=len), "aa", "max with key=")
eq((sum([1, 2, 3]), sum([0.5, 0.5])), (6, 1.0), "sum")
eq(sorted([3, 1, 2], reverse=True), [3, 2, 1], "sorted reverse=")
eq(sorted(["b", "A", "a"]), ["A", "a", "b"], "sorted strings")
eq(sorted([(2, "a"), (1, "b")]), [(1, "b"), (2, "a")], "sorted tuples")
eq(reversed([1, 2, 3]), [3, 2, 1], "reversed gives a list")
eq(enumerate("ab", start=1), [(1, "a"), (2, "b")], "enumerate with start=")
eq(zip([1, 2, 3], "ab"), [(1, "a"), (2, "b")], "zip stops at the shortest")
check(any([0, 1]) and not any([]) and all([1, 2]) and all([]), "any and all")
eq(list("ab") + list((1,)), ["a", "b", 1], "list()")
eq(tuple([1, 2]), (1, 2), "tuple()")
eq(dict(a=1, b=2), {"a": 1, "b": 2}, "dict with keywords")
eq(dict([("a", 1)]), {"a": 1}, "dict of pairs")
eq(set([1, 1, 2]), {1, 2}, "set()")
eq((str(12), repr("x")), ("12", "'x'"), "str and repr")
eq((int("42"), int(3.9), int(-3.9), int(True)), (42, 3, -3, 1), "int()")
eq((float("1.5"), float(2)), (1.5, 2.0), "float()")
eq((bool(0), bool([0])), (False, True), "bool()")
eq((round(2.5), round(3.5), round(-0.5), round(3.14159, 2)), (2, 4, 0, 3.14), "round half to even")
eq((round(2.675, 2), round(0.15, 1), round(1e300, 20)), (2.67, 0.1, 1e300), "round, as in Python")
eq(divmod(-7, 2), (-4, 1), "divmod")
eq((pow(2, 10), pow(2, 0.5) ** 2 > 1.99), (1024, True), "pow")
eq(format(3.14159, ".2f"), "3.14", "format()")

# format specs and f-strings
v = 42
eq(f"{v}", "42", "f-string")
eq(f"{v:5d}|{v:<5}|{v:^6}|{v:>4}", "   42|42   |  42  |  42", "width and align")
eq(f"{v:05d} {-v:+d} {v:+d} {v: d}", "00042 -42 +42  42", "zero padding and sign")
eq(f"{255:x} {255:X} {255:#x} {5:b} {8:o} {65:c}", "ff FF 0xff 101 10 A", "int types")
eq(f"{1234567:,} {1234567:_}", "1,234,567 1_234_567", "thousands")
eq(f"{3.14159:.3f} {1234.5:e} {0.5:%} {0.00001234:g}", "3.142 1.234500e+03 50.000000% 1.234e-05",
   "float types")
eq(f"{'ab':*>5} {'abcdef':.3}", "***ab abc", "fill and string precision")
w = 6
eq(f"{v:>{w}}", "    42", "nested spec")
eq(f"{v=}", "v=42", "{x=}")
eq(f"{'s'!r} {{x}}", "'s' {x}", "!r and braces")
eq("{} {}".format(1, 2), "1 2", "str.format")
eq("{1} {0}".format("a", "b"), "b a", "str.format by number")
eq("{name}!".format(name="hi"), "hi!", "str.format by name")
eq("{:>4}|{!r}".format(7, "q"), "   7|'q'", "str.format spec")

# math
eq(math.sqrt(16), 4.0, "math.sqrt")
eq((math.floor(-2.5), math.ceil(2.1), math.trunc(-2.7)), (-3, 3, -2), "floor, ceil, trunc")
eq(type(math.floor(2.5)), "int", "floor gives an int")
check(abs(math.sin(math.pi / 2) - 1) < 1e-9 and abs(math.cos(0) - 1) < 1e-9, "sin and cos")
check(abs(math.atan2(1, 1) - math.pi / 4) < 1e-9, "atan2")
check(math.isclose(math.log(8, 2), 3) and math.log(math.e) == 1, "log")
eq((math.log2(1024), math.log2(0.125), math.log10(1000), math.log10(0.001)), (10.0, -3.0, 3.0, -3.0),
   "log2 and log10 are exact for powers")
check(abs(math.exp(1) - math.e) < 1e-9 and abs(math.tau - 2 * math.pi) < 1e-9, "e and tau")
eq((math.hypot(3, 4), math.fabs(-2), math.degrees(math.pi)), (5.0, 2.0, 180.0), "hypot, fabs, degrees")
eq(math.gcd(12, 18), 6, "gcd")
check(math.isnan(math.nan) and math.isinf(math.inf) and math.isclose(0.1 + 0.2, 0.3), "isnan, isinf, isclose")

# random: the same seed must keep giving the same numbers
random.seed(12345)
seq = [random.randint(1, 100) for i in range(5)]
r = random.random()
random.seed(12345)
eq([random.randint(1, 100) for i in range(5)], seq, "random.seed repeats")
check(0 <= r < 1, "random.random range")
check(all([1 <= x <= 100 for x in seq]), "randint range")
random.seed(7)
pinned = [random.randint(0, 999) for i in range(4)]
eq(pinned, [460, 750, 220, 886], "random numbers for seed 7 stay the same")
deck = [1, 2, 3, 4, 5]
random.shuffle(deck)
eq(sorted(deck), [1, 2, 3, 4, 5], "shuffle keeps the items")
check(random.choice("abc") in "abc", "choice")
u = random.uniform(2, 3)
check(2 <= u <= 3, "uniform")

# list methods
xs = [3, 1]
xs.append(2); xs.extend([5, 4]); xs.insert(0, 9)
eq(xs, [9, 3, 1, 2, 5, 4], "append, extend, insert")
eq((xs.pop(), xs.pop(0), xs.index(2), xs.count(1)), (4, 9, 2, 1), "pop, index, count")
xs.remove(1); xs.sort(); eq(xs, [2, 3, 5], "remove and sort")
xs.sort(reverse=True); xs.reverse(); eq(xs, [2, 3, 5], "sort reverse= and reverse")
ys = xs.copy(); ys.clear(); eq((xs, ys), ([2, 3, 5], []), "copy and clear")

# dict methods
d = {"a": 1}
eq((d.get("a"), d.get("z"), d.get("z", 0)), (1, None, 0), "dict.get")
d.update({"b": 2}); d.setdefault("c", 3); d.setdefault("a", 99)
eq(d, {"a": 1, "b": 2, "c": 3}, "update and setdefault")
eq((d.keys(), d.values(), d.items()[0]), (["a", "b", "c"], [1, 2, 3], ("a", 1)), "keys, values, items")
eq((d.pop("b"), d.pop("z", None)), (2, None), "dict.pop")
e = d.copy(); e.clear(); eq((len(d), len(e)), (2, 0), "dict copy and clear")

# set methods and operators
s = {1, 2}
s.add(3); s.discard(9); s.remove(1)
eq(s, {2, 3}, "add, discard, remove")
a, b = {1, 2, 3}, {2, 3, 4}
eq((a | b, a & b, a - b, a ^ b), ({1, 2, 3, 4}, {2, 3}, {1}, {1, 4}), "set operators")
eq((a.union(b), a.intersection(b), a.difference(b)), ({1, 2, 3, 4}, {2, 3}, {1}), "set methods")
check({2} <= a and a >= {1} and not (a <= b), "subset tests")
t = {5}; eq((t.pop(), len(t)), (5, 0), "set.pop")

# str methods
eq(("Ab".upper(), "Ab".lower(), "  x ".strip()), ("AB", "ab", "x"), "upper, lower, strip")
eq(("a,b,,c".split(","), "a b  c".split()), (["a", "b", "", "c"], ["a", "b", "c"]), "split")
eq("-".join(["a", "b"]), "a-b", "join")
check("hello".startswith("he") and "hello".endswith("lo"), "startswith and endswith")
eq(("hello".find("l"), "hello".find("z")), (2, -1), "find")
eq("aXbX".replace("X", "-"), "a-b-", "replace")

# method arguments, as in Python
eq(("a,b,c".split(sep=",", maxsplit=1), "banana".find("a", 2)), (["a", "b,c"], 3), "split and find arguments")
eq(("banana".count("a", 2), "aaa".replace("a", "b", 2), "xax".strip("x")), (2, "bba", "a"), "count, replace, strip")
check("abc".startswith("b", 1) and "abc".endswith(("x", "c")), "startswith and endswith arguments")
eq([1, 2, 1].index(1, 1), 2, "index with a start")
ws = ["ccc", "a", "bb"]; ws.sort(key=len); eq(ws, ["a", "bb", "ccc"], "sort key=")
eq("{:!>5}".format(3), "!!!!3", "'!' as a fill")
def again(x=lambda: again()):
    return x
eq(type(again()()), "function", "a default that calls its own function")
eq(f"{1234:08,} {-1234:09,}", "0,001,234 -0,001,234", "zeros with separators")
eq(f"{1.0:.3} {123.0:.3}", "1.0 1.23e+02", "a precision without a letter")
s = "a" * 60000
q = "a" * 20000
eq((s.count(q), s.find(q + "b"), q in s), (3, -1, True), "long repeating text")

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
