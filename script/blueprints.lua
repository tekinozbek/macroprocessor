-- The player's own programs in a blueprint book, to take them to other saves. The game keeps "My
-- blueprints" for all saves. A mod can read it but not change it, so the player puts the book there.
--
-- The book has a blueprint for each program: one Macroprocessor with that program, which also works as
-- a normal blueprint. These tags on it make it a program of the "My blueprints" list in the editor:
--   macroprocessor_program = name
--   macroprocessor_program_version = 1 more than the highest one in My blueprints when it was made
--   macroprocessor_program_history = the fingerprints of the texts it had in this book and earlier ones
-- Names of books and blueprints don't matter, and neither does where they are in My blueprints.

local library = require("script.library")
local compiler = require("script.compiler")

local M = {}

local MAIN = "macroprocessor"
local TAG_SOURCE, TAG_IMPORTS = "macroprocessor_source", "macroprocessor_imports"
local TAG_NAME, TAG_VERSION = "macroprocessor_program", "macroprocessor_program_version"
local TAG_HISTORY = "macroprocessor_program_history"

-- Which of two different texts is newer: there is no clock that all saves share. So a program keeps the
-- fingerprints of the texts it had in a book or was copied as (its history, oldest first, "a b c"). A text
-- that is in the other one's history is the older one.
M.MAX_HISTORY = 100

local function fingerprint(source)
  local h = 0
  for i = 1, #source do h = (h * 251 + source:byte(i) + 1) % 35184372088777 end -- (stays below 2^53)
  return string.format("%.0f-%d", h, #source)
end

local function has(history, print) return history ~= nil and (" " .. history .. " "):find(" " .. print .. " ", 1, true) ~= nil end

-- Adds the fingerprints in `more` that `history` doesn't have yet.
local function add_history(history, more)
  local list, seen = {}, {}
  for print in ((history or "") .. " " .. more):gmatch("%S+") do
    if not seen[print] then
      seen[print] = true
      list[#list + 1] = print
    end
  end
  return table.concat(list, " ", math.max(1, #list - M.MAX_HISTORY + 1))
end

-- program: one of the player's own, with the same text as `from` (one in My blueprints or a library).
function M.remember(program, from)
  if from.history then
    if program.history ~= from.history then program.history = add_history(program.history, from.history) end
  elseif not program.history then
    program.history = fingerprint(program.source)
  end
end

-- The imported texts in a blueprint's tag, without anything that isn't text (anyone can make a
-- blueprint with other things in it). nil: none.
function M.texts_only(imports)
  local texts
  for name, s in pairs(type(imports) == "table" and imports or {}) do
    if type(name) == "string" and type(s) == "string" then
      texts = texts or {}
      texts[name] = s
    end
  end
  return texts
end

local function read_blueprint(record, into)
  if record.get_blueprint_entity_count() == 0 then return end -- (only floor tiles)
  local name = record.get_blueprint_entity_tag(1, TAG_NAME)
  if type(name) ~= "string" or library.clean_name(name) ~= name then return end
  local source = record.get_blueprint_entity_tag(1, TAG_SOURCE)
  if type(source) ~= "string" or #source > compiler.MAX_SOURCE then return end
  local version = tonumber(record.get_blueprint_entity_tag(1, TAG_VERSION)) or 0
  into.version = math.max(into.version, version)
  local other = into.programs[name]
  if other and other.version >= version then return end
  local imports = record.get_blueprint_entity_tag(1, TAG_IMPORTS)
  local history = record.get_blueprint_entity_tag(1, TAG_HISTORY)
  into.programs[name] = { source = source, version = version, imports = M.texts_only(imports),
    history = type(history) == "string" and history or nil }
end

local function read_records(records, into)
  for _, record in pairs(records) do
    -- (one record that can't be read mustn't hide the others)
    pcall(function()
      if not record.valid then return end
      if record.is_preview then into.waiting = (into.waiting or 0) + 1 -- in multiplayer, until the game has sent it
      elseif record.type == "blueprint-book" then read_records(record.contents, into)
      elseif record.type == "blueprint" then read_blueprint(record, into) end
    end)
  end
end

-- Reads My blueprints. Kept while the editor is open:
-- storage.blueprint_programs[player_index] = {
--   programs = { [name] = { source, version, imports = { [name] = source }|nil, history = string|nil } }, the newest of each name
--   version = the highest one there (0: there are none), waiting = n|nil (how many can't be read yet) }
function M.read(player)
  local into = { programs = {}, version = 0 }
  pcall(function() read_records(player.blueprints, into) end)
  storage.blueprint_programs = storage.blueprint_programs or {}
  storage.blueprint_programs[player.index] = into
  local shelf = library.private(player.index)
  for name, program in pairs(into.programs) do
    local own = library.get(shelf, name)
    if own and own.source == program.source then M.remember(own, program) end
  end
  return into
end

-- Did the game send blueprints that couldn't be read before? (Only looks at that: M.read takes longer.)
function M.arrived(player)
  local n = 0
  local function look(records)
    for _, record in pairs(records) do
      pcall(function()
        if not record.valid then return end
        if record.is_preview then n = n + 1
        elseif record.type == "blueprint-book" then look(record.contents) end
      end)
    end
  end
  pcall(function() look(player.blueprints) end)
  return n ~= (M.get(player).waiting or 0)
end

function M.get(player)
  return storage.blueprint_programs and storage.blueprint_programs[player.index] or { programs = {}, version = 0 }
end

function M.names(player)
  local names = {}
  for name in pairs(M.get(player).programs) do names[#names + 1] = name end
  return library.sort(names)
end

-- What My blueprints has, compared with the player's own list: "new" (not there), "same", "newer", "older",
-- or "differs" when both have changed or it isn't known.
function M.state(player, name)
  local own = library.get(library.private(player.index), name)
  local program = M.get(player).programs[name]
  if not own then return "new" end
  if own.source == program.source then return "same" end
  local newer, older = has(program.history, fingerprint(own.source)), has(own.history, fingerprint(program.source))
  return newer == older and "differs" or newer and "newer" or "older"
end

-- The blueprint that was just added to the book.
local function empty_blueprint(book)
  for i = #book, 1, -1 do
    local stack = book[i]
    if stack.valid_for_read and stack.is_blueprint and not stack.is_blueprint_setup() then return stack end
  end
  error("the blueprint didn't go into the book")
end

-- Puts a book in the player's hand, which must be empty. It replaces the one in My blueprints, so it has
-- the player's own programs, and from My blueprints the ones that are only there or are newer there.
-- imports_of(source, saved, chosen, from_book): the texts that a program imports ({ [name] = source }), or nil.
-- saved: the ones that the program in My blueprints has. chosen: the text of each program in the new book, so
-- that a program never gets another text of one that is in the book too. from_book: this program is the one
-- of My blueprints. Raises errors.
-- Returns whether there is an older book, and the names of the programs that differ there (the new book has
-- the player's own).
function M.give_book(player, label, imports_of)
  local version = M.read(player).version + 1
  local stack = assert(player.cursor_stack, "this player can't hold anything")
  assert(stack.set_stack({ name = "blueprint-book" }), "can't hold a blueprint book")
  local icons = { { index = 1, signal = { type = "item", name = MAIN } } }
  local shelf = library.private(player.index)
  local book = stack.get_inventory(defines.inventory.item_main)
  local there, names, differ = M.get(player).programs, library.names(shelf), {}
  for name in pairs(there) do
    if not library.get(shelf, name) then names[#names + 1] = name end
  end
  library.sort(names)
  local states, chosen = {}, {}
  for _, name in ipairs(names) do
    states[name] = there[name] and M.state(player, name)
    local from_book = states[name] == "new" or states[name] == "newer"
    chosen[name] = (from_book and there[name] or library.get(shelf, name)).source
  end
  for _, name in ipairs(names) do
    local program = library.get(shelf, name)
    local state = states[name]
    if state == "differs" then differ[#differ + 1] = name end
    local source, imports, history
    if state == "new" or state == "newer" then
      program = there[name]
      source, imports = program.source, program.imports and imports_of(program.source, program.imports, chosen, true)
      history = add_history(program.history, fingerprint(source))
    else
      source, imports = program.source, imports_of(program.source, there[name] and there[name].imports, chosen, false)
      program.history = add_history(program.history, fingerprint(source))
      history = program.history
    end
    assert(book.insert({ name = "blueprint" }) == 1, "the book is full")
    local blueprint = empty_blueprint(book)
    blueprint.set_blueprint_entities({ { entity_number = 1, name = MAIN, position = { x = 0, y = 0 }, tags = {
      [TAG_SOURCE] = source, [TAG_IMPORTS] = imports, [TAG_NAME] = name, [TAG_VERSION] = version,
      [TAG_HISTORY] = history } } })
    blueprint.label = name
  end
  stack.label = label
  pcall(function() stack.preview_icons = icons end)
  player.cursor_stack_temporary = true -- (it is gone when the player clears their hand)
  return version > 1, differ
end

return M
