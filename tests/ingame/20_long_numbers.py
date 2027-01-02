# Test 20: int() of texts with many digits. The result wraps at 32 bits, like all ints.
failed = []

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

eq(int("9007199254740993"), 1, "2 ** 53 + 1")
eq(int("-9007199254740993"), -1, "-(2 ** 53 + 1)")
eq(int("123456789012345678901234567890"), 1312754386, "30 digits")
eq(int("9" * 400), -1, "400 digits")
eq(int("2147483648"), -2147483648, "one too many")
eq(int("-42"), -42, "a short one")

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
