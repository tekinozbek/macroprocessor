-- Programs like the ones players write. tests/releases.lua runs them on every released version, saves
-- the game in the middle of their work, loads the save in this version and checks that they carry on.
-- Together they use every instruction of the VM (checked there too), and stop in every kind of place:
-- in loops, nested calls, waits, handlers. Most never end.
--
-- { name, source, since = first version that can compile it, imports = { name = source },
--   feedback = true: the green output goes back to the green input,
--   control = true: a stop signal is on the red wire all the time, since before the processor was built,
--   state = what else the mod keeps about the processor }
-- Don't edit a program once it is in a release: add another one. (1.0.0 and 1.1.0 know signals only by
-- their full names in strings, such as "signal-A".)
return {

{ "latch", [==[
low, high = 50, 200
on = False
while True:
    level = input["iron-plate"]
    if level < low:
        on = True
    elif level > high:
        on = False
    else:
        pass
    output.S = 1 if on else 0
    wait()
]==] },

{ "loops", [==[
total = 0
rounds = 0
while True:
    rounds += 1
    for i in range(12):
        if i % 5 == 4:
            continue
        total += i
        for j in range(10, 0, -3):
            total ^= j << (i & 7)
            if j == 4 and i == 9:
                break
        output.T = total
    for name in ["A", "B", "iron-plate"]:
        output.red[name] = input[name] + rounds
        wait()
    for x in (1.5, 2.25):
        wait(2)
    for c in "ab":
        wait()
    for k, v in {"x": 1, "y": 2}.items():
        total += v
        wait()
    for sig, v in input.red:
        total -= v
        wait()
]==] },

{ "calls", [==[
depth = 0
def fact(n, acc=1):
    global depth
    if n <= 1:
        depth += 1
        return acc
    return fact(n - 1, acc * n)

def walk(items, level=0, seen=[]):
    out = 0
    for item in items:
        if type(item) == "list":
            out += walk(item, level + 1)
        else:
            out += item * (level + 1)
            wait()
    seen.append(level)
    return out + len(seen)

def nothing():
    x = 1
    del x

while True:
    output.F = fact(12)
    output.W = walk([1, [2, [3, 4], 5], [[6]], 7])
    output.D = depth
    nothing()
    walk(level=2, items=[1])
]==] },

{ "collections", [==[
queue = []
counts = {}
names = set()
grid = [[0] * 4 for _ in range(3)]
step = 0
while True:
    step += 1
    queue.append(step * 7 % 11)
    if len(queue) > 6:
        queue.pop(0)
    counts[step % 5] = counts.get(step % 5, 0) + 1
    counts[(step % 3, "t")] = step
    counts[step % 5] += 2
    names.add("n" + str(step % 9))
    names.discard("n4")
    grid[step % 3][step % 4] += step
    if step % 4 == 0:
        del counts[step % 5]
        queue[1:3] = [step, step + 1]
        del queue[0]
        queue[0] = -1
    a, (b, c) = step, (step + 1, [step])
    first = second = a + b
    evens = [x for x in queue if x % 2 == 0]
    pairs = {x: y for x, y in zip(queue, reversed(queue))}
    squares = {x * x for x in queue}
    output.A = sum(evens) + len(pairs) + len(squares) + first
    output.B = sum(queue[::2]) + max(queue) - min(queue)
    output.C = sum([sum(row) for row in grid]) + len(names)
    if step % 10 == 0:
        print(queue, counts, sorted(names), grid)
        queue.sort(reverse=True)
        queue.insert(2, step)
    wait()
]==] },

{ "sorting", [==[
data = [(i * 37 % 101, str(i)) for i in range(40)]
n = 0
while True:
    n += 1
    by_name = sorted(data, key=lambda p: p[1])
    by_value = sorted(data, key=lambda p: (p[0] + n) % 17, reverse=True)
    top = max(data, key=lambda p: p[0] ^ n)
    low = min(data, key=lambda p: p[0] ^ n)
    data.sort(key=lambda p: -p[0])
    output.A = by_name[n % 40][0]
    output.B = by_value[0][0]
    output.C = top[0] * 1000 + low[0]
]==] },

{ "wires", [==[
while True:
    output = input
    wait()
    output.red = input.green * 2
    output.green = input.red - input.green
    wait()
    snap = input.red
    clear(output.red)
    output.green += input.red
    output.red.A -= 1
    output.red.A = snap["signal-A"] + len(snap)
    output.X = output.green.Q
    wait()
    total = 0
    for sig, v in input:
        total += v
    if "iron-plate" in input.red and input.red != input.green:
        total = -total
    name = "copper-" + "plate"
    output[name] = total
    output.red[name] += input[name]
    output["signal-T"] = output[name] + sum(output.red.values())
    wait()
    clear(output)
]==] },

{ "numbers", [==[
x = 1
f = 0.5
while True:
    x = x * 1103515245 + 12345
    f = (f * 1.7 + 0.3) % 5.0
    a = (x >> 16) & 32767
    b = ~a | 5
    c = -a // 7 + a % -7 + (a ** 2) % 1000
    ok = 0 < a < 30000 and not (a == b) or f >= 2.5
    d = math.floor(f) if ok else round(f * 10, 1)
    output.A = a
    output.B = b
    output.C = c
    output.D = d
    x += 1; x -= 2; x *= 3; x |= 1; x &= 2147483647; x ^= 7; x <<= 1; x >>= 1
    f /= 2; f += 1; f **= 1
    x //= 1; x %= 1000003
    wait()
]==] },

{ "text", [==[
n = 0
line = ""
while True:
    n += 1
    line += str(n % 10)
    if len(line) > 20:
        line = line[10:]
    print(f"{n:04d} {line!r:>25} {n / 3:.2f} {n * 1000:,}")
    words = "one two three".split()
    print("-".join(words), words[n % 3].upper(), "{0}:{1}".format(n, line.replace("1", "")), sep=" | ")
    print("x", end="")
    wait(3)
]==] },

{ "wait_plain", [==[
n = 0
while True:
    n += 1
    output.N = n
    wait(7)
]==] },

{ "wait_signal", [==[
while True:
    r = wait_signal("signal-A", timeout=9)
    if r is None:
        output.T = tick()
    else:
        name, v = r
        output.V = v
]==] },

{ "wait_change", [==[
n = 0
while True:
    changes = wait_change(input.red)
    n += len(changes)
    output.N = n
    print(changes)
]==] },

{ "wait_compare", [==[
while True:
    print(wait_gt("signal-A", 12))
    print(wait_lt(input.red.A, 5))
    print(wait_eq("signal-B", 3, input.green, timeout=40))
    print(wait_neq("signal-B", 3, input.green, timeout=40))
]==] },

{ "wait_any", [==[
while True:
    print(wait_any("signal-Z", "signal-B", "signal-A", timeout=30))
    print(wait_gt(ANY_SIGNAL, 100, input.red, timeout=30))
    print(wait_gt(EVERY_SIGNAL, 0, input.red, timeout=5))
    print(wait_neq(ANY_SIGNAL, 0, input.green))
    wait_signal(ANY_SIGNAL, input.red)
]==] },

{ "wait_until", [==[
def ready(limit):
    v = input.A
    return v if v > limit else None

while True:
    print(wait_until(lambda: ready(10)))
    print(wait_until(lambda: input.A < 5 and input.red.B == 0, timeout=15))
    wait(2)
]==] },

{ "wait_nested", [==[
def slow():
    wait(4)
    wait_until(lambda: input.A > 14, timeout=9)
    return input.A > 1000

n = 0
while True:
    n += 1
    print(n, wait_until(slow, timeout=11))
    x = n + wait_gt("signal-A", 3)[1]
    output.X = x
]==] },

{ "wait_empty", [==[
while True:
    wait_empty(input.green, timeout=25)
    output.E = tick()
    got = wait_nonempty(input.green)
    output.N = len(got)
    wait_power()
    wait(5)
]==], since = "v1.1.0" },

{ "handlers", [==[
hits = 0
last = None
def on_high(sig, v):
    global hits, last
    hits += 1
    last = sig
    for i in range(20):
        hits += i & 1
    output.H = hits

def once(sig, v, h):
    print("once", sig, v)
    unhook(h)

on_gt("A", 12, on_high)
on_lt(input.red.A, 5, lambda sig, v: output.set("L", v))
on_signal("B", input.green, once)
on_change(input.red, lambda c: print(len(c)))
on_any("B", "Z", lambda: output.red.set("Y", tick()))
on_eq("A", 7, print)
on_neq("A", 7, input.red, lambda: None)
n = 0
while True:
    n += 1
    output.N = n
    wait(4)
]==], since = "v1.2.0" },

{ "handlers_only", [==[
def big(sigs):
    total = 0
    for sig, v in sigs:
        total += v
        for i in range(8):
            total += 1
    output.T = total

on_change(input.red, big)
on_change(input.green, big)
on_empty(input.green, lambda: output.set("E", tick()))
on_nonempty(input.green, lambda s: output.set("E", 0))
on_gt(EVERY_SIGNAL, 0, input.red, lambda s: output.set("P", len(s)))
on_power(lambda: print("power"))
]==], since = "v1.2.0" },

{ "functions", [==[
def make(k):
    base = k * 2
    return [lambda x: x + base, lambda x: x * k, abs]

ops = {"+": lambda a, b: a + b, "-": lambda a, b: a - b, "max": max}
fs = make(3) + make(5)
n = 0
while True:
    n += 1
    total = 0
    for f in fs:
        total += f(n)
        wait()
    for name in ops:
        total = ops[name](total, n)
    output.T = total
]==] },

{ "random", [==[
random.seed(42)
bag = list(range(10))
while True:
    random.shuffle(bag)
    output.A = random.randint(-100, 100)
    output.B = random.choice(bag)
    output.C = int(random.random() * 1000) + int(random.uniform(5, 9))
    output.D = bag[0] * 10 + bag[9]
    wait(2)
]==] },

{ "random_unseeded", [==[
while True:
    output.A = random.randint(0, 1000000)
    wait(2)
]==] },

{ "delete", [==[
def f(n):
    tmp = [n, n + 1]
    del tmp[0]
    m = tmp[0]
    del tmp
    return m

while True:
    big = f(tick())
    output.B = big
    del big
    wait()
]==] },

{ "conditions", [==[
def side(x):
    global calls
    calls += 1
    return x

calls = 0
while True:
    a = input.A
    r = side(a > 3) and side(a < 12) or side(a == 14)
    s = 0 <= side(a) < 8 <= side(a + 8)
    t = a if not r else (None if s else -a)
    output.C = calls
    output.R = r
    output.S = s
    output.T = 0 if t is None else t
    output.U = a in [1, 2, 3, 5, 8, 13] and a not in (5, 8)
    if t is not None and not s:
        wait()
    wait()
]==] },

{ "refs", [==[
def add(src, dst):
    dst = ref(dst)
    dst.A = src.A + dst.A
    dst["iron-plate"] = src["iron-plate"]
    dst.set("B", src.B)

a = ref(input.red.A)
w = ref(output.green)
name = "signal-" + "B"
b = ref(input[name])
on_gt(a, 12, lambda: output.red.set("H", a + 1))
while True:
    add(ref(input), w)
    if a > 10:
        clear(w)
    w.C += 1
    ref(output).red = {"signal-Z": a}
    w["E"] = b
    print(a, b, w)
    wait_change(ref(input.red), timeout=6)
    wait_neq(b, 0, timeout=3)
]==], since = "v1.3.0" },

{ "quality", [==[
while True:
    output.red = input.red.quality(">=", "rare")
    output.green = input.red.quality("normal")
    for sig, v in input.red:
        if quality_of(sig) == "epic":
            output.E = v
    wait(3)
]==], since = "v1.3.1" },

{ "imports", [==[
import counter
import counter as c
from limits import clamp as fit, LOW
count = 0
while True:
    count += 1
    counter.bump(count % 3)
    output.N = fit(c.total)
    output.L = LOW
    c.total %= 50
    wait()
]==], since = "v1.3.0", imports = {
  counter = "total = 0\ndef bump(by=1):\n    global total\n    total += by\n    return total\n",
  limits = "import counter\nLOW = 5\nHIGH = 40\ndef clamp(x):\n    wait()\n    return max(LOW, min(x, HIGH))\n" } },

{ "feedback", [==[
output.green.C = 1
while True:
    wait_change(input.green, timeout=8)
    output.green.C = (input.green.C * 5 + input.red.A) % 97
]==], feedback = true },

{ "long_wait", [==[
wait(300)
output.L = tick()
]==] },

{ "held_signal", [==[
n = 0
while True:
    n += 1
    output.N = n
    wait()
]==], control = true },

{ "breakpoint", [==[
n = 0
while True:
    n += 1
    if n == 40:
        output.A = n
    wait()
]==], state = { breakpoints = { [5] = true } } },

{ "kept_state", [==[
while True:
    wait()
]==], state = { draft = "draft = 1\n", lib_name = "kept" } },

{ "finished", [==[
output.A = 5
print("done")
]==] },

{ "halted", [==[
def stop():
    output.A = 6
    halt()
stop()
]==] },

{ "or_equal", [==[
hits = 0
def full(sig, v):
    global hits
    hits += 1
    output.H = hits

on_gte("A", 12, full)
on_lte(input.red.A, 3, lambda sig, v: output.set("L", v))
on_gte(EVERY_SIGNAL, 1, input.green, lambda s: output.set("P", len(s)))
while True:
    print(wait_gte("A", 14))
    print(wait_lte(ref(input.red.A), 5))
    print(wait_gte(ANY_SIGNAL, 100, input.red, timeout=30))
    print(wait_lte(EVERY_SIGNAL, 200, input.red, timeout=5))
]==], since = "v1.3.3" }, -- (the first release after 1.3.2, whatever its number)

{ "failed", [==[
output.A = 7
wait(3)
xs = [1, 2]
x = xs[5]
]==] },

}
