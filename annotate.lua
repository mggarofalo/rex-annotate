-- rex-annotate: annotate terminal output, then hand the notes to an agent.
--
--   require("annotate").setup()            -- defaults below
--   require("annotate").setup{
--     keys = { add = "alt+a", undo = "alt+z" }, -- false leaves a key unbound
--     verdicts = { { label = "yes, do it", note = "yes" }, "looks good" },
--     watch = false,                           -- no modal on selection
--     debounce = 0.3,                          -- seconds a selection must settle
--   }
--
-- Select text in any pane (a program's own copy counts only in Claude Code)
-- and a prompt asks for a response: yes, explain,
-- no, change this, context. Its first row is the quote itself, which saves
-- nothing, so a stray Enter can't. Each response opens a field for more
-- words (Enter alone saves the bare response, except where the response
-- needs text); text typed into the prompt is a note as typed. After a save
-- a prompt offers the next step: review this pane's notes, paste them into
-- it, or take the save back; Escape keeps annotating. Notes belong to the
-- pane they came from: the paste key pastes the focused pane's notes into
-- it, and Copy Notes puts them on the clipboard. Either one takes them off
-- the list, and Restore Notes brings them back. Review lists a pane's notes
-- to paste, copy, restore or clear them, or to edit, retype or delete one.
-- Closing a pane drops its notes. With watch off, copy the text and press
-- the add key.

local M = {}

M.defaults = {
  keys = {
    mode = "cmd+shift+m",       -- turn the selection prompt on or off
    add = "cmd+shift+a",        -- annotate the copied text
    paste = "cmd+shift+enter",  -- paste the focused pane's notes into it
    copy = false,               -- copy the focused pane's notes to the clipboard
    review = "cmd+shift+r",     -- review the focused pane's notes: paste, copy, edit, delete
    undo = false,               -- restore what the last paste, copy, clear or delete took
  },
  -- label: the row's words (default: note). placeholder: the hint in the
  -- field that picking the row opens for more words. required: Enter on an
  -- empty field goes back to the rows instead of saving the bare note.
  verdicts = {
    { label = "yes, do it", note = "yes", placeholder = "and… (optional)" },
    { label = "explain / why?", note = "explain this to me", placeholder = "what's unclear, or why do you doubt it?" },
    { label = "no, that's wrong", note = "no", placeholder = "what's actually true / what you meant" },
    { label = "change this", note = "change this:", placeholder = "change it to… / drop… / prefer…", required = true },
    { label = "context / FYI", note = "context:", placeholder = "what the agent should know", required = true },
  },
  watch = true, -- ask on every selection, from the moment the config loads
  -- seconds a selection must stay unchanged before it asks: a double or
  -- triple click copies the word first, then the line
  debounce = 0.3,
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

-- Drops the notes of closed panes (gone: a set of block ids), pending and
-- restorable alike. They don't go to the restore slot: no pane is left to
-- reach them. Notes with no pane stay. Returns the new state and whether
-- anything went.
local function drop_panes(s, gone)
  local function keep(list)
    local out = {}
    for _, n in ipairs(list) do
      if not (n.block_id and gone[n.block_id]) then out[#out + 1] = n end
    end
    return out
  end
  local t = { notes = keep(s.notes), last = keep(s.last) }
  return t, #t.notes ~= #s.notes or #t.last ~= #s.last
end

-- The watcher calls this when Rex reports a pane closed. A second report of
-- the same close changes nothing.
function M.forget(block_id)
  local s, changed = drop_panes(load(), { [block_id] = true })
  if changed then save(s) end
  return changed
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
-- this file, for the watcher to load M.forget from
local MODULE = (debug.getinfo(1, "S").source or ""):gsub("^@", "")
local MARK = "rex-annotate watcher" -- in the script text, so ps shows it
local WATCHER = [==[
-- rex-annotate watcher
local PIDFILE, REX, MODULE, DEBOUNCE = %q, %q, %q, %s
local T = "com.superlogical.terminal"
local A = dofile(MODULE)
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
-- The text is read here, at once: a large copy is kept only a minute or so.
-- Only a selection that stays the latest for DEBOUNCE seconds asks: a
-- triple click copies the word, then the line, and only the line should ask.
-- annotate_add then runs without waiting, so a newer selection kills the
-- one still asking, which closes its prompt (Rex ends a prompt whose action
-- stopped waiting); a note it already saved stays saved.
-- It starts detached: Rex kills a handler's undetached child when the
-- handler returns, before annotate_add can open its prompt. A detached
-- handle still answers running() and kill().
local prev, prev_at, open, pending = nil, 0, nil, nil
local function ask(session_id, block_id, text)
  if owner() ~= me then return end
  if open and open:running() then open:kill() end
  -- runs on this machine; -s lets the action reach the pane's session
  local argv = { REX, "do" }
  if session_id then argv[#argv + 1] = "-s"; argv[#argv + 1] = session_id end
  for _, a in ipairs({ "annotate_add", "quote=" .. text,
    "session_id=" .. tostring(session_id or ""), "block_id=" .. tostring(block_id or "") }) do
    argv[#argv + 1] = a
  end
  open = rex.exec.start(argv, { detach = true })
end
-- only: when set, a check on the source pane, run before the text is read
local function on_copy(method, only)
  return function(ctx, ev)
    if owner() ~= me then return end
    if only and not only(rex.block.call, ctx.session_id, ctx.block_id) then return end
    local text = ev.text
    if not text and ev.id then -- large copies come in two steps
      local r = rex.block.call(T, method, { session_id = ctx.session_id, block_id = ctx.block_id, id = ev.id, max_bytes = 983040 })
      text = r and r.data
    end
    if not (text and text:match("%%S")) then return end
    -- some programs copy the same text twice in a row, sometimes further
    -- apart than DEBOUNCE
    if text == prev and os.time() - prev_at <= 1 then return end
    prev, prev_at = text, os.time()
    if pending then pending:cancel() end
    local session_id, block_id = ctx.session_id, ctx.block_id
    pending = rex.after(DEBOUNCE, function()
      pending = nil
      ask(session_id, block_id, text)
    end)
  end
end
-- Rex's own selection asks in every pane, shells too. A program's copy asks
-- only from Claude Code: a vim yank or a TUI's copy button is not a note.
rex.on("terminal.selection_copied", on_copy("blob_read"))
rex.on("terminal.clipboard_written", on_copy("clipboard_read", A.claude_pane))
-- A closed pane's notes go at once. One close can be reported twice, and a
-- closed window, floating layer or session reports each of its panes.
rex.on("block_closed", function(_, ev)
  if owner() ~= me or not ev.block_id then return end
  A.forget(ev.block_id)
end)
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
    os.getenv("HOME") .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
    "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex" }) do
    -- rex.exec can raise for a program missing from PATH, rather than return not-ok.
    local ran, r = pcall(rex.exec, { bin, "version" })
    if ran and r and r.ok then return bin end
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

-- Whether the pane's foreground program is Claude Code: its argv0 or the
-- path it was started by is `claude`, or a root Program Status record says
-- `claude-code` and was reported by that same process (a record left by a
-- Claude that has exited doesn't count). When Rex can't say what the pane
-- runs, it counts as Claude: a stray prompt costs an Escape, a missed one
-- loses a selection. call: rex.block.call.
function M.claude_pane(call, session_id, block_id)
  local p = { session_id = session_id, block_id = block_id }
  local ok, r = pcall(call, TERMINAL, "process", p)
  local fg = ok and type(r) == "table" and r.foreground
  if type(fg) ~= "table" then return true end
  local function base(s) return type(s) == "string" and s:match("([^/]+)$") or nil end
  if base(fg.argv0) == "claude" or base(fg.invoked_path) == "claude" then return true end
  local ok2, st = pcall(call, TERMINAL, "program_status", p)
  if not (ok2 and type(st) == "table" and type(st.records) == "table") then return true end
  for _, rec in ipairs(st.records) do
    local o = rec.owner
    if rec.id == nil and rec.effective_app == "claude-code" and type(o) == "table" and o.pid == fg.pid
      and (o.name == nil or fg.name == nil or o.name == fg.name) then
      return true
    end
  end
  return false
end

-- A type's note plus what the person added: "no — revert that", and after a
-- note that ends in a colon, "change this: drop it".
function M.join(note, text)
  text = trim(text or "")
  if text == "" then return note end
  return note .. (note:match(":$") and " " or " — ") .. text
end

-- join's inverse: the verdict a note starts with (an entry of verdicts, as
-- given) and the added text. The longest matching note wins, so a verdict
-- isn't mistaken for a shorter one that is its prefix. A note no verdict
-- starts is a free note: no verdict, all of it added text.
function M.split(note, verdicts)
  local best, best_len, rest = nil, -1, note
  for _, v in ipairs(verdicts) do
    local vn = type(v) == "string" and v or v.note
    if type(vn) == "string" and #vn > best_len then
      local head = vn .. (vn:match(":$") and " " or " — ")
      if note == vn then
        best, best_len, rest = v, #vn, ""
      elseif note:sub(1, #head) == head then
        best, best_len, rest = v, #vn, trim(note:sub(#head + 1))
      end
    end
  end
  return best, rest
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

-- verdicts may be plain strings or { note, label, placeholder, required }.
-- An older config's `key` is ignored.
local function verdict_rows(verdicts)
  local rows = {}
  for i, v in ipairs(verdicts) do
    if type(v) == "string" then v = { note = v } end
    rows[i] = { id = "v" .. i, note = v.note, label = v.label or v.note, placeholder = v.placeholder,
      required = v.required == true }
  end
  return rows
end

local function nonempty(s) if s and s ~= "" then return s end end
local function count_notes(n) return n == 1 and "1 note" or (n .. " notes") end
local function same(a, b) return a.quote == b.quote and a.block_id == b.block_id and a.at == b.at end

-- Notes belong to the pane they came from. Splits notes into the pane's and
-- the rest, in order. loose: notes with no pane (a scripted annotate_add
-- without block_id) count as the pane's too; review and copy take them, so
-- they can be reached, while paste and the counts leave them out.
local function of_pane(notes, block_id, loose)
  local mine, rest = {}, {}
  for _, n in ipairs(notes) do
    if (block_id and n.block_id == block_id) or (loose and n.block_id == nil) then
      mine[#mine + 1] = n
    else
      rest[#rest + 1] = n
    end
  end
  return mine, rest
end

-- An action can reach only the session it runs in. For another, attach for
-- the length of fn (detaching from the action's own session would cut it
-- off). Returns fn's results, or nil and the reason when attaching fails.
local function in_session(ctx, session_id, fn)
  if not session_id or session_id == ctx.session_id then return fn() end
  local ok, err = rex.call("session.attach", { session_id = session_id })
  if not ok then return nil, err end
  local r = { pcall(fn) }
  rex.call("session.detach", { session_id = session_id })
  if not r[1] then error(r[2], 0) end
  return (unpack or table.unpack)(r, 2)
end

-- The pane's title, to name it in a row; nil when unknown.
local function pane_name(ctx, target)
  if not target.block_id then return nil end
  local t = in_session(ctx, target.session_id, function()
    local ok, r = pcall(rex.block.call, TERMINAL, "title", { session_id = target.session_id, block_id = target.block_id })
    return ok and type(r) == "table" and r.title
  end)
  if t and t:match("%S") then return clip(t, 40) end
end

-- Whether the pane's program has bracketed paste on. Without it each
-- newline of a paste is Enter, which would send the notes line by line.
-- Unknown counts as off.
local function bracketed(ctx, target)
  return in_session(ctx, target.session_id, function()
    local ok, r = pcall(rex.block.call, TERMINAL, "modes", { session_id = target.session_id, block_id = target.block_id })
    for _, m in ipairs(ok and type(r) == "table" and r.modes or {}) do
      if m.name == "bracketed_paste" or (m.number == 2004 and not m.ansi) then return m.set == true end
    end
    return false
  end) == true
end

-- The block ids a session lists, or nil when it can't be read: a destroyed
-- session looks the same as one on another server, so nothing is dropped
-- on a guess.
local function live_blocks(ctx, session_id)
  return in_session(ctx, session_id, function()
    local r = rex.session.list_blocks{ session_id = session_id }
    if not (r and r.blocks) then return nil end
    local set = {}
    for _, b in ipairs(r.blocks) do if b.block_id then set[b.block_id] = true end end
    return set
  end)
end

-- Loads the notes after dropping those of panes that closed while no
-- watcher heard it: a note whose session is listed without its pane.
local function sweep(ctx)
  local s = load()
  local sessions = {}
  for _, list in ipairs({ s.notes, s.last }) do
    for _, n in ipairs(list) do
      if n.block_id and n.session_id then sessions[n.session_id] = true end
    end
  end
  local gone = {}
  for sid in pairs(sessions) do
    local ok, live = pcall(live_blocks, ctx, sid)
    if ok and live then
      for _, list in ipairs({ s.notes, s.last }) do
        for _, n in ipairs(list) do
          if n.session_id == sid and n.block_id and not live[n.block_id] then gone[n.block_id] = true end
        end
      end
    end
  end
  if next(gone) == nil then return s end
  local t = drop_panes(s, gone)
  save(t)
  return t
end

function M.setup(opts)
  opts = opts or {}
  local keys = {}
  for name, key in pairs(M.defaults.keys) do
    keys[name] = key
    if opts.keys and opts.keys[name] ~= nil then keys[name] = opts.keys[name] end
  end
  local rows = verdict_rows(opts.verdicts or M.defaults.verdicts)
  local debounce = opts.debounce
  if debounce == nil then debounce = M.defaults.debounce end
  if type(debounce) ~= "number" or not (debounce >= 0 and debounce < math.huge) then
    error("annotate: debounce must be a number of seconds, 0 or more", 2)
  end
  local SKIP, EDIT, PASTE, REVIEW, TAKE_BACK = "skip", "edit", "paste", "review", "take_back"
  local by_id = {}
  for _, r in ipairs(rows) do by_id[r.id] = r end

  -- The list operations. Actions and palette rows both call these directly:
  -- an action run by rex.invoke can't prompt.

  -- Takes some notes off the list; they stay in `last` for Restore Notes.
  local function take(taken, rest)
    save({ notes = rest, last = taken })
  end

  -- Pastes the notes taken from pane `from` (default: the target) into
  -- target { session_id, block_id }. Returns how many it pasted. Refuses,
  -- keeping the notes, when the target has bracketed paste off.
  local function paste_into(ctx, target, from)
    local s = sweep(ctx)
    local mine, rest = of_pane(s.notes, from or target.block_id)
    if #mine == 0 then return 0 end
    if not bracketed(ctx, target) then
      error("annotate: nothing pasted: " .. (pane_name(ctx, target) or "the pane")
        .. " has bracketed paste off, so each line would be sent. Annotate: Copy Notes still works", 0)
    end
    -- a blank line first, so it doesn't run on from text already there
    local _, err = in_session(ctx, target.session_id, function()
      return rex.call("block.event", {
        session_id = target.session_id,
        block_id = target.block_id,
        event = { type = "paste", payload = { text = "\n\n" .. M.format(mine) } },
      })
    end)
    if err then error(err) end
    take(mine, rest)
    return #mine
  end

  -- Copies one pane's notes (and notes with no pane) to the clipboard and
  -- takes them off the list. Returns how many it copied.
  local function copy_notes(ctx, block_id)
    local s = sweep(ctx)
    local mine, rest = of_pane(s.notes, block_id, true)
    if #mine == 0 then return 0 end
    if not first_ok(WRITERS, { stdin = M.format(mine) }) then
      error("annotate: no clipboard tool found")
    end
    take(mine, rest)
    return #mine
  end

  -- Brings back what the last paste, copy, clear or deletes took. Returns
  -- the count and how many came back; nil when there was nothing.
  local function restore(ctx)
    local s = sweep(ctx)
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

  -- Puts fn's result in place of note `it` where it stands now: a table
  -- replaces it, nil removes it. Returns the note as it was, or nil when
  -- another writer changed or removed it since it was listed.
  local function change(it, fn)
    local s = load()
    for i, n in ipairs(s.notes) do
      if same(n, it) and n.note == it.note then
        local new = fn(n)
        if new then s.notes[i] = new else table.remove(s.notes, i) end
        save(s)
        return n
      end
    end
  end

  local function with_note(it, text)
    return { quote = it.quote, note = text, session_id = it.session_id, block_id = it.block_id, at = it.at }
  end

  -- Change type: the response types, then the chosen type's field holding
  -- the note's added text. Escape in the list goes back to the note menu,
  -- Escape in the field (or Enter on an empty field the type needs text in)
  -- back to the list. Returns the new note text, or nil.
  local function retype(it)
    local _, text = M.split(it.note, rows)
    while true do
      local items = {}
      for _, r in ipairs(rows) do items[#items + 1] = { id = r.id, title = r.label, subtitle = r.placeholder } end
      local id = rex.ui.pick{ title = "Change type · " .. clip(it.note, 60), items = items }
      local r = by_id[id]
      if not r then return nil end
      local more = rex.ui.input{ title = r.label .. " — “" .. clip(it.quote, 40) .. "”", value = text,
        placeholder = r.placeholder or "more words (optional)", confirm = "Save" }
      if more ~= nil and not (r.required and trim(more) == "") then return M.join(r.note, more) end
    end
  end

  -- A note picked in review: edit it, change its type or delete it.
  -- deleted: this visit's deletes, which form one restorable batch. Escape
  -- goes back to the list, and so does every change.
  local function note_menu(it, deleted)
    while true do
      local picked = rex.ui.pick{ title = clip(it.note, 80), items = {
        { id = "edit", icon = "document", title = "edit the note", subtitle = "rewrite it, keeping its quote and place" },
        { id = "type", title = "change type", subtitle = "pick another response, keep the added words" },
        { id = "delete", title = "delete", subtitle = "Annotate: Restore Notes brings it back" },
      } }
      if picked == "edit" then
        local text = rex.ui.input{ title = "Edit the note", value = it.note, confirm = "Save" }
        if text and trim(text) ~= "" then change(it, function(n) return with_note(n, trim(text)) end); return end
      elseif picked == "type" then
        local text = retype(it)
        if text then change(it, function(n) return with_note(n, text) end); return end
      elseif picked == "delete" then
        local gone = change(it, function() return nil end)
        if gone then
          deleted[#deleted + 1] = gone
          local s = load()
          save({ notes = s.notes, last = deleted })
        end
        return
      else
        return -- Escape
      end
    end
  end

  -- One pane's notes (and notes with no pane), as a single-choice list. A
  -- header row first, which closes review: the palette highlights the first
  -- row, so a stray Enter lands there and pastes nothing. Then paste, copy,
  -- restore and clear, then one row per note. Every row but paste and copy
  -- opens the list again. Returns "done" after a paste or a copy; nil when
  -- closed (header, Escape) or when there is nothing to show.
  -- target: the pane, { session_id, block_id }.
  local function review(ctx, target)
    local deleted = {} -- this visit's deletes: one restorable batch
    while true do
      local s = sweep(ctx)
      local mine, rest = of_pane(s.notes, target.block_id, true)
      if #mine == 0 and #s.last == 0 then return end
      local n = #of_pane(s.notes, target.block_id)
      local name = pane_name(ctx, target)
      local items = { { id = "close", title = name and ("“" .. name .. "”") or "this pane",
        subtitle = "close · or pick below" } }
      if n > 0 and target.block_id then
        items[#items + 1] = { id = "paste", icon = "terminal",
          title = "paste " .. count_notes(n) .. " into " .. (name and ("“" .. name .. "”") or "this pane"),
          subtitle = "after a blank line, not sent" }
      end
      if #mine > 0 then
        items[#items + 1] = { id = "copy", icon = "document", title = "copy " .. count_notes(#mine),
          subtitle = "to the clipboard" }
      end
      if #s.last > 0 then
        items[#items + 1] = { id = "restore", icon = "clock", title = "restore " .. count_notes(#s.last),
          subtitle = "what the last paste, copy, clear or delete took" }
      end
      if #mine > 0 then
        items[#items + 1] = { id = "clear", title = "clear " .. count_notes(#mine),
          subtitle = "Annotate: Restore Notes brings them back" }
      end
      for i, it in ipairs(mine) do
        items[#items + 1] = { id = "n" .. i, title = short(it.note), subtitle = short(it.quote) }
      end
      local picked = rex.ui.pick{ title = "Review · " .. count_notes(#mine), items = items }
      local i = type(picked) == "string" and tonumber(picked:match("^n(%d+)$") or "")
      if picked == "paste" then paste_into(ctx, target); return "done" end
      if picked == "copy" then copy_notes(ctx, target.block_id); return "done" end
      if picked == "restore" then
        restore(ctx)
        deleted = {}
      elseif picked == "clear" then
        take(mine, rest)
        deleted = mine
      elseif i and mine[i] then
        note_menu(mine[i], deleted)
      else
        return -- the header row, Escape, or no app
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
    return it, old, #of_pane(s.notes, it.block_id, not it.block_id)
  end

  -- Ask for a note on one quote. The first row is the quote itself and
  -- saves nothing: the palette always highlights the first row, so a stray
  -- Enter lands there. The response types follow, then `edit the quote`
  -- when the selection looks garbled. Every type opens a field for more
  -- words; Escape there comes back here, and so does Enter on an empty
  -- field for a type that needs text. Typed text is a note of its own, as
  -- typed. Returns the quote (maybe edited) and the note; nil when skipped.
  local function ask(quote, src)
    while true do
      local n = #of_pane(load().notes, src.block_id)
      local flagged = M.garbled(quote)
      local items = { { id = SKIP, title = (flagged and "⚠ " or "") .. "“" .. clip(quote, 40) .. "”",
        subtitle = "skip: save nothing" } }
      for _, r in ipairs(rows) do items[#items + 1] = { id = r.id, title = r.label, subtitle = r.placeholder } end
      if flagged then
        items[#items + 1] = { id = EDIT, title = "edit the quote", icon = "document",
          subtitle = "⚠ it may cross a pane border or a tool row's gutter" }
      end
      local picked = rex.ui.pick{
        title = "Annotate" .. (n > 0 and (" · " .. n .. " noted here") or ""),
        placeholder = "pick a response, or type a note",
        items = items,
        allow_other = true,
      }
      if picked == nil then return nil end
      local id, text = picked, nil
      if type(picked) == "table" then id, text = picked.id or (picked.ids and picked.ids[1]), picked.text end
      if text then
        if trim(text) ~= "" then return quote, trim(text) end -- nothing typed asks again
      elseif id == SKIP then
        return nil
      elseif id == EDIT then
        local q = rex.ui.input{ title = "Edit the quote", value = quote, confirm = "Use" }
        if q and trim(q) ~= "" then quote = trim(q) end
      elseif by_id[id] then
        local r = by_id[id]
        local more = rex.ui.input{ title = r.label .. " — “" .. clip(quote, 40) .. "”",
          placeholder = r.placeholder or "more words (optional)", confirm = "Save" }
        -- empty Enter: the bare type, unless it needs text
        if more ~= nil and not (r.required and trim(more) == "") then return quote, M.join(r.note, more) end
      end
    end
  end

  -- After a save: what was saved, and the next step for the quote's pane.
  -- Review comes first because the palette highlights the first row and
  -- Enter picks it: review only shows the list, where a paste writes into
  -- the agent's pane. Escape closes it to keep annotating. Returns "again"
  -- when the save was taken back, to answer the same quote again.
  local function hub(ctx, it, old, target)
    while true do
      local s = load()
      local n = #of_pane(s.notes, target.block_id)
      local r = #of_pane(s.notes, target.block_id, true)
      local present = false
      for _, x in ipairs(s.notes) do present = present or same(x, it) end
      local items = {}
      if r > 0 then
        items[#items + 1] = { id = REVIEW, icon = "document", title = "review " .. count_notes(r),
          subtitle = "paste, copy, edit or delete · then back here" }
      end
      if n > 0 and target.block_id then
        local name = pane_name(ctx, target)
        items[#items + 1] = { id = PASTE, icon = "terminal",
          title = "paste " .. count_notes(n) .. " into " .. (name and ("“" .. name .. "”") or "this pane"),
          subtitle = "the pane you selected from · after a blank line, not sent" }
      end
      if present then
        items[#items + 1] = { id = TAKE_BACK, icon = "clock", title = "take back",
          subtitle = (old and "put back the earlier note" or "take this note back") .. " and answer this quote again" }
      end
      if #items == 0 then return end
      local picked = rex.ui.pick{
        title = (old and "Replaced: " or "Saved: ") .. clip(it.note, 60) .. " · " .. n .. " noted",
        items = items,
      }
      if picked == PASTE then paste_into(ctx, target); return end
      if picked == TAKE_BACK then unsave(it, old); return "again" end
      if picked ~= REVIEW then return end -- Escape, or no app
      if review(ctx, target) == "done" then return end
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
      src = { session_id = nonempty(src.session_id), block_id = nonempty(src.block_id) }

      if args.note then
        local _, old, count = add(quote, args.note, src)
        return { count = count, replaced = old ~= nil }
      end
      sweep(ctx)
      while true do
        local q, note = ask(quote, src)
        if note == nil then return end
        quote = q
        local it, old, count = add(quote, note, src)
        if hub(ctx, it, old, src) ~= "again" then return { count = count, replaced = old ~= nil } end
      end
    end,
  }

  rex.action{
    name = "annotate_paste",
    title = "Annotate: Paste Notes into Pane",
    description = "Pastes the notes taken from this pane into it, unsent. from: take another pane's notes.",
    category = "Annotate",
    args = { from = "string?" }, -- the block the notes came from (default: this one)
    run = function(ctx, args)
      local n = paste_into(ctx, ctx, args and nonempty(args.from))
      if n > 0 then return { count = n } end
    end,
  }

  rex.action{
    name = "annotate_copy",
    title = "Annotate: Copy Notes",
    description = "Copies the notes taken from this pane to the clipboard.",
    category = "Annotate",
    run = function(ctx)
      local n = copy_notes(ctx, ctx.block_id)
      if n > 0 then return { count = n } end
    end,
  }

  rex.action{
    name = "annotate_review",
    title = "Annotate: Review Notes",
    description = "This pane's notes: paste, copy, restore, clear, or pick one to edit, retype or delete.",
    category = "Annotate",
    run = function(ctx)
      review(ctx, { session_id = ctx.session_id, block_id = ctx.block_id })
    end,
  }

  -- The id stays annotate_undo, so existing key bindings keep working.
  rex.action{
    name = "annotate_undo",
    title = "Annotate: Restore Notes",
    description = "Brings back the notes the last paste, copy, clear or deletes in review took. Pasted text stays where it was pasted.",
    category = "Annotate",
    run = function(ctx)
      local count, restored = restore(ctx)
      if count then return { count = count, restored = restored } end
    end,
  }

  local function start_watcher(server)
    local bin = rex_bin(opts.rex)
    local argv = { bin }
    if server then argv[#argv + 1] = "-S"; argv[#argv + 1] = server end
    for _, a in ipairs({ "do", "--all", "-e", WATCHER:format(PIDFILE, bin, MODULE, tostring(debounce)) }) do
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
