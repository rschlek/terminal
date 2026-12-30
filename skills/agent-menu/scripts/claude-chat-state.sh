#!/usr/bin/env bash
# claude-chat-state: what each Claude Code chat of the agent menu (`host: tmux`) is doing, for the
# menu's `chat_state_command`. macOS and Linux; bash 3.2 or later, tmux, ps and awk.
#
#   chat_state_command: bash '<AGENT_MENU_DIR>/claude-chat-state.sh'
#
# One line for each tmux session the menu started that has a Claude Code chat in it:
#
#   <tmux session id> TAB <working|waiting|idle> TAB <last active, unix seconds> TAB <chat id>
#
# It only reads: tmux's list of panes, the process table, and the small file Claude Code keeps
# for each running chat, <config dir>/sessions/<pid>.json (the config dir being
# CLAUDE_CONFIG_DIR or ~/.claude). No transcript is opened, and no title or message is printed.
# That file is not a documented interface: seen in Claude Code 2.1.358, with `pid`, `sessionId`,
# `startedAt`, `statusUpdatedAt` (milliseconds) and `status`. A chat without one gets no line,
# and the menu then shows it as open, with tmux's own time.
#
#   waiting   status `waiting`: a question, an approval or another dialog is open
#   working   status `busy` (a turn, or a helper agent of it), or a command the chat started is
#             still running: a child process that is not an MCP server, the status line, the
#             voice helper or the one that keeps a Mac awake
#   idle      anything else
#
# When the chat in a session has started other chats, the one nearest the pane counts.
set -u
T=$'\t'
dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/sessions"
# -u: without it tmux turns the tabs into underscores when the locale is not UTF-8.
panes="$(tmux -u list-panes -a -F "#{@agent_menu}$T#{session_id}$T#{pane_pid}" 2>/dev/null)" || exit 1
procs="$(LC_ALL=C ps -A -ww -o pid= -o ppid= -o stat= -o args= 2>/dev/null)" || exit 1

# session_files: each chat's file on one line. A file can go away, or be half written, while it
# is read; a process id that now belongs to another process (Linux only: procStart is the start
# time in /proc/<pid>/stat) is left out.
session_files() {
  local f text pid stat start
  for f in "$dir"/*.json; do
    text=""; { IFS= read -r -d '' text < "$f"; } 2>/dev/null
    [ -n "$text" ] || continue
    pid="${f##*/}"; pid="${pid%.json}"
    if [[ "$text" =~ \"procStart\":[[:space:]]*\"([0-9]+)\" ]]; then
      start="${BASH_REMATCH[1]}"; stat=""
      { IFS= read -r stat < "/proc/$pid/stat"; } 2>/dev/null
      if [ -n "$stat" ]; then
        # The fields after the program's name, which may itself hold spaces and parentheses.
        # shellcheck disable=SC2086
        set -f; set -- ${stat##*) }; set +f
        [ "${20:-}" = "$start" ] || continue
      fi
    fi
    printf 'F\t%s\t%s\n' "$pid" "${text//[$'\n\r\t']/ }"
  done
}

{
  while IFS= read -r line; do printf 'P\t%s\n' "$line"; done <<END
$panes
END
  session_files
  printf '%s\n' "$procs"
} | LC_ALL=C awk '
  # The value of a key in a one-line JSON object. A quote inside a string is escaped, so
  # "<key>": is found only where it is a key.
  function value(text, key,   v) {
    if (!match(text, "\"" key "\":[ ]*(\"[^\"\\\\]*\"|[0-9]+)")) return ""
    v = substr(text, RSTART, RLENGTH); sub(/^"[^"]*":[ ]*/, "", v); gsub(/"/, "", v)
    return v
  }
  # Is this child process work the chat started?
  function is_work(args,   prog, shell, low) {
    low = tolower(args); prog = args; sub(/ .*/, "", prog); sub(/^.*\//, "", prog); sub(/^-/, "", prog)
    shell = (prog ~ /^(sh|bash|dash|zsh|fish)$/)
    if (shell && index(args, "shell-snapshots/")) return 1
    if (index(args, "--voice-call-helper") || index(low, "statusline") || prog == "caffeinate") return 0
    return low !~ /(^|[^a-z0-9_])mcp([^a-z0-9_]|$)/
  }
  /^P\t/ { split($0, p, "\t"); if (p[2] == "1") pane[p[4]] = p[3]; next }
  /^F\t/ { split($0, p, "\t"); file[p[2]] = p[3]; next }
  $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ {
    parent[$1] = $2
    if ($3 ~ /^Z/ || !($2 in file)) next
    args = $0; sub(/^ *[0-9]+ +[0-9]+ +[^ ]+ +/, "", args)
    if (is_work(args)) work[$2] = 1
  }
  END {
    for (pid in file) {
      if (!(pid in parent)) continue
      at = pid
      for (depth = 0; depth < 64 && !(at in pane) && (at in parent); depth++) at = parent[at]
      if (!(at in pane)) continue
      s = pane[at]; began = value(file[pid], "startedAt") + 0
      if ((s in best) && (near[s] < depth || (near[s] == depth && since[s] >= began))) continue
      best[s] = pid; near[s] = depth; since[s] = began
    }
    for (s in best) {
      pid = best[s]; status = value(file[pid], "status")
      state = "idle"
      if (status == "waiting") state = "waiting"
      else if (status == "busy" || (pid in work)) state = "working"
      last = value(file[pid], "statusUpdatedAt"); if (last == "") last = since[s]
      printf "%s\t%s\t%.0f\t%s\n", s, state, int(last / 1000), value(file[pid], "sessionId")
    }
  }'
