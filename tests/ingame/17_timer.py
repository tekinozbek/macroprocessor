# Test 17: on_timer calls a function every n ticks.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

hits = []
start = tick()
h = on_timer(10, lambda: hits.append(tick() - start))
wait(35)
eq(hits, [10, 20, 30], "on_timer fires every 10 ticks")
eq(unhook(h), True, "unhook a timer")
wait(15)
eq(len(hits), 3, "a removed timer does not fire")

# two timers next to each other, and one that removes itself
fast = []
slow = []
once = []

def one_shot(h):
    once.append(1)
    unhook(h)

on_timer(5, lambda: fast.append(1))
on_timer(10, lambda: slow.append(1))
on_timer(3, one_shot)
wait(32)
eq((len(fast), len(slow), len(once)), (6, 3, 1), "timers next to each other")
unhook()
clear(output)
wait(2)

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
