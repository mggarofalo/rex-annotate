# rex-annotate

[![Demo: annotating a Claude Code reply in Rex](https://cap.so/api/video/og?videoId=ypt4jsdpmk0m7t9&)](https://cap.so/s/ypt4jsdpmk0m7t9)

Annotate terminal output in [Rex](https://www.superlogical.com/rex), then hand all your notes to a coding agent at once.

Agents ask several things at once and bury decisions in long replies. With rex-annotate you answer each one in place: select the sentence, and a prompt asks `y | n | ? | …`: **yes**, **no**, **explain this to me**, or your own note. Then send every answer back in a single paste.

Say your agent replies:

```
⏺ I found three ways to fix the flaky login test:
  1. Retry the request up to 3 times.
  2. Mock the auth server in the test.
  3. Increase the timeout from 5s to 30s.
  I'd go with option 2. I also bumped axios to 1.8.0 while I was in there.
  Should I update the other 12 tests that use the same pattern?
```

You select four sentences and answer each one. `cmd+shift+enter` pastes this into the agent's prompt:

```
Annotations on the output above:

1. > Mock the auth server in the test.
   yes

2. > I also bumped axios to 1.8.0 while I was in there.
   no — revert that, keep this change to the test fix

3. > Increase the timeout from 5s to 30s.
   explain this to me

4. > Should I update the other 12 tests that use the same pattern?
   yes, but in a separate PR
```

## Install

```sh
curl -o ~/.config/rex/annotate.lua https://raw.githubusercontent.com/alecharmon/rex-annotate/main/annotate.lua
echo 'require("annotate").setup()' >> ~/.config/rex/init.lua
rex config reload
```

## Use

| Key | Action |
| --- | --- |
| `cmd+shift+m` | Turn the prompt on selection off or on |
| `cmd+shift+a` | Annotate the copied text |
| `cmd+shift+enter` | Paste all annotations into the focused pane |
| `cmd+shift+c` | Copy all annotations to the clipboard |
| `cmd+shift+r` | Review the list, untick any to drop |

**Select to annotate:** select text in any pane, and a prompt opens as soon as you let go. It offers four rows:

| Row | Note |
| --- | --- |
| `y  yes` | yes |
| `n  no` | no |
| `?  explain this to me` | explain this to me |
| `…  note` | asks for your own words |

Pick a row, type just its key (`y`, `n`, `?`) and press Enter, or type any note straight into the field. Escape skips the selection: the text is still copied, and nothing is noted. If the selection holds `⎿`, or `│` without a table's other rules, it likely crossed a pane border or a tool row's gutter, so the prompt is marked ⚠ and offers **✎ edit the quote** first.

This is on from the moment your config loads. `cmd+shift+m` turns it off, and again on. With it off, copy some text with `cmd+c`, then press `cmd+shift+a`.

There is no side pane while you annotate. `cmd+shift+r` lists the notes so far, to review or drop some.

When you're done, press `cmd+shift+enter` in the agent's pane. The text is pasted but not sent, so you can edit it first. Pasting or copying empties the list.

Every action is also in the command palette, under **Annotate**.

Selections inside programs that handle the mouse themselves, such as Claude Code or vim, are picked up through their clipboard copy (OSC 52). Claude Code copies a selection when you let go, unless auto-copy is off in its `/config`. Any OSC 52 copy opens the prompt too, such as an app's own copy button.

## Configure

Every key and every canned response can be changed. A response is a string, or `{ key = "y", note = "yes" }` to give it a key. The `…  note` row is always there. Set a key to `false` to leave it unbound. For example, to answer code reviews faster and drop the copy key:

```lua
require("annotate").setup{
  keys = { mode = "alt+cmd+a", copy = false },
  verdicts = { { key = "g", note = "looks good" }, "change this", "explain this to me", "out of scope" },
}
```

The defaults:

```lua
require("annotate").setup{
  keys = {
    mode = "cmd+shift+m",
    add = "cmd+shift+a",
    paste = "cmd+shift+enter",
    copy = "cmd+shift+c",
    review = "cmd+shift+r",
  },
  verdicts = {
    { key = "y", note = "yes" },
    { key = "n", note = "no" },
    { key = "?", note = "explain this to me" },
  },
  watch = true, -- prompt on every selection; false: copy, then cmd+shift+a
  rex = nil, -- path to the rex binary, if it isn't found on its own
}
```

Pending annotations are kept in `$XDG_STATE_HOME/rex-annotate.json` (default `~/.local/state`), so they survive `rex config reload`. Agents can read that file too.

Scripts can add annotations without the prompt:

```sh
rex do annotate_add quote="tests passed" note="yes"
```

## How it works

Config actions can't hear Rex events, so loading the config starts a small `rex do --all` watcher on the machine running your config. It hears every session, and on each selection (`selection_copied`) or program copy (`clipboard_written`) it runs `annotate_add` with the text. It writes its process ID to `$XDG_STATE_HOME/rex-annotate-watch.pid`, and stops when that file is removed or names another process. A config load starts one only when none is running, so `rex config reload` and `rex config check` leave the running one alone; `cmd+shift+m` twice restarts it, which picks up a changed watcher.

## Limits

- The prompt opens in the command palette, not next to the selection, and as a list rather than a row of buttons. Rex can't place prompts anywhere else or draw buttons.
- Every connected Rex app shows the prompt; answer it on any one.
- Selections made while a prompt is open wait their turn, each with its own prompt.
- Annotated text isn't highlighted in the terminal. Rex has no API for that.
- `cmd+shift+a` reads the clipboard with `pbpaste`, `wl-paste` or `xclip` on the machine running the Rex server.

## License

MIT
