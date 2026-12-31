# Make a library mod

A mod can add programs to the Library of every Macroprocessor. Players see them under **Library
mods**, one list for all such mods. They can read and copy them, and import them by the name in the list, such as
`std.network`. You choose the first part. Your mod needs no script for this, only a `data.lua`:

```lua
data:extend({ {
  type = "mod-data",
  name = "my-library",
  data_type = "macroprocessor-library",
  localised_name = "My library",
  localised_description = "Programs for trains.",
  data = {
    prefix = "trains",
    programs = {
      loader = {
        source = require("programs.loader"),
      },
    },
  },
} })
```

`programs/loader.lua` returns the text of the program:

```lua
return [==[
# Loads a train evenly.
#
#   from trains.loader import load
#   load(3)

# Loads all wagons of the train at the station.
#   wagons: how many there are
def load(wagons):
    pass    # your code
]==]
```

In `info.json`, make your mod depend on `macroprocessor`.

| Field | What it is |
|---|---|
| `name` | The name of the prototype. Use the name of your mod, so that it can't clash. |
| `localised_name` | The name of your library. It shows in the tooltip of the **Library mods** heading. |
| `localised_description` | What your library is for. It shows below the name. |
| `data.prefix` | The name that programs import from: up to 40 letters, digits and `_`, not starting with a digit. `shared`, `math`, `random`, reserved words and most builtins can't be used: the game says so while it loads. |
| `data.programs` | Your programs by name. A name can have up to 40 letters, digits and `_`, not starting with a digit. Reserved words such as `for` and most builtins, such as `print`, `output` and `math`, can't be used, because `from trains import print` wouldn't work. The game says so while it loads. |
| `source` | The text of the program, up to 65,536 bytes. Letters such as `é` count as two or more. |

If something is wrong, or if two mods use the same prefix, the game stops while it loads and says why. Two mistakes
only put a line in `factorio-current.log`: a field that Macroprocessor doesn't know, and a program with a syntax
error. So a mod can use fields of a newer Macroprocessor and still work with an older one.

Other mistakes, such as an import of a program that doesn't exist, only show when a player runs a program that
imports yours. So try each of your programs in the game.

## Help

Players read your help in the console. `help(trains)` lists your programs, with the first line of the help of
each.

- **The help of a program** is the comment at its top. `help(trains.loader)` shows all of it, and a list of the
  program's functions. Functions whose names start with `_` are left out.
- **The help of a function** is the comment right above its `def`. `help(trains.loader.load)` shows all of it. Its
  first line is also in the list of functions, so say there what the function does.

Keep the lines up to 80 characters, because longer ones are wrapped.

## Good to know

- Your programs can import each other (`import trains.other`) and programs of other library mods, but not a
  player's own or shared programs.
- Write `import trains.other as other`, not `from trains import other`. Players can open your program and press
  Run. It then runs like a program of their own, and `from trains import other` would look in their own program
  called `trains`, if they have one.
- Processors carry a copy of what they import. After an update of your mod they keep the old version until
  the player edits the program and presses Run. So don't rename or remove functions, and don't change what
  they do: a program that a player edits must still work.
- The code of an imported program counts toward the limits of the program that imports it, and its
  top-level code runs in every processor. Keep programs small and split them by topic.
- A program runs only a few steps per tick (32 by default). Work on whole wires, such as `want - have`,
  where you can. It is much faster than a loop.
