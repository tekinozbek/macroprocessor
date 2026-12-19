# Test 11: the run, pause, stop and reset signals. The processor below this one
# runs a counter that puts N on its output, one more every tick. Our green output
# goes to its input, and its output comes back to our green input.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

def n():
    return input.green.N

def send(name):
    # a control signal acts on the tick it turns on
    output.green["macroprocessor-" + name] = 1
    wait(5)
    output.green["macroprocessor-" + name] = 0
    wait(5)

check(wait_gt("N", 5, input.green, timeout=120) is not None, "the counter is running")

send("pause")
a = n()
wait(20)
check(n() == a and a > 0, "pause freezes the counter and keeps its output")

send("run")
b = n()
check(a < b < a + 20, "run continues from where it was paused")

send("stop")
check(n() == 0, "stop clears the outputs")
wait(20)
check(n() == 0, "a stopped program stays stopped")

send("run")
c = n()
check(0 < c < 20, "run starts a stopped program from the top")

wait_gt("N", 30, input.green, timeout=120)
send("reset")
d = n()
check(0 < d < 20, "reset starts a running program from the top")

# when two turn on in the same tick, only the stronger acts: pause beats run
output.green["macroprocessor-run"] = 1
output.green["macroprocessor-pause"] = 1
wait(5)
clear(output)
wait(5)
e = n()
wait(10)
check(n() == e, "pause wins over run")
send("run")
check(n() > e, "and run then continues")

# a signal that stays on does nothing more: run still works after a pause
output.green["macroprocessor-pause"] = 1
wait(5)
f = n()
wait(10)
check(n() == f, "pause held on")
output.green["macroprocessor-run"] = 1
wait(5)
check(n() > f, "run works while pause is still on")
clear(output)
wait(5)

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
