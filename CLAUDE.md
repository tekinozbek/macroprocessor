# Macroprocessor

A Factorio 2.1 mod: a combinator that runs a small Python-like language.

## Rules

1. **`experimental` is always ahead of or equal to `main`, never behind.** Work happens on
   `experimental`. To release, fast-forward `main` to it. If `main` ever gets a commit that
   `experimental` lacks, fast-forward `experimental` to `main` right away.
2. **Only two remote branches: `experimental` and `main`.** Don't push any other branch to origin.
   Delete any other remote branch that turns up, such as a `claude/...` branch.
3. **Only change the version for a release.** Leave the version in `info.json` and in the changelog
   headers alone until a release, and ask the user before changing it.
4. **`changelog.txt` follows [Factorio's changelog format](https://lua-api.factorio.com/latest/auxiliary/changelog-format.html).**
   A line of 99 dashes, then `Version: X.Y.Z` and `Date: YYYY-MM-DD`. Category lines are indented
   2 spaces and end with `:` (e.g. `Features:`, `Changes:`, `Bugfixes:`, `Balancing:`,
   `Graphics:`). Entries are indented 4 spaces and start with `- `, and continuation lines are
   indented 6 spaces. Use spaces only, with no trailing whitespace and the newest version on top.
5. **List Claude as a co-author on every commit it writes.** End the message with a
   `Co-Authored-By: Claude ... <noreply@anthropic.com>` trailer.
6. **Write in simple, plain English.** Many players are not native English speakers. This covers
   in-game strings, help, docs, the changelog, the README and commit messages. Use short
   sentences and common words, write like a person would, and avoid typical AI phrasing.
7. **Work only in the user's local repo, and push only when the user says so.** Do all work on the
   local `main` or `experimental` branch, never in a cloud copy of the repo. Commit locally, and
   don't push to GitHub until the user asks.
8. **Never break players' existing programs.** An update must not change what a working program
   does or make it fail to compile. For every change, think about what could break: renamed or
   removed builtins, new keywords, changed results or errors, step costs, saved state, blueprints
   and library imports. If a change might break programs, say so and ask the user first.
9. **Make one cohesive commit per feature or fix.** Fold follow-up tweaks, review fixes and
   changes of direction into that commit (amend it, or squash before pushing) instead of adding
   small commits like "drop the hint line". Before pushing, look at the commits since `origin/
   experimental` and squash any that belong together.

## Factorio

- Mod code must stay Lua 5.2-compatible (Factorio's Lua).
- The game is Factorio 2.1. The API docs are in the `doc-html/` folder of the Factorio install.
- The mod is MIT. A master copy of `LICENSE` is kept outside this repo: ask the user before
  changing it.

## Testing

Run `lua tests/run.lua` from the repo root (Lua 5.2 or newer; the tests add `bit32` where it is
missing). It takes about 20 seconds, and runs all of these:

- `tests/run.lua`: the language, the VM, the library and the editor's text functions
- `tests/frozen.lua`: names, limits, settings, prototypes and the bytecode version, which must not change
- `tests/language.lua`: the results of expressions and programs, and the line of errors
- `tests/game.lua`: `control.lua` and the editor in a stand-in for the game (`tests/world.lua`)
- `tests/releases.lua`: this version against the released ones. Games saved by every release carry on,
  and every program in the tests does the same as in the last release.

`tests/releases.lua` reads the old code from git, so it needs all version tags (`git fetch --tags`).
GitHub runs the tests on Lua 5.2 and 5.4 on every push (`.github/workflows/tests.yml`).

When one of these tests fails after a change, the change most likely breaks players' programs. Don't
change what the test expects: ask the user first (rule 8). If the user wants the difference, write it in
`changelog.txt` and change the expected value. For `tests/releases.lua`, add the difference to
`tests/approved.lua` instead, as narrow as possible. After a release, delete the old entries there.

## Code reviews

Check that the documentation still matches the code changes. Compare each change with all of these:

- `docs/language-spec.md`, `docs/tutorial.md` (code samples too) and `README.md`
- the in-game `help()` text in `script/help.lua`
- the in-game strings in `locale/en/locale.cfg`, such as tooltips and setting descriptions, and the
  messages written in the Lua code, such as compile errors
- the programs in `examples/`
- the newest entry in `changelog.txt`

Look for text that is now wrong and for new features that are not documented. Also check that these
places agree with each other. Report every mismatch as a review finding.

## Releasing

1. Check every commit since the last release for anything that could break existing programs
   (rule 8). Read each diff, not just the message, and report what you found to the user.
2. Run `python tests/ingame/make_board.py`, then ask the user to run the in-game test board on the
   build: paste `tests/ingame/blueprint.txt` (or `blueprint_quality.txt` in a game with the quality
   mod), connect power, wait for the right-hand lamp to turn green, then save, load and check it is
   still green. The blueprints are built files and not in git.
3. Fast-forward `main` to `experimental`.
4. Set the version in `info.json` and add the changelog entry (ask the user first, rule 3).
5. Commit, then tag `vX.Y.Z`.
6. Build the zip with `python package.py` (writes `dist/macroprocessor_X.Y.Z.zip`).
   `.gitattributes` keeps dev-only files out of it.
7. Push `main` and the tag, and fast-forward and push `experimental`.
8. Run `gh release create vX.Y.Z` with the changelog entry as notes and the zip attached.
