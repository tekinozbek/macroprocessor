# Test 1: values. Numbers, strings, None, lists, tuples, dicts and sets, and how
# they print. Plain code, no wires.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

# ints are 32-bit and wrap, like signals
eq(2147483647 + 1, -2147483648, "+ wraps")
eq(-2147483648 - 1, 2147483647, "- wraps")
eq(65536 * 65536, 0, "* wraps")
eq(7 // 2, 3, "//")
eq(-7 // 2, -4, "// rounds down")
eq(-7 % 3, 2, "% takes the sign of the divisor")
eq(7 % -3, -2, "% with a negative divisor")
eq(2 ** 10, 1024, "**")
eq(2 ** -1, 0.5, "** with a negative power")
eq(0x1F + 0b101 + 0o17 + 1_000, 1051, "hex, binary, octal and _ literals")
eq(0xFFFFFFFF, -1, "0xFFFFFFFF is -1")
eq((6 & 3, 6 | 3, 6 ^ 3, ~5), (2, 7, 5, -6), "bit operators")
eq((1 << 4, -16 >> 2, 1 << 31), (16, -4, -2147483648), "shifts")

# floats
eq(7 / 2, 3.5, "/ gives a float")
eq(6 / 2, 3.0, "/ always gives a float")
eq(type(6 / 2), "float", "type of 6 / 2")
eq(0.1 + 0.2, 0.30000000000000004, "float addition")
eq(1.5 // 1, 1.0, "// on a float")
eq(7.5 % 2, 1.5, "% on a float")
eq((1 % 0.1, 1 // 0.1, 1e17 % 3), (0.09999999999999995, 9.0, 1.0), "% and // on floats, as in Python")
eq((-7.5 % 2, 7.5 % -2, 5 % -math.inf), (0.5, -0.5, -math.inf), "% takes the sign of the divisor, floats")
eq((.5, 1e3, 2.5e-3), (0.5, 1000.0, 0.0025), "float literals")
check(1 == 1.0 and 1.0 == True, "1 == 1.0 == True")

# bools act as 1 and 0
eq(True + True, 2, "True + True")
eq(True * 5, 5, "True * 5")
eq(not 0, True, "not 0")
eq(1 if [] else 2, 2, "an empty list is false")
eq(bool("") or bool({}) or bool(()) or bool(0.0) or bool(None), False, "falsy values")

# strings
eq(len("a\tb\n\\"), 5, "escapes")
eq(repr("a\tb"), "'a\\tb'", "repr of a tab")
eq('it\'s', "it's", "\\'")
eq("ab" "cd", "abcd", "adjacent literals are joined")
eq("ab" * 3, "ababab", "str * int")
eq("hello"[1], "e", "str index")
eq("hello"[-1], "o", "negative index")
eq("hello"[1:3], "el", "str slice")
eq("hello"[::-1], "olleh", "str reversed")
check("ell" in "hello" and "z" not in "hello", "in on strings")
check("abc" < "abd" and "B" < "a", "string order")
eq(len("hello"), 5, "len of a string")

# None
x = None
check(x is None and not (x is not None), "is None")
def nothing():
    pass
check(nothing() is None, "a function without return gives None")

# lists, tuples, dicts and sets
xs = [1, 2, 3]
ys = xs
ys.append(4)
eq(xs, [1, 2, 3, 4], "lists are shared, not copied")
eq([1, 2] + [3], [1, 2, 3], "list +")
eq([0] * 3, [0, 0, 0], "list *")
eq((1, 2) + (3,), (1, 2, 3), "tuple +")
check([1, 2] < [1, 3] and (1, 2) < (2,), "list and tuple order")
d = {"b": 1, "a": 2}
d["c"] = 3
eq(list(d), ["b", "a", "c"], "dicts keep insertion order")
d2 = {1: "int", 1.5: "float", True: "bool", None: "none", (1, 2): "tuple"}
eq(d2[1], "bool", "1 and True are the same key")
eq(d2[(1, 2)], "tuple", "tuple keys")
eq(d2[None], "none", "None as a key")
eq(len(d2), 4, "dict length")
s = {3, 1, 2, 1}
eq(len(s), 3, "sets drop repeats")
check(2 in s and 5 not in s, "in on a set")
eq(list(range(2, 10, 3)), [2, 5, 8], "range with a step")
eq(list(range(5, 0, -2)), [5, 3, 1], "range counting down")

# how values print: programs that print must keep printing the same text
eq(repr(1.0), "1.0", "repr of 1.0")
eq(str(1e20), "1e+20", "str of 1e20")
eq(str(1.5e-5), "1.5e-05", "str of 1.5e-05")
eq(str(2 ** 0.5), "1.4142135623730951", "str of sqrt(2)")
eq(str(math.inf), "inf", "str of inf")
eq(str(-math.inf), "-inf", "str of -inf")
eq(str(True), "True", "str of True")
eq(str(None), "None", "str of None")
eq(repr("it's"), '"it\'s"', "repr of a string with a quote")
eq(repr("a\nb"), "'a\\nb'", "repr of a string with a newline")
eq(str([1, "a", 2.5, None, True]), "[1, 'a', 2.5, None, True]", "str of a list")
eq(str((1,)), "(1,)", "str of a one-item tuple")
eq(str(()), "()", "str of an empty tuple")
eq(str({"a": 1, 2: [3]}), "{'a': 1, 2: [3]}", "str of a dict")
eq(str(set()), "set()", "str of an empty set")
eq(str({5}), "{5}", "str of a set")
eq(str(range(3)), "range(0, 3)", "str of a range")
loop = [1]
loop.append(loop)
eq(str(loop), "[1, [...]]", "a list that holds itself")
eq(type(1), "int", "type int")
eq(type("s"), "str", "type str")
eq(type(None), "NoneType", "type None")
eq(type(True), "bool", "type bool")
eq([type(v) for v in ([], (), {}, set(), range(1))], ["list", "tuple", "dict", "set", "range"],
   "type of collections")

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
