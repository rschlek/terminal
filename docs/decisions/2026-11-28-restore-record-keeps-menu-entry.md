# The restore's record keeps each chat's id, folder and agent-menu entry (2026-11-28)

Decided: for each open chat, the open-chat restore records the session id, the folder, and the agent-menu entry that started it (an agents.yaml block such as claude, claude-personal or codex). To bring a chat back, the restore runs that entry's resume command (Get-SessionResumeCommand in agent-config.ps1) in that folder. A chat with no entry recorded comes back through the default claude entry.

Options considered:

- Id and folder only, resumed with plain `claude --resume`: loses the entry's flags and account; a chat from an entry that signs in as another account would come back on the wrong account. Not taken.
- Id, folder and the launch command line: catches flags typed by hand, but the restore covers chats started from the agent menu or the breakout launcher, which both launch from an agents.yaml entry, and a typed command line can hold something sensitive. Not taken.
- Id, folder, command line and the account environment: for an entry that signs in with a token, that environment is the token, which would end up in a plain file. Not taken.
- Id, folder and agent-menu entry: taken.

Facts that settled it: each agents.yaml entry already has a resume line that carries its flags and, through its launcher, its account; nothing secret is stored; flags changed in an entry later carry over to restored chats.

Left for the build: how a chat's SessionStart hook learns which entry started it, for example an environment marker set by the agent menu and the breakout launcher.

Decision map question 1021.
