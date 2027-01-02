# Macroprocessor

A Factorio mod: a combinator that runs a small Python-like language.

The rules, Factorio notes and release steps shared by all mods are in `../AGENTS.md`. Read that file too.

## Golden Rule

- **Never break players' existing programs.** An update must not change what a working program
  does or make it fail to compile. For every change, think about what could break: renamed or
  removed builtins, new keywords, changed results or errors, step costs, saved state, blueprints
  and library imports. If a change might break programs, say so and ask the user first.
- **Add tests to the in-game test board, to make sure existing programs don't break.** Do this for
  every new feature, changed behavior or bug fix that a program can notice. The test programs are in
  `tests/ingame/`: add to the one that fits, or make a new one. `tests/ingame/make_board.py` explains
  how the board works. Don't change what the tests already there expect, unless the user agrees.
- **Put the name of every new builtin in `SOFT` and `IMPORTABLE`** (`script/compiler.lua`). Programs, shared
  programs and library mods may use that name already. If it isn't there, a library mod that does stops the
  game while it loads.

## Testing

Run `lua tests/run.lua` from the repo root (Lua 5.2 or newer; the tests add `bit32` where it is
missing). It takes about 30 seconds, and runs all of these:

- `tests/run.lua`: the language, the VM, the library and the editor's text functions
- `tests/frozen.lua`: names, limits, settings, prototypes and the bytecode version, which must not change
- `tests/optimizer.lua`: `script/optimizer.lua`. Programs, random ones too, do the same with it as without
- `tests/language.lua`: the results of expressions and programs, and the line of errors
- `tests/game.lua`: `control.lua` and the editor in a stand-in for the game (`tests/world.lua`)
- `tests/releases.lua`: this version against the released ones. Games saved by every release carry on,
  and every program in the tests does the same as in the last release.

Running programs carry on after an update only if the plain bytecode, which `script/compiler.lua` makes, is
still the same. So make programs faster in `script/optimizer.lua`, not in the compiler. Never remove an
instruction from the VM: saves still have programs that use it.

`tests/releases.lua` reads the old code from git, so it needs all version tags (`git fetch --tags`).
GitHub runs the tests on Lua 5.2 and 5.4 on every push (`.github/workflows/tests.yml`).

When one of these tests fails after a change, the change most likely breaks players' programs. Don't
change what the test expects: ask the user first (Golden Rule). If the user wants the difference, write it
in `changelog.txt` and change the expected value. For `tests/releases.lua`, add the difference to
`tests/approved.lua` instead, as narrow as possible. After a release, delete the old entries there.

## Code reviews

Besides the places in the shared code review steps, compare each change with these:

- `docs/language-spec.md` and `docs/tutorial.md` (code samples too)
- `docs/library-mods.md`, for changes to what other mods can add. The mods that use it, such as
  `macroprocessor-std-lib`, must keep working
- the in-game `help()` text in `script/help.lua`
- the compile errors and other messages for programs
- the programs in `examples/`

## Releasing

Before the shared release steps:

1. Check every commit since the last release for anything that could break existing programs
   (Golden Rule). Read each diff, not just the message, and report what you found to the user.
2. Run `python tests/ingame/make_board.py`, then ask the user to run the in-game test board on the
   build: paste `tests/ingame/blueprint.txt` (or `blueprint_quality.txt` in a game with the quality
   mod), connect power, wait for the right-hand lamp to turn green, then save, load and check it is
   still green. The blueprints are built files and not in git.

Then follow the shared steps, but build the zip with `python package.py` (writes
`dist/macroprocessor_X.Y.Z.zip`) instead of `git archive`.
