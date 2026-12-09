-- Stubbed tests: no prompt reaches a Rex app and nothing touches the
-- clipboard. Run from the repo root, with a scratch state folder:
--   XDG_STATE_HOME=$(mktemp -d) rex do test/annotate_test.lua
local STATE = assert(os.getenv("XDG_STATE_HOME"), "set XDG_STATE_HOME to a scratch folder")
assert(not STATE:find("/.local/state", 1, true), "use a scratch XDG_STATE_HOME, not the real one")

local out = {}
local function eq(name, got, want)
  if got == want then return end
  out[#out + 1] = ("FAIL %s\n  got:  %s\n  want: %s"):format(name, tostring(got), tostring(want))
end

-- prompts answer from a queue; pastes, copies and binds are recorded
local answers, asked, pasted, copied = {}, {}, {}, {}
local NIL = {}
local function answer()
  local a = table.remove(answers, 1)
  if a == NIL then return nil end
  if type(a) == "function" then return a() end -- e.g. another writer acts meanwhile
  return a
end
rex.ui.pick = function(t) asked[#asked + 1] = t; return answer() end
rex.ui.input = function(t) asked[#asked + 1] = t; return answer() end
local binds = {}
rex.bind = function(key, action) binds[key] = action end
-- The server, stubbed. live: each session's blocks (a session missing here
-- isn't found). plain: blocks whose program has bracketed paste off.
local live, plain, attached = {}, {}, {}
rex.call = function(method, p)
  if method == "session.attach" then
    if not live[p.session_id] then return nil, "session not found" end
    attached[#attached + 1] = p.session_id
    return {}
  elseif method == "session.detach" then
    return {}
  end
  pasted[#pasted + 1] = { method = method, p = p }
  return {}
end
rex.session.list_blocks = function(p)
  local ids = live[p.session_id]
  if not ids then return nil, "session not found" end
  local blocks = {}
  for _, id in ipairs(ids) do blocks[#blocks + 1] = { block_id = id } end
  return { blocks = blocks }
end
-- pane titles: b1 has one, others are untitled
local titles = { b1 = "agent pane" }
rex.block.call = function(_, method, p)
  if method == "title" then return { title = titles[p.block_id] or "" } end
  if method == "modes" then
    return { modes = { { name = "insert", number = 4, ansi = true, set = false },
      { name = "bracketed_paste", number = 2004, set = not plain[p.block_id] } } }
  end
end
local real_exec = rex.exec
-- the clipboard: board.text is what pbpaste returns; board.reads counts reads
local board = { text = "", reads = 0 }
-- callable, keeping rex.exec.start
rex.exec = setmetatable({ start = real_exec.start }, { __call = function(_, argv, o)
  if argv[1] == "pbcopy" then copied[#copied + 1] = o.stdin; return { ok = true } end
  if argv[1] == "pbpaste" then board.reads = board.reads + 1; return { ok = true, stdout = board.text } end
  return real_exec(argv, o)
end })
-- mutate in place: the stubs above hold these tables
local function set(t, v)
  for k in pairs(t) do t[k] = nil end
  for k, x in pairs(v) do t[k] = x end
end
local function live_all() set(live, { s1 = { "b1", "b2", "b9" } }) end
live_all()

-- actions are recorded and run directly, with the ctx a pane would give
local actions = {}
rex.action = function(def) actions[def.name] = def end
local function invoke(name, args, ctx) return actions[name].run(ctx or {}, args or {}) end

local M = dofile("annotate.lua")
local src = io.open("annotate.lua"):read("*a")
M.setup{ watch = false }

local function state()
  local f = io.open(STATE .. "/rex-annotate.json")
  if not f then return { notes = {}, last = {} } end
  local s = rex.json.decode(f:read("*a")); f:close()
  return s
end
local function reset() os.remove(STATE .. "/rex-annotate.json"); live_all(); set(plain, {}) end
local function add(quote, block, ...)
  answers, asked = { ... }, {}
  return invoke("annotate_add", { quote = quote, session_id = "s1", block_id = block })
end
local function note(quote, block, text, session)
  return invoke("annotate_add", { quote = quote, note = text or "yes", session_id = session or "s1", block_id = block })
end
-- an action run from a pane
local function from(block, name, args, session)
  return invoke(name, args, { session_id = session or "s1", block_id = block })
end
local function last_note() local n = state().notes; return n[#n] end
-- a prompt's row ids, and its note rows (ids n1, n2, …)
local function ids(p)
  local t = {}
  for i, it in ipairs(p.items) do t[i] = it.id end
  return table.concat(t, "|")
end
local function note_rows(p)
  local c = 0
  for _, it in ipairs(p.items) do if it.id:match("^n%d+$") then c = c + 1 end end
  return c
end
local function quotes(list)
  local q = {}
  for i, it in ipairs(list) do q[i] = it.quote end
  return table.concat(q, ",")
end

-- pure helpers
eq("garbled gutter", M.garbled("⎿  foo"), true)
eq("garbled border", M.garbled("a │ b"), true)
eq("table ok", M.garbled("│ a │\n├──┤"), false)
eq("join dash", M.join("no", " revert that "), "no — revert that")
eq("join colon", M.join("change this:", "drop it"), "change this: drop it")
eq("join empty", M.join("yes", ""), "yes")

-- split: join's inverse, longest verdict first
local V = M.defaults.verdicts
local function split(note, verdicts)
  local v, text = M.split(note, verdicts or V)
  return (v and (type(v) == "string" and v or v.note) or "-") .. "|" .. text
end
eq("split yes", split("yes"), "yes|")
eq("split no — text", split("no — revert that"), "no|revert that")
eq("split colon", split("change this: drop x"), "change this:|drop x")
eq("split colon alone", split("context:"), "context:|")
eq("split free note", split("looks wrong to me"), "-|looks wrong to me")
eq("split no separator is free", split("nope"), "-|nope")
eq("split longest wins", split("fix — now — it", { "fix", "fix — now" }), "fix — now|it")
eq("split longest wins, colon", split("change: later: x", { "change: later:", "change:" }), "change: later:|x")

-- claude_pane: the source pane's foreground program is Claude Code
local function pane(process, status)
  return function(_, method)
    if method == "process" then
      if process == "error" then return nil, "no such block" end
      if process == "raise" then error("no such block") end
      return process
    end
    if method == "program_status" then
      if status == "error" then return nil, "failed" end
      return status or { records = {} }
    end
  end
end
local function fg(argv0, path, pid) return { foreground = { argv0 = argv0, invoked_path = path, pid = pid or 10, name = "x" } } end
local cc = function(pid, extra)
  local r = { effective_app = "claude-code", owner = { pid = pid, name = "x" } }
  for k, v in pairs(extra or {}) do r[k] = v end
  return { records = { r } }
end
eq("claude: argv0", M.claude_pane(pane(fg("claude", "/bin/sh")), "S", "B"), true)
eq("claude: invoked_path", M.claude_pane(pane(fg("node", "/x/claude")), "S", "B"), true)
eq("claude: status owned by the foreground", M.claude_pane(pane(fg("node", "/usr/bin/node", 10), cc(10))), true)
eq("claude: status left by another pid", M.claude_pane(pane(fg("zsh", "/bin/zsh", 11), cc(10))), false)
eq("claude: a child record doesn't count", M.claude_pane(pane(fg("node", "/usr/bin/node", 10), cc(10, { id = "task" }))), false)
eq("claude: vim", M.claude_pane(pane(fg("vim", "/usr/bin/vim"))), false)
eq("claude: process fails", M.claude_pane(pane("error")), true)
eq("claude: no foreground", M.claude_pane(pane({})), true)
eq("claude: status unknown", M.claude_pane(pane(fg("vim", "/usr/bin/vim"), "error")), true)
-- pane_kind: the same check, with unknown kept apart
eq("kind: claude", M.pane_kind(pane(fg("claude", "/bin/sh"))), "claude")
eq("kind: claude.exe on Windows", M.pane_kind(pane(fg("C:\\Users\\u\\.local\\bin\\claude.exe", "C:\\Users\\u\\.local\\bin\\claude.exe"))), "claude")
eq("kind: CLAUDE.EXE", M.pane_kind(pane(fg("CLAUDE.EXE", nil))), "claude")
eq("kind: vim", M.pane_kind(pane(fg("vim", "/usr/bin/vim"))), "other")
eq("kind: process fails", M.pane_kind(pane("error")), nil)
eq("kind: status unknown", M.pane_kind(pane(fg("vim", "/usr/bin/vim"), "error")), nil)

-- the last-selection file
local LASTF = STATE .. "/rex-annotate-last.json"
local function last_file()
  local f = io.open(LASTF)
  if not f then return nil end
  local t = rex.json.decode(f:read("*a")); f:close()
  return t
end
local function put_last(t) local f = io.open(LASTF, "w"); f:write(rex.json.encode(t)); f:close() end
os.remove(LASTF)
eq("records: none without a file", next(M.records()), nil)
M.record("b1", "s1", "first", 1000)
eq("records: written", last_file().b1.text, "first")
eq("records: session and time", last_file().b1.session_id .. "|" .. last_file().b1.at, "s1|1000")
local mode = real_exec({ "stat", "-f", "%Lp", LASTF }).stdout:gsub("%s", "")
eq("records: file mode 0600", mode, "600")
M.record("b1", "s1", "line one\r\nline two", 1001)
eq("records: CRLF kept as LF", last_file().b1.text, "line one\nline two")
M.record("b1", "s1", "second", 1001)
eq("records: one per pane, replaced", last_file().b1.text, "second")
M.record("b2", "s1", "other", 1002)
eq("records: two panes", (last_file().b1 and last_file().b2) and "both", "both")
eq("records: within ten minutes", M.records(1001 + 600).b1 ~= nil, true)
eq("records: expired after ten minutes", M.records(1001 + 601).b1, nil)
M.record("b3", "s1", "later", 1001 + 601)
eq("records: a write drops expired ones", last_file().b1, nil)
local f = io.open(LASTF, "w"); f:write("{bad"); f:close()
eq("records: bad JSON is none", next(M.records()), nil)
M.record("b1", "s1", "after bad")
eq("records: a write replaces bad JSON", last_file().b1.text, "after bad")
eq("unrecord: other text stays", M.unrecord("b1", "something else"), false)
eq("unrecord: matching text goes", M.unrecord("b1", "after bad"), true)
eq("unrecord: gone", last_file().b1, nil)
local notes_before = io.open(STATE .. "/rex-annotate.json") and io.open(STATE .. "/rex-annotate.json"):read("*a")
M.record("b2", "s1", "x", 2000)
eq("records: the notes file is untouched", io.open(STATE .. "/rex-annotate.json") and io.open(STATE .. "/rex-annotate.json"):read("*a"), notes_before)

-- the add key: the focused pane's record, else the newest, else the clipboard
local now = os.time()
local function press(block, ...)
  answers, asked = { ... }, {}
  return invoke("annotate_add", {}, { session_id = "s1", block_id = block })
end
reset(); put_last({ b1 = { text = "mine", session_id = "s1", at = now - 5 },
  b2 = { text = "theirs", session_id = "s1", at = now - 1 } })
board.text, board.reads = "a url", 0
press("b1", "v1", "")
eq("add key: the focused pane's record", last_note().quote, "mine")
eq("add key: the note names its pane", last_note().block_id, "b1")
eq("add key: own record keeps the plain subtitle", asked[1].items[1].subtitle, "skip: save nothing")
eq("add key: no clipboard read with a record", board.reads, 0)
eq("save ends the record", last_file().b1, nil)
eq("save leaves other panes' records", last_file().b2.text, "theirs")
put_last({ b1 = { text = "titled", session_id = "s1", at = now - 180 } })
press("b9", "v1", "")
eq("add key: another pane's record", last_note().quote, "titled")
eq("add key: attributed to the record's pane", last_note().block_id .. "|" .. last_note().session_id, "b1|s1")
eq("add key: subtitle names the pane and age", asked[1].items[1].subtitle, "from “agent pane” · 3 min ago · skip: save nothing")
put_last({ b2 = { text = "untitled", session_id = "s1", at = now - 20 } })
press("b9", NIL)
eq("add key: untitled pane, seconds", asked[1].items[1].subtitle:match("^from another pane · %d+ s ago · skip: save nothing$") ~= nil, true)
eq("escape keeps the record", last_file().b2.text, "untitled")
put_last({ b1 = { text = "old", session_id = "s1", at = now - 700 } })
board.text, board.reads = "clip text", 0
reset(); press("b2", "v1", "")
eq("add key: expired record, clipboard instead", last_note().quote, "clip text")
eq("add key: clipboard attributed to the focused pane", last_note().block_id, "b2")
eq("add key: clipboard read once", board.reads, 1)
-- forwarded from another Mac: its clipboard, never this one's, and only
-- when there is no record
board.text, board.reads = "host clip", 0
reset(); answers, asked = { "v1", "" }, {}
invoke("annotate_add", { clipboard = "their clip" }, { session_id = "s1", block_id = "b2" })
eq("add key: the keypress Mac's clipboard", last_note().quote, "their clip")
eq("add key: this machine's clipboard not read", board.reads, 0)
put_last({ b2 = { text = "recorded here", session_id = "s1", at = now } })
answers, asked = { "v1", "" }, {}
invoke("annotate_add", { clipboard = "their clip" }, { session_id = "s1", block_id = "b2" })
eq("add key: a record beats the sent clipboard", last_note().quote, "recorded here")
os.remove(LASTF)
os.remove(LASTF); board.text = ""
local n_before = #state().notes
press("b2", NIL)
-- the key may have run on another Mac: say so rather than do nothing
eq("add key: nothing at all says so", #asked == 1 and asked[1].title, "annotate: nothing to annotate")
eq("add key: the notice is one row", #asked[1].items, 1)
eq("add key: nothing at all saves nothing", #state().notes, n_before)
put_last({ b1 = { text = "recorded", session_id = "s1", at = now } })
add("scripted", "b2", "v1", "")
eq("scripted quote reads no record", last_note().quote, "scripted")
eq("scripted quote leaves records", last_file().b1.text, "recorded")
os.remove(LASTF)

-- keys: add on cmd+shift+a, paste on alt+shift+cmd+a, cmd+shift+enter left to Rex
for k in pairs(binds) do binds[k] = nil end
M.setup{ watch = false }
eq("key: cmd+shift+a", binds["cmd+shift+a"], "annotate_add")
-- Rex warns at config load about a def field it doesn't know
for name, def in pairs(actions) do eq(name .. ": no forward field reaches Rex", def.forward, nil) end
eq("key: alt+shift+cmd+a pastes", binds["alt+shift+cmd+a"], "annotate_paste")
eq("key: cmd+shift+enter left to Rex", binds["cmd+shift+enter"], nil)
local n_binds = 0
for _ in pairs(binds) do n_binds = n_binds + 1 end
eq("key: one key per bound action", n_binds, 3)
for k in pairs(binds) do binds[k] = nil end
M.setup{ watch = false, keys = { add = false } }
eq("key: add unbound", binds["cmd+shift+a"], nil)
eq("key: paste stays", binds["alt+shift+cmd+a"], "annotate_paste")
M.setup{ watch = false }

-- no mode: no annotate_mode action, no mode key, no mode file
eq("no annotate_mode action", actions.annotate_mode, nil)
eq("no shift+cmd+m binding", binds["cmd+shift+m"], nil)
eq("no mode file", src:find("rex-annotate-mode", 1, true), nil)

-- config load: watch true (the default) starts the watcher, false doesn't,
-- and each load starts a new one, with its own token, to replace the old
do
  local PIDF = STATE .. "/rex-annotate-watch.pid"
  local starts = {}
  local saved_exec, saved_log = rex.exec, rex.log
  local logs = {}
  rex.log = function(level, msg) logs[#logs + 1] = level .. " " .. msg end
  rex.exec = setmetatable({ start = function(argv, o) starts[#starts + 1] = { argv = argv, opts = o }; return {} end },
    { __call = function(_, argv, o)
      if argv[1] == "ps" or argv[1] == "kill" then error("annotate ran " .. argv[1]) end
      if argv[2] == "version" then return { ok = true } end
      return saved_exec(argv, o)
    end })
  local function load_with(watch)
    local n = #starts
    M.setup{ watch = watch }
    return #starts > n and "started" or "none"
  end
  local function script(i) return starts[i].argv[#starts[i].argv] end
  eq("watch default starts the watcher", load_with(nil), "started")
  eq("watcher started detached", starts[#starts].opts.detach, true)
  eq("watcher script has no mode", script(#starts):find("MODE", 1, true), nil)
  eq("watcher script starts with a local, not a hyphen", script(#starts):match("^local "), "local ")
  eq("watcher script runs no shell", script(#starts):find('"sh"', 1, true), nil)
  eq("watch true starts the watcher", load_with(true), "started")
  eq("watch false starts none", load_with(false), "none")
  local f0 = io.open(PIDF, "w"); f0:write("T0\n"); f0:close()
  M.setup{ watch = false }
  eq("watch false stops the running one", io.open(PIDF), nil)
  local f = io.open(PIDF, "w"); f:write("4242\n"); f:close()
  eq("reload replaces a running watcher", load_with(true), "started")
  local tok = function(i) return script(i):match('^local [^\n]-, "([^"]+)" %-%- rex%-annotate watcher') end
  eq("watcher gets a token", tok(#starts) ~= nil, true)
  eq("each watcher gets its own token", tok(#starts) ~= tok(#starts - 1), true)
  eq("old string record still records", load_with("record"), "started")
  local nlogs = #logs
  eq("old string ask records", load_with("ask"), "started")
  eq("old string ask warns", #logs == nlogs + 1 and logs[#logs]:find('"ask" is gone', 1, true) ~= nil, true)
  M.setup{ watch = false }
  rex.exec, rex.log = saved_exec, saved_log
  os.remove(PIDF)
end

-- remote keys: a key pressed in another machine's app runs that machine's
-- plugin with ctx.server set; the action goes to the session's host,
-- through rex.server, to the host's annotate_run, which starts `rex do`
do
  local ctx = { server = "mini", session_id = "s1", block_id = "b1" }
  eq("forward_argv: no args", table.concat(M.forward_argv("rex", "annotate_review", ctx, {}), " "),
    "rex do annotate_review -s s1 -b b1")
  eq("forward_argv: no args, no stdin", select(2, M.forward_argv("rex", "annotate_review", ctx, {})), nil)
  local argv, stdin = M.forward_argv("rex", "annotate_add", ctx, { quote = "secret b=c" })
  -- args can hold selected text: on stdin, where ps can't show them
  eq("forward_argv: args from stdin", table.concat(argv, " "), "rex do annotate_add -s s1 -b b1 --args -")
  eq("forward_argv: args survive", rex.json.decode(stdin).quote, "secret b=c")

  local starts, logs, calls = {}, {}, {}
  local saved_exec, saved_log, saved_server, saved_servers = rex.exec, rex.log, rex.server, rex.servers
  rex.servers = function() return { "mbp", "mini" } end
  rex.server = function(name)
    if name ~= "mini" then error("rex.server called for " .. name) end
    return { call = function(method, p)
      calls[#calls + 1] = { server = name, method = method, p = p }
      return { result = {} }
    end }
  end
  rex.exec = setmetatable({ start = function(a, o) starts[#starts + 1] = { argv = a, opts = o }; return {} end },
    { __call = function(_, a, o)
      if a[2] == "version" then return { ok = true } end
      return saved_exec(a, o)
    end })
  rex.log = function(level, msg) logs[#logs + 1] = level .. " " .. msg end
  reset()
  note("here", "b1", "yes", "s1")
  answers, asked = {}, {}
  board.text, board.reads = "copied on this Mac", 0
  -- every key's action forwards, and nothing runs or changes here
  for _, name in ipairs({ "annotate_add", "annotate_review", "annotate_paste", "annotate_undo", "annotate_copy" }) do
    local n, c = #starts, #calls
    local r = invoke(name, {}, { server = "mini", session_id = "s1", block_id = "b1" })
    eq(name .. " remote: forwarded", r and r.forwarded, "mini")
    eq(name .. " remote: no process here", #starts, n)
    eq(name .. " remote: one call", #calls, c + 1)
    local call = calls[#calls]
    eq(name .. " remote: client.action", call.method, "client.action")
    eq(name .. " remote: to annotate_run", call.p.action, "annotate_run")
    eq(name .. " remote: names the action and pane", call.p.args.action .. " " .. call.p.args.session_id .. " "
      .. call.p.args.block_id, name .. " s1 b1")
    eq(name .. " remote: no session on the call itself", call.p.session_id, nil)
    eq(name .. " remote: args only for add", call.p.args.args ~= nil, name == "annotate_add")
  end
  -- the add key carries this Mac's clipboard, for the host to fall back on
  local add_call = calls[#calls - 4]
  eq("add remote: this Mac's clipboard sent", add_call.p.args.args.clipboard, "copied on this Mac")
  eq("add remote: clipboard read here once", board.reads, 1)
  -- a given quote needs no clipboard
  invoke("annotate_add", { quote = "q" }, { server = "mini", session_id = "s1", block_id = "b1" })
  local given = calls[#calls].p.args.args
  eq("add remote with a quote: no clipboard", tostring(given.clipboard) .. "|" .. given.quote, "nil|q")
  eq("add remote with a quote: no clipboard read", board.reads, 1)
  eq("remote: no prompt here", #asked, 0)
  eq("remote: notes here untouched", #state().notes, 1)
  -- the host's end: one detached `rex do`, args on stdin
  local n = #starts
  local r = invoke("annotate_run", { action = "annotate_add", session_id = "s1", block_id = "b1",
    args = { clipboard = "their clip" } })
  eq("run: started", r and r.started, "annotate_add")
  eq("run: one rex do", #starts, n + 1)
  eq("run: argv", table.concat(starts[#starts].argv, " "), "rex do annotate_add -s s1 -b b1 --args -")
  eq("run: detached", starts[#starts].opts.detach, true)
  eq("run: args on stdin", rex.json.decode(starts[#starts].opts.stdin).clipboard, "their clip")
  invoke("annotate_run", { action = "annotate_review", session_id = "s1", block_id = "b1" })
  eq("run: no args, no stdin", starts[#starts].opts.stdin, nil)
  eq("run: no args argv", table.concat(starts[#starts].argv, " "), "rex do annotate_review -s s1 -b b1")
  -- a server name rex.server doesn't know runs here, logged
  answers = { NIL }
  local c = #calls
  invoke("annotate_review", {}, { server = "who", session_id = "s1", block_id = "b1" })
  eq("unknown server: runs here", #asked, 1)
  eq("unknown server: nothing forwarded", #calls, c)
  eq("unknown server: logged", logs[#logs] and logs[#logs]:find('ctx.server "who"', 1, true) ~= nil, true)
  -- no server: here, as before
  answers, asked = { NIL }, {}
  invoke("annotate_review", {}, { session_id = "s1", block_id = "b1" })
  eq("local: runs here", #asked, 1)
  eq("local: nothing forwarded", #calls, c)
  rex.exec, rex.log, rex.server, rex.servers = saved_exec, saved_log, saved_server, saved_servers
  reset()
end

-- Windows: the platform table, tried here on the Mac
do
  local W = M.platforms.windows
  local function env(t) return function(k) return t[k] end end
  eq("win: state dir under USERPROFILE", W.state_dir(env{ USERPROFILE = "C:\\Users\\u" }), "C:\\Users\\u/.local/state")
  eq("win: XDG_STATE_HOME wins", W.state_dir(env{ XDG_STATE_HOME = "D:/s", USERPROFILE = "C:\\x" }), "D:/s")
  eq("mac: state dir", M.platforms.unix.state_dir(env{ HOME = "/Users/u" }), "/Users/u/.local/state")
  eq("win: keys use ctrl", W.keys.add .. " " .. W.keys.review .. " " .. W.keys.paste,
    "ctrl+shift+a ctrl+shift+r ctrl+alt+shift+a")
  eq("mac: keys use cmd", M.platforms.unix.keys.add, "cmd+shift+a")
  eq("win: clipboard through powershell", W.readers[1][1] .. " " .. W.writers[1][1], "powershell powershell")
  local c = W.rex_candidates(env{ LOCALAPPDATA = "C:\\L", ProgramFiles = "C:\\P" })
  eq("win: rex candidates, the app's rex.com", table.concat(c, "|"), "rex|C:\\L\\Superlogical\\Rex\\rex.com|C:\\P\\Rex Server\\rex.exe")
  eq("win: override first", W.rex_candidates(env{}, "x")[1], "x")

  -- every command runs hidden: wscript, which has no window, runs the
  -- launcher on a file holding the command line
  local T = STATE .. "/wtmp"
  real_exec({ "mkdir", "-p", T .. "/bin" })
  local saved_getenv = os.getenv
  local fake = { TEMP = T .. "/", SystemRoot = "C:\\Windows", PATH = "C:\\none;" .. T .. "/bin/", PATHEXT = ".COM;.EXE" }
  os.getenv = function(k) if fake[k] ~= nil then return fake[k] end return saved_getenv(k) end
  local function read(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local t = f:read("*a")
    f:close()
    return t
  end
  local function write(path, text) local f = assert(io.open(path, "wb")); f:write(text); f:close() end

  eq("cmdline: plain", M.win_cmdline({ "rex", "do", "x" }), "rex do x")
  eq("cmdline: spaces, quotes, backslashes", M.win_cmdline({ "C:\\Program Files\\r.exe", 'say "hi"', "", "a\\b\\", "a b\\" }),
    '"C:\\Program Files\\r.exe" "say \\"hi\\"" "" a\\b\\ "a b\\\\"')
  eq("cmdline: a backslash before a quote doubles", M.win_cmdline({ 'a\\"b' }), '"a\\\\\\"b"')
  eq("cmdline: cmd operators quoted", M.win_cmdline({ "a&b", "x|y", "(z)" }), '"a&b" "x|y" "(z)"')
  eq("cmdline: newlines quoted", M.win_cmdline({ "a\nb" }), '"a\nb"')
  eq("cmdline: one % runs", M.win_cmdline({ "100%" }), "100%")

  local runs, starts = {}, {}
  local saved_exec = rex.exec
  rex.exec = setmetatable({ start = function(a, o)
    starts[#starts + 1] = { argv = a, opts = o, line = read(a[5]) }
    return {}
  end }, { __call = function(_, a, o)
    local line = read(a[5])
    runs[#runs + 1] = { argv = a, opts = o, line = line, stdin = a[6] and read(a[6]) }
    -- the command, played: its output into the redirect files
    local out, err = line:match('>"([^"]+)" 2>"([^"]+)"')
    if out then write(out, "hello\r\nworld"); write(err, "") end
    return { ok = true, code = 0 }
  end })
  local r = W.exec({ "C:\\Rex\\rex.com", "hosts", "--json" }, { stdin = "in" })
  local run = runs[#runs]
  eq("win exec: wscript", run.argv[1], "C:\\Windows\\System32\\wscript.exe")
  eq("win exec: batch mode, no logo", run.argv[2] .. " " .. run.argv[3], "//B //Nologo")
  eq("win exec: the launcher, in TEMP", run.argv[4], T .. "/\\rex-annotate-hidden.js")
  eq("win exec: the launcher written", read(run.argv[4]) ~= nil and read(run.argv[4]):find("Run(line, 0, true)", 1, true) ~= nil, true)
  eq("win exec: the line, through cmd with redirects",
    run.line:match('^cmd /d /s /c "C:\\Rex\\rex%.com hosts %-%-json <"[^"]+%.in" >"[^"]+%.out" 2>"[^"]+%.err""$') ~= nil, true)
  eq("win exec: stdin in a file, for the launcher to delete", run.stdin, "in")
  eq("win exec: CRLF comes back as LF", r and r.stdout, "hello\nworld")
  eq("win exec: ok from the exit code", r and r.ok, true)
  eq("win exec: output files removed", read(run.line:match('>"([^"]+)"')), nil)
  local n = #runs
  W.make_dir("C:/Users/u/.local/state")
  W.make_dir("C:/Users/u/.local/state")
  eq("win: mkdir through cmd, backslashes", runs[n + 1] and runs[n + 1].line:match('^cmd /d /s /c "mkdir C:\\Users\\u\\%.local\\state <') ~= nil, true)
  eq("win: mkdir once per folder", #runs, n + 1)
  eq("win: no sh anywhere", table.concat((function() local t = {} for i, x in ipairs(runs) do t[i] = x.line end return t end)(), "\n"):find("sh ", 1, true), nil)

  -- a detached start: straight from the launcher, quotes and all; with
  -- stdin, through cmd, the file deleted when the command exits
  W.start({ "C:\\Rex\\rex.com", "do", "-e", 'local x = "y"\nreturn x' }, { detach = true })
  eq("win start: detached", starts[1].opts.detach, true)
  eq("win start: no cmd without stdin", starts[1].line, 'C:\\Rex\\rex.com do -e "local x = \\"y\\"\nreturn x"')
  eq("win start: nothing else to delete", starts[1].argv[6], nil)
  W.start({ "C:\\Rex\\rex.com", "-S", "mini", "do", "annotate_add", "--args", "-" }, { detach = true, stdin = '{"quote":"q"}' })
  eq("win start: stdin redirected", starts[2].line:match('^cmd /d /s /c "C:\\Rex\\rex%.com %-S mini do annotate_add %-%-args %- <"[^"]+%.in""$') ~= nil, true)
  eq("win start: the args file, deleted after", read(starts[2].argv[6]), '{"quote":"q"}')
  rex.exec = saved_exec

  -- which: PATH and PATHEXT, without running anything
  write(T .. "/bin/rex.com", "")
  eq("win which: on PATH, .com first", W.which("rex"), T .. "/bin/rex.com")
  eq("win which: a missing name", W.which("nope"), nil)
  eq("win which: a missing path", W.which("C:\\no\\rex.exe"), nil)
  eq("win which: a path that opens", W.which("./annotate.lua"), "./annotate.lua")
  eq("win find_rex: runs nothing", (function()
    local ran = false
    local saved = rex.exec
    rex.exec = setmetatable({ start = saved.start }, { __call = function() ran = true; return { ok = true } end })
    local found = W.find_rex("rex")
    rex.exec = saved
    return tostring(found) .. " " .. tostring(ran)
  end)(), T .. "/bin/rex.com false")
  os.getenv = saved_getenv
  -- each write gets its own temp file
  local target = STATE .. "/win-replace.json"
  local f = io.open(target, "w"); f:write("old"); f:close()
  local tmp, tmp2 = W.temp_file(target), W.temp_file(target)
  eq("win: temp file beside the target", tmp and tmp:sub(1, #target + 1), target .. ".")
  eq("win: each temp file its own", tmp ~= tmp2, true)
  os.remove(tmp2)
  os.remove(tmp)
  os.remove(target)
end

-- loading on Windows (OS=Windows_NT): ctrl keys are bound, and the watcher starts
do
  local saved_getenv = os.getenv
  os.getenv = function(k) if k == "OS" then return "Windows_NT" end return saved_getenv(k) end
  local MW = dofile("annotate.lua")
  os.getenv = saved_getenv
  eq("win load: windows", MW.windows, true)
  eq("win load: default keys", MW.defaults.keys.add, "ctrl+shift+a")
  for k in pairs(binds) do binds[k] = nil end
  MW.setup{ watch = false }
  eq("win load: add on ctrl+shift+a", binds["ctrl+shift+a"], "annotate_add")
  eq("win load: review on ctrl+shift+r", binds["ctrl+shift+r"], "annotate_review")
  eq("win load: paste on ctrl+alt+shift+a", binds["ctrl+alt+shift+a"], "annotate_paste")
  eq("win load: no cmd key", binds["cmd+shift+a"], nil)
  -- the watcher: through wscript, and rex found without running. A key
  -- pressed for a session on another host starts no process at all.
  local T = STATE .. "/wload"
  real_exec({ "mkdir", "-p", T .. "/bin" })
  io.open(T .. "/bin/rex.com", "w"):close()
  local fake = { OS = "Windows_NT", TEMP = T .. "/", SystemRoot = "C:\\W", PATH = T .. "/bin/", PATHEXT = ".COM;.EXE" }
  os.getenv = function(k) if fake[k] ~= nil then return fake[k] end return saved_getenv(k) end
  local starts, runs = {}, {}
  local saved_exec = rex.exec
  rex.exec = setmetatable({ start = function(a, o) starts[#starts + 1] = a; return {} end }, { __call = function(_, a)
    runs[#runs + 1] = a
    return { ok = true, code = 0 }
  end })
  local calls, saved_server, saved_servers = {}, rex.server, rex.servers
  rex.servers = function() return { "mini" } end
  rex.server = function(name)
    return { call = function(method, p) calls[#calls + 1] = p; return { result = {} } end }
  end
  MW.setup{}
  eq("win load: the watcher starts", #starts, 1)
  eq("win load: the watcher through wscript", starts[1] and starts[1][1], "C:\\W\\System32\\wscript.exe")
  local nruns = #runs
  for _, name in ipairs({ "annotate_add", "annotate_review" }) do
    local r = invoke(name, {}, { server = "mini", session_id = "s1", block_id = "b1" })
    eq("win remote " .. name .. ": forwarded", r and r.forwarded, "mini")
  end
  eq("win remote: no process started", #starts, 1)
  eq("win remote: no process run", #runs, nruns)
  eq("win remote: two calls", #calls, 2)
  -- no slow PowerShell clipboard read: the host falls back on its own
  eq("win remote add: no clipboard sent", calls[1] and calls[1].args.args, nil)
  local straight = 0
  for _, a in ipairs(runs) do if a[1] ~= "C:\\W\\System32\\wscript.exe" then straight = straight + 1 end end
  eq("win: nothing runs straight", straight, 0)
  rex.exec, rex.server, rex.servers = saved_exec, saved_server, saved_servers
  os.getenv = saved_getenv
  for k in pairs(binds) do binds[k] = nil end
  M.setup{ watch = false }
  eq("mac load: still cmd", binds["cmd+shift+a"], "annotate_add")
end

-- rex_bin: a bare name missing from PATH is never run (Rex warns even when
-- the raise is caught), and the app's copy is used instead
do
  local ran = {}
  local saved_exec = rex.exec
  rex.exec = setmetatable({ start = saved_exec.start }, { __call = function(_, a, o)
    ran[#ran + 1] = table.concat(a, " ")
    if a[1] == "/bin/sh" then return { ok = a[5] ~= "rex" and a[5]:find("Application Support", 1, true) == nil } end
    if a[1] == "rex" then error("rex: executable file not found in PATH") end
    return { ok = a[2] == "version" }
  end })
  local bin = M.rex_bin()
  eq("rex_bin: falls back to the app's copy that exists", bin, "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex")
  local bare = false
  for _, r in ipairs(ran) do bare = bare or r == "rex version" or r:find("Application Support/.* version$") ~= nil end
  eq("rex_bin: missing programs not run", bare, false)
  eq("rex_bin: an override on PATH is used", M.rex_bin("myrex"), "myrex")
  rex.exec = saved_exec
end

-- typed text is a note as typed, never read as a type
reset()
add("q1", "b1", { text = "n revert that, not what I meant" })
eq("typed n… is free", last_note().note, "n revert that, not what I meant")
add("q2", "b1", { text = "i think we should wait" })
eq("typed i… is free", last_note().note, "i think we should wait")
add("q3", "b1", { text = "  y  " })
eq("typed y alone is free", last_note().note, "y")
add("q4", "b1", { text = "" }, { text = "  " }, "v2", "")
eq("empty typed text asks again", last_note().note, "explain this to me")
eq("asked: picker, picker, picker, field, hub", #asked, 5)

-- every type opens a field; Enter alone saves the bare type, unless it needs text
reset()
add("c1", "b1", "v1", "")
if not asked[2] then print(rex.json.encode(asked)); print(table.concat(out, "\n")) end
eq("y bare", last_note().note, "yes")
eq("y field opened", asked[2].confirm, "Save")
eq("y field title", asked[2].title, "yes, do it — “c1”")
eq("y field placeholder", asked[2].placeholder, "and… (optional)")
add("c2", "b1", "v2", "why skip specs")
eq("? + text", last_note().note, "explain this to me — why skip specs")
add("c3", "b1", "v3", "revert that")
eq("n + text", last_note().note, "no — revert that")
eq("n placeholder", asked[2].placeholder, "what's actually true / what you meant")
add("c4", "b1", "v4", "drop the events")
eq("change + text", last_note().note, "change this: drop the events")
add("c5", "b1", "v5", "the deploy is Friday")
eq("context + text", last_note().note, "context: the deploy is Friday")
-- change this and context need text: empty Enter goes back to the rows
reset()
add("r1", "b1", "v4", "", NIL)
eq("change: empty saves nothing", #state().notes, 0)
eq("change: empty -> rows again", asked[3].items ~= nil and asked[3].items[1].id, "skip")
add("r2", "b1", "v5", "   ", NIL)
eq("context: blank saves nothing", #state().notes, 0)
eq("context: blank -> rows again", asked[3].items ~= nil, true)
add("r3", "b1", "v5", "", "v4", "tighten it")
eq("context empty, then change with text", last_note().note, "change this: tighten it")
reset()
answers, asked = { "v1", "" }, {}
M.setup{ watch = false, verdicts = { { label = "must", note = "must:", required = true }, "plain" } }
answers, asked = { "v1", "", "v2", "" }, {}
invoke("annotate_add", { quote = "custom", session_id = "s1", block_id = "b1" })
eq("custom verdict can require text", last_note().note, "plain")
M.setup{ watch = false }

-- escape in a field goes back to the picker
reset()
add("e1", "b1", "v3", NIL, "v1", "")
eq("escape n field -> picker -> y", last_note().note, "yes"); eq("escape: picker shown again", asked[3].items ~= nil, true)
add("e2", "b1", "v4", NIL, { text = "ok" })
eq("escape field -> picker -> typed note", last_note().note, "ok")
add("⎿ e3", "b1", "edit", NIL, "v2", "")
eq("escape edit keeps quote", last_note().quote, "⎿ e3")
eq("picker escape cancels", (function() add("e4", "b1", NIL); return #state().notes end)(), 3)

-- the type list: the quote row first, which saves nothing; then the five types
reset()
add("x", "b1", "skip")
eq("quote row saves nothing", #state().notes, 0)
eq("quote row closes the prompt", #asked, 1)
local p = asked[1]
eq("title with no notes here", p.title, "Annotate")
eq("placeholder", p.placeholder, "pick a response, or type a note")
eq("quote row id", p.items[1].id, "skip")
eq("quote row title", p.items[1].title, "“x”")
eq("quote row subtitle", p.items[1].subtitle, "skip: save nothing")
eq("six rows", #p.items, 6)
local titles_seen = {}
for i = 2, #p.items do titles_seen[#titles_seen + 1] = p.items[i].title end
eq("type rows", table.concat(titles_seen, "|"),
  "yes, do it|explain / why?|no, that's wrong|change this|context / FYI")
eq("subtitle is the hint", p.items[4].subtitle, "what's actually true / what you meant")
-- stray Enter twice: the first closes the prompt, the second has nothing to pick
add("x", "b1", "skip", "skip")
eq("stray Enter twice saves nothing", #state().notes, 0)
add("x", "b1", "v1", "")
eq("deliberate yes still saves", last_note().note, "yes")
local long = string.rep("word ", 60)
add(long, "b1", NIL)
eq("quote row clipped", asked[1].items[1].title:sub(-6), "…”")
eq("title counts this pane", asked[1].title, "Annotate · 1 noted here")
add("other pane", "b2", NIL)
eq("title: no notes in this pane", asked[1].title, "Annotate")
add("⎿ gutter quote", "b1", "edit", "fixed quote", "v1", "")
eq("flagged: ⚠ on the quote row", asked[1].items[1].title, "⚠ “⎿ gutter quote”")
eq("flagged: prompt title plain", asked[1].title, "Annotate · 1 noted here")
eq("flagged: edit row last", asked[1].items[7].id .. "|" .. asked[1].items[7].title, "edit|edit the quote")
eq("flagged: nothing after edit", asked[1].items[8], nil)
eq("edited quote saved", last_note().quote, "fixed quote")
eq("edited quote: no edit row", asked[3].items[7], nil)
eq("edited quote: no ⚠", asked[3].items[1].title, "“fixed quote”")
-- counts are per pane: two notes from b1, one from b2, select in b2
reset()
note("a1", "b1"); note("a2", "b1"); note("bb", "b2")
add("new", "b2", NIL)
eq("title: 1 noted here", asked[1].title, "Annotate · 1 noted here")

-- the after-save prompt
reset()
add("h1", "b1", "v3", "revert that")
local h = asked[3]
eq("hub title", h.title, "Saved: no — revert that · 1 noted")
eq("hub rows: review first, Enter is safe", h.items[1].id .. "|" .. h.items[2].id .. "|" .. h.items[3].id, "review|paste|take_back")
eq("hub row titles", h.items[1].title .. "|" .. h.items[2].title .. "|" .. h.items[3].title,
  "review 1 note|paste 1 note into “agent pane”|take back")
eq("hub: three rows", h.items[4], nil)
eq("take back says what", h.items[3].subtitle:sub(1, 19), "take this note back")
add("h1", "b1", "v1", "")
eq("hub after replace", asked[3].title, "Replaced: yes · 1 noted")
eq("take back after replace", asked[3].items[3].subtitle:sub(1, 25), "put back the earlier note")
reset(); add("h2", "b9", "v1", "")
eq("hub: untitled pane", asked[3].items[2].title, "paste 1 note into this pane")
-- other panes' notes aren't counted
reset()
note("o1", "b1"); note("o2", "b1")
add("first in b2", "b2", "v1", "")
eq("hub: other pane not counted", asked[3].title, "Saved: yes · 1 noted")
eq("hub: review counts this pane", asked[3].items[1].title, "review 1 note")
eq("hub: paste counts this pane", asked[3].items[2].title, "paste 1 note into this pane")
-- with no source pane: no paste row; the note has no pane, review still reaches it
answers, asked = { "v1", "", NIL }, {}
invoke("annotate_add", { quote = "no block" })
eq("hub: no source block, review then take back", asked[3].items[1].id .. "|" .. asked[3].items[2].id, "review|take_back")
eq("hub: no source block, title", asked[3].title, "Saved: yes · 0 noted")

-- paste from the hub: the source pane's notes only, into it
reset()
note("p1", "b1")
pasted = {}
add("p2", "b2", "v2", "", "paste")
eq("hub paste sent", #pasted, 1)
eq("hub paste targets the source block", pasted[1].p.block_id .. "|" .. pasted[1].p.session_id, "b2|s1")
eq("hub paste: blank line", pasted[1].p.event.payload.text:sub(1, 34), "\n\nAnnotations on the output above:")
eq("hub paste: this pane only", pasted[1].p.event.payload.text:find("p1", 1, true), nil)
eq("hub paste: the other pane's note stays", quotes(state().notes), "p1")
eq("hub paste: restorable", quotes(state().last), "p2")
eq("hub paste closes", #asked, 3)
invoke("annotate_undo", {})
eq("restore after hub paste", quotes(state().notes), "p2,p1")
-- review from the hub comes back to the hub, and lists this pane only
reset()
note("other", "b2")
add("r1", "b1", "v1", ""); add("r2", "b1", "v1", "", "review", "n2", "delete", "close")
eq("hub review lists this pane", note_rows(asked[4]), 2)
eq("hub review deleted", quotes(state().notes), "other,r1")
eq("hub again after review", asked[7].title, "Saved: yes · 1 noted")
eq("hub: no take back once deleted", asked[7].items[#asked[7].items].id, "paste")
-- clearing everything of this pane, this note too, leaves no next step
reset()
note("stays", "b2")
add("r3", "b1", "v1", "", "review", "clear", NIL)
eq("hub closes when nothing is left", #asked, 5)
eq("other pane untouched", quotes(state().notes), "stays")
-- take back from the hub, then answer again
reset()
add("u1", "b1", "v1", "", "take_back", "v3", "meant no")
eq("take back -> answer again", last_note().note, "no — meant no")
eq("take back: one note", #state().notes, 1)
add("u1", "b1", "v2", "", "take_back", NIL)
eq("take back of a replace puts the earlier note back", last_note().note, "no — meant no")
eq("take back of a replace: one note", #state().notes, 1)

-- metadata and replace
reset()
add("same", "b1", "v1", "")
local n = last_note()
eq("block_id", n.block_id, "b1"); eq("session_id", n.session_id, "s1")
eq("timestamp", n.at:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$") ~= nil, true)
add("other", "b1", "v1", "")
add("same", "b1", "v3", "changed my mind")
eq("replace keeps count", #state().notes, 2)
eq("replace in place", state().notes[1].note, "no — changed my mind")
add("same", "b2", "v1", "")
eq("other block adds", #state().notes, 3)
answers, asked = { "v1", "" }, {}
invoke("annotate_add", { quote = "same" })
answers, asked = { "v1", "" }, {}
invoke("annotate_add", { quote = "same" })
eq("no block: never replaces", #state().notes, 5)
answers, asked = {}, {}
local r = invoke("annotate_add", { quote = "scripted", note = "yes", block_id = "b1" })
eq("note arg: no prompt", #asked, 0)
eq("note arg: count is the pane's", r and r.count, 3)

-- the paste key, copy, review and restore act on one pane
reset()
note("a", "b1"); note("b", "b1"); note("d", "b2")
pasted = {}
from("b1", "annotate_paste")
eq("paste sent", #pasted, 1)
eq("paste starts with a blank line", pasted[1].p.event.payload.text:sub(1, 34), "\n\nAnnotations on the output above:")
eq("paste: the focused pane's notes", pasted[1].p.block_id, "b1")
eq("paste: only b1's", pasted[1].p.event.payload.text:find("> d", 1, true), nil)
eq("paste leaves b2's", quotes(state().notes), "d")
eq("paste keeps last", quotes(state().last), "a,b")
pasted = {}
eq("paste with none here does nothing", from("b9", "annotate_paste"), nil)
eq("paste with none here sends nothing", #pasted, 0)
note("c", "b1")
invoke("annotate_undo", {})
eq("restore", quotes(state().notes), "a,b,d,c")
eq("restore clears last", #state().last, 0)
eq("second restore is a no-op", invoke("annotate_undo", {}), nil)
-- the from argument: paste one pane's notes into another (the workers plugin)
pasted = {}
local res = from("b9", "annotate_paste", { from = "b2" })
eq("from: count", res and res.count, 1)
eq("from: into the target", pasted[1] and pasted[1].p.block_id, "b9")
eq("from: b2's notes", quotes(state().last), "d")
invoke("annotate_undo", {})
-- review with nothing to show says so, and a deleted last note doesn't
do
  local f = STATE .. "/rex-annotate.json"
  local h = io.open(f); local saved = h:read("*a"); h:close()
  os.remove(f)
  answers, asked = { NIL }, {}
  from("b1", "annotate_review")
  eq("review empty: says so", #asked == 1 and asked[1].title, "annotate: no notes in this pane")
  add("only", "b1", "v1", "", NIL)
  answers, asked = { "n1", "delete", NIL }, {}
  from("b1", "annotate_review")
  eq("review: deleting the last note shows no notice", asked[#asked].title ~= "annotate: no notes in this pane", true)
  h = io.open(f, "w"); h:write(saved); h:close()
end
-- review: one pane
answers, asked = { "n2", "delete", "close" }, {}
from("b1", "annotate_review")
eq("review lists b1 only", note_rows(asked[1]), 3)
eq("review kept", quotes(state().notes), "d,a,c")
eq("review deleted -> last", quotes(state().last), "b")
answers = { NIL }
from("b1", "annotate_review")
eq("review escape changes nothing", quotes(state().notes), "d,a,c")
answers = { "close" }
from("b1", "annotate_review")
eq("review header row keeps last", quotes(state().last), "b")
invoke("annotate_undo", {})
eq("restore delete", quotes(state().notes), "b,d,a,c")
-- restore after a re-note keeps the newer note
from("b1", "annotate_paste")
note("a", "b1", "no — newer")
invoke("annotate_undo", {})
local by_quote = {}
for _, it in ipairs(state().notes) do by_quote[it.quote] = it.note end
eq("restore: newer note on the same quote wins", by_quote.a, "no — newer")
eq("restore: no duplicate", #state().notes, 4)
-- copy: the focused pane only
copied = {}
from("b2", "annotate_copy")
eq("copy: one copy", #copied, 1)
eq("copy: b2's notes", copied[1] and copied[1]:find("> d", 1, true) ~= nil, true)
eq("copy: not b1's", copied[1] and copied[1]:find("> a", 1, true), nil)
eq("copy leaves b1's", #state().notes, 3)
copied = {}
eq("copy with none here", from("b9", "annotate_copy"), nil)
eq("copy with none here copies nothing", #copied, 0)

-- the review hub: rows, in order
eq("review renamed", actions.annotate_review.title, "Annotate: Review Notes")
reset()
note("x1", "b1"); from("b1", "annotate_paste")    -- the last paste took one note
note("h1", "b1", "no — revert that"); note("h2", "b1")
answers, asked, pasted, copied = { NIL }, {}, {}, {}
from("b1", "annotate_review")
local rv = asked[1]
eq("review title", rv.title, "Review · 2 notes")
eq("review row ids", ids(rv), "close|paste|copy|restore|clear|n1|n2")
eq("review row titles", rv.items[1].title .. "|" .. rv.items[2].title .. "|" .. rv.items[3].title .. "|"
  .. rv.items[4].title .. "|" .. rv.items[5].title,
  "“agent pane”|paste 2 notes into “agent pane”|copy 2 notes|restore 1 note|clear 2 notes")
eq("review header subtitle", rv.items[1].subtitle, "close · or pick below")
eq("review note row", rv.items[6].title .. "|" .. rv.items[6].subtitle, "no — revert that|h1")
-- stray Enter: the header closes review, nothing changes
answers, asked = { "close" }, {}
from("b1", "annotate_review")
eq("stray Enter closes review", #asked, 1)
eq("stray Enter: nothing pasted or copied", #pasted + #copied, 0)
eq("stray Enter: notes kept", quotes(state().notes), "h1,h2")
eq("stray Enter: slot kept", quotes(state().last), "x1")
-- the note menu
answers, asked = { "n1", NIL, "close" }, {}
from("b1", "annotate_review")
eq("note menu title", asked[2].title, "no — revert that")
eq("note menu rows", ids(asked[2]) .. "|" .. asked[2].items[1].title .. "|" .. asked[2].items[2].title .. "|" .. asked[2].items[3].title,
  "edit|type|delete|edit the note|change type|delete")
eq("note menu escape -> review", asked[3].title, "Review · 2 notes")
eq("note menu escape: unchanged", state().notes[1].note, "no — revert that")
-- edit
answers, asked = { "n1", "edit", "  no — keep the old flag ", "close" }, {}
from("b1", "annotate_review")
eq("edit field holds the note", asked[3].value, "no — revert that")
eq("edit saved in place", state().notes[1].note .. "|" .. state().notes[1].quote, "no — keep the old flag|h1")
eq("edit keeps pane", state().notes[1].block_id, "b1")
eq("edit -> review again", asked[4].title, "Review · 2 notes")
eq("edit leaves the slot", quotes(state().last), "x1")
answers, asked = { "n1", "edit", "", NIL, "close" }, {}
from("b1", "annotate_review")
eq("empty edit -> note menu", ids(asked[4]), "edit|type|delete")
eq("empty edit changes nothing", state().notes[1].note, "no — keep the old flag")
answers, asked = { "n1", "edit", NIL, NIL, "close" }, {}
from("b1", "annotate_review")
eq("escape edit -> note menu", ids(asked[4]), "edit|type|delete")
-- change type
reset()
note("t1", "b1", "no — revert that"); note("t2", "b1", "yes"); note("t3", "b1", "looks wrong to me")
from("b9", "annotate_paste", { from = "b2" }) -- nothing; the slot stays empty
answers, asked = { "n1", "type", "v4", function() return asked[#asked].value end, "close" }, {}
from("b1", "annotate_review")
eq("change type list", ids(asked[3]), "v1|v2|v3|v4|v5")
eq("change type field holds the text", asked[4].value, "revert that")
eq("no -> change this", state().notes[1].note, "change this: revert that")
eq("change type keeps quote and place", state().notes[1].quote, "t1")
eq("change type -> review", asked[5].title, "Review · 3 notes")
eq("change type leaves the slot", #state().last, 0)
answers, asked = { "n2", "type", "v5", function() return asked[#asked].value end, NIL, NIL, "close" }, {}
from("b1", "annotate_review")
eq("required: field opens empty", asked[4].value, "")
eq("required: type list again", ids(asked[5]), "v1|v2|v3|v4|v5")
eq("required: escape -> note menu", ids(asked[6]), "edit|type|delete")
eq("required: nothing saved", state().notes[2].note, "yes")
answers, asked = { "n3", "type", "v2", function() return asked[#asked].value end, "close" }, {}
from("b1", "annotate_review")
eq("free note: field holds all of it", asked[4].value, "looks wrong to me")
eq("free note -> explain", state().notes[3].note, "explain this to me — looks wrong to me")
answers, asked = { "n1", "type", NIL, NIL, "close" }, {}
from("b1", "annotate_review")
eq("type list escape -> note menu", ids(asked[4]), "edit|type|delete")
-- another writer changes the note while it is open: no edit
answers, asked = { "n2", "edit", function() note("t2", "b1", "no — other writer"); return "mine" end, "close" }, {}
from("b1", "annotate_review")
eq("changed meanwhile: the other writer's note stays", state().notes[2].note, "no — other writer")
-- deletes in one visit: one batch
reset()
note("d1", "b1"); note("d2", "b1"); note("d3", "b1")
from("b2", "annotate_paste", { from = "b1" }) -- slot: an older batch
invoke("annotate_undo", {})
note("old", "b2"); from("b2", "annotate_paste")
answers, asked = { "n1", "delete", "n1", "delete", "close" }, {}
from("b1", "annotate_review")
eq("deleted two", quotes(state().notes), "d3")
eq("one batch replaces the older slot", quotes(state().last), "d1,d2")
eq("review after delete", note_rows(asked[3]), 2)
invoke("annotate_undo", {})
eq("restore brings both back", quotes(state().notes), "d1,d2,d3")
-- clear, then restore from the row
answers, asked = { "clear", "restore", "close" }, {}
from("b1", "annotate_review")
eq("clear -> restore row", asked[2].items[2].title, "restore 3 notes")
eq("clear: header and restore only", ids(asked[2]), "close|restore")
eq("restore row: back", quotes(state().notes), "d1,d2,d3")
eq("restore row -> review with them", note_rows(asked[3]), 3)
answers, asked = { "clear", NIL }, {}
from("b1", "annotate_review")
eq("clear empties the pane", #state().notes, 0)
eq("clear fills the slot", quotes(state().last), "d1,d2,d3")
invoke("annotate_undo", {})
-- paste and copy from review end it
answers, asked, pasted = { "paste" }, {}, {}
from("b1", "annotate_review")
eq("paste from review", #pasted .. "|" .. #state().notes, "1|0")
eq("paste closes review", #asked, 1)
invoke("annotate_undo", {})
answers, asked, copied = { "copy" }, {}, {}
from("b1", "annotate_review")
eq("copy from review", #copied .. "|" .. #asked, "1|1")
invoke("annotate_undo", {})
-- after-save: Enter, Enter pastes nothing, and review returns to the hub
reset()
pasted = {}
add("s1", "b1", "v1", "", "review", "close", NIL)
eq("after-save Enter twice: nothing pasted", #pasted, 0)
eq("after-save Enter twice: review then hub", asked[4].title .. "|" .. asked[5].title, "Review · 1 note|Saved: yes · 1 noted")
-- paste from review ends the after-save prompt too
add("s2", "b1", "v1", "", "review", "paste")
eq("after-save review paste", #pasted, 1)
eq("after-save not reopened", #asked, 4)
add("s3", "b1", "v1", "", "review", "copy")
eq("after-save review copy: not reopened", #asked, 4)

-- notes with no pane: review and copy reach them, paste and counts don't
reset()
note("mine", "b1")
invoke("annotate_add", { quote = "loose", note = "yes" })
answers, asked = { NIL }, {}
from("b1", "annotate_review")
eq("review lists notes with no pane", note_rows(asked[1]), 2)
eq("review: copy and clear count the loose note, paste doesn't",
  asked[1].items[2].title .. "|" .. asked[1].items[3].title .. "|" .. asked[1].items[4].title,
  "paste 1 note into “agent pane”|copy 2 notes|clear 2 notes")
pasted = {}
from("b1", "annotate_paste")
eq("paste leaves notes with no pane", quotes(state().notes), "loose")
invoke("annotate_undo", {})
copied = {}
from("b1", "annotate_copy")
eq("copy takes notes with no pane", copied[1] and copied[1]:find("> loose", 1, true) ~= nil, true)

-- bracketed paste off: refuse, keep the notes
reset()
note("bp", "b1")
plain.b1 = true
pasted = {}
local ok, err = pcall(from, "b1", "annotate_paste")
eq("paste refused", ok, false)
eq("refusal names the reason", tostring(err):find("bracketed paste off", 1, true) ~= nil, true)
eq("refused: nothing sent", #pasted, 0)
eq("refused: notes kept", quotes(state().notes), "bp")
eq("refused: nothing to restore", #state().last, 0)
set(plain, {})
from("b1", "annotate_paste")
eq("on: pasted", #state().notes, 0)

-- closing a pane drops its notes
reset()
note("a1", "b1"); note("a2", "b1"); note("bn", "b2")
invoke("annotate_add", { quote = "loose", note = "yes" })
from("b2", "annotate_paste")             -- b2's note goes to the restore slot
eq("forget: changed", M.forget("b1"), true)
eq("forget: b1's pending gone", quotes(state().notes), "loose")
eq("forget: second report changes nothing", M.forget("b1"), false)
eq("forget b2: restore slot emptied", (M.forget("b2") and #state().last), 0)
eq("forget: no-pane note survives", quotes(state().notes), "loose")
-- the sweep: a session that lists the pane no more
reset()
note("a1", "b1"); note("bn", "b2")
from("b1", "annotate_paste")
note("a3", "b1")
set(live, { s1 = { "b2" } })                 -- b1 closed while no watcher ran
answers, asked = { NIL }, {}
from("b2", "annotate_review")
eq("sweep drops a closed pane's notes", quotes(state().notes), "bn")
eq("sweep drops them from the restore slot", #state().last, 0)
eq("sweep: restore brings nothing back", invoke("annotate_undo", {}), nil)
-- the sweep keeps notes whose session can't be found
reset()
note("far", "bx", "yes", "s-remote"); note("loose")
set(live, { s1 = { "b1" } })
answers, asked = { NIL }, {}
from("b1", "annotate_review")
eq("sweep keeps an unknown session's notes", quotes(state().notes), "far,loose")
-- the sweep attaches to other sessions only
reset()
note("x", "b7", "yes", "s2")
set(live, { s1 = { "b1" }, s2 = { "b7" } })
set(attached, {})
from("b1", "annotate_review")
eq("sweep attaches to the other session", table.concat(attached, ","), "s2")


-- an older bare-array state file still loads
local f = io.open(STATE .. "/rex-annotate.json", "w"); f:write('[{"quote":"old","note":"yes"}]'); f:close()
add("new", "b1", "v1", "")
eq("legacy array migrates", #state().notes, 2)

-- the watcher: reads the quote at once, records only the latest selection
-- once it settles, opens nothing, and forgets closed panes
local wsrc = src:match("local WATCHER = %[==%[\n(.-)%]==%]")
local w = wsrc:format(STATE .. "/w.pid", "annotate.lua", "0.3", "T1")
local handlers, started, killed = {}, {}, 0
local real_on, real_every, real_after, real_start = rex.on, rex.every, rex.after, rex.exec.start
rex.on = function(name, fn) handlers[name] = fn end
rex.every = function() end
-- fake timers: settle() fires the ones still waiting
local timers = {}
rex.after = function(seconds, fn)
  local t = { seconds = seconds, fn = fn, live = true }
  function t:cancel() self.live = false end
  function t:active() return self.live end
  timers[#timers + 1] = t
  return t
end
local function settle()
  local due = timers
  timers = {}
  for _, t in ipairs(due) do
    if t.live then t.live = false; t.fn({ origin = "timer" }) end
  end
end
rex.exec.start = function(argv, o)
  local h = { argv = argv, opts = o, alive = true }
  function h:running() return self.alive end
  function h:kill() self.alive = false; killed = killed + 1 end
  started[#started + 1] = h
  return h
end
local read_calls = 0
local real_block_call = rex.block.call
rex.block.call = function(t, method, p)
  if method == "clipboard_read" then read_calls = read_calls + 1; return { data = "big copy" } end
  if p.block_id == "V" and method == "process" then return { foreground = { argv0 = "vim", invoked_path = "/usr/bin/vim", pid = 5, name = "vim" } } end
  if p.block_id == "V" and method == "program_status" then return { records = {} } end
  return real_block_call(t, method, p)
end
assert((loadstring or load)(w))()
os.remove(LASTF)
handlers["terminal.clipboard_written"]({ session_id = "S", block_id = "B" }, { text = "hello there" })
eq("watcher waits for the selection to settle", (last_file() or {}).B, nil)
eq("watcher's wait is the debounce", timers[1] and timers[1].seconds, 0.3)
settle()
eq("watcher records the selection", last_file().B.text .. "|" .. last_file().B.session_id, "hello there|S")
handlers["terminal.clipboard_written"]({ session_id = "S", block_id = "B" }, { id = "c1" })
eq("watcher reads a large copy at once", read_calls, 1)
settle()
eq("a large copy is recorded", last_file().B.text, "big copy")
-- a triple click: the word, then the line; only the line counts, in its pane
handlers["terminal.selection_copied"]({ session_id = "S", block_id = "B" }, { text = "word" })
handlers["terminal.selection_copied"]({ session_id = "S2", block_id = "B2" }, { text = "the whole word line" })
settle()
eq("triple click: the word isn't recorded", last_file().B.text, "big copy")
eq("triple click records the line in its pane", last_file().B2.text .. "|" .. last_file().B2.session_id, "the whole word line|S2")
-- the same text twice in a row counts once, even spaced past the debounce
handlers["terminal.clipboard_written"]({ session_id = "S", block_id = "B" }, { text = "twice" })
settle()
handlers["terminal.clipboard_written"]({ session_id = "S", block_id = "B3" }, { text = "twice" })
settle()
eq("same text twice counts once", last_file().B3, nil)
-- a stopped watcher's pending selection records nothing
handlers["terminal.selection_copied"]({ session_id = "S", block_id = "B" }, { text = "late" })
os.rename(STATE .. "/w.pid", STATE .. "/w.pid.off")
settle()
os.rename(STATE .. "/w.pid.off", STATE .. "/w.pid")
eq("stopped watcher: pending selection records nothing", last_file().B.text, "twice")
eq("watcher wrote its token", io.open(STATE .. "/w.pid"):read("*l"), "T1")
-- a newer watcher's token: this one is replaced and records nothing
handlers["terminal.selection_copied"]({ session_id = "S", block_id = "B" }, { text = "after" })
local wf = io.open(STATE .. "/w.pid", "w"); wf:write("T2\n"); wf:close()
settle()
eq("replaced watcher: pending selection records nothing", last_file().B.text, "twice")
wf = io.open(STATE .. "/w.pid", "w"); wf:write("T1\n"); wf:close()
-- a program's copy in a vim pane reads nothing; Rex's selection there counts
local before_read = read_calls
handlers["terminal.clipboard_written"]({ session_id = "S", block_id = "V" }, { id = "c9" })
settle()
eq("vim copy: no clipboard_read", read_calls, before_read)
eq("vim copy: not recorded", last_file().V, nil)
handlers["terminal.selection_copied"]({ session_id = "S", block_id = "V" }, { text = "vim selection" })
settle()
eq("vim selection recorded", last_file().V.text, "vim selection")
eq("watcher opens nothing", #started, 0)
os.remove(LASTF)
handlers["terminal.selection_copied"]({ session_id = "S", block_id = "B" }, { text = "word" })
handlers["terminal.selection_copied"]({ session_id = "S", block_id = "B" }, { text = "the whole line" })
settle()
eq("triple click records the line", last_file().B.text, "the whole line")
handlers["terminal.clipboard_written"]({ session_id = "S", block_id = "V" }, { text = "yanked" })
settle()
eq("a vim yank is not recorded", last_file().V, nil)
handlers["terminal.selection_copied"]({ session_id = "S", block_id = "B" }, { text = "   " })
settle()
eq("blank copy ignored", last_file().B.text, "the whole line")
handlers["block_closed"]({ session_id = "S" }, { block_id = "B" })
eq("watcher: block_closed ends the pane's record", last_file().B, nil)
reset()
note("w1", "b1"); note("w2", "b2")
handlers["block_closed"]({ session_id = "s1" }, { block_id = "b1" })
eq("watcher: block_closed drops that pane's notes", quotes(state().notes), "w2")
handlers["block_closed"]({ session_id = "s1" }, { block_id = "b1" })
eq("watcher: a second close changes nothing", quotes(state().notes), "w2")
rex.on, rex.every, rex.after, rex.exec.start, rex.block.call = real_on, real_every, real_after, real_start, real_block_call
os.remove(STATE .. "/w.pid")

-- Last: in Rex's Lua, an error caught by pcall detaches every open upvalue
-- on the stack, so after it this chunk no longer sees what closures (eq,
-- the stubs) write. Record this one by hand.
-- The tally counts out, a table, for the same reason: a caught error
-- earlier on (the bracketed-paste refusal) would leave a counter stale.
if M.claude_pane(pane("raise")) ~= true then out[#out + 1] = "FAIL claude: process raises" end
-- setup refuses a debounce that isn't a number of seconds
for _, bad in ipairs({ -1, "0.3", 0 / 0, math.huge }) do
  if pcall(M.setup, { watch = false, debounce = bad }) then
    out[#out + 1] = "FAIL setup accepts debounce " .. tostring(bad)
  end
end
if not pcall(M.setup, { watch = false, debounce = 0 }) then out[#out + 1] = "FAIL setup refuses debounce 0" end
-- setup checks watch
for _, bad in ipairs({ "often", 1, "Record", "Ask" }) do
  if pcall(M.setup, { watch = bad }) then out[#out + 1] = "FAIL setup accepts watch " .. tostring(bad) end
end
local ok_w, err_w = pcall(M.setup, { watch = "often" })
if ok_w or not tostring(err_w):find("watch must be true or false", 1, true) then
  out[#out + 1] = "FAIL watch error names the allowed values: " .. tostring(err_w)
end
-- Windows: Run expands a %NAME% pair, and cmd can't see an escaped quote
if pcall(M.win_cmdline, { "%PATH%" }) then out[#out + 1] = "FAIL cmdline: a % pair is refused" end
if pcall(M.platforms.windows.exec, { 'a"b' }) then out[#out + 1] = "FAIL win exec: a quote can't go through cmd" end
-- the host's annotate_run starts only annotate's own actions
do
  local started = 0
  local saved_start = rex.exec.start
  rex.exec.start = function() started = started + 1; return {} end
  if pcall(invoke, "annotate_run", { action = "leaf_open" }) then out[#out + 1] = "FAIL run: only annotate's actions" end
  rex.exec.start = saved_start
  if started ~= 0 then out[#out + 1] = "FAIL run: refused starts nothing" end
end
-- a host that can't be reached, or has no annotate_run: an error, not silence
do
  local saved_server, saved_servers = rex.server, rex.servers
  rex.servers = function() return { "mini" } end
  rex.server = function() return { call = function() return nil, 'no action "annotate_run"' end } end
  local ok, why = pcall(invoke, "annotate_review", {}, { server = "mini", session_id = "s1", block_id = "b1" })
  rex.server, rex.servers = saved_server, saved_servers
  if ok then out[#out + 1] = "FAIL remote failure: raises" end
  if not tostring(why):find("didn't start on mini", 1, true) then out[#out + 1] = "FAIL remote failure: says so: " .. tostring(why) end
end
reset()
local failed = #out
out[#out + 1] = failed == 0 and "all passed" or (failed .. " failed")
return table.concat(out, "\n")
