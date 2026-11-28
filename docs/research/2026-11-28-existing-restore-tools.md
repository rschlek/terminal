# Existing tools for bringing terminal chats back after a close (2026-11-28)

Question: Existing tools that bring terminal chats or sessions back after a close on Windows.

## Summary

- Nothing ships that does the whole job inside Warp. Warp restores tabs and panes but not running programs, and its own Windows restore after an OS restart is an open bug (issue 15269, open, still reported on build v0.2026.11.18 on Nov 22, 2026). Warp's own docs tell Claude Code users to run `claude --resume` after reopening.
- Claude Code has the resume half (`--resume <id>`, picker, transcripts on disk) but no "reopen the sessions that were open" feature. Its new agent view and background sessions explicitly do not survive a reboot or OS restart.
- One community tool matches the need closely: terminal-workspace-snapshot (formerly claude-workspace-snapshot). It is Windows only, MIT, tracks open Claude Code and Codex sessions, survives crashes and reboots using a history tier built from the Windows event log, and rebuilds Windows Terminal tabs each running `claude --resume <id>` in the right folder. It targets Windows Terminal, not Warp, and is a young, tiny project (4 stars). Verdict: build on, or borrow its detection logic.
- The detection method worth borrowing is the same across the good tools: find live `claude` processes and their working directories, map them to session ids (hook records are the most reliable source, newest-transcript matching is the fallback), and write a snapshot on a timer so a power loss costs only minutes.
- Windows Terminal can restore tab layout and working directory but not the program and not the buffer's process; its `wt` command line can open many tabs, each with a folder and a command, so it is a workable relaunch target. Windows "restart apps after sign-in" does not fit console agents.

## Candidates

| Name | Kind | Windows | Handles reboot | Decides open sessions how | Maintenance | License | Verdict |
|---|---|---|---|---|---|---|---|
| terminal-workspace-snapshot (REMvisual) | Snapshot and relaunch tool for Claude Code and Codex | Yes, Windows 10/11, Windows Terminal, PowerShell 5.1+ | Yes, history tier from last boot and event log, optional hourly scheduled task | Tiers: open (live process inside a terminal tab), maybe, recent, background, history; Codex via held lock file | v1.3.0 released 2026-10-02; 4 stars, 1 fork | MIT | Build on |
| claude-hibernate (SteveVitali) | Snapshot and wake CLI for Claude Code | No (macOS and Linux; Windows/WSL out of scope for 1.0) | Yes, timed snapshots plus `wake` | Process scan plus hook records, `--resume` args, newest-transcript heuristic | v1.0.0 2026-07-23, last push 2026-09-09; 3 stars | MIT | Borrow the design; not usable on Windows |
| ccbrb (nomanr) | Save and restore sessions across terminal restarts | No (macOS and Linux) | Not documented | `brb` scans running Claude processes and writes a manifest, then stops them | v0.1.0 2026-04-10; 0 stars | MIT | Not a fit |
| claude-session-restore (Supersynergy) | Reopen recent sessions from a small state seed | No (macOS and Linux) | After reboot via `rescue` and a cmux hook | Newest N sessions plus keyword-picked older ones | 1 star, 20 commits | MIT | Not a fit |
| Warp session restoration | Built-in terminal feature | Yes | Broken on Windows OS restart (issue 15269) | Last quit state of windows, tabs, panes, blocks | Active product | Warp (source-available repo) | Not a fit alone |
| Warp tab configs and Launch Configurations | Built-in templates | Yes | Not by themselves; static templates | You define them; `warp://tab_config/<name>` opens one | Launch Configurations are legacy | n/a | Build on as a relaunch target |
| Windows Terminal `persistedWindowLayout` | Built-in restore | Yes | Layout only | Saves windows, tabs, panes, profile, cwd if shell reports it | Active | MIT | Not a fit alone |
| Windows Terminal `wt` command line | Scriptable launcher | Yes | Not by itself | You supply the list | Active | MIT | Build on as a relaunch target |
| resurrect.wezterm | WezTerm plugin | Unclear | Layout restore | Saved pane state | Archived, read-only since 2026-05-24; 315 stars | MIT | Not a fit |
| psmux with psmux-resurrect and psmux-continuum | Native Windows tmux clone plus plugins | Yes | Plugins described as save and restore; reboot behavior not documented | Save and restore keys; details not documented | psmux v3.4.0 2026-10-13, 3,915 stars; plugins repo 42 stars, no license listed | MIT (psmux); plugins none shown | Not a fit as is; unproven |
| Claude Code agent view and background sessions | Official feature, research preview | Not stated in the part read | No: reboot stops sessions | Supervisor tracks sessions it started | Active, v2.1.3xx era | Anthropic | Not a fit |
| Claude Code `--resume`, `--continue`, picker | Official feature | Yes | Manual, transcripts survive | Per-directory transcript files | Active | Anthropic | Use as is for the resume half |
| Windows Restart Manager and "restart apps after sign-in" | OS feature | Yes | Only for apps that register | App registration | Active | n/a | Not a fit |

## Serious candidates

### terminal-workspace-snapshot (build on)

Source: the repository README and the GitHub API record.

- Purpose in its own words: snapshot AI coding sessions as color-coded Windows Terminal tabs and recover what was open before a crash. Covers Claude Code and Codex.
- Windows 10 or 11, Windows Terminal (`wt.exe`), PowerShell 5.1 or later, Claude Code CLI on PATH.
- Deciding what was open: each saved session gets a tier. "open" means confirmed by a running process sitting inside a terminal tab; "maybe" is an open tab with the session inferred by recency; "recent" is file activity only; "background" is a live process outside a terminal tab; "history" is recovered from before the last shutdown or blackout. For Codex, a running session holds an exclusive lock on a per-session lock file, and only a held lock counts.
- Reboot and crash: the history tier runs by default within 7 days of the last boot; crash time comes from the Windows event log and is compared with the last snapshot taken before the machine went down. The README suggests an hourly Task Scheduler job running `--auto`, so a power loss costs at most about an hour. Each save backs up the previous snapshot file and keeps five.
- Restore: one Windows Terminal window per project, one tab per session with folder, name and color, each tab running `claude --resume <id>` or `codex resume <id>`. Built with `wt.exe`; `--dry-run` prints commands. Can restore all, selected windows, or selected tabs.
- Gaps against the need: it opens Windows Terminal, not Warp. It is not fully automatic after a reboot (the user runs a restore command, or a startup task must be added). Project grouping is case sensitive. A new Codex session with no messages cannot be captured. The project is very small (4 stars, one release series ending 2026-10-02), so adoption risk is high.
- Sources: https://github.com/REMvisual/terminal-workspace-snapshot ; GitHub API record for the repository (release v1.3.0, 2026-10-02, MIT, 4 stars).

### claude-hibernate (borrow the design)

- Claude Code does not record which sessions are running, so the tool classifies processes: name `claude`, version-like process name with `claude` in the path, working directory matching a `~/.claude/projects/` directory, or command line starting with `claude`. Session ids come from, in order, hook records (after `hooks install`), `--resume <uuid>` in process arguments, then the newest-transcript heuristic.
- `hibernate` writes the snapshot, `wake` resumes each session in its directory with its id and launch flags; auto-snapshot every 10 minutes by default; last 10 kept; a still-running session is skipped to avoid two processes on one id.
- macOS and Linux only; relaunch backends include tmux, iTerm2, kitty, WezTerm, Alacritty. Windows/WSL is listed out of scope for 1.0.
- Useful for design: the hook-recorded session id is the most reliable "which session is in which tab" source, and a SessionStart hook is an official Claude Code mechanism.
- Source: https://github.com/SteveVitali/claude-hibernate ; GitHub API record (MIT, v1.0.0 2026-07-23, 3 stars).

### Warp (not a ready answer; useful as the relaunch surface)

- Session restoration is on by default, restores windows, tabs, panes and recent blocks, and the saved data is overwritten each time the app quits. Windows database path is documented. Source: https://docs.warp.dev/terminal/sessions/session-restoration
- Warp's Claude Code migration page says restoration brings back tabs and panes, not running CLI processes: closing Warp ends Claude Code's session, so use `claude --resume` after reopening. Source: https://docs.warp.dev/getting-started/migrate-to-warp/migrate-to-warp-from-claude-code/
- Issue 15269 (opened 2026-08-18, open, assigned 2026-08-20): on Windows 11, restarting or shutting down with Warp open closes each tab individually and records them as closed, so they are dropped from the restorable session; closing Warp first or force-killing it preserves the session. Reproduced on later builds, several duplicates closed against it, still reported on v0.2026.11.18 on Nov 22; one commenter says they forked and fixed it locally but cannot pursue contributor onboarding. Source: https://github.com/warpdotdev/warp/issues/15269
- Tab configs: TOML files defining tab setups including directory, startup commands, pane layout, shell and theme; Windows location under the Warp data folder; `warp://tab_config/<name>` opens one, and on Windows the docs say to use `Start-Process` with the URI. Launch Configurations are legacy and still work, opened with `warp://launch/<path>`. Source: search-result summaries of https://docs.warp.dev/terminal/sessions/tab-configs and https://docs.warp.dev/terminal/sessions/launch-configurations ; the pages themselves returned 404 to direct fetches, so field details are unverified (see Unknowns).
- Issue 15404 (home folder after a normal quit) was named in the request and was not re-read here.
- Verdict: a tool that writes tab configs from a snapshot and opens them could use Warp as the relaunch surface, which keeps the user in Warp. That path is unproven.

### Windows Terminal (relaunch target; native restore insufficient)

- `firstWindowPreference: persistedWindowLayout` saves window position, size and name, the tab and pane layout with profile, and the working directory if the shell reports it, "but not any contents of those panes". It saves automatically to help recover from crashes and on `quit`. So it does not restore the program in a tab. Source: https://learn.microsoft.com/en-us/windows/terminal/customize-settings/startup
- `startupActions` can launch a fixed list of tabs and panes at start, applied only when no command-line arguments are given. Same page.
- `wt` command line: `new-tab` takes `--startingDirectory`, `--title`, `--tabColor` and a trailing `commandline`; commands chain with semicolons; PowerShell needs the semicolons escaped. So one `wt` call can open N tabs each in a folder running `claude --resume <id>`. Source: https://learn.microsoft.com/en-us/windows/terminal/command-line-arguments
- A search summary reported that buffer restore was added in Preview 1.21 (opt-in); not read from a primary page. Treat as unverified.

### Claude Code's own features

- `claude --continue` reopens the most recent session in the current directory; `--resume` opens the picker; `--resume <name or id>` resumes directly and works from any directory; transcripts are stored per project under the Claude config folder; default retention 30 days (`cleanupPeriodDays`). Source: https://code.claude.com/docs/en/sessions
- Resume restores conversation, model, permission mode (with exceptions), goal, and session-scoped scheduled tasks; it does not restore launch flags such as MCP config, plugin dirs, added dirs, settings, or tool flags, which must be passed again; background Bash and monitors are not restored; an interrupted tool call is not rerun. Same source.
- Hooks receive `transcript_path`; a SessionEnd hook can archive. Same source. This is the official hook surface a tracker would use.
- Agent view and background sessions: run sessions under a supervisor; `claude respawn --all` restarts every running session. But the docs answer "Do sessions survive a reboot or OS restart?" with "No." Sessions that were running show as failed (progress within 48 hours) or stopped; attach or reply restarts from the saved conversation. Research preview. The part of the page read does not state how the supervisor behaves on Windows. Source: https://code.claude.com/docs/en/agent-view
- No official "reopen the sessions that were open" feature was found. A community feature request exists (workspace-level save and restore); not read directly because the host did not resolve. An Anthropic remote-control restart request (issue 68606) was closed as not planned by the stale bot on 2026-07-29 with no maintainer response. Source: https://github.com/anthropics/claude-code/issues/68606
- Desktop app and VS Code extension each keep their own session lists per the same docs page; their reboot behavior was not examined.

### Other terminal and multiplexer options

- WezTerm resurrect plugin: archived, read-only since 2026-05-24; restores layout, working directory and pane text; the README does not say it restarts programs; no formal Windows support statement. Not a fit. Source: https://github.com/MLFlexer/resurrect.wezterm
- psmux: native Windows tmux-style multiplexer, MIT, 3,915 stars, v3.4.0 2026-10-13; has resurrect and continuum plugins in a separate repository (42 stars, no license shown) whose page does not state what is restored or whether it survives a reboot. Sources: https://github.com/psmux/psmux ; https://github.com/psmux/psmux-plugins . Switching terminal stack to a multiplexer would also move the user out of Warp.
- tmux-resurrect and zellij style tools: work on Linux and macOS, and under WSL only inside WSL; not checked further because Windows-native Claude Code sessions in Warp tabs are not covered by them.

### Windows level options

- Restart Manager restarts only applications registered with `RegisterApplicationRestart`; the registration must come from the app itself. Claude Code and Warp registration was not found, so this does not apply. For console apps Microsoft says the restarted app starts in a separate console window. Registering also makes Windows restart the app after a reboot caused by a software update, when the installer uses the restart-apps shutdown flag. Source: https://learn.microsoft.com/en-us/windows/win32/recovery/registering-for-application-restart
- Startup tasks: Windows Terminal has `startOnUserLogin`, and a Task Scheduler logon task can run any restore script (the terminal-workspace-snapshot README itself uses Task Scheduler for snapshots). These are the glue, not a restore feature.

## Not a fit

- ccbrb: macOS and Linux only; it stops sessions when saving.
- claude-session-restore (Supersynergy): macOS and Linux; picks sessions by recency and keywords rather than what was open; 1 star.
- Phoenix (Claude Code agent plugin), claude-powernap, and similar items from search results: listed in search results only (Phoenix reported as macOS with Ghostty only); not read at primary pages, so not rated.
- Warp session restoration alone, Windows Terminal persisted layout alone: restore tabs, not programs.
- Claude Code agent view for reboot recovery: documented as not surviving a reboot.
- Windows Restart Manager: needs app registration; console behavior poor.
- resurrect.wezterm: archived.

## Unknowns

- Whether the Claude Code supervisor and agent view work on Windows and how they behave there (the page read did not say). Worth a local check of `claude agents` before ruling it out as a tracker.
- Warp tab config field details (per-tab startup command, one command per tab) were not read at the primary page; only search summaries. Needs a direct check.
- Whether a Warp tab config opened by URI creates tabs in the current window, and whether it can be generated and opened unattended after login.
- Issue 15404 content and status (named in the request, not re-read).
- Whether terminal-workspace-snapshot works with Warp tabs: its "open" tier says a process inside a terminal tab; the README names Windows Terminal. Whether its process-to-tab detection works for Warp was not stated.
- Whether the Claude Code SessionStart hook payload includes the session id and working directory on Windows (docs state hooks get `transcript_path`; the session id is presumably derivable from it).
- Reboot behavior of psmux-resurrect and psmux-continuum.
- Last-commit dates for terminal-workspace-snapshot and the community feature request status were taken from the GitHub API push date and a search summary respectively.

## Sources

- Warp issue 15269: https://github.com/warpdotdev/warp/issues/15269
- Warp session restoration: https://docs.warp.dev/terminal/sessions/session-restoration
- Warp Claude Code migration page: https://docs.warp.dev/getting-started/migrate-to-warp/migrate-to-warp-from-claude-code/
- Warp tab configs and launch configurations (search summaries only): https://docs.warp.dev/terminal/sessions/tab-configs , https://docs.warp.dev/terminal/sessions/launch-configurations , https://docs.warp.dev/features/uri-scheme
- Claude Code sessions: https://code.claude.com/docs/en/sessions
- Claude Code agent view: https://code.claude.com/docs/en/agent-view
- Claude Code issue 68606: https://github.com/anthropics/claude-code/issues/68606
- Windows Terminal startup settings: https://learn.microsoft.com/en-us/windows/terminal/customize-settings/startup
- Windows Terminal command line arguments: https://learn.microsoft.com/en-us/windows/terminal/command-line-arguments
- Registering for application restart: https://learn.microsoft.com/en-us/windows/win32/recovery/registering-for-application-restart
- terminal-workspace-snapshot: https://github.com/REMvisual/terminal-workspace-snapshot
- claude-hibernate: https://github.com/SteveVitali/claude-hibernate
- ccbrb: https://github.com/nomanr/ccbrb
- claude-session-restore: https://github.com/Supersynergy/claude-session-restore
- resurrect.wezterm: https://github.com/MLFlexer/resurrect.wezterm
- psmux: https://github.com/psmux/psmux ; https://github.com/psmux/psmux-plugins
- Repository metadata (stars, push date, release, license) from the GitHub API, read 2026-11-28.
