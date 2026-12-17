# Macroprocessor

A Factorio 2.1 mod that adds a programmable combinator. You program it in a small
Python-like language, right inside the game.

```python
# Keep about 200 iron plates in a chest.
while True:
    have = input["iron-plate"]
    output.R = max(0, 200 - have)
    if have > 400:
        print(f"overfull: {have}")
    wait()
```

## Features

- A Python-like language with ints (32-bit, wrapping like the circuit network), floats, strings,
  f-strings, lists, tuples, dicts, sets, `if`/`while`/`for`, `def`, `lambda`, comprehensions, slicing
  and a `math` module.
- Read the circuit with `input`, `input.red` and `input.green`, and write to it with `output`,
  `output.red` and `output.green`. The red and green outputs can differ. You can read or write one
  signal (`input["iron-plate"]`, `output.A = 5`) or a whole wire at once (`output = input * 2`,
  `for sig, value in input.red:`).
- Functions are values. You get `lambda`, `sorted(xs, key=...)` and
  `wait_until(lambda: input.A > 5 and input.B == 0, timeout=600)`.
- Event waits such as `wait_gt("iron-plate", 100)`, `wait_change()` and `wait_any("A", "B")` sleep
  until the input changes. They cost (almost) nothing while waiting, take a `timeout=`, and return
  the signal and value that fired.
- Event handlers such as `on_lt("iron-plate", 100, refill)` and `on_change(input.red, print)` call
  a function when something happens on the input, while the program does its own work.
  `unhook(h)` removes one, and `output.set("E", 1)` writes an output from inside a lambda.
- A Library sidebar in the editor works like a file list: save programs by name and click one to
  load it into any processor. My programs are your own, and the Shared library is shared by your
  force. Both are saved with the map.
- `import hysteresis`, `import shared.hysteresis` or `from hysteresis import setup` uses another
  library program as a module. Save and deploy updates every processor that imports it.
- Run, Pause, Stop and Reset work like a media player, from the editor's buttons or from the
  Macroprocessor signals of the same names on the input. Pause freezes the program, its outputs and
  its timers. Run continues it.
- The editor has line numbers, marks the line a paused or failed program is on, and has
  auto-indent, a console, a Step button, breakpoints and a Debug pane with the signals and variables.
  The console shows `print()` output. Its command line runs one line of code with the current
  inputs. `help()` and `help(name)` explain every builtin.
- Each processor runs a fixed number of steps per tick (a map setting), so one processor can't
  slow the game down. Everything is kept in the save, and a running program continues after loading.
- Blueprints, copy/paste, clones, undo and death ghosts keep the program, and whether it was
  running or stopped.

## Usage

1. Research Circuit network, then craft a Macroprocessor (arithmetic combinator, constant
   combinator, 5 electronic circuits).
2. Place it and connect power. Connect wires to its input side, and to its output side for
   whatever reads its signals.
3. Click it to open the editor. Write a program and press **Run**. **Pause** freezes it, and
   **Run** continues it. **Stop** ends it and clears its outputs. **Reset** restarts it from the top.
4. Use the console line below the editor to try things out, for example `help()`, `input.red` or
   `sorted(input.red.keys())`. `cls()` clears the console.

The full language reference is in [`docs/language-spec.md`](docs/language-spec.md).
Example programs, such as a backup power switch and a train loader, are in [`examples/`](examples/).

The Instructions per tick map setting (default 32) sets how much each processor can do per tick.
Higher values make long computations finish sooner, but cost more UPS when many processors are busy.

To see what processors cost, look at the Cost section of the editor's Debug pane: the program
steps per tick and the script time per tick, averaged over the last second. Or type
`/macroprocessor-stats` in the chat: it times every processor for 5 seconds (or the number of
ticks you give it) and lists the busiest, with map links. Measuring only happens while an editor
is open or the command runs, and the times are from your own computer.

## Development

```
info.json, data.lua, settings.lua, control.lua
prototypes/   entity (main + hidden output combinators), item, recipe, technology, graphics, GUI styles;
              model.lua is generated from the Blender model
locale/en/    strings
graphics/     sprites and icons: the entity and item icon are rendered from blender/, the signal and
              button icons and the thumbnail come from graphics/generate.py (needs Pillow)
blender/      the 3D model and its render scripts (see blender/README.md)
docs/         language spec
script/       lexer, parser, compiler, VM (pure Lua), builtins, signal names, editor GUI, help text
tests/        plain-Lua unit tests: lua tests/run.lua (Lua 5.2+)
```

To work on the mod, link this folder into your Factorio mods folder as `macroprocessor`. On Windows:

```
mklink /J "%APPDATA%\Factorio\mods\macroprocessor" "<path to this folder>"
```

To build the mod zip, run `python package.py` (Python 3.8+, nothing to install). It writes
`dist/macroprocessor_<version>.zip`, taking the name and version from `info.json`. In a git
checkout it packs the tracked files as they are on disk, so commit first for a release build.
Files marked `export-ignore` in `.gitattributes` are left out, as with `git archive`: `blender/`,
`tests/`, `examples/`, the art generator and the thumbnail source. The script also leaves out itself
and `dist/`. `--list` shows what would be packed, and `--install` also copies the zip into
Factorio's mods folder.

The mod is written from scratch. It was inspired by fCPU, but fCPU's code is under a "Limited
Distribution Only" licence, so none of its code or art is used here.

## Building the experimental branch

The `experimental` branch has the newest work before it is released. **It is unsupported:** it can
have bugs, and saves made with it might not load in a release, or might lose programs or processor
state. Back up your save before trying it.

1. Get the branch: `git clone -b experimental https://github.com/tekinozbek/macroprocessor`, or
   download it from GitHub (Code > Download ZIP on the `experimental` branch) and unzip it.
2. In that folder, run `python package.py --install` (Python 3.8+). It builds the zip and copies it
   into Factorio's mods folder: `%APPDATA%\Factorio\mods` on Windows,
   `~/Library/Application Support/factorio/mods` on macOS, and `~/.factorio/mods` on Linux. For
   another mods folder (such as a Steam or portable install), pass it:
   `python package.py --install "D:\Games\Factorio\mods"`.
3. Move any other copy of Macroprocessor out of the mods folder. The script lists the ones it
   finds.

The experimental zip has the version of the last release, so it has the same file name as that
release. To go back to the release, download it again from the mod portal.

## License

MIT. See [`LICENSE`](LICENSE).
