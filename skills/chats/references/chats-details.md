# Chats - details

Reference for the `chats` skill: what it reads, the exact rules for open and due,
how a chat is reopened, how `open` starts a new one, why a tab can open in a new
Warp window and what the script does about it, and the tests.

## What it reads

The script reads, and never writes, the agent menu's files in the per-user
agent-menu folder (`%LOCALAPPDATA%\agent-menu` on Windows,
`${XDG_CONFIG_HOME:-~/.config}/agent-menu` on macOS and Linux, `AGENT_MENU_DIR`
when set): the open-chat record in `open-chats/`, `agents.yaml`, and
`restore-state.txt`. It does so through the plugin's own agent-menu scripts,
loaded from `../../agent-menu/scripts/` next to it, not through the copies
installed in that folder:

| Windows | macOS, Linux | used for |
| --- | --- | --- |
| `restore-due.ps1` | `restore-due.sh` | reading the record, the verdicts (due, closed, superseded, ...) |
| `restore-open.ps1` | `restore-open.sh` | the current Warp, the reopen tab config, the link, the env strip |
| `agent-config.ps1` | `agent-menu.sh` | `agents.yaml`, the session store and titles, the process snapshot |

Records are handled by their `harness` field, so a Codex record works like a
Claude Code one; only titles need a store reader, and only Claude Code's exists.

## Open

A record is open when all of these hold, as for the `(open)` mark in the agent
menu's Resume list:

- it is the newest record of its chat process (`chat_pid` and `chat_start`); an
  older session id of the same tab, left behind by a /clear, an in-chat /resume
  or a fork, is superseded;
- it has no `end`;
- a live process has the record's `chat_pid` and a start time within 2 s of
  `chat_start` (a missing start matches on the id alone), so a reused process id
  does not count.

One difference: the menu never marks the chat in its own tab, while `list`
counts the chat the script runs under as open (it is, after all) and marks it
`(this chat)`. That chat is found by walking the script's own parent processes.

A chat is also open, whatever its record says, when a live process's command
line resumes its session id:

- Claude Code: the whole id right after `--resume` or `-r`, or in
  `--resume=<id>`;
- Codex: the whole id as any argument after `resume`.

The match comes from `restore-due` (`Split-CommandLine` and `Test-ResumesChat`, or
`rd_resume_hits` in bash), which the agent menu's gone sweep uses for the same
question, so the two never disagree.

This catches a reopened chat whose record still shows the process from before:
a Claude Code SessionStart hook that did not update the record, or a Codex chat,
which is recorded only at its first prompt. Without it, `list` would call such a
chat due and `restore` would open a second copy. A process that is the chat
process of another chat's newest record does not count, since a /clear or an
in-chat /resume moves a tab to another chat but keeps the command line it started
with. Such a chat's title starts with `(record not updated)`.

The process table is one snapshot with each process's command line: CIM
`Win32_Process` on Windows, one `ps -A -o pid,ppid,lstart,args` call elsewhere.
Git Bash's `ps` has no `-o`, so under Git Bash nothing is open and no Warp is
found.

## Due

`restore-due`'s verdict against the current Warp: the nearest Warp process above
the script (the same walk the menu's restore does). With no `restore-state.txt`
(no automatic restore has run since setup) it passes `-LatestOnly`, so only the
Warp that closed last has due chats, as the menu's first restore does. Records
under the current Warp are running or were reopened already, so they are never
due. The full rule is in the agent-menu skill's `references/menu-details.md`,
"Which chats are due back".

A due chat whose process is alive is listed as open, not due, and `restore`
never reopens it. That happens when a second Warp instance runs: its chats are
recorded under the other Warp, so against this one they look like leftovers of
an earlier Warp.

## Reopening a chat

Each chat gets restore-open's self-deleting tab config,
`agent-menu-reopen-<session id>.toml` in Warp's `tab_configs` folder (first line
changed to say the chats skill wrote it), opened as `warp://tab_config/<name>`
(`Start-Process` on Windows, `open` on macOS, `xdg-open` on Linux) with every
`CLAUDE*` and `ANTHROPIC*` variable removed, 1.5 s apart. The config deletes
itself, changes to the chat's folder, sets `AGENT_MENU_ENTRY` and
`AGENT_MENU_MODE`, and runs the entry's resume line (the mode's, with a mode)
with the session id. A config Warp never opened is deleted by the menu's next
automatic restore.

Unlike the menu's restore, `restore` opens every chat in a new tab (the caller's
tab keeps its chat), does not prune the record, and does not store the Warp in
`restore-state.txt`. Like it, it stamps each chat whose link opened
(restore-due's `Set-ReopenStamp`, `rd_stamp_reopen` in bash): the record gets the
current Warp's process id and start, `last_start` now and `last_start_source`
`reopen`, and any end cleared. A Codex chat sends its first SessionStart only with
its first prompt, so without the stamp its record would keep the old Warp: the
agent menu's gone sweep would never look at it, and a chat closed with its tab's X
would come back at the next fresh Warp start. With it, the menu's next restore does
not bring a running chat back a second time, and the sweep marks one closed with
its X.

## Starting a new chat (open)

`open <folder or project> [<first prompt>] [--anyway] [--allow-new-window]`
starts a new chat in a new tab of the running Warp window. Exit codes: 0 opened,
1 refused, 2 bad arguments, 3 a chat is already open in that folder.

**The folder.** A plain name (no slash, backslash, colon, `~`, `.` or `..`) is
looked up first among the projects the agent menu's Project list shows: the
folders directly under `projects_root` in `agents.yaml`, dot-folders left out,
read by the menu's own function (`Get-ProjectList` in `agent-config.ps1`,
`list_projects` in `agent-menu.sh`). The name matches exactly, else ignoring case.
Otherwise, or when no project has that name, the argument is a path, relative to
the current folder, with a leading `~` for the home folder. A folder that does
not exist is refused, with the project names that contain the argument.

**The prompt** is one argument; newlines become spaces. An argument that starts
with `-` and holds no space is an option, so a prompt like `-v fails` still
counts as the prompt; `--` ends the options.

**Already open.** A chat is open in the folder when `list` would call it open
(the rules above, the calling chat included) and its record's folder is the same
folder: the same path ignoring case and a trailing separator on Windows; the
same path, or the same folder once links are resolved, on macOS and Linux. Then
`open` prints each such chat's `list` line (state, harness, session id, folder,
title) on stdout, says on stderr that `--anyway` opens a second one, opens
nothing and exits 3. The skill tells the agent to show the user that chat and
ask before running again with `--anyway`.

**Which chat.** A chat of the calling harness, set up as the calling chat was:

- The harness is the calling chat's own record's (`chats_self`) when the record
  has it; else Warp's per-pane `AI_AGENT` (a value starting `claude` or
  `codex`); else `CLAUDECODE` (Claude Code) or `CODEX_THREAD_ID` (Codex). With
  none of these it refuses.
- The entry and mode are `AGENT_MENU_ENTRY` and `AGENT_MENU_MODE` in the calling
  chat's environment, which every agent-menu launch, reopen and new-warp-chat
  tab sets. The entry's `new` line is used whole (the mode's `<mode>.new` when
  it sets one), its command included. A mode the entry does not list is dropped
  with a note, and an entry that is not in `agents.yaml` falls back to the
  harness's default with a note.
- Without an entry, the harness's default, as the new-warp-chat launcher
  resolves it: `agents.yaml`'s `claude` or `codex` block's `new` line, else the
  `commands` entry of Warp's standing tab config `<tab_configs>/<cmd>.toml`,
  each only when it runs that command, else the bare command.

The new tab records the entry and mode it ran (`AGENT_MENU_ENTRY`,
`AGENT_MENU_MODE`), so the new chat's record says how it was started. There is no
option to pick another entry.

**The launch.** On Windows `open` calls the `new-warp-chat` launcher
(`../../new-warp-chat/scripts/new-warp-chat.ps1`, the one `breakout` uses) in
process, with `-TabName chats-open`, `-LaunchCmd <harness>`, `-StartIn <folder>`,
`-Entry` and `-Mode` when the caller has an entry, and the prompt in a temp
`-SeedFile` (the launcher bakes it in with its tested quoting and deletes the
file). It relays the launcher's lines (the launch args and where they came from,
then the tab it opened). On macOS and Linux, where new-warp-chat has no script,
`open` reuses restore-open.sh's tab config writer (`ro_tab_config`, given the
name `chats-open`) and link opener (`ro_open_link`, `open` or `xdg-open`), the
ones `restore` uses: the config deletes itself, changes to the folder, exports
the entry and mode, and runs the line with the prompt as one single-quoted
argument. Both refuse outside a Warp tab; on Windows both go through the same
link check as `restore` (`--allow-new-window` to skip it).

**The variable strip.** Both platforms open the link with every `CLAUDE*` and
`ANTHROPIC*` variable removed from the process and put back after (new-warp-chat
does it itself on Windows, through restore-open's `Invoke-WithoutAgentEnv`, so
`breakout` gets it too; `ro_strip_agent_env` in a subshell on macOS and Linux).
The strip is defensive. A live probe (observed, 2026-12-03): a tab opened by
`warp://tab_config/...` from inside a chat that had nine `CLAUDE*` variables
inherited none of them, because the running Warp creates the tab from its own
environment. The variables can leak only when the link starts a new Warp
instead (no Warp holds the single-instance lock, the stray-window case below):
that Warp would carry the calling chat's variables, `CLAUDE_CODE_CHILD_SESSION`
among them, into every tab it opens.

## A tab in a new Warp window

A laptop test (observed): after a Warp restart, a `warp://tab_config/<name>`
link launched from a chat in the restarted Warp opened a new Warp window instead
of a tab in the existing one.

What Warp's source says (source-read, Warp's public repository at commit
`3a09ce1`; paths and lines from that commit):

- On Windows, Warp registers itself as the `warp://` handler with the command
  `"<warp.exe>" "%0"` (`app/src/app_services/windows/registry.rs`, lines 25 and
  61). Every link therefore starts a new `warp.exe` process with the link as its
  argument.
- That process calls `pass_startup_args_to_existing_instance`
  (`app/src/lib.rs`, lines 1211-1230; `app/src/app_services/windows/mod.rs`,
  lines 39-75). When another process holds the single-instance lock, a named
  mutex `Local\Warp<channel>_SingleInstance` (`Stable` for the release build), it
  forwards the link over a named pipe and exits. When no process holds it
  (`NoExistingInstance`), or forwarding fails, it keeps running as a second Warp.
- The lock is taken once, at startup: a Warp that finds the mutex already held
  closes its handle and never takes it later
  (`app/src/app_services/windows/single_instance_manager.rs`, `try_create_mutex`,
  lines 51-86; `SingleInstanceManager::new`, lines 98-100). A Warp that cannot
  start its pipe server also lets the lock go (lines 120-128).
- A second Warp started with a link first restores windows from Warp's saved
  state, then handles the link, and opens a fresh window only if it then has none
  (`app/src/lib.rs`, lines 3250-3270). In the instance that receives a
  `tab_config` link, `handle_tab_config_uri` (`app/src/uri/mod.rs`, lines
  822-868) opens a new window when the link carries `new_window=1|true` or no
  window is open, and otherwise adds the tab to the primary window
  (`get_primary_window`, lines 1294-1315: the quake window, else the active
  window, else the first window). It does not raise or focus the window.

So the most likely course of the laptop test (unverified): Warp was started
again while the previous Warp was still closing and held the lock, so the new
Warp never took it; once the old process exited, no process held the lock, and
the first link from a chat started a second Warp, which opened the tab in a
window of its own. Every later link then went to that second Warp, which now
held the lock. Other ways to the same result (source-read, less likely here): a
failed pipe server, an auto-update relaunch, or a Warp of another channel or a
development build (each channel has its own lock and its own link scheme; builds
without the release bundle never forward).

There is no link parameter that names an existing window; `new_window` only
forces a new one (source-read). What a caller can do is not fire a link that
would go astray, so on Windows `restore` and `open` check before the first link:

- that some process holds a Warp single-instance lock (`Local\Warp<channel>_SingleInstance`
  for the channels `Stable`, `Preview`, `Dev`, `Local` and `Oss`, opened with
  `Mutex.TryOpenExisting`, which never creates it);
- that no other Warp program with this Warp's file name runs beside it: a Warp
  process whose parent is not a Warp process (Warp's crash-recovery helper is a
  child of the Warp it watches, so it does not count).

On a problem it opens nothing and says why; `--allow-new-window` opens the tabs
anyway, and `--dry-run` reports what it would do. The fix is a clean restart of
Warp (quit, wait until no Warp process is left, start), after which the new Warp
holds the lock. On one machine with Warp running normally (observed), the lock
`Local\WarpStable_SingleInstance` existed and the processes were one `warp.exe`
under the desktop shell plus one child `warp.exe --crash-recovery-mechanism=...`,
and the check passed.

Other platforms (source-read): on macOS the system delivers a link to the running
app (`on_open_urls`, `app/src/lib.rs` line 3039), so this cannot happen. Linux
forwards links to the running Warp over D-Bus the same way, starting a second
Warp when that fails (`app/src/lib.rs`, line 1185). The lock there is the
session-bus name (Warp's app id, `dev.warp.Warp` for the release build), which
Warp asks for once at startup through zbus's connection builder, which always
sets `DoNotQueue` (`app/src/app_services/linux/mod.rs`, `DBusServiceHost::new`;
zbus 5.9 `connection/builder.rs`): a Warp started while the previous one still
owned the name never owns it, the same course as on Windows. `chats.sh` does not
check for it; the agent menu's restore at a fresh Warp start does (on both
platforms, through the probe above on Windows and `ro_link_lock` in
`restore-open.sh` on Linux), and sends every chat to the new Warp when no Warp
holds the lock (the agent menu's `references/menu-details.md`, One window).
`Test-WarpLinkLock` now lives in `restore-open.ps1`, which `chats.ps1` loads. The
chats skill's check probes every channel's lock, as before; the menu's restore probes
only Stable's, the one a `warp://` link reaches. `CHATS_WARP_LOCK` may hold
`{channel}`, which stands for each channel probed; a name without it is probed as
it is.

## Tests

`tests/test-chats.ps1` (Windows PowerShell 5.1) and `tests/test-chats.sh` (bash;
also under Git Bash) run the script as its own process against a temp folder:
fixture records under three Warp instances, a fake session store (one chat's
title from its mode's own store), `AGENT_MENU_ANCESTRY` and
`AGENT_MENU_PROCESS_SNAPSHOT` for the process table, and `AGENT_MENU_OPEN_LINK`
recording each link. They cover `list` (open and due, superseded, ended and
closed chats left out, a reused process id, this chat, outside Warp, the
first-restore limit, no record) and `restore` (the order, the 1.5 s spacing, the
configs written and then run against a probe, the env strip, the reopen stamp on
each reopened record with no other record changed or pruned, one chat
by id, the refusals, `--dry-run`, nothing due, bad arguments) and `open` (a
project by name in either case, a path with spaces and an apostrophe, a relative
path, a missing folder and an unknown project, the harness from the record and
from `AI_AGENT` and a refusal without either, the caller's entry with and without
its mode and an entry gone from `agents.yaml`, the prompt baked in, a chat
already open there and `--anyway`, outside Warp, bad arguments; the bash test
also the standing tab config fallback). Each `open` config is run against
functions standing in for the CLIs, which record the folder, the entry, the mode
and the arguments. The PowerShell test also covers the link check through two
test-only variables:
`CHATS_WARP_LOCK` names the mutex to probe instead of Warp's (the test holds one
itself), and `CHATS_WARP_PROCESSES` names a file of
`<pid><TAB><name><TAB><parent pid>` lines standing in for the Warp processes.
With `AGENT_MENU_OPEN_LINK` set, each check runs only when its variable is set.
