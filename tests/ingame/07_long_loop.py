# Test 7: a loop too long for one tick. It must spread over several ticks
# and still give the right answer.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

t = tick()
total = 0
for i in range(2000):
    total += i
check(total == 1999000, "the sum is right")
check(tick() > t, "the loop took more than one tick")
print("The loop took", tick() - t, "ticks")

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
