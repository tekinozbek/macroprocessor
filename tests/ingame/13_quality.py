# Test 13: signal quality. Needs the quality mod, so it is only on blueprint_quality.txt.
# A constant combinator puts these on the red input wire:
# signal-A = 10, and iron-plate in each quality: normal 1, uncommon 2, rare 3,
# epic 4, legendary 5. A green wire loops the output back to the input.
failed = []

def check(ok, what):
    if not ok:
        failed.append(what)
        print("FAIL:", what)

def names(w):
    return sorted(w.keys())

wait(2)  # signals from a combinator built in the same tick arrive a tick later
red = input.red
check(red["iron-plate"] == 1, "a name without @ is normal quality")
check(red["iron-plate@rare"] == 3, "read a signal by quality")
check(red["iron-plate@legendary"] == 5, "read legendary")
check(names(red.quality("normal")) == ["iron-plate", "signal-A"], "w.quality(name)")
check(dict(red.quality("rare")) == {"iron-plate@rare": 3}, "w.quality(rare)")
check(names(red.quality(">=", "rare")) ==
      ["iron-plate@epic", "iron-plate@legendary", "iron-plate@rare"], "w.quality(>=)")
check(names(red.quality(">", "epic")) == ["iron-plate@legendary"], "w.quality(>)")
check(names(red.quality("<", "rare")) ==
      ["iron-plate", "iron-plate@uncommon", "signal-A"], "w.quality(<)")
check(len(red.quality("<=", "uncommon")) == 3, "w.quality(<=)")
check(len(red.quality("!=", "normal")) == 4, "w.quality(!=)")
check(len(red.quality(">=", "uncommon").quality("<=", "epic")) == 3, "chained quality()")
check(sum(red.quality(">=", "uncommon").values()) == 14, "add up the better ones")
check(quality_of("iron-plate@epic") == "epic", "quality_of")
check(quality_of("iron-plate") == "normal", "quality_of without @")
check(sorted([quality_of(s) for s, v in red.quality(">", "rare")]) ==
      ["epic", "legendary"], "quality_of on wire names")

# write signals with quality and read them back on the green wire
output.green["iron-plate@epic"] = 7
output.green["iron-plate"] = 8
wait(2)
check(input.green["iron-plate@epic"] == 7, "write a signal with quality")
check(input.green["iron-plate"] == 8, "normal is kept apart from epic")
check(dict(input.green.quality("epic")) == {"iron-plate@epic": 7}, "quality() on fed-back signals")
clear(output)
wait(2)

if failed:
    output["signal-red"] = 1
else:
    output["signal-green"] = 1
    print("PASS")
