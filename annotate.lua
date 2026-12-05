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
-- n no, c change, i context, … your own words. Each type opens a field for
-- more words (Enter alone saves the bare type); text typed into the prompt
-- is a note as typed. After a save the prompt offers the next step: paste
-- the notes into the pane the selection came from, review them, undo the
-- save, or keep annotating. The paste key sends every pending annotation
-- into the focused pane as one paste; the copy key puts them on the
-- clipboard. Either one clears the list, and annotate_undo brings it back.
-- With watch off, copy the text and press the add key.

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
  -- key: what the row starts with, so typing it finds the row. label: the
  -- row's words (default: note). placeholder: the hint in the field that
  -- picking the row opens for more words.
  verdicts = {
    { key = "y", label = "yes, do it", note = "yes", placeholder = "and… (optional)" },
    { key = "?", label = "explain / why?", note = "explain this to me", placeholder = "what's unclear, or why do you doubt it?" },
    { key = "n", label = "no, that's wrong", note = "no", placeholder = "what's actually true / what you meant" },
    { key = "c", label = "change this", note = "change this:", placeholder = "change it to… / drop… / prefer…" },
    { key = "i", label = "context / FYI", note = "context:", placeholder = "what the agent should know" },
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
local TERMINAL = "com.superlogical.terminal"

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

-- Adds a note; one on the same quote from the same block replaces the
-- earlier one where it stands. Returns the note it replaced, if any.
function M.upsert(notes, it)
  if it.block_id then
    for i, n in ipairs(notes) do
      if n.quote == it.quote and n.block_id == it.block_id then
        notes[i] = it
        return n
      end
    end
  end
  notes[#notes + 1] = it
end

-- verdicts may be plain strings (no key) or { key, note, label, placeholder }
local function verdict_rows(verdicts)
  local rows = {}
  for i, v in ipairs(verdicts) do
    if type(v) == "string" then v = { note = v } end
    local label = v.label or v.note
    rows[i] = { id = "v" .. i, note = v.note, label = label, placeholder = v.placeholder,
      title = v.key and (v.key .. "  " .. label) or label, subtitle = v.placeholder }
  end
  return rows
end

local function nonempty(s) if s and s ~= "" then return s end end
local function count_notes(n) return n == 1 and "1 note" or (n .. " notes") end
local function same(a, b) return a.quote == b.quote and a.block_id == b.block_id and a.at == b.at end

-- The pane's title, to name it in a row; nil when unknown.
local function pane_name(target)
  if not target.block_id then return nil end
  local ok, r = pcall(rex.block.call, TERMINAL, "title", { session_id = target.session_id, block_id = target.block_id })
  local t = ok and type(r) == "table" and r.title
  if t and t:match("%S") then return clip(t, 40) end
end

function M.setup(opts)
  opts = opts or {}
  local keys = {}
  for name, key in pairs(M.defaults.keys) do
    keys[name] = key
    if opts.keys and opts.keys[name] ~= nil then keys[name] = opts.keys[name] end
  end
  local rows = verdict_rows(opts.verdicts or M.defaults.verdicts)
  local NOTE, EDIT, PASTE, REVIEW, UNDO, DONE = "note", "edit", "paste", "review", "undo", "done"
  local by_id = {}
  for _, r in ipairs(rows) do by_id[r.id] = r end

  -- The list operations. Actions and palette rows both call these directly:
  -- an action run by rex.invoke can't prompt.

  -- Empties the list; what it took stays in `last` for annotate_undo.
  local function take(s)
    save({ notes = {}, last = s.notes })
  end

  -- target: { session_id, block_id }. Returns how many it pasted.
  local function paste_into(target)
    local s = load()
    if #s.notes == 0 then return 0 end
    -- a blank line first, so it doesn't run on from text already there
    local _, err = rex.call("block.event", {
      session_id = target.session_id,
      block_id = target.block_id,
      event = { type = "paste", payload = { text = "\n\n" .. M.format(s.notes) } },
    })
    if err then error(err) end
    take(s)
    return #s.notes
  end

  -- Untick to drop. Returns kept, dropped; nil when cancelled or empty.
  local function review()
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
    return #kept, #dropped
  end

  -- Brings back what the last paste, copy or drop took. Returns the count
  -- and how many came back; nil when there was nothing.
  local function undo()
    local s = load()
    if #s.last == 0 then return end
    -- they go back in front; a note taken since on the same quote wins
    local notes = {}
    for _, it in ipairs(s.last) do notes[#notes + 1] = it end
    for _, it in ipairs(s.notes) do M.upsert(notes, it) end
    save({ notes = notes, last = {} })
    return #notes, #s.last
  end

  -- Takes back one save: the note it replaced returns, or it goes.
  local function unsave(it, old)
    local s = load()
    for i, n in ipairs(s.notes) do
      if same(n, it) then
        if old then s.notes[i] = old else table.remove(s.notes, i) end
        save(s)
        return
      end
    end
  end

  -- src: where the quote came from, { session_id, block_id }
  local function add(quote, note, src)
    local s = load()
    local it = { quote = quote, note = note,
      session_id = nonempty(src.session_id), block_id = nonempty(src.block_id),
      at = os.date("!%Y-%m-%dT%H:%M:%SZ") }
    local old = M.upsert(s.notes, it)
    save(s)
    return it, old, #s.notes
  end

  -- Rows that act on the whole list: paste it into the pane the selection
  -- came from, or review it.
  local function list_rows(n, target)
    local out = {}
    if n == 0 then return out end
    if target.block_id then
      local name = pane_name(target)
      out[#out + 1] = { id = PASTE, icon = "terminal",
        title = "paste " .. count_notes(n) .. " into " .. (name and ("“" .. name .. "”") or "this pane"),
        subtitle = "the pane you selected from · after a blank line, not sent" }
    end
    out[#out + 1] = { id = REVIEW, icon = "document", title = "review " .. count_notes(n),
      subtitle = "untick to drop · Annotate: Undo brings them back" }
    return out
  end

  -- Ask for a note on one quote. The rows are the types, … note, the quote
  -- itself (edits it), then paste and review when there are notes. Every
  -- type opens a field for more words; Escape there comes back here. Typed
  -- text is a note of its own, as typed. Returns the quote (maybe edited)
  -- and the note; nil when cancelled or after a paste.
  local function ask(quote, target)
    while true do
      local n = #load().notes
      local flagged = M.garbled(quote)
      local items = {}
      for _, r in ipairs(rows) do items[#items + 1] = { id = r.id, title = r.title, subtitle = r.subtitle } end
      items[#items + 1] = { id = NOTE, title = "…  note", subtitle = "your own words, or type them here", icon = "plus" }
      items[#items + 1] = { id = EDIT, title = "“" .. clip(quote, QUOTE_MAX) .. "”", icon = "document",
        subtitle = flagged and "⚠ may cross a pane border · pick to edit the quote" or "pick to edit the quote" }
      for _, r in ipairs(list_rows(n, target)) do items[#items + 1] = r end
      local picked = rex.ui.pick{
        -- the title sits in the field, so keep it short
        title = "Annotate" .. (flagged and " ⚠" or "") .. (n > 0 and (" · " .. n .. " noted") or ""),
        placeholder = "“" .. clip(quote, 40) .. "” — pick a type, or type a note",
        items = items,
        allow_other = true,
      }
      if picked == nil then return nil end
      local id, text = picked, nil
      if type(picked) == "table" then id, text = picked.id or (picked.ids and picked.ids[1]), picked.text end
      if text then
        if trim(text) ~= "" then return quote, trim(text) end -- nothing typed asks again
      elseif id == EDIT then
        local q = rex.ui.input{ title = "Edit the quote", value = quote, confirm = "Use" }
        if q and trim(q) ~= "" then quote = trim(q) end
      elseif id == NOTE then
        local note = rex.ui.input{ title = "note — “" .. clip(quote, 40) .. "”",
          placeholder = "your own words", confirm = "Save" }
        if note and trim(note) ~= "" then return quote, trim(note) end
      elseif id == PASTE then
        paste_into(target)
        return nil
      elseif id == REVIEW then
        review()
      elseif by_id[id] then
        local r = by_id[id]
        local more = rex.ui.input{ title = r.label .. " — “" .. clip(quote, 40) .. "”",
          placeholder = r.placeholder or "more words (optional)", confirm = "Save" }
        if more ~= nil then return quote, M.join(r.note, more) end -- empty Enter: the bare type
      end
    end
  end

  -- After a save: what was saved, and what to do next. Returns "again" when
  -- the save was undone, to answer the same quote again.
  local function hub(it, old, target)
    local saved = { id = DONE, icon = "tag", title = "saved: " .. clip(it.note, 80),
      subtitle = "on “" .. clip(it.quote, 60) .. "” · pick or Escape to keep annotating" }
    while true do
      local s = load()
      local present = false
      for _, n in ipairs(s.notes) do present = present or same(n, it) end
      local items = { saved }
      for _, r in ipairs(list_rows(#s.notes, target)) do items[#items + 1] = r end
      if present then
        items[#items + 1] = { id = UNDO, icon = "clock",
          title = old and "undo: put back the earlier note" or "undo: take this note back",
          subtitle = "and answer this quote again" }
      end
      local picked = rex.ui.pick{
        title = (old and "Replaced" or "Saved") .. " · " .. #s.notes .. " noted",
        items = items,
      }
      if picked == PASTE then paste_into(target); return end
      if picked == UNDO then unsave(it, old); return "again" end
      if picked ~= REVIEW then return end -- DONE, Escape, or no app
      review()
    end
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

      if args.note then
        local _, old, count = add(quote, args.note, src)
        return { count = count, replaced = old ~= nil }
      end
      while true do
        local q, note = ask(quote, src)
        if note == nil then return end
        quote = q
        local it, old, count = add(quote, note, src)
        if hub(it, old, src) ~= "again" then return { count = count, replaced = old ~= nil } end
      end
    end,
  }

  rex.action{
    name = "annotate_paste",
    title = "Annotate: Paste Notes into Pane",
    category = "Annotate",
    run = function(ctx)
      local n = paste_into(ctx)
      if n > 0 then return { count = n } end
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
      local kept, dropped = review()
      if kept then return { count = kept, dropped = dropped } end
    end,
  }

  rex.action{
    name = "annotate_undo",
    title = "Annotate: Undo Last Paste, Copy or Drop",
    description = "Brings back the notes the last paste, copy or review drop took away.",
    category = "Annotate",
    run = function()
      local count, restored = undo()
      if count then return { count = count, restored = restored } end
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
