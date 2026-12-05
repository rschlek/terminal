# Everyday chats can start in a folder inside the home folder

Question: Where the agent menu starts a new everyday chat (its Home entry, and Resume with `start_in: home`), now that a chat started in the home folder itself stops at Claude Code's folder-trust prompt on every launch.

The menu gains an optional top-level setting in `agents.yaml`, `home_folder`, naming the folder it treats as home for starting chats. Home starts there, and so does Resume with `start_in: home`. Unset or empty, the menu behaves as before and uses the user's home folder. The plugin names no folder of its own: which folder, if any, is a per-machine value in the user's own config. The folder is a plain folder inside the home folder, not a project, and the menu learns no project concept for it.

## Options considered

- A separate optional key, `home_folder`: taken. It leaves `start_in` as it is (`home` or `projects_root`), so a machine can use both: Home in the chosen folder, and Resume, Project... and Projects root in the projects root.
- A path value in `start_in`: not taken. Machines already set `start_in: projects_root`, and tooling that checks configs accepts only `home` or `projects_root`; a path there would make the chosen folder and the projects-root layout exclusive.
- A folder name built into the plugin: not taken. The right folder differs per machine and per user, and the plugin ships no paths.
- Keep the home folder and accept the prompt: not taken. Claude Code does not save trust given in the home folder, so every new chat and every restored home chat waits on the prompt, and so does its SessionStart hook, which records the open chat.

## What settled it

Claude Code keeps folder trust per folder but never for the home folder itself; its documented way around this is to start in a folder below home. The menu's Home entry is the one place that starts chats in the home folder, so moving that one default fixes every new everyday chat. The value must be `~`, a path under `~`, or a full path; any other form (a relative path, an unexpanded environment variable, `~user`) is refused with a message and the home folder is used, so a mistyped value never creates a stray folder. The folder is touched only when a chat is about to start in it: a missing one is created then, and if it cannot be, the menu says so and uses the home folder. Listing the menu's entries, a dry run and the restore at a fresh Warp start never create or check it, so an unreachable folder cannot slow the menu's start. Chats already recorded in the home folder keep that folder when a restore reopens them; records are not rewritten.

## Replaces

Nothing. Unset, the menu works as it did.
