# Helper for test 11: a counter that test 11 runs, pauses, stops and resets with
# the circuit control signals. It counts up by 1 every tick on output signal N.
n = 0
while True:
    n += 1
    output.N = n
    wait()
