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

-- typed grammar
reset()
add("q1", "b1", { text = "n revert that, not what I meant" })
eq("typed n", last_note().note, "no — revert that, not what I meant")
add("q2", "b1", { text = "c drop the events" })
eq("typed c", last_note().note, "change this: drop the events")
add("q3", "b1", { text = "? why skip specs" })
eq("typed ?", last_note().note, "explain this to me — why skip specs")
add("q4", "b1", { text = "y" })
eq("typed bare y", last_note().note, "yes")
add("q5", "b1", { text = "i jamb repair was front-left" })
eq("typed i", last_note().note, "context: jamb repair was front-left")
add("q6", "b1", { text = "I think we should wait" })
eq("capital I stays free", last_note().note, "I think we should wait")
add("q7", "b1", { text = "yesterday's run" })
eq("key prefix without space stays free", last_note().note, "yesterday's run")
add("q8", "b1", { text = "… my own words" })
eq("typed … text", last_note().note, "my own words")
add("q9", "b1", { text = "…" }, "from the field")
eq("typed … alone opens the field", last_note().note, "from the field")
add("q10", "b1", { text = "" }, { text = "?" })
eq("empty typed text asks again", last_note().note, "explain this to me")
eq("asked twice", #asked, 2)

-- clicks
reset()
add("c1", "b1", "v1")
eq("click y saves", last_note().note, "yes"); eq("click y no field", #asked, 1)
add("c2", "b1", "v2")
eq("click ? saves", last_note().note, "explain this to me"); eq("click ? no field", #asked, 1)
add("c3", "b1", "v3", "revert that")
eq("click n + text", last_note().note, "no — revert that")
eq("n field placeholder", asked[2].placeholder, "what's actually true / what you meant")
add("c4", "b1", "v4", "")
eq("click c, empty Enter: bare", last_note().note, "change this:")
add("c5", "b1", "v5", "the deploy is Friday")
eq("click i + text", last_note().note, "context: the deploy is Friday")
add("c6", "b1", "note", "free words")
eq("click … note", last_note().note, "free words")

-- escape in a field goes back to the picker
reset()
add("e1", "b1", "v3", NIL, "v1")
eq("escape n field -> picker -> y", last_note().note, "yes"); eq("escape: picker shown again", asked[3].items ~= nil, true)
add("e2", "b1", "note", NIL, "note", "", { text = "y ok" })
eq("escape/empty note field -> picker", last_note().note, "yes — ok")
add("e3", "b1", "edit", NIL, "v2")
eq("escape edit keeps quote", last_note().quote, "e3")
eq("picker escape cancels", (function() add("e4", "b1", NIL); return #state().notes end)(), 3)

-- picker shape: rows, count, quote last, flagged
reset()
add("one", "b1", "v1")
add("two", "b1", "v1")
local long = string.rep("word ", 60)
add(long, "b1", NIL)
local p = asked[1]
eq("title count", p.title, "Annotate · 2 noted")
eq("first row", p.items[1].title, "y  yes, do it")
eq("row order", p.items[2].title .. "|" .. p.items[3].title .. "|" .. p.items[4].title .. "|" .. p.items[5].title,
  "?  explain / why?|n  no, that's wrong|c  change this|i  context / FYI")
eq("subtitle teaches", p.items[3].subtitle, "or type: n what's actually true / what you meant")
eq("note row", p.items[6].title, "…  note")
eq("quote row last", p.items[7].id, "edit")
eq("quote row clipped", #p.items[7].title < 200 and p.items[7].title:sub(-6) == "…”", true)
add("⎿ gutter quote", "b1", "edit", "fixed quote", "v1")
eq("flagged title", asked[1].title, "Annotate ⚠ · 2 noted")
eq("flagged: edit row last", asked[1].items[#asked[1].items].id, "edit")
eq("flagged subtitle", asked[1].items[7].subtitle:sub(1, 3), "⚠")
eq("edited quote saved", last_note().quote, "fixed quote")
eq("first prompt: no count", (function() reset(); add("x", "b1", "v1"); return asked[1].title end)(), "Annotate")

-- metadata and replace
reset()
add("same", "b1", "v1")
local n = last_note()
eq("block_id", n.block_id, "b1"); eq("session_id", n.session_id, "s1")
eq("timestamp", n.at:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$") ~= nil, true)
add("other", "b1", "v1")
add("same", "b1", "v3", "changed my mind")
eq("replace keeps count", #state().notes, 2)
eq("replace in place", state().notes[1].note, "no — changed my mind")
add("same", "b2", "v1")
eq("other block adds", #state().notes, 3)
answers, asked = { "v1" }, {}
rex.invoke("annotate_add", { quote = "same" })
answers, asked = { "v1" }, {}
rex.invoke("annotate_add", { quote = "same" })
eq("no block: never replaces", #state().notes, 5)

-- paste, copy, drop, undo
reset()
add("a", "b1", "v1"); add("b", "b1", "v2")
pasted = {}
rex.invoke("annotate_paste", {})
eq("paste sent", #pasted, 1)
eq("paste starts with a blank line", pasted[1].p.event.payload.text:sub(1, 34), "\n\nAnnotations on the output above:")
eq("paste empties", #state().notes, 0)
eq("paste keeps last", #state().last, 2)
add("c", "b1", "v1")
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
add("new", "b1", "v1")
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
