-- rex-annotate: annotate terminal output, then hand the notes to an agent.
--
--   require("annotate").setup()            -- defaults below
--   require("annotate").setup{
--     keys = { add = "alt+a", copy = false },  -- false leaves a key unbound
--     verdicts = { { key = "y", note = "yes" }, "looks good" },
--     watch = false,                           -- no modal on selection
--   }
--
-- Select text in any pane and a prompt asks for a note: y yes, n no,
-- ? explain this to me, … your own words. Repeat. The paste key sends every
-- pending annotation into the focused pane as one paste; the copy key puts
-- them on the clipboard. Either one clears the list. With watch off, copy
-- the text and press the add key instead.

local M = {}

M.defaults = {
  keys = {
    mode = "cmd+shift+m",       -- turn the selection prompt on or off
    add = "cmd+shift+a",        -- annotate the copied text
    paste = "cmd+shift+enter",  -- paste all annotations into the focused pane
    copy = false,               -- copy all annotations to the clipboard
    review = "cmd+shift+r",     -- review / drop annotations
  },
  -- key: what the row starts with, and what typing just that key answers
  verdicts = {
    { key = "y", note = "yes" },
    { key = "n", note = "no" },
    { key = "?", note = "explain this to me" },
  },
  watch = true, -- ask on every selection, from the moment the config loads
}

-- ponytail: a JSON file, not Lua state, so notes survive `rex config reload`.
local DIR = os.getenv("XDG_STATE_HOME") or (os.getenv("HOME") .. "/.local/state")
local STATE = DIR .. "/rex-annotate.json"

local function load()
  local f = io.open(STATE)
  if not f then return {} end
  local items = rex.json.decode(f:read("*a")) or {}
  f:close()
  return items
end

local function save(items)
  rex.exec({ "mkdir", "-p", DIR })
  local f = assert(io.open(STATE, "w"))
  -- encode turns an empty table into {}, keep it an array
  f:write(#items == 0 and "[]" or rex.json.encode(items))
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
    rex.exec({ REX, "do", "annotate_add", "quote=" .. text }) -- runs on this machine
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

-- palette rows are one line: fold whitespace, let the palette clip
local function short(s) return (s:gsub("%s+", " ")) end
local function preview(s) s = short(s) return #s > 40 and s:sub(1, 39) .. "…" or s end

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

-- verdicts may be plain strings (no key) or { key = , note = }
local function verdict_rows(verdicts)
  local rows = {}
  for i, v in ipairs(verdicts) do
    if type(v) == "string" then v = { note = v } end
    rows[i] = { id = "v" .. i, key = v.key, note = v.note,
      title = v.key and (v.key .. "  " .. v.note) or v.note }
  end
  return rows
end

function M.setup(opts)
  opts = opts or {}
  local keys = {}
  for name, key in pairs(M.defaults.keys) do
    keys[name] = key
    if opts.keys and opts.keys[name] ~= nil then keys[name] = opts.keys[name] end
  end
  local rows = verdict_rows(opts.verdicts or M.defaults.verdicts)
  local NOTE, EDIT = "note", "edit"

  -- Ask for a note on one quote: y | n | ? | … as pick rows, or type a note
  -- straight in. Returns the quote (maybe edited) and the note; nil when
  -- the person cancelled.
  local function ask(quote)
    while true do
      local flagged = M.garbled(quote)
      local items = {}
      if flagged then
        items[1] = { id = EDIT, title = "✎  edit the quote", subtitle = "it may cross a pane border", icon = "gear" }
      end
      for _, r in ipairs(rows) do items[#items + 1] = { id = r.id, title = r.title } end
      items[#items + 1] = { id = NOTE, title = "…  note", subtitle = "your own words", icon = "plus" }
      local picked = rex.ui.pick{
        -- the title sits in the field, so keep it short; the quote is in
        -- the placeholder (gone once you type)
        title = flagged and "Annotate ⚠" or "Annotate",
        placeholder = "“" .. preview(quote) .. "” — pick, or type a note",
        items = items,
        allow_other = true,
      }
      if picked == nil then return nil end
      local id, text = picked, nil
      if type(picked) == "table" then id, text = picked.id or (picked.ids and picked.ids[1]), picked.text end
      if text then
        -- typing just a row's key answers that row
        for _, r in ipairs(rows) do
          if r.key and trim(text) == r.key then return quote, r.note end
        end
        if trim(text) == "…" then id, text = NOTE, nil else return quote, text end
      end
      if id == EDIT then
        local q = rex.ui.input{ title = "Edit the quote", value = quote, confirm = "Use" }
        if q and trim(q) ~= "" then quote = trim(q) end
      elseif id == NOTE then
        local note = rex.ui.input{ title = "Note", placeholder = "“" .. preview(quote) .. "”", confirm = "Save" }
        if note == nil or trim(note) == "" then return nil end
        return quote, note
      else
        for _, r in ipairs(rows) do
          if r.id == id then return quote, r.note end
        end
        return nil
      end
    end
  end

  local function add(quote, note)
    local items = load()
    items[#items + 1] = { quote = quote, note = note }
    save(items)
    return #items
  end

  rex.action{
    name = "annotate_add",
    title = "Annotate: Add Note to Copied Text",
    category = "Annotate",
    args = { quote = "string?", note = "string?" },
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

      local note = args.note
      if not note then quote, note = ask(quote) end
      if note == nil then return end
      return { count = add(quote, note) }
    end,
  }

  rex.action{
    name = "annotate_paste",
    title = "Annotate: Paste Notes into Pane",
    category = "Annotate",
    run = function(ctx)
      local items = load()
      if #items == 0 then return end
      local _, err = rex.call("block.event", {
        session_id = ctx.session_id,
        block_id = ctx.block_id,
        event = { type = "paste", payload = { text = M.format(items) } },
      })
      if err then error(err) end
      save({})
      return { count = #items }
    end,
  }

  rex.action{
    name = "annotate_copy",
    title = "Annotate: Copy Notes",
    category = "Annotate",
    run = function()
      local items = load()
      if #items == 0 then return end
      if not first_ok(WRITERS, { stdin = M.format(items) }) then
        error("annotate: no clipboard tool found")
      end
      save({})
      return { count = #items }
    end,
  }

  rex.action{
    name = "annotate_review",
    title = "Annotate: Review / Remove Notes",
    category = "Annotate",
    run = function()
      local items = load()
      if #items == 0 then return end
      local list = {}
      for i, it in ipairs(items) do
        list[i] = { id = tostring(i), title = short(it.note), subtitle = short(it.quote), selected = true }
      end
      local keep = rex.ui.pick{ title = "Keep these annotations", items = list, multiple = true, confirm = "Keep" }
      if keep == nil then return end
      local kept = {}
      for _, id in ipairs(keep) do kept[#kept + 1] = items[tonumber(id)] end
      save(kept)
      return { count = #kept }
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
    description = "While on, every mouse selection asks for a note.",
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
