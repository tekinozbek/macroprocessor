# Test 2: statements and functions. Assignment, loops, comprehensions, def,
# lambda and global. Plain code, no wires.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

# assignment
a = b = 5
eq((a, b), (5, 5), "chained assignment")
a, b = 1, 2
a, b = b, a
eq((a, b), (2, 1), "swap")
(p, q), r = (1, 2), 3
eq(p + q + r, 6, "nested unpacking")
n = 10
n += 5; n -= 3; n *= 2; n //= 5; n %= 3; n **= 3
eq(n, 1, "augmented arithmetic")
n = 6
n &= 3; n |= 8; n ^= 1; n <<= 2; n >>= 1
eq(n, 22, "augmented bit operators")
f = 1
f /= 4
eq(f, 0.25, "/=")
xs = [0, 1, 2, 3, 4, 5]
xs[0] = 9
xs[-1] = 8
eq(xs, [9, 1, 2, 3, 4, 8], "item assignment")
xs[1:3] = ["a"]
eq(xs, [9, "a", 3, 4, 8], "slice assignment")
eq(xs[1:4:2], ["a", 4], "slice with a step")
eq(xs[-2:], [4, 8], "negative slice")
del xs[0]
eq(xs, ["a", 3, 4, 8], "del list item")
d = {"a": 1, "b": 2}
del d["a"]
eq(d, {"b": 2}, "del dict item")
d["b"] += 5
eq(d["b"], 7, "augmented item assignment")
gone = 1
del gone

# if, while, for, break, continue
def grade(v):
    if v < 0:
        return "neg"
    elif v == 0:
        return "zero"
    else:
        return "pos"
eq([grade(v) for v in (-1, 0, 1)], ["neg", "zero", "pos"], "if/elif/else")
total = 0
i = 0
while True:
    i += 1
    if i % 2 == 0:
        continue
    if i > 9:
        break
    total += i
eq(total, 25, "while with break and continue")
found = None
for k, v in {"x": 1, "y": 2}.items():
    if v == 2:
        found = k
        break
eq(found, "y", "for over dict items")
for i in range(3):
    pass
eq(i, 2, "the loop variable keeps its last value")
eq(["no", "yes"][1] if i == 2 else "no", "yes", "x if c else y")

# expressions
check(0 < 5 < 10 and not (0 < 15 < 10), "chained comparison")
eq(0 or "x", "x", "or returns an operand")
eq(3 and 4, 4, "and returns an operand")
eq([] or None, None, "or of two falsy values")
check(1 in [1, 2] and 3 not in [1, 2], "in and not in")
check([1] is not [1], "is not")
eq(-(-3), 3, "unary minus")

# comprehensions
eq([x * x for x in range(5) if x % 2 == 0], [0, 4, 16], "list comprehension with if")
eq([(x, y) for x in range(2) for y in "ab"], [(0, "a"), (0, "b"), (1, "a"), (1, "b")],
   "nested comprehension")
eq({k: v * 2 for k, v in {"a": 1}.items()}, {"a": 2}, "dict comprehension")
eq({x % 3 for x in range(10)}, {0, 1, 2}, "set comprehension")
[z for z in range(4)]
eq(z, 3, "the comprehension variable is not local")

# functions
def add(x, y=10):
    return x + y
eq(add(1), 11, "default argument")
eq(add(1, 2), 3, "positional arguments")
eq(add(y=1, x=5), 6, "keyword arguments")
def fresh(acc=[]):
    acc.append(1)
    return acc
fresh()
eq(fresh(), [1], "defaults are made again at each call")
def fact(k):
    return 1 if k <= 1 else k * fact(k - 1)
eq(fact(10), 3628800, "recursion")
count = 0
def bump():
    global count
    count += 1
bump(); bump()
eq(count, 2, "global")
shadow = "global"
def local_only():
    shadow = "local"
    return shadow
eq((local_only(), shadow), ("local", "global"), "a name assigned in a def is local")
def apply(fn, v):
    return fn(v)
eq(apply(abs, -3), 3, "a builtin as a value")
g = add
eq(g(1), 11, "a function as a value")
ops = {"+": lambda m, n: m + n, "*": lambda m, n: m * n}
eq(ops["*"](3, 4), 12, "lambdas in a dict")
eq(sorted(["bb", "a", "ccc"], key=len), ["a", "bb", "ccc"], "key=len")
def makers():
    return [lambda: i for i in range(3)]
eq([m() for m in makers()], [0, 1, 2], "a lambda in a def copies the locals it uses")
top = [lambda: j for j in range(3)]
eq([m() for m in top], [2, 2, 2], "a lambda at the top level reads globals live")
fib = lambda k: k if k < 2 else fib(k - 1) + fib(k - 2)
eq(fib(10), 55, "a top-level lambda can call itself")

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
