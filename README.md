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
| `cmd+shift+enter` | Paste this pane's notes into it |
| (palette) | **Annotate: Copy Notes** copies this pane's notes to the clipboard (unbound: `cmd+shift+c` is Rex's copy mode) |
| `cmd+shift+r` | Review this pane's notes, untick any to drop |
| (palette) | **Annotate: Restore Notes** brings back what the last paste, copy or drop took |

Notes belong to the pane you selected them in. The count, review, paste and copy cover that pane's notes only, so answers to one agent never land in another's prompt. Closing a pane drops its notes for good; a conversation resumed in a new pane starts with none.

**Select to annotate:** select text in any pane, and a prompt opens as soon as you let go. Its title counts this pane's notes so far (`Annotate · 3 noted here`). Its first row is the quote you're answering (`“Mock the auth server…”`, subtitle `skip: save nothing`): the palette always highlights the first row, so a stray Enter lands there and saves nothing. The five responses follow:

| Row | Note | The field asks for |
| --- | --- | --- |
| `yes, do it` | yes | anything to add |
| `explain / why?` | explain this to me | what's unclear |
| `no, that's wrong` | no | what's actually true |
| `change this` | change this: | what to change |
| `context / FYI` | context: | what the agent should know |

Each response opens a field for a few words more: `no` and `revert that` save `no — revert that`. Enter with nothing typed saves the bare response, except for `change this` and `context / FYI`, which need words: there an empty Enter goes back to the rows. Escape goes back to the rows too. To write your own note instead, type it into the prompt and choose `Use "…"`; it is saved exactly as typed. Escape in the prompt skips the selection: the text is still copied, and nothing is noted.

If the selection holds `⎿`, or `│` without a table's other rules, it likely crossed a pane border or a tool row's gutter. The quote row is then marked ⚠ and a last row, `edit the quote`, lets you fix it.

After you save, a second prompt offers the next step. Its title says what you saved and counts this pane's notes (`Saved: no — revert that · 3 noted`). Its rows:

| Row | Does |
| --- | --- |
| `review 3 notes` | lists them, to drop some; then back here |
| `paste 3 notes into “<pane>”` | pastes them into the pane you selected from |
| `take back` | takes this note back and asks about the same quote again |

Escape closes it, to keep annotating. Review comes first because Enter picks the first row, and review only shows the list, where paste writes into the agent's pane.

Selecting new text while a prompt is open closes that prompt and opens one for the new text. A note you already saved stays saved.

Selecting the same text in the same pane again replaces your earlier answer, so you can change your mind.

This is on from the moment your config loads. `cmd+shift+m` turns it off, and again on. With it off, copy some text with `cmd+c`, then press `cmd+shift+a`.

There is no side pane while you annotate. `cmd+shift+r` lists the notes so far, to review or drop some.

When you're done, pick the paste row after a save, or press `cmd+shift+enter` in the agent's pane. The text is pasted after a blank line, but not sent, so you can edit it first. Paste first checks that the pane's program has bracketed paste on (Claude Code and most shells do); without it each line would be sent as typed, so it pastes nothing and says why. Pasting or copying takes that pane's notes off the list; **Annotate: Restore Notes** in the palette brings them back, and also undoes a drop in review. The pasted text stays where it was pasted.

Every action is also in the command palette, under **Annotate**.

Selections inside programs that handle the mouse themselves, such as Claude Code or vim, are picked up through their clipboard copy (OSC 52). Claude Code copies a selection when you let go, unless auto-copy is off in its `/config`. Any OSC 52 copy opens the prompt too, such as an app's own copy button.

## Configure

Every key and every canned response can be changed. A response is a string, or a table: `note` (what it saves), `label` (the row's words, default the note), `placeholder` (the hint in the field for added words) and `required` (true: the field needs words). Typing your own note always works. Set a key to `false` to leave it unbound. For example, to answer code reviews faster and bind undo:

```lua
require("annotate").setup{
  keys = { mode = "alt+cmd+a", undo = "alt+cmd+z" },
  verdicts = { { label = "looks good", note = "lgtm" }, "change this", "explain this to me", "out of scope" },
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
    { label = "yes, do it", note = "yes", placeholder = "and… (optional)" },
    { label = "explain / why?", note = "explain this to me", placeholder = "what's unclear, or why do you doubt it?" },
    { label = "no, that's wrong", note = "no", placeholder = "what's actually true / what you meant" },
    { label = "change this", note = "change this:", placeholder = "change it to… / drop… / prefer…", required = true },
    { label = "context / FYI", note = "context:", placeholder = "what the agent should know", required = true },
  },
  watch = true, -- prompt on every selection; false: copy, then cmd+shift+a
  rex = nil, -- path to the rex binary, if it isn't found on its own
}
```

Pending annotations are kept in `$XDG_STATE_HOME/rex-annotate.json` (default `~/.local/state`), so they survive `rex config reload`. Agents can read that file too: `notes` holds each note's `quote`, `note`, the `session_id` and `block_id` it came from, and the time (`at`); `last` holds what the last paste, copy or drop took, for Restore Notes.

Scripts can add annotations without the prompt:

```sh
rex do annotate_add quote="tests passed" note="yes"
```

A note added without `block_id` belongs to no pane: review and copy in any pane include it, paste leaves it out, and no pane's close drops it. `annotate_paste from=<block id>` pastes another pane's notes into the focused one (the workers plugin uses it).

## How it works

Config actions can't hear Rex events, so loading the config starts a small `rex do --all` watcher on the machine running your config. It hears every session, and on each selection (`selection_copied`) or program copy (`clipboard_written`) it reads the text at once (Rex keeps a large copy only a minute or so) and starts `annotate_add` with it, without waiting. A newer selection stops the one still asking, and Rex closes a prompt whose action stopped. When Rex reports a pane closed (`block_closed`), the watcher drops that pane's notes. If it wasn't running then, the next annotate action drops notes whose session no longer lists their pane; notes whose session can't be found (a destroyed session, or another server's) are kept. It writes its process ID to `$XDG_STATE_HOME/rex-annotate-watch.pid`, and stops when that file is removed or names another process. A config load starts one only when none is running, so `rex config reload` and `rex config check` leave the running one alone; `cmd+shift+m` twice restarts it, which picks up a changed watcher.

## Test

```sh
XDG_STATE_HOME=$(mktemp -d) rex do test/annotate_test.lua
```

Prompts, the paste and the watcher's calls are stubbed, so nothing reaches your Rex apps or clipboard.

## Limits

- The prompt opens in the command palette, not next to the selection, and as a list rather than a row of buttons. Rex can't place prompts anywhere else or draw buttons.
- Every connected Rex app shows the prompt; answer it on any one.
- Annotated text isn't highlighted in the terminal. Rex has no API for that.
- `cmd+shift+a` reads the clipboard with `pbpaste`, `wl-paste` or `xclip` on the machine running the Rex server.

## License

MIT
