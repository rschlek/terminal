# What a closed Claude Code or Codex chat leaves behind (2026-11-28)

Question: What a Claude Code or Codex chat leaves behind that shows it was open when it closed.

Versions checked: Claude Code 2.1.332, Codex CLI 0.172.0, Windows 11 Enterprise build 10.0.26300.

Labels used below: "documented" means a vendor doc, changelog entry or source file says it (URL given). "Observed" means seen on this machine at the version above, by reading files or the installed Claude Code binary. "Earlier finding" means a result from a previous session that was not repeated here, because repeating it needs a chat to be killed. "Inferred" means read from code, not run.

## Summary

- No file written by either tool says "this chat was open at the moment of a reboot or hard kill" in a form that survives cleanly. The closest traces are a leftover Claude Code per-session file (`~/.claude/sessions/<pid>.json`) and a leftover Codex lock file (`~/.codex/thread-writer-locks/<threadId>.lock`). Both exist only while a chat runs and are removed on clean exit. Both are also swept away by the next start of the tool, so a design has to read them early or keep its own copy.
- A reliable design should not depend on those leftovers. Register each chat itself: a SessionStart hook writes a record (session id, working folder, process id and start time), and a SessionEnd hook marks it ended. A record with no end mark, whose process is gone, is a chat that was open when it was cut off.
- A clean end can be told from a kill only through the SessionEnd `reason` in Claude Code. Inferred from the binary: the user paths (`/exit`, Ctrl+D, the exit prompt after Ctrl+C) end with `prompt_input_exit`, and signal, closed-terminal and crash paths end with `other`. Codex always reports `other`, so it cannot tell them apart.
- SessionEnd probably does not run on a power loss or hard kill (nothing can run). On a reboot or logoff, Microsoft documents that interactive console programs are terminated before the logoff and shutdown control events are sent, so the hook is unlikely to run there either. Treat "no SessionEnd record" as the signal for these cases, and test it.
- On a console window close, Windows gives the process about 5 seconds (`CTRL_CLOSE_EVENT`). Claude Code's own default budget for SessionEnd hooks is 1.5 seconds, and Codex's is 1 second (maximum 3). Keep the hook to one small file write.
- Claude Code resume by id works from any folder (documented, since 2.1.223), but still run it in the recorded folder so the chat keeps its project. Codex resume by id is untested here, and its picker and `--last` filter by the current folder unless `--all` is given.
- The chat transcripts hold the working folder and a timestamp on conversation lines, but no end marker. They show where a chat lived and when it was last active, not whether it was open.

## Claude Code

### Session files

Observed on this machine (2.1.332): `~/.claude/sessions/` holds one `<pid>.json` per running interactive chat, plus a companion `<pid>.<64 hex characters>.key` file. Three chats were running and three of each file existed. Each JSON file carries: `pid`, `sessionId`, `cwd`, `startedAt` (epoch milliseconds), `procStart` (the process creation time as a Windows FILETIME string), `version`, `peerProtocol`, `peerFeatures`, `kind` (`interactive`), `entrypoint` (`cli`), `pidDomain`, `messagingSocketPath` (a named pipe), `name`, `nameSource`, `nameSince`, `status` (seen: `busy`, `waiting`), `updatedAt`, `statusUpdatedAt`, and `waitingFor` while waiting. Compared with the earlier finding (2.1.294), the version, peer, name, status and timestamp fields are additions.

The `status`, `updatedAt` and `statusUpdatedAt` fields show the file is rewritten as the chat changes state. `procStart` plus `pid` is a stable identity for the process: a recycled pid has a different `procStart`. The installed binary contains the same pid-plus-start-time identity check (observed in the bundled code).

Earlier finding (2026-10-08, 2.1.294, not repeated here): the file is deleted on graceful exit, including when the Warp terminal quits; a newly started `claude` also deletes stale ones; only a hard kill leaves it. I did not re-verify this on 2.1.332 because it would require killing or closing a chat. Re-verify by killing a disposable chat and listing the folder before starting any other `claude`.

This file is not documented in the Claude Code docs; treat its shape as internal and subject to change. No changelog entry searched (by keyword) describes `sessions/*.json`.

### Transcripts

Documented: transcripts are JSONL at `~/.claude/projects/<project>/<session-id>.jsonl`, where `<project>` is the working directory with non-alphanumeric characters replaced by `-`. Names longer than 200 characters are cut to 200 and a hash of the full path is appended. Retention is 30 days by default (`cleanupPeriodDays`). The entry format is internal and changes between versions. Source: https://code.claude.com/docs/en/sessions (section "Where transcripts are stored").

Observed (2.1.332, one recent transcript, structure only): lines have a `type`. Conversation and system lines (`user`, `assistant`, `attachment`, `system` with subtypes such as `turn_duration` and `stop_hook_summary`) carry `timestamp` (ISO 8601 UTC), `cwd`, `sessionId`, `version`, `entrypoint` and `gitBranch`. Metadata lines (`mode`, `permission-mode`, `session-owner`, `last-prompt`, `ai-title`, `tools-used`, `file-history-snapshot`) carry `sessionId` but no timestamp or cwd. No line type that marks a clean end was seen, and the last line of a running chat was a `tools-used` metadata line. So the file shows the working folder and the time of the last conversation line, nothing about whether the process still existed.

The `cwd` in a transcript is the folder at the time of that line. The docs say `/cd` moves a session to the new folder's project storage (https://code.claude.com/docs/en/sessions), so the folder encoded in the transcript's directory name can be newer than the folder at start.

### Hooks and SessionEnd reasons

Documented hook events (34 listed) include `SessionStart` and `SessionEnd`; others relevant here are `Stop`, `StopFailure`, `CwdChanged`, `UserPromptSubmit` and `Notification`. Source: https://code.claude.com/docs/en/hooks.

Common input fields for every hook: `session_id`, `transcript_path`, `cwd`, `permission_mode`, `hook_event_name`.

SessionStart (documented): adds `source` (`startup`, `resume`, `clear`, `compact`, `fork`), and optionally `model`, `agent_type`, `session_title`. On `resume` or `fork` it also gets `seconds_since_last_response`, `context_tokens`, `prompt_cache_likely_expired` and `estimated_cache_write_usd` (2.1.251 and later). The hook payload has no process id; a hook script finds the chat process through its own parent process chain.

SessionEnd (documented): adds `reason`. Values:

| reason | meaning (documented) |
| --- | --- |
| `clear` | session cleared with `/clear` |
| `resume` | session switched through interactive `/resume` |
| `logout` | user logged out |
| `prompt_input_exit` | user exited while prompt input was visible |
| `other` | other exit reasons |
| `bypass_permissions_disabled` | removed in 2.1.234, no longer sent |

Source: https://code.claude.com/docs/en/hooks (section SessionEnd). The installed 2.1.332 binary lists exactly the five current values (observed).

Observed in the binary (inferred): the shutdown routine defaults its reason to `other`. The exit-from-prompt state machine passes `prompt_input_exit`. Signal handlers for SIGINT, SIGBREAK, SIGTERM (exit code 143) and SIGHUP (exit code 129), a closed or errored stdin or stdout, and uncaught exceptions all go through the same routine with the default reason, so they report `other`. This agrees with the earlier observation that quitting Warp gives `other`.

Timeout (documented): SessionEnd hooks share a default 1.5 second budget, applied on exit, `/clear` and interactive `/resume`. A per-hook `timeout` raises the budget, up to 60 seconds. `CLAUDE_CODE_SESSIONEND_HOOKS_TIMEOUT_MS` overrides it explicitly. The shutdown routine also arms a failsafe of at least 5 seconds (observed in the binary). Exit code 2 from a SessionEnd hook cannot block the exit. Source: https://code.claude.com/docs/en/hooks.

Changelog entries that affect reliability (https://github.com/anthropics/claude-code/blob/main/CHANGELOG.md):
- 1.0.85 introduced SessionEnd.
- 2.1.74 made the timeout configurable through `CLAUDE_CODE_SESSIONEND_HOOKS_TIMEOUT_MS` after hooks were killed at 1.5 s.
- 2.1.268 fixed that variable not extending hooks that have no per-hook `timeout`.
- 2.1.79 fixed SessionEnd not firing on interactive `/resume`.
- 2.1.300 fixed SessionEnd hooks sometimes not running when exiting while a background command still runs.
- 2.1.327 fixed failing SessionEnd hooks at `/clear` and `/resume` showing nothing.
- 2.1.46 fixed orphaned processes after terminal disconnect on macOS, and 2.1.144 fixed a crash when closing the terminal while attached to a background session. Neither says the hook runs on a terminal close.

Does SessionEnd run on each kind of close? The docs do not say. What can be reasoned:
- Hard kill, power loss: no. No code runs.
- Console window close (`CTRL_CLOSE_EVENT`): Microsoft documents that the system sends it to every process on the console and allows about 5 seconds (hung-app timeout) before terminating the process. Claude Code runs on Bun, and I could not confirm how Bun maps this event. Node is believed to map window close to SIGHUP (stated from recall; the Node page was not fetched), and the Claude binary has a SIGHUP handler that runs the normal shutdown, so the hook probably runs if the signal is delivered within the time allowed. Unverified.
- Logoff and shutdown events: Microsoft documents that `CTRL_LOGOFF_EVENT` is received only by services, and that interactive applications are terminated at logoff and shutdown before those events are sent. So an ordinary chat in a terminal will probably not run SessionEnd on a reboot. Unverified on this build.
- Terminal app crash: the console host ends, the child's stdin and stdout break. The binary treats a broken stdin or stdout as a shutdown trigger, so the hook may run with `other`, if the process lives long enough. Unverified.

Sources for the Windows behavior: https://learn.microsoft.com/en-us/windows/console/handlerroutine and, for Node's SIGHUP mapping, https://nodejs.org/api/process.html#signal-events.

### Ended by the user vs killed

- Hook route (best available): a SessionEnd record with `reason` `prompt_input_exit` means the user ended the chat at the prompt. `other` means a signal, closed terminal, broken pipe or crash. No SessionEnd record at all means the process was cut off without any code running (hard kill, power loss, probably reboot). `clear` and `resume` mean the session continues under a new or different session id, so the old id was left on purpose; do not reopen it.
- Whether `/exit`, Ctrl+D and the double Ctrl+C all reach `prompt_input_exit` is inferred from the binary, not run. A one-time test in a disposable chat settles it.
- File route: the per-session file is deleted on a graceful exit (earlier finding), so a leftover file means "not graceful" but cannot distinguish a user quit from a kill, because both a user quit and a quit of the terminal app removed it in the earlier test.
- Transcript route: nothing in the file distinguishes the two cases.

### Resume

Documented: `claude --resume <id>` (or a name, or the absolute path to the transcript). With an id it searches the current project and its git worktrees, then every other project on the machine. Before 2.1.223 only the current project and its worktrees were searched (https://code.claude.com/docs/en/cli-reference, `--resume` row). Documented limit: the cross-project search resolves the id only when exactly one other project holds a transcript with messages for it; a hand-copied duplicate gives "No conversation found" (https://code.claude.com/docs/en/sessions, "Resume by session id or name").

Other documented behavior: resuming restores the permission mode in a terminal (not `bypassPermissions`), but not launch flags such as `--mcp-config`, `--add-dir`, `--settings` and `--tools`; pass those again. A tool that was mid-run when the process ended is not rerun. If the session's own worktree is gone, it resumes in the current folder. `--session-id <uuid>` sets the id of a new session (must be a valid UUID); with `--resume` or `--continue` and `--fork-session` it sets the id of the fork (2.0.73). Sources: https://code.claude.com/docs/en/sessions and https://code.claude.com/docs/en/cli-reference.

Sessions started with `claude -p`, or the SDK, are left out of the picker and `--continue` but can be resumed by id.

## Codex

### Session files

Observed (0.172.0 installed): rollouts are at `~/.codex/sessions/YYYY/MM/DD/rollout-<timestamp>-<id>.jsonl`. The first line is `session_meta`. Its payload has `id`, `session_id`, `timestamp`, `cwd`, `runtime_workspace_roots`, `originator`, `cli_version`, `source` (seen: `exec`; the interactive value was not sampled), `thread_source`, `model_provider`, `history_mode`, `context_window` and `git`. In the one sample read, `id` and `session_id` differed; which one `codex resume` takes was not checked, so confirm before using either. Other line types seen: `turn_context`, `world_state`, `compacted`, `token_usage_record`, `inter_agent_communication_metadata`, `response_item`, and `event_msg` subtypes `task_started`, `task_complete`, `turn_aborted`, `token_count`, `item_completed`, `thread_settings_applied`.

There is no shutdown or session-end event in the sample (60 most recent rollouts, about 300 turns). `task_started` without a following `task_complete` or `turn_aborted` marks an interrupted turn, not an open chat.

An index file, `~/.codex/session_index.jsonl`, maps thread ids to names and update times (observed; undocumented).

### Lock files

Documented in source: `codex-rs/rollout/src/writer_lock.rs` (https://github.com/openai/codex/blob/main/codex-rs/rollout/src/writer_lock.rs). Each running thread takes an exclusive operating-system file lock on `~/.codex/thread-writer-locks/<threadId>.lock` (try-lock; another writer gets `WouldBlock`). The file is zero length. When the writer guard is dropped normally, it removes the file, after taking a shared coordination lock (`.coordination.lock`). Before a new writer acquires its lock, it sweeps the directory: any lock file it can lock immediately is stale, and is removed. If the coordination lock is busy at drop time, the file is left for the next writer.

What this means for a trace: the operating system releases the lock when the process dies, but the file stays. After a hard kill, power loss or terminal quit that did not run the drop, an unlocked `<threadId>.lock` file remains, and its name is the thread id. A lock that cannot be taken belongs to a live process. The file's modification time is the creation or last open time, not a heartbeat. It holds no folder; read the folder from the rollout's `session_meta`. The next Codex start removes unlocked files, so a collector must read the folder before any Codex starts, or keep its own record. Earlier finding: the file survives a terminal quit and is removed by the next `codex`. I could not check live: at the time of this research no Codex chat was running and the folder held only `.coordination.lock`.

### Transcripts

See session files. `cwd` is on the first line (`session_meta`) and in `turn_context` lines; timestamps are on every line. Whether `cwd` changes after a mid-chat folder change was not checked.

### Hooks and SessionEnd reasons

Documented (https://learn.chatgpt.com/docs/hooks, formerly developers.openai.com/codex/hooks): events include SessionStart, SessionEnd, Stop, UserPromptSubmit, PreToolUse, PostToolUse, PreCompact, PostCompact, SubagentStart, SubagentStop and others. Every command hook gets `session_id`, `transcript_path`, `cwd`, `hook_event_name`, `model`. SessionStart adds `source` (`startup`, `resume`, `clear`, `compact`, `fork`). SessionEnd adds `reason`, "currently always `other`" (also in source: `codex-rs/hooks/src/events/session_end.rs`, constant `SESSION_END_REASON = "other"`).

Trust: hooks outside managed policy must be reviewed and trusted before they run; trust is tied to the hook's hash; new or changed hooks are skipped until trusted through `/hooks`. `--dangerously-bypass-hook-trust` skips this for one invocation. A changed plugin script needs a new review. Hooks live at `%USERPROFILE%\.codex\hooks.json` (user) and `%ProgramData%\OpenAI\Codex\hooks.json` (system); a `commandWindows` field overrides the command on Windows.

Timeout: SessionEnd and Interrupt default to 1 second, maximum 3 seconds (documented, and constants in source). SessionEnd runs for the main thread when a still-open conversation is archived or deleted, when Codex closes normally, or after a conversation has been idle and not open in any connected client for 30 minutes. It runs synchronously and is advisory only. It does not run on a hard kill or power loss; behavior on a terminal close, crash or reboot is not documented.

### Ended by the user vs killed

Hooks cannot tell them apart, since the reason is always `other`. Lock-file route: a clean end removes the lock file; a kill leaves it (until the next start). A leftover unlocked lock file therefore means "not ended cleanly", which includes a terminal quit that skipped the drop (earlier finding). Whether a user's `/exit` or Ctrl+C always runs the drop was not tested.

### Resume

Observed from `codex resume --help` (0.172.0): `codex resume [SESSION_ID] [PROMPT]`; the id is a UUID or a session name, and UUIDs take precedence. `--last` continues the most recent session; `--all` disables the folder filter and shows a folder column; `--include-non-interactive` adds non-interactive sessions. Documented for `codex exec resume`: `--last` is scoped to the current folder, and `--all` widens it (https://learn.chatgpt.com/docs/developer-commands). The pages read do not say whether resume by an explicit id works from another folder. To be safe, start it in the recorded folder, or pass `-C <folder>` (the global `--cd` flag; not confirmed to apply to resume).

## By kind of close

"Hook fires" is for a SessionEnd hook. Entries marked "unverified" come from documentation and code reading, not from running that close.

| Kind of close | Claude Code trace | Codex trace | Does SessionEnd fire |
| --- | --- | --- | --- |
| Reboot forced by an OS update | Possibly a leftover `sessions/<pid>.json` and `.key` file, if the process was killed before it could clean up. Transcript unchanged. | Possibly a leftover unlocked `.lock` file. Rollout unchanged. | Probably not. Microsoft says interactive programs are terminated before the shutdown event is sent. Unverified. |
| Power loss, hard shutdown | Leftover `sessions/<pid>.json` (earlier finding for hard kill). | Leftover unlocked `.lock` file (lock released by the operating system, file stays). | No. |
| Terminal app crash | Unverified: either a leftover `sessions` file, or a clean-up through the broken stdin and stdout path with reason `other`. | Unverified: leftover `.lock` file or clean drop. | Maybe, with `other`. Unverified. |
| User closes the terminal tab | Window close sends a console close event (about 5 s allowed); likely SIGHUP path, reason `other`. Earlier finding: file removed when a terminal app quit. | Earlier finding: lock file survives a terminal quit and is removed by the next `codex`. | Claude Code: probably yes, `other`. Codex: unknown. Unverified. |
| User quits the terminal app normally | Earlier finding (Warp): file removed, reason `other`. | Earlier finding: lock file survives. | Claude Code: yes, `other` (earlier observation). Codex: unknown. |
| User ends the chat (`/exit`, Ctrl+D, Ctrl+C twice) | File removed. Reason probably `prompt_input_exit` (inferred from the binary). | Lock file removed (clean drop; not tested). | Yes. Claude Code: probably `prompt_input_exit`. Codex: `other`. |

## Unknowns

- Whether SessionEnd runs, and with what `reason`, on a window close, a terminal crash and a Windows restart, for each tool. Needs a disposable chat and a hook that appends a line to a file.
- Whether Bun, which hosts Claude Code, maps `CTRL_CLOSE_EVENT` to SIGHUP the way Node does, and how long Claude Code stays alive after it.
- Which reason `/exit`, Ctrl+D and the double Ctrl+C produce (all expected to be `prompt_input_exit`).
- Whether `sessions/<pid>.json` and the `.key` file survive each close on 2.1.332, and exactly when the next `claude` start removes them (earlier finding was 2.1.294).
- Whether the Codex lock is held while an interactive chat is idle at the prompt, and whether a terminal tab close runs the drop. No Codex chat was running during this research.
- Which of `id` and `session_id` in Codex `session_meta` is the id that `codex resume` takes, and whether resume by id from another folder works.
- Whether a SessionStart hook can reliably find the chat's process id (parent chain), on Windows, for use with the start-time check.
- Whether hooks are configured on this machine (not read, by instruction).

## Sources

- Claude Code hooks reference: https://code.claude.com/docs/en/hooks
- Claude Code sessions: https://code.claude.com/docs/en/sessions
- Claude Code CLI reference: https://code.claude.com/docs/en/cli-reference
- Claude Code changelog: https://github.com/anthropics/claude-code/blob/main/CHANGELOG.md
- Codex hooks: https://learn.chatgpt.com/docs/hooks
- Codex command reference: https://learn.chatgpt.com/docs/developer-commands
- Codex source, writer lock: https://github.com/openai/codex/blob/main/codex-rs/rollout/src/writer_lock.rs
- Codex source, SessionEnd: https://github.com/openai/codex/blob/main/codex-rs/hooks/src/events/session_end.rs
- Windows console control handler and timeouts: https://learn.microsoft.com/en-us/windows/console/handlerroutine
- Node signal events (SIGHUP on Windows): https://nodejs.org/api/process.html#signal-events
- Local observation: installed Claude Code 2.1.332 binary, `~/.claude/sessions/`, `~/.claude/projects/`, `~/.codex/sessions/`, `~/.codex/thread-writer-locks/`, `codex resume --help`.
