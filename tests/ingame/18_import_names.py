# Test 18: a blueprint can carry library programs with any name. The mod once took the
# name "entity" for a field of its own, and the program didn't compile.
import entity

if entity.NAME == "entity" and entity.double(4) == 8:
    output["signal-green"] = 1
    print("PASS")
else:
    output["signal-red"] = 1
    print("FAIL:", entity.NAME)
