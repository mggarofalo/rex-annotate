-- rex-annotate: annotate terminal output, then hand the notes to an agent.
--
--   require("annotate").setup()            -- defaults below
--   require("annotate").setup{
--     keys = { add = "alt+a", undo = "alt+z" }, -- false leaves a key unbound
--     verdicts = { { label = "yes, do it", note = "yes" }, "looks good" },
--     watch = false,                           -- record no selections
--     debounce = 0.3,                          -- seconds a selection must settle
--   }
--
-- Select text in any pane (a program's own copy counts only in Claude Code)
-- and it is recorded for that pane; nothing opens, so copying stays plain.
-- The add key (cmd+shift+a) opens a prompt for the
-- focused pane's last selection, else the newest of any pane, else the
-- clipboard, and asks for a response: yes, explain, no, change this,
-- context. Its first row is the quote itself, which saves
-- nothing, so a stray Enter can't. Each response opens a field for more
-- words (Enter alone saves the bare response, except where the response
-- needs text); text typed into the prompt is a note as typed. After a save
-- a prompt offers the next step: review this pane's notes, paste them into
-- it, or take the save back; Escape keeps annotating. Notes belong to the
-- pane they came from: the paste key pastes the focused pane's notes into
-- it, and Copy Notes puts them on the clipboard. Either one takes them off
-- the list, and Restore Notes brings them back. Review lists a pane's notes
-- to paste, copy, restore or clear them, or to edit, retype or delete one.
-- Closing a pane drops its notes and its record.

local M = {}

M.defaults = {
  -- keys: the platform's (P.keys below): cmd on macOS, ctrl on Windows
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
  -- true: a watcher started at config load records each selection for
  -- the add key. false: no watcher, so the add key falls back to the
  -- clipboard.
  watch = true,
  -- seconds a selection must stay unchanged before it is recorded: a
  -- double or triple click copies the word first, then the line
  debounce = 0.3,
}

-- A token no other watcher has: the time, a random number and this
-- process's address for a fresh table.
math.randomseed(os.time() + math.floor(os.clock() * 1e6))
local function token()
  return ("%d-%d-%s"):format(os.time(), math.random(1, 2 ^ 30), tostring({}):match("%x+$") or "")
end

-- What differs between platforms, in one place: where state lives, how a
-- folder is made, the clipboard commands and where the rex binary may be.
local P = {}

P.keys = {
  add = "cmd+shift+a",        -- annotate the last selection
  paste = "alt+shift+cmd+a",  -- paste the focused pane's notes into it
  copy = false,               -- copy the focused pane's notes to the clipboard
  review = "cmd+shift+r",     -- review the focused pane's notes: paste, copy, edit, delete
  undo = false,               -- restore what the last paste, copy, clear or delete took
}

-- The home folder. Windows has no HOME; without the USERPROFILE fallback
-- the plugin fails at load and Rex drops the whole init.lua with it.
local function home(getenv) return getenv("HOME") or getenv("USERPROFILE") or "" end

-- The folder for the state files, from getenv (os.getenv).
function P.state_dir(getenv)
  local xdg = getenv("XDG_STATE_HOME")
  if xdg and xdg ~= "" then return xdg end
  return home(getenv) .. "/.local/state"
end

-- Runs a command and waits for it, as rex.exec does. Every command this
-- plugin runs goes through here or P.start, so a platform can change how.
function P.exec(argv, opts) return rex.exec(argv, opts) end

-- Starts a command that outlives the action that started it, as
-- rex.exec.start does with detach.
function P.start(argv, opts) return rex.exec.start(argv, opts) end

-- Makes dir and its parents; one that exists is fine.
function P.make_dir(dir) P.exec({ "mkdir", "-p", dir }) end

-- ponytail: clipboard runs where the Rex server runs, so this is local-server
-- only. A remote server would need the selection_copied event instead.
P.readers = { { "pbpaste" }, { "wl-paste", "-n" }, { "xclip", "-o", "-selection", "clipboard" } }
P.writers = { { "pbcopy" }, { "wl-copy" }, { "xclip", "-selection", "clipboard" } }
-- Whether a key forwarded to another host sends this machine's clipboard
-- along, for the host to fall back on. pbpaste is cheap.
P.send_clipboard = true

-- A new empty file beside path that only the owner can read, from mktemp.
function P.temp_file(path)
  local r = P.exec({ "mktemp", path .. ".XXXXXX" })
  return r and r.ok and r.stdout:gsub("%s+$", "") or nil
end

-- Puts tmp in path's place in one step.
function P.replace(tmp, path) return os.rename(tmp, path) end

-- The rex binaries to try, in order. The server's PATH is minimal on macOS,
-- so the app's own copies come after the name.
function P.rex_candidates(getenv, override)
  return { override or "rex",
    home(getenv) .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
    "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex" }
end

-- Whether bin is there to run. Rex logs a config warning when rex.exec
-- raises for a missing program, even under pcall, so sh looks for it first.
function P.has_program(bin)
  local found = P.exec({ "/bin/sh", "-c", 'command -v "$1" >/dev/null', "sh", bin })
  return found and found.ok or false
end

-- What to run the rex candidate bin by, when it is there and runs.
function P.find_rex(bin)
  if not P.has_program(bin) then return nil end
  local ran, r = pcall(P.exec, { bin, "version" })
  return ran and r and r.ok and bin or nil
end

-- Windows has no sh, mkdir -p, mktemp or ps, and Rex logs a config warning
-- for each program it can't find, so the platform's own tools stand in.
local WIN = setmetatable({}, { __index = P })

-- In Rex's keys cmd is the Windows key there, so Windows binds ctrl.
WIN.keys = {
  add = "ctrl+shift+a",       -- the Windows client's select-all key, taken over
  paste = "ctrl+alt+shift+a",
  copy = false,
  review = "ctrl+shift+r",
  undo = false,
}

-- Rex's server has no console, so Windows gives every console program it
-- starts a console window of its own: one key press flashed several, and
-- the forwarded `rex do` held one open while its prompt showed. wscript
-- has no window, and this launcher, run by it, starts the command with
-- its window hidden. It reads the command line from the file named first,
-- since its own arguments can't carry a quote, waits for the command,
-- then deletes every file it was given. Its exit code is the command's.
local LAUNCHER = [[
var fso = new ActiveXObject("Scripting.FileSystemObject"), a = WScript.Arguments;
var s = new ActiveXObject("ADODB.Stream");
s.Type = 2; s.Charset = "utf-8"; s.Open(); s.LoadFromFile(a(0));
var line = s.ReadText(); s.Close();
var code = new ActiveXObject("WScript.Shell").Run(line, 0, true);
for (var i = 0; i < a.length; i++) { try { fso.DeleteFile(a(i), true); } catch (e) {} }
WScript.Quit(code);
]]

local function write_file(path, text)
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end

-- A new file name in the user's temp folder, for the launcher's files.
local function temp_dir() return os.getenv("TEMP") or os.getenv("TMP") or P.state_dir(os.getenv) end
local function scratch(ext) return temp_dir() .. "\\rex-annotate-" .. token() .. ext end

-- argv as one Windows command line: each argument quoted so the program
-- splits it back unchanged (CommandLineToArgvW), and whenever cmd would
-- read it as an operator. Run expands %NAME% pairs, which no quoting
-- stops, so a line with two % is refused.
function M.win_cmdline(argv)
  local out = {}
  for i, a in ipairs(argv) do
    if a == "" or a:find('[%s"&|<>^()]') then
      a = '"' .. a:gsub('(\\*)"', '%1%1\\"'):gsub("(\\+)$", "%1%1") .. '"'
    end
    out[i] = a
  end
  local line = table.concat(out, " ")
  assert(select(2, line:gsub("%%", "")) < 2, "annotate: a command with two % can't run hidden on Windows")
  return line
end

-- argv through cmd, for its redirects. cmd pairs every quote, so it can't
-- see an escaped one: an argument holding a quote is refused.
local function through_cmd(argv, redirects)
  for _, a in ipairs(argv) do
    assert(not a:find('"', 1, true), "annotate: a quote in a command run through cmd")
  end
  return 'cmd /d /s /c "' .. M.win_cmdline(argv) .. redirects .. '"'
end

-- Runs line hidden through the launcher, with run (rex.exec or
-- rex.exec.start) and its opts. files go when the command exits.
local function launch(line, files, run, opts)
  local js = temp_dir() .. "\\rex-annotate-hidden.js"
  local f = io.open(js, "rb")
  local have = f and f:read("*a")
  if f then f:close() end
  if have ~= LAUNCHER then write_file(js, LAUNCHER) end
  local cmd = scratch(".cmd")
  write_file(cmd, line)
  local argv = { (os.getenv("SystemRoot") or "C:\\Windows") .. "\\System32\\wscript.exe", "//B", "//Nologo", js, cmd }
  for _, file in ipairs(files) do argv[#argv + 1] = file end
  return run(argv, opts)
end

-- rex.exec, hidden: stdin, stdout and stderr go through files.
function WIN.exec(argv, opts)
  opts = opts or {}
  local inp, out, err = scratch(".in"), scratch(".out"), scratch(".err")
  local line = through_cmd(argv, ' <"' .. inp .. '" >"' .. out .. '" 2>"' .. err .. '"')
  write_file(inp, opts.stdin or "")
  local r, why = launch(line, { inp }, rex.exec, { timeout = opts.timeout })
  local function take(path)
    local f = io.open(path, "rb")
    local text = f and f:read("*a") or ""
    if f then f:close() end
    os.remove(path)
    return opts.text == false and text or (text:gsub("\r\n", "\n"))
  end
  local stdout, stderr = take(out), take(err)
  if not r then return nil, why end
  return { ok = r.code == 0, code = r.code, stdout = stdout, stderr = stderr, timed_out = r.timed_out }
end

-- rex.exec.start, hidden. stdin goes through a file, deleted when the
-- command exits.
function WIN.start(argv, opts)
  opts = opts or {}
  if opts.stdin == nil then
    return launch(M.win_cmdline(argv), {}, rex.exec.start, { detach = opts.detach })
  end
  local inp = scratch(".in")
  local line = through_cmd(argv, ' <"' .. inp .. '"')
  write_file(inp, opts.stdin)
  return launch(line, { inp }, rex.exec.start, { detach = opts.detach })
end

-- cmd's mkdir makes the parents too, and fails harmlessly when dir exists.
-- It reads a forward slash as a switch. Once per folder: each run is a
-- process, and every save asks.
local made = {}
function WIN.make_dir(dir)
  if made[dir] then return end
  WIN.exec({ "mkdir", (dir:gsub("/", "\\")) })
  made[dir] = true
end

-- PowerShell's pipes default to the OEM code page; set both ends to UTF-8.
local PS_UTF8 = "$u = New-Object System.Text.UTF8Encoding $false; "
  .. "[Console]::InputEncoding = $u; [Console]::OutputEncoding = $u; "
WIN.readers = { { "powershell", "-NoProfile", "-Command", PS_UTF8 .. "[Console]::Out.Write((Get-Clipboard -Raw))" } }
WIN.writers = { { "powershell", "-NoProfile", "-Command", PS_UTF8 .. "Set-Clipboard -Value ([Console]::In.ReadToEnd())" } }
-- A key forwarded to another host sends no clipboard: reading it here
-- costs over a second (wscript, then PowerShell), and from Rex it failed
-- when tried. The host falls back on its own, as when the read fails.
WIN.send_clipboard = false

-- No mktemp: a fresh name beside path, so the watcher and an action never
-- share one. The state folder, under the user's profile, is already the
-- user's alone.
function WIN.temp_file(path)
  local tmp = path .. "." .. token() .. ".tmp"
  local f = io.open(tmp, "wb")
  if not f then return nil end
  f:close()
  return tmp
end

-- rex on PATH, then the Windows app's copy, then the server package's.
-- The app's rex.exe is the app itself; rex.com beside it is the command.
function WIN.rex_candidates(getenv, override)
  local out = { override or "rex" }
  if getenv("LOCALAPPDATA") then out[#out + 1] = getenv("LOCALAPPDATA") .. "\\Superlogical\\Rex\\rex.com" end
  if getenv("ProgramFiles") then out[#out + 1] = getenv("ProgramFiles") .. "\\Rex Server\\rex.exe" end
  return out
end

-- Where bin is, found without running anything: a path that opens, or a
-- bare name looked up on PATH with PATHEXT's extensions, as cmd does.
function WIN.which(bin)
  local function opens(path)
    local f = io.open(path, "rb")
    if f then f:close() end
    return f ~= nil
  end
  if bin:find("[/\\]") then return opens(bin) and bin or nil end
  local exts = {}
  if bin:find(".", 1, true) then exts[1] = "" end
  for ext in (os.getenv("PATHEXT") or ".COM;.EXE;.BAT;.CMD"):gmatch("[^;]+") do exts[#exts + 1] = ext:lower() end
  for dir in (os.getenv("PATH") or ""):gmatch("[^;]+") do
    dir = dir:gsub('"', "")
    local sep = dir:find("[/\\]$") and "" or "\\"
    for _, ext in ipairs(exts) do
      if opens(dir .. sep .. bin .. ext) then return dir .. sep .. bin .. ext end
    end
  end
end

-- Running `rex version` to check would cost a process per key press.
function WIN.find_rex(bin) return WIN.which(bin) end

M.platforms = { unix = P, windows = WIN }
M.windows = os.getenv("OS") == "Windows_NT"
if M.windows then P = WIN end
M.platform = P
M.defaults.keys = P.keys

-- ponytail: a JSON file, not Lua state, so notes survive `rex config reload`.
local DIR = P.state_dir(os.getenv)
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
  P.make_dir(DIR)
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

-- The first command that succeeds, else nil and the last one's complaint.
local function first_ok(cmds, opts)
  local why
  for _, argv in ipairs(cmds) do
    local r, err = P.exec(argv, opts)
    if r and r.ok then return r end
    why = r and (r.stderr:match("[^\r\n]*%S[^\r\n]*") or ("exit " .. tostring(r.code))) or err
  end
  return nil, why
end

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

-- Writes text to path through a private temp file, then puts it in place,
-- so a reader never sees half a file and only the owner can read it.
local function write_private(path, text)
  P.make_dir(DIR)
  local tmp = assert(P.temp_file(path), "annotate: can't make a temp file in " .. DIR)
  local f = assert(io.open(tmp, "wb"))
  f:write(text)
  f:close()
  assert(P.replace(tmp, path))
end

-- The last selection of each pane: { [block_id] = { text, session_id, at } },
-- at in seconds since the epoch. Its own file, so the watcher's frequent
-- writes never race the notes file, and the Claude Code mod can stat it.
-- Selected text can be anything, a secret too: the file is 0600 and a
-- record is kept 10 minutes at most.
local LAST = DIR .. "/rex-annotate-last.json"
M.RECORD_TTL = 600

-- The live records; a missing or unreadable file means none.
function M.records(now)
  now = now or os.time()
  local f = io.open(LAST)
  if not f then return {} end
  local t = rex.json.decode(f:read("*a")) -- nil when it isn't JSON
  f:close()
  local out = {}
  if type(t) ~= "table" then return out end
  for id, r in pairs(t) do
    if type(r) == "table" and type(r.text) == "string" and type(r.at) == "number"
      and now - r.at <= M.RECORD_TTL then
      out[id] = r
    end
  end
  return out
end

local function save_records(t)
  write_private(LAST, next(t) == nil and "{}" or rex.json.encode(t))
end

-- Keeps text as the pane's latest selection. Expired records go too.
function M.record(block_id, session_id, text, now)
  if not block_id then return end
  now = now or os.time()
  local t = M.records(now)
  -- a Windows program's copy can end its lines with \r\n
  t[block_id] = { text = (text:gsub("\r\n", "\n")), session_id = session_id, at = now }
  save_records(t)
end

-- Ends the pane's record; with text, only when the record holds that text
-- (trimmed). Returns whether one went.
function M.unrecord(block_id, text)
  local t = M.records()
  local r = block_id and t[block_id]
  if not r or (text and trim(r.text) ~= text) then return false end
  t[block_id] = nil
  save_records(t)
  return true
end

-- The record the add key annotates: the focused pane's, else the newest of
-- any pane. Returns the record and its block id.
function M.last_selection(block_id, now)
  local t = M.records(now)
  if block_id and t[block_id] then return t[block_id], block_id end
  local best, best_id
  for id, r in pairs(t) do
    if not best or r.at > best.at then best, best_id = r, id end
  end
  return best, best_id
end

-- The selection watcher: config actions can't hear events, so a `rex do`
-- script runs on this machine (where the actions and the list live),
-- records every selection. There is no pane: the owner file is the only
-- trace. Each one is started with its own token and writes it there; one
-- that finds the file gone, or holding another token, stops. So removing
-- the file stops it, a new one replaces it, and two that started at once
-- settle on the last one to write it. The file keeps its old name, so a
-- watcher from before tokens (it wrote its pid) also sees itself replaced.
local PIDFILE = DIR .. "/rex-annotate-watch.pid"
-- this file, for the watcher to load M.forget and M.record from
local MODULE = (debug.getinfo(1, "S").source or ""):gsub("^@", "")
local WATCHER = [==[
local PIDFILE, MODULE, DEBOUNCE, me = %q, %q, %s, %q -- rex-annotate watcher
local T = "com.superlogical.terminal"
local A = dofile(MODULE)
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
-- Only a selection that stays the latest for DEBOUNCE seconds counts: a
-- triple click copies the word, then the line, and only the line should.
-- It is recorded as its pane's last selection, for the add key and the
-- Claude Code mod's hint. Nothing opens: the add key asks about it.
local prev, prev_at, pending = nil, 0, nil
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
      if owner() ~= me then return end
      local ok, err = pcall(A.record, block_id, session_id, text)
      if not ok then rex.log("warn", "annotate: selection not recorded: " .. tostring(err)) end
    end)
  end
end
-- Rex's own selection counts in every pane, shells too. A program's copy
-- counts only from Claude Code: a vim yank or a TUI's copy button is not a
-- note, and isn't kept in the record file either.
rex.on("terminal.selection_copied", on_copy("blob_read"))
rex.on("terminal.clipboard_written", on_copy("clipboard_read", A.claude_pane))
-- A closed pane's notes and record go at once. One close can be reported twice, and a
-- closed window, floating layer or session reports each of its panes.
rex.on("block_closed", function(_, ev)
  if owner() ~= me or not ev.block_id then return end
  A.forget(ev.block_id)
  A.unrecord(ev.block_id)
end)
]==]

-- The first rex binary that runs.
function M.rex_bin(override)
  for _, bin in ipairs(P.rex_candidates(os.getenv, override)) do
    local found = P.find_rex(bin)
    if found then return found end
  end
  error("annotate: can't find the rex binary, set setup{ rex = \"/path/to/rex\" }")
end
local rex_bin = M.rex_bin

-- Keys pressed in the Rex app on another machine run that machine's copy
-- of this plugin, with ctx.server naming the server the session lives on.
-- The notes, the selection records and the watcher are files and a process
-- on that host, so every action goes there. It goes through Rex's own
-- connection, rex.server(ctx.server), to the host's RUN action, which
-- starts the `rex do` there and returns at once. The key starts no
-- process on the machine it was pressed on.
local RUN = "annotate_run"

-- The `rex do` that runs action `name` here, for ctx's pane, with args,
-- and the stdin to start it with: args go as JSON on stdin, not in argv,
-- since they can hold selected or copied text and ps shows argv.
function M.forward_argv(bin, name, ctx, args)
  local argv = { bin, "do", name }
  if ctx.session_id then argv[#argv + 1] = "-s"; argv[#argv + 1] = ctx.session_id end
  if ctx.block_id then argv[#argv + 1] = "-b"; argv[#argv + 1] = ctx.block_id end
  if not (args and next(args)) then return argv end
  argv[#argv + 1] = "--args"; argv[#argv + 1] = "-"
  return argv, rex.json.encode(args)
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

-- What the pane's foreground program is: "claude" when its argv0 or the
-- path it was started by is `claude`, or a root Program Status record says
-- `claude-code` and was reported by that same process (a record left by a
-- Claude that has exited doesn't count); "other" when Rex says it runs
-- something else; nil when Rex can't say. call: rex.block.call.
function M.pane_kind(call, session_id, block_id)
  local p = { session_id = session_id, block_id = block_id }
  local ok, r = pcall(call, TERMINAL, "process", p)
  local fg = ok and type(r) == "table" and r.foreground
  if type(fg) ~= "table" then return nil end
  -- C:\...\claude.exe on Windows, where case doesn't count
  local function base(s)
    local b = type(s) == "string" and s:match("([^/\\]+)$")
    return b and (b:lower():gsub("%.exe$", "")) or nil
  end
  if base(fg.argv0) == "claude" or base(fg.invoked_path) == "claude" then return "claude" end
  local ok2, st = pcall(call, TERMINAL, "program_status", p)
  if not (ok2 and type(st) == "table" and type(st.records) == "table") then return nil end
  for _, rec in ipairs(st.records) do
    local o = rec.owner
    if rec.id == nil and rec.effective_app == "claude-code" and type(o) == "table" and o.pid == fg.pid
      and (o.name == nil or fg.name == nil or o.name == fg.name) then
      return "claude"
    end
  end
  return "other"
end

-- The copy filter: whether a program's copy in this pane counts. When Rex
-- can't say what the pane runs, it counts as Claude: a stray prompt costs an
-- Escape, a missed one loses a selection.
function M.claude_pane(call, session_id, block_id)
  return M.pane_kind(call, session_id, block_id) ~= "other"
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
  local watch = opts.watch
  if watch == nil then watch = M.defaults.watch end
  -- the strings from when there were two modes: "record" is true; "ask"
  -- is gone, so it records too, and says so in the server log
  if watch == "record" then watch = true end
  if watch == "ask" then
    rex.log("warn", 'annotate: watch = "ask" is gone; selections are recorded for the add key (watch = true)')
    watch = true
  end
  if type(watch) ~= "boolean" then
    error("annotate: watch must be true or false", 2)
  end
  local debounce = opts.debounce
  if debounce == nil then debounce = M.defaults.debounce end
  if type(debounce) ~= "number" or not (debounce >= 0 and debounce < math.huge) then
    error("annotate: debounce must be a number of seconds, 0 or more", 2)
  end
  local SKIP, EDIT, PASTE, REVIEW, TAKE_BACK = "skip", "edit", "paste", "review", "take_back"
  local by_id = {}
  for _, r in ipairs(rows) do by_id[r.id] = r end

  -- The rex binary, looked for once per config load: on macOS each look
  -- runs `sh` and `rex version`.
  local bin
  local function rex_once()
    bin = bin or rex_bin(opts.rex)
    return bin
  end

  -- Registers an action that runs on the host of the session it was run
  -- for, through that host's RUN action (see RUN). A ctx.server that
  -- rex.servers() doesn't list runs here, logged, so a name this was never
  -- seen with can't break local keys. def.forward(args), when set, returns
  -- the args to send, adding what only this machine has.
  local forwardable = {}
  local function action(def)
    -- forward is ours: Rex warns about a def field it doesn't know
    local run, forward = def.run, def.forward
    def.forward = nil
    forwardable[def.name] = true
    def.run = function(ctx, args)
      if ctx.server ~= nil then
        -- looked up, not pcall'd: rex.server raises for a name it doesn't
        -- know, and a caught error in Rex's Lua detaches open upvalues
        local known = false
        for _, name in ipairs(rex.servers() or {}) do known = known or name == ctx.server end
        if known then
          local host = rex.server(ctx.server)
          if forward then args = forward(args or {}) end
          local sent = { action = def.name, session_id = ctx.session_id, block_id = ctx.block_id }
          if args and next(args) then sent.args = args end
          local r, err = host.call("client.action", { action = RUN, args = sent })
          if not r then
            error("annotate: " .. def.name .. " didn't start on " .. ctx.server .. " (is annotate there up to date?): "
              .. tostring(err), 0)
          end
          return { forwarded = ctx.server }
        end
        rex.log("warn", "annotate: rex.servers() doesn't list ctx.server "
          .. string.format("%q", tostring(ctx.server)) .. ", so " .. def.name .. " runs here")
      end
      return run(ctx, args)
    end
    rex.action(def)
  end

  -- The host's end of a forward: starts the action in a detached `rex do`
  -- here and returns, so the caller's wait (10 s at most) is one round
  -- trip. A `rex do` has no time limit, and it waits for any prompt the
  -- action opens; Rex kills a handler's undetached child when it returns.
  -- Only the actions above, so a caller can't name any other.
  rex.action{
    name = RUN,
    title = "Annotate: Run for Another Machine",
    description = "Used by annotate on another machine: starts one annotate action here, for a key pressed there.",
    category = "Annotate",
    args = { action = "string", session_id = "string?", block_id = "string?", args = "object?" },
    run = function(_, a)
      if not forwardable[a.action] then error("annotate: " .. tostring(a.action) .. " isn't an annotate action", 0) end
      local argv, stdin = M.forward_argv(rex_once(), a.action, a, a.args)
      assert(P.start(argv, { detach = true, stdin = stdin }))
      return { started = a.action }
    end,
  }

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
    local ok, why = first_ok(P.writers, { stdin = M.format(mine) })
    if not ok then
      error("annotate: couldn't write the clipboard" .. (why and (": " .. why) or ""), 0)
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

  -- A one-row prompt that tells the person why a key did nothing, closed by
  -- Enter or Escape. A key that ran on another Mac has no other way to say.
  local function notice(title, subtitle)
    rex.ui.pick{ title = title, items = { { id = "ok", title = title, subtitle = subtitle } } }
  end

  -- One pane's notes (and notes with no pane), as a single-choice list. A
  -- header row first, which closes review: the palette highlights the first
  -- row, so a stray Enter lands there and pastes nothing. Then paste, copy,
  -- restore and clear, then one row per note. Every row but paste and copy
  -- opens the list again. Returns "done" after a paste or a copy, "empty"
  -- when there was nothing to show, nil when closed (header, Escape).
  -- target: the pane, { session_id, block_id }.
  local function review(ctx, target)
    local deleted = {} -- this visit's deletes: one restorable batch
    local first = true
    while true do
      local s = sweep(ctx)
      local mine, rest = of_pane(s.notes, target.block_id, true)
      if #mine == 0 and #s.last == 0 then return first and "empty" or nil end
      first = false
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
  -- typed. origin: words before the quote row's subtitle, naming where the
  -- quote came from. Returns the quote (maybe edited) and the note; nil when
  -- skipped.
  local function ask(quote, src, origin)
    while true do
      local n = #of_pane(load().notes, src.block_id)
      local flagged = M.garbled(quote)
      local items = { { id = SKIP, title = (flagged and "⚠ " or "") .. "“" .. clip(quote, 40) .. "”",
        subtitle = (origin or "") .. "skip: save nothing" } }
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

  -- How long ago a record was made, in words: "40 s", "3 min".
  local function age(at)
    local d = math.max(0, os.time() - at)
    return d < 60 and (d .. " s") or (math.floor(d / 60) .. " min")
  end

  -- What the add key annotates, with no quote given: the focused pane's
  -- last selection, else the newest of any pane (origin names it), else the
  -- clipboard: clip when given (read on the Mac the key was pressed on),
  -- else this machine's. Returns the quote, its source pane and the origin
  -- words.
  local function last_selection(ctx, focus, clip)
    local r, id = M.last_selection(focus.block_id)
    if r and trim(r.text) ~= "" then
      local src = { session_id = r.session_id, block_id = id }
      local origin
      if id ~= focus.block_id then
        local name = pane_name(ctx, src)
        origin = "from " .. (name and ("“" .. name .. "”") or "another pane") .. " · " .. age(r.at) .. " ago · "
      end
      return r.text, src, origin
    end
    if clip then return clip, focus end
    local c = first_ok(P.readers)
    return c and c.stdout or "", focus
  end

  action{
    name = "annotate_add",
    title = "Annotate: Add Note to Last Selection",
    description = "The focused pane's last selection, else the newest from any pane, else the clipboard.",
    category = "Annotate",
    args = { quote = "string?", note = "string?", session_id = "string?", block_id = "string?",
      clipboard = "string?" },
    -- pressed on another machine: the clipboard to fall back on is that
    -- one's, where the platform can read it without a slow process
    forward = function(args)
      if args.quote or not P.send_clipboard then return args end
      local out = {}
      for k, v in pairs(args) do out[k] = v end
      local c = first_ok(P.readers)
      out.clipboard = c and c.stdout or nil
      return out
    end,
    run = function(ctx, args)
      -- a given quote (a script) names its own pane; otherwise
      -- the last selection does, or the focused pane for clipboard text
      local quote, src, origin = args.quote, { session_id = args.session_id, block_id = args.block_id }, nil
      if not quote then
        quote, src, origin = last_selection(ctx,
          { session_id = args.session_id or ctx.session_id, block_id = args.block_id or ctx.block_id },
          args.clipboard)
      end
      quote = trim(quote)
      if quote == "" then
        notice("annotate: nothing to annotate", "select text in a pane first, then press the add key")
        return
      end
      src = { session_id = nonempty(src.session_id), block_id = nonempty(src.block_id) }

      if args.note then
        local _, old, count = add(quote, args.note, src)
        return { count = count, replaced = old ~= nil }
      end
      sweep(ctx)
      while true do
        local q, note = ask(quote, src, origin)
        if note == nil then return end
        quote = q
        local it, old, count = add(quote, note, src)
        -- the selection is annotated: the hint and the add key move on
        pcall(M.unrecord, src.block_id, quote)
        if hub(ctx, it, old, src) ~= "again" then return { count = count, replaced = old ~= nil } end
      end
    end,
  }

  action{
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

  action{
    name = "annotate_copy",
    title = "Annotate: Copy Notes",
    description = "Copies the notes taken from this pane to the clipboard.",
    category = "Annotate",
    run = function(ctx)
      local n = copy_notes(ctx, ctx.block_id)
      if n > 0 then return { count = n } end
    end,
  }

  action{
    name = "annotate_review",
    title = "Annotate: Review Notes",
    description = "This pane's notes: paste, copy, restore, clear, or pick one to edit, retype or delete.",
    category = "Annotate",
    run = function(ctx)
      if review(ctx, { session_id = ctx.session_id, block_id = ctx.block_id }) == "empty" then
        notice("annotate: no notes in this pane", "select text, then press the add key to note it")
      end
    end,
  }

  -- The id stays annotate_undo, so existing key bindings keep working.
  action{
    name = "annotate_undo",
    title = "Annotate: Restore Notes",
    description = "Brings back the notes the last paste, copy, clear or deletes in review took. Pasted text stays where it was pasted.",
    category = "Annotate",
    run = function(ctx)
      local count, restored = restore(ctx)
      if count then return { count = count, restored = restored } end
    end,
  }

  local function start_watcher()
    local argv = { rex_once(), "do", "--all", "-e", WATCHER:format(PIDFILE, MODULE, tostring(debounce), token()) }
    P.make_dir(DIR)
    assert(P.start(argv, { detach = true }))
  end

  -- Every config load starts one, which replaces the one running (it sees
  -- the new token and stops within a couple of seconds, recording nothing
  -- meanwhile), so a reload runs a changed WATCHER or debounce. watch false
  -- removes the owner file, which stops the one running.
  if watch then
    local ok, err = pcall(start_watcher)
    if not ok then rex.log("warn", "annotate: selection watcher not started: " .. tostring(err)) end
  else
    os.remove(PIDFILE)
  end

  for name, key in pairs(keys) do
    if key then rex.bind(key, "annotate_" .. name) end
  end
end

return M
