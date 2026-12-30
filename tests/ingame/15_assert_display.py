# Test 15: assert.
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

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
