# Test 6: an import carried in the blueprint. The blueprint holds the text of
# "testlib", so this works even if you have no library program of that name.
import testlib
from testlib import double

failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

check(testlib.NAME == "testlib", "module variable")
check(testlib.double(4) == 8 and double(5) == 10, "module function")

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
