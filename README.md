# Macroprocessor

A Factorio mod that adds a programmable combinator. You program it in a small Python-like
language, right inside the game.

```python
# Keep a mall stocked: ask for whatever is furthest below its target.
targets = {"iron-plate": 400, "copper-plate": 400, "steel-plate": 100}

def most_needed():
    missing = {item: goal - input[item] for item, goal in targets.items()}
    item = max(missing, key=lambda i: missing[i])
    return item, missing[item]

# Runs by itself whenever steel runs out, while the loop below keeps going.
on_eq("steel-plate", 0, lambda: print("Out of steel!"))

while True:
    item, amount = most_needed()
    clear(output)
    if amount > 0:
        output[item] = amount
    wait(60)  # check once a second
```

## Features

- A Python-like language with ints (32-bit, wrapping like the circuit network), floats, strings,
  f-strings, lists, tuples, dicts, sets, `if`/`while`/`for`, `def`, `lambda`, comprehensions, slicing
  and a `math` module.
- Read the circuit with `input`, `input.red` and `input.green`, and write to it with `output`,
  `output.red` and `output.green`. The red and green outputs can differ. You can read or write one
  signal (`input["iron-plate"]`, `output.A = 5`) or a whole wire at once (`output = input * 2`,
  `for sig, value in input.red:`). `input.red.quality(">=", "rare")` keeps only some qualities.
- Functions are values. You get `lambda`, `sorted(xs, key=...)` and
  `wait_until(lambda: input.A > 5 and input.B == 0, timeout=600)`.
- Event waits such as `wait_gt("iron-plate", 100)`, `wait_change()` and `wait_any("A", "B")` sleep
  until the input changes. They cost (almost) nothing while waiting, take a `timeout=`, and return
  the signal and value that fired.
- Event handlers such as `on_lt("iron-plate", 100, refill)` and `on_change(input.red, print)` call
  a function when something happens on the input, while the program does its own work.
  `on_timer(60, report)` calls one every 60 ticks.
  `unhook(h)` removes one, and `output.set("E", 1)` writes an output from inside a lambda.
- `display(f"Accumulator: {input.A}%")` shows a text above the processor while Alt-mode is on.
  `tag=True` also shows it as a tag on the map. `[iron-plate]` in the text becomes an icon.
- A Library sidebar in the editor works like a file list: save programs by name and click one to
  load it into any processor. The top list is your own programs, and the Shared library is shared by
  your force. Both are saved with the map. Each row shows how many processors are running the
  program now, also as an import. The editor asks before it closes or loads over unsaved code.
- The Library can put your own programs in a blueprint book. Drop it into My blueprints, and you can copy
  the programs into any other save.
- Other mods can add programs to the Library. They are in one list, **Library mods**, and
  `import std.network` uses the program `network` of the mod called `std`. They are read-only, but you can
  copy them to your own list. [`docs/library-mods.md`](docs/library-mods.md) shows how to make such a mod.
- `import hysteresis`, `import shared.hysteresis` or `from hysteresis import setup` uses another
  library program as a module. Save and deploy updates the processors on your force that import it. For your
  own program, those are the ones that import it from you.
- Run, Pause, Stop and Reset work like a media player, from the editor's buttons or from the
  Macroprocessor signals of the same names on the input. Pause freezes the program, its outputs and
  its timers. Run continues it.
- The editor has line numbers, marks the line a paused or failed program is on, and has
  auto-indent, undo and redo, a console, a Step button, breakpoints and a Debug pane with the
  signals and variables.
  The console shows `print()` output. Its command line runs one line of code with the current
  inputs. `help()` and `help(name)` explain every builtin, and your own programs from their comments.
- When a program stops on an error or a failed `assert`, your force gets an alert, like a programmable
  speaker's, with a sound. Each player can turn off the alerts, or only the sound, in the mod settings.
- Each processor runs at most a fixed number of steps per tick (a map setting), so a long calculation
  takes more ticks and doesn't freeze the game. Everything is kept in the save, and a running program continues after loading.
- Blueprints, copy/paste, clones, undo and death ghosts keep the program, and whether it was
  stopped. A copy of a running or finished program runs from the top. After a quality upgrade the
  program carries on where it was. A blueprint pasted over a Macroprocessor gives it the blueprint's
  program; if it has the same program already, it carries on.

## What is different from Python

The language is close to Python, but it is small. These are not supported:

- Classes (`class`).
- Exceptions: `try`/`except`, `raise` and `with`. An error stops the program and the
  editor shows the line. `assert` works, but a failed one pauses the program instead.
- Generators: `yield` and `(x for x in ...)`.
- `*args`, `**kwargs`, decorators, type annotations, `nonlocal`, default values in a `lambda`, and
  a `def` inside another `def`.
- `else` after `for` or `while`, `match`, `:=`, and `async`/`await`.
- Python's standard library. `import` only loads programs from the Library. `math` and `random`
  are always there without an import.
- Big numbers. An `int` is 32 bits and wraps around like a circuit signal: `2147483647 + 1` is
  `-2147483648`.
- Strings over several lines (`"""..."""`), raw strings (`r"..."`) and bytes (`b"..."`).
- Reusing names. Builtin names such as `sum`, `max`, `list` or `tick` can't be used for your own
  variables, functions or parameters. Two functions can't have the same name.

## Usage

1. Research Circuit network, then craft a Macroprocessor (arithmetic combinator, constant
   combinator, 5 electronic circuits).
2. Place it and connect power. On Aquilo it also needs a heat pipe nearby, or it freezes and
   stops. Connect wires to its input side, and to its output side for
   whatever reads its signals.
3. Click it to open the editor. Write a program and press **Run**. **Pause** freezes it, and
   **Run** continues it. **Stop** ends it and clears its outputs. **Reset** restarts it from the top.
4. Use the console line below the editor to try things out, for example `help()`, `input.red` or
   `sorted(input.red.keys())`. `cls()` clears the console.

New to the mod? The [tutorial](docs/tutorial.md) shows how to use signals, whole wires, waits, event
handlers and references, with examples.
The full language reference is in [`docs/language-spec.md`](docs/language-spec.md).
Example programs, such as a backup power switch and a train loader, are in [`examples/`](examples/).

The Instructions per tick map setting (default 32) sets how much each processor can do per tick.
Higher values make long computations finish sooner, but cost more UPS when many processors are busy.

To see what processors cost, look at the Cost section of the editor's Debug pane: the program
steps per tick and the script time per tick, averaged over the last second, and the memory the
program uses. Or type `/macroprocessor-stats` in the chat: it times your force's processors for 5
seconds (or the number of ticks you give it) and lists the busiest, with map links. Admins see all forces. Measuring only happens
while an editor is open or the command runs, and the times are from your own computer.

## Development

```
info.json, data.lua, data-updates.lua, data-final-fixes.lua, settings.lua, control.lua
package.py    builds the zip in dist/
prototypes/   entity (main + hidden output combinators), item, recipe, technology, graphics, GUI styles;
              model.lua is generated from the Blender model
locale/en/    strings
graphics/     sprites and icons: the entity and item icon are rendered from blender/, the signal and
              button icons and the thumbnail come from graphics/generate.py (needs Pillow)
blender/      the 3D model and its render scripts (see blender/README.md)
docs/         language spec, tutorial, how to make a library mod
script/       lexer, parser, compiler, VM (pure Lua), builtins, values, 32-bit ints, text, step costs,
              signal names, the program Library, programs that other mods add and how many run each program, display() texts, editor GUI,
              programs in My blueprints, help text
tests/        the tests: lua tests/run.lua (Lua 5.2+, needs git with the version tags)
tests/ingame/ the in-game test board: a blueprint of test programs to run in a real game
```

The in-game tests are plain programs in `tests/ingame/`. Run `python tests/ingame/make_board.py` to
turn them into two blueprint strings: `tests/ingame/blueprint.txt` works in any game, and
`blueprint_quality.txt` adds the tests that need the quality mod. Paste one into a game, connect one
of its poles to power, and wait about 10 seconds. Each test has a lamp that turns green or red, and
the lamp on the right turns green when every test passed. The blueprints are built files, so git
ignores them. `lua tests/run.lua` checks that every test program compiles.

To work on the mod, link this folder into your Factorio mods folder as `macroprocessor`. On Windows:

```
mklink /J "%APPDATA%\Factorio\mods\macroprocessor" "<path to this folder>"
```

To build the mod zip, run `python package.py` (Python 3.8+, nothing to install). It writes
`dist/macroprocessor_<version>.zip`, taking the name and version from `info.json`. In a git
checkout it packs the tracked files as they are on disk, so commit first for a release build.
Files marked `export-ignore` in `.gitattributes` are left out, as with `git archive`: `blender/`,
`tests/`, `examples/`, the art generator and the thumbnail source. The script also leaves out itself
and `dist/`. `--list` shows what would be packed. `--install` makes a build for testing instead: it
is called "Macroprocessor (experimental)" in the game's mod list, its zip goes to `dist/experimental/`, and
a copy goes into Factorio's mods folder.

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

The game's mod list shows it as "Macroprocessor (experimental)". It can have the same version and file
name as a release. To go back to the release, remove the experimental zip from the mods folder and
download the mod again from the mod portal.

## License

MIT. See [`LICENSE`](LICENSE).
