# The test board's summary. The red wire joins the outputs of all the tests.
# Its lamp is yellow while the tests run, then green if all of them passed,
# or red if one failed or they did not all finish in time.
TESTS = {tests}

clear(output)
output["signal-yellow"] = 1
start = tick()
while True:
    red = input.red["signal-red"]
    green = input.red["signal-green"]
    if red > 0 or green == TESTS or tick() - start > 1800:
        break
    wait_change(input.red, timeout=60)

clear(output)
if red == 0 and green == TESTS:
    output["signal-green"] = 1
    print("All", TESTS, "tests passed")
else:
    output["signal-red"] = 1
    print(green, "of", TESTS, "tests passed, and", red, "failed.")
    print("Open the processors with a red or dark lamp to see why.")
