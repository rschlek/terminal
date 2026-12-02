#!/usr/bin/env bash
# restore-due: picks which recorded chats are due back when Warp starts fresh. It reads the
# open-chat record that restore-record.sh keeps and prints the chats to reopen, in the order
# they were first opened. macOS and Linux (also runs under Git Bash); bash 3.2 or later and
# nothing else. The Windows twin is restore-due.ps1 and prints the same lines.
#
#   restore-due.sh --warp-pid <pid> --warp-start <start> [--latest-only] [--prune] [--explain] [--log]
#
# --warp-pid and --warp-start name the Warp instance running now: the Warp process id and
# its start time in UTC ISO-8601 (YYYY-MM-DDTHH:MM:SS.fffZ, the form the record uses). Chats
# recorded under it are running or already reopened, so they are never due. The rule for the
# earlier instances is in references/menu-details.md, "Which chats are due back".
#
# --latest-only, which the menu's first restore passes, keeps only the chats due from the
# earlier Warp instance that was active last; the chats due from older instances get the
# verdict `older` and are pruned with the closed ones, so a first restore does not reopen
# every quit of the last 30 days.
#
# A record the gone sweep marked (end_reason `gone`, below) is closed outright: the sweep saw
# its chat process gone while its Warp still ran, and its end is the sweep's time, not the
# close's, so it never joins the burst rule.
#
# Output: one line per due chat, the earliest first start first,
#   <session id> TAB <harness> TAB <folder> TAB <entry> TAB <mode, empty when none>
# With --explain, one line per record instead, in the same order, then one per file that is
# not a record:
#   <due|closed|current|superseded|older|expired|skipped> TAB <session id or file name> TAB <why>
#
# Without --prune it only reads. --prune, which the restore passes once per fresh Warp start,
# then tidies the earlier instances' records on the same verdicts: it deletes the closed,
# superseded, older and expired ones and clears the end of each due one, so a chat that does
# not come back is still due at the next start. Records under the current instance and files
# that are not records are never touched. --log first appends one block to restore-log.txt in
# the agent-menu folder (rd_write_log, below); a log that cannot be written is skipped. Exit
# code 0, or 2 on a bad argument.
#
# Sourced (. restore-due.sh) it defines these functions and runs nothing:
#   rd_read_open_chats <open-chats folder>   fills the CR_* arrays below; files that are not
#                                            records go to SK_FILE / SK_PROBLEM (SK_N of them)
#   rd_read_open_ended <open-chats folder>   the same for the records with `"end": null` only
#                                            (one grep call); exit 1 when there are none
#   rd_chat_tabs                            one record per tab: sets CR_SUP[i] to the session id
#                                            of the tab's newest record, empty for that one
#   rd_same_process <pid> <ms> <pid> <ms>    exit 0 when the two (pid, start) pairs name one
#                                            process (an empty start matches any)
#   rd_verdicts <warp pid> <warp start ms> [latest]
#                                            sets CR_VERDICT[i] and CR_REASON[i] (calls rd_chat_tabs);
#                                            `latest` is --latest-only
#   rd_order                                 RD_ORDER = the record indexes, earliest first start first
#   rd_prune                                 the --prune step, on the verdicts
#   rd_write_log <warp pid> [<now ms>] [<log file>]
#                                            appends one block to the restore log (the --log
#                                            step); never fails
#   rd_stamp_reopen <session id> <warp pid> <warp start ms> [<now ms>]
#                                            stamps a chat the restore reopens: that Warp's
#                                            warp_pid and warp_start, last_start now,
#                                            last_start_source `reopen`, no end
#   rd_gone_sweep <warp pid> <warp start ms> <now ms> [<process table>]
#                                            the gone sweep for one running Warp, on the records
#                                            read; RD_SWEPT = the session ids it marked
#   rd_menu_sweep [<now ms>]                 the whole sweep as the menu runs it: the records,
#                                            one process query, the Warp above this shell
#   rd_resume_hits <want> <start field> <command field>
#                                            which process lines (stdin) resume which chats (the
#                                            chats skill uses it too)
#   rd_iso_ms <ISO-8601 text>                REPLY = milliseconds since 1970; exit 1 when unreadable
# Records are CR_N long, indexed from 0: CR_ID, CR_HARNESS, CR_FOLDER, CR_ENTRY, CR_MODE
# (strings, unescaped; CR_MODE empty when none, CR_ENTRY falls back to the harness),
# CR_FIRST, CR_LAST, CR_END, CR_END_REASON (as in the record, empty for null), CR_CPID,
# CR_WPID, CR_FIRST_MS, CR_LAST_MS, CR_CSTART_MS, CR_WSTART_MS, CR_END_MS (empty when
# absent), CR_FILE and CR_TEXT (the file and its text).
#
# THE GONE SWEEP. Nothing tells the record when a chat's tab is closed with its X: Codex sends
# no SessionEnd then, and Claude Code's may not land in time. So the menu at its start and
# restore-record.sh at a chat's SessionStart look for chats that are gone. A record is marked
# when its warp_pid and warp_start name the Warp that runs the caller (the nearest Warp process
# above it), it has no end, it was last started (or stamped by a reopen) more than 60 s ago,
# and its chat is not alive: no running process has its chat_pid with a start within 2 s of
# chat_start, and no running process's command line resumes its session id (rd_resume_hits).
# The mark is `end` = now and `end_reason` = `gone`. Records of earlier Warps are left to the
# verdicts above. When in doubt nothing is marked: no Warp found, no process table, a table
# that does not hold that Warp, a record with a start time that cannot be read or an end that
# is not null, or, for a chat whose own process is gone, a live process of its harness (claude;
# codex or node for Codex) whose command line is empty or cannot be read (ps shows `[name]`). With no candidate record there is no process query at all, and one `ps` call
# with command lines otherwise. Git Bash's ps has no -o, so there nothing is marked.
#
# Environment:
#   AGENT_MENU_DIR               the agent-menu folder (default ${XDG_CONFIG_HOME:-~/.config}/agent-menu);
#                                the records are in its open-chats folder
#   AGENT_MENU_RECORD_PROCESSES  tests only: a file standing in for the sweep's process table,
#                                one `<pid><TAB><parent pid><TAB><name><TAB><start><TAB><command
#                                line>` line per process, the first being the caller's own; a
#                                file that cannot be read is a failed query. With
#                                AGENT_MENU_ANCESTRY or AGENT_MENU_RECORD_ANCESTRY set and no
#                                table, the sweep marks nothing

# The burst window. The ends that fall within this many milliseconds of an earlier Warp's last
# end are one burst: the last thing that happened before that Warp went away. The laptop close
# test measured a quit ending three chats within 0.3 s and a window close within 25 ms; five
# SessionEnds at once took about 0.55 s of wall time under the record script, since each hook
# starts its own interpreter, so the spread grows with the number of chats and with a busy
# machine. A tab's X fires its SessionEnd 1 to 2 s after the click, and in a live test a chat
# closed with its X ended 22 s before the quit burst. 5 s is about nine times the widest
# measured spread and still well inside that 22 s gap. A tab closed less than 5 s before a quit
# comes back, which costs one click; a window too narrow would leave out a chat of the quit,
# which is the failure that matters.
RD_BURST_WINDOW_MS=5000
# A record of an earlier Warp last active longer ago than this, counted back from the current
# Warp's start, is expired and deleted on --prune, due or not: Claude Code keeps a chat's
# transcript for 30 days by default (cleanupPeriodDays), and cannot resume it after.
RD_MAX_AGE_DAYS=30
# Two start times of one process can differ a little: restore-record.sh records whole seconds
# (from `ps -o lstart`) while a caller may pass milliseconds. One process id with starts this
# close is one process; a reused id belongs to a process that started later.
RD_SAME_START_TOLERANCE_MS=2000
# The gone sweep leaves a record alone for this long after its last start (or its reopen stamp),
# so a chat that is still starting is never marked.
RD_GONE_GRACE_MS=60000
# The end_reason the gone sweep writes, and the last_start_source of a reopen stamp.
RD_GONE_REASON=gone
RD_REOPEN_SOURCE=reopen
# The restore log keeps this many restores.
RD_LOG_KEEP=10

# --- JSON without a JSON library, as in restore-record.sh: a record is a flat object, and only
# top-level scalar fields are read.
# rd_token <text> <key>: REPLY = the raw token of the first "key": scalar - null, a number, or a
# quoted string with its escapes as written. Exit 1 when there is none.
rd_token() {
  local re="\"$2\"[[:space:]]*:[[:space:]]*(null|-?[0-9]+|\"([^\"\\\\]|\\\\.)*\")"
  [[ "$1" =~ $re ]] || return 1
  REPLY="${BASH_REMATCH[1]}"
}
# rd_utf8 <code point>: REPLY = its UTF-8 bytes.
rd_utf8() {
  local c=$1 f
  if ((c < 128)); then f="$(printf '\\%03o' "$c")"
  elif ((c < 2048)); then f="$(printf '\\%03o\\%03o' $((192 | c >> 6)) $((128 | (c & 63))))"
  elif ((c < 65536)); then f="$(printf '\\%03o\\%03o\\%03o' $((224 | c >> 12)) $((128 | (c >> 6 & 63))) $((128 | (c & 63))))"
  else f="$(printf '\\%03o\\%03o\\%03o\\%03o' $((240 | c >> 18)) $((128 | (c >> 12 & 63))) $((128 | (c >> 6 & 63))) $((128 | (c & 63))))"
  fi
  printf -v REPLY "$f"
}
# rd_string <token>: REPLY = a quoted string token unescaped; exit 1 for null, a number, or a
# bad escape.
rd_string() {
  local s out="" c hex cp lo bs='\' low='^\\u([dD][c-fC-F][0-9A-Fa-f]{2})'
  case "$1" in \"*\") ;; *) return 1 ;; esac
  s="${1#\"}"; s="${s%\"}"
  while [[ "$s" == *"$bs"* ]]; do
    out="$out${s%%"$bs"*}"
    s="${s#*"$bs"}"
    c="${s:0:1}"; s="${s:1}"
    case "$c" in
      n) out="$out"$'\n' ;;
      t) out="$out"$'\t' ;;
      r) out="$out"$'\r' ;;
      b) out="$out"$'\b' ;;
      f) out="$out"$'\f' ;;
      u)
        hex="${s:0:4}"; s="${s:4}"
        [[ "$hex" =~ ^[0-9A-Fa-f]{4}$ ]] || return 1
        cp=$((16#$hex))
        if ((cp >= 55296 && cp < 56320)) && [[ "$s" =~ $low ]]; then
          lo=$((16#${BASH_REMATCH[1]})); s="${s:6}"
          cp=$((65536 + ((cp - 55296) << 10) + (lo - 56320)))
        fi
        ((cp > 0)) || return 1
        rd_utf8 "$cp"; out="$out$REPLY" ;;
      *) out="$out$c" ;;
    esac
  done
  REPLY="$out$s"
}

# rd_iso_ms <text>: REPLY = UTC ISO-8601 (YYYY-MM-DDTHH:MM:SS[.fraction]Z) as milliseconds
# since 1970, by the days-from-civil formula (no `date`, whose options differ by platform).
rd_iso_ms() {
  local re='^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(\.([0-9]{1,9}))?Z$'
  local y m d hh mm ss fr ms era yoe doy doe dim
  [[ "$1" =~ $re ]] || return 1
  y=$((10#${BASH_REMATCH[1]})); m=$((10#${BASH_REMATCH[2]})); d=$((10#${BASH_REMATCH[3]}))
  hh=$((10#${BASH_REMATCH[4]})); mm=$((10#${BASH_REMATCH[5]})); ss=$((10#${BASH_REMATCH[6]}))
  fr="${BASH_REMATCH[8]}000"; ms=$((10#${fr:0:3}))
  ((y >= 1 && m >= 1 && m <= 12 && d >= 1 && hh < 24 && mm < 60 && ss < 60)) || return 1
  dim=31
  case $m in 4|6|9|11) dim=30 ;; 2) dim=28; ((y % 4 == 0 && (y % 100 != 0 || y % 400 == 0))) && dim=29 ;; esac
  ((d <= dim)) || return 1
  ((m <= 2)) && y=$((y - 1))
  era=$((y / 400)); yoe=$((y - era * 400))
  doy=$(( (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1 ))
  doe=$((yoe * 365 + yoe / 4 - yoe / 100 + doy))
  REPLY=$(( ((era * 146097 + doe - 719468) * 86400 + hh * 3600 + mm * 60 + ss) * 1000 + ms ))
}

# --- Reading the records.
# rd_read_file <file>: rr_* = one record; exit 1 with RD_PROBLEM set when it is not one.
rd_read_file() {
  local text t k v
  RD_PROBLEM=""
  if ! text="$(cat "$1" 2>/dev/null)"; then RD_PROBLEM="unreadable"; return 1; fi
  rr_text="$text"
  t="${text#"${text%%[![:space:]]*}"}"; t="${t%"${t##*[![:space:]]}"}"
  case "$t" in '{'*'}') ;; *) RD_PROBLEM="not a whole JSON object"; return 1 ;; esac
  if ! rd_token "$t" session_id || ! rd_string "$REPLY" || ! [[ "$REPLY" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || [ "${#REPLY}" -gt 128 ]; then
    RD_PROBLEM="no usable session_id"; return 1
  fi
  rr_id="$REPLY"
  for k in harness folder first_start last_start; do
    if ! rd_token "$t" "$k" || ! rd_string "$REPLY" || [ -z "$REPLY" ]; then RD_PROBLEM="no $k"; return 1; fi
    printf -v "rr_$k" '%s' "$REPLY"
  done
  if ! rd_token "$t" warp_pid || ! [[ "$REPLY" =~ ^-?[0-9]+$ ]]; then RD_PROBLEM="no warp_pid"; return 1; fi
  rr_wpid="$REPLY"
  rr_entry="$rr_harness"; if rd_token "$t" entry && rd_string "$REPLY" && [ -n "$REPLY" ]; then rr_entry="$REPLY"; fi
  rr_mode=""; if rd_token "$t" mode && rd_string "$REPLY"; then rr_mode="$REPLY"; fi
  for v in "$rr_id" "$rr_harness" "$rr_folder" "$rr_entry" "$rr_mode"; do
    case "$v" in *$'\t'*|*$'\r'*|*$'\n'*) RD_PROBLEM="a field holds a tab or line break"; return 1 ;; esac
  done
  if ! rd_iso_ms "$rr_first_start"; then RD_PROBLEM="unreadable first_start or last_start"; return 1; fi
  rr_first_ms="$REPLY"
  if ! rd_iso_ms "$rr_last_start"; then RD_PROBLEM="unreadable first_start or last_start"; return 1; fi
  rr_last_ms="$REPLY"
  rr_wstart_ms=""; if rd_token "$t" warp_start && rd_string "$REPLY" && rd_iso_ms "$REPLY"; then rr_wstart_ms="$REPLY"; fi
  rr_cpid=""; if rd_token "$t" chat_pid && [[ "$REPLY" =~ ^-?[0-9]+$ ]]; then rr_cpid="$REPLY"; fi
  rr_cstart_ms=""; if rd_token "$t" chat_start && rd_string "$REPLY" && rd_iso_ms "$REPLY"; then rr_cstart_ms="$REPLY"; fi
  # An end that cannot be read counts as no end: when in doubt, the chat comes back.
  rr_end=""; rr_end_ms=""
  if rd_token "$t" end && rd_string "$REPLY"; then
    v="$REPLY"; if rd_iso_ms "$v"; then rr_end="$v"; rr_end_ms="$REPLY"; fi
  fi
  rr_end_reason=""; if rd_token "$t" end_reason && rd_string "$REPLY"; then rr_end_reason="$REPLY"; fi
  return 0
}
# rd_files <dir>: RD_FILES = the *.json files in dir, sorted by name.
rd_files() {
  local f i j t
  RD_FILES=()
  [ -d "$1" ] || return 0
  for f in "$1"/*.json; do [ -f "$f" ] && RD_FILES[${#RD_FILES[@]}]="$f"; done
  # Glob order follows the locale; sort bytewise so both scripts list files alike.
  for ((i = 1; i < ${#RD_FILES[@]}; i++)); do
    t="${RD_FILES[i]}"; j=$((i - 1))
    while ((j >= 0)) && rd_lt "$t" "${RD_FILES[j]}"; do RD_FILES[j + 1]="${RD_FILES[j]}"; j=$((j - 1)); done
    RD_FILES[j + 1]="$t"
  done
}
rd_lt() { [[ "$1" < "$2" ]]; }
rd_read_open_chats() {
  rd_files "$1"
  rd_read_record_files ${RD_FILES[@]+"${RD_FILES[@]}"}
}
# rd_read_open_ended <dir>: the records with `"end": null` only, found with one grep call, as
# the gone sweep needs (a record with an end is never marked); exit 1 when there are none.
rd_read_open_ended() {
  local list f
  local -a files=()
  list="$(grep -l -E '"end"[[:space:]]*:[[:space:]]*null' "$1"/*.json 2>/dev/null)" || return 1
  while IFS= read -r f; do [ -n "$f" ] && files[${#files[@]}]="$f"; done <<EOF
$list
EOF
  [ "${#files[@]}" -gt 0 ] || return 1
  rd_read_record_files "${files[@]}"
}
# rd_read_record_files <file>...: fills the CR_* arrays from those files (SK_* for the rest).
rd_read_record_files() {
  local f n=0
  CR_N=0; SK_N=0
  CR_ID=(); CR_HARNESS=(); CR_FOLDER=(); CR_ENTRY=(); CR_MODE=(); CR_FIRST=(); CR_LAST=(); CR_END=(); CR_END_REASON=()
  CR_CPID=(); CR_WPID=(); CR_FIRST_MS=(); CR_LAST_MS=(); CR_CSTART_MS=(); CR_WSTART_MS=(); CR_END_MS=(); CR_FILE=(); CR_TEXT=()
  CR_SUP=(); CR_VERDICT=(); CR_REASON=(); SK_FILE=(); SK_PROBLEM=()
  for f in "$@"; do
    if ! rd_read_file "$f"; then SK_FILE[SK_N]="$f"; SK_PROBLEM[SK_N]="$RD_PROBLEM"; SK_N=$((SK_N + 1)); continue; fi
    CR_ID[n]="$rr_id"; CR_HARNESS[n]="$rr_harness"; CR_FOLDER[n]="$rr_folder"; CR_ENTRY[n]="$rr_entry"; CR_MODE[n]="$rr_mode"
    CR_FIRST[n]="$rr_first_start"; CR_LAST[n]="$rr_last_start"; CR_END[n]="$rr_end"; CR_END_REASON[n]="$rr_end_reason"
    CR_CPID[n]="$rr_cpid"; CR_WPID[n]="$rr_wpid"; CR_FIRST_MS[n]="$rr_first_ms"; CR_LAST_MS[n]="$rr_last_ms"
    CR_CSTART_MS[n]="$rr_cstart_ms"; CR_WSTART_MS[n]="$rr_wstart_ms"; CR_END_MS[n]="$rr_end_ms"
    CR_FILE[n]="$f"; CR_TEXT[n]="$rr_text"; CR_SUP[n]=""; CR_VERDICT[n]=""; CR_REASON[n]=""
    n=$((n + 1))
  done
  CR_N=$n
}

rd_same_process() {
  [ -n "$1" ] && [ -n "$3" ] && [ "$1" = "$3" ] || return 1
  [ -n "$2" ] && [ -n "$4" ] || return 0
  local d=$(($2 - $4))
  ((d < 0)) && d=$((-d))
  ((d <= RD_SAME_START_TOLERANCE_MS))
}

# One record per tab. A new session id in the same chat process (after /clear, an in-chat
# /resume or a fork) leaves the old id's record behind, often with no end; the records of one
# chat process are one tab, and the one with the latest last_start (a tie goes to the larger
# session id) is the tab's chat. The others get CR_SUP set to its id.
rd_started_later() { # rd_started_later <i> <j>: record i started after record j
  if [ "${CR_LAST_MS[$1]}" != "${CR_LAST_MS[$2]}" ]; then ((CR_LAST_MS[$1] > CR_LAST_MS[$2])); return; fi
  rd_lt "${CR_ID[$2]}" "${CR_ID[$1]}"
}
rd_chat_tabs() {
  local i j best
  for ((i = 0; i < CR_N; i++)); do CR_SUP[i]=""; done
  for ((i = 0; i < CR_N; i++)); do
    [ -n "${CR_CPID[i]}" ] && [ -n "${CR_CSTART_MS[i]}" ] || continue
    best=$i
    for ((j = 0; j < CR_N; j++)); do
      ((j == i)) && continue
      [ -n "${CR_CPID[j]}" ] && [ -n "${CR_CSTART_MS[j]}" ] || continue
      rd_same_process "${CR_CPID[j]}" "${CR_CSTART_MS[j]}" "${CR_CPID[i]}" "${CR_CSTART_MS[i]}" && rd_started_later "$j" "$best" && best=$j
    done
    ((best == i)) || CR_SUP[i]="${CR_ID[best]}"
  done
}

rd_seconds() { REPLY="$(($1 / 1000)).$(($1 % 1000 / 100))"; }
# rd_instance_verdicts <index>...: the verdicts for the tabs of one earlier Warp instance.
# Codex sends a SessionEnd only when the chat is ended inside Codex (/exit, /quit, Ctrl+C,
# Ctrl+D); Warp closing a tab or quitting kills it without one. So a Codex chat with an end was
# closed by the user and stays closed, and one without an end comes back: a chat open at the
# quit and one closed with its tab's X look the same. Codex tabs are left out of the burst rule
# below, so their missing ends never make a quit look like a cut-off.
# A chat the gone sweep marked is closed outright, Codex or not, and left out of the burst rule
# too: the sweep saw its process gone while that Warp still ran, and its end is the sweep's time,
# so it would read as a close at a time nothing closed.
rd_instance_verdicts() {
  local i last="" start nb=0 ncut=0 later=0 verdict reason window rest=""
  for i in "$@"; do
    if [ "${CR_END_REASON[i]}" = "$RD_GONE_REASON" ] && [ -n "${CR_END_MS[i]}" ]; then
      CR_VERDICT[i]=closed; CR_REASON[i]="marked gone by the sweep: its chat process had ended while that Warp still ran (closed with its tab's X, or its end hook did not land)"
    elif [ "${CR_HARNESS[i]}" != codex ]; then rest="$rest $i"
    elif [ -n "${CR_END_MS[i]}" ]; then
      CR_VERDICT[i]=closed; CR_REASON[i]="ended inside Codex (/exit, /quit, Ctrl+C or Ctrl+D): Codex sends a SessionEnd only then"
    else
      CR_VERDICT[i]=due; CR_REASON[i]="no SessionEnd: Codex sends none when Warp or its tab closes, so it was open at the close, or closed with its tab's X"
    fi
  done
  # shellcheck disable=SC2086
  set -- $rest
  for i in "$@"; do
    if [ -z "${CR_END_MS[i]}" ]; then
      ncut=$((ncut + 1)); CR_VERDICT[i]=due
      if [ -n "${CR_END_REASON[i]}" ]; then CR_REASON[i]="carried over: due at an earlier Warp start and not reopened yet"
      else CR_REASON[i]="no SessionEnd: cut off with Warp (a force-kill, crash or restart), or its end hook failed"; fi
    elif [ -z "$last" ] || ((CR_END_MS[i] > last)); then last="${CR_END_MS[i]}"; fi
  done
  [ -n "$last" ] || return 0
  start=$last
  for i in "$@"; do
    [ -n "${CR_END_MS[i]}" ] && ((CR_END_MS[i] >= last - RD_BURST_WINDOW_MS)) || continue
    nb=$((nb + 1)); ((CR_END_MS[i] < start)) && start="${CR_END_MS[i]}"
  done
  for i in "$@"; do [ -z "${CR_END_MS[i]}" ] && ((CR_LAST_MS[i] >= start)) && later=$((later + 1)); done
  rd_seconds "$RD_BURST_WINDOW_MS"; window="$REPLY"
  if [ "$ncut" = 0 ]; then
    verdict=due; reason="ended in the last burst before Warp went away ($nb within $window s)"
  elif [ "$nb" -lt 2 ]; then
    verdict=closed; reason="ended alone while other chats ran on until Warp was cut off: closed with its tab's X"
  elif [ "$later" -gt 0 ]; then
    verdict=closed; reason="ended in a burst while a chat started after it ran on: its window was closed"
  else
    verdict=due; reason="ended in the last burst before Warp went away ($nb within $window s); the chats beside it with no SessionEnd had failed end hooks"
  fi
  for i in "$@"; do
    [ -n "${CR_END_MS[i]}" ] || continue
    if ((CR_END_MS[i] >= start)); then CR_VERDICT[i]="$verdict"; CR_REASON[i]="$reason"
    else rd_seconds $((start - CR_END_MS[i])); CR_VERDICT[i]=closed; CR_REASON[i]="ended $REPLY s before the last burst: closed with its tab's X or its window"; fi
  done
}

# rd_verdicts <warp pid> <warp start ms>: CR_VERDICT[i] and CR_REASON[i] for every record:
#   current     under the current Warp instance: running, or already reopened
#   superseded  an older session id of a tab (rd_chat_tabs)
#   due         to be reopened
#   closed      closed by the user while Warp ran on
#   older       due, but from an older instance than the latest one (only with `latest`)
#   expired     last active more than RD_MAX_AGE_DAYS before the current Warp started
# With `latest`, only the earlier instance active last (the latest start or end among its
# records) keeps its due chats: the first restore after the menu is set up brings back the
# Warp that closed last, not every Warp of the last 30 days.
rd_verdicts() {
  local i j g ng=0 rep members cutoff newest best=-1 best_ms=-1 act
  local -a REP GROUP
  rd_chat_tabs
  for ((i = 0; i < CR_N; i++)); do
    CR_VERDICT[i]=""; CR_REASON[i]=""
    if rd_same_process "${CR_WPID[i]}" "${CR_WSTART_MS[i]}" "$1" "$2"; then
      CR_VERDICT[i]=current; CR_REASON[i]="under the current Warp: running, or already reopened"; continue
    fi
    if [ -n "${CR_SUP[i]}" ]; then
      CR_VERDICT[i]=superseded; CR_REASON[i]="an older session id of the tab that last ran ${CR_SUP[i]}"; continue
    fi
    g=-1
    for ((j = 0; j < ng; j++)); do
      rep="${REP[j]}"
      rd_same_process "${CR_WPID[rep]}" "${CR_WSTART_MS[rep]}" "${CR_WPID[i]}" "${CR_WSTART_MS[i]}" && { g=$j; break; }
    done
    if [ "$g" -lt 0 ]; then g=$ng; REP[g]=$i; GROUP[g]=""; ng=$((ng + 1)); fi
    GROUP[g]="${GROUP[g]} $i"
  done
  for ((j = 0; j < ng; j++)); do
    members="${GROUP[j]}"
    # shellcheck disable=SC2086
    rd_instance_verdicts $members
  done
  if [ "${3:-}" = latest ] && [ "$ng" -gt 1 ]; then
    for ((j = 0; j < ng; j++)); do
      act=0
      for i in ${GROUP[j]}; do
        ((CR_LAST_MS[i] > act)) && act="${CR_LAST_MS[i]}"
        [ -n "${CR_END_MS[i]}" ] && ((CR_END_MS[i] > act)) && act="${CR_END_MS[i]}"
      done
      ((act > best_ms)) && { best=$j; best_ms=$act; }
    done
    for ((j = 0; j < ng; j++)); do
      ((j == best)) && continue
      for i in ${GROUP[j]}; do
        if [ "${CR_VERDICT[i]}" = due ]; then
          CR_VERDICT[i]=older; CR_REASON[i]="due from an older Warp than the one that closed last: a first restore brings back only that one"
        fi
      done
    done
  fi
  cutoff=$(($2 - RD_MAX_AGE_DAYS * 86400000))
  for ((i = 0; i < CR_N; i++)); do
    [ "${CR_VERDICT[i]}" = current ] && continue
    newest="${CR_LAST_MS[i]}"
    [ -n "${CR_END_MS[i]}" ] && ((CR_END_MS[i] > newest)) && newest="${CR_END_MS[i]}"
    if ((newest < cutoff)); then CR_VERDICT[i]=expired; CR_REASON[i]="last active more than $RD_MAX_AGE_DAYS days before this Warp started"; fi
  done
}

# rd_order: RD_ORDER = the record indexes, the earliest first start first (ties by session id).
rd_before() { # rd_before <i> <j>: record i sorts before record j
  if [ "${CR_FIRST_MS[$1]}" != "${CR_FIRST_MS[$2]}" ]; then ((CR_FIRST_MS[$1] < CR_FIRST_MS[$2])); return; fi
  rd_lt "${CR_ID[$1]}" "${CR_ID[$2]}"
}
rd_order() {
  local i j t
  RD_ORDER=()
  for ((i = 0; i < CR_N; i++)); do
    j=$((i - 1))
    while ((j >= 0)) && rd_before "$i" "${RD_ORDER[j]}"; do RD_ORDER[j + 1]="${RD_ORDER[j]}"; j=$((j - 1)); done
    RD_ORDER[j + 1]=$i
  done
}

# --- --prune: on the verdicts just made, delete the closed, superseded, older and expired
# records of the earlier instances and clear the end of their due ones. A file is changed only
# while it still holds the text that was read (a hook may have rewritten it since, on a resume).
rd_unchanged() { local now; now="$(cat "${CR_FILE[$1]}" 2>/dev/null)" && [ "$now" = "${CR_TEXT[$1]}" ]; }
rd_prune() {
  local i re new tmp rep='"end": null'
  re='"end"[[:space:]]*:[[:space:]]*"([^"\\]|\\.)*"'
  for ((i = 0; i < CR_N; i++)); do
    case "${CR_VERDICT[i]}" in
      closed|superseded|older|expired)
        rd_unchanged "$i" && rm -f "${CR_FILE[i]}" ;;
      due)
        [ -n "${CR_END[i]}" ] || continue
        [[ "${CR_TEXT[i]}" =~ $re ]] || continue
        new="${CR_TEXT[i]/"${BASH_REMATCH[0]}"/$rep}"
        rd_unchanged "$i" || continue
        tmp="${CR_FILE[i]%/*}/.${CR_ID[i]}.$$.tmp"
        { printf '%s\n' "$new" > "$tmp" && mv -f "$tmp" "${CR_FILE[i]}"; } 2>/dev/null || rm -f "$tmp" ;;
    esac
  done
  return 0
}

# --- Times. rd_ms_iso <ms>: REPLY = milliseconds since 1970 as UTC ISO-8601 with milliseconds
# (the civil-from-days formula, the inverse of rd_iso_ms). rd_now_ms: REPLY = now (whole
# seconds where `date` has no %N). rd_start_ms <start>: REPLY = a process start, ISO-8601 or
# `ps -o lstart` text (through `date`), in milliseconds; exit 1 when unreadable.
rd_ms_iso() {
  local ms=$(($1 % 1000)) s=$(($1 / 1000)) z era doe yoe y doy mp d m
  z=$((s / 86400 + 719468)); s=$((s % 86400))
  era=$((z / 146097)); doe=$((z - era * 146097))
  yoe=$(( (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365 ))
  y=$((yoe + era * 400)); doy=$((doe - (365 * yoe + yoe / 4 - yoe / 100)))
  mp=$(( (5 * doy + 2) / 153 )); d=$((doy - (153 * mp + 2) / 5 + 1))
  if ((mp < 10)); then m=$((mp + 3)); else m=$((mp - 9)); fi
  ((m <= 2)) && y=$((y + 1))
  printf -v REPLY '%04d-%02d-%02dT%02d:%02d:%02d.%03dZ' "$y" "$m" "$d" $((s / 3600)) $((s % 3600 / 60)) $((s % 60)) "$ms"
}
rd_now_ms() {
  local s
  s="$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ 2>/dev/null)"
  case "$s" in *N*|*%*|'') s="$(date -u +%Y-%m-%dT%H:%M:%S).000Z" ;; esac
  rd_iso_ms "$s"
}
rd_start_ms() {
  local e
  case "$1" in ''|-) return 1 ;; [0-9][0-9][0-9][0-9]-*T*) rd_iso_ms "$1"; return ;; esac
  e="$(LC_ALL=C date -d "$1" +%s 2>/dev/null)" || e="$(LC_ALL=C date -j -f '%a %b %d %T %Y' "$1" +%s 2>/dev/null)" || return 1
  [[ "$e" =~ ^[0-9]+$ ]] || return 1
  REPLY=$((e * 1000))
}

# --- Rewriting some fields of a record in place. rd_tokens <text> <key> <token> [<key>
# <token>]...: REPLY = the text with each "key": <scalar> token replaced by the new JSON token,
# the rest kept byte for byte; exit 1 when a key is missing. rd_write_text <file> <id> <text>:
# the text through a temp file renamed over the file.
rd_tokens() {
  local new="$1" k re rep
  shift
  while [ $# -ge 2 ]; do
    k="$1"; rep="\"$1\": $2"; shift 2
    re="\"$k\"[[:space:]]*:[[:space:]]*(null|-?[0-9]+|\"([^\"\\\\]|\\\\.)*\")"
    [[ "$new" =~ $re ]] || return 1
    new="${new/"${BASH_REMATCH[0]}"/$rep}"
  done
  REPLY="$new"
}
rd_write_text() {
  local tmp="${1%/*}/.$2.$$.tmp"
  { printf '%s\n' "$3" > "$tmp" && mv -f "$tmp" "$1"; } 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
}

# --- The reopen stamp. A chat the restore reopens moves to the running Warp at once, before its
# own SessionStart (a Codex chat sends none until its first prompt): its warp_pid and warp_start
# become that Warp's, last_start now and last_start_source `reopen`, and any end is cleared, as a
# SessionStart would. The gone sweep then judges it under that Warp, after its grace, and the
# next restore sees it as part of that Warp.
rd_stamp_reopen() {
  local file text now ws
  file="${AGENT_MENU_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-menu}/open-chats/$1.json"
  text="$(cat "$file" 2>/dev/null)" && [ -n "$text" ] || return 1
  if [ -n "${4:-}" ]; then now="$4"; else rd_now_ms || return 1; now="$REPLY"; fi
  rd_ms_iso "$now"; now="$REPLY"
  rd_ms_iso "$3"; ws="$REPLY"
  rd_tokens "$text" last_start "\"$now\"" last_start_source "\"$RD_REOPEN_SOURCE\"" warp_pid "$2" warp_start "\"$ws\"" end null end_reason null || return 1
  rd_write_text "$file" "$1" "$REPLY"
}

# --- The restore log: restore-log.txt in the agent-menu folder, one block per restore,
#   restore <time> warp <new Warp pid>
#   <TAB><session id><TAB><harness><TAB><verdict><TAB>end=<end or -><TAB>end_reason=<or -><TAB><why>
# one line per record in first-start order, the last RD_LOG_KEEP blocks kept. Session ids,
# verdicts and times only, never what a chat holds. Best effort: a failure changes nothing.
rd_write_log() {
  local f now i line block er old="" tmp
  f="${3:-${AGENT_MENU_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-menu}/restore-log.txt}"
  [ -d "$f" ] && return 0
  if [ -n "${2:-}" ]; then now="$2"; else rd_now_ms || return 0; now="$REPLY"; fi
  rd_ms_iso "$now"
  block="restore $REPLY warp $1"
  rd_order
  for i in ${RD_ORDER[@]+"${RD_ORDER[@]}"}; do
    er="${CR_END_REASON[i]//[[:cntrl:]]/ }"
    printf -v line '\t%s\t%s\t%s\tend=%s\tend_reason=%s\t%s' "${CR_ID[i]}" "${CR_HARNESS[i]}" "${CR_VERDICT[i]:--}" "${CR_END[i]:--}" "${er:--}" "${CR_REASON[i]}"
    block="$block"$'\n'"$line"
  done
  if [ -f "$f" ]; then
    old="$(awk -v keep=$((RD_LOG_KEEP - 1)) '
      { line[NR] = $0; if (substr($0, 1, 8) == "restore ") start[++n] = NR }
      END { if (n == 0 || keep <= 0) exit; from = (n > keep) ? start[n - keep + 1] : start[1]; for (i = from; i <= NR; i++) print line[i] }' "$f" 2>/dev/null)"
  fi
  tmp="$f.$$.tmp"
  { { [ -z "$old" ] || printf '%s\n' "$old"; printf '%s\n' "$block"; } > "$tmp" && mv -f "$tmp" "$f"; } 2>/dev/null || rm -f "$tmp" 2>/dev/null
  return 0
}

# --- Whether a command line resumes a chat (shared with the chats skill). rd_resume_hits <want>
# <start field> <command field> reads tab-separated process lines on stdin (the process id first,
# the command line from the command field on) and prints `<index> TAB <pid> TAB <start>` for each
# chat in <want> (lines of `<index> <harness> <session id>`) whose session id a process resumes:
# the whole id after --resume or -r, or in --resume=<id>, for Claude Code; the whole id as any
# argument after `resume` for Codex. Arguments split at blanks, double quotes dropped.
rd_resume_hits() {
  RD_WANT="$1" awk -F '\t' -v sf="$2" -v cf="$3" '
  BEGIN { n = split(ENVIRON["RD_WANT"], w, "\n"); for (k = 1; k <= n; k++) if (split(w[k], f, " ") == 3) { ri[k] = f[1]; rh[k] = f[2]; rid[k] = f[3] } }
  NF >= cf {
    cmd = $0; for (j = 1; j < cf; j++) sub(/^[^\t]*\t/, "", cmd)
    m = split(cmd, t, /[ \t]+/)
    for (j = 1; j <= m; j++) gsub(/"/, "", t[j])
    for (k = 1; k <= n; k++) {
      if (!(k in rid) || index(cmd, rid[k]) == 0) continue
      hit = 0; after = 0
      for (j = 1; j <= m && !hit; j++) {
        if (rh[k] == "claude") {
          if (t[j] == "--resume=" rid[k] || ((t[j] == "--resume" || t[j] == "-r") && j < m && t[j + 1] == rid[k])) hit = 1
        } else {
          if (after && t[j] == rid[k]) hit = 1
          if (t[j] == "resume") after = 1
        }
      }
      if (hit) print ri[k] "\t" $1 "\t" $sf
    }
  }'
}

# --- The gone sweep (the header has the rule). A process table is one
# `<pid> TAB <parent pid> TAB <name> TAB <start> TAB <command line>` line per process.
# rd_sweep_table: the table from one `ps` call (the name is the first word of the command line,
# the start ps's lstart text), or the AGENT_MENU_RECORD_PROCESSES stand-in; exit 1 when there is
# none.
rd_sweep_table() {
  local out
  if [ -n "${AGENT_MENU_RECORD_PROCESSES:-}" ]; then
    [ -r "$AGENT_MENU_RECORD_PROCESSES" ] || return 1
    awk -F '\t' '$1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/' "$AGENT_MENU_RECORD_PROCESSES" 2>/dev/null
    return 0
  fi
  [ -z "${AGENT_MENU_ANCESTRY:-}${AGENT_MENU_RECORD_ANCESTRY:-}" ] || return 1
  out="$(LC_ALL=C ps -A -ww -o pid= -o ppid= -o lstart= -o args= 2>/dev/null)" || return 1
  printf '%s\n' "$out" | awk '$1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ {
    a = $0; for (k = 1; k <= 7; k++) sub(/^[ \t]*[^ \t]+/, "", a); sub(/^[ \t]+/, "", a)
    n = a; sub(/[ \t].*/, "", n)
    # ps shows [name] for a process whose command line it cannot read.
    if (a ~ /^\[.*\]$/) { n = substr(a, 2, length(a) - 2); a = "" }
    print $1 "\t" $2 "\t" n "\t" $3 " " $4 " " $5 " " $6 " " $7 "\t" a }'
}
# rd_table_warp <table> <pid>: `<pid> TAB <start>` of the nearest Warp process above that
# process, by the record's rule (a file name starting with "warp", or a macOS app bundle whose
# path names Warp), at most 64 steps up; nothing when there is none.
rd_table_warp() {
  printf '%s\n' "$1" | awk -F '\t' -v self="$2" '
    function iswarp(nm, args,   n, parts) {
      n = split(nm, parts, "\\"); nm = parts[n]; sub(/.*\//, "", nm); nm = tolower(nm)
      return (substr(nm, 1, 4) == "warp" || (index(args, ".app/Contents/MacOS/") && index(tolower(args), "warp")))
    }
    { pp[$1] = $2; nm[$1] = $3; st[$1] = $4; ar[$1] = $5 }
    END {
      p = self
      for (n = 0; n < 64 && (p in pp); n++) {
        q = pp[p]
        if (q == p || q == 0 || !(q in pp)) break
        if (iswarp(nm[q], ar[q])) { print q "\t" st[q]; exit }
        p = q
      }
    }'
}
# rd_gone_candidate <index> <now ms>: exit 0 when the record may be marked, before its Warp is
# known: a Claude Code or Codex chat with `"end": null`, its chat and Warp process ids and start
# times readable, last started more than RD_GONE_GRACE_MS ago.
rd_gone_candidate() {
  local re='"end"[[:space:]]*:[[:space:]]*null'
  case "${CR_HARNESS[$1]}" in claude|codex) ;; *) return 1 ;; esac
  [ -z "${CR_END_MS[$1]}" ] && [[ "${CR_TEXT[$1]}" =~ $re ]] || return 1
  [ -n "${CR_CPID[$1]}" ] && [ -n "${CR_CSTART_MS[$1]}" ] && [ -n "${CR_WSTART_MS[$1]}" ] || return 1
  ((CR_LAST_MS[$1] <= $2 - RD_GONE_GRACE_MS))
}
rd_lookup_start() { # rd_lookup_start <pid> <`pid TAB start` lines>: REPLY = that process's start
  local p s
  while IFS='	' read -r p s; do [ "$p" = "$1" ] && { REPLY="$s"; return 0; }; done <<EOF
$2
EOF
  return 1
}
rd_gone_sweep() {
  local i cand="" pids="" table found want="" hits unread end h id
  RD_SWEPT=""
  for ((i = 0; i < CR_N; i++)); do
    rd_gone_candidate "$i" "$3" || continue
    rd_same_process "${CR_WPID[i]}" "${CR_WSTART_MS[i]}" "$1" "$2" || continue
    cand="$cand $i"; pids="$pids ${CR_CPID[i]}"
  done
  [ -n "$cand" ] || return 0
  if [ $# -ge 4 ]; then table="$4"; else table="$(rd_sweep_table)" || return 0; fi
  [ -n "$table" ] || return 0
  # The starts of the Warp and of each candidate's chat process, where the table has them.
  found="$(printf '%s\n' "$table" | awk -F '\t' -v want="$1 $pids" '
    BEGIN { k = split(want, w, " "); for (j = 1; j <= k; j++) wanted[w[j]] = 1 }
    ($1 in wanted) && !($1 in done) { done[$1] = 1; print $1 "\t" $4 }')"
  # A table that does not hold the running Warp itself is not a whole process table.
  rd_lookup_start "$1" "$found" && rd_start_ms "$REPLY" && rd_same_process "$1" "$2" "$1" "$REPLY" || return 0
  for i in $cand; do
    if rd_lookup_start "${CR_CPID[i]}" "$found"; then
      rd_start_ms "$REPLY" || continue    # a start that cannot be read counts as a match
      rd_same_process "${CR_CPID[i]}" "${CR_CSTART_MS[i]}" "${CR_CPID[i]}" "$REPLY" && continue
    fi
    want="$want$i ${CR_HARNESS[i]} ${CR_ID[i]}"$'\n'
  done
  [ -n "$want" ] || return 0
  hits=$'\n'"$(printf '%s\n' "$table" | rd_resume_hits "$want" 4 5 | awk -F '\t' '{ print $1 }')"$'\n'
  # The harnesses with a live process whose command line is empty or unreadable (claude; codex,
  # or the node that hosts it, for Codex): a chat of theirs whose own process is gone counts as
  # alive, since that command line could be the one that resumes it.
  unread=" $(printf '%s\n' "$table" | awk -F '\t' '
    { c = $5; gsub(/[ \t\r]/, "", c); if (c != "") next
      n = $3; k = split(n, parts, /[\\\/]/); n = tolower(parts[k]); sub(/\.exe$/, "", n)
      if (n == "claude") u["claude"] = 1; else if (n == "codex" || n == "node") u["codex"] = 1 }
    END { for (h in u) printf "%s ", h }') "
  rd_ms_iso "$3"; end="\"$REPLY\""
  while read -r i h id; do
    [ -n "$i" ] || continue
    case "$hits" in *$'\n'"$i"$'\n'*) continue ;; esac
    case "$unread" in *" $h "*) continue ;; esac
    rd_unchanged "$i" || continue
    rd_tokens "${CR_TEXT[i]}" end "$end" end_reason "\"$RD_GONE_REASON\"" || continue
    rd_write_text "${CR_FILE[i]}" "${CR_ID[i]}" "$REPLY" && RD_SWEPT="$RD_SWEPT ${CR_ID[i]}"
  done <<EOF
$want
EOF
  RD_SWEPT="${RD_SWEPT# }"
  return 0
}
# rd_menu_sweep [<now ms>]: the sweep as the menu runs it at its start - the records, nothing
# more unless a candidate exists, then one `ps` call, the Warp above this shell in it, and
# rd_gone_sweep.
rd_menu_sweep() {
  local dir now i any=0 table self line wms
  RD_SWEPT=""
  if [ -n "${AGENT_MENU_ANCESTRY:-}${AGENT_MENU_RECORD_ANCESTRY:-}" ] && [ -z "${AGENT_MENU_RECORD_PROCESSES:-}" ]; then return 0; fi
  dir="${AGENT_MENU_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-menu}/open-chats"
  [ -d "$dir" ] || return 0
  rd_read_open_ended "$dir" || return 0
  if [ -n "${1:-}" ]; then now="$1"; else rd_now_ms || return 0; now="$REPLY"; fi
  for ((i = 0; i < CR_N; i++)); do rd_gone_candidate "$i" "$now" && { any=1; break; }; done
  [ "$any" = 1 ] || return 0
  table="$(rd_sweep_table)" || return 0
  [ -n "$table" ] || return 0
  if [ -n "${AGENT_MENU_RECORD_PROCESSES:-}" ]; then self="${table%%	*}"; else self="$$"; fi
  line="$(rd_table_warp "$table" "$self")"
  [ -n "$line" ] || return 0
  rd_start_ms "${line#*	}" || return 0; wms="$REPLY"
  rd_gone_sweep "${line%%	*}" "$wms" "$now" "$table"
}

rd_main() {
  local wpid="" wstart="" prune=0 explain=0 latest="" log=0 dir i k
  # Bytewise string order, so file and session id order match restore-due.ps1.
  LC_ALL=C
  while [ $# -gt 0 ]; do
    case "$1" in
      --warp-pid) wpid="${2:-}"; shift 2 || shift ;;
      --warp-start) wstart="${2:-}"; shift 2 || shift ;;
      --prune) prune=1; shift ;;
      --latest-only) latest=latest; shift ;;
      --explain) explain=1; shift ;;
      --log) log=1; shift ;;
      *) wpid=""; break ;;
    esac
  done
  if ! [[ "$wpid" =~ ^[0-9]+$ ]] || [ "$wpid" = 0 ] || ! rd_iso_ms "$wstart"; then
    echo "usage: restore-due.sh --warp-pid <pid> --warp-start <YYYY-MM-DDTHH:MM:SS.fffZ> [--latest-only] [--prune] [--explain] [--log]" >&2
    return 2
  fi
  local wms="$REPLY"
  dir="${AGENT_MENU_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-menu}/open-chats"
  rd_read_open_chats "$dir"
  rd_verdicts "$wpid" "$wms" "$latest"
  [ "$log" = 1 ] && rd_write_log "$wpid"
  [ "$prune" = 1 ] && rd_prune
  rd_order
  for i in ${RD_ORDER[@]+"${RD_ORDER[@]}"}; do
    if [ "$explain" = 1 ]; then printf '%s\t%s\t%s\n' "${CR_VERDICT[i]}" "${CR_ID[i]}" "${CR_REASON[i]}"
    elif [ "${CR_VERDICT[i]}" = due ]; then printf '%s\t%s\t%s\t%s\t%s\n' "${CR_ID[i]}" "${CR_HARNESS[i]}" "${CR_FOLDER[i]}" "${CR_ENTRY[i]}" "${CR_MODE[i]}"; fi
  done
  if [ "$explain" = 1 ]; then
    for ((k = 0; k < SK_N; k++)); do printf 'skipped\t%s\t%s\n' "${SK_FILE[k]##*/}" "${SK_PROBLEM[k]}"; done
  fi
  return 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  rd_main "$@"
  exit $?
fi
