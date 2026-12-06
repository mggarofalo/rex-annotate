-- Stubbed tests: no prompt reaches a Rex app and nothing touches the
-- clipboard. Run from the repo root, with a scratch state folder:
--   XDG_STATE_HOME=$(mktemp -d) rex do test/annotate_test.lua
local STATE = assert(os.getenv("XDG_STATE_HOME"), "set XDG_STATE_HOME to a scratch folder")
assert(not STATE:find("/.local/state", 1, true), "use a scratch XDG_STATE_HOME, not the real one")

local fails, out = 0, {}
local function eq(name, got, want)
  if got == want then return end
  fails = fails + 1
  out[#out + 1] = ("FAIL %s\n  got:  %s\n  want: %s"):format(name, tostring(got), tostring(want))
end

-- prompts answer from a queue; pastes, copies and binds are recorded
local answers, asked, pasted, copied = {}, {}, {}, {}
local NIL = {}
local function answer()
  local a = table.remove(answers, 1)
  if a == NIL then return nil end
  return a
end
rex.ui.pick = function(t) asked[#asked + 1] = t; return answer() end
rex.ui.input = function(t) asked[#asked + 1] = t; return answer() end
rex.bind = function() end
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
-- callable, keeping rex.exec.start
rex.exec = setmetatable({ start = real_exec.start }, { __call = function(_, argv, o)
  if argv[1] == "pbcopy" then copied[#copied + 1] = o.stdin; return { ok = true } end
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
add("r1", "b1", "v1", ""); add("r2", "b1", "v1", "", "review", { "1" })
eq("hub review lists this pane", #asked[4].items, 2)
eq("hub review dropped", quotes(state().notes), "other,r1")
eq("hub again after review", asked[5].title, "Saved: yes · 1 noted")
eq("hub: no take back once dropped", asked[5].items[#asked[5].items].id, "paste")
-- dropping everything of this pane, this note too, leaves no next step
reset()
note("stays", "b2")
add("r3", "b1", "v1", "", "review", {})
eq("hub closes when nothing is left", #asked, 4)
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
-- review: one pane
answers, asked = { { "1", "3" } }, {}
from("b1", "annotate_review")
eq("review lists b1 only", #asked[1].items, 3)
eq("review kept", quotes(state().notes), "d,a,c")
eq("review dropped -> last", quotes(state().last), "b")
answers = { NIL }
from("b1", "annotate_review")
eq("review escape changes nothing", quotes(state().notes), "d,a,c")
answers = { { "1", "2" } }
from("b1", "annotate_review")
eq("review dropping nothing keeps last", quotes(state().last), "b")
invoke("annotate_undo", {})
eq("restore drop", quotes(state().notes), "b,d,a,c")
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

-- notes with no pane: review and copy reach them, paste and counts don't
reset()
note("mine", "b1")
invoke("annotate_add", { quote = "loose", note = "yes" })
answers, asked = { NIL }, {}
from("b1", "annotate_review")
eq("review lists notes with no pane", #asked[1].items, 2)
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

-- the watcher: reads the quote, starts annotate_add without waiting, kills
-- the one still asking, and forgets closed panes
local src = io.open("annotate.lua"):read("*a")
local w = src:match("local WATCHER = %[==%[\n(.-)%]==%]"):format(STATE .. "/w.pid", "/fake/rex", "annotate.lua")
local handlers, started, killed = {}, {}, 0
local real_on, real_every, real_start = rex.on, rex.every, rex.exec.start
rex.on = function(name, fn) handlers[name] = fn end
rex.every = function() end
rex.exec.start = function(argv)
  local h = { argv = argv, alive = true }
  function h:running() return self.alive end
  function h:kill() self.alive = false; killed = killed + 1 end
  started[#started + 1] = h
  return h
end
local read_calls = 0
local real_block_call = rex.block.call
rex.block.call = function(t, method, p)
  if method == "clipboard_read" then read_calls = read_calls + 1; return { data = "big copy" } end
  return real_block_call(t, method, p)
end
assert((loadstring or load)(w))()
handlers["terminal.clipboard_written"]({ session_id = "S", block_id = "B" }, { text = "hello there" })
eq("watcher starts annotate_add", started[1] and table.concat(started[1].argv, " "),
  "/fake/rex do -s S annotate_add quote=hello there session_id=S block_id=B")
handlers["terminal.clipboard_written"]({ session_id = "S", block_id = "B" }, { id = "c1" })
eq("watcher reads a large copy at once", read_calls, 1)
eq("newer selection kills the open prompt", killed, 1)
eq("newer selection opens one for the new quote", started[2] and started[2].argv[6], "quote=big copy")
started[2].alive = false
handlers["terminal.clipboard_written"]({ session_id = "S", block_id = "B" }, { text = "third" })
eq("nothing to kill when the last one ended", killed, 1)
reset()
note("w1", "b1"); note("w2", "b2")
handlers["block_closed"]({ session_id = "s1" }, { block_id = "b1" })
eq("watcher: block_closed drops that pane's notes", quotes(state().notes), "w2")
handlers["block_closed"]({ session_id = "s1" }, { block_id = "b1" })
eq("watcher: a second close changes nothing", quotes(state().notes), "w2")
rex.on, rex.every, rex.exec.start, rex.block.call = real_on, real_every, real_start, real_block_call
os.remove(STATE .. "/w.pid")

reset()
out[#out + 1] = fails == 0 and "all passed" or (fails .. " failed")
return table.concat(out, "\n")
