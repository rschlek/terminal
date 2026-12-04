---
name: chats
description: >-
  List the Claude Code and Codex chats open in Warp tabs now and the ones due back
  since Warp last closed, reopen them in new tabs of the running Warp window, and
  start a new chat in a project or folder in a new tab, leaving the current chat as
  it is. Use when the user asks which chats are open, wants back the chats that were
  open before Warp closed, crashed or restarted, wants one past chat reopened in a
  new tab, or wants a new chat started in a project ("list my chats", "which chats
  are open", "restore my chats", "bring back my chats from before the restart",
  "reopen chat <id> in a new tab", "open a new chat in <project>", "start a chat in
  <folder>"). Not for continuing this chat in a fresh context with a handoff prompt
  (breakout), not for resuming a chat in the current tab, and not on terminals other
  than Warp.
---

# Chats

The agent menu keeps an open-chat record: one small file per chat that runs in a
Warp tab, written by the chat's start and end hooks (see the sibling `agent-menu`
skill). This skill reads that record to tell which chats are **open** now and
which are **due** back, reopens chats in **new tabs** of the running Warp
window, and starts new chats there. The chat you run in is never touched, and
nothing runs in its tab.

## Running it

One script in two shells, in this skill's folder. Call it by absolute path (this
skill's folder plus `scripts/...`):

- Windows (Windows PowerShell 5.1), from PowerShell:
  `& "<this skill's folder>\scripts\chats.ps1" <command>`; from a POSIX shell:
  `powershell -NoProfile -ExecutionPolicy Bypass -File "<this skill's folder>/scripts/chats.ps1" <command>`.
- macOS, Linux: `bash "<this skill's folder>/scripts/chats.sh" <command>`.

| Command | What it does |
| --- | --- |
| `list` | One line per chat: the open ones, then the due ones. |
| `restore` | Reopens every due chat that is not open, each in a new tab. |
| `restore <session id>` | Reopens that one chat in a new tab, from any record, a closed one too. |
| `open <folder or project> [<first prompt>]` | Starts a new chat in that folder in a new tab. |
| `help` | Prints the usage. |

`restore` takes `--dry-run` (print what it would open, change nothing); `open`
takes `--anyway` (below); both take, on Windows, `--allow-new-window` (below).
Exit codes: 0 done, 1 refused (the reason is on stderr), 2 bad arguments, 3 (only
`open`) a chat is already open in that folder.

## list

Each line is `<open|due> TAB <harness> TAB <session id> TAB <folder> TAB <title>`,
open chats first, then due ones, each in the order first opened. Notes (no record
yet, not in a Warp tab, nothing found) go to stderr.

- **open**: the chat's process is running now, in any Warp tab. The chat you run
  in is open too; its title starts with `(this chat)`. A chat whose record does
  not show it running, but which a live process resumes by its session id (a
  reopened chat whose record was not updated, or a Codex chat before its first
  prompt), is open too; its title starts with `(record not updated)`.
- **due**: the chat was open when an earlier Warp went away and has not come back
  since, by the same rule the agent menu's automatic restore uses. Due is decided
  against the Warp this runs in, so outside a Warp tab nothing is due.
- **Titles** come from Claude Code's session store, as the menu's Resume list shows
  them. `(no transcript)` means the store has no file for that chat, so a resume
  will likely fail; `(no title)` is a chat of a harness without a title reader
  (Codex).

Show the user the lines as a short table (state, title, folder); keep the session
ids for a follow-up `restore <id>`.

## restore

1. When the user asks for the chats back, run `restore`. When they name one chat,
   run `restore <session id>` with the id from `list`. Use `--dry-run` first when
   the user wants to see the plan.
2. Relay what it printed. Each `reopened` line is a tab it opened, 1.5 s apart, in
   the order the chats were first opened; each `not reopening` line says why a
   chat was left out (open now, its folder is gone, or `agents.yaml` has no resume
   line for its entry).
3. You cannot see the tabs: ask the user what opened.

It refuses a chat that is open now: a Warp tab cannot be focused from a script,
and a second copy would write to the same transcript. Tell the user which tab it
is in (the folder and title from `list`) instead of working around it. The record
is left as it is: the agent menu's restore at the next fresh Warp start tidies it.

## open

When the user wants a new chat in a project or folder, run
`open <folder or project> [<first prompt>]`.

1. The folder is a path, or a project name: a folder directly under the agent
   menu's projects root, as its Project list shows them (exact name, else any
   case). Pass the user's first prompt, if any, as **one quoted argument**.
2. The new chat is a chat of the harness you run in (Claude Code or Codex), with
   your own agent-menu entry and mode, so it starts the way your chat did. It
   opens in a new tab of this Warp window. Relay what it printed: the launch
   line it used and where that came from, then the `opened` line.
3. **A chat already open in that folder stops it** (exit 3): it prints that
   chat's line (state, harness, session id, folder, title) and opens nothing.
   Show the user the open chat (its title and folder) and ask whether they want
   a second chat there. Only on their yes, run the same command again with
   `--anyway`. Never add `--anyway` on your own.
4. A folder or project that does not exist is refused (exit 1) with the reason,
   and with the project names that contain the name given: offer those.
5. You cannot see the tab: ask the user what opened.

## When a tab opens in a new Warp window (Windows)

A `warp://` link starts a new `warp.exe`, which hands the link to the running Warp
only when that Warp holds Warp's single-instance lock. A Warp that started while
the previous one was still closing never gets the lock, and the first link then
starts a second Warp with its own window. Before the first tab, `restore` and
`open` check for that, and for a second Warp program running beside this one, and
refuse if either is found. Tell the user: quit Warp fully, wait until no Warp
process is left, start it again, then run the command again. Opening the tabs
anyway in whatever window they land in is `--allow-new-window`, only when the
user says so. macOS hands a link to
the running app and has no such check. Linux forwards links much like Windows
does; the script does not check there.

How this was worked out, and the exact rules for open and due:
[references/chats-details.md](references/chats-details.md).

## Notes

- Never start or relaunch Warp itself; the tabs open in the Warp that is running.
  If Warp is not running, there is nothing to restore into: say so and stop.
- Never prune or edit the open-chat record or `agents.yaml`.
- A chat comes back through its own `agents.yaml` entry and mode, so a chat
  started as another account comes back as that account.
