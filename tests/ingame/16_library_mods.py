# Test 16: programs of a library mod. The blueprint carries the text of
# boardlib.first and boardlib.second, so this works without a mod called
# boardlib, as it must when a player removes a library mod.
import boardlib.first
import boardlib.first as f
from boardlib import second
from boardlib.first import value

failed = []

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

eq(boardlib.first.value(), 42, "import boardlib.first")
eq(f.value(), 42, "import ... as")
eq(second.VALUE, 41, "from boardlib import")
eq(value(), 42, "from boardlib.first import")
eq(f.runs, 1, "its top-level code runs once")
second.VALUE = 9
eq(value(), 10, "every import is the same module")

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
