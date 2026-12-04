#!/usr/bin/env bash
# chats: lists the Claude Code and Codex chats open in Warp tabs now and the chats due back
# since Warp last closed, and reopens chats in new tabs of the running Warp window. macOS and
# Linux (the tests also run under Git Bash); bash 3.2 or later. The Windows twin is chats.ps1
# and prints the same lines.
#
#   chats.sh list
#   chats.sh restore [<session id>] [--dry-run] [--allow-new-window]
#   chats.sh open <folder or project> [<first prompt>] [--anyway] [--allow-new-window]
#   chats.sh help
#
# It reads the agent menu's open-chat record (open-chats/ in the agent-menu folder) through the
# plugin's own agent-menu scripts, sourced from ../../agent-menu/scripts: the record and the due
# rule from restore-due.sh; the current Warp, the reopen tab configs and the link from
# restore-open.sh; agents.yaml, the session store and the process snapshot from agent-menu.sh.
# It never prunes the record (the menu's restore at a fresh Warp start owns that) and never
# changes agents.yaml.
#
# OPEN. A record is open when it is the newest record of its chat process (not superseded after
# a /clear or an in-chat /resume), has no end, and its chat process is alive: a process with the
# record's chat_pid whose start time is within 2 s of chat_start (a missing start matches on the
# id alone). That is the agent menu's Resume "(open)" mark, except that the chat this script runs
# under counts too; it is marked "(this chat)". A chat is open too when a live process's command
# line resumes its session id (Claude Code: the whole id after --resume or -r, or
# --resume=<id>; Codex: the whole id as an argument after `resume`), whatever its record says,
# unless that process is the chat process of another chat's newest record (the tab moved on
# after a /clear or an in-chat /resume). This catches a reopened chat whose record was not
# updated: a Claude Code SessionStart hook that did not run, or a Codex chat, which is recorded
# only at its first prompt. Its title starts with "(record not updated)". Git Bash's ps has no
# -o, so there nothing is open and no Warp is found (the tests stand in for the process table).
#
# DUE. restore-due's verdict against the current Warp, the nearest Warp process above this
# script, with `latest` while no restore has run yet (no restore-state.txt), as the menu's
# restore decides it. Records under the current Warp are never due. A due chat whose process is
# alive (it runs in another Warp instance) is listed as open and never reopened. Outside a Warp
# tab nothing is due.
#
# list     One line per chat, the open chats first, then the due ones, each group in the order
#          the chats were first opened:
#              <open|due> TAB <harness> TAB <session id> TAB <folder> TAB <title>
#          The title comes from Claude Code's session store, as the menu's Resume reads it (the
#          entry's mode's `sessions` store when set); "(no transcript)" when the store has no
#          file for the chat, "(no title)" for a harness without a store reader. Notes go to
#          stderr. Exit 0.
# restore  With no id, reopens every due chat that is not open, each in a new tab of the running
#          Warp window, in the order first opened, 1.5 s apart. With an id, reopens that one chat
#          from any record (a closed one too). The calling chat stays as it is. A chat that is
#          open now is never reopened: without an id it is skipped with a message, with an id the
#          command refuses. A chat whose folder is gone or whose entry has no resume line in
#          agents.yaml is skipped (with an id: refused). Each tab comes from restore-open's
#          self-deleting tab config and opens through warp://tab_config/<name> (open on macOS,
#          xdg-open on Linux) with the CLAUDE* and ANTHROPIC* variables unset. --dry-run prints
#          what it would open and changes nothing. --allow-new-window is accepted for the
#          Windows twin's link check, which has no counterpart here (on macOS the system hands a
#          link to the running Warp). Exit 0, 1 on a refusal, 2 on bad arguments.
# open     Starts a NEW chat of the calling harness in a new tab of the running Warp window, in a
#          folder: a path (relative to the current folder; ~ is the home folder), or a project
#          name, a folder directly under the agent menu's projects root as its Project list shows
#          them (agent-menu.sh's list_projects; a plain name is looked up there first, matched
#          exactly, else ignoring case). The optional prompt, one argument, becomes the chat's
#          first prompt (newlines become spaces, as in the Windows launcher). An argument that
#          starts with - and holds no space is an option; -- ends the options.
#          The chat gets the caller's setup: the agents.yaml entry and mode in the caller's
#          AGENT_MENU_ENTRY and AGENT_MENU_MODE, launched with that entry's `new` line (the
#          mode's own when it sets one); without an entry, the harness's default, resolved as the
#          new-warp-chat launcher does it (agents.yaml's claude or codex block, else Warp's
#          standing tab config, else the bare command). The harness is the calling chat's: its
#          record's harness when it is in the record, else Warp's AI_AGENT, else CLAUDECODE
#          (Claude Code) or CODEX_THREAD_ID (Codex). The tab comes from restore-open's tab
#          config writer (ro_tab_config, named chats-open) and link opener, with the CLAUDE* and
#          ANTHROPIC* variables unset, as restore's tabs do; new-warp-chat has no bash script.
#          A chat already open in that folder (open as list decides it, this chat included)
#          stops it: it prints that chat's list line on stdout, says on stderr that --anyway
#          opens a second one, and opens nothing. It refuses outside a Warp tab;
#          --allow-new-window is accepted as for restore. Exit 0 opened, 1 refused, 2 bad
#          arguments, 3 a chat is already open there.
# help     This usage. Exit 0.
#
# Environment (tests only): the agent menu's own - AGENT_MENU_DIR, WARP_TAB_CONFIGS_DIR,
# CLAUDE_CONFIG_DIR, AGENT_MENU_ANCESTRY, AGENT_MENU_PROCESS_SNAPSHOT (a line may carry the
# process's command line as a fourth field), AGENT_MENU_OPEN_LINK.

chats_here="."
case "${BASH_SOURCE[0]}" in */*) chats_here="${BASH_SOURCE[0]%/*}" ;; esac
CHATS_MENU_SCRIPTS="$chats_here/../../agent-menu/scripts"
CHATS_USAGE='usage: chats.sh list
       chats.sh restore [<session id>] [--dry-run] [--allow-new-window]
       chats.sh open <folder or project> [<first prompt>] [--anyway] [--allow-new-window]
       chats.sh help'

chats_err() { printf '%s\n' "$*" >&2; }

for chats_f in agent-menu.sh restore-due.sh restore-open.sh; do
  if [ ! -f "$CHATS_MENU_SCRIPTS/$chats_f" ]; then
    chats_err "chats: the agent menu's $chats_f is missing from $CHATS_MENU_SCRIPTS"
    exit 1
  fi
done
# shellcheck source=../../agent-menu/scripts/agent-menu.sh
. "$CHATS_MENU_SCRIPTS/agent-menu.sh"
# shellcheck source=../../agent-menu/scripts/restore-due.sh
. "$CHATS_MENU_SCRIPTS/restore-due.sh"
# shellcheck source=../../agent-menu/scripts/restore-open.sh
. "$CHATS_MENU_SCRIPTS/restore-open.sh"

# chats_c <command>...: runs it in bytewise string order, as restore-due.sh's own main does, so
# file and session id order match the Windows twin.
chats_c() { local LC_ALL=C; "$@"; }

# chats_ancestry: `pid TAB start` for each process above this script, nearest first: the
# AGENT_MENU_ANCESTRY file in tests, else one process snapshot walked from this shell.
chats_ancestry() {
  if [ -n "${AGENT_MENU_ANCESTRY:-}" ]; then
    awk -F '\t' '$1 ~ /^[0-9]+$/ { print $1 "\t" $3 }' "$AGENT_MENU_ANCESTRY" 2>/dev/null
    return 0
  fi
  process_snapshot | awk -F '\t' -v self="$$" '
    { pp[$1] = $2; st[$1] = $3 }
    END {
      p = self
      for (n = 0; n < 64 && (p in pp); n++) {
        if (pp[p] == p || pp[p] == 0 || !(pp[p] in pp)) break
        p = pp[p]; print p "\t" st[p]
      }
    }'
}

# chats_match <pid> <start ms> <lines>: exit 0 when a `pid TAB start` line names that process.
chats_match() {
  local pid st ms
  while IFS='	' read -r pid st; do
    [ "$pid" = "$1" ] || continue
    ms=""; start_ms "$st" && ms="$REPLY"
    rd_same_process "$1" "$2" "$pid" "$ms" && return 0
  done <<EOF
$3
EOF
  return 1
}

# chats_processes: one `<pid> TAB <parent pid> TAB <start> TAB <command line>` line per process
# from a single `ps` call: agent-menu.sh's process_snapshot lines with each process's command
# line added. AGENT_MENU_PROCESS_SNAPSHOT stands in for it as for the menu; the command line is
# an optional fourth field there.
chats_processes() {
  if [ -n "${AGENT_MENU_PROCESS_SNAPSHOT:-}" ]; then cat "$AGENT_MENU_PROCESS_SNAPSHOT" 2>/dev/null; return 0; fi
  LC_ALL=C ps -A -ww -o pid= -o ppid= -o lstart= -o args= 2>/dev/null |
    awk '$1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ {
      a = $0; for (k = 1; k <= 7; k++) sub(/^[ \t]*[^ \t]+/, "", a); sub(/^[ \t]+/, "", a)
      print $1 "\t" $2 "\t" $3 " " $4 " " $5 " " $6 " " $7 "\t" a }'
}

# chats_resumed <process lines> <ancestry lines>: open by command line. A live process whose
# command line resumes a chat's session id (Claude Code: the whole id after --resume or -r, or
# --resume=<id>; Codex: the whole id as any argument after `resume`) runs that chat even when
# the record does not show it: Claude Code's SessionStart hook may not have updated the record,
# and Codex records a chat only at its first prompt. Such a chat gets CH_OPEN and CH_RESUMED
# (and CH_SELF when the process is in the ancestry). A process that is the chat process of
# another chat's newest record does not count: that tab moved on to the other chat (a /clear
# or an in-chat /resume keeps the command line it started with). The match itself is
# restore-due.sh's rd_resume_hits, which the agent menu's gone sweep uses too.
chats_resumed() {
  local i j list="" idx pid st ms other
  for ((i = 0; i < CR_N; i++)); do
    [ "${CH_OPEN[i]}" = 1 ] || [ -z "${CR_ID[i]}" ] && continue
    case "${CR_HARNESS[i]}" in claude|codex) list="$list$i ${CR_HARNESS[i]} ${CR_ID[i]}"$'\n' ;; esac
  done
  [ -n "$list" ] || return 0
  while IFS='	' read -r idx pid st; do
    [ -n "$idx" ] || continue
    ms=""; start_ms "$st" && ms="$REPLY"
    other=0
    for ((j = 0; j < CR_N; j++)); do
      [ -z "${CR_SUP[j]}" ] && [ -n "${CR_CPID[j]}" ] && [ "${CR_ID[j]}" != "${CR_ID[idx]}" ] || continue
      if rd_same_process "${CR_CPID[j]}" "${CR_CSTART_MS[j]}" "$pid" "$ms"; then other=1; break; fi
    done
    [ "$other" = 1 ] && continue
    CH_OPEN[idx]=1; CH_RESUMED[idx]=1
    chats_match "$pid" "$ms" "$2" && CH_SELF[idx]=1
  done <<EOF
$(printf '%s\n' "$1" | rd_resume_hits "$list" 3 4)
EOF
}

# chats_context: the records (CR_* from restore-due.sh, RD_ORDER the first-start order) with
# their verdicts, CH_OPEN[i], CH_SELF[i] and CH_RESUMED[i] (1 or 0; CH_RESUMED: open by command
# line only), CH_STATE[i] (open, due or empty), and the Warp this script runs in (CH_WARP_PID,
# CH_WARP_START, CH_WARP_MS; empty outside Warp).
chats_context() {
  local i want="" anc="" alive="" latest="" procs=""
  CH_WARP_PID=""; CH_WARP_START=""; CH_WARP_MS=""
  if ro_menu_warp; then CH_WARP_PID="$RO_WARP_PID"; CH_WARP_START="$RO_WARP_START"; CH_WARP_MS="$RO_WARP_MS"; fi
  chats_c rd_read_open_chats "$(menu_dir)/open-chats"
  if [ -n "$CH_WARP_PID" ]; then
    ro_read_state || latest=latest
    chats_c rd_verdicts "$CH_WARP_PID" "$CH_WARP_MS" "$latest"
  else
    # No Warp above: nothing is due. The verdicts against no Warp (process id 0) still give the
    # superseded marks.
    chats_c rd_verdicts 0 0
  fi
  chats_c rd_order
  CH_OPEN=(); CH_SELF=(); CH_RESUMED=(); CH_STATE=()
  for ((i = 0; i < CR_N; i++)); do
    CH_OPEN[i]=0; CH_SELF[i]=0; CH_RESUMED[i]=0; CH_STATE[i]=""
    [ -z "${CR_SUP[i]}" ] && [ -z "${CR_END_MS[i]}" ] && [ -n "${CR_CPID[i]}" ] && want="$want ${CR_CPID[i]}"
  done
  if [ "$CR_N" -gt 0 ]; then
    procs="$(chats_processes)"
    anc="$(chats_ancestry)"
  fi
  # Open: as agent-menu.sh's open_chat_ids decides it, from one process snapshot, except that a
  # chat in this script's own ancestry is open too (and is this chat).
  if [ -n "$want" ]; then
    alive="$(printf '%s\n' "$procs" | awk -F '\t' -v want="$want" '
      BEGIN { k = split(want, w, " "); for (j = 1; j <= k; j++) wanted[w[j]] = 1 }
      ($1 in wanted) && !($1 in done) { done[$1] = 1; print $1 "\t" $3 }')"
    for ((i = 0; i < CR_N; i++)); do
      [ -z "${CR_SUP[i]}" ] && [ -z "${CR_END_MS[i]}" ] && [ -n "${CR_CPID[i]}" ] || continue
      chats_match "${CR_CPID[i]}" "${CR_CSTART_MS[i]}" "$anc" && CH_SELF[i]=1
      if [ "${CH_SELF[i]}" = 1 ] || chats_match "${CR_CPID[i]}" "${CR_CSTART_MS[i]}" "$alive"; then CH_OPEN[i]=1; fi
    done
  fi
  # And open when a live process's command line resumes the chat.
  [ "$CR_N" -gt 0 ] && chats_resumed "$procs" "$anc"
  for ((i = 0; i < CR_N; i++)); do
    if [ "${CH_OPEN[i]}" = 1 ]; then CH_STATE[i]=open
    elif [ -n "$CH_WARP_PID" ] && [ "${CR_VERDICT[i]}" = due ]; then CH_STATE[i]=due; fi
  done
}

# chats_title <index>: REPLY = the chat's title, as the menu's Resume shows it, from the session
# store its entry and mode read (agent-menu.sh's sessions_dir), for a Claude Code chat.
chats_title() {
  local i="$1" dir f size
  if [ "${CR_HARNESS[i]}" != claude ]; then REPLY='(no title)'; return 0; fi
  dir="$(sessions_dir "${CR_ENTRY[i]}" "${CR_MODE[i]}")"
  f=""
  for f in "$dir"/*/"${CR_ID[i]}".jsonl; do [ -f "$f" ] && break; f=""; done
  if [ -z "$f" ]; then REPLY='(no transcript)'; return 0; fi
  size="$(wc -c < "$f" 2>/dev/null)"; size="${size//[!0-9]/}"; [ -n "$size" ] || size=0
  if read_session "$f" "$size"; then REPLY="$RS_TITLE"; else REPLY='(untitled)'; fi
}

# chats_line <index> <state>: one chat's list line,
# <state> TAB <harness> TAB <session id> TAB <folder> TAB <title>.
chats_line() {
  local i="$1" title
  chats_title "$i"; title="$REPLY"
  [ "${CH_RESUMED[i]}" = 1 ] && title="(record not updated) $title"
  [ "${CH_SELF[i]}" = 1 ] && title="(this chat) $title"
  printf '%s\t%s\t%s\t%s\t%s\n' "$2" "${CR_HARNESS[i]}" "${CR_ID[i]}" "${CR_FOLDER[i]}" "$title"
}

# --- list
chats_list() {
  local state i n=0
  if [ $# -gt 0 ]; then chats_err 'chats: list takes no arguments'; chats_err "$CHATS_USAGE"; return 2; fi
  chats_context
  [ -d "$(menu_dir)/open-chats" ] || chats_err "chats: there is no open-chat record yet ($(menu_dir)/open-chats); the agent menu's record hooks write it"
  [ -n "$CH_WARP_PID" ] || chats_err 'chats: not running in a Warp tab, so no chat is listed as due (due back is decided against the Warp this runs in)'
  for state in open due; do
    for i in ${RD_ORDER[@]+"${RD_ORDER[@]}"}; do
      [ "${CH_STATE[i]}" = "$state" ] || continue
      chats_line "$i" "$state"
      n=$((n + 1))
    done
  done
  [ "$n" -gt 0 ] || chats_err 'chats: no open or due chats'
  return 0
}

# --- restore
chats_restore() {
  local id="" dry=0 a opt i found=-1 whose why line tabdir k
  local targets=() names=() paths=() texts=() ids=() folders=() lines=()
  for a in "$@"; do
    case "$a" in
      -*)
        opt="${a#"${a%%[!-]*}"}"; opt="${opt//-/}"; opt="$(printf '%s' "$opt" | tr '[:upper:]' '[:lower:]')"
        case "$opt" in
          dryrun) dry=1 ;;
          allownewwindow) ;;
          *) chats_err "chats: unknown option $a"; chats_err "$CHATS_USAGE"; return 2 ;;
        esac ;;
      *)
        if [ -n "$id" ]; then chats_err 'chats: restore takes at most one session id'; chats_err "$CHATS_USAGE"; return 2; fi
        if ! [[ "$a" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || [ "${#a}" -gt 128 ]; then chats_err "chats: '$a' is not a session id"; return 2; fi
        id="$a" ;;
    esac
  done
  chats_context
  if [ -z "$CH_WARP_PID" ]; then chats_err 'chats: not running in a Warp tab: restore opens its tabs in the Warp this runs in'; return 1; fi
  if [ -n "$id" ]; then
    for i in ${RD_ORDER[@]+"${RD_ORDER[@]}"}; do [ "${CR_ID[i]}" = "$id" ] && { found=$i; break; }; done
    if [ "$found" -lt 0 ]; then chats_err "chats: the open-chat record has no chat $id ($(menu_dir)/open-chats)"; return 1; fi
    if [ "${CH_OPEN[found]}" = 1 ]; then
      if [ "${CH_SELF[found]}" = 1 ]; then whose='it is this chat'; else whose='it is open now in another tab'; fi
      chats_err "chats: not reopening chat $id: $whose, and a second copy would write to the same transcript"
      return 1
    fi
    targets=("$found")
  else
    for i in ${RD_ORDER[@]+"${RD_ORDER[@]}"}; do
      [ "${CR_VERDICT[i]}" = due ] || continue
      if [ "${CH_OPEN[i]}" = 1 ]; then printf 'chats: not reopening chat %s: it is open now\n' "${CR_ID[i]}"; continue; fi
      targets+=("$i")
    done
    if [ "${#targets[@]}" -eq 0 ]; then echo 'chats: no chats are due back'; return 0; fi
  fi
  tabdir="$(ro_tab_configs_dir)"
  for i in "${targets[@]}"; do
    why=""
    if [ ! -d "${CR_FOLDER[i]}" ]; then why="its folder ${CR_FOLDER[i]} no longer exists"
    elif ! line="$(agent_command "${CR_ENTRY[i]}" resume "${CR_MODE[i]}" 2>/dev/null)"; then why="agents.yaml has no '${CR_ENTRY[i]}' entry with a resume line"; fi
    if [ -n "$why" ]; then
      if [ -n "$id" ]; then chats_err "chats: not reopening chat ${CR_ID[i]}: $why"; return 1; fi
      printf 'chats: not reopening chat %s: %s\n' "${CR_ID[i]}" "$why"
      continue
    fi
    line="$line ${CR_ID[i]}"
    ro_tab_config "$tabdir" "${CR_ID[i]}" "${CR_FOLDER[i]}" "${CR_ENTRY[i]}" "${CR_MODE[i]}" "$line"
    RO_CFG_TEXT="# Warp tab config written by the chats skill: it reopens one chat and deletes itself.
${RO_CFG_TEXT#*$'\n'}"
    names+=("$RO_CFG_NAME"); paths+=("$RO_CFG_PATH"); texts+=("$RO_CFG_TEXT")
    ids+=("${CR_ID[i]}"); folders+=("${CR_FOLDER[i]}"); lines+=("$line")
  done
  if [ "${#names[@]}" -eq 0 ]; then echo 'chats: nothing to reopen'; return 0; fi
  if [ "$dry" = 1 ]; then
    for ((k = 0; k < ${#names[@]}; k++)); do
      printf 'chats: would reopen chat %s in a new tab, in %s: %s\n' "${ids[k]}" "${folders[k]}" "${lines[k]}"
    done
    return 0
  fi
  mkdir -p "$tabdir" 2>/dev/null
  (
    ro_strip_agent_env
    failed=0
    for ((k = 0; k < ${#names[@]}; k++)); do
      [ "$k" -gt 0 ] && sleep "$RO_DELAY"
      if printf '%s' "${texts[k]}" > "${paths[k]}" && ro_open_link "warp://tab_config/${names[k]}"; then
        printf 'chats: reopened chat %s in a new tab, in %s\n' "${ids[k]}" "${folders[k]}"
        # The reopen stamp, as the menu's restore does it: the record moves to this Warp now,
        # before the chat's own SessionStart (a Codex chat sends none until its first prompt),
        # so the gone sweep judges it under this Warp.
        rd_stamp_reopen "${ids[k]}" "$CH_WARP_PID" "$CH_WARP_MS" > /dev/null 2>&1 || true
      else
        chats_err "chats: could not reopen chat ${ids[k]}"; failed=1
      fi
    done
    exit "$failed"
  )
  return $?
}

# --- open
CHATS_OPEN_TAB=chats-open   # the tab config's name
CHATS_ALREADY_OPEN=3        # the exit code when a chat is open in the folder already

# chats_folder_key <path>: REPLY = the path without trailing slashes (but /).
chats_folder_key() {
  local p="$1"
  while [ "${#p}" -gt 1 ] && [ "${p%/}" != "$p" ]; do p="${p%/}"; done
  REPLY="$p"
}

# chats_resolve_folder <arg>: REPLY = the folder an `open` argument names, exit 0; else REPLY
# = why not, exit 1. A plain name (no slash, backslash, colon, ~, . or ..) is looked up first
# among the projects of the menu's Project list (the folders directly under projects_root,
# agent-menu.sh's list_projects): exactly, else ignoring case. Otherwise, or when no project
# has that name, it is a path, relative to the current folder, a leading ~ the home folder.
chats_resolve_folder() {
  local arg="$1" root plain=0 rows="" name path rest hit="" hits="" n=0 near="" full nc=0
  root="$(projects_root)"
  case "$arg" in */*|*\\*|*:*|.|..|'~'*) ;; *) plain=1 ;; esac
  if [ "$plain" = 1 ] && [ -n "$root" ]; then
    rows="$(list_projects "$root")"
    while IFS='	' read -r name path rest; do
      [ -n "$name" ] && [ "$name" = "$arg" ] && { hit="$path"; break; }
    done <<EOF
$rows
EOF
    if [ -z "$hit" ]; then
      shopt -q nocasematch && nc=1
      shopt -s nocasematch
      while IFS='	' read -r name path rest; do
        [ -n "$name" ] || continue
        if [[ "$name" == "$arg" ]]; then hit="$path"; hits="$hits${hits:+, }$name"; n=$((n + 1)); fi
        [[ "$name" == *"$arg"* ]] && near="$near${near:+, }$name"
      done <<EOF
$rows
EOF
      [ "$nc" = 1 ] || shopt -u nocasematch
      if [ "$n" -gt 1 ]; then REPLY="'$arg' matches more than one project under $root: $hits"; return 1; fi
    fi
    if [ -n "$hit" ]; then chats_folder_key "$hit"; return 0; fi
  fi
  full="$arg"
  case "$full" in '~') full="$HOME" ;; '~/'*) full="$HOME/${full#\~/}" ;; esac
  if [ -d "$full" ] && full="$(cd -- "$full" 2>/dev/null && pwd)"; then chats_folder_key "$full"; return 0; fi
  if [ "$plain" != 1 ]; then REPLY="there is no folder $full"
  elif [ -z "$root" ]; then REPLY="there is no folder $full, and agents.yaml sets no projects_root to look the name up in"
  else
    REPLY="no project is named '$arg' under the projects root $root, and there is no folder $full"
    [ -n "$near" ] && REPLY="$REPLY; projects with that in their name: $near"
  fi
  return 1
}

# chats_harness: REPLY = the harness the calling chat runs in (claude or codex), exit 1 when it
# cannot tell: its own record when the record has it, else Warp's per-pane AI_AGENT, else the
# harness's own variables (CLAUDECODE for Claude Code, CODEX_THREAD_ID for Codex).
chats_harness() {
  local i a
  for ((i = 0; i < CR_N; i++)); do
    [ "${CH_SELF[i]}" = 1 ] || continue
    case "${CR_HARNESS[i]}" in claude|codex) REPLY="${CR_HARNESS[i]}"; return 0 ;; esac
  done
  a="$(printf '%s' "${AI_AGENT:-}" | tr '[:upper:]' '[:lower:]')"
  case "$a" in claude*) REPLY=claude; return 0 ;; codex*) REPLY=codex; return 0 ;; esac
  if [ -n "${CLAUDECODE:-}" ]; then REPLY=claude; return 0; fi
  if [ -n "${CODEX_THREAD_ID:-}" ]; then REPLY=codex; return 0; fi
  return 1
}

# chats_default_line <harness>: REPLY = the line a new chat of the harness starts with when the
# caller has no entry, CH_SOURCE where it came from; as the new-warp-chat launcher resolves it:
# agents.yaml's <harness> block's `new` line when it runs <harness>, else the `commands` entry of
# Warp's standing tab config <tab configs>/<harness>.toml when it runs <harness>, else the bare
# command.
chats_default_line() {
  local h="$1" line f cmd=""
  local re='^[[:space:]]*commands[[:space:]]*=[[:space:]]*\[[[:space:]]*"(([^"\\]|\\.)*)"'
  if line="$(agent_command "$h" new 2>/dev/null)"; then
    if [ "${line%%[[:space:]]*}" = "$h" ]; then REPLY="$line"; CH_SOURCE="$(menu_dir)/agents.yaml ('$h' block, 'new' line)"; return 0; fi
    chats_err "chats: the '$h' block in $(menu_dir)/agents.yaml runs '${line%%[[:space:]]*}', not '$h'; not inheriting from it"
  fi
  f="$(ro_tab_configs_dir)/$h.toml"
  if [ -f "$f" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      if [[ "$line" =~ $re ]]; then cmd="${BASH_REMATCH[1]}"; break; fi
    done < "$f"
    cmd="${cmd//\\\"/\"}"; cmd="${cmd//\\\\/\\}"
    while [[ "$cmd" == [[:space:]]* ]]; do cmd="${cmd#?}"; done
    while [[ "$cmd" == *[[:space:]] ]]; do cmd="${cmd%?}"; done
    if [ "${cmd%%[[:space:]]*}" = "$h" ]; then REPLY="$cmd"; CH_SOURCE="$f"; return 0; fi
    [ -n "$cmd" ] && chats_err "chats: $f runs '${cmd%%[[:space:]]*}', not '$h'; not inheriting from it"
  fi
  REPLY="$h"; CH_SOURCE="no '$h' entry in $(menu_dir)/agents.yaml and no standing tab config at $f - the bare command"
}

chats_open() {
  local a opt anyway=0 done_opts=0 target="" prompt="" npos=0 folder key tphys rphys i n=0 what
  local harness entry="" mode="" am="" line tabdir
  for a in "$@"; do
    if [ "$done_opts" = 0 ] && [ "$a" = -- ]; then done_opts=1; continue; fi
    if [ "$done_opts" = 0 ] && [ "${#a}" -gt 1 ] && [ "${a#-}" != "$a" ] && [[ "$a" != *[[:space:]]* ]]; then
      opt="${a#"${a%%[!-]*}"}"; opt="${opt//-/}"; opt="$(printf '%s' "$opt" | tr '[:upper:]' '[:lower:]')"
      case "$opt" in
        anyway) anyway=1 ;;
        allownewwindow) ;;
        *) chats_err "chats: unknown option $a"; chats_err "$CHATS_USAGE"; return 2 ;;
      esac
      continue
    fi
    npos=$((npos + 1))
    if [ "$npos" = 1 ]; then target="$a"; elif [ "$npos" = 2 ]; then prompt="$a"; fi
  done
  if [ "$npos" -lt 1 ] || [ "$npos" -gt 2 ] || [ -z "${target//[[:space:]]/}" ]; then
    chats_err 'chats: open takes a folder or project name and at most one prompt (quote the prompt as one argument)'
    chats_err "$CHATS_USAGE"
    return 2
  fi
  if ! chats_resolve_folder "$target"; then chats_err "chats: not opening a chat: $REPLY"; return 1; fi
  folder="$REPLY"; key="$folder"
  chats_context
  # A chat open in the folder: the same path, or the same folder once links are resolved.
  tphys="$(cd -P -- "$folder" 2>/dev/null && pwd)"
  local here=()
  for i in ${RD_ORDER[@]+"${RD_ORDER[@]}"}; do
    [ "${CH_OPEN[i]}" = 1 ] || continue
    chats_folder_key "${CR_FOLDER[i]}"
    if [ "$REPLY" != "$key" ]; then
      rphys="$(cd -P -- "${CR_FOLDER[i]}" 2>/dev/null && pwd)" || continue
      [ -n "$tphys" ] && [ "$rphys" = "$tphys" ] || continue
    fi
    here+=("$i")
  done
  if [ "${#here[@]}" -gt 0 ] && [ "$anyway" = 0 ]; then
    for i in "${here[@]}"; do chats_line "$i" open; done
    if [ "${#here[@]}" = 1 ]; then what='a chat is'; else what="${#here[@]} chats are"; fi
    chats_err "chats: not opening a new chat: $what open in $folder already (above)"
    chats_err 'chats: run open again with --anyway to open a second chat there'
    return "$CHATS_ALREADY_OPEN"
  fi
  if [ -z "$CH_WARP_PID" ]; then chats_err 'chats: not running in a Warp tab: open opens its tab in the Warp this runs in'; return 1; fi
  if ! chats_harness; then
    chats_err 'chats: cannot tell whether this runs in Claude Code or Codex (no record of this chat, and none of AI_AGENT, CLAUDECODE or CODEX_THREAD_ID is set)'
    return 1
  fi
  harness="$REPLY"
  # The caller's own entry and mode, else the harness's default.
  if [ -n "${AGENT_MENU_ENTRY:-}" ]; then
    if cfg_has_block "$AGENT_MENU_ENTRY"; then
      entry="$AGENT_MENU_ENTRY"
      if [ -n "${AGENT_MENU_MODE:-}" ]; then
        am="$(resolve_mode "$entry" "$AGENT_MENU_MODE")" || {
          chats_err "chats: the '$entry' block in $(menu_dir)/agents.yaml lists no mode '$AGENT_MENU_MODE'; using the block's own lines"; am=""; }
      fi
      line="$(agent_command "$entry" new "$am")"
      CH_SOURCE="$(menu_dir)/agents.yaml ('$entry' block${am:+, mode '$am'}, 'new' line)"
    else
      chats_err "chats: no '$AGENT_MENU_ENTRY' block with a 'new' line in $(menu_dir)/agents.yaml; starting $harness's default"
    fi
  fi
  if [ -z "$entry" ]; then
    chats_default_line "$harness"; line="$REPLY"
    cfg_has_block "$harness" && entry="$harness"
  fi
  printf 'chats: launch line [%s] - from %s\n' "$line" "$CH_SOURCE"
  # The prompt as one argument, newlines collapsed to a space and trimmed, as new-warp-chat does.
  prompt="${prompt//$'\r'/$'\n'}"
  while [[ "$prompt" == *$'\n\n'* ]]; do prompt="${prompt//$'\n\n'/$'\n'}"; done
  prompt="${prompt//$'\n'/ }"
  while [[ "$prompt" == [[:space:]]* ]]; do prompt="${prompt#?}"; done
  while [[ "$prompt" == *[[:space:]] ]]; do prompt="${prompt%?}"; done
  [ -n "$prompt" ] && line="$line $(shell_quote "$prompt")"
  tabdir="$(ro_tab_configs_dir)"
  ro_tab_config "$tabdir" "" "$folder" "$entry" "$am" "$line" "$CHATS_OPEN_TAB"
  RO_CFG_TEXT="# Warp tab config written by the chats skill: it opens one new chat and deletes itself.
${RO_CFG_TEXT#*$'\n'}"
  mkdir -p "$tabdir" 2>/dev/null
  if ! ( ro_strip_agent_env; printf '%s' "$RO_CFG_TEXT" > "$RO_CFG_PATH" && ro_open_link "warp://tab_config/$RO_CFG_NAME" ); then
    chats_err "chats: could not open the chat (tab config $RO_CFG_PATH)"
    return 1
  fi
  printf 'chats: opened a new %s chat in a new tab, in %s\n' "$harness" "$folder"
  return 0
}

# --- The commands. Each takes the arguments after its name and returns the exit code; a new
# command is one function and one line here, plus its usage line.
chats_main() {
  local cmd="${1:-}"
  [ $# -gt 0 ] && shift
  case "$cmd" in
    help|-h|--help) printf '%s\n' "$CHATS_USAGE"; return 0 ;;
    list) chats_list "$@" ;;
    restore) chats_restore "$@" ;;
    open) chats_open "$@" ;;
    *)
      [ -n "$cmd" ] && chats_err "chats: unknown command '$cmd'"
      chats_err "$CHATS_USAGE"
      return 2 ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  chats_main "$@"
  exit $?
fi
