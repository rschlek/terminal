# How open chats come back after Warp or the laptop closes (2026-11-28)

Decided:

- Warp's own session restore is switched off (settings.toml `[general] restore_session = false`, the Settings > Features "Restore windows, tabs, and panes on startup" switch). Warp then starts with one window and one tab running the default tab config, the agent menu.
- On a fresh Warp start, the agent menu reopens every chat that is due back, each in its own tab and folder, then turns its own tab into the first of them. A fresh start is a warp.exe process id and start time that differ from those stored at the last restore, found by walking up the tab shell's parent processes.
- What is due back: the chats that were still open when Warp itself went away. A chat with no SessionEnd was cut off (a force-kill, crash, power loss or Windows restart sends none) and comes back. A chat whose SessionEnd falls in the last burst before Warp went away (a quit, a Warp update or closing the last window ends every chat within about a second) comes back. A chat that ended alone while others kept running was closed with its tab's X and stays closed. Closing one of several windows counts as closing its tabs. Closing the only open tab quits Warp with it, so that chat comes back: reopening an unwanted chat costs one click, while a missing chat is the failure that matters.
- A tab closed by accident comes back through Resume, which marks chats still open in another tab "(open)", so the chat just closed is the top unmarked entry and no chat opens twice.
- Chats already running are not opened again. Chats come back in the order first opened, each with its own name. A chat that fails to come back stays on the list for the next Warp start and is in Resume. A separate Restore entry is added only if testing shows the automatic restore is not reliable.
- Before release, a repeatable close test with three chats in different folders, one from an entry on another account, covers a quit, a window close, a single X, a force-kill and a Windows restart.

How a chat is reopened (prototyped through a real Warp quit and start; Warp v0.2026.11.18.08.17 stable_04, Claude Code 2.1.332): for each chat after the first, a self-deleting tab config whose first command deletes the config file, then changes to the chat's folder and runs the entry's resume line with the session id; the folder also goes in the config's directory field so Warp shows it under the tab. Each is opened with `Start-Process "warp://tab_config/<name>"`, 1.5 s apart, from a process with the CLAUDE* and ANTHROPIC* variables removed. The tabs opened in the same window, in order, in their folders, the other-account chat on its account, and nothing was left in Warp's + menu. The first tab then runs the first chat's resume line itself.

Options considered:

- Keep Warp's restore on and have each restored tab resume its chat: Warp loses the layout on a Windows restart (warpdotdev/warp issue 15269) and can restore tabs in the home folder (issue 15404), so it fails when needed most, and it leaves blank tabs. Not taken.
- A step at Windows sign-in: Warp need not start at sign-in; the chats are wanted when Warp opens. Not taken.
- Warp's "Reopen closed session" as the undo: it brings back a shell, not the chat (tested). Not taken.
- A "Reopen closed" menu entry: Resume already lists the closed chat near the top, and the "(open)" mark makes it the top unmarked one. Not taken.
- One standing tab config per chat: every file in Warp's tab_configs folder shows in the + menu. Not taken.

Corrected 2026-11-30: Warp's startup window does not run the default tab config. Warp applies `default_session_mode = "tab_config"` only to a new tab (+ or Ctrl+T); the startup window always opens a plain shell, and no setting changes that (Warp source, `app/src/pane_group/mod.rs`, checked against v0.2026.11.18). So the restore runs in the first menu tab opened after Warp starts, not in the startup window. Decided the same day: that tab is opened by hand; no shell profile hook runs the menu.

Added 2026-12-01 (ticket 1084): chats closed with their tab's X came back after a Warp restart, because some closes write no end. Codex sends no SessionEnd on a tab's X; a Codex chat the restore reopened sends no SessionStart until its first prompt, so its record still named the old Warp; and a Claude Code SessionEnd can be lost on a CPU-starved machine, since Windows ends a closed tab's processes 5 s after the close signal. Decided:

- A gone sweep, at menu start and after each record SessionStart, marks the records of the running Warp that have no end and whose chat process is gone (`end` now, `end_reason` `gone`). A chat is alive when its recorded process runs with a matching start, or a live process's command line resumes its session id (the check the chats skill already used, now shared). It skips records started or reopened in the last 60 s, never touches earlier Warps, and marks nothing when in doubt (no process table, no Warp found, a table without the running Warp).
- restore-due treats a `gone` record as closed outright, outside the burst rule, so a sweep just before a quit does not bring the chat back.
- The restore stamps each chat it reopens with the new Warp, `last_start` now and `last_start_source` `reopen`.
- Each restore appends its verdicts to `restore-log.txt` (the last 10 restores, session ids and verdicts only).

This narrows "a chat that fails to come back stays on the list for the next Warp start": a chat whose tab could not be opened stays due, but one whose tab opened and whose chat never started is stamped, then marked gone after 60 s, and stays closed (it is still in Resume). The rules are in skills/agent-menu/references/menu-details.md.

Facts it rests on: docs/research/2026-11-28-warp-close-behavior.md, docs/research/2026-11-28-chat-traces-after-close.md, docs/research/2026-11-28-laptop-close-test.md.

Open for the build: in the prototype's real Warp start, the first tab began its work 37 s after Warp's process started; the release test checks it.

Out of scope: chats started outside Warp, and anything in Warp besides chats.

Decision map questions 1018 and 1055.

Added 2026-12-02 (ticket 1084, live test): Warp's undo close (on by default, 60 s grace) keeps a closed window's chats running for about a minute, so their end, or the gone mark from the next menu start or SessionStart, comes after that minute. A chat closed less than about a minute before a quit ends with the quit and comes back once. Accepted by the user.
