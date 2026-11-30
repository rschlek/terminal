# Codex session hooks for the open-chat record (2026-11-30)

Question: Can the open-chat record and the restore bring back Codex CLI chats the way they
bring back Claude Code chats, and what must be installed for it?

Versions checked: Codex CLI 0.172.0 (npm package `@openai/codex`), Windows 11. Source read at
tag `rust-v0.172.0` of `openai/codex` (commit `3d86e43b075adeba2193ec5c22ac92f55afd82e6`).
Source references below are `path:line` in that tree; prefix
`https://github.com/openai/codex/blob/rust-v0.172.0/` for a link.

Labels: "documented" means the Codex docs say it (URL given). "Source" means read from the
tagged source, not run. "Observed" means seen on a machine at the versions above. "Inferred"
means concluded from source without running it. No interactive Codex chat was started for this
research; the live test steps are at the end.

## Summary

- Codex chats can come back, with two limits that come from Codex. The record and the restore
  now handle them (ticket 1062).
- Limit 1: Codex runs a chat's hooks in the process that holds its session. Since
  `daemon_auto_start` (stable, on by default) that is a shared background server
  (`codex app-server`), not the chat in the Warp tab, so a hook cannot find its tab and the
  record leaves such a chat out. A chat is recorded only when it runs without that server:
  `--no-daemon`, or a launch the server cannot take, such as a `-c` override of anything but a
  feature flag.
- Limit 2: Codex sends SessionEnd only when the chat is ended inside Codex. A Warp quit or a
  tab's X kills it with no end (inferred: the CLI installs no handler for SIGHUP or the console
  close). So a Codex chat with no end comes back, an X-closed one included, and one with an end
  stays closed. Codex chats are kept out of the burst rule that reads Claude Code's ends.
- The hook's `session_id` is the id `codex resume <id>` takes for a chat (a root thread).
  Resume by id works from any folder but asks which folder to use when the current one
  differs, so the restore runs it in the recorded folder, as it already does.
- On Windows the chat process is the native `codex.exe` that the npm `node.exe` launcher
  starts; the hook's parent chain is `cmd.exe` -> `codex.exe` -> `node.exe` -> the tab's shell
  -> Warp, which the record's existing walk handles.

## Where hooks live and their format

- Documented (https://learn.chatgpt.com/docs/hooks, "Where Codex looks for hooks"): the user
  file is `$CODEX_HOME/hooks.json` (by default `~/.codex/hooks.json`); hooks may also be
  declared inline under `[hooks]` in `config.toml`.
- Source: the file is `<config folder>/hooks.json`, parsed as `HooksFile`
  (`codex-rs/hooks/src/engine/discovery.rs:391-397`). `HooksFile` has only `description` and
  `hooks`, and rejects unknown top-level fields (`codex-rs/config/src/hook_config.rs:12-19`).
- Source: when one layer has hooks in both `hooks.json` and `config.toml`, Codex loads both and
  warns "loading hooks from both ... prefer a single representation for this layer"
  (`codex-rs/hooks/src/engine/discovery.rs:184-194`).
- Source: `hooks` maps event names (`SessionStart`, `SessionEnd`, ...) to matcher groups
  (`codex-rs/protocol/src/hooks.rs:8-38`); a group is `{ "matcher"?, "hooks": [...] }`
  (`codex-rs/protocol/src/hooks.rs:140-146`); a command handler is `{"type": "command",
  "command", "commandWindows"?, "timeout"? (seconds), "async"?, "statusMessage"?}`
  (`codex-rs/protocol/src/hooks.rs:148-172`). Documented the same under "Config shape".
- Source: on Windows `commandWindows` replaces `command` when present
  (`codex-rs/hooks/src/engine/discovery.rs:669-671`).
- Source: SessionEnd's timeout defaults to 1 s and is clamped to 1-3 s; other events default
  to 600 s (`codex-rs/hooks/src/events/session_end.rs:20-23`,
  `codex-rs/hooks/src/engine/discovery.rs:959-980`). `async` is ignored for SessionEnd
  (`codex-rs/hooks/src/engine/discovery.rs:687`). Documented: "`SessionEnd` and `Interrupt` use
  `1` second by default and support up to `3` seconds."
- Documented ("Review and trust hooks"): new or changed hooks are skipped until trusted through
  `/hooks`; trust is recorded against the hook's current hash.

## How a hook command runs

- Source: with no shell configured, the command runs as `%COMSPEC% /C "<command>"` on Windows
  (`cmd.exe` when COMSPEC is unset) and `$SHELL -lc "<command>"` elsewhere (`/bin/sh` when SHELL
  is unset) (`codex-rs/hooks/src/engine/command_runner.rs:448-475`, `:503-526`). On Unix it
  starts in a new session; on Windows it is placed in a job object
  (`command_runner.rs:286-292`, `:476-479`). The parent process stays the Codex process.
- Source: the working folder is the session's cwd (`command_runner.rs:283-284`); documented:
  "Commands run with the session `cwd` as their working directory."
- Source: the hook's environment is a snapshot of the hosting process's own environment
  (`codex-rs/hooks/src/registry.rs:84`, `command_runner.rs:488-499`), so the agent menu's
  `AGENT_MENU_ENTRY` and `AGENT_MENU_MODE` reach it when the session runs in the chat's process.

## When SessionStart and SessionEnd fire, and what they carry

- Documented (https://learn.chatgpt.com/docs/hooks, "Common input fields", "SessionStart",
  "SessionEnd"): every command hook gets `session_id`, `transcript_path`, `cwd`,
  `hook_event_name` and `model`; SessionStart adds `source` (`startup`, `resume`, `clear`,
  `compact`, `fork`) and its matcher applies to `source`; SessionEnd's `reason` "is always
  `other`" (also `codex-rs/hooks/src/events/session_end.rs:24`).
- Source: SessionStart is queued when the session is created
  (`codex-rs/core/src/session/session.rs:2198`) and runs inside the first turn
  (`codex-rs/core/src/session/turn.rs:412`, `codex-rs/core/src/hook_runtime.rs:133-157`): with
  the chat's first prompt, not when the chat opens. A chat that never gets a prompt is not
  recorded. Subagents get SubagentStart instead (`hook_runtime.rs:137-157`).
- Source: SessionEnd runs during session shutdown (`codex-rs/core/src/session/handlers.rs:420`,
  `codex-rs/core/src/hook_runtime.rs:456-497`). Documented: it runs when a still-open
  conversation is archived or deleted, when Codex closes normally, or after 30 idle minutes with
  no connected client.
- Inferred: a Warp quit or a tab close sends no SessionEnd. The CLI installs no handler for
  SIGHUP or the Windows console close (none in `codex-rs/tui/src` or `codex-rs/cli/src`); the
  only SIGHUP and Ctrl+C handling is in the standalone app-server's serve loop
  (`codex-rs/app-server/src/lib.rs:232-260`, used at `:1111`). With no handler, SIGHUP and
  `CTRL_CLOSE_EVENT` end the process at once, before any shutdown. On Windows the npm launcher
  keeps `node.exe` as the parent and forwards signals with `child.kill`
  (`codex-cli/bin/codex.js:247`), which there ends the child outright. This matches an earlier
  observation that Codex's thread lock file survives a terminal quit
  (docs/research/2026-11-28-chat-traces-after-close.md, "Codex").

## The session id and resume

- Source: a root thread's session id is its own thread id; resumed threads keep the id from the
  rollout's `session_meta`; only subagents inherit the root's id
  (`codex-rs/core/src/session/session.rs:1009-1018`). Hooks pass `sess.session_id()`
  (`codex-rs/core/src/hook_runtime.rs:485`).
- Observed: in local rollouts, `session_meta.id` and `session_meta.session_id` differ only for
  subagent threads (`"source":{"subagent":...}`), and are equal for root threads. The one sample
  in the 2026-11-28 research that differed was a subagent.
- Source: `codex resume <uuid>` reads that thread by id with no folder filter
  (`codex-rs/tui/src/lib.rs:749-781`). When the current folder differs from the session's, it
  asks which folder to use (`codex-rs/tui/src/session_resume.rs:84-134`). Observed in
  `codex resume --help` (0.172.0): `codex resume [OPTIONS] [SESSION_ID] [PROMPT]`, and the
  options include `--no-daemon`.

## The shared background server

- Source: `daemon_auto_start` is stable and on by default
  (`codex-rs/features/src/lib.rs:1173-1177`). The interactive CLI then starts or reuses a local
  `codex app-server` and attaches to it as a client (`codex-rs/tui/src/startup_orchestration.rs:572-576`,
  `:618-650`); an already running server is reused even without auto-start
  (`codex-rs/tui/src/lib.rs:467-502`, `:1019-1053`). The server process runs as
  `codex app-server ... --listen unix://`, with `--managed-daemon` when the binary supports it
  (`codex-rs/app-server-daemon/src/backend/pid.rs:393-402`,
  `codex-rs/app-server-daemon/src/backend/pid_start.rs:109-134`).
- Source: sessions, and with them the hook runtime, live where the app server runs
  (`codex-rs/core/src/session/session.rs:1717`). With the server, hooks run as its children,
  with its environment, so their parent chain does not pass the chat's tab.
- Source: the CLI uses its embedded server instead with `--no-daemon`, `--oss`, `--profile`,
  workload identity, `CODEX_EXEC_SERVER_URL`, a custom config loader, `--strict-config`,
  `--dangerously-bypass-hook-trust`, or any `-c`/`--config` override other than feature flags
  and `tui.fullscreen_transcript` (`codex-rs/tui/src/daemon_startup.rs:60-125`).
  Documented (https://learn.chatgpt.com/docs/developer-commands): `--no-daemon` runs "the
  interactive CLI without the shared background server."
- Source: on Unix the npm launcher replaces itself with the native binary (`process.execve`), so
  no node process stays above the chat (`codex-cli/bin/codex.js:237-242`).

## What the record does with this

- A codex SessionStart is recorded from the nearest codex process above the hook when a Warp
  process is above it with no other agent in between (the existing rule). A codex process whose
  arguments show the background server (`--managed-daemon`, or `app-server` as its first
  argument) is skipped with that reason. Windows snapshots carry no arguments, so there the
  server is skipped by the existing walk: its parent is the chat that started it (a nested
  codex) or is gone (no Warp above).
- The selector judges codex records apart from the burst rule: no end means due, an end means
  closed. A Codex chat closed with its tab's X therefore comes back once.

## Unverified, for the live test

- That a Warp quit and a tab's X send no SessionEnd for a Codex chat (inferred above).
- That SessionStart reaches `restore-record.ps1` through `cmd.exe /C` within its timeout on a
  real chat, and that the chain walk finds `codex.exe` and Warp.
- How long a login shell (`$SHELL -lc`) takes on macOS and Linux before the record script runs;
  a slow profile could push SessionEnd past its 1 s default (the timeout can be raised to 3 s).
- Side conversations in the TUI workspace (`tui_workspace`, on by default) were not checked: if
  one runs SessionStart in the same process with a new id, the record would take it as the
  tab's chat.

## Sources

- Codex hooks: https://learn.chatgpt.com/docs/hooks (read 2026-11-30)
- Codex command reference: https://learn.chatgpt.com/docs/developer-commands (read 2026-11-30)
- Codex source, tag `rust-v0.172.0`: https://github.com/openai/codex/tree/rust-v0.172.0
- Local: `codex --version`, `codex resume --help`, the installed `@openai/codex` package, the
  `session_meta` lines of local rollouts.
