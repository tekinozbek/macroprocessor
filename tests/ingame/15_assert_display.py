# Test 15: assert and display().
failed = []

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

# assert: a true one does nothing. (A false one pauses the program, so it isn't tried here.)
assert 1 < 2
assert [0], "a list with something in it is true"
assert 1 < 2, 1 // 0  # the message is only evaluated when it fails
def checked(x):
    assert x > 0, f"{x} is too low"
    return x
eq(checked(3), 3, "assert in a function")

# display() shows a text above the processor in Alt-mode and leaves the outputs alone
eq(display("Test", 5, sep=" = ", world=True, tag=False), None, "display gives None")
wait(2)
eq(len(output), 0, "display() writes no output")
display()

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
