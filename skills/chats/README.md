# chats

- Maintainer: the terminal plugin maintainers
- Submitted: 2026-11-30

Lists the Claude Code and Codex chats open in Warp tabs now and the ones due
back since Warp last closed, reopens them in new tabs of the running Warp
window, and starts a new chat in a project or folder (`open`), leaving the
current chat as it is. It reads the agent menu's open-chat record through the
plugin's own agent-menu scripts and reopens chats with the same self-deleting
tab configs the menu's automatic restore uses. `open` starts the new chat with
the calling chat's harness, agent-menu entry and mode, through the
`new-warp-chat` launcher on Windows and restore-open's tab config writer on
macOS and Linux, and stops when a chat is already open in that folder unless
told `--anyway`. One script in two shells: `scripts/chats.ps1` (Windows
PowerShell 5.1) and `scripts/chats.sh` (macOS, Linux).

## Prerequisites

Warp installed and running, and the agent menu set up with its open-chat record
(`agent-menu` skill). Run `tests/test-chats.ps1` (Windows PowerShell 5.1) and
`tests/test-chats.sh` (bash) after any change to the scripts, to the
agent-menu scripts they load, or to `new-warp-chat.ps1`, which `open` calls.
