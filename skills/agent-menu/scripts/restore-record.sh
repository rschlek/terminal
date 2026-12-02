#!/usr/bin/env bash
# restore-record: keeps the open-chat record, one small JSON file per chat that runs in a
# Warp tab, written from the chat's SessionStart and SessionEnd hooks. macOS and Linux;
# bash 3.2 or later, nothing beyond coreutils, ps, sed and awk. The Windows twin is
# restore-record.ps1 and writes the same file.
#
# A harness runs it as a command hook with the hook's JSON on stdin and the harness name
# (claude | codex) as the only argument:
#
#   bash '<AGENT_MENU_DIR>/restore-record.sh' claude
#
# It reads session_id, cwd, hook_event_name, source (SessionStart) and reason (SessionEnd),
# writes $AGENT_MENU_DIR/open-chats/<session id>.json, prints nothing and always exits 0,
# so it never blocks a chat.
#
# SessionStart records a chat only when it is a real chat in a Warp tab: the chat process
# (CLAUDE_PID for Claude Code, else the nearest claude or codex ancestor) has a Warp process
# above it and no other claude or codex process in between (a chat started from inside
# another chat's tool is skipped), and for Claude Code it is not a print session
# (CLAUDE_CODE_ENTRYPOINT sdk-*, or CLAUDE_CODE_SESSION_ATTENDED=0). The ancestry is walked
# from the hook's parent up to the first Warp process, one `ps -p` call per process, so a walk
# reads the few processes on the chain, not the whole process table. The record keeps the
# folder, the agent-menu entry
# (AGENT_MENU_ENTRY, set by the agent menu; the harness name when unset) and mode
# (AGENT_MENU_MODE), the first and last start, the chat and Warp process ids with their
# start times, and the end. A record that exists already (a resume or a compaction keeps
# the session id) keeps its first start and loses any earlier end; a new session id in a
# chat process that already has a record (after /clear, an in-chat /resume or a fork)
# takes that record's first start, so the tab keeps its place.
#
# After recording a chat, SessionStart runs the gone sweep (restore-due.sh, beside this script,
# has the rule): the other chats recorded under the same Warp whose process is gone get end =
# now and end_reason `gone`. It reads the records, and makes one `ps` call with command lines
# only when one of them is due a check.
#
# SessionEnd only updates an existing record (end time and reason), with no ancestry, so it
# fits the harness's short SessionEnd budget. A session without a record is left alone.
# Each file is written to a temp file and renamed into place.
#
# Times are UTC ISO-8601 with milliseconds (.000 where `date` has no %N; process start
# times come from `ps -o lstart` and are whole seconds). Nothing secret is read or written.
#
# Environment:
#   AGENT_MENU_DIR               the agent-menu folder (default ${XDG_CONFIG_HOME:-~/.config}/agent-menu)
#   AGENT_MENU_RECORD_LOG        a file to append one line per run to (debugging)
#   AGENT_MENU_RECORD_ANCESTRY   tests only: a file standing in for the process ancestry, one
#                                `<pid><TAB><name><TAB><start><TAB><args>` line per process
#                                from the hook's parent upward
#   AGENT_MENU_RECORD_PROCESSES  tests only: a file standing in for the process table, one
#                                `<pid><TAB><parent pid><TAB><name><TAB><start><TAB><args>`
#                                line per process, the first line being the hook's own
#                                process; the walk and the gone sweep run on it as on `ps`
#                                (with an injected ancestry there is no table, and the sweep
#                                marks nothing)
# Git Bash on Windows has no usable `ps -o`, so there the ancestry is empty and nothing is
# recorded; Windows uses restore-record.ps1.
#
# Codex runs a chat's hooks in the process that holds the chat's session. That is the chat's
# own codex process only when Codex runs without its shared background server (the
# daemon_auto_start feature, on by default): with `--no-daemon`, or a launch the server cannot
# take, such as one with a `-c` override other than a feature flag. A session in the background
# server has `codex app-server` above its hooks, not the chat's tab: such a start is skipped, by
# its arguments, or because the walk finds another codex process (the chat that started the
# server) or no Warp process above it. Codex runs a hook command through `$SHELL -lc`, sends
# SessionStart with the chat's first prompt, not when the chat opens, and SessionEnd only when
# the chat is ended inside Codex.

harness="${1:-}"
TAB="$(printf '\t')"
US="$(printf '\037')"
KEYS="version session_id harness folder entry mode first_start last_start last_start_source chat_pid chat_start warp_pid warp_start end end_reason"
outcome=""

now_stamp() {
  local s
  s="$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ 2>/dev/null)"
  case "$s" in *N*|*%*|'') s="$(date -u +%Y-%m-%dT%H:%M:%S).000Z" ;; esac
  printf '%s' "$s"
}
log() {
  [ -n "${AGENT_MENU_RECORD_LOG:-}" ] || return 0
  printf '%s %s %s\n' "$(now_stamp)" "$harness" "$*" >> "$AGENT_MENU_RECORD_LOG" 2>/dev/null || true
}

# json_token <text> <key>: REPLY = the raw token of the first "key": scalar in text - null,
# a number, or a quoted string with its escapes as written. Exit 1 when there is none.
json_token() {
  local re="\"$2\"[[:space:]]*:[[:space:]]*(null|-?[0-9]+|\"([^\"\\\\]|\\\\.)*\")"
  [[ "$1" =~ $re ]] || return 1
  REPLY="${BASH_REMATCH[1]}"
}
# json_quote <s>: REPLY = s as a JSON string token.
json_quote() {
  local s="$1"
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"
  s="${s//$TAB/\\t}"; s="${s//$'\n'/\\n}"; s="${s//$'\r'/\\r}"
  REPLY="\"$s\""
}
unquote() { REPLY="${1#\"}"; REPLY="${REPLY%\"}"; }

# read_record <file>: rec_<key> = each key's raw token; exit 1 when it is not a record.
read_record() {
  local text k
  text="$(cat "$1" 2>/dev/null)" || return 1
  json_token "$text" session_id || return 1
  for k in $KEYS; do
    if json_token "$text" "$k"; then printf -v "rec_$k" '%s' "$REPLY"; else printf -v "rec_$k" '%s' null; fi
  done
}
# write_record <dir> <id>: the rec_<key> tokens, fixed key order, one key per line (the same
# text restore-record.ps1 writes), to a temp file renamed over <dir>/<id>.json.
write_record() {
  local tmp="$1/.$2.$$.tmp" k n sep
  {
    printf '{\n'
    for k in $KEYS; do
      n="rec_$k"; sep=","; [ "$k" = end_reason ] && sep=""
      printf '  "%s": %s%s\n' "$k" "${!n:-null}" "$sep"
    done
    printf '}\n'
  } > "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$1/$2.json" || { rm -f "$tmp"; return 1; }
}

# --- The ancestry, one line per process from the hook's parent up to the first Warp process
# (at most 64):
# <pid> TAB <kind: claude | codex | warp | -> TAB <wrapper: w for node or bun, else -> TAB <start>
#   TAB <server: s for Codex's shared background server, else ->
# A node or bun process counts as an agent when its arguments name the agent's package. The
# server is `codex app-server` (with `--managed-daemon` when a chat started it).
AWK_KIND='
function base(nm,   n, parts) { n = split(nm, parts, "\\"); nm = parts[n]; sub(/.*\//, "", nm); nm = tolower(nm); sub(/\.exe$/, "", nm); return nm }
function kind(nm, args,   n) {
  n = base(nm)
  if (n == "claude" || n == "codex") return n
  if (n == "node" || n == "bun") {
    if (index(args, "@anthropic-ai/claude-code") || index(args, "@anthropic-ai\\claude-code")) return "claude"
    if (index(args, "@openai/codex") || index(args, "@openai\\codex")) return "codex"
    return "-"
  }
  if (substr(n, 1, 4) == "warp" || (index(args, ".app/Contents/MacOS/") && index(tolower(args), "warp"))) return "warp"
  return "-"
}
function wrap(nm,   n) { n = base(nm); return (n == "node" || n == "bun") ? "w" : "-" }
function server(args,   w) {
  if (args ~ /(^|[ \t])--managed-daemon([ \t]|$)/) return "s"
  split(args, w, " ")
  return (w[2] == "app-server") ? "s" : "-"
}
'
AWK_LINE='NF >= 2 { s = $3; if (s == "") s = "-"; print $1 "\t" kind($2, $4) "\t" wrap($2) "\t" s "\t" server($4) }'

# proc_info <pid>: P_PARENT, P_NAME, P_START and P_ARGS for one process (the name is the first
# word of its arguments); exit 1 when it is not running. One `ps` call for that process alone,
# or its line in the AGENT_MENU_RECORD_PROCESSES table in tests.
proc_info() {
  local line w1 w2 w3 w4 w5
  if [ -n "${AGENT_MENU_RECORD_PROCESSES:-}" ]; then
    line="$(awk -F "$TAB" -v p="$1" -v us="$US" '$1 == p { print $2 us $3 us $4 us $5; exit }' "$AGENT_MENU_RECORD_PROCESSES" 2>/dev/null)"
    [ -n "$line" ] || return 1
    IFS="$US" read -r P_PARENT P_NAME P_START P_ARGS <<EOF
$line
EOF
    [ -n "$P_START" ] || P_START=-
  else
    line="$(ps -o ppid= -o lstart= -o args= -p "$1" 2>/dev/null)" || return 1
    read -r P_PARENT w1 w2 w3 w4 w5 P_ARGS <<EOF
$line
EOF
    P_START="$w1 $w2 $w3 $w4 $w5"
    P_NAME="${P_ARGS%% *}"
  fi
  [[ "$P_PARENT" =~ ^[0-9]+$ ]]
}
# is_warp <name> <args>: exit 0 when the process is Warp, by the rule kind() applies.
is_warp() {
  local n="${1##*/}"
  n="${n##*\\}"
  case "$n" in [Ww][Aa][Rr][Pp]*) return 0 ;; esac
  case "$2" in *.app/Contents/MacOS/*) case "$2" in *[Ww][Aa][Rr][Pp]*) return 0 ;; esac ;; esac
  return 1
}
ancestry() {
  if [ -n "${AGENT_MENU_RECORD_ANCESTRY:-}" ]; then
    awk -F "$TAB" "$AWK_KIND$AWK_LINE" "$AGENT_MENU_RECORD_ANCESTRY"
    return
  fi
  local p="$PPID" n=0 lines=""
  if [ -n "${AGENT_MENU_RECORD_PROCESSES:-}" ]; then
    p="$(awk -F "$TAB" '$1 ~ /^[0-9]+$/ { print $1; exit }' "$AGENT_MENU_RECORD_PROCESSES" 2>/dev/null)"
    proc_info "$p" || return 0
    p="$P_PARENT"
  fi
  while [ "$n" -lt 64 ] && proc_info "$p"; do
    lines="$lines$p$TAB$P_NAME$TAB$P_START$TAB$P_ARGS
"
    n=$((n + 1))
    is_warp "$P_NAME" "$P_ARGS" && break
    if [ "$P_PARENT" = "$p" ] || [ "$P_PARENT" = 0 ]; then break; fi
    p="$P_PARENT"
  done
  printf '%s' "$lines" | awk -F "$TAB" "$AWK_KIND$AWK_LINE"
}
# iso_time <start>: REPLY = the start as UTC ISO-8601 (an ISO value is kept as it is).
iso_time() {
  local e
  case "$1" in
    ''|-) return 1 ;;
    [0-9][0-9][0-9][0-9]-*T*) REPLY="$1"; return 0 ;;
  esac
  e="$(date -d "$1" +%s 2>/dev/null)" || e="$(date -j -f '%a %b %d %T %Y' "$1" +%s 2>/dev/null)" || return 1
  REPLY="$(date -u -d "@$e" +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null || date -u -r "$e" +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null)" || return 1
  [ -n "$REPLY" ]
}

session_start() {
  if [ "$harness" = claude ]; then
    case "${CLAUDE_CODE_ENTRYPOINT:-}" in sdk*) outcome="skipped: print session"; return ;; esac
    if [ "${CLAUDE_CODE_SESSION_ATTENDED:-}" = 0 ]; then outcome="skipped: print session"; return; fi
  fi
  local lines n=0 i chat=-1 j warp=-1 p k w s v
  local -a P K W S V
  lines="$(ancestry)"
  while IFS="$TAB" read -r p k w s v; do
    [ -n "$p" ] || continue
    P[n]="$p"; K[n]="$k"; W[n]="$w"; S[n]="$s"; V[n]="$v"; n=$((n + 1))
  done <<EOF
$lines
EOF
  # The chat process: CLAUDE_PID when it is an ancestor, else the nearest process of the harness.
  if [ "$harness" = claude ] && [ -n "${CLAUDE_PID:-}" ]; then
    for ((i = 0; i < n; i++)); do [ "${P[i]}" = "$CLAUDE_PID" ] && { chat=$i; break; }; done
  fi
  if [ "$chat" -lt 0 ]; then
    for ((i = 0; i < n; i++)); do [ "${K[i]}" = "$harness" ] && { chat=$i; break; }; done
  fi
  if [ "$chat" -lt 0 ]; then outcome="skipped: no chat process"; return; fi
  if [ "$harness" = codex ] && [ "${V[chat]}" = s ]; then
    outcome="skipped: the chat runs in Codex's shared background server (launch it with --no-daemon)"; return
  fi
  j=$((chat + 1))
  # A node or bun wrapper right above the chat (an npm launcher) is part of the chat.
  while [ "$j" -lt "$n" ] && [ "${K[j]}" = "$harness" ] && [ "${W[j]}" = w ]; do j=$((j + 1)); done
  for ((; j < n; j++)); do
    case "${K[j]}" in
      claude|codex) outcome="skipped: nested under ${K[j]} ${P[j]}"; return ;;
      warp) warp=$j; break ;;
    esac
  done
  if [ "$warp" -lt 0 ]; then outcome="skipped: no Warp process above the chat"; return; fi

  local file="$dir/$sid.json" chat_start="" warp_start="" first="$now" had=0 f t fs
  iso_time "${S[chat]}" && chat_start="$REPLY"
  iso_time "${S[warp]}" && warp_start="$REPLY"
  if [ -f "$file" ] && read_record "$file" && [ "$rec_first_start" != null ]; then
    had=1; unquote "$rec_first_start"; first="$REPLY"
  elif [ -n "$chat_start" ] && [ -d "$dir" ]; then
    # A new id in a chat process that already has a record keeps the tab's place.
    while IFS= read -r f; do
      [ -n "$f" ] && [ "$f" != "$file" ] || continue
      t="$(cat "$f" 2>/dev/null)" || continue
      json_token "$t" chat_start && [ "$REPLY" = "\"$chat_start\"" ] || continue
      json_token "$t" first_start && [ "$REPLY" != null ] || continue
      unquote "$REPLY"; fs="$REPLY"
      [[ "$fs" < "$first" ]] && first="$fs"
    done <<EOF
$(grep -l "\"chat_pid\": ${P[chat]}," "$dir"/*.json 2>/dev/null)
EOF
  fi
  [ -f "$file" ] && had=1
  rec_version=1
  rec_session_id="\"$sid\""
  json_quote "$harness"; rec_harness="$REPLY"
  rec_folder="$cwd_token"
  json_quote "${AGENT_MENU_ENTRY:-$harness}"; rec_entry="$REPLY"
  if [ -n "${AGENT_MENU_MODE:-}" ]; then json_quote "$AGENT_MENU_MODE"; rec_mode="$REPLY"; else rec_mode=null; fi
  rec_first_start="\"$first\""
  rec_last_start="\"$now\""
  rec_last_start_source="$source_token"
  rec_chat_pid="${P[chat]}"
  if [ -n "$chat_start" ]; then rec_chat_start="\"$chat_start\""; else rec_chat_start=null; fi
  rec_warp_pid="${P[warp]}"
  if [ -n "$warp_start" ]; then rec_warp_start="\"$warp_start\""; else rec_warp_start=null; fi
  rec_end=null
  rec_end_reason=null
  mkdir -p "$dir" || return
  write_record "$dir" "$sid" || { outcome="write failed"; return; }
  unquote "$source_token"
  if [ "$had" = 1 ]; then outcome="updated (source $REPLY)"; else outcome="recorded (source $REPLY)"; fi
  start_sweep "${P[warp]}" "$warp_start"
}

# start_sweep <warp pid> <warp start>: the gone sweep for the Warp this chat runs in
# (restore-due.sh, beside this script, has the rule and the functions). It reads the records,
# and only when one of them is due a check, makes one `ps` call for the process table.
start_sweep() {
  local here="." nowms wms
  [ -n "$2" ] || return 0
  case "${BASH_SOURCE[0]}" in */*) here="${BASH_SOURCE[0]%/*}" ;; esac
  [ -f "$here/restore-due.sh" ] || return 0
  # shellcheck source=restore-due.sh
  . "$here/restore-due.sh" || return 0
  rd_iso_ms "$now" || return 0; nowms="$REPLY"
  rd_iso_ms "$2" || return 0; wms="$REPLY"
  rd_read_open_ended "$dir" || return 0
  rd_gone_sweep "$1" "$wms" "$nowms"
  [ -z "$RD_SWEPT" ] || outcome="$outcome; marked gone: $RD_SWEPT"
}

session_end() {
  local file="$dir/$sid.json"
  if [ ! -f "$file" ]; then outcome="no record"; return; fi
  if ! read_record "$file"; then outcome="unreadable record left as it is"; return; fi
  rec_end="\"$now\""
  rec_end_reason="$reason_token"
  write_record "$dir" "$sid" || { outcome="write failed"; return; }
  unquote "$reason_token"
  outcome="ended ($REPLY)"
}

main() {
  case "$harness" in claude|codex) ;; *) log "unknown harness '$harness'"; return 0 ;; esac
  [ -t 0 ] && return 0
  now="$(now_stamp)"
  local payload trimmed ev
  payload="$(cat)"
  trimmed="${payload#"${payload%%[![:space:]]*}"}"
  trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
  case "$trimmed" in '{'*'}') ;; *) log "stdin is not a JSON object"; return 0 ;; esac
  sid=""; ev=""
  json_token "$payload" session_id && { unquote "$REPLY"; sid="$REPLY"; }
  json_token "$payload" hook_event_name && { unquote "$REPLY"; ev="$REPLY"; }
  if ! [[ "$sid" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || [ "${#sid}" -gt 128 ]; then log "$ev no usable session_id"; return 0; fi
  cwd_token=null; source_token=null; reason_token=null
  json_token "$payload" cwd && cwd_token="$REPLY"
  json_token "$payload" source && source_token="$REPLY"
  json_token "$payload" reason && reason_token="$REPLY"
  dir="${AGENT_MENU_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-menu}/open-chats"
  case "$ev" in
    SessionStart) session_start ;;
    SessionEnd) session_end ;;
    *) outcome="ignored" ;;
  esac
  log "$ev $sid $outcome"
}

main "$@" > /dev/null 2>&1
exit 0
