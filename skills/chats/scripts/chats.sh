#!/usr/bin/env bash
# chats: lists the Claude Code and Codex chats open in Warp tabs now and the chats due back
# since Warp last closed, and reopens chats in new tabs of the running Warp window. macOS and
# Linux (the tests also run under Git Bash); bash 3.2 or later. The Windows twin is chats.ps1
# and prints the same lines.
#
#   chats.sh list
#   chats.sh restore [<session id>] [--dry-run] [--allow-new-window]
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
# under counts too; it is marked "(this chat)". Git Bash's ps has no -o, so there nothing is open
# and no Warp is found (the tests stand in for the process table).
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
# help     This usage. Exit 0.
#
# Environment (tests only): the agent menu's own - AGENT_MENU_DIR, WARP_TAB_CONFIGS_DIR,
# CLAUDE_CONFIG_DIR, AGENT_MENU_ANCESTRY, AGENT_MENU_PROCESS_SNAPSHOT, AGENT_MENU_OPEN_LINK.

chats_here="."
case "${BASH_SOURCE[0]}" in */*) chats_here="${BASH_SOURCE[0]%/*}" ;; esac
CHATS_MENU_SCRIPTS="$chats_here/../../agent-menu/scripts"
CHATS_USAGE='usage: chats.sh list
       chats.sh restore [<session id>] [--dry-run] [--allow-new-window]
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

# chats_context: the records (CR_* from restore-due.sh, RD_ORDER the first-start order) with
# their verdicts, CH_OPEN[i] and CH_SELF[i] (1 or 0), CH_STATE[i] (open, due or empty), and the
# Warp this script runs in (CH_WARP_PID, CH_WARP_START, CH_WARP_MS; empty outside Warp).
chats_context() {
  local i want="" anc="" alive="" latest=""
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
  CH_OPEN=(); CH_SELF=(); CH_STATE=()
  for ((i = 0; i < CR_N; i++)); do
    CH_OPEN[i]=0; CH_SELF[i]=0; CH_STATE[i]=""
    [ -z "${CR_SUP[i]}" ] && [ -z "${CR_END_MS[i]}" ] && [ -n "${CR_CPID[i]}" ] && want="$want ${CR_CPID[i]}"
  done
  # Open: as agent-menu.sh's open_chat_ids decides it, from one process snapshot, except that a
  # chat in this script's own ancestry is open too (and is this chat).
  if [ -n "$want" ]; then
    anc="$(chats_ancestry)"
    alive="$(process_snapshot | awk -F '\t' -v want="$want" '
      BEGIN { k = split(want, w, " "); for (j = 1; j <= k; j++) wanted[w[j]] = 1 }
      ($1 in wanted) && !($1 in done) { done[$1] = 1; print $1 "\t" $3 }')"
    for ((i = 0; i < CR_N; i++)); do
      [ -z "${CR_SUP[i]}" ] && [ -z "${CR_END_MS[i]}" ] && [ -n "${CR_CPID[i]}" ] || continue
      chats_match "${CR_CPID[i]}" "${CR_CSTART_MS[i]}" "$anc" && CH_SELF[i]=1
      if [ "${CH_SELF[i]}" = 1 ] || chats_match "${CR_CPID[i]}" "${CR_CSTART_MS[i]}" "$alive"; then CH_OPEN[i]=1; fi
    done
  fi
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

# --- list
chats_list() {
  local state i n=0 title
  if [ $# -gt 0 ]; then chats_err 'chats: list takes no arguments'; chats_err "$CHATS_USAGE"; return 2; fi
  chats_context
  [ -d "$(menu_dir)/open-chats" ] || chats_err "chats: there is no open-chat record yet ($(menu_dir)/open-chats); the agent menu's record hooks write it"
  [ -n "$CH_WARP_PID" ] || chats_err 'chats: not running in a Warp tab, so no chat is listed as due (due back is decided against the Warp this runs in)'
  for state in open due; do
    for i in ${RD_ORDER[@]+"${RD_ORDER[@]}"}; do
      [ "${CH_STATE[i]}" = "$state" ] || continue
      chats_title "$i"; title="$REPLY"
      [ "${CH_SELF[i]}" = 1 ] && title="(this chat) $title"
      printf '%s\t%s\t%s\t%s\t%s\n' "$state" "${CR_HARNESS[i]}" "${CR_ID[i]}" "${CR_FOLDER[i]}" "$title"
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
      else
        chats_err "chats: could not reopen chat ${ids[k]}"; failed=1
      fi
    done
    exit "$failed"
  )
  return $?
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
