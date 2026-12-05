-- rex-annotate: annotate terminal output, then hand the notes to an agent.
--
--   require("annotate").setup()            -- defaults below
--   require("annotate").setup{
--     keys = { add = "alt+a", undo = "alt+z" }, -- false leaves a key unbound
--     verdicts = { { key = "y", note = "yes" }, "looks good" },
--     watch = false,                           -- no modal on selection
--   }
--
-- Select text in any pane and a prompt asks for a note: y yes, ? explain,
-- n no, c change, i context, … your own words. `n revert that` typed into
-- the prompt saves "no — revert that". Repeat. The paste key sends every
-- pending annotation into the focused pane as one paste; the copy key puts
-- them on the clipboard. Either one clears the list, and annotate_undo
-- brings it back. With watch off, copy the text and press the add key.

local M = {}

M.defaults = {
  keys = {
    mode = "cmd+shift+m",       -- turn the selection prompt on or off
    add = "cmd+shift+a",        -- annotate the copied text
    paste = "cmd+shift+enter",  -- paste all annotations into the focused pane
    copy = false,               -- copy all annotations to the clipboard
    review = "cmd+shift+r",     -- review / drop annotations
    undo = false,               -- bring back what the last paste, copy or drop took
  },
  -- key: what the row starts with; typing it, or it and more text, answers
  -- the row. label: the row's words (default: note). ask: picking the row
  -- opens a field for more text, with placeholder as its hint.
  verdicts = {
    { key = "y", label = "yes, do it", note = "yes", placeholder = "and… (optional)" },
    { key = "?", label = "explain / why?", note = "explain this to me", placeholder = "what's unclear, or why do you doubt it?" },
    { key = "n", label = "no, that's wrong", note = "no", placeholder = "what's actually true / what you meant", ask = true },
    { key = "c", label = "change this", note = "change this:", placeholder = "change it to… / drop… / prefer…", ask = true },
    { key = "i", label = "context / FYI", note = "context:", placeholder = "what the agent should know", ask = true },
  },
  watch = true, -- ask on every selection, from the moment the config loads
}

-- ponytail: a JSON file, not Lua state, so notes survive `rex config reload`.
local DIR = os.getenv("XDG_STATE_HOME") or (os.getenv("HOME") .. "/.local/state")
local STATE = DIR .. "/rex-annotate.json"

-- { notes = [...], last = [...] }: last is what the latest paste, copy or
-- drop took away, for annotate_undo. Older versions kept a bare notes array.
local function load()
  local f = io.open(STATE)
  if not f then return { notes = {}, last = {} } end
  local s = rex.json.decode(f:read("*a")) or {}
  f:close()
  if s.notes == nil then return { notes = s, last = {} } end
  return { notes = s.notes, last = s.last or {} }
end

-- encode turns an empty table into {}, keep the lists arrays
local function list_json(items) return #items == 0 and "[]" or rex.json.encode(items) end

local function save(s)
  rex.exec({ "mkdir", "-p", DIR })
  local f = assert(io.open(STATE, "w"))
  f:write('{"notes":', list_json(s.notes), ',"last":', list_json(s.last), "}")
  f:close()
end

-- ponytail: clipboard runs where the Rex server runs, so this is local-server
-- only. A remote server would need the selection_copied event instead.
local READERS = { { "pbpaste" }, { "wl-paste", "-n" }, { "xclip", "-o", "-selection", "clipboard" } }
local WRITERS = { { "pbcopy" }, { "wl-copy" }, { "xclip", "-selection", "clipboard" } }

local function first_ok(cmds, opts)
  for _, argv in ipairs(cmds) do
    local r = rex.exec(argv, opts)
    if r and r.ok then return r end
  end
end

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

-- The selection watcher: config actions can't hear events, so a `rex do`
-- script runs on this machine (where the actions and the list live) and asks
-- annotate_add on every selection. There is no pane: the pidfile is the only
-- trace. A watcher that finds the pidfile gone, or naming another process,
-- stops: that is how the mode key stops it, and two that started at once
-- settle on the last one to write it.
local PIDFILE = DIR .. "/rex-annotate-watch.pid"
local MARK = "rex-annotate watcher" -- in the script text, so ps shows it
local WATCHER = [==[
-- rex-annotate watcher
local PIDFILE, REX = %q, %q
local T = "com.superlogical.terminal"
local me = rex.exec({ "sh", "-c", "echo $PPID" }).stdout:gsub("%%s", "")
local function owner()
  local f = io.open(PIDFILE)
  if not f then return nil end
  local pid = f:read("*l")
  f:close()
  return pid
end
local f = assert(io.open(PIDFILE, "w"))
f:write(me, "\n")
f:close()
-- stopped (pidfile gone) or replaced (it names another watcher)
rex.every(2, function()
  if owner() ~= me then rex.stop(0) end
end)
-- Rex's own mouse selection sends selection_copied. TUIs that handle the
-- mouse themselves (Claude Code, vim, …) copy with OSC 52: clipboard_written.
-- Claude Code copies on release unless auto-copy is off in its /config.
local prev, prev_at = nil, 0
local function on_copy(method)
  return function(ctx, ev)
    if owner() ~= me then return end
    local text = ev.text
    if not text and ev.id then -- large copies come in two steps
      local r = rex.block.call(T, method, { session_id = ctx.session_id, block_id = ctx.block_id, id = ev.id, max_bytes = 983040 })
      text = r and r.data
    end
    if not (text and text:match("%%S")) then return end
    -- some programs copy the same text twice in a row
    if text == prev and os.time() - prev_at <= 1 then return end
    prev, prev_at = text, os.time()
    rex.exec({ REX, "do", "annotate_add", "quote=" .. text, -- runs on this machine
      "session_id=" .. tostring(ctx.session_id or ""), "block_id=" .. tostring(ctx.block_id or "") })
  end
end
rex.on("terminal.selection_copied", on_copy("blob_read"))
rex.on("terminal.clipboard_written", on_copy("clipboard_read"))
]==]

local function read_pid()
  local f = io.open(PIDFILE)
  if not f then return nil end
  local pid = f:read("*l")
  f:close()
  return pid
end

-- The pid in the pidfile, when that process is still a watcher.
local function watcher_pid()
  local pid = read_pid()
  if not (pid and pid:match("^%d+$")) then return nil end
  local r = rex.exec({ "ps", "-o", "command=", "-p", pid })
  if r and r.ok and r.stdout:find(MARK, 1, true) then return pid end
end

local function stop_watcher()
  local pid = watcher_pid()
  os.remove(PIDFILE)
  if pid then rex.exec({ "kill", pid }) end
  return pid ~= nil
end

-- The server's PATH is minimal on macOS, so also try the app's own copy.
local function rex_bin(override)
  for _, bin in ipairs({ override or "rex",
    os.getenv("HOME") .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex" }) do
    local r = rex.exec({ bin, "version" })
    if r and r.ok then return bin end
  end
  error("annotate: can't find the rex binary, set setup{ rex = \"/path/to/rex\" }")
end

-- One annotation per block: the quoted text, then the verdict.
function M.format(items)
  local out = {}
  for i, it in ipairs(items) do
    out[#out + 1] = ("%d. > %s\n   %s"):format(i, it.quote:gsub("\n", "\n   > "), it.note)
  end
  return "Annotations on the output above:\n\n" .. table.concat(out, "\n\n") .. "\n"
end

-- palette rows are one line: fold whitespace. Cut whole characters only.
local function short(s) return (s:gsub("%s+", " ")) end
local function clip(s, max)
  s = short(s)
  if #s <= max then return s end
  local n = max
  while n > 1 and (s:byte(n + 1) or 0) >= 0x80 and s:byte(n + 1) < 0xC0 do n = n - 1 end
  return s:sub(1, n) .. "…"
end
local QUOTE_MAX = 160 -- the quote row; the palette clips a long one again

-- A drag that crosses a pane border or a tool row's gutter (Claude Code's ⎿)
-- mixes two places. A drawn table or tree has corners and rules too, so │
-- beside them is content. Same test as the agent-skills annotate mod.
function M.garbled(s)
  if s:find("⎿", 1, true) then return true end
  if not s:find("│", 1, true) then return false end
  for _, c in ipairs({ "─", "┌", "┐", "└", "┘", "├", "┤", "┬", "┴", "┼", "╭", "╮", "╯", "╰" }) do
    if s:find(c, 1, true) then return false end
  end
  return true
end

-- A type's note plus what the person added: "no — revert that", and after a
-- note that ends in a colon, "change this: drop it".
function M.join(note, text)
  text = trim(text or "")
  if text == "" then return note end
  return note .. (note:match(":$") and " " or " — ") .. text
end

-- Typed text that is a row's key, or its key, a space and more: that row and
-- the rest. Case matters, so a note that starts "I think" stays free text.
function M.parse(text, rows)
  text = trim(text)
  for _, r in ipairs(rows) do
    local k = r.key
    if k then
      if text == k then return r, "" end
      if text:sub(1, #k) == k and text:sub(#k + 1, #k + 1):match("%s") then return r, trim(text:sub(#k + 1)) end
    end
  end
end

-- Adds a note; one on the same quote from the same block replaces the
-- earlier one where it stands. Returns whether it replaced one.
function M.upsert(notes, it)
  if it.block_id then
    for i, n in ipairs(notes) do
      if n.quote == it.quote and n.block_id == it.block_id then
        notes[i] = it
        return true
      end
    end
  end
  notes[#notes + 1] = it
  return false
end

-- verdicts may be plain strings (no key) or { key, note, label, placeholder, ask }
local function verdict_rows(verdicts)
  local rows = {}
  for i, v in ipairs(verdicts) do
    if type(v) == "string" then v = { note = v } end
    local label = v.label or v.note
    rows[i] = { id = "v" .. i, key = v.key, note = v.note, label = label, ask = v.ask,
      placeholder = v.placeholder,
      title = v.key and (v.key .. "  " .. label) or label,
      subtitle = v.key and ("or type: " .. v.key .. " " .. (v.placeholder or "<your words>")) or nil }
  end
  return rows
end

local function nonempty(s) if s and s ~= "" then return s end end

function M.setup(opts)
  opts = opts or {}
  local keys = {}
  for name, key in pairs(M.defaults.keys) do
    keys[name] = key
    if opts.keys and opts.keys[name] ~= nil then keys[name] = opts.keys[name] end
  end
  local rows = verdict_rows(opts.verdicts or M.defaults.verdicts)
  local NOTE, EDIT = "note", "edit"
  local note_row = { key = "…" }
  local by_id = {}
  for _, r in ipairs(rows) do by_id[r.id] = r end

  -- Ask for a note on one quote. The rows are the types, … note, and last
  -- the quote itself, which edits it. Typing answers too: a row's key, its
  -- key and more text, or any note. Escape in a field comes back here.
  -- Returns the quote (maybe edited) and the note; nil when cancelled.
  local function ask(quote, count)
    while true do
      local flagged = M.garbled(quote)
      local items = {}
      for _, r in ipairs(rows) do items[#items + 1] = { id = r.id, title = r.title, subtitle = r.subtitle } end
      items[#items + 1] = { id = NOTE, title = "…  note", subtitle = "your own words, or type them here", icon = "plus" }
      items[#items + 1] = { id = EDIT, title = "“" .. clip(quote, QUOTE_MAX) .. "”", icon = "document",
        subtitle = flagged and "⚠ may cross a pane border · pick to edit the quote" or "pick to edit the quote" }
      local picked = rex.ui.pick{
        -- the title sits in the field, so keep it short
        title = "Annotate" .. (flagged and " ⚠" or "") .. (count > 0 and (" · " .. count .. " noted") or ""),
        placeholder = "“" .. clip(quote, 40) .. "” — pick, or type e.g. n <text>",
        items = items,
        allow_other = true,
      }
      if picked == nil then return nil end
      local id, text = picked, nil
      if type(picked) == "table" then id, text = picked.id or (picked.ids and picked.ids[1]), picked.text end
      if text then
        local r, rest = M.parse(text, rows)
        if r then return quote, M.join(r.note, rest) end
        local _, free = M.parse(text, { note_row })
        free = free or trim(text)
        if free ~= "" then return quote, free end
        id = M.parse(text, { note_row }) and NOTE or nil -- "…" alone opens the field; nothing typed asks again
      end
      if id == EDIT then
        local q = rex.ui.input{ title = "Edit the quote", value = quote, confirm = "Use" }
        if q and trim(q) ~= "" then quote = trim(q) end
      elseif id == NOTE then
        local note = rex.ui.input{ title = "Note", placeholder = "“" .. clip(quote, 40) .. "”", confirm = "Save" }
        if note and trim(note) ~= "" then return quote, trim(note) end
      elseif by_id[id] then
        local r = by_id[id]
        if not r.ask then return quote, r.note end
        local more = rex.ui.input{ title = r.label .. " · “" .. clip(quote, 40) .. "”",
          placeholder = r.placeholder, confirm = "Save" }
        if more ~= nil then return quote, M.join(r.note, more) end -- empty Enter: the bare type
      end
    end
  end

  -- src: where the quote came from, { session_id, block_id }
  local function add(quote, note, src)
    local s = load()
    local replaced = M.upsert(s.notes, { quote = quote, note = note,
      session_id = nonempty(src.session_id), block_id = nonempty(src.block_id),
      at = os.date("!%Y-%m-%dT%H:%M:%SZ") })
    save(s)
    return #s.notes, replaced
  end

  -- Empties the list; what it took stays in `last` for annotate_undo.
  local function take(s)
    save({ notes = {}, last = s.notes })
  end

  rex.action{
    name = "annotate_add",
    title = "Annotate: Add Note to Copied Text",
    category = "Annotate",
    args = { quote = "string?", note = "string?", session_id = "string?", block_id = "string?" },
    run = function(ctx, args)
      local quote = args.quote
      if not quote then
        local r = first_ok(READERS)
        quote = r and r.stdout or ""
      end
      quote = trim(quote)
      if quote == "" then
        rex.log("warn", "annotate: clipboard is empty, copy a selection first")
        return
      end
      -- the watcher names the selection's pane; the add key, the focused one
      local src = args.quote and { session_id = args.session_id, block_id = args.block_id }
        or { session_id = args.session_id or ctx.session_id, block_id = args.block_id or ctx.block_id }

      local note = args.note
      if not note then quote, note = ask(quote, #load().notes) end
      if note == nil then return end
      local count, replaced = add(quote, note, src)
      return { count = count, replaced = replaced }
    end,
  }

  rex.action{
    name = "annotate_paste",
    title = "Annotate: Paste Notes into Pane",
    category = "Annotate",
    run = function(ctx)
      local s = load()
      if #s.notes == 0 then return end
      -- a blank line first, so it doesn't run on from text already there
      local _, err = rex.call("block.event", {
        session_id = ctx.session_id,
        block_id = ctx.block_id,
        event = { type = "paste", payload = { text = "\n\n" .. M.format(s.notes) } },
      })
      if err then error(err) end
      take(s)
      return { count = #s.notes }
    end,
  }

  rex.action{
    name = "annotate_copy",
    title = "Annotate: Copy Notes",
    category = "Annotate",
    run = function()
      local s = load()
      if #s.notes == 0 then return end
      if not first_ok(WRITERS, { stdin = M.format(s.notes) }) then
        error("annotate: no clipboard tool found")
      end
      take(s)
      return { count = #s.notes }
    end,
  }

  rex.action{
    name = "annotate_review",
    title = "Annotate: Review / Remove Notes",
    category = "Annotate",
    run = function()
      local s = load()
      if #s.notes == 0 then return end
      local list = {}
      for i, it in ipairs(s.notes) do
        list[i] = { id = tostring(i), title = short(it.note), subtitle = short(it.quote), selected = true }
      end
      local keep = rex.ui.pick{ title = "Keep these annotations", items = list, multiple = true, confirm = "Keep" }
      if keep == nil then return end
      local kept, is_kept, dropped = {}, {}, {}
      for _, id in ipairs(keep) do
        kept[#kept + 1] = s.notes[tonumber(id)]
        is_kept[tonumber(id)] = true
      end
      for i, it in ipairs(s.notes) do
        if not is_kept[i] then dropped[#dropped + 1] = it end
      end
      save({ notes = kept, last = #dropped > 0 and dropped or s.last })
      return { count = #kept, dropped = #dropped }
    end,
  }

  rex.action{
    name = "annotate_undo",
    title = "Annotate: Undo Last Paste, Copy or Drop",
    description = "Brings back the notes the last paste, copy or review drop took away.",
    category = "Annotate",
    run = function()
      local s = load()
      if #s.last == 0 then return end
      -- they go back in front; a note taken since on the same quote wins
      local notes = {}
      for _, it in ipairs(s.last) do notes[#notes + 1] = it end
      for _, it in ipairs(s.notes) do M.upsert(notes, it) end
      save({ notes = notes, last = {} })
      return { count = #notes, restored = #s.last }
    end,
  }

  local function start_watcher(server)
    local bin = rex_bin(opts.rex)
    local argv = { bin }
    if server then argv[#argv + 1] = "-S"; argv[#argv + 1] = server end
    for _, a in ipairs({ "do", "--all", "-e", WATCHER:format(PIDFILE, bin) }) do
      argv[#argv + 1] = a
    end
    rex.exec({ "mkdir", "-p", DIR })
    assert(rex.exec.start(argv, { detach = true }))
  end

  rex.action{
    name = "annotate_mode",
    title = "Annotate: Toggle Prompt on Selection",
    description = "While on, every selection asks for a note.",
    category = "Annotate",
    run = function(ctx)
      if stop_watcher() then return { mode = "off" } end
      start_watcher(ctx.server)
      return { mode = "on", server = ctx.server }
    end,
  }

  -- On by default. A config load starts one only when none is running: a
  -- reload keeps the one it has (it only calls annotate_add, which the reload
  -- does refresh), and `rex config check`, which also runs this, can't stop
  -- a working one. The mode key twice restarts it.
  if opts.watch ~= false and not watcher_pid() then
    local ok, err = pcall(start_watcher)
    if not ok then rex.log("warn", "annotate: selection watcher not started: " .. tostring(err)) end
  end

  for name, key in pairs(keys) do
    if key then rex.bind(key, "annotate_" .. name) end
  end
end

return M
