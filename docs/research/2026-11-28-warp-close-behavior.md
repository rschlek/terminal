# What Warp does with its tabs on each kind of close (2026-11-28)

Question: What Warp does with its tabs on each kind of close, as of today.
Versions checked: Warp 0.2026.11.18.08.17 stable_04 (installed via winget on the checked machine), Windows 11 Enterprise build 10.0.26300. Source code was read from the `master` branch of the public Warp repository on 2026-11-28, which may be newer than the installed build.

Labels used below: "Documented" means a docs page or Microsoft Learn says it. "Source" means read in Warp's public code or a GitHub issue. "Observed" means seen on the checked machine in Warp's own log files. "Unverified" means not confirmed. No destructive test was run (no reboot, no kill, no Warp restart), because the research was read-only.

## Summary

- Warp never keeps a running program across any kind of close. Restore brings back the window, tab and pane layout and recent blocks (output); it does not resume a program. Documented: the session restoration page lists windows, tabs, panes and recent Blocks and says nothing about running programs [1]. A restored pane starts a new shell; a program like Claude Code must be started again.
- A reboot forced by an update is the one close that loses the layout. Issue 15269 (open, labelled bug, triaged, repro high, os:windows) says Windows kills the shells during shutdown, Warp treats each dying shell as a user closing a tab, and each close rewrites the saved snapshot without that tab [2]. The next launch restores almost nothing. It was still being reported on 0.2026.11.18 on 2026-11-22 [2].
- Power loss, hard shutdown and a Warp crash preserve the last saved snapshot. Source and issue evidence: killed or crashed sessions restored 8 and 9 terminals in the reporter's log table [2]. How fresh the snapshot is depends on when it was last written (see the table). The proposed fix added a 60 second save timer, and that PR was not merged [3].
- Quitting Warp normally from the app, and Warp's own self-update, are safe for the layout. Source: the per-window close code returns early once the app is in its terminating stage [2]. Observed: the log from the 2026-11-23 self-update shows "application will terminate" then "Terminating app for relaunch. Bye!" and the next start restored via `root_view:open_from_restored`.
- Restored tabs do not always keep their folder. Issue 15404 (open) says restored panes can come back in the home folder, because a snapshot written before the shell attached stores an empty folder over the good one [4]. The issue is not Windows specific and is not limited to a normal quit; its trigger log was an auto-update restart on a development build. A fix PR (15408) is open, not merged [4][5].
- Windows will not restart Warp after an update reboot unless something launches it. No evidence was found that Warp calls `RegisterApplicationRestart`. Warp's own start-at-sign-in switch (login item, default on, writes the HKCU Run key) exists [6], but on the checked machine no Warp value is in that Run key (observed), so Warp did not start by itself at sign-in there.
- To open a tab running a command in a folder from a script, use a Tab Config plus the `warp://tab_config/<name>` URI via `Start-Process` [7][8]. The plain `warp://action/new_tab?path=` URI opens a folder only and never runs a command [8]. Launch Configurations (YAML) still work but are legacy [9].

## By kind of close

| Close | Layout (windows, tabs, panes) | Running program | Notes and sources |
|---|---|---|---|
| 1. Reboot forced by an update | Usually lost. Each tab is recorded as closed during shutdown and the snapshot is rewritten without it. A second failure was also reported: after the reboot, saves fire before the workspace is rebuilt and overwrite the single stored snapshot [2]. | Killed by Windows. | Issue 15269 [2]. Fix PR 15990 closed unmerged 2026-09-28 [3]. A comment on the issue says the Warp updater's deferred-update line is not on this path, because system-initiated shutdown returns early in `on_should_terminate_app` [2] (the commenter's source reading, not a test). |
| 2. Power loss or hard shutdown | Last saved snapshot survives (SQLite file, recovered from its write-ahead log on next start; observed: the checked machine's log on 2026-11-27 shows "recovered 22 frames from WAL file"). Changes since the last save are lost. | Killed. | Issue 15269 reports that abrupt kills (Windows events 6008 and 41) restored 8 and 9 terminals [2]. Saves are driven by user actions (focus, move, resize, close, new window, shell bootstrap), not a timer [3][4]. |
| 3. Warp crash | Same as row 2: last snapshot survives. | The shells die with Warp (Unverified for orphaned child processes). | Same evidence as row 2 [2]. |
| 4. Warp self-update | Preserved. The installer is started with `/SILENT /NORESTART /NOCLOSEAPPLICATIONS`, waits for Warp to exit, then relaunches Warp (source code comment: "re-launch Warp after installing the update files") [10]. A force-kill via taskkill exists as a timeout fallback [10]. On relaunch the session is restored. | Ends with Warp. | Observed 2026-11-23: normal terminate then "Terminating app for relaunch" in the log. Issue 15404's trigger was an auto-update restart in which the terminal server connection broke and restored panes got no shell [4]. |
| 5. Close one tab | The tab goes onto an undo-close stack for a grace period (default 60 seconds, setting `general.undo_close.grace_period`, on by default) [11]. After that it is gone from the layout. Observed: log line "storing data for closed tab". | Not confirmed (see next section). | Setting names from source [11]. |
| 6. Close a window | Windows can also be put on the undo-close stack (the item type includes Window) [12]. On Windows, closing the last window quits Warp: `quit_on_last_window_closed` is hardcoded true there, per a source reading in the issue [2]. A closed window that is not the last is dropped from the saved layout. | Not confirmed. | Issue 3394 (open) asks for session restoration on window close [13]. |
| 7. Quit normally | Layout preserved. "Every time you quit the app, this data is overwritten by your latest session" [1]. Source: `on_window_will_close` returns early in the terminating stage, so quit does not trigger per-tab closes [2]. | All shells end. | Documented [1]; source reading by an issue commenter [2]. |

The restoration docs page does not cover reboot, crash or update behaviour at all [1], so rows 1 to 4 rest on issues, source and local logs, not on documentation.

## Reopening a closed tab

- Warp has an undo-close feature with a binding named "Reopen closed session" (`app:reopen_closed_session`, also reachable from the command palette) [12]. Its grace period defaults to 60 seconds and it can be disabled [11]. On Linux a "Restore closed tab" menu entry was reported missing while the shortcut worked (issue 9120, closed) [13].
- Default keyboard shortcut on Windows: not found in the pages read (the docs keyboard-shortcuts page URL returned 404). Unverified.
- Does it bring back the program? Unverified. The source comment says pane content is "retrieved from the pane group during restoration" [11], which suggests the pane (and its still-running shell) is held in memory during the grace period rather than a new shell being spawned. This was not tested. Treat it as: within 60 seconds likely the same pane; after that, nothing.

## Reopening tabs with a command in a folder

| Mechanism | Runs a command in a folder | Works on Windows | Scriptable or at sign-in | Sources |
|---|---|---|---|---|
| Tab Config (TOML) | Yes: panes have `directory`, `commands`, `shell`. Opens in a tab; can be set as the default for new tabs ("Make default") | Yes. Stable folder `%APPDATA%\warp\Warp\data\tab_configs\` (observed: that folder exists on the checked machine and holds the claude and codex configs; no config file contains a `directory` line there) | Yes, via the URI below | [7] |
| `warp://tab_config/<name>` | Yes (it opens the Tab Config). `?new_window=true` opens a new window. Name matches the file name, not the `name` field | Yes: docs say to use `Start-Process` with the URI on Windows | Yes from a script. At sign-in: a Run-key or Startup entry could call `Start-Process`, but this exact combination was not tested. Opening the URI when Warp is not running starts Warp: Unverified | [7][8] |
| `warp://action/new_tab?path=<folder>` and `new_window?path=` | No command, folder only | Documented as available; a Windows bug report says the Explorer "Open Warp in New Tab" entry does not open the current folder (issue 9844, open) | Yes | [8][14] |
| Launch Configuration (YAML) | Yes: `cwd` absolute path plus `commands` | Yes. Folder `$env:APPDATA\warp\Warp\data\launch_configurations\`. Docs call them legacy, replaced by Tab Configs, no new features | Docs list the command palette and the new-tab menu only. `warp://launch/<path>` appears in the URI reference [8], but issue 15003 (open) says the deep link matches the YAML `name:` field while docs say to pass a file path [15]. Issue 3780 (open) says adding a launch configuration programmatically does not work [16]. | [8][9][15][16] |
| Command-line flags for a tab or command | Not found | Not found | Not found in docs pages read. A local control CLI (`warpctrl`) has a spec, is off by default on public channels, and issue 16158 (open) asks for Windows support. Its spec states there is no way to run a terminal command or submit input | [17][18] |
| Default tab config for new tabs | Yes (a tab config marked as default; on the checked machine `default_session_mode = "tab_config"` with the claude config) | Yes | Applies to new tabs the user opens, not to restored tabs (see next section) | [7] |

Not covered by any mechanism above: tab groups cannot be expressed in a Tab Config or Launch Configuration (issues 13898 and 15252, cited in a comment on issue 15269 [2]; those two issues were not opened).

## What a restored tab runs

- Documented: Warp restores windows, tabs, panes and recent Blocks; the page does not say what a restored pane runs [1].
- Source: the restore path creates each pane from the stored snapshot (folder plus blocks) and starts a shell in the stored folder; if the stored folder is missing or empty it starts in the home folder [4]. No code path was found that runs the pane's tab config `commands` on restore.
- Observed on the checked machine, log of 2026-11-27: Warp restored through `root_view:open_from_restored` and created four terminal models with "0 restored blocks", i.e. fresh shells without prior output. The 2026-10-08 observation (restored tabs run the PowerShell profile but not the default tab config) was not re-tested here, because testing requires quitting Warp. The extra window or tab in Warp's program folder was not seen in the logs and is unconfirmed.
- Conclusion for design: do not rely on restore to run a command. Treat a restored tab as an empty shell, possibly in the wrong folder, and launch the wanted programs with a Tab Config after sign-in.

## Windows restart after an update reboot

- Microsoft documents `RegisterApplicationRestart`: if an application registered and the update requires a restart, "the application is restarted automatically"; this happens only if the installer that triggers the reboot used `EWX_RESTARTAPPS` or `SHUTDOWN_RESTARTAPPS`, the app ran at least 60 seconds, and the app has not set `RESTART_NO_REBOOT` [19]. The Restart Manager is an installer-side API for shutting down and restarting applications that hold files in use [20].
- Warp: a search of the public repository for `RegisterApplicationRestart` found no hits. Warp uses Restart Manager only in the sense that its own installer passes `/NOCLOSEAPPLICATIONS` (so it does not let Restart Manager close Warp) [10]. Conclusion: Warp does not register for restart. Caveat: GitHub code search can miss files, so this is "not found", not proof.
- Warp's own sign-in start: setting `general.login_item`, default true on Windows and macOS, writes a value under HKCU `...\CurrentVersion\Run`, once, and does not re-add it if the user removed it [6]. Observed on the checked machine: the Run key and the StartupApproved list contain no Warp entry. Why is unknown (user removal, a policy, or the value never written). The window-restore step also races the network and shell attach at sign-in, per issue 15269 [2].
- Whether the Windows setting "Automatically save my restartable apps and restart them when I sign back in" (registry value RestartApps under Winlogon) would restart Warp was not checked on Microsoft Learn; the registry value read as empty on the checked machine. Unverified.

## Open Warp issues

| Issue | State | Last activity | Notes |
|---|---|---|---|
| 15269 [2] Windows: tabs are individually closed and discarded when the OS restarts with Warp open | Open, labelled bug, triaged, repro:high, os:windows | 2026-11-22 (comments report it on 0.2026.11.18; one reporter says it also happens on macOS; one says they fixed it in a fork) | Fix PR 15990 [3] closed unmerged 2026-09-28. The triage comment points to Windows termination being treated as a user request. A second reproduction describes the restore wiping the single stored snapshot |
| 15404 [4] Restart restores all terminal sessions in home directory | Open, labelled bug, ready-to-implement | 2026-08-24 (last comment); the issue is not Windows specific | The body calls it a startup save racing shell attach; PR 15408 [5] (Preserve session cwd across restart when live cwd is unavailable) is open, unmerged. A separate defect (terminal server dead on arrival after auto-update) is noted as untracked |
| 14328 Minimizing the window closes idle tabs on Windows/WSL2 | Open | 2026-09-25 | Same "storing data for closed tab" path [14] |
| 15003 warp://launch deeplink matches YAML name | Open | 2026-08-20 | [15] |
| 16158 Support warpctrl on Windows | Open | 2026-09-25 | [18] |
| 9844 Explorer "Open Warp in New Tab" does not use the folder (Windows) | Open | 2026-10-23 | [14] |
| 3394 Session restoration on window close | Open | 2026-05-16 | [13] |

Changelog: the official changelog was not searched in this pass (GitHub API rate limit was reached before a changelog search). No merged fix for 15269 or 15404 was found in issue or PR listings.

## Unknowns

- Whether a reopened closed tab restores the same running process (within 60 seconds) or a new shell. Not tested.
- The default Windows keybinding for Reopen closed session.
- Whether restored tabs run the PowerShell profile and ignore the default tab config, and the stray window in Warp's program folder: not re-tested (needs a Warp quit). The 2026-10-08 observation stands as unconfirmed.
- Whether Warp registers for Windows restart: not found in code search, not proven absent.
- Why no Warp sign-in entry exists on the checked machine.
- Whether `warp://tab_config/<name>` started from a Windows sign-in entry works when Warp is not yet running.
- The changelog search, and any PR touching the shutdown path after 2026-09-28.
- Whether the Launch Configurations docs page (and keyboard shortcuts / known issues pages) have newer URLs; some docs paths returned 404.

## Sources

1. https://docs.warp.dev/terminal/sessions/session-restoration
2. https://github.com/warpdotdev/warp/issues/15269
3. https://github.com/warpdotdev/warp/pull/15990
4. https://github.com/warpdotdev/warp/issues/15404
5. https://github.com/warpdotdev/warp/pull/15408
6. https://github.com/warpdotdev/warp/blob/master/app/src/login_item/windows.rs and https://github.com/warpdotdev/warp/blob/master/app/src/terminal/general_settings.rs
7. https://docs.warp.dev/terminal/windows/tab-configs
8. https://docs.warp.dev/terminal/more-features/uri-scheme
9. https://docs.warp.dev/terminal/sessions/launch-configurations
10. https://github.com/warpdotdev/warp/blob/master/app/src/autoupdate/windows.rs
11. https://github.com/warpdotdev/warp/blob/master/app/src/undo_close/settings.rs and https://github.com/warpdotdev/warp/blob/master/app/src/undo_close/stack.rs
12. https://github.com/warpdotdev/warp/blob/master/app/src/undo_close/mod.rs
13. https://github.com/warpdotdev/warp/issues/3394 and https://github.com/warpdotdev/warp/issues/9120
14. https://github.com/warpdotdev/warp/issues/14328 and https://github.com/warpdotdev/warp/issues/9844
15. https://github.com/warpdotdev/warp/issues/15003
16. https://github.com/warpdotdev/warp/issues/3780
17. https://github.com/warpdotdev/warp/blob/master/specs/warp-control-cli/PRODUCT.md
18. https://github.com/warpdotdev/warp/issues/16158
19. https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-registerapplicationrestart
20. https://learn.microsoft.com/en-us/windows/win32/rstmgr/restart-manager-portal
