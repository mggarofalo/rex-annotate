# rex-annotate

[![Demo: annotating a Claude Code reply in Rex](https://cap.so/api/video/og?videoId=ypt4jsdpmk0m7t9&)](https://cap.so/s/ypt4jsdpmk0m7t9)

Annotate terminal output in [Rex](https://www.superlogical.com/rex), then hand all your notes to a coding agent at once.

Agents ask several things at once and bury decisions in long replies. With rex-annotate you answer each one in place: select the sentence, press `cmd+shift+a`, and a prompt asks how you answer it: **yes**, **explain**, **no**, **change this**, **context**, or your own note, each with room for a few words more. Then send every answer back in a single paste.

Say your agent replies:

```
⏺ I found three ways to fix the flaky login test:
  1. Retry the request up to 3 times.
  2. Mock the auth server in the test.
  3. Increase the timeout from 5s to 30s.
  I'd go with option 2. I also bumped axios to 1.8.0 while I was in there.
  Should I update the other 12 tests that use the same pattern?
```

You select four sentences and answer each one. `alt+shift+cmd+a` pastes this into the agent's prompt:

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
| `cmd+shift+a` | Annotate the last selection |
| `alt+shift+cmd+a` | Paste this pane's notes into it |
| (palette) | **Annotate: Copy Notes** copies this pane's notes to the clipboard (unbound: `cmd+shift+c` is Rex's copy mode) |
| `cmd+shift+r` | **Annotate: Review Notes**: paste, copy, restore or clear this pane's notes, or pick one to edit, retype or delete |
| (palette) | **Annotate: Restore Notes** brings back what the last paste, copy, clear or deletes in review took |

On Windows the keys use `ctrl` where macOS uses `cmd` (in Rex's keys, `cmd` is the Windows key there): `ctrl+shift+a` adds, `ctrl+alt+shift+a` pastes and `ctrl+shift+r` reviews. `ctrl+shift+a` is the Rex Windows client's own select-all key, which annotate takes over; bind `add` elsewhere to keep it. See [Windows](#windows).

Notes belong to the pane you selected them in. The count, review, paste and copy cover that pane's notes only, so answers to one agent never land in another's prompt. Closing a pane drops its notes for good; a conversation resumed in a new pane starts with none.

**Select, then annotate:** selecting text opens nothing, so copying text to paste somewhere else works as it would without rex-annotate. Each selection is recorded for its pane a moment after you let go (0.3 s, so a double or triple click records the word or line it ends on, not each click). In a Claude Code pane running the annotate mod (a Claude Code status-line mod, not part of this repo), the status line shows `✎ “<start of the selection>” · ⇧⌘A` for about 10 seconds; ignore it and it goes away.

To answer the selection, press `cmd+shift+a`. It opens the prompt for the focused pane's last selection, even if you have copied something else since; the clipboard is not read or changed. If the focused pane has no selection recorded, it takes the newest one from any pane, and the quote row says where it came from (`from “build” · 3 min ago · skip: save nothing`). With nothing recorded, it falls back to the text on the clipboard of the machine you pressed it on. With nothing there either, a one-row notice says there's nothing to annotate (Enter or Escape closes it), rather than the key doing nothing. Saving a note ends that selection's record; Escape keeps it, so you can come back to it.

The prompt's title counts this pane's notes so far (`Annotate · 3 noted here`). Its first row is the quote you're answering (`“Mock the auth server…”`, subtitle `skip: save nothing`): the palette always highlights the first row, so a stray Enter lands there and saves nothing. The five responses follow:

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
| `review 3 notes` | opens review for that pane; then back here, unless you paste or copy from it |
| `paste 3 notes into “<pane>”` | pastes them into the pane you selected from |
| `take back` | takes this note back and asks about the same quote again |

Escape closes it, to keep annotating. Review comes first because Enter picks the first row, and review's own first row only closes it, so two stray Enters after a save paste nothing.

Selecting new text while a prompt is open records it; the open prompt stays as it is.

Selecting the same text in the same pane again replaces your earlier answer, so you can change your mind.

There is no side pane while you annotate. `cmd+shift+r` opens review, the one place for this pane's notes. With no notes in the pane and nothing to restore, it shows a one-row notice saying so instead. Its title counts them (`Review · 3 notes`), and its rows are, in order:

| Row | Does |
| --- | --- |
| `“<pane>”` (`close · or pick below`) | closes review; it's first so a stray Enter does nothing |
| `paste 3 notes into “<pane>”` | pastes them, as `alt+shift+cmd+a` does, and closes review |
| `copy 3 notes` | copies them, as Annotate: Copy Notes does, and closes review |
| `restore 2 notes` | when something can be restored: brings it back, as Annotate: Restore Notes does |
| `clear 3 notes` | takes all of them off the list; restore brings them back |
| one row per note | the note, with its quote below: opens `edit the note`, `change type` and `delete` |

`edit the note` opens the note's text to rewrite; it keeps its quote and its place. `change type` lists the responses and opens the chosen one's field holding the words you added before, so `no — revert that` changed to `change this` becomes `change this: revert that`; a note you typed yourself keeps all its words as the added text. `delete` takes the note off; the notes you delete in one visit come back together with Restore Notes. Every row but paste and copy brings the list back with the change, and Escape anywhere goes back one step. Edits can't be restored.

When you're done, pick the paste row after a save, or press `alt+shift+cmd+a` in the agent's pane. The text is pasted after a blank line, but not sent, so you can edit it first. Paste first checks that the pane's program has bracketed paste on (Claude Code and most shells do); without it each line would be sent as typed, so it pastes nothing and says why. Pasting or copying takes that pane's notes off the list; **Annotate: Restore Notes** in the palette, or review's restore row, brings them back, and also undoes a clear or the deletes in review. The pasted text stays where it was pasted.

Every action is also in the command palette, under **Annotate**.

Selections inside Claude Code, which handles the mouse itself, are picked up through its clipboard copy (OSC 52): it copies a selection when you let go, unless auto-copy is off in its `/config`. A program's copy counts as a selection only when the pane is running Claude Code in the foreground: its process is `claude`, or it reported a `claude-code` status to Rex. A vim yank or another app's copy button is not recorded. Claude Code's own `/copy` counts, because nothing tells it apart from a selection. If Rex can't say what the pane runs, the copy counts rather than lose a selection. Rex's own mouse selection counts in every pane, shells included.

## Configure

Every key and every canned response can be changed. A response is a string, or a table: `note` (what it saves), `label` (the row's words, default the note), `placeholder` (the hint in the field for added words) and `required` (true: the field needs words). Typing your own note always works. Set a key to `false` to leave it unbound. For example, to answer code reviews faster and bind undo:

```lua
require("annotate").setup{
  keys = { add = "alt+cmd+a", undo = "alt+cmd+z" },
  verdicts = { { label = "looks good", note = "lgtm" }, "change this", "explain this to me", "out of scope" },
}
```

The defaults (macOS; on Windows the keys are `ctrl+shift+a`, `ctrl+alt+shift+a` and `ctrl+shift+r`):

```lua
require("annotate").setup{
  keys = {
    add = "cmd+shift+a",
    paste = "alt+shift+cmd+a",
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
  watch = true, -- true: record selections for the add key; false: no watcher, so the add key reads the clipboard
  debounce = 0.3, -- seconds a selection must stay the latest before it counts
  rex = nil, -- path to the rex binary, if it isn't found on its own
}
```

Pending annotations are kept in `$XDG_STATE_HOME/rex-annotate.json` (default `~/.local/state`), so they survive `rex config reload`. Agents can read that file too: `notes` holds each note's `quote`, `note`, the `session_id` and `block_id` it came from, and the time (`at`); `last` holds what the last paste, copy, clear or deletes in review took, for Restore Notes.

Recorded selections are kept in `rex-annotate-last.json` beside it: one entry per pane, keyed by block id, with the selected `text`, its `session_id` and the time (`at`, seconds since the epoch). Selected text can be anything, a password too, so the file is readable only by you (mode 0600), and an entry is ignored and later dropped 10 minutes after it was made. It also ends when you save a note on it, when a newer selection in its pane replaces it, or when its pane closes.

Scripts can add annotations without the prompt:

```sh
rex do annotate_add quote="tests passed" note="yes"
```

A note added without `block_id` belongs to no pane: review and copy in any pane include it, paste leaves it out, and no pane's close drops it. `annotate_paste from=<block id>` pastes another pane's notes into the focused one (the workers plugin uses it).

## How it works

Config actions can't hear Rex events, so loading the config starts a small `rex do --all` watcher on the machine running your config. It hears every session, and on each selection (`selection_copied`) or program copy (`clipboard_written`, from Claude Code panes only: it asks Rex for the pane's foreground process and program status first) it reads the text at once (Rex keeps a large copy only a minute or so). Once no newer selection has come for `debounce` seconds (0.3 by default), it records the latest text for its pane: a triple click copies the word and then the line, and only the line counts. The same text copied twice within a second or two counts once. When Rex reports a pane closed (`block_closed`), the watcher drops that pane's notes and record. If it wasn't running then, the next annotate action drops notes whose session no longer lists their pane; notes whose session can't be found (a destroyed session, or another server's) are kept. Each watcher is started with its own token, which it writes to `$XDG_STATE_HOME/rex-annotate-watch.pid`, and it stops within a couple of seconds once that file is removed or holds another token, recording nothing meanwhile. Every config load (`rex config reload`, `rex config check`, an app starting) starts a new one, which replaces the one running, so an update to the watcher or a changed `debounce` takes effect on the next reload. Setting `watch = false` and reloading removes the file, which stops the running one. The old values `watch = "record"` and `watch = "ask"` (from when there was an ask mode, which opened the prompt on every selection) both mean `true`; `"ask"` also logs a warning.

Keys pressed in a Rex app on another machine run that machine's copy of annotate, with `ctx.server` naming the server the session lives on. The notes, the records and the watcher belong to that host, so every annotate action sends itself there over Rex's own connection, `rex.server(ctx.server)`, and returns. It calls the host's `annotate_run` action (through `client.action`), which starts a detached `rex do <action> -s <session> -b <pane>` on the host and returns at once; that `rex do` opens the prompt and waits for it, with no time limit. The key starts no process on the machine it was pressed on. Any arguments go to the host's `rex do` as JSON on stdin (`--args -`), not on its command line, since they can hold selected text. On macOS and Linux the add key also sends the pressing machine's clipboard along, which the host uses only when it has no selection recorded. A name that `rex.servers()` doesn't list runs where it was pressed, with a warning in the server log. Install the same annotate on both machines; the watcher only needs to run on the one that hosts the sessions. A host whose annotate has no `annotate_run` yet fails the key with an error saying so. `annotate_run` shows in the command palette, but it is only for annotate on other machines, and it starts only annotate's own actions.

## Windows

Rex reads its config from `%APPDATA%\rex\init.lua` on Windows; load annotate there the same way. annotate tells Windows apart by `OS=Windows_NT` and then:

- binds `ctrl` keys instead of `cmd` (above);
- keeps its files in `%USERPROFILE%\.local\state` when `HOME` and `XDG_STATE_HOME` are unset;
- runs every command hidden. Rex's server has no console, so Windows would give each console program it starts a window of its own. annotate starts `wscript.exe`, which has none, on a small launcher it writes to `%TEMP%\rex-annotate-hidden.js`; the launcher runs the command with its window hidden. Input and output go through files in `%TEMP%`, deleted when the command is done;
- makes that folder with `cmd`'s `mkdir`, once per config load, and writes each file through a temp file of its own (the watcher and an action can write at once), which it then renames into place;
- uses Windows PowerShell's `Get-Clipboard` and `Set-Clipboard`, as UTF-8;
- finds `rex` on `PATH` (with `PATHEXT`, as `cmd` does) without running anything, then at `%LOCALAPPDATA%\Superlogical\Rex\rex.com` (the Windows app's command; `rex.exe` beside it is the app) and `%ProgramFiles%\Rex Server\rex.exe` (the server package). It skips the `rex version` check, which would cost a process per key press;
- counts `claude.exe` as Claude Code.

A key pressed with a selection recorded, for a session on this machine, starts no process at all. For a session on another host it starts none on Windows either: it goes over Rex's connection (see [How it works](#how-it-works)) and sends no clipboard, since reading it there costs over a second. The host falls back on its own clipboard. When a key on another machine is forwarded to a Windows host, the host still starts one hidden `rex do` through `wscript.exe`, about a second.

The selection watcher runs there as everywhere: it needs no shell, `ps` or `kill` (see [How it works](#how-it-works)).

## Test

```sh
XDG_STATE_HOME=$(mktemp -d) rex do test/annotate_test.lua
```

Prompts, the paste and the watcher's calls are stubbed, so nothing reaches your Rex apps or clipboard.

## Limits

- The prompt opens in the command palette, not next to the selection, and as a list rather than a row of buttons. Rex can't place prompts anywhere else or draw buttons.
- Every connected Rex app shows the prompt; answer it on any one.
- Annotated text isn't highlighted in the terminal. Rex has no API for that.
- With no selection recorded, the add key reads the clipboard with `pbpaste`, `wl-paste`, `xclip` or, on Windows, PowerShell's `Get-Clipboard` on the machine whose app took the key. Copy Notes writes the clipboard of the machine running the session's Rex server, so from another machine's app it lands on the session's host.
- On Windows, Rex's terminals were refused the clipboard ("Access is denied") in Rex 1.0.2-preview, so the clipboard fallback and Copy Notes may fail there; Copy Notes says why. Selections, notes, review and paste don't use the clipboard.
- The status-line hint names `⇧⌘A` whatever you bind; it appears only in Claude Code panes running the annotate mod.

## License

MIT
