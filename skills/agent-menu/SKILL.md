---
name: agent-menu
description: >-
  Set up the agent menu: one standing Warp tab per agent CLI (claude, codex)
  that opens a small menu - a fresh session in the home folder, a resume list
  of past chats from every folder, or a fresh or resumed session in a
  project - with each agent's
  launch flags kept in one per-user config file that new-warp-chat also reads.
  Use when the user wants the agent menu, wants fewer standing Warp tab configs
  (no separate -resume tabs), or wants to change an agent's flags or model in
  one place. Not for opening a one-off tab (new-warp-chat) or a fresh chat of
  the current CLI (breakout).
---

# Agent menu

Run the setup script for the platform, by absolute path (this skill's folder
plus `scripts/...`; Windows: `scripts/setup.ps1`; macOS and Linux:
`bash scripts/setup.sh`).

1. Run it with `-Check` (`--check`) first; it changes nothing and reports what
   it found, including flags the user's current tab configs launch with.
2. If it reports flags and no config exists yet, ask the user whether to keep
   them; pass `-CarryArgs` (`--carry-args`) if so. Flags the user asks for go in
   with `-AgentArgs 'name=<args>'` (`--agent-args`). If a projects root is
   known or the user names one, pass `-ProjectsRoot` (`--projects-root`).
3. Run it for real and relay its report. It never deletes a redundant
   `<agent>-resume.toml`; remove one only when the user says so.

Setup also adds the open-chat record's SessionStart and SessionEnd hooks to
the user's own Claude Code and Codex settings and sets `restore_session =
false` under `[general]` in Warp's settings, so Warp's own restore stays out
of the menu's. These are line edits that a second run leaves alone; tell the
user Warp may need a restart. When setup prints an `ACTION:` line for Codex,
pass it on: Codex runs new hooks, and a hook whose timeout setup raised, only
after the user runs `/hooks` in Codex and trusts them. What changes and how to
undo it are in the details reference linked below.

To change flags, a model, or the projects root later, edit the config file;
nothing else needs to change. An optional `new_project` line in an agent's block
adds a `+ new project` row to the project view (the template has it commented
out), and a top-level `start_in: projects_root` adds a last entry, a fresh
session in the projects root, after Home, Resume and Project..., and opens
Resume there too, since an agent's resume list shows only the sessions of the
folder it opens in; the list can be widened to all folders from inside it.
A top-level `home_folder: <path>` (`~`, `~/<folder>`, or a full path; for
example `~/chats`) makes Home, and Resume with `start_in: home`, start in that
folder instead of the home folder, creating it when a chat first starts there;
any other form is refused with a message: Claude Code does not keep folder trust given in the
home folder itself, so chats started there ask for it on every launch. Unset,
the menu uses the home folder as before.
Setup never rewrites an existing config, so add these by hand.

An agent block may also list modes (`mode: <name>` lines, with
`<name>.new`, `<name>.resume`, `<name>.sessions` and so on overriding the
block's lines for that mode) to launch the same CLI against another backend or
profile from the same tab; the menu then shows a mode line and M cycles it.

When the open-chat record is on, the first menu tab after Warp starts reopens
the chats that were open when Warp last closed: each one after the first in a
new tab, in the order they were first opened, and the menu's own tab becomes
the first. When no running Warp holds Warp's single-instance lock (Warp was
started while the previous one was still closing), the first link would start
a second Warp with its own window: then every chat, the first included, opens
by link in that window, and the menu's tab runs none of them and shows the
menu. Any later tab shows the menu as usual. Warp's startup window is a
plain shell that never runs the menu, so the restore waits for the first tab
opened with + or Ctrl+T. A chat closed with its tab's X stays closed even when
its agent wrote no end: at menu start and after each chat start, the menu marks
the running Warp's chats whose process is gone. Each restore's verdicts go to
`restore-log.txt` in the agent-menu folder, for checking why a chat did or did
not come back.

For the `claude` block, Resume lists past chats from every folder (read from
Claude Code's session store) and reopens the picked one in the folder it was
started in, or, with Tab, in another project. It marks chats still running in
another tab "(open)" and starts on the newest chat that is not, so a tab closed
by accident comes back with Resume and Enter; picking an open chat asks first.
`session_list: off` in a block turns that off, `session_list: claude` turns it
on for another block. Setup records which plugin folder the menu came from,
and the menu refreshes its own scripts when that plugin is updated; a menu
installed by an older version starts doing so after setup runs once more.
Paths, format, keys, and platform notes:
[references/menu-details.md](references/menu-details.md).
