# agent-menu

- Maintainer: the terminal plugin maintainers
- Submitted: 2026-10-02

Sets up one standing Warp tab per agent CLI (`claude`, `codex`) that opens a
small menu: a fresh session in the home folder (or the folder `home_folder`
names in the config), a resume list (for Claude
Code, past chats from every folder, reopened in the folder they started in or
in another project), or a fresh or resumed session in a project under the
user's projects root. Each agent's launch lines live in one per-user config file
(`agents.yaml`), which the `new-warp-chat` launcher also reads, so a flag or
model change is one edit. The installed menu refreshes its own scripts when
the plugin it came from is updated. When Warp starts fresh, the first menu tab
reopens the chats that were open when it last closed (`scripts/restore-open.ps1`,
`scripts/restore-open.sh`): each due chat after the first in a new tab through
a self-deleting tab config, then the tab becomes the first chat itself. When no
running Warp holds Warp's single-instance lock (the Windows mutex, or the bus
name on Linux), the first link would start a second Warp in its own window, so
every chat goes there by link instead and the tab shows the menu. Warp's
startup window is a plain shell that never runs the menu, so this happens in the
first tab opened with + or Ctrl+T.

With `host: tmux` in the config the same bash menu serves a machine reached
over SSH instead of a Warp tab: each chat runs in a tmux session of its own,
the menu lists the ones still running, and it comes back when the user detaches
or a chat ends. Setup then installs only the menu, the chat state helper and the config, so the
open-chat record and the settings changes below are not part of it. The Windows
menu ignores the line.

With `layout: projects` in the config the bash menu's home screen is one list,
the home folder and then every project, and picking a folder shows a new chat
and that folder's past chats. Its sections (an optional status, the recent
chats, the projects) are in color. The Windows menu ignores this line too.
Recent chats holds the open chats of `host: tmux` and the ones closed last. What
an open chat is doing comes from a command the config names
(`chat_state_command`), so the menu itself knows no agent's internals;
`scripts/claude-chat-state.sh` is that command for Claude Code. It reads Claude
Code's own files for running chats, which are not a documented interface, so
check it after a Claude Code update when the marks look wrong.

## Open-chat record

`scripts/restore-record.ps1` (Windows) and `scripts/restore-record.sh` (macOS,
Linux) keep a record of the chats open in Warp tabs, so a later restore can
reopen them. Claude Code and Codex run the script from their SessionStart and
SessionEnd hooks. Each chat gets one small JSON file in `open-chats/` inside the
agent-menu folder, named by its session id: the folder, the agent-menu entry
it was opened from, when it first and last started, the chat and Warp process
ids, and when and why it ended. Chats outside Warp, chats started from inside
another chat, and print sessions are not recorded. The record holds no
secrets: no prompts, no transcript text, no keys. Setup installs the script
next to the menu and registers the hooks (see What setup changes, below).
`scripts/restore-due.ps1` and `scripts/restore-due.sh` read the record and pick
the chats due back when Warp starts fresh, in the order they were first opened.
The menu's Resume list reads it too, to mark chats still running in another
tab "(open)". Codex's Resume opens Codex's own picker, which has no such mark.

Codex chats come back too, with three limits that come from Codex itself:

- Codex runs a chat's hooks in the process that holds the chat's session. By
  default that is Codex's shared background server, not the chat in the tab,
  so the record cannot tell which tab the chat is in and leaves it out. Add
  `--no-daemon` to the Codex entry's `args` in `agents.yaml` to have its chats
  recorded (a `-c` override of anything but a feature flag has the same effect).
- Codex sends a SessionEnd only when a chat is ended inside Codex (`/exit`,
  `/quit`, Ctrl+C, Ctrl+D), never when Warp closes its tab or quits. A Codex
  chat closed with its tab's X is caught by the gone sweep instead (below), once
  the menu starts or another chat starts in the same Warp; one closed just
  before Warp quits, with no menu or chat start in between, comes back at the
  next restore. One ended inside Codex stays closed.
- Codex records a chat at its first prompt, not when it opens, so a chat that
  never got a prompt does not come back.

The gone sweep covers closes that write no end: a Codex tab closed with its X,
a reopened Codex chat that has not sent its first SessionStart, and a Claude
Code end hook lost on a busy machine. When the menu starts, and after each
SessionStart, it marks the records of the running Warp whose chat process is
gone (`end_reason` `gone`), so the next restore leaves them closed. It skips
chats started in the last 60 s, never touches earlier Warps, and marks nothing
when it cannot read the process table. Each restore also writes what it
decided to `restore-log.txt` in the agent-menu folder (the last 10 restores,
session ids and verdicts only).

Codex reads its hooks from `~/.codex/hooks.json` and runs a new or changed hook
only after it is trusted through `/hooks` in Codex.
`docs/research/2026-11-30-codex-session-hooks.md` has the sources.

## What setup changes

Besides the agent-menu folder and Warp's tab configs, setup changes a few
files the user owns. It edits only its own lines and leaves everything else in
the file as it was, writes only when something would change (so a second run
changes nothing), and the first time it changes a file it keeps a copy of the
file as it was, next to it, as `<file>.bak-agent-menu`. `-Check` (`--check`)
reports what it would do and changes nothing.

- **Claude Code's settings**: `settings.json` in `CLAUDE_CONFIG_DIR`, by
  default `~/.claude` (`%USERPROFILE%\.claude` on Windows). Setup appends one
  hook group to `hooks.SessionStart` (timeout 30 seconds) and one to
  `hooks.SessionEnd` (timeout 5 seconds). Each runs the record script in the
  agent-menu folder with `claude` as its argument, in exec form (`command`
  plus `args`, so no shell quoting): on Windows `powershell.exe` with
  `-NoProfile -NonInteractive -ExecutionPolicy Bypass -File
  <agent-menu folder>/restore-record.ps1 claude`, on macOS and Linux `bash`
  with `<agent-menu folder>/restore-record.sh claude`. An event that already
  has a hook naming that script, in any letter case or slash direction, is
  left alone, except that a SessionStart timeout below 30 seconds (earlier
  setups wrote 10) is raised to 30, that number alone, with its own report
  line: when several chats start at once, as at a restore after Warp starts,
  each run can take many times its usual second. Setup skips this when Claude
  Code's folder does not exist yet,
  and leaves a file that is not valid JSON alone with a warning. The plugin
  itself ships no hooks, so only people who set up the menu get them.
- **Codex's settings**, in `CODEX_HOME`, by default `~/.codex`
  (`%USERPROFILE%\.codex` on Windows). When its `config.toml` already
  declares hooks inline (`[[hooks.<Event>]]` tables), setup appends a
  `[[hooks.SessionStart]]` and a `[[hooks.SessionEnd]]` table there, after
  the hook tables already in it, so Codex keeps one source of hooks (it warns
  at every start when a `hooks.json` sits beside inline hooks). Otherwise it
  appends one hook group to each event in `hooks.json`, creating that file if
  it is missing. The timeouts are 30 seconds for SessionStart (Codex sets no
  maximum there) and 3 for SessionEnd (the most Codex allows there). An
  installed SessionStart hook with a lower timeout (earlier setups wrote 10) has
  that number alone raised to 30, in whichever file holds it, with its own
  report line: a Codex chat that starts while Claude Code chats are starting
  can run out of time at 10, and then is never recorded. Codex
  takes one command string:
  on Windows `powershell.exe -NoProfile -NonInteractive -ExecutionPolicy
  Bypass -File "<agent-menu folder>\restore-record.ps1" codex`, on macOS and
  Linux `bash '<agent-menu folder>/restore-record.sh' codex`. An event that
  already has a hook whose `command` (or `commandWindows`) names a
  `restore-record.` script with the argument `codex` at the end, in either
  file, is left alone. Setup skips this when Codex's folder does not exist
  yet, and leaves a file it cannot add to safely alone with a warning.
  **Codex runs a new or changed hook only after the user trusts it**: when
  setup adds the hooks it prints an `ACTION:` line; in Codex, run `/hooks` and
  trust both. Raising the SessionStart timeout changes the hook too, so the
  next time Codex starts, the user has to trust that hook again in `/hooks`,
  and Codex skips it until they do; setup prints an `ACTION:` line for this
  as well. A changed
  path needs trusting again too: if the agent-menu folder moves
  (`AGENT_MENU_DIR`), setup still counts the old hooks as installed, so delete
  them (see below) and run setup again, then trust the new ones in `/hooks`.
- **Warp's settings**: `settings.toml` in `%LOCALAPPDATA%\warp\Warp\config`
  (Windows), `~/.warp` (macOS) or `${XDG_CONFIG_HOME:-~/.config}/warp-terminal`
  (Linux); `WARP_SETTINGS_FILE` points elsewhere. Setup sets
  `restore_session = false` under `[general]`, which turns off Warp's own
  session restore, so Warp does not reopen its old windows and tabs next to
  the chats the menu reopens. A value of `true` is changed, and a missing key
  or `[general]` table is added. With no settings file yet (Warp not opened
  and onboarded), setup changes nothing and says so; run it again after Warp
  has started once. Warp usually picks the change up while running; if its
  own restore still happens, quit Warp fully and start it again.

To undo, by hand (setup has no remove option, and running it again adds both
back):

1. In Claude Code's `settings.json`, delete the `hooks.SessionStart` and
   `hooks.SessionEnd` groups whose `args` name `restore-record.ps1` or
   `restore-record.sh`, and an event's key if its list is then empty; or put
   back `settings.json.bak-agent-menu` if nothing else has changed since.
   Without the hooks no new chats are recorded, so none come back.
2. For Codex, delete the `[[hooks.SessionStart]]` / `[[hooks.SessionEnd]]`
   tables (each with its `[[hooks.<Event>.hooks]]` table) in `config.toml`, or
   the groups in `hooks.json`, whose command names `restore-record` with
   `codex`; or put back the `.bak-agent-menu` copy if nothing else has changed
   since.
3. To have Warp restore its own windows again, turn on Settings > Features >
   "Restore windows, tabs, and panes on startup", or set
   `restore_session = true` under `[general]`. Setup never turns it back on
   itself: it cannot know whether it was on before, and
   `settings.toml.bak-agent-menu` shows what it was.

`tests/test-setup.ps1` (Windows PowerShell 5.1) and `tests/test-setup.sh`
(bash) cover these changes against temp folders; run them after a change to
the setup scripts or `scripts/user-settings.ps1` / `scripts/user-settings.sh`.

## Prerequisites

Warp installed. Windows: Windows PowerShell 5.1 with an execution policy that
allows local scripts. macOS and Linux: bash 3.2 or later as the menu's
interpreter, and bash or zsh as the tab's shell. With `host: tmux`: tmux
(tested with 3.8; it uses nothing newer than 3.3) in place of Warp. Run
`tests/test-agent-menu.ps1` (Windows PowerShell 5.1) and
`tests/test-agent-menu.sh` (bash) after any change to the scripts, and
`tests/test-restore-record.ps1` and `tests/test-restore-record.sh` after a
change to the record scripts, and `tests/test-restore-due.ps1` and
`tests/test-restore-due.sh` after a change to the selector.
