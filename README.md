# rex-annotate

[![Demo: annotating a Claude Code reply in Rex](https://cap.so/api/video/og?videoId=ypt4jsdpmk0m7t9&)](https://cap.so/s/ypt4jsdpmk0m7t9)

Annotate terminal output in [Rex](https://www.superlogical.com/rex), then hand all your notes to a coding agent at once.

Agents ask several things at once and bury decisions in long replies. With rex-annotate you answer each one in place: select the sentence, and a prompt asks how you answer it: **yes**, **explain**, **no**, **change this**, **context**, or your own note, each with room for a few words more. Then send every answer back in a single paste.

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
| (palette) | **Annotate: Copy Notes** copies all annotations to the clipboard (unbound: `cmd+shift+c` is Rex's copy mode) |
| `cmd+shift+r` | Review the list, untick any to drop |
| (palette) | **Annotate: Undo** brings back what the last paste, copy or drop took |

**Select to annotate:** select text in any pane, and a prompt opens as soon as you let go. Its title counts your notes so far (`Annotate · 3 noted`). It offers these rows:

| Row | Note | The field asks for |
| --- | --- | --- |
| `y  yes, do it` | yes | anything to add |
| `?  explain / why?` | explain this to me | what's unclear |
| `n  no, that's wrong` | no | what's actually true |
| `c  change this` | change this: | what to change |
| `i  context / FYI` | context: | what the agent should know |
| `…  note` | your own words | your words |
| `“the quote”` | | the quote, to fix it |

Every type opens a field for a few words more: `no` and `revert that` save `no — revert that`. Enter with nothing typed saves the bare answer, and Escape goes back to the rows. Anything you type into the prompt itself and choose with `Use "…"` is saved as your own note, exactly as typed. Escape in the prompt skips the selection: the text is still copied, and nothing is noted.

After you save, the prompt stays open with your next step. Its title says `Saved · 3 noted`, and its first row shows what you saved. The rows below it:

| Row | Does |
| --- | --- |
| `saved: no — revert that` | closes the prompt, to keep annotating (so does Escape) |
| `paste 3 notes into “<pane>”` | pastes them into the pane you selected from |
| `review 3 notes` | lists them, to drop some; then back here |
| `undo: take this note back` | removes it and asks about the same quote again |

Once you have notes, the paste and review rows also sit at the bottom of the first prompt, so you can paste before answering the selection.

The quote row shows the quote you're answering; pick it to fix the quote. If the selection holds `⎿`, or `│` without a table's other rules, it likely crossed a pane border or a tool row's gutter, so the prompt is marked ⚠ and so is that row.

Selecting the same text in the same pane again replaces your earlier answer, so you can change your mind.

This is on from the moment your config loads. `cmd+shift+m` turns it off, and again on. With it off, copy some text with `cmd+c`, then press `cmd+shift+a`.

There is no side pane while you annotate. `cmd+shift+r` lists the notes so far, to review or drop some.

When you're done, pick the paste row, or press `cmd+shift+enter` in the agent's pane. The text is pasted after a blank line, but not sent, so you can edit it first. Pasting or copying empties the list; **Annotate: Undo** in the palette brings it back, and also undoes a drop in review.

Every action is also in the command palette, under **Annotate**.

Selections inside programs that handle the mouse themselves, such as Claude Code or vim, are picked up through their clipboard copy (OSC 52). Claude Code copies a selection when you let go, unless auto-copy is off in its `/config`. Any OSC 52 copy opens the prompt too, such as an app's own copy button.

## Configure

Every key and every canned response can be changed. A response is a string, or a table: `key` (shown before the row, so typing it finds the row), `note` (what it saves), `label` (the row's words, default the note) and `placeholder` (the hint in the field for added words). The `…  note` row is always there. Set a key to `false` to leave it unbound. For example, to answer code reviews faster and bind undo:

```lua
require("annotate").setup{
  keys = { mode = "alt+cmd+a", undo = "alt+cmd+z" },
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
    copy = false,
    review = "cmd+shift+r",
    undo = false,
  },
  verdicts = {
    { key = "y", label = "yes, do it", note = "yes", placeholder = "and… (optional)" },
    { key = "?", label = "explain / why?", note = "explain this to me", placeholder = "what's unclear, or why do you doubt it?" },
    { key = "n", label = "no, that's wrong", note = "no", placeholder = "what's actually true / what you meant" },
    { key = "c", label = "change this", note = "change this:", placeholder = "change it to… / drop… / prefer…" },
    { key = "i", label = "context / FYI", note = "context:", placeholder = "what the agent should know" },
  },
  watch = true, -- prompt on every selection; false: copy, then cmd+shift+a
  rex = nil, -- path to the rex binary, if it isn't found on its own
}
```

Pending annotations are kept in `$XDG_STATE_HOME/rex-annotate.json` (default `~/.local/state`), so they survive `rex config reload`. Agents can read that file too: `notes` holds each note's `quote`, `note`, the `session_id` and `block_id` it came from, and the time (`at`); `last` holds what the last paste, copy or drop took, for undo.

Scripts can add annotations without the prompt:

```sh
rex do annotate_add quote="tests passed" note="yes"
```

## How it works

Config actions can't hear Rex events, so loading the config starts a small `rex do --all` watcher on the machine running your config. It hears every session, and on each selection (`selection_copied`) or program copy (`clipboard_written`) it runs `annotate_add` with the text. It writes its process ID to `$XDG_STATE_HOME/rex-annotate-watch.pid`, and stops when that file is removed or names another process. A config load starts one only when none is running, so `rex config reload` and `rex config check` leave the running one alone; `cmd+shift+m` twice restarts it, which picks up a changed watcher.

## Test

```sh
XDG_STATE_HOME=$(mktemp -d) rex do test/annotate_test.lua
```

Prompts, the paste and the watcher's calls are stubbed, so nothing reaches your Rex apps or clipboard.

## Limits

- The prompt opens in the command palette, not next to the selection, and as a list rather than a row of buttons. Rex can't place prompts anywhere else or draw buttons.
- Every connected Rex app shows the prompt; answer it on any one.
- Selections made while a prompt is open wait their turn, each with its own prompt.
- Annotated text isn't highlighted in the terminal. Rex has no API for that.
- `cmd+shift+a` reads the clipboard with `pbpaste`, `wl-paste` or `xclip` on the machine running the Rex server.

## License

MIT
