#!/usr/bin/env python3
"""Builds the in-game test board: a blueprint you paste into a game to check a build before a
release. Needs only Python 3.

    python tests/ingame/make_board.py      # writes tests/ingame/board.txt

The board has one Macroprocessor for each test program in this folder (01_*.py, 02_*.py, ...),
with a lamp above it, and a summary processor with its own lamp on the right. A lamp turns green
when its test passes and red when it fails. A dark lamp means the test stopped with an error or
never finished: open that processor to see why. The summary lamp is yellow while the tests run,
then green when all of them passed.

To use it: import board.txt as a blueprint, paste it, and connect one of its poles to power. The
programs are in the blueprint, so they start as soon as the processors are built.

Run this script again after you change a test, and commit board.txt with it.
"""
import base64
import glob
import json
import os
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))

# What a test needs besides its program. Tests not listed here need nothing.
#   feedback: a green wire from the processor's output back to its own input
#   red / green: signals a constant combinator puts on that input wire
#   imports: library programs the blueprint carries, { name: source }
EXTRAS = {
    "02_wires": {
        "red": [("virtual", "signal-A", 5), ("item", "iron-plate", 10), ("fluid", "water", 20)],
        "green": [("virtual", "signal-A", 7), ("virtual", "signal-B", 1)],
    },
    "03_outputs": {"feedback": True},
    "04_waits": {"feedback": True},
    "05_handlers_refs": {"feedback": True},
    "06_imports": {
        "imports": {"testlib": 'NAME = "testlib"\n\n\ndef double(x):\n    return 2 * x\n'},
    },
}

# defines.wire_connector_id
INPUT_RED, INPUT_GREEN, OUTPUT_RED, OUTPUT_GREEN = 1, 2, 3, 4
CIRCUIT_RED, CIRCUIT_GREEN, POLE_COPPER = 1, 2, 5

FACTORIO_VERSION = (2, 1, 25, 0)


def read(path):
    with open(path, encoding="utf-8-sig") as f:
        return f.read()


def build():
    tests = sorted(glob.glob(os.path.join(HERE, "[0-9][0-9]_*.py")))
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
        filters = [{"index": i + 1, "type": t, "name": name, "quality": "normal",
                    "comparator": "=", "count": count}
                   for i, (t, name, count) in enumerate(signals)]
        return add("constant-combinator", x, y, control_behavior={
            "sections": {"sections": [{"index": 1, "filters": filters}]},
        })

    def processor(x, title, source, imports=None):
        tags = {"macroprocessor_source": source}
        if imports:
            tags["macroprocessor_imports"] = imports
        return add("macroprocessor", x, 0, tags=tags, player_description=title)

    previous = None
    for i, path in enumerate(tests):
        name = os.path.splitext(os.path.basename(path))[0]
        extra = EXTRAS.get(name, {})
        x = 2 * i + 0.5
        p = processor(x, "Test " + name, read(path), extra.get("imports"))
        lamp(x, p)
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
        "label": "Macroprocessor test board",
        "description": "Paste, connect power, wait for the right-hand lamp. "
                       "Green: all tests passed.",
        "icons": [{"index": 1, "signal": {"type": "item", "name": "macroprocessor"}}],
        "entities": entities,
        "wires": wires,
        "version": (major << 48) | (minor << 32) | (patch << 16) | dev,
    }}


def main():
    data = json.dumps(build(), separators=(",", ":")).encode("utf-8")
    text = "0" + base64.b64encode(zlib.compress(data, 9)).decode("ascii")
    out = os.path.join(HERE, "board.txt")
    with open(out, "w", encoding="ascii", newline="\n") as f:
        f.write(text + "\n")
    print("Wrote", os.path.relpath(out), "(" + str(len(text)), "characters)")


if __name__ == "__main__":
    main()
