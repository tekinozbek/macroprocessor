#!/usr/bin/env python3
"""Builds the in-game test board: a blueprint you paste into a game to check a build before a
release. Needs only Python 3.

    python tests/ingame/make_board.py      # writes blueprint.txt and blueprint_quality.txt

The board has one Macroprocessor for each test program in this folder (01_*.py, 02_*.py, ...),
with a lamp above it (and for some tests a helper program from helpers/ below it), and a summary processor with its own lamp on the right. A lamp turns green
when its test passes and red when it fails. A dark lamp means the test stopped with an error or
never finished: open that processor to see why. The summary lamp is yellow while the tests run,
then green when all of them passed.

There are two boards. blueprint.txt works in any game. blueprint_quality.txt has every test of
blueprint.txt and also the tests that need the quality mod (uncommon, rare, epic and legendary signals). Use it
in a game with the quality mod on.

To use one: import it as a blueprint, paste it, and connect one of its poles to power. The
programs are in the blueprint, so they start as soon as the processors are built.

Library programs that a test imports are in lib/ (lib/testlib.py is "testlib"). The blueprint
carries their text, so the board works without them in your library.

The blueprints are built files, so git ignores them: run this script to make them. `lua tests/run.lua`
checks that every program here compiles.
"""
import base64
import glob
import json
import os
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))

# What a test needs besides its program. Tests not listed here need nothing.
#   feedback: a green wire from the processor's output back to its own input
#   red / green: signals a constant combinator puts on that input wire,
#                (type, name, count) or (type, name, count, quality)
#   imports: names of library programs in lib/ that the blueprint carries
#   partner: a helper program in helpers/, on a processor below the test. The test's green
#            output goes to the helper's input, and the helper's green output to the test's input.
#   quality: needs the quality mod, so it is only on blueprint_quality.txt
EXTRAS = {
    "04_wires": {
        "red": [("virtual", "signal-A", 5), ("virtual", "signal-0", 3), ("item", "iron-plate", 10),
                ("item", "stone-furnace", 2), ("fluid", "water", 20)],
        "green": [("virtual", "signal-A", 7), ("virtual", "signal-B", 1), ("virtual", "signal-red", 4)],
    },
    "05_outputs": {"feedback": True},
    "06_waits": {"feedback": True},
    "07_handlers": {"feedback": True},
    "08_refs": {"feedback": True},
    "09_imports": {"imports": ["testlib", "counter"]},
    "10_steps": {"feedback": True},
    "11_control": {"partner": "11_control_target"},
    "13_quality": {
        "quality": True,
        "feedback": True,
        "red": [("virtual", "signal-A", 10)] + [
            ("item", "iron-plate", n + 1, q)
            for n, q in enumerate(["normal", "uncommon", "rare", "epic", "legendary"])],
    },
    "14_limits": {"feedback": True},
    "16_library_mods": {"imports": ["boardlib.first", "boardlib.second"]},
    "18_import_names": {"imports": ["entity"]},
    "19_busy_wire": {"feedback": True},
}

BOARDS = {"blueprint.txt": False, "blueprint_quality.txt": True}

# defines.wire_connector_id
INPUT_RED, INPUT_GREEN, OUTPUT_RED, OUTPUT_GREEN = 1, 2, 3, 4
CIRCUIT_RED, CIRCUIT_GREEN, POLE_COPPER = 1, 2, 5

FACTORIO_VERSION = (2, 1, 25, 0)


def read(path):
    with open(path, encoding="utf-8-sig") as f:
        return f.read()


def test_name(path):
    return os.path.splitext(os.path.basename(path))[0]


def build(with_quality):
    tests = [path for path in sorted(glob.glob(os.path.join(HERE, "[0-9][0-9]_*.py")))
             if with_quality or not EXTRAS.get(test_name(path), {}).get("quality")]
    entities, wires = [], []

    def add(name, x, y, **fields):
        e = {"entity_number": len(entities) + 1, "name": name, "position": {"x": x, "y": y}}
        e.update(fields)
        entities.append(e)
        return e["entity_number"]

    def lamp(x, processor):
        n = add("small-lamp", x, -1.5, control_behavior={
            "circuit_enabled": True,
            "circuit_condition": {
                "first_signal": {"type": "virtual", "name": "signal-anything"},
                "comparator": ">",
                "constant": 0,
            },
            "use_colors": True,
            "color_mode": 0,  # color_mapping: the lamp takes the colour of a colour signal
        })
        wires.append([n, CIRCUIT_GREEN, processor, OUTPUT_GREEN])

    def constant(x, y, signals):
        filters = [{"index": i + 1, "type": s[0], "name": s[1],
                    "quality": s[3] if len(s) > 3 else "normal",
                    "comparator": "=", "count": s[2]}
                   for i, s in enumerate(signals)]
        return add("constant-combinator", x, y, control_behavior={
            "sections": {"sections": [{"index": 1, "filters": filters}]},
        })

    def processor(x, title, source, imports=None, y=0):
        tags = {"macroprocessor_source": source}
        if imports:
            tags["macroprocessor_imports"] = imports
        return add("macroprocessor", x, y, tags=tags, player_description=title)

    previous = None
    for i, path in enumerate(tests):
        name = test_name(path)
        extra = EXTRAS.get(name, {})
        x = 2 * i + 0.5
        imports = {m: read(os.path.join(HERE, "lib", m + ".py")) for m in extra.get("imports", [])}
        p = processor(x, "Test " + name, read(path), imports)
        lamp(x, p)
        if "partner" in extra:
            helper = extra["partner"]
            h = processor(x, "Helper " + helper, read(os.path.join(HERE, "helpers", helper + ".py")), y=3)
            wires.append([p, OUTPUT_GREEN, h, INPUT_GREEN])
            wires.append([h, OUTPUT_GREEN, p, INPUT_GREEN])
        if extra.get("feedback"):
            wires.append([p, OUTPUT_GREEN, p, INPUT_GREEN])
        if "red" in extra:
            c = constant(x, 1.5, extra["red"])
            wires.append([c, CIRCUIT_RED, p, INPUT_RED])
        if "green" in extra:
            c = constant(x, 2.5, extra["green"])
            wires.append([c, CIRCUIT_GREEN, p, INPUT_GREEN])
        # the red wire joins every test's output, and goes on to the summary's input
        if previous:
            wires.append([previous, OUTPUT_RED, p, OUTPUT_RED])
        previous = p

    x = 2 * len(tests) + 2.5
    summary = read(os.path.join(HERE, "summary.py")).replace("{tests}", str(len(tests)))
    s = processor(x, "Test board summary", summary)
    lamp(x, s)
    wires.append([previous, OUTPUT_RED, s, INPUT_RED])

    # medium poles in the gaps between the columns, every 6 tiles, wired together
    poles = []
    px = 1.5
    while px - 6 < x:
        poles.append(add("medium-electric-pole", px, 0.5))
        px += 6
    for a, b in zip(poles, poles[1:]):
        wires.append([a, POLE_COPPER, b, POLE_COPPER])

    major, minor, patch, dev = FACTORIO_VERSION
    return {"blueprint": {
        "item": "blueprint",
        "label": "Macroprocessor test board" + (" (quality)" if with_quality else ""),
        "description": "Paste, connect power, wait for the right-hand lamp. "
                       "Green: all tests passed.",
        "icons": [{"index": 1, "signal": {"type": "item", "name": "macroprocessor"}}],
        "entities": entities,
        "wires": wires,
        "version": (major << 48) | (minor << 32) | (patch << 16) | dev,
    }}


def main():
    for file, with_quality in BOARDS.items():
        data = json.dumps(build(with_quality), separators=(",", ":")).encode("utf-8")
        text = "0" + base64.b64encode(zlib.compress(data, 9)).decode("ascii")
        out = os.path.join(HERE, file)
        with open(out, "w", encoding="ascii", newline="\n") as f:
            f.write(text + "\n")
        print("Wrote", os.path.relpath(out), "(" + str(len(text)), "characters)")

if __name__ == "__main__":
    main()
