# Test 10: step costs. Each processor runs a fixed number of steps per tick, so
# these programs take a fixed number of ticks. If a change makes one of them
# faster or slower, programs that count on their timing could break.
# This needs the default map setting of 32 instructions per tick.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

def ticks(f):
    wait()  # start at the beginning of a tick
    t = tick()
    f()
    return tick() - t

def loop():
    total = 0
    for i in range(2000):
        total += i
    check(total == 1999000, "the sum is right")

def calls():
    def_count = 0
    for i in range(100):
        def_count += abs(-i) + len("ab")

def collections():
    xs = list(range(500))
    ys = sorted(xs, reverse=True)
    d = {}
    for x in ys[:50]:
        d[x] = str(x)
    s = ",".join(d.values())

def strings():
    out = ""
    for i in range(50):
        out = out + f"{i:03d};"

def wires():
    for i in range(50):
        v = input.A + len(input) + input.red["iron-plate"]
        output.green.A = i

def whole_wires():
    for i in range(20):
        output.green = {"signal-A": i, "signal-B": i * 2, "iron-plate": 3}
        x = dict(input)

PINNED = {"loop": 438, "calls": 37, "collections": 38, "strings": 19, "wires": 19, "whole_wires": 10}
for name, f in [("loop", loop), ("calls", calls), ("collections", collections),
                ("strings", strings), ("wires", wires), ("whole_wires", whole_wires)]:
    n = ticks(f)
    if n != PINNED[name]:
        check(False, name + " took " + str(n) + " ticks, not " + str(PINNED[name]))
clear(output)
wait(2)

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
