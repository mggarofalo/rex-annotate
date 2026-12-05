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

-- prompts answer from a queue; paste and binds are recorded
local answers, asked, pasted = {}, {}, {}
local NIL = {}
local function answer()
  local a = table.remove(answers, 1)
  if a == NIL then return nil end
  return a
end
rex.ui.pick = function(t) asked[#asked + 1] = t; return answer() end
rex.ui.input = function(t) asked[#asked + 1] = t; return answer() end
rex.bind = function() end
rex.call = function(method, p) pasted[#pasted + 1] = { method = method, p = p }; return {} end
-- pane titles: b1 has one, others are untitled
local titles = { b1 = "agent pane" }
rex.block.call = function(_, method, p)
  if method == "title" then return { title = titles[p.block_id] or "" } end
end

local M = dofile("annotate.lua")
M.setup{ watch = false }

local function state()
  local f = io.open(STATE .. "/rex-annotate.json")
  if not f then return { notes = {}, last = {} } end
  local s = rex.json.decode(f:read("*a")); f:close()
  return s
end
local function reset() os.remove(STATE .. "/rex-annotate.json") end
local function add(quote, block, ...)
  answers, asked = { ... }, {}
  return rex.invoke("annotate_add", { quote = quote, session_id = "s1", block_id = block })
end
local function last_note() local n = state().notes; return n[#n] end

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

-- every type opens a field; Enter alone saves the bare type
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
add("c4", "b1", "v4", "")
eq("c bare", last_note().note, "change this:")
add("c5", "b1", "v5", "the deploy is Friday")
eq("i + text", last_note().note, "context: the deploy is Friday")

-- escape in a field goes back to the picker
reset()
add("e1", "b1", "v3", NIL, "v1", "")
eq("escape n field -> picker -> y", last_note().note, "yes"); eq("escape: picker shown again", asked[3].items ~= nil, true)
add("e2", "b1", "v4", NIL, { text = "ok" })
eq("escape field -> picker -> typed note", last_note().note, "ok")
add("⎿ e3", "b1", "edit", NIL, "v2", "")
eq("escape edit keeps quote", last_note().quote, "⎿ e3")
eq("picker escape cancels", (function() add("e4", "b1", NIL); return #state().notes end)(), 3)

-- picker shape: the five types and nothing else; the quote in the title
reset()
add("x", "b1", "v1", "")
eq("first prompt: quote, no count", asked[1].title, "“x”")
eq("placeholder", asked[1].placeholder, "pick a response, or type a note")
add("two", "b1", "v1", "")
local long = string.rep("word ", 60)
add(long, "b1", NIL)
local p = asked[1]
eq("title: clipped quote and count", p.title:find("…” · 2 noted", 1, true) ~= nil, true)
eq("five rows only", #p.items, 5)
local titles_seen = {}
for i, it in ipairs(p.items) do titles_seen[i] = it.title end
eq("row titles", table.concat(titles_seen, "|"),
  "yes, do it|explain / why?|no, that's wrong|change this|context / FYI")
eq("subtitle is the hint", p.items[3].subtitle, "what's actually true / what you meant")
add("⎿ gutter quote", "b1", "edit", "fixed quote", "v1", "")
eq("flagged title", asked[1].title, "⚠ “⎿ gutter quote” · 2 noted")
eq("flagged: edit row last", asked[1].items[6].id .. "|" .. asked[1].items[6].title, "edit|edit the quote")
eq("flagged: nothing after edit", asked[1].items[7], nil)
eq("edited quote saved", last_note().quote, "fixed quote")
eq("edited quote: no edit row", asked[3].items[6], nil)

-- the hub after a save
reset()
add("h1", "b1", "v3", "revert that")
local h = asked[3]
eq("hub title", h.title, "Saved: no — revert that · 1 noted")
eq("hub rows: review first, Enter is safe", h.items[1].id .. "|" .. h.items[2].id .. "|" .. h.items[3].id, "review|paste|undo")
eq("hub row titles", h.items[1].title .. "|" .. h.items[2].title .. "|" .. h.items[3].title,
  "review 1 note|paste 1 note into “agent pane”|undo")
eq("hub: three rows", h.items[4], nil)
eq("hub undo says what", h.items[3].subtitle:sub(1, 19), "take this note back")
add("h1", "b1", "v1", "")
eq("hub after replace", asked[3].title, "Replaced: yes · 1 noted")
eq("hub undo after replace", asked[3].items[3].subtitle:sub(1, 25), "put back the earlier note")
reset(); add("h2", "b9", "v1", "")
eq("hub: untitled pane", asked[3].items[2].title, "paste 1 note into this pane")
answers, asked = { "v1", "" , NIL }, {}
rex.invoke("annotate_add", { quote = "no block" })
eq("hub: no source block, no paste row", asked[3].items[2].id, "undo")
-- paste from the hub goes to the source block, blank line first, undoable
reset()
add("p1", "b1", "v1", "")
pasted = {}
add("p2", "b2", "v2", "", "paste")
eq("hub paste sent", #pasted, 1)
eq("hub paste targets the source block", pasted[1].p.block_id .. "|" .. pasted[1].p.session_id, "b2|s1")
eq("hub paste: blank line", pasted[1].p.event.payload.text:sub(1, 34), "\n\nAnnotations on the output above:")
eq("hub paste empties", #state().notes, 0)
eq("hub paste closes", #asked, 3)
rex.invoke("annotate_undo", {})
eq("hub paste undoable", #state().notes, 2)
-- review from the hub comes back to the hub
reset()
add("r1", "b1", "v1", ""); add("r2", "b1", "v1", "", "review", { "1" })
eq("hub review dropped", #state().notes, 1)
eq("hub again after review", asked[5].title, "Saved: yes · 1 noted")
eq("hub: no undo once dropped", asked[5].items[#asked[5].items].id, "paste")
-- dropping everything, this note too, leaves no next step: the hub closes
reset()
add("r3", "b1", "v1", "", "review", {})
eq("hub closes when nothing is left", #asked, 4)
-- undo from the hub takes the save back and asks again
reset()
add("u1", "b1", "v1", "", "undo", "v3", "meant no")
eq("hub undo -> answer again", last_note().note, "no — meant no")
eq("hub undo: one note", #state().notes, 1)
add("u1", "b1", "v2", "", "undo", NIL)
eq("hub undo of a replace puts the earlier note back", last_note().note, "no — meant no")
eq("hub undo of a replace: one note", #state().notes, 1)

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
rex.invoke("annotate_add", { quote = "same" })
answers, asked = { "v1", "" }, {}
rex.invoke("annotate_add", { quote = "same" })
eq("no block: never replaces", #state().notes, 5)
answers, asked = {}, {}
local r = rex.invoke("annotate_add", { quote = "scripted", note = "yes", block_id = "b1" })
eq("note arg: no prompt", #asked, 0)
eq("note arg: count", r and r.count, 6)

-- paste, copy, drop, undo
reset()
add("a", "b1", "v1", ""); add("b", "b1", "v2", "")
pasted = {}
rex.invoke("annotate_paste", {})
eq("paste sent", #pasted, 1)
eq("paste starts with a blank line", pasted[1].p.event.payload.text:sub(1, 34), "\n\nAnnotations on the output above:")
eq("paste empties", #state().notes, 0)
eq("paste keeps last", #state().last, 2)
add("c", "b1", "v1", "")
rex.invoke("annotate_undo", {})
eq("undo restores", #state().notes, 3)
eq("undo order", state().notes[1].quote .. state().notes[2].quote .. state().notes[3].quote, "abc")
eq("undo clears last", #state().last, 0)
eq("second undo is a no-op", rex.invoke("annotate_undo", {}), nil)
-- review drop is undoable
answers = { { "1", "3" } }
rex.invoke("annotate_review", {})
eq("review kept", #state().notes, 2)
eq("review dropped -> last", state().last[1].quote, "b")
rex.invoke("annotate_undo", {})
eq("undo drop", #state().notes, 3)
-- undo after a re-note keeps the newer note
rex.invoke("annotate_paste", {})
add("a", "b1", "v3", "newer")
rex.invoke("annotate_undo", {})
local by_quote = {}
for _, it in ipairs(state().notes) do by_quote[it.quote] = it.note end
eq("undo: newer note on the same quote wins", by_quote.a, "no — newer")
eq("undo: no duplicate", #state().notes, 3)

-- an older bare-array state file still loads
local f = io.open(STATE .. "/rex-annotate.json", "w"); f:write('[{"quote":"old","note":"yes"}]'); f:close()
add("new", "b1", "v1", "")
eq("legacy array migrates", #state().notes, 2)

-- the watcher passes the selection's block and session
local src = io.open("annotate.lua"):read("*a")
local w = src:match("local WATCHER = %[==%[\n(.-)%]==%]"):format(STATE .. "/w.pid", "/fake/rex")
local handlers, execs = {}, {}
local real_on, real_every, real_exec = rex.on, rex.every, rex.exec
rex.on = function(name, fn) handlers[name] = fn end
rex.every = function() end
rex.exec = function(argv, o)
  if argv[1] == "/fake/rex" then execs[#execs + 1] = argv; return { ok = true } end
  return real_exec(argv, o)
end
assert((loadstring or load)(w))()
handlers["terminal.clipboard_written"]({ session_id = "S", block_id = "B" }, { text = "hello there" })
rex.on, rex.every, rex.exec = real_on, real_every, real_exec
os.remove(STATE .. "/w.pid")
eq("watcher calls annotate_add", execs[1] and table.concat(execs[1], " "),
  "/fake/rex do annotate_add quote=hello there session_id=S block_id=B")

reset()
out[#out + 1] = fails == 0 and "all passed" or (fails .. " failed")
return table.concat(out, "\n")
