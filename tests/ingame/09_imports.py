# Test 9: imports carried in the blueprint. The blueprint holds the text of the
# library programs "testlib" and "counter", so this works even if you have no
# library programs with those names.
import testlib
import counter
import counter as c2
import math
import random
from testlib import double
from counter import bump, NAME as counter_name, count
from testlib import (NAME,
                     double as d2)

failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

eq(testlib.NAME, "testlib", "module variable")
eq((testlib.double(4), double(5), d2(6)), (8, 10, 12), "module functions")
eq(NAME, "testlib", "from ... import a variable")
eq(counter_name, "counter", "import ... as")
eq(counter.runs, 1, "a module's top-level code runs once")
eq(bump(), 1, "a function from a module")
eq(bump(by=2), 3, "keyword arguments to an imported function")
eq(counter.count, 3, "the module keeps its own state")
eq(c2.count, 3, "import as names the same module")
eq(count, 0, "from ... import copies a value at the import")
eq(counter.doubled(), 6, "a module that imports another module")
counter.count = 10
eq(counter.bump(), 11, "assign to a module variable")
def set_count(n):
    counter.count = n
    counter.count += 1
set_count(20)
eq((counter.count, counter.bump()), (21, 22), "a function assigns to a module variable")
eq(math.floor(2.5), 2, "import math does nothing")

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
