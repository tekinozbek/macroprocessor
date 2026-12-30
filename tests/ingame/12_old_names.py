# Test 12: names that became builtins later. Programs written before a builtin
# existed may use its name for their own things, and must keep working.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

def eq(got, want, what):
    if got != want:
        failed.append(what)
        print("FAIL:", what, "got", repr(got), "want", repr(want))

# handlers: a program's own on_gt, on_change and unhook
def on_gt(a, b):
    return a > b
eq(on_gt(3, 2), True, "a def called on_gt")
on_change = [1, 2]
eq(len(on_change), 2, "a variable called on_change")
def caller(unhook):
    return unhook * 2
eq(caller(4), 8, "a parameter called unhook")
unhook = "mine"
eq(unhook, "mine", "a global called unhook")

# the waits and handlers with "or equal"
def wait_gte(a, b):
    return a >= b
eq(wait_gte(3, 3), True, "a def called wait_gte")
wait_lte = 4
eq(wait_lte + 1, 5, "a variable called wait_lte")
def limits(on_lte, on_gte):
    return on_lte - on_gte
eq(limits(5, 3), 2, "parameters called on_lte and on_gte")

# quality_of
def quality_of(sig):
    return "my " + sig
eq(quality_of("x"), "my x", "a def called quality_of")

# display
def show(display):
    return display + 1
eq(show(2), 3, "a parameter called display")
display = [1, 2]
eq(display[1], 2, "a variable called display")

# ref
def make(ref):
    return ref + 1
eq(make(1), 2, "a parameter called ref")

# random and shared as plain names
def roll(random):
    return random * 3
eq(roll(2), 6, "a parameter called random")
shared = {"x": 1}
eq(shared["x"], 1, "a variable called shared")

# common names that are not keywords
print_count = 0
input_total = 5
type_name = type(1)
eq((print_count, input_total, type_name), (0, 5, "int"), "names that start like builtins")

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
