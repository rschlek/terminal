# agent-menu

- Maintainer: the terminal plugin maintainers
- Submitted: 2026-10-02

Sets up one standing Warp tab per agent CLI (`claude`, `codex`) that opens a
small menu: a fresh session in the home folder, a resume list (for Claude
Code, past chats from every folder, reopened in the folder they started in or
in another project), or a fresh or resumed session in a project under the
user's projects root. Each agent's launch lines live in one per-user config file
(`agents.yaml`), which the `new-warp-chat` launcher also reads, so a flag or
model change is one edit. The installed menu refreshes its own scripts when
the plugin it came from is updated. When Warp starts fresh, the first menu tab
reopens the chats that were open when it last closed (`scripts/restore-open.ps1`,
`scripts/restore-open.sh`): each due chat after the first in a new tab through
a self-deleting tab config, then the tab becomes the first chat itself. Warp's
startup window is a plain shell that never runs the menu, so this happens in the
first tab opened with + or Ctrl+T.

## Open-chat record

`scripts/restore-record.ps1` (Windows) and `scripts/restore-record.sh` (macOS,
Linux) keep a record of the chats open in Warp tabs, so a later restore can
reopen them. Claude Code runs the script from its SessionStart and SessionEnd
hooks. Each chat gets one small JSON file in `open-chats/` inside the
agent-menu folder, named by its session id: the folder, the agent-menu entry
it was opened from, when it first and last started, the chat and Warp process
ids, and when and why it ended. Chats outside Warp, chats started from inside
another chat, and print sessions are not recorded. The record holds no
secrets: no prompts, no transcript text, no keys. Setup installs the script
next to the menu; registering the hooks comes with setup in a later release.
`scripts/restore-due.ps1` and `scripts/restore-due.sh` read the record and pick
the chats due back when Warp starts fresh, in the order they were first opened.
The menu's Resume list reads it too, to mark chats still running in another
tab "(open)".

## Prerequisites

Warp installed. Windows: Windows PowerShell 5.1 with an execution policy that
allows local scripts. macOS and Linux: bash 3.2 or later as the menu's
interpreter, and bash or zsh as the tab's shell. Run
`tests/test-agent-menu.ps1` (Windows PowerShell 5.1) and
`tests/test-agent-menu.sh` (bash) after any change to the scripts, and
`tests/test-restore-record.ps1` and `tests/test-restore-record.sh` after a
change to the record scripts, and `tests/test-restore-due.ps1` and
`tests/test-restore-due.sh` after a change to the selector.
