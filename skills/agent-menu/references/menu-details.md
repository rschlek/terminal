# Agent menu - details

Reference for the `agent-menu` skill: where its files live, the config format,
what the menu does, chats in tmux instead of Warp, the tab configs setup
writes, which chats come back when Warp starts and how, and the tests.

## Files

Everything the user or a tab config touches lives in one per-user folder,
outside the plugin directory (plugin installs are versioned and replaced on
update):

| OS            | folder                                         |
| ------------- | ---------------------------------------------- |
| Windows       | `%LOCALAPPDATA%\agent-menu`                    |
| macOS, Linux  | `${XDG_CONFIG_HOME:-~/.config}/agent-menu`     |

The `AGENT_MENU_DIR` environment variable overrides it (tests use a temp dir).
In that folder:

- `agents.yaml` - the config. Setup creates it from `templates/agents.yaml`
  only when it does not exist, and never rewrites it.
- `agent-menu.ps1` + `agent-config.ps1` (Windows) or `agent-menu.sh` - the
  menu, copied from the plugin and refreshed on every setup run, and by the
  menu itself when the plugin is updated (below).
- `restore-record.ps1` or `restore-record.sh` - the open-chat record's hook
  script, copied and refreshed with the menu.
- `restore-due.ps1` or `restore-due.sh` - picks the recorded chats that are due back
  at a fresh Warp start (below), copied and refreshed with the menu.
- `restore-open.ps1` or `restore-open.sh` - reopens those chats when the menu
  starts in a fresh Warp (below), copied and refreshed with the menu.
- `open-chats/` - the open-chat record: one `<session id>.json` per chat in a
  Warp tab, written from Claude Code's SessionStart and SessionEnd hooks, and
  tidied by restore-due's prune step.
- `restore-state.txt` - the Warp instance the last restore ran for, one
  `<warp pid><TAB><warp start>` line. Without it the next restore is a first
  restore (below).
- `restore-<pid>-<start ms>.lock` - the lock of the current Warp's restore; the
  next restore deletes it.
- `restore-log.txt` - what each restore decided, for finding out later why a chat
  did or did not come back: one block per fresh Warp start, the last 10 kept (below).
  Session ids, verdicts and times only, never what a chat holds. Safe to delete.
- `plugin-source.txt` - written by setup: the plugin folder the menu was
  copied from, the plugin's name and its version. Safe to delete; the menu
  then stops refreshing itself until setup runs again.
- `recent.tsv` - projects opened through the menu, newest first, one
  `<unix-seconds><TAB><path>` line each.
- `modes.tsv` - the mode last picked for each agent that has modes, one
  `<agent><TAB><mode>` line each.
- `backup/` - each standing tab config setup replaced, timestamped.

With `host: tmux` (below) only `agents.yaml`, `agent-menu.sh`,
`plugin-source.txt`, `recent.tsv` and `modes.tsv` are there.

## Settings files setup changes

Outside that folder and Warp's tab configs, setup (through
`scripts/user-settings.ps1` or `scripts/user-settings.sh`) edits a few files
the user owns. Each edit is a splice of its own lines (the rest of the file
keeps its bytes, key order, line ends and any BOM), is written only when
something changes, through a temp file renamed into place, and the first change
keeps the file as it was as `<file>.bak-agent-menu` next to it, never
overwritten.
`-Check` (`--check`) reports `would ...` lines and writes nothing.

- **The open-chat record's hooks** in each harness's own settings. Today that
  is Claude Code: `settings.json` in `CLAUDE_CONFIG_DIR` (default `~/.claude`,
  `%USERPROFILE%\.claude` on Windows), skipped with a note while that folder
  does not exist. One group is appended to `hooks.SessionStart` (timeout 30)
  and one to `hooks.SessionEnd` (timeout 5), creating `hooks` or the event key
  when missing:
  `{"hooks": [{"type": "command", "command": "powershell.exe", "args":
  ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
  "<menu folder>/restore-record.ps1", "claude"], "timeout": 30}]}` on Windows
  (the path with forward slashes), and `"command": "bash", "args": ["<menu
  folder>/restore-record.sh", "claude"]` on macOS and Linux. An event counts as
  done when any string in its list holds the script path, compared without
  regard to letter case or slash direction, so a hook added by hand is not
  duplicated. When the SessionStart hook is there with a numeric `timeout`
  below 30 (setup wrote 10 before), that number alone is raised to 30, so
  several chats starting at once (a restore after Warp starts) do not run out
  of time; a hook with no `timeout` has Claude Code's default and is left
  alone (`Set-JsonHookTimeout`, `json_raise_hook_timeout`). SessionEnd keeps
  5. A file that is not UTF-8, not valid JSON, or whose `hooks` (or
  event) has the wrong type is left alone with a `WARNING` line. The harnesses
  and their files are listed in one place (`Get-RecordHookTargets`,
  `record_hook_targets`); another harness is one more entry there.

  Codex: the folder is `CODEX_HOME` (default `~/.codex`,
  `%USERPROFILE%\.codex`), skipped with a note while it does not exist. When its `config.toml` already
  declares hooks inline (a `[[hooks.<Event>]]` or `[[hooks.<Event>.hooks]]`
  table, an event key under `[hooks]`, or a root `hooks.<Event>` key; the
  `[hooks.state."..."]` trust tables do not count), the hooks go there, since a
  `hooks.json` beside inline hooks makes Codex warn at every start: per event a
  blank line, `[[hooks.<Event>]]`, a blank line, `[[hooks.<Event>.hooks]]` with
  `type = "command"`, `command = ...` and `timeout = ...`, after that event's
  last table, else after the last hook table, with the hook tables' key indent.
  An event declared as a plain table or key, which a new array table cannot
  extend, gets a `WARNING` and the file is left alone. Otherwise the groups go
  in `hooks.json` (created when missing, as `{"hooks": {...}}` with no other
  top-level key), the same way as for Claude Code. The command is one string:
  `powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File
  "<menu folder>\restore-record.ps1" codex` (a TOML literal string, `'...'`) on
  Windows, `bash '<menu folder>/restore-record.sh' codex` on macOS and Linux;
  timeouts 30 (SessionStart, which Codex does not cap; its default is 600) and
  3 (SessionEnd, Codex's maximum there). An
  event counts as done when a `command`, `command_windows` or `commandWindows`
  string under it, in either file, names a `restore-record.` script and ends
  in ` codex`. When that SessionStart hook has a numeric `timeout` below 30
  (setup wrote 10 before), that number alone is raised to 30, in whichever of
  the two files holds it: in `config.toml` the `timeout = ...` line of its
  `[[hooks.SessionStart.hooks]]` table, keeping the line's spacing, a trailing
  comment and its line end (`Set-TomlHookTimeout`, `toml_raise_hook_timeout`);
  in `hooks.json` as for Claude Code. A Codex chat can start while Claude Code
  chats are starting, and each of their hooks runs PowerShell (or bash) plus a
  process query, so a run that takes about a second on its own can pass 10 s.
  SessionEnd keeps 3. Codex runs a new or changed hook only once the user
  trusts it in `/hooks`, and the trust is tied to the hook's hash, which covers
  its timeout (the `trusted_hash` under `[hooks.state."..."]` in
  `config.toml`), so after adding hooks, or raising a timeout, setup prints an
  `ACTION:` line asking for that (`-Check` says so too); until then Codex skips
  the changed hook.
- **Warp's own session restore off**: `restore_session = false` under
  `[general]` in `settings.toml` (`%LOCALAPPDATA%\warp\Warp\config`, `~/.warp`,
  `${XDG_CONFIG_HOME:-~/.config}/warp-terminal`; `WARP_SETTINGS_FILE` or
  `-WarpSettingsFile` overrides it). A `true` value is changed (a trailing
  comment kept), a missing key is added after the last line of `[general]`, and
  a missing `[general]` is appended; a root-level `general.restore_session` is
  edited in place. A missing or empty file means Warp has not been opened and
  onboarded, and Warp overwrites the file then, so setup leaves it alone and
  says to run setup again. Warp hot-reloads the file; a full quit and restart
  makes sure.

The report lines, prefixed `agent-menu setup:`, are `added the open-chat
record's Claude Code hooks (SessionStart, SessionEnd) to <file>` or `... are
already in <file>` (the same for `Codex`, which adds `ACTION: in Codex, run
/hooks and trust the open-chat record's hooks (SessionStart, SessionEnd);
Codex skips a new or changed hook until it is trusted`), `saved the previous
<file> as <file>.bak-agent-menu`, `raised the open-chat record's Claude Code
SessionStart hook timeout from 10 to 30 s in <file>` (the same for `Codex`,
which adds `ACTION: in Codex, run /hooks and trust the open-chat record's
hooks (SessionStart) again; a raised timeout changes a hook's hash, and Codex
skips a changed hook until it is trusted`), and
`turned off Warp's own session restore (restore_session under [general]) in
<file>; restart Warp if it does not pick the change up` or `... is already off
in <file>`.

Undo is by hand: delete the groups (or, in Codex's `config.toml`, the tables)
that name `restore-record.ps1` or `restore-record.sh` (or restore the backup if
nothing else changed since), and
turn Warp's "Restore windows, tabs, and panes on startup" back on if wanted.
Setup never turns Warp's restore back on, since it cannot know the earlier
value; the backup shows it. A later setup run adds both again.

## Config format

```yaml
projects_root: /path/to/projects

claude:
  args:
  new: claude {args}
  resume: claude {args} --resume

codex:
  args:
  new: codex {args}
  resume: codex resume {args}
  resume_all: codex resume --all {args}
```

Flat on purpose, so both scripts read it line by line with no YAML library:

- Top-level `key: value` lines; an agent block is `name:` alone on a line,
  followed by indented (two spaces by convention) `key: value` lines.
- Blank lines and lines starting with `#` are skipped.
- A value is everything after `key: `, **verbatim to the end of the line**:
  quotes are kept exactly as typed, and a `#` is part of the value - there are
  no inline comments, multi-line values, or escapes. Write the line as it
  would be typed at the prompt, e.g.
  `args: --config 'some_key="value"'`.
- `{args}` in a command line is replaced by the block's `args`; when `args` is
  empty, the placeholder and the spaces before it are dropped.
- `projects_root` is a path: surrounding quotes are removed and a leading `~`
  expands to the home folder.
- `host` (optional, top level): where chats run, `warp` (the default) or
  `tmux` (see Chats in tmux, below). Missing or empty is `warp`; for any other
  value the menu prints one line naming it and uses `warp`. The Windows menu
  ignores the key: `tmux` is not supported on Windows.
- `layout` (optional, top level): the home screen, `classic` (the default:
  Home, Resume, Project...) or `projects` (one list of folders; see The projects
  layout, below). Missing or empty is `classic`; for any other value the menu
  prints one line naming it and uses `classic`. The Windows menu ignores the key
  and always shows the classic screen.
- `status_command` (optional, top level; only with `layout: projects`): a command
  line whose output is the home screen's **Status** section, for example
  `status_command: uptime` (see The projects layout, below). Without the key
  nothing runs. The Windows menu ignores it.
- `recent_chats` (optional, top level; only with `layout: projects`): how many
  rows **Recent chats** has, 0 to 999; 5 when missing or empty. Chats at work or
  waiting for the user are shown past it, so with 0 the section holds only
  those. For any other value the menu prints one line naming it and uses 5. The
  Windows menu ignores it.
- `chat_state_command` (optional, top level; only with `host: tmux`): a command
  line that says what each open chat is doing (see Chat states, below), for
  example `chat_state_command: bash ~/.config/agent-menu/claude-chat-state.sh`.
  Without it every open chat is shown as idle. The Windows menu ignores it.
- `start_in` (optional, top level; no effect with `layout: projects`): `home` (the default) or `projects_root`,
  which adds a **Projects root** entry last on the home screen and opens
  **Resume** in the projects root (see the menu below).
- `home_folder` (optional, top level): the folder the menu treats as home for
  starting chats. **Home** starts there, and so does **Resume** with
  `start_in: home`; it does not change where Resume, Project... or Projects root
  open with `start_in: projects_root`. Unset or empty, it is the user's home
  folder, as before. Surrounding quotes are removed, and the value must be one
  of: `~` alone, `~/<folder>` (on Windows also `~\<folder>`), or a full path
  (on Windows drive-rooted, `C:\<folder>` or `C:/<folder>`, or UNC,
  `\\server\share\<folder>`; on macOS and Linux starting with `/`). Anything
  else, such as a relative path, an unexpanded `%VAR%` or `$VAR`, `~user`, or
  on Windows `\<folder>` or `D:<folder>`, is refused: the menu prints one line
  naming the value and the accepted forms, uses the home folder, and creates
  nothing. The menu works the path out from the text alone and touches the
  folder only when a chat is about to start in it (Home, or Resume with
  `start_in: home`): a missing folder is created then, and if it cannot be (a
  file in the way, no access, a share that is not there), the menu says so and
  starts the chat in the home folder. `-Entries` / `--entries`, `-NoLaunch` and
  the restore at a fresh Warp start never create or check it. Why it exists: Claude Code does not
  keep folder trust given in the home folder itself, so a chat started there
  asks for trust on every launch, and its SessionStart hook (the open-chat
  record) waits on that prompt. A plain folder inside the home folder, such as
  `home_folder: ~/chats`, keeps the trust once given. Pick a folder that is not
  a project and not under `projects_root`. Chats already recorded in the home
  folder still reopen there at a restore; only new chats move.
- Block keys: `new` (default `<name> {args}`), `resume`, `resume_all`
  (falls back to `resume`), the optional `new_project` (no default; see the
  project view), the optional `session_list` (`claude` or `off`; see the
  session list), the optional `sessions` (the session store's projects folder,
  when it is not the default), and the optional modes below. Any block name
  works as an agent name.
- A block key runs to the first colon, so it may hold dots and slashes (the
  mode-scoped keys below); a value still runs verbatim to the end of the line.

### Modes

One agent's tab can launch the same CLI in more than one way, for example
against another API backend or with another profile, and keep each one's
chats apart:

```yaml
claude:
  args: --some-flag
  new: claude {args}
  resume: claude {args} --resume
  mode: default
  mode: example.org/v1
  example.org/v1.new: other-launcher
  example.org/v1.resume: other-launcher --resume
  example.org/v1.sessions: ~/.other-profile/projects
```

- Each `mode: <name>` line adds a mode, in the order the menu cycles them.
  The first is the default. A mode name may hold any character but a colon.
- `<name>.<key>: value` replaces `<key>` in that mode, for `new`, `resume`,
  `resume_all`, `new_project`, `args`, `sessions` and `session_list`. A key a
  mode leaves out comes from the block (a mode's `resume_all` falls back to the
  mode's own `resume` first). `{args}` in a mode's line is the mode's `args`
  when set, else the block's; a line without `{args}` gets no flags, so a mode
  that runs another launcher does not inherit the block's flags.
- `sessions` is the projects folder of the Claude Code store that mode's
  Resume lists and reopens from (another `CLAUDE_CONFIG_DIR` keeps its chats
  under its own `projects` folder); quotes are removed and a leading `~`
  expands.
- The menu shows a mode line at the top of every screen, the selected mode in
  brackets (PowerShell colours the first mode cyan and any other magenta).
  **M** on the home screen and **Shift+M** in the project view and the
  session list (where a lower-case m is filter text) select the next mode;
  the footer lists the key. Picking a folder to reopen a chat in keeps the
  mode the chat was listed in. Switching in the session list reloads it from
  the new mode's store.
- The last mode picked is remembered per agent in `modes.tsv` and the menu
  starts in it; a remembered mode that is no longer listed falls back to the
  first.
- A block with no `mode:` lines has no modes: no mode line, no key, and every
  line as before. The new-warp-chat launcher launches the block's own lines,
  unless its caller names an entry and mode (`-Entry`, `-Mode`; the chats
  skill's `open` passes the calling chat's own).

The new-warp-chat launcher reads the same file: a block's `new` line (or
`resume` line for a resume) is how a new tab of that CLI is launched. It
ignores `new_project`.

## The menu

The tab config runs the menu with one argument, the agent's block name. This is
the classic layout; the projects layout, below, has another home screen.

- Home screen (Up/Down, Enter; Esc leaves a plain prompt), in this order:
  **Home** runs `new` in the home folder (`home_folder` when set) and is
  selected when the menu opens, so Enter alone starts a session there;
  **Resume** runs `resume_all` (else `resume`) in that same folder;
  **Project...** opens the project view.
- With `start_in: projects_root` and an existing `projects_root`, the home
  screen ends with **Projects root**, which runs `new` in `projects_root`
  itself and records nothing in `recent.tsv`. The order is then **Home**,
  **Resume**, **Project...**, **Projects root**, with Home still selected.
  **Resume** opens in `projects_root` instead of the home
  folder: an agent's resume list shows only the sessions started in the folder
  it opens in, so it opens where the menu's default sessions start. The list
  itself can be widened to all folders from inside it. Resuming inside one
  project (Tab in the project view) is unchanged. If the root is missing the
  entry is left out and Resume stays in the home folder (`home_folder` when
  set). **Home** still starts in the home folder (`home_folder` when set).
- Project view: the folders directly under `projects_root` (dot-folders
  skipped), recently opened first, then the rest alphabetically. Each row shows
  the folder name and, from a `project.yaml` in it, `scope` and `summary`
  (trailing `# comments`, quotes, and folded `>` / literal `|` values are
  handled). Type to filter by name, Up/Down, Enter starts `new` there, Tab
  toggles to `resume` there, Esc goes back.
- When the agent's block has a `new_project` line, the project view starts
  with a pinned `+ new project` row, in new mode only. The filter never hides
  it; it is selected first only when there are no project folders yet, and the
  view then opens even with an empty `projects_root`. Enter on it runs the
  `new_project` line in `projects_root` itself and records nothing in
  `recent.tsv`. Without the key the view is unchanged. Setup never rewrites an
  existing `agents.yaml`, so to turn the row on add the line to the agent's
  block by hand (the template carries it commented out), for example
  `new_project: claude {args} "Create a new project in this folder."`.
- With no `projects_root`, or one that does not exist, the Project entry says
  so and names the key to set; the other entries still work.
- The launch changes the tab's own shell to the folder, then runs the line, so
  when the agent exits the user is at a prompt in that folder.

### The projects layout

With `layout: projects` the bash menu's home screen is one list, with no Home,
Resume or Project... step in between, in these sections:

- **Status**, with a `status_command`: the first three lines the command prints,
  each cut to the width, without colors. The user's shell runs it, as it does a
  launch line, when the menu opens and again each time the menu comes back from a
  chat, never on a key; the menu waits for it. There is no section when it prints
  nothing, fails, or is still running after two seconds (it is then ended), and
  none on a terminal too short for it. It gets no input and cannot ask for any.
  For a menu that itself runs inside tmux, "comes back" is the moment it has
  switched to the chat, so the lines are as old as that.
- **Recent chats**, while there are any: the open chats and the closed ones in
  one list (see below).
- **Projects**, from here on. When the home folder (`home_folder` when set) is a
  folder directly in the projects root, it is the first row, marked `(default)`,
  and is not listed again. Any other home folder has a row of its own above this
  header, **Home (default)**, with a blank line after it. Either is the home
  entry below. The two paths are compared as they are written, so a home folder
  that reaches a project through a symbolic link keeps its own row.
- `+ new project`, when the agent's block (or mode) has a `new_project` line and
  the projects root exists. As in the project view it runs in `projects_root`,
  records nothing, and is never filtered out.
- The project view's folders, in the project view's order.

The top row that can be picked is selected when the menu opens. Typing filters
the list by name, ignoring case, as in the project view: a project, the default
one too, by its folder's name, a recent chat by its description, its project or,
when it is open, its session's name, the **Home (default)** row by `Home` or, with `home_folder` set,
that folder's name. The first row found is selected, an open chat before a
folder and a folder before a closed chat, so a project's name and Enter still
open the project. Letters are filter text, so **Shift+M**
cycles the modes here. Esc leaves the menu. `start_in` has no effect, and
without a projects root the list holds the home entry and says what to set.

This screen is in color, from the terminal's own basic colors: each header in its
own, the marks of the recent chats (green, yellow, dim), the home entry in
another, everything else in the default color, and the selected row in reverse beside its `>`.
With `NO_COLOR` set to anything but an empty value, or `TERM=dumb`, it has none.

**Recent chats** has a row for each chat: a mark, what the chat is about, its
project and when it was last active.

| Mark | Plain | The chat is | Last active | Enter |
| --- | --- | --- | --- | --- |
| `●` | `*` | open and working | `Now` | goes to it |
| `◐` | `?` | open, waiting for the user | `Now · waiting on you` | goes to it |
| `○` | `o` | open and idle | the time | goes to it |
| none | none | closed | the time | resumes it in its folder |

- The plain marks, and `-` and `...` for `·` and `…`, are used when the locale
  (`LC_ALL`, `LC_CTYPE`, `LANG`) is not UTF-8. A time is `Today, 2:40 PM`,
  `Yesterday, 7:48 PM` or `Mon Dec 28, 2:40 PM`.
- **Which chats.** Open chats are the ones in the menu's own tmux sessions, of
  every agent, so there are none without `host: tmux`; a chat open in another
  Warp tab is left out, since the menu cannot show it. Closed chats come from the
  session list's store for the selected mode, with that list's rules; there are
  none when the list is `off`. An open chat is not listed as a closed one too:
  it is known by the chat id the `chat_state_command` gives, or without one by its
  folder and title, which misses a chat whose terminal has no title yet. A chat
  that runs outside the menu's sessions counts as closed, as in Resume.
- **Order and number.** Working and waiting chats first, then the others, each
  part the last active first. `recent_chats` rows, and every working or waiting
  chat past that. A closed chat's time is that of its last message, not of its
  file, which an agent may touch while a chat is only open. When the rows do not
  fit the list scrolls with the selection. A filter also finds the open chats the
  number leaves out.
- **What it is about.** An open chat: the title its agent gave the terminal,
  without a leading status mark; when that is empty, the host's name or only the
  agent's name, the chat's title in the store, else the project. A closed chat:
  its title in the session list.
- **Project** is the folder in the projects root the chat was started in or
  below, `home` for the home folder, and the folder's own name elsewhere. On a
  narrow terminal the column is left out.
- **All chats** opens Resume: the session list of every folder, or without one the
  `resume_all` line in the home folder. With `host: tmux` a chat whose id is known
  is marked `(open)` there, and Enter goes to it instead of opening it twice; Tab
  still opens a second copy elsewhere, after asking.
- With `host: tmux` the section is read again every two seconds and the selection
  stays on its chat, also when that chat ends and becomes a closed one. In a Warp
  tab it is read when the list is shown.

Enter on the home entry or a project opens that folder's screen:

- **New chat**, selected first, runs `new` there.
- Then the folder's past chats, newest first, from the session list's store and
  with its rules (below): at most 40, filtered by typing, `(open)` chats marked
  and asked about, **Enter** reopening a chat in the folder it was started in
  and **Tab** in another one. `New chat` is never filtered out. A project has the
  chats started in its folder or anywhere below it, a row saying `in <folder>`
  for one started below; the home entry has only the chats started in that
  folder itself, since the projects may lie below it.
- When the session list is `off` for the block or the mode there are two rows,
  **New chat** and **Resume**, which runs the `resume` line (not `resume_all`)
  in that folder, as Tab and Enter do in the project view.
- **Shift+M** cycles the modes and reads the new mode's chats. **Esc** goes back
  to the list as it was left.

A project counts as opened, for the order of the list, when a chat is started or
reopened from its screen, except with Tab. Chats started anywhere else (in the
projects root itself, as `+ new project` does, or in a folder outside it) are
not in this layout; the classic layout's Resume lists them, and so does the
agent's own resume command.

### The session list

An agent's own resume picker lists only the chats of the folder it opens in,
so chats started inside projects do not show up from the home folder or the
projects root. For an agent whose block has `session_list: claude`, **Resume**
opens the menu's own list instead: the past chats of every folder, newest
first, read from Claude Code's session store. A block named `claude` gets it
when the key is absent; every other block gets `off` (Codex lists every folder
itself with `codex resume --all`), and `session_list: off` keeps the agent's
own picker for `claude` too. Existing configs need no change.

- Each row: the title, the folder (relative to `projects_root` when under it,
  else the full path; the root itself shows as its full path), the age of the
  last activity, and the git branch when the chat recorded one (a detached or
  non-repository `HEAD` is left out).
- Type to filter on title and folder, Up/Down, Esc goes back.
- **Enter** changes to the folder the chat was started in and runs the
  block's `resume` line with the session id appended (for
  `claude {args} --resume`: `claude {args} --resume <id>`). The home folder
  and the projects root are folders like any other: a chat started there
  reopens there.
- **Tab** opens the project view to pick another folder and reopens the chat
  there instead (Claude Code reopens a chat from any folder; the chat's file
  stays where it is). Esc there goes back to the list. Tab needs a projects
  root. Nothing is recorded in `recent.tsv`.
- With no readable chats (no store, or nothing left after the skips below),
  Resume runs `resume_all` (else `resume`) in its folder, as without the list.
- A chat still running in another tab shows `(open)` before its title. The
  list starts on the newest chat that is not open: after a tab is closed by
  accident that is the chat just closed, so Resume and Enter bring it back.
- **Enter** or **Tab** on an `(open)` chat asks first: `y` opens a second
  copy anyway, any other key goes back to the list. A Warp tab cannot be
  focused from a script, and a second copy writes to the same transcript, so
  the menu neither refuses nor opens it silently.

How the store is read (Claude Code's on-disk format): the store is
`<config dir>/projects`, the config dir being `CLAUDE_CONFIG_DIR` or
`~/.claude`. Each chat is one `<projects>/<folder>/<session-id>.jsonl`;
subfolders (subagent transcripts) are never entered. The folder name encodes
the working folder lossily, so the real one comes from the file: the first
`"cwd"` in its first 40 lines (a chat resumed elsewhere records the new folder
in later lines, so the first one is the original). Only the head (256 KB, 4 MB
when no folder turns up there) and the last 64 KB of a file are read. The
title is the last `ai-title` in the tail, else the last `last-prompt`, else the
first user message's text, cut to 60 characters. The newest 40 chats by file
time are listed. Left out: a file with no user message, a chat whose folder no
longer exists, and chats in temp folders or the Windows system folder.

How `(open)` is decided: from the open-chat record (`open-chats/`, read with
restore-due's functions) and one process snapshot (CIM `Win32_Process` on
Windows, one `ps -A` call elsewhere), matched in memory. A chat is open when
its record is the newest of its chat process (not superseded after a /clear
or an in-chat /resume), has no `end`, and a live process has the record's
`chat_pid` with a start time within 2 s of `chat_start` (a missing start
matches on the process id alone), so a process id reused by a later process
does not count. A chat whose process is an ancestor of the menu itself is the
menu's own tab and is never marked. With no records folder, no restore-due
script next to the menu, or no record that could be open, nothing is marked
and no snapshot is taken. Git Bash's `ps` has no `-o`, so the bash menu marks
nothing there. The marks are read each time Resume is picked; on Windows the
snapshot is taken on a background runspace while the session store is read,
since the CIM query alone takes about half a second. Only this list is
marked: an agent without it (Codex by default) shows its own picker.

### Self-refresh

Plugin updates install a new plugin folder; they do not touch the menu copy
in the per-user folder. So setup records where the copy came from in
`plugin-source.txt`, and at every start the installed menu looks for a newer
version of that plugin: the recorded folder itself (a checkout updated in
place), and, when that folder is named after its version (plugin caches keep
one folder per version, and may delete old ones), its sibling version folders.
The newest one whose manifest (`.claude-plugin/plugin.json`, else
`.codex-plugin/plugin.json`) names the same plugin and has a higher version
wins: the menu copies its scripts over the installed ones, rewrites the record,
and runs the new copy with the same arguments. Versions compare numerically
(`1.10.0` is newer than `1.9.9`). With no record, nothing newer, or any
failure, the menu runs as it is, without a message. `agents.yaml`, the tab
configs and `recent.tsv` are never touched. A menu copy installed before this
feature has no record; run setup once to start it.

Non-interactive modes, for checking a config edit:
`agent-menu.ps1 <agent> -Print new|resume|resume_all|new_project`,
`agent-menu.ps1 [<agent>] -List` (with an agent whose block has `new_project`,
the pinned row comes first), `agent-menu.ps1 <agent> -Entries` (the home
screen's entries in order, `<key><TAB><folder>`; the `resume` row's folder is
where Resume opens; in bash, with `layout: projects`, `home` and then one
`project` row per folder), `agent-menu.ps1 <agent> -Sessions` (the session list,
`<id><TAB><folder><TAB><branch><TAB><title>`, with `(open) ` before the title
of a chat open in another tab, empty when the list is off),
`agent-menu.ps1 <agent> -Modes` (the agent's modes in order,
`<mode><TAB><* when remembered, else empty><TAB><session store>`),
`agent-menu.ps1 <agent> -NoLaunch` (runs the menu, prints instead of
launching); `agent-menu.sh --print <agent> <kind>`,
`agent-menu.sh --list [<agent>]`, `agent-menu.sh --entries`,
`agent-menu.sh --sessions <agent>`, `agent-menu.sh --modes <agent>`,
`agent-menu.sh --running` (the running chats of `host: tmux`,
`<session><TAB><attached or detached><TAB><agent><TAB><folder>`),
`agent-menu.sh --recent <agent>` (the rows of Recent chats, `<working, waiting,
idle or closed><TAB><session, or a closed chat's id><TAB><project><TAB><last
active, unix seconds><TAB><the same in words><TAB><description>`). With
modes, `-Print`, `-Sessions`, `-List` and the menu use the remembered mode;
`-Mode <name>` (`agent-menu.sh --mode <name> ...`, first) uses another one
without saving it.

## Chats in tmux

With `host: tmux` the bash menu is for a machine reached over SSH, with no Warp
on it. Every screen works as above; what differs is where a chat runs and what
happens after it.

- **Setup.** `setup.sh --host tmux` writes `host: tmux` into the config when it
  creates it, installs the menu script and `claude-chat-state.sh`, and records the
  plugin source. It skips
  the restore scripts, the Warp tab configs, the open-chat record's hooks and
  Warp's settings, and prints the command that starts each menu; `--check` says
  the same and whether tmux is there. An existing config is never rewritten: a
  `--host` that differs from it is reported, and without the flag its own `host`
  line decides what setup does. After changing the line by hand to `warp`, run
  setup again to add the Warp parts. Setup removes nothing an earlier Warp setup
  added.
- **Starting it.** `bash '<menu folder>/agent-menu.sh' <agent>`, in the SSH
  session or as its command (`ssh -t <server> ...`). It prints nothing for a
  shell to evaluate, so the `eval` form of a tab config works too. To have it
  open at every SSH login, in `~/.bash_profile` or `~/.zprofile`:
  `[ -n "$SSH_TTY" ] && [ -z "$TMUX" ] && bash '<menu folder>/agent-menu.sh' claude`.
- **A chat's session.** Each launch (Home, Resume, Project..., `+ new project`)
  starts a detached session on the user's default tmux server, in the chat's
  folder, and attaches to it. The session is named after the folder, `home` for
  the home folder itself; every run of characters other than ASCII letters,
  digits, `_` and `-` becomes one `-` (tmux allows no dot or colon in a name),
  and `-2`, `-3`, ... is added while a session of that name exists. The user's
  own shell runs the launch line, not as an interactive shell: aliases and
  shell functions are not there, so a line that needs one names a script, or
  says `bash -ic '...'` itself. The chat gets the menu's `PATH`; other variables
  come from the tmux server, as in any tmux session.
- **Running chats** (`layout: classic`; with `layout: projects` they are in
  Recent chats, above). While any chat runs, the home screen starts with this list:
  session name, `attached` or `detached` (whether any terminal shows it now),
  agent, and the folder it started in, the last one attached to first and
  selected. A title the agent gave its terminal follows the folder. It lists the chats of every agent's menu, and only those: the menu
  marks its sessions with the tmux user option `@agent_menu 1`
  (`@agent_menu_agent` holds the agent's block name). The list is read again
  every two seconds. Enter attaches, also when another terminal is attached.
- **Coming back.** Detaching, or the chat ending, brings the menu back; Esc on
  the home screen leaves it for the prompt. The menu clears the screen when it
  starts and each time it comes back, so nothing tmux or a login printed stays
  above it, and leaves the scrollback alone; after a launch that failed it does
  not, so that the message can be read. (In a Warp tab only `layout: projects`
  clears the screen, when it starts.) A chat that fails within 10 seconds
  waits for Enter first, so its message can be read. On its own sessions the
  menu sets tmux's `destroy-unattached` and `remain-on-exit` off and sets
  `detach-on-destroy`, whatever the user's `tmux.conf` says.
- **The menu inside tmux.** When `$TMUX` is set the menu switches its tmux client
  to the chat instead of nesting an attach, and the client comes back to the
  menu's pane when the chat ends. Detaching there leaves tmux altogether, as it
  does in any session; to go back to the menu with the chat still running,
  switch to the last session (`Ctrl+B L` with the default keys).
- **Chat states.** The optional `chat_state_command` prints one line for each open
  chat it knows, `<tmux session id><TAB><working, waiting or idle><TAB><last
  active, unix seconds><TAB><chat id>`. The session id is tmux's own (`$3`); the
  chat id is what the `resume` line takes, and may be left out. The user's shell
  runs it, without input, each time the open chats are read, and it has one
  second; make it faster than that, since the menu waits for it. A chat without a
  line, and every chat when the command fails or is too slow, is idle, with
  tmux's time of the last key or attach. For more than one agent CLI, name a
  script that prints the lines of each.
- **Claude Code's states.** `claude-chat-state.sh`, installed beside the menu with
  `host: tmux`, is such a command. It reads tmux's panes, the process table and
  `<config dir>/sessions/<pid>.json`, the small file Claude Code keeps for each
  running chat (seen in 2.1.358; not a documented interface), and prints no title
  or message. A menu that refreshed itself from an older version gets the file when
  setup runs once more. A chat is working during a turn, which includes its helper agents,
  and while a command it started still runs. An MCP server is told from such a
  command by the word `mcp` in its command line; one without it makes its chat
  look like it is working all the time.
- **Not there.** The restore at a fresh Warp start, the open-chat record and,
  without a `chat_state_command` that gives chat ids, the `(open)` marks in the
  session list: picking a chat there that still runs then opens a second copy on
  the same transcript.
- **Without tmux** the menu says so in one line when it starts, and runs each
  chat directly in its own terminal, then comes back.
- Chats outlive the SSH connection, not a restart of the machine; past chats are
  in Resume. Where systemd-logind has `KillUserProcesses=yes` (off in most
  distributions), it ends tmux at logout.

## Tab configs

Setup writes `<tab_configs>/<agent>.toml` (UTF-8, no BOM) for each agent; the
tab_configs folder is Warp's (`%APPDATA%\warp\Warp\data\tab_configs`,
`~/.warp/tab_configs`, `${XDG_DATA_HOME:-~/.local/share}/warp-terminal/tab_configs`)
unless `WARP_TAB_CONFIGS_DIR` is set. The command each tab runs:

- Windows (Windows PowerShell):
  `& '<menu folder>\agent-menu.ps1' claude`.
  It runs in the tab's session, so `Set-Location` sticks. The execution policy
  must allow local scripts; setup warns when it would not, and changing it is
  the user's decision.
- macOS, Linux (bash or zsh):
  `eval "$(bash '<menu folder>/agent-menu.sh' claude)"`.
  A child process cannot change its parent's directory, so the menu draws on
  the terminal and prints two lines, `cd -- '<folder>' && export
  AGENT_MENU_ENTRY='<agent>' AGENT_MENU_MODE='<mode>' && <command>` and
  `unset AGENT_MENU_ENTRY AGENT_MENU_MODE`, which the tab's own shell
  evaluates. fish needs a different form and is not covered.

Every launch, on every platform, carries two environment variables to the
chat: `AGENT_MENU_ENTRY` (the agent block it was launched from) and
`AGENT_MENU_MODE` (the mode, empty without one). The open-chat record's
SessionStart hook stores them. The menu clears them once the chat exits; the
`new-warp-chat` launcher sets them for its tab.

An existing tab config that already launches the agent with flags is reported
by setup, which can carry those flags into the new config's `args`.

## Which chats are due back

`restore-due.ps1` (Windows) and `restore-due.sh` (macOS, Linux) read the open-chat
record and print the chats a fresh Warp start reopens. The caller passes the Warp
instance running now: its process id and its start time in UTC ISO-8601, the pair the
record keeps in `warp_pid` and `warp_start`.

`restore-due.ps1 -WarpPid <pid> -WarpStart <start> [-LatestOnly] [-Prune] [-Explain] [-Log]`,
`restore-due.sh --warp-pid <pid> --warp-start <start> [--latest-only] [--prune] [--explain] [--log]`. Each due
chat is one line, `<session id><TAB><harness><TAB><folder><TAB><entry><TAB><mode>` (the
mode empty when there is none), UTF-8 with LF line ends. `-Explain` prints
`<verdict><TAB><session id><TAB><why>` for every record instead, then
`skipped<TAB><file><TAB><why>` for each file that is not a record. Exit code 0, or 2 on a
bad argument.

The rule:

1. **Records.** Each `*.json` in `open-chats/` that is a whole JSON object with a usable
   session id, harness, folder, first and last start and Warp process id is a record.
   Anything else (empty, partial, garbage) is skipped and never deleted. So is a record
   whose session id, harness, folder, entry or mode holds a tab or a line break, which
   the output cannot carry. An end time that cannot be read counts as no end.
2. **One chat per tab.** Records with the same chat process (`chat_pid` and
   `chat_start`) are one tab: a /clear, an in-chat /resume or a fork gives the tab a new
   session id and leaves the old record behind, often with no end. The record with the
   latest `last_start` is the tab's chat; the others are superseded, never due.
3. **Warp instances.** A record belongs to the Warp instance of its `warp_pid` and
   `warp_start`. Start times within 2 s count as the same, since restore-record.sh
   records whole seconds; a missing start matches on the process id alone. A new Warp
   that gets the old one's process id back (common after a restart) is a new instance.
   Records under the current instance are running or were reopened already, so they are
   never due.
4. **Each earlier instance on its own:**
   - A chat the gone sweep marked (`end_reason` `gone`, below) is closed outright, Codex or
     not, and left out of every bullet after this one: the sweep saw its chat process gone
     while that Warp still ran, so it was closed with its tab's X (or its end hook did not
     land), and its `end` is the time of the sweep, not of a close. Counted as an end, a
     sweep a few seconds before a quit would fall in the quit's burst and bring the chat back.
   - Codex chats (harness `codex`) next, apart from the rest of this rule: Codex sends a
     SessionEnd only when the chat is ended inside Codex (`/exit`, `/quit`, Ctrl+C, Ctrl+D),
     never when Warp closes the tab or quits. A Codex chat with an end was closed by the user
     and stays closed; one with no end is due, including one closed with its tab's X, which
     looks the same. The bullets below read only the other chats, so a Codex chat's missing
     end never makes a quit look like a cut-off.
   - A chat with no end is due: Warp was force-killed, crashed, lost power or went down
     with a Windows restart (none of these fires SessionEnd), or the chat's end hook
     failed.
   - The last burst is the instance's latest end plus every end within 5 s before it.
     The laptop test measured three chats ending within 0.3 s on a quit and within 25 ms
     on a window close, and five ends at once took about 0.55 s under the record script.
     A tab's X fires its end 1 to 2 s after the click, and a live X close ended 22 s
     before the quit that followed. 5 s is about nine times the widest spread measured
     and well inside that gap. A tab closed less than 5 s before a quit comes back,
     which costs one click; a narrower window risks leaving out a chat of the quit.
   - When every chat has an end, Warp was quit (or its last window or its only tab was
     closed, or it updated itself): the chats in the last burst are due. An earlier end
     was a tab's X or one of several windows, so that chat stays closed. The only open
     tab closed is a burst of one, so it comes back.
   - When some chats have no end, Warp was cut off. A lone end in the last burst was a
     tab's X before the cut-off and stays closed. Two or more ends in the last burst are
     read as a quit in which the other chats' end hooks failed, so they come back,
     unless a chat with no end started after the burst began: Warp then ran on, the
     burst was a window being closed, and it stays closed. A quit of two chats where one
     end hook failed looks exactly like an X close before a force-kill; it is read as
     the X close, and the ended chat is still in Resume.
5. **Age.** A record of an earlier instance last active (its later of last start and
   end) more than 30 days before the current Warp started is expired, due or not:
   Claude Code keeps a chat's transcript for 30 days by default (`cleanupPeriodDays`)
   and cannot resume it after.
6. **Order.** The due chats of every instance come back in the order they were first
   opened (`first_start`, a tie by session id).
7. **Latest only.** With `-LatestOnly` (`--latest-only`), which the menu passes on a
   first restore, only the earlier instance active last (the latest start or end among
   its records) keeps its due chats. The due chats of older instances get the verdict
   `older`. Without it, a first restore after setup would bring back every quit of the
   last 30 days that the record happens to hold.

**Pruning and carry-over.** `-Prune` (`--prune`) acts on the same verdicts: it deletes
the closed, superseded, older and expired records of earlier instances and clears `end` (not
`end_reason`) on each due one. Records under the current instance, files that are not
records, and a file a hook rewrote after it was read are left alone. The restore passes
it once per fresh Warp start, and that is what keeps carry-over right: a reopened chat's
record moves to the new instance, so a later start may see only part of an old instance,
and once its closed records are gone and its due ones have no end, whatever is left of it
is due however much came back. A chat that fails to come back is therefore due again at
the next fresh start, until it comes back or expires. `-Explain` calls a record with no
`end` but an `end_reason` "carried over". Without `-Prune` the script only reads.

**The restore log.** `-Log` (`--log`) appends one block to `restore-log.txt` in the
agent-menu folder before the prune, so it shows each record as it was when judged:

```
restore <time> warp <new Warp pid>
<TAB><session id><TAB><harness><TAB><verdict><TAB>end=<end or -><TAB>end_reason=<or -><TAB><why>
```

one line per record in first-start order, and keeps the last 10 blocks. It holds no
folder and nothing a chat said. Writing it is best effort: a log that cannot be written
(a folder in its place, a full disk) changes nothing else. The restore passes `-Log`
on every fresh Warp start.

Dot-sourced (`. restore-due.ps1`) or sourced (`. restore-due.sh`), the script only
defines its functions, for the menu to reuse: `Read-OpenChats [<folder>]` (the records as
objects), `Get-ChatTabs <records>` (one per tab; sets `superseded_by` on the rest),
`Test-SameProcess <pid> <start ms> <pid> <start ms>`, `Get-ChatVerdicts` and
`Get-DueChats <records> <warp pid> <warp start ms> [-LatestOnly]`, `Invoke-ChatPrune
<verdicts>`, `ConvertTo-EpochMs <time>`, `Write-RestoreLog <verdicts> <warp pid>`,
`Set-ReopenStamp <id> <warp>`, `Split-CommandLine` and `Test-ResumesChat <args> <harness>
<id>` (whether a command line resumes a chat; the chats skill uses it too),
`Invoke-GoneSweep <records> <warp> <table>` and `Invoke-MenuSweep`; in bash
`rd_read_open_chats <folder>` (fills the `CR_*` arrays), `rd_chat_tabs` (sets `CR_SUP`),
`rd_same_process`, `rd_verdicts <warp pid> <warp start ms> [latest]` (sets `CR_VERDICT` and
`CR_REASON`), `rd_order`, `rd_prune`, `rd_iso_ms`, `rd_ms_iso`, `rd_write_log`,
`rd_stamp_reopen`, `rd_resume_hits` (the chats skill uses it too), `rd_gone_sweep` and
`rd_menu_sweep`. The script's header lists the fields.

## The gone sweep

The rule above reads the ends the hooks wrote, and some closes write none: Codex sends no
SessionEnd when a tab is closed with its X; a Codex chat the restore reopened sends no
SessionStart until its first prompt, so its record still names the Warp it came from; and a
Claude Code SessionEnd can be lost on a machine short of CPU, since Windows ends a closed
tab's processes 5 s after it signals the close. Without an end, such a chat looks cut off
and comes back at the next fresh start although the user closed it.

So restore-due also checks, while Warp runs, whether a recorded chat's process is still
alive, and marks the ones that are not: `end` is set to now and `end_reason` to `gone`,
which the rule above reads as closed. It runs at two moments:

- **When the menu starts**, after any restore. On Windows on a background runspace, so
  the menu draws at once; the menu waits for it (5 s at most) before it exits. In bash it
  runs in line.
- **After a SessionStart** in the record hook, once the chat's own record is written, on
  the process table the hook's walk has just read (Windows; one WMI query that also reads
  command lines, at no measurable cost). In bash, one `ps -A` call, made only when a record
  could be marked. On Windows the hook skips the sweep when every record was written in
  the last 60 s, since none of them could be marked then.

What it marks: a Claude Code or Codex record with no `end`, whose `warp_pid` and
`warp_start` name the Warp running now (found by walking up from the menu or the hook, as
the record does), and whose chat is gone. A chat is alive when a process has its
`chat_pid` with a start within 2 s of `chat_start` (a start that cannot be read counts as
a match), or when any process's command line resumes its session id (the whole id after
`--resume`, `-r` or in `--resume=<id>` for Claude Code; the whole id as any argument after
`resume` for Codex), which is how a reopened Codex chat that has not sent its SessionStart
yet stays alive. A command line that cannot be read could be that one, so a chat whose own
process is gone also counts as alive while any live process of its harness (`claude` for
Claude Code; `codex`, or the `node` that hosts it, for Codex) has an empty or unreadable
command line (Windows gives none for an elevated process; `ps` shows `[name]`). It leaves
alone a record last started (or reopened) less than 60 s ago,
records of earlier Warps (the rule above judges those), and a file a hook rewrote after it
was read. When in doubt it marks nothing: no process table (the query failed or returned
nothing), a table that does not hold the running Warp with its start time, no Warp above
the caller, or a test that injects the ancestry without a table. The menu takes no process
table at all unless some record could be marked and its Warp still runs; in bash, one
`grep` call first picks the records with `"end": null`, so only those are read.

Warp's undo close (`general.undo_close`, on by default, a 60 s `grace_period`) keeps a
closed window's sessions running until the grace period ends, so the user can undo the
close. Seen live on 2026-12-02 on Windows: after a window was closed, its Claude Code and
Codex processes ran on for about 60 s. The Claude Code chat then wrote its own end, and
the next menu start after that marked the Codex chat gone. A sweep inside that minute
correctly marks nothing, since the chats still run. One consequence: a chat closed less
than about a minute before a quit still runs at the quit, ends with it, and comes back.

A gone record under the current Warp still shows as running in `-Explain` (`current`); at
the next fresh start it is closed, and the prune deletes it. A chat resumed later writes
its record again through SessionStart, which clears the mark.

## Restore at a fresh Warp start

When the menu starts in a tab of a Warp that has not been restored for yet, it reopens
the chats that are due back instead of showing its home screen. `restore-open.ps1`
(Windows) and `restore-open.sh` (macOS, Linux) do the work; the menu loads the one
beside it at every interactive start. The decision record
`docs/decisions/2026-11-28-how-open-chats-come-back.md` has the recipe and why.
Warp applies the default tab config only to a new tab (+ or Ctrl+T), never to its
startup window, which is a plain shell; so the restore runs in the first menu tab
opened after Warp starts.

- **Fresh start.** A Warp instance is its process id and start time.
  `restore-state.txt` holds the instance the last restore ran for. The menu first asks
  whether that process still runs with that start time (one small file read and one
  process lookup). If it does, this tab is in that Warp: the normal menu. Only if it
  does not does the menu walk up its parent processes to the nearest Warp process, by
  the open-chat record's rule, and compare that. No Warp above the menu (another
  terminal), or the same instance: the normal menu.
- **One tab restores.** Two tabs can start the menu at almost the same moment. The tab
  that creates `restore-<pid>-<start ms>.lock` for the current Warp restores; the file
  is created exclusively, so a second tab fails to create it and shows the normal menu.
  The winner writes the current Warp to `restore-state.txt` (a temp file renamed into
  place), so later tabs take the quick check, and deletes the lock files of earlier
  Warps.
- **Which chats.** restore-due picks the due chats for the current Warp and prunes the
  record once, on the same verdicts. With no `restore-state.txt` yet (the first restore
  after setup, or after the file was deleted) it runs with `-LatestOnly`, so only the
  Warp that closed last comes back and older leftovers are pruned.
- **The other chats.** Each due chat after the first, in the order first opened, gets a
  tab config `agent-menu-reopen-<session id>.toml` in Warp's `tab_configs` folder,
  which is opened as `warp://tab_config/<name>` (`Start-Process` on Windows, `open` on
  macOS, `xdg-open` on Linux), 1.5 s apart. Opened that way, each tab joins the current
  window, in order, while the running Warp holds its single-instance lock (One window,
  below). The link is opened with every `CLAUDE*` and `ANTHROPIC*` variable
  removed, since a chat's own variables would otherwise reach the new tab's chat. The
  config's folder is in its `directory` field, and its one command first deletes the
  config file (so nothing is left in Warp's + menu), then changes to the folder, sets
  `AGENT_MENU_ENTRY` and `AGENT_MENU_MODE` to the chat's entry and mode, and runs the
  entry's resume line with the session id. On Windows:
  `Remove-Item -LiteralPath '<config>'; Set-Location -LiteralPath '<folder>'
  -ErrorAction Stop; $env:AGENT_MENU_ENTRY = '<entry>'; $env:AGENT_MENU_MODE =
  '<mode>'; <resume line> <id>; Remove-Item Env:\AGENT_MENU_ENTRY,
  Env:\AGENT_MENU_MODE`; on macOS and Linux `rm -f -- '<config>'; cd -- '<folder>' &&
  export AGENT_MENU_ENTRY='<entry>' AGENT_MENU_MODE='<mode>' && <resume line> <id>;
  unset AGENT_MENU_ENTRY AGENT_MENU_MODE`. A config Warp never opened is deleted at the
  next restore.
- **The first chat.** The menu's own tab then runs the first chat's resume line, in its
  folder and with the same two markers, so it becomes that chat.
- **One window.** A `warp://` link reaches the running Warp only when some Warp holds
  Warp's single-instance lock: on Windows the named mutex
  `Local\Warp<channel>_SingleInstance`, on Linux the session-bus name `dev.warp.Warp`
  (one per channel; Warp asks for it once, without queueing). A Warp started while the
  previous one was still closing never takes it, so with no holder the first link starts
  a second Warp with a window of its own and every later link joins that one; the first
  chat, run in the menu's tab, would be left alone in a window hidden behind the new one.
  The chats skill's `references/chats-details.md` has Warp's source for this. So before
  the first link the restore probes the lock: `Test-WarpLinkLock` on Windows (the probe the
  chats skill's link check uses, `Mutex.TryOpenExisting`), and `ro_link_lock` on Linux
  (`NameHasOwner` through `busctl`, `gdbus` or `dbus-send`). Each channel has its own lock
  and its own link scheme, and the restore's links are always `warp://`, the Stable build's
  scheme, so the restore probes only Stable's lock (`Local\WarpStable_SingleInstance`,
  `dev.warp.Warp`): a Preview or Dev Warp holding its own cannot take the link. While
  some Warp holds it, or when the probe cannot tell (macOS, where the system hands a link
  to the running app, so this cannot happen; no session bus or no D-Bus tool), the restore
  runs as above, unchanged. With no holder, every chat goes by link, the first one first,
  and after that first link the restore waits up to 15 s for a Warp to hold the lock before
  it sends the next (one sent sooner would start yet another Warp). It then takes that Warp
  as the new one (on Windows the one Warp program, not a child of a Warp, started since the
  link; on Linux the bus name's owner), stamps every chat into it and stores it in
  `restore-state.txt`, so a menu tab opened in the new window does not restore again. The
  menu's own tab runs none of the chats: it says where they went and shows the normal menu.
  If the new Warp cannot be told apart, the chats still all go by link, and the state and
  stamps stay with the menu's Warp. If no Warp holds the lock 15 s after the first link,
  the first chat is not stamped (its link may have opened nothing), the others are not
  sent, and every chat stays due; the message says so. Before each later link the lock is
  probed again (no added wait), and when no Warp holds it any more the unsent chats are not
  sent and stay due. Where it is uncertain whether a chat opened, it stays due: a chat that
  does not come back is worse than a rare second copy. `-NoLaunch` on Windows reports the
  split and changes nothing.
- **The reopen stamp.** Each chat whose tab was opened (and the first chat) moves to the
  running Warp at once: its record gets that Warp's `warp_pid` and `warp_start`,
  `last_start` now and `last_start_source` `reopen`, and any end cleared, as its own
  SessionStart would do. A Codex chat sends that SessionStart only with its first prompt,
  so without the stamp a reopened Codex chat closed before any prompt would look like part
  of the old Warp. A link that could not be opened stamps nothing, so that chat stays due.
- **The log.** restore-due runs with `-Log` (the menu always passes it), so each restore
  leaves its verdicts in `restore-log.txt`: a `restore <time> warp <pid>` line, then one
  tab-indented line per record. The restore then adds one line per step of its own to that
  block, `<step> <time> <what>`, so the log says which path ran:
  `probe <time> <lock name> held|not-held|not-probed` (bash: `cannot-tell` for not probed),
  `path <time> normal|split`, `link <time> <session id>` for each chat sent by link
  (`link-failed` when the link could not be opened), `here <time> <session id>` for the
  first chat handed to the menu's tab (normal path), on the split path
  `wait <time> held warp=<pid>|held warp=unknown|not-held after <n> s` after the first link
  and `reprobe <time> held|not-held` before each later one, and last
  `done <time> stamped=<ids or -> warp=<pid or -> recorded=<pid>`: the chats stamped, the
  Warp they were stamped into, and the Warp stored in `restore-state.txt`. Session ids and
  process ids only, as in the verdict lines. `-NoLaunch` writes none of it.
- **The lock file.** `restore-<warp pid>-<start ms>.lock` (holding the pid of the menu that
  won it) is kept on purpose for as long as that Warp runs: it is what makes a second menu
  tab of the same Warp lose the race, also in the moment before `restore-state.txt` names
  that Warp, and after a split restore has stored the new Warp there instead. The next
  restore, at the next fresh Warp start, deletes every lock but its own (`Clear-OldRestoreLocks`,
  `ro_clear_old_locks`), so at most the current Warp's lock stays, plus one from a Warp that
  never had a menu tab, until a later restore.
- **What stays.** A chat already running is under the current Warp and never due. A
  chat whose folder is gone, or whose entry is gone from `agents.yaml`, is left out with
  a message. The prune keeps every due chat's record (it only clears its end), so a chat
  that is left out is due again at the next fresh start, and is still in Resume. A chat
  whose tab was opened but whose chat never started (Warp dropped the link, or the
  resume line failed) has been stamped, so the gone sweep marks it after 60 s and it
  stays closed at the next fresh start; it is still in Resume.
- `-NoLaunch` on Windows prints what the restore would open and run, and changes
  nothing.

Each chat's entry decides how it comes back: a chat started from an entry that signs in
as another account (its own launcher or config folder in the `resume` line) comes back
through that entry's resume line, on that account.

Codex chats come back the same way, through the entry's resume line with the session id
(`codex resume {args} <id>`). The id the hooks report for a chat is the id `codex resume`
takes. Codex reopens a chat by id from any folder but asks which folder to use when the
current one differs, so the change of folder above matters. Which Codex chats get a record
at all: Codex runs a chat's hooks where its session lives, which by default is its shared
background server (`codex app-server`), not the chat in the tab. A hook there has no tab to
find, so restore-record skips it: by the server's arguments where the process list has them
(macOS, Linux), and otherwise because the walk meets another codex process or no Warp
process. Only a chat run without the server (`--no-daemon` in the entry's `args`, or a `-c`
override of anything but a feature flag) is recorded. Codex also sends SessionStart with a
chat's first prompt, not when it opens, which is why the restore stamps what it reopens,
and sends no SessionEnd when a tab is closed with its X, which is what the gone sweep is
for. `docs/research/2026-11-30-codex-session-hooks.md` has the sources.

`tests/test-agent-menu.ps1` and `tests/test-agent-menu.sh` cover the restore: the
fresh-start check against an injected process table and stored state, the first-restore
limit, the generated tab configs (name, self-delete first, directory field, the change of
folder, the markers, the resume line with the id), each config's command run against a
probe, the order, nothing due, Codex chats coming back through the codex entry beside a
Claude Code chat, chats that cannot come back staying due, the two-tab race,
the `CLAUDE*` and `ANTHROPIC*` strip, the menu itself on a fresh start, the reopen stamp on
each reopened record, the restore log, the gone sweep at menu start, and a simulated split
(no Warp holds the lock: every chat by link in order, the new Warp stored and stamped, a
tab in it not restoring again, a new Warp that cannot be told apart, no Warp taking the
lock, the new Warp letting it go partway, another channel's lock held, `-DryRun`, and the
bash menu showing its home screen), plus the lock held, which keeps today's restore.
Test-only variables stand in for the machine: on Windows `CHATS_WARP_LOCK` names a mutex
to probe instead of Warp's, a `{channel}` in it standing for the channel (the test holds
it, or a stub opener takes it on the first link), and `CHATS_WARP_PROCESSES` a file of
`<pid><TAB><name><TAB><parent pid>[<TAB><start>]` lines standing in for the Warp
processes; in bash `AGENT_MENU_WARP_LOCK` names a file that stands in for the bus name
(some Warp owns it while the file exists, and its `<pid><TAB><start>` line names that
Warp; a `{channel}` in the path stands for Stable). With `AGENT_MENU_OPEN_LINK` set and these unset, the restore probes nothing and
runs as when some Warp holds the lock. `AGENT_MENU_ANCESTRY` names a file of
`<pid><TAB><name><TAB><start>` lines that replaces the process table (a process not
listed is not running), `AGENT_MENU_OPEN_LINK` names a program run with each link
instead of opening Warp, and `AGENT_MENU_RECORD_PROCESSES` names a file of
`<pid><TAB><parent pid><TAB><name><TAB><start><TAB><command line>` lines (the first the
caller's own process) that replaces the sweep's process table. `tests/test-restore-due.ps1`
and `.sh` cover `-LatestOnly`.

## Platform notes

- On bash 3.2 (the macOS default) a lone Esc takes about a second to register,
  since `read` there only accepts whole-second timeouts; bash 4 and later
  respond at once.
- The bash menu needs nothing beyond bash, coreutils, sed and awk, and tmux for
  `host: tmux`.

## Testing

`tests/test-agent-menu.ps1` (Windows PowerShell 5.1) and
`tests/test-agent-menu.sh` (bash; also runs under Git Bash) cover the config
reader (including a quoted `--config` value round-tripping verbatim and
`{args}` substitution), `project.yaml` fields, listing and sort order, the
recent file, the home screen's entries and Resume's folder with and without `start_in`, `home_folder`
(unset, an existing folder, a missing one left alone by `--entries` and created only by a
launch there, a file in the way, each refused form, `~` expansion against a temp home folder,
and both `start_in` values; the bash test picks Home in a scripted session, the PowerShell
test calls the launch's `Initialize-MenuHome` directly, since its key loop needs a console),
the menu's non-interactive modes, and setup against temp folders.
Modes are covered too: a block without modes unchanged, mode parsing (names
with dots and slashes, duplicates), each mode's new / resume / new_project
lines and args, the per-mode session store, the remembered mode, and `-Mode`.
Both also build a fake session store in a temp `CLAUDE_CONFIG_DIR` (titles
present, missing and duplicated, string and array messages, several folders
in one file, a partial last line, long titles, temp-folder, no-user and
missing-folder chats, a subagent transcript) and a fake plugin cache for the
self-refresh (a newer sibling version, a checkout updated in place, a gone
source, an unparsable version, another plugin's folder). `AGENT_MENU_TEMP_DIR`
(test-only) replaces the temp folders the session list skips, since the tests
themselves run in one. The `(open)` mark is checked on fixture records with a
fake process snapshot (`AGENT_MENU_PROCESS_SNAPSHOT`, test-only, one
`<pid><TAB><parent pid><TAB><start>` line per process): two chats open and one
just closed, a superseded record, a dead process with no end, a reused process
id, an ended chat whose process lingers, the menu's own ancestry, and no
records folder.
The bash test also scripts whole menu sessions by feeding keys from a file
(`AGENT_MENU_TTY_IN` / `AGENT_MENU_TTY_OUT`, test-only) and evaluates the
printed line, including Enter alone reopening the chat just closed and picking
an `(open)` chat (asked, declined, confirmed with Enter and with Tab). The
PowerShell key loop needs a real console and is not covered.
For `host` it checks each value, that the launch and the screen of a missing,
`warp` or unknown value are the same and never call tmux, the session names, and
the running chats' list against a stub tmux. Where tmux is installed it then
runs the menu end to end on two private tmux servers (`tmux -L`, sockets in the
temp folder; one is the terminal, the other holds the chats, under a `tmux.conf`
that works against the menu): a chat started, detached, picked again and ended,
a second one in the same folder, a past chat, a launch that fails, the menu
inside tmux, and a `PATH` without tmux. No real agent CLI is run.
For `layout` it checks each value, that the launch and the screen of `classic` or
an unknown value are those of a missing key, and for `projects` the list's
contents and order, its filter, a folder's screen (past chats, chats started
below the folder, no chats, the session list off, Esc, Tab, an `(open)` chat),
a home folder that is a project, the `+ new project` row, the modes, the recent
chats (their states, marks and order, open and closed ones merged, the number of
rows with more than five at work, a missing, failing or slow
`chat_state_command`, dates, a narrow terminal, the selection after a refresh),
the status lines (none, two, more than three, a command that fails, is
silent or is too slow), the colors and the cut of a colored line, no color with
`NO_COLOR` or `TERM=dumb`, and, in the end to end part, a chat started from a
folder's screen and detached, and a launch that fails. The other cases run with
`NO_COLOR` set. `claude-chat-state.sh` runs against made-up session files, with
stubs for `tmux` and `ps`.

`tests/test-setup.ps1` and `tests/test-setup.sh` cover the settings files
setup changes, with `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `WARP_SETTINGS_FILE`,
`AGENT_MENU_DIR` and `WARP_TAB_CONFIGS_DIR` in a temp folder: a first run (exact
text), a second
run (same bytes, same file, no duplicate, no new backup), `-Check`, hooks
installed by hand (other letter case and slashes), a file with other settings
and hooks kept byte for byte, one event missing, an earlier setup's
SessionStart timeout of 10 raised to 30 in place (and a higher one, or none,
kept), a BOM with CRLF and tabs, a
minified file, files that are not usable JSON, no Claude Code folder, the
Codex cases (no folder; no `hooks.json`, with a `config.toml` holding only
trust state; a `hooks.json` with other hooks; a `config.toml` with inline hooks,
trust tables and tables after them; each followed by a second run; hooks there
by hand in other spellings, one event there, the hooks in the other file, an
event declared as a plain key; CRLF and indents; the `ACTION:` line; a fresh
SessionStart timeout of 30 in each file; an earlier setup's 10 raised to 30 in
`hooks.json`, in a CRLF `config.toml` with trust tables, and in the other file,
with its own `ACTION:` line, then a second run; a higher one, or none, kept, and
a trailing comment kept), and the
Warp cases (true, false, a missing key or table, a dotted key, CRLF, a comment,
no file, an empty file). The bash test also covers `--host`: what `tmux` installs
and leaves alone, `--check`, a later run without the flag, an existing config,
and `warp` being the default.

`tests/test-restore-record.ps1` and `tests/test-restore-record.sh` cover the
open-chat record scripts: they feed fake hook input on stdin, with
`AGENT_MENU_RECORD_ANCESTRY` (test-only) standing in for the process ancestry,
and check the record file for a start, a resume and a compaction, an end, a
new session id in the same chat, the entry marker, the skipped cases (no Warp,
nested, print session), a Codex chat from its own codex process and one in Codex's
shared background server, SessionEnds at once, and bad input. With
`AGENT_MENU_RECORD_PROCESSES` (test-only) standing in for the process table
instead, they check the walk the live hook runs: from the hook up to the first
Warp process only, stopping at a parent that started after its child (a reused
process id, Windows), at a parent that is not running, and after 64 steps; the
bash suite also puts a stub `ps` first in `PATH` to check that the walk asks for
one process at a time. Both check the gone sweep after a SessionStart, in a folder of
its own: a dead chat of the same Warp marked, a Codex chat alive by its command line,
a chat inside the 60 s grace and one of an earlier Warp left alone, and nothing swept
with an injected ancestry (no table); the PowerShell suite checks that the sweep is
skipped while every record is new, and the bash suite that a failing `ps -A` marks
nothing and a working one (stub output in `ps`'s own date format) marks the dead chat.

`tests/test-restore-due.ps1` and `tests/test-restore-due.sh` cover the selector on
fixture records in a temp folder: each kind of close (a single X, a quit, a window
close, one of two windows, the only tab, a force-kill, a Windows restart), an X close
before a quit and before a force-kill, a failed end hook, a window closed before a
force-kill, a /clear in a tab, a chat already resumed into the current Warp, start times
in whole seconds, carry-over across two starts, first-start order, both sides of the
burst window, Codex chats (beside one Claude Code chat at a quit, ended inside Codex, only
Codex, a force-kill, a /clear, pruning), files that are not records, pruning, the output
format, bad arguments, and the reusable functions. They also cover the gone sweep as the
menu runs it, against a stand-in process table: a dead chat, a reused process id and a
near-miss command line marked; a live chat, a Claude Code and a reopened Codex chat alive
only by command line, two chats inside the 60 s grace, an ended chat and one of an earlier
Warp left alone; a second run marking nothing; and nothing marked when the table is
missing, empty, holds no Warp above the caller, holds another Warp or a reused Warp
process id, or is replaced by an injected ancestry; a `node` or `claude` process with an
empty command line keeping that harness's dead chats unmarked while the other harness's are
marked (in bash also from a stub `ps` that shows `[codex]`). Then a `gone` record closed inside a
quit's burst and beside a cut-off chat, the reopen stamp, and the restore log (only with
`-Log`, its lines, written before the prune, trimmed to 10 restores, and a log that cannot
be written changing nothing).
