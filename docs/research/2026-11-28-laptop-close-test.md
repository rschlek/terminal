# What each kind of close does to open chats, tested on a laptop (2026-11-28)

Question: what each kind of close actually does to open Claude Code chats in Warp, seen from the chats' own hooks. The closes tested were closing one tab, Warp's reopen, quitting Warp, closing a window, a force-kill and a Windows restart. This answers ticket 1020 on the open-chat restore map (1014).

Versions: Warp v0.2026.11.18.08.17 stable_04, Claude Code 2.1.332, Windows 11 Enterprise 10.0.26300.

## How it was tested

- The test chats were Claude Code chats opened from temporary Warp tab configs with `Start-Process "warp://tab_config/<name>"`. Each config started `claude --settings <hooks file>` in its own test folder.
- The hooks file ran a logger on SessionStart and SessionEnd. Each run appended one JSON line to a log file: the time, the hook's `reason` or `source`, the session id, the folder, and the number of `warp` and `claude` processes running.
- After each SessionEnd, a detached follow-up logged the process counts again 3 seconds later.
- A snapshot script listed `~/.claude/sessions/*.json` (pid, session id, folder, status). The `.key` files next to them were never read.
- The force-kill was a delayed `taskkill /IM warp.exe /F`.
- For the restart test, a temporary HKCU `Run` value opened a tab config at sign-in.
- Every temporary file, tab config and registry value was removed after the test.

## Results

| Close | SessionEnd hook | Session file | Notes |
|---|---|---|---|
| Close one tab with its X | Fired, reason `other`, 1 to 2 s after the X. | Deleted. | Warp and the other chats were not affected. |
| Close a tab, then Warp's "Reopen closed session" within 60 s | Fired at the X; the chat's process was gone at once. | Deleted. | The reopened tab ran the default tab config, a fresh shell, not the chat. Warp's undo-close cannot bring a chat back. |
| Quit Warp normally (3 chats open) | Fired for all 3, reason `other`, within 0.3 s of each other. | All deleted. | Warp still had 2 processes running at the hook and 3 s later. No `claude` processes were left at +3 s. |
| Close a Warp window (3 chats in it) | Fired for all 3 within 25 ms, reason `other`. | Deleted. | |
| Force-kill Warp | Did not fire. | Left behind. Still present about 1 minute after a new chat had started. | Both Warp windows closed. |
| Restart Windows | Did not fire. | All session files were gone by the time a new chat started, about 3.5 minutes after boot. That included the ones the force-kill had left behind. | What removed them was not determined. |

## Other findings

- **Launching from inside a chat leaks its environment.** A tab config opened with `Start-Process` from inside a Claude Code chat inherits that chat's environment variables, including `CLAUDE_CODE_CHILD_SESSION`. The new chat then shows "Transcript saving is off - inherited CLAUDE_CODE_CHILD_SESSION marker" and writes no session file. Removing the `CLAUDE*` and `ANTHROPIC*` variables from the launching process fixed it.
- **New window or existing window varies.** After Warp had been quit and reopened, URI launches from inside a chat opened a new Warp window instead of a tab in the existing one. That happened with the environment cleaned too. A URI launch from a process Windows started at sign-in opened as a tab in the existing window. The cause was not determined; there is one observation of each.
- **Tab configs show in Warp's menus.** Every file in Warp's `tab_configs` folder shows up in the new-tab (+) menu, and a tab opened from a config appears under a group header with the config's title in the tab list.
- **Sign-in timing.** Windows ran the HKCU `Run` value about 3.5 minutes after boot. Warp had already been opened by hand by then, so whether a `warp://` URI starts Warp when it is not running was not tested.

## What this means for the restore

- **The SessionEnd reason does not tell the closes apart.** A tab's X, a Warp quit and a window close all report `other`. Timing does tell them apart: a quit or window close ends every chat in it within a second, while an X ends one chat and the others keep running. With only one chat open, an X and a quit look the same.
- **No SessionEnd means the chat was cut off.** A force-kill or a restart logs no SessionEnd, and a Warp crash is expected to behave the same (not tested). So a chat in the working set without a SessionEnd was cut off and should come back.
- **The restore needs its own record of what was open.** A restart removed every Claude Code session file, so those files cannot serve as that record.
- **A gone Warp process is not a quick signal.** On a quit, Warp's processes outlived the chats by more than 3 seconds.
- **The launcher must start chats with a clean environment.** It cannot pass on inherited `CLAUDE*` or `ANTHROPIC*` variables.
- **The user does not need Warp to start at sign-in.** The chats have to come back when Warp is opened.
- **The restore must leave nothing in Warp's + menu.** This is a requirement from the user, so there can be no lasting per-chat tab configs.
- **Warp's undo-close does not help.** It restores a shell, not the chat, so the one-step undo for a tab closed by accident has to come from the restore.

## Not tested

- A Warp self-update. Earlier research says it quits normally and relaunches, so it should look like a normal quit.
- A real Warp crash, and power loss.
- Whether a restored tab keeps its folder (Warp issue 15404).
