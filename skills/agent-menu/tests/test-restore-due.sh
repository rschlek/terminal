#!/usr/bin/env bash
# Tests for restore-due.sh, the selector that picks which recorded chats are due back when
# Warp starts fresh (macOS, Linux; also runs under Git Bash on Windows): each kind of close
# (a single X, a quit, a window close, one of two windows, the only tab, a force-kill, a
# Windows restart), an X close before a quit or a force-kill, a failed end hook, a /clear in
# a tab, a chat already resumed into the current Warp, Codex chats (judged apart from the
# burst rule: no end is due, an end is closed), carry-over across starts, first-start
# order, the burst window's edge, files that are not records, pruning, the first restore's
# limit to the Warp that closed last (--latest-only), the output format, the functions the
# menu can reuse, the gone sweep against a stand-in process table, gone records closed inside
# a burst, the reopen stamp, and the restore log.
#
# Each case writes fixture records into its own temp folder (AGENT_MENU_DIR points at it), so
# no real record is read or touched.
#   bash test-restore-due.sh
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../scripts/restore-due.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export LC_ALL=C

total=0; failures=0
check() { # check <name> <expected> <actual>
  total=$((total + 1))
  if [ "$2" = "$3" ]; then echo "PASS  $1"
  else failures=$((failures + 1)); echo "FAIL  $1"; echo "      expected: <$2>"; echo "      got:      <$3>"; fi
}

# --- Fixtures. Three Warp instances, an hour or two apart; t <HH:MM:SS.fff> is a time on the
# fixture day.
t() { printf '2026-11-20T%sZ' "$1"; }
W1="1000 $(t 08:00:00.250)"
W2="2000 $(t 10:00:00.500)"
W3="3000 $(t 12:00:00.750)"
chat_pid=5000
# rec <case> <id> <first start> <warp pid> <warp start> [key=value]...: a record in the format
# restore-record writes. Keys: last, src, end, reason, cpid, cstart, harness, entry, mode
# (plain values), folder (a raw JSON token). Every chat gets its own chat process unless
# cpid and cstart are given.
rec() {
  local c="$1" id="$2" first="$3" wp="$4" ws="$5" kv k v
  shift 5
  chat_pid=$((chat_pid + 1))
  local harness='"claude"' folder="\"/work/$id\"" entry='"claude"' mode=null last="\"$first\"" src='"startup"'
  local cpid=$chat_pid cstart="\"$first\"" end=null reason=null reason_set=0
  for kv in "$@"; do
    k="${kv%%=*}"; v="${kv#*=}"
    case "$k" in
      last) last="\"$v\"" ;; src) src="\"$v\"" ;; end) end="\"$v\"" ;; reason) reason="\"$v\""; reason_set=1 ;;
      cpid) cpid="$v" ;; cstart) cstart="\"$v\"" ;; harness) harness="\"$v\"" ;; entry) entry="\"$v\"" ;;
      mode) mode="\"$v\"" ;; folder) folder="$v" ;;
    esac
  done
  [ "$end" != null ] && [ "$reason_set" = 0 ] && reason='"other"'
  mkdir -p "$work/$c/open-chats"
  printf '{\n  "version": 1,\n  "session_id": "%s",\n  "harness": %s,\n  "folder": %s,\n  "entry": %s,\n  "mode": %s,\n  "first_start": "%s",\n  "last_start": %s,\n  "last_start_source": %s,\n  "chat_pid": %s,\n  "chat_start": %s,\n  "warp_pid": %s,\n  "warp_start": "%s",\n  "end": %s,\n  "end_reason": %s\n}\n' \
    "$id" "$harness" "$folder" "$entry" "$mode" "$first" "$last" "$src" "$cpid" "$cstart" "$wp" "$ws" "$end" "$reason" > "$work/$c/open-chats/$id.json"
}
raw() { mkdir -p "$work/$1/open-chats"; printf '%s' "$3" > "$work/$1/open-chats/$2"; }
rec_text() { cat "$work/$1/open-chats/$2.json" 2>/dev/null; }
folder_list() { ls -A "$work/$1/open-chats" | awk '{ printf "%s%s", (NR > 1 ? "," : ""), $0 }'; }

# run_due <case> <warp pid> <warp start> [args]...: the script as the restore runs it.
run_due() {
  local c="$1" p="$2" s="$3"
  shift 3
  AGENT_MENU_DIR="$work/$c" bash "$script" --warp-pid "$p" --warp-start "$s" "$@"
}
# due_ids <case> <warp pid> <warp start>: the due session ids in output order, comma-joined.
due_ids() { run_due "$@" | awk -F '\t' '{ printf "%s%s", (NR > 1 ? "," : ""), $1 }'; }
# verdicts <case> <warp pid> <warp start> [args]...: id=verdict for each line of --explain.
verdicts() { run_due "$@" --explain | awk -F '\t' '{ printf "%s%s=%s", (NR > 1 ? "," : ""), $2, $1 }'; }
# reason <case> <warp pid> <warp start> <id>: the --explain reason for one record.
reason() { run_due "$1" "$2" "$3" --explain | awk -F '\t' -v id="$4" '$2 == id { print $3 }'; }

# --- 1. Each kind of close.
# A single X while Warp runs on: the chats are under the current Warp, so nothing is due.
rec single-x a "$(t 08:10:00.000)" $W1
rec single-x b "$(t 08:11:00.000)" $W1 end="$(t 09:00:00.000)"
rec single-x c "$(t 08:12:00.000)" $W1
check single-x-nothing-due "a=current,b=current,c=current" "$(verdicts single-x $W1)"
# A quit: every chat ends within 0.3 s.
rec quit a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
rec quit b "$(t 08:11:00.000)" $W1 end="$(t 09:00:00.150)"
rec quit c "$(t 08:12:00.000)" $W1 end="$(t 09:00:00.300)"
check quit-all-due "a,b,c" "$(due_ids quit $W2)"
# Closing the only window: every chat ends within 25 ms.
rec window-close a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.010)"
rec window-close b "$(t 08:11:00.000)" $W1 end="$(t 09:00:00.000)"
rec window-close c "$(t 08:12:00.000)" $W1 end="$(t 09:00:00.025)"
check window-close-all-due "a,b,c" "$(due_ids window-close $W2)"
# One of two windows closed, then a quit: the closed window's chats stay closed.
rec two-windows a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
rec two-windows b "$(t 08:11:00.000)" $W1 end="$(t 09:00:00.020)"
rec two-windows c "$(t 08:12:00.000)" $W1 end="$(t 09:01:00.000)"
rec two-windows d "$(t 08:13:00.000)" $W1 end="$(t 09:01:00.200)"
check one-of-two-windows "a=closed,b=closed,c=due,d=due" "$(verdicts two-windows $W2)"
# The only tab closed: Warp quits with it, so the chat comes back.
rec only-tab a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
check only-tab-due "a" "$(due_ids only-tab $W2)"
# Two tabs closed one by one: the first was an X, the last one quit Warp.
rec last-tab a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
rec last-tab b "$(t 08:11:00.000)" $W1 end="$(t 09:00:30.000)"
check last-tab-due-first-closed "a=closed,b=due" "$(verdicts last-tab $W2)"
# A force-kill: no chat has an end.
rec force-kill a "$(t 08:10:00.000)" $W1
rec force-kill b "$(t 08:11:00.000)" $W1
rec force-kill c "$(t 08:12:00.000)" $W1
check force-kill-all-due "a,b,c" "$(due_ids force-kill $W2)"
# A Windows restart: no ends, and the new Warp may get the old one's process id back.
rec restart a "$(t 08:10:00.000)" $W1
rec restart b "$(t 08:11:00.000)" $W1
check restart-all-due-same-pid "a,b" "$(due_ids restart 1000 "$(t 09:30:00.000)")"

# --- 2. Mixed closes.
# An X close, then a quit 22 s later (as measured live).
rec x-then-quit a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
rec x-then-quit b "$(t 08:11:00.000)" $W1 end="$(t 09:00:22.000)"
rec x-then-quit c "$(t 08:12:00.000)" $W1 end="$(t 09:00:22.300)"
check x-then-quit "a=closed,b=due,c=due" "$(verdicts x-then-quit $W2)"
check x-then-quit-reason "ended 22.0 s before the last burst: closed with its tab's X or its window" "$(reason x-then-quit $W2 a)"
# An X close, then a force-kill: the X-closed chat has the only end, and stays closed.
rec x-then-kill a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
rec x-then-kill b "$(t 08:11:00.000)" $W1
rec x-then-kill c "$(t 08:12:00.000)" $W1
check x-during-force-kill "a=closed,b=due,c=due" "$(verdicts x-then-kill $W2)"
# A quit where one chat's end hook failed: the burst and the chat with no end all come back.
rec failed-hook a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
rec failed-hook b "$(t 08:11:00.000)" $W1 end="$(t 09:00:00.200)"
rec failed-hook c "$(t 08:12:00.000)" $W1
check quit-with-failed-hook "a=due,b=due,c=due" "$(verdicts failed-hook $W2)"
# A window closed, a new chat started afterwards, then a force-kill: the window stays closed.
rec window-then-kill a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
rec window-then-kill b "$(t 08:11:00.000)" $W1 end="$(t 09:00:00.020)"
rec window-then-kill c "$(t 08:12:00.000)" $W1
rec window-then-kill d "$(t 09:05:00.000)" $W1
check window-then-new-chat-then-kill "a=closed,b=closed,c=due,d=due" "$(verdicts window-then-kill $W2)"

# --- 3. A /clear in one tab: two records, one chat process. The old id (no end, as an in-chat
# /resume leaves it) is superseded and does not make the quit look like a cut-off.
rec clear s1 "$(t 08:10:00.000)" $W1 cpid=4242 cstart="$(t 08:09:58.000)"
rec clear s2 "$(t 08:10:00.000)" $W1 cpid=4242 cstart="$(t 08:09:58.000)" last="$(t 08:40:00.000)" src=clear end="$(t 09:00:00.100)"
rec clear b "$(t 08:11:00.000)" $W1 end="$(t 09:00:00.000)"
rec clear x "$(t 08:12:00.000)" $W1 end="$(t 08:30:00.000)"
check clear-one-tab "s1=superseded,s2=due,b=due,x=closed" "$(verdicts clear $W2)"
# The old id ended at the /clear: still superseded, not a closed chat of its own.
rec clear-ended s1 "$(t 08:10:00.000)" $W1 cpid=4343 cstart="$(t 08:09:58.000)" end="$(t 08:40:00.000)" reason=clear
rec clear-ended s2 "$(t 08:10:00.000)" $W1 cpid=4343 cstart="$(t 08:09:58.000)" last="$(t 08:40:00.500)" src=clear end="$(t 09:00:00.000)"
check clear-old-id-ended "s1=superseded,s2=due" "$(verdicts clear-ended $W2)"
# Two chat processes that share a pid but started apart are two tabs.
rec pid-reuse a "$(t 08:10:00.000)" $W1 cpid=4444 cstart="$(t 08:10:00.000)" end="$(t 09:00:00.000)"
rec pid-reuse b "$(t 08:20:00.000)" $W1 cpid=4444 cstart="$(t 08:20:00.000)" last="$(t 08:30:00.000)" end="$(t 09:00:00.100)"
check chat-pid-reuse-two-tabs "a=due,b=due" "$(verdicts pid-reuse $W2)"

# --- 3b. Codex chats. Codex sends a SessionEnd only when the chat is ended inside Codex; a quit
# or a tab's X kills it without one. So a Codex chat with no end comes back, one with an end
# stays closed, and neither changes how the Claude Code chats' ends are read.
# A quit with one Claude Code chat and two Codex chats: the lone Claude end is the quit, not an
# X before a cut-off, and both Codex chats come back.
rec cx-quit a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
rec cx-quit b "$(t 08:11:00.000)" $W1 harness=codex entry=codex
rec cx-quit c "$(t 08:12:00.000)" $W1 harness=codex entry=codex
check codex-quit-beside-one-claude "a=due,b=due,c=due" "$(verdicts cx-quit $W2)"
check codex-no-end-reason "no SessionEnd: Codex sends none when Warp or its tab closes, so it was open at the close, or closed with its tab's X" "$(reason cx-quit $W2 b)"
# A Codex chat ended inside Codex (/exit) stays closed, even inside the quit's burst.
rec cx-exit a "$(t 08:10:00.000)" $W1 harness=codex entry=codex end="$(t 08:30:00.000)"
rec cx-exit b "$(t 08:11:00.000)" $W1 harness=codex entry=codex
rec cx-exit c "$(t 08:12:00.000)" $W1 end="$(t 09:00:00.000)"
rec cx-exit d "$(t 08:13:00.000)" $W1 end="$(t 09:00:00.200)"
rec cx-exit e "$(t 08:14:00.000)" $W1 harness=codex entry=codex end="$(t 09:00:00.100)"
check codex-exit-stays-closed "a=closed,b=due,c=due,d=due,e=closed" "$(verdicts cx-exit $W2)"
check codex-end-reason "ended inside Codex (/exit, /quit, Ctrl+C or Ctrl+D): Codex sends a SessionEnd only then" "$(reason cx-exit $W2 e)"
# Only Codex chats: every one with no end comes back.
rec cx-only a "$(t 08:10:00.000)" $W1 harness=codex entry=codex
rec cx-only b "$(t 08:11:00.000)" $W1 harness=codex entry=codex
rec cx-only c "$(t 08:12:00.000)" $W1 harness=codex entry=codex end="$(t 08:59:59.000)"
check codex-only "a=due,b=due,c=closed" "$(verdicts cx-only $W2)"
# A force-kill: the Claude Code chats' own ends still tell an X close from the cut-off.
rec cx-kill a "$(t 08:10:00.000)" $W1 end="$(t 08:30:00.000)"
rec cx-kill b "$(t 08:11:00.000)" $W1
rec cx-kill c "$(t 08:12:00.000)" $W1 harness=codex entry=codex
check codex-force-kill "a=closed,b=due,c=due" "$(verdicts cx-kill $W2)"
# A /clear or fork in a Codex tab: the newer session id is the tab's chat.
rec cx-clear s1 "$(t 08:10:00.000)" $W1 harness=codex entry=codex cpid=4646 cstart="$(t 08:09:58.000)" end="$(t 08:40:00.000)"
rec cx-clear s2 "$(t 08:10:00.000)" $W1 harness=codex entry=codex cpid=4646 cstart="$(t 08:09:58.000)" last="$(t 08:40:01.000)" src=clear
check codex-clear-one-tab "s1=superseded,s2=due" "$(verdicts cx-clear $W2)"
# The prune deletes the closed Codex chat and keeps the due one as it is.
keep="$(rec_text cx-exit b)"
check codex-prune-due-ids "b,c,d" "$(due_ids cx-exit $W2 --prune)"
check codex-prune-deleted "b.json,c.json,d.json" "$(folder_list cx-exit)"
check codex-prune-due-untouched "$keep" "$(rec_text cx-exit b)"

# --- 4. A chat resumed into the current Warp already (by hand, or by an earlier restore).
rec resumed a "$(t 08:10:00.000)" $W2 last="$(t 10:00:40.000)" src=resume
rec resumed b "$(t 08:11:00.000)" $W1 end="$(t 09:00:00.000)"
rec resumed c "$(t 10:05:00.000)" $W2 end="$(t 10:30:00.000)"
check resumed-into-current-excluded "a=current,b=due,c=current" "$(verdicts resumed $W2)"
# Start times recorded in whole seconds (restore-record.sh) still match the current Warp.
rec whole-seconds a "$(t 08:10:00.000)" 1000 "$(t 08:00:00.000)"
rec whole-seconds b "$(t 08:11:00.000)" 1000 "$(t 08:00:03.000)"
check start-time-tolerance "a=current,b=due" "$(verdicts whole-seconds $W1)"

# --- 5. Carry-over. The first fresh start (W2) prunes W1: the X-closed chat goes, the due ones
# lose their end. One comes back into W2; the other two do not. At the next fresh start (W3)
# those two are still due, beside W2's own quit, all in first-start order.
rec carry x "$(t 08:05:00.000)" $W1 end="$(t 09:00:00.000)"
rec carry p "$(t 08:10:00.000)" $W1 end="$(t 09:00:30.000)"
rec carry q "$(t 08:20:00.000)" $W1 end="$(t 09:00:30.200)"
rec carry r "$(t 08:30:00.000)" $W1
check carry-first-start-due "p,q,r" "$(due_ids carry $W2 --prune)"
check carry-first-start-pruned "p.json,q.json,r.json" "$(folder_list carry)"
q_text="$(rec_text carry q)"
check carry-end-cleared-reason-kept "yes|yes|yes" \
  "$(case "$q_text" in *'"end": null,'*) echo yes ;; *) echo no ;; esac)|$(case "$q_text" in *'"end_reason": "other"'*) echo yes ;; *) echo no ;; esac)|$(case "$q_text" in *'"first_start": "2026-11-20T08:20:00.000Z"'*) echo yes ;; *) echo no ;; esac)"
rec carry p "$(t 08:10:00.000)" $W2 last="$(t 10:01:00.000)" src=resume end="$(t 11:00:00.000)"
rec carry s "$(t 10:30:00.000)" $W2 end="$(t 11:00:00.300)"
check carry-over-next-start "p,q,r,s" "$(due_ids carry $W3)"
check carry-over-reason "carried over: due at an earlier Warp start and not reopened yet" "$(reason carry $W3 q)"
# Without the first prune, the same leftovers would read as a lone X close before a cut-off.
rec no-prune q "$(t 08:20:00.000)" $W1 end="$(t 09:00:30.200)"
rec no-prune r "$(t 08:30:00.000)" $W1
check carry-needs-prune "q=closed,r=due" "$(verdicts no-prune $W3)"

# --- 6. First-start order across instances, whatever the file names.
rec order zz-first "$(t 07:00:00.000)" $W1 end="$(t 09:00:00.000)"
rec order aa-third "$(t 09:30:00.000)" $W2
rec order mm-second "$(t 08:00:00.000)" $W1 end="$(t 09:00:00.100)"
rec order bb-tie "$(t 09:30:00.000)" $W2
check first-start-order "zz-first,mm-second,aa-third,bb-tie" "$(due_ids order $W3)"

# --- 7. The burst window's edge: 4.9 s apart is one burst, 5.1 s is two.
rec edge-in a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
rec edge-in b "$(t 08:11:00.000)" $W1 end="$(t 09:00:04.900)"
check burst-window-4.9s-one-burst "a=due,b=due" "$(verdicts edge-in $W2)"
rec edge-out a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
rec edge-out b "$(t 08:11:00.000)" $W1 end="$(t 09:00:05.100)"
check burst-window-5.1s-two-bursts "a=closed,b=due" "$(verdicts edge-out $W2)"

# --- 8. Files that are not records are skipped, and the rest still works.
rec garbage good "$(t 08:10:00.000)" $W1
raw garbage empty.json ''
raw garbage words.json 'this is not json {{{'
raw garbage partial.json "$(printf '{\n  "version": 1,\n  "session_id": "partial",\n  "harness": "claude",\n  "folder": "/wo')"
raw garbage array.json '[1, 2, 3]'
raw garbage no-id.json '{"harness": "claude", "folder": "C:\\x", "first_start": "2026-11-20T08:00:00.000Z", "last_start": "2026-11-20T08:00:00.000Z", "warp_pid": 1000}'
raw garbage bad-id.json '{"session_id": "..\\evil", "harness": "claude", "folder": "C:\\x", "first_start": "2026-11-20T08:00:00.000Z", "last_start": "2026-11-20T08:00:00.000Z", "warp_pid": 1000}'
raw garbage no-warp.json '{"session_id": "no-warp", "harness": "claude", "folder": "C:\\x", "first_start": "2026-11-20T08:00:00.000Z", "last_start": "2026-11-20T08:00:00.000Z"}'
raw garbage bad-time.json '{"session_id": "bad-time", "harness": "claude", "folder": "C:\\x", "first_start": "yesterday", "last_start": "2026-11-20T08:00:00.000Z", "warp_pid": 1000}'
raw garbage tab.json '{"session_id": "tab", "harness": "claude", "folder": "C:\\a\tb", "first_start": "2026-11-20T08:00:00.000Z", "last_start": "2026-11-20T08:00:00.000Z", "warp_pid": 1000}'
raw garbage .good.123.tmp '{"session_id": "tmp"'
before="$(folder_list garbage)"
TAB="$(printf '\t')"
expected="due|good|skipped${TAB}array.json${TAB}not a whole JSON object|skipped${TAB}bad-id.json${TAB}no usable session_id|skipped${TAB}bad-time.json${TAB}unreadable first_start or last_start"
expected="$expected|skipped${TAB}empty.json${TAB}not a whole JSON object|skipped${TAB}no-id.json${TAB}no usable session_id|skipped${TAB}no-warp.json${TAB}no warp_pid"
expected="$expected|skipped${TAB}partial.json${TAB}not a whole JSON object|skipped${TAB}tab.json${TAB}a field holds a tab or line break|skipped${TAB}words.json${TAB}not a whole JSON object"
got="$(run_due garbage $W2 --explain --prune 2>"$work/garbage-err"; echo "exit=$?")"
check garbage-skipped "$expected" "$(printf '%s\n' "$got" | grep -v '^exit=' | awk -F '\t' '{ if ($1 == "skipped") s = $0; else s = $1 "|" $2; printf "%s%s", (NR > 1 ? "|" : ""), s }')"
check garbage-not-pruned "$before" "$(folder_list garbage)"
check garbage-exit-quiet "exit=0|" "$(printf '%s\n' "$got" | grep '^exit=')|$(cat "$work/garbage-err")"

# --- 9. Pruning: only with --prune, only earlier instances, only what cannot be due.
rec prune closed "$(t 08:05:00.000)" $W1 end="$(t 08:30:00.000)"
rec prune old-id "$(t 08:10:00.000)" $W1 cpid=4545 cstart="$(t 08:09:58.000)"
rec prune new-id "$(t 08:10:00.000)" $W1 cpid=4545 cstart="$(t 08:09:58.000)" last="$(t 08:20:00.000)" end="$(t 09:00:00.000)" reason=prompt_input_exit
rec prune quit "$(t 08:15:00.000)" $W1 end="$(t 09:00:00.200)"
rec prune expired 2026-10-11T09:00:00.000Z 900 2026-10-11T08:00:00.000Z
rec prune recent 2026-10-25T09:00:00.000Z 901 2026-10-25T08:00:00.000Z
rec prune running "$(t 10:10:00.000)" $W2
rec prune x-now "$(t 10:11:00.000)" $W2 end="$(t 10:20:00.000)"
raw prune garbage.json 'not a record'
snapshot() { local id; for id in closed old-id new-id quit expired recent running x-now; do printf '%s=%s\n' "$id" "$(rec_text prune "$id")"; done; }
snap="$(snapshot)"; new_id_text="$(rec_text prune new-id)"
check prune-verdicts "expired=expired,recent=due,closed=closed,new-id=due,old-id=superseded,quit=due,running=current,x-now=current,garbage.json=skipped" "$(verdicts prune $W2)"
check no-prune-flag-changes-nothing "$snap" "$(snapshot)"
check prune-due-ids "recent,new-id,quit" "$(due_ids prune $W2 --prune)"
check prune-deleted "garbage.json,new-id.json,quit.json,recent.json,running.json,x-now.json" "$(folder_list prune)"
check prune-cleared-end "${new_id_text/'"end": "2026-11-20T09:00:00.000Z",'/'"end": null,'}" "$(rec_text prune new-id)"
check prune-kept-reason "yes" "$(grep -q '"end_reason": "prompt_input_exit"' "$work/prune/open-chats/new-id.json" && echo yes || echo no)"
check prune-current-untouched "$(printf '%s\n' "$snap" | grep -E '^(running|x-now|recent)=' )" "$(snapshot | grep -E '^(running|x-now|recent)=')"
check prune-no-temp-files "0" "$(find "$work/prune/open-chats" -name '*.tmp' | wc -l | tr -d ' ')"
check prune-again-stable "recent,new-id,quit" "$(due_ids prune $W2)"

# --- 9b. --latest-only, the menu's first restore: only the earlier Warp active last keeps its
# due chats. The due chats of older Warps are `older`, and --prune deletes them.
rec latest x "$(t 08:05:00.000)" $W1 end="$(t 08:30:00.000)"
rec latest a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
rec latest b "$(t 08:20:00.000)" $W1 end="$(t 09:00:00.200)"
rec latest c "$(t 10:10:00.000)" $W2 end="$(t 11:00:00.000)"
rec latest d "$(t 10:20:00.000)" $W2 end="$(t 11:00:00.300)"
check latest-only-off "x=closed,a=due,b=due,c=due,d=due" "$(verdicts latest $W3)"
check latest-only-on "x=closed,a=older,b=older,c=due,d=due" "$(verdicts latest $W3 --latest-only)"
check latest-only-reason "due from an older Warp than the one that closed last: a first restore brings back only that one" \
  "$(run_due latest $W3 --explain --latest-only | awk -F '\t' '$2 == "a" { print $3 }')"
check latest-only-prune-due "c,d" "$(run_due latest $W3 --latest-only --prune | awk -F '\t' '{ printf "%s%s", (NR > 1 ? "," : ""), $1 }')"
check latest-only-prune-deleted "c.json,d.json" "$(folder_list latest)"
# One earlier Warp only: --latest-only changes nothing.
rec latest-one a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
rec latest-one b "$(t 08:20:00.000)" $W1
check latest-only-one-warp "a=closed,b=due" "$(verdicts latest-one $W3 --latest-only)"
# Active last, not started last: W1's cut-off chat ran on past W2's quit.
rec latest-active a "$(t 08:10:00.000)" $W1 last="$(t 11:30:00.000)"
rec latest-active c "$(t 10:10:00.000)" $W2 end="$(t 11:00:00.000)"
rec latest-active d "$(t 10:20:00.000)" $W2 end="$(t 11:00:00.300)"
check latest-only-by-activity "a=due,c=older,d=older" "$(verdicts latest-active $W3 --latest-only)"

# --- 10. The output format: TSV, the folder unescaped, the mode empty when there is none.
rec format f-1 "$(t 08:10:00.000)" $W1 folder='"/work/café \"q\" it'"'"'s"' entry=claude-personal mode=alt.example/v1 end="$(t 09:00:00.000)"
rec format f-2 "$(t 08:10:00.000)" $W1 folder='"C:\\work\\caf\u00e9"' harness=codex
check output-format "f-1${TAB}claude${TAB}/work/café \"q\" it's${TAB}claude-personal${TAB}alt.example/v1|f-2${TAB}codex${TAB}C:\\work\\café${TAB}claude${TAB}" \
  "$(run_due format $W2 | awk '{ printf "%s%s", (NR > 1 ? "|" : ""), $0 }')"
check output-line-ends "2|0" "$(run_due format $W2 | wc -l | tr -d ' ')|$(run_due format $W2 | tr -cd '\r' | wc -c | tr -d ' ')"

# --- 11. Arguments and an empty or missing folder.
out="$(AGENT_MENU_DIR="$work/none" bash "$script" 2>"$work/err"; echo "exit=$?")"
check usage-no-args "exit=2|yes" "$out|$(grep -q usage "$work/err" && echo yes || echo no)"
check usage-bad-start "exit=2" "$(run_due none 1000 yesterday 2>/dev/null; echo "exit=$?")"
check usage-bad-pid "exit=2" "$(run_due none x1 "$(t 10:00:00.500)" 2>/dev/null; echo "exit=$?")"
check missing-folder-nothing-due "exit=0||no" "$(run_due missing-folder $W2 --prune 2>"$work/err"; echo "exit=$?")|$(cat "$work/err")|$([ -e "$work/missing-folder" ] && echo yes || echo no)"

# --- 12. The functions the menu can reuse, sourced (under set -u, as the menu may be).
fn="$(
  . "$script"
  rd_read_open_chats "$work/clear/open-chats"
  printf '%s|' "${CR_ID[*]}"
  rd_chat_tabs
  for ((i = 0; i < CR_N; i++)); do [ -n "${CR_SUP[i]}" ] && printf '%s>%s' "${CR_ID[i]}" "${CR_SUP[i]}"; done
  printf '|'
  rd_iso_ms "$(t 08:00:00.250)"; w1=$REPLY
  for args in "1000 $w1 1000 $((w1 + 2000))" "1000 $w1 1000 $((w1 - 1500))" "1000 $w1 1000 $((w1 + 2001))" "1000 $w1 1001 $w1" "1000 '' 1000 $w1"; do
    eval "rd_same_process $args" && printf 'T' || printf 'F'
  done
  printf '|'
  rd_iso_ms 2026-11-29T19:21:49.679Z && printf '%s,' "$REPLY"
  rd_iso_ms 2026-11-29T19:21:49Z && printf '%s,' "$REPLY"
  rd_iso_ms 2026-02-30T00:00:00.000Z || printf 'bad'
  printf '|'
  rd_read_open_chats "$work/x-then-quit/open-chats"
  rd_iso_ms "$(t 10:00:00.500)"
  rd_verdicts 2000 "$REPLY"
  rd_order
  for i in "${RD_ORDER[@]}"; do [ "${CR_VERDICT[i]}" = due ] && printf '%s:%s:%s:%s,' "${CR_ID[i]}" "${CR_FOLDER[i]}" "${CR_ENTRY[i]}" "${CR_MODE[i]}"; done
  printf '|'
  rd_read_open_chats "$work/latest-active/open-chats"
  rd_iso_ms "$(t 12:00:00.750)"
  rd_verdicts 3000 "$REPLY" latest
  rd_order
  for i in "${RD_ORDER[@]}"; do printf '%s=%s,' "${CR_ID[i]}" "${CR_VERDICT[i]}"; done
)"
check fn-functions "b s1 s2 x|s1>s2|TTFFT|1795980109679,1795980109000,bad|b:/work/b:claude:,c:/work/c:claude:,|a=due,c=older,d=older," "$fn"

# --- 13. The gone sweep, as the menu runs it, against a stand-in process table (the
# AGENT_MENU_RECORD_PROCESSES file: pid, parent pid, name, start, command line; the first line
# is the caller). The caller runs under W2's Warp (pid 2000), so W2's chats are swept at 11:00.
# table <name> <line>...: the table file's path in REPLY.
table() { REPLY="$work/$1"; shift; printf '%s\n' "$@" > "$REPLY"; }
caller1="9000${TAB}8000${TAB}pwsh.exe${TAB}$(t 10:30:00.000)${TAB}pwsh -File agent-menu.ps1"
caller2="8000${TAB}2000${TAB}pwsh.exe${TAB}$(t 10:29:00.000)${TAB}pwsh"
warp_row="2000${TAB}1${TAB}warp.exe${TAB}$(t 10:00:00.500)${TAB}warp.exe"
table sweep-table.txt "$caller1" "$caller2" "$warp_row" \
  "6002${TAB}2000${TAB}claude.exe${TAB}$(t 10:11:00.000)${TAB}claude" \
  "6003${TAB}2000${TAB}notepad.exe${TAB}$(t 10:50:00.000)${TAB}notepad" \
  "7100${TAB}2000${TAB}codex.exe${TAB}$(t 10:20:00.000)${TAB}codex resume --no-daemon s-cx-cmd" \
  "7200${TAB}2000${TAB}node.exe${TAB}$(t 10:21:00.000)${TAB}node claude.js --resume \"s-cl-cmd\"" \
  "7300${TAB}2000${TAB}claude.exe${TAB}$(t 10:22:00.000)${TAB}claude --resume s-near-x"
sweep_table="$REPLY"
sweep_now="$(. "$script"; rd_iso_ms "$(t 11:00:00.000)"; printf '%s' "$REPLY")"
rec sweep s-dead "$(t 10:10:00.000)" $W2 cpid=6001
rec sweep s-live "$(t 10:11:00.000)" $W2 cpid=6002
rec sweep s-reused "$(t 10:12:00.000)" $W2 cpid=6003
rec sweep s-cx-cmd "$(t 10:13:00.000)" $W2 harness=codex entry=codex cpid=6004 last="$(t 10:20:00.000)" src=reopen
rec sweep s-cl-cmd "$(t 10:14:00.000)" $W2 cpid=6005
rec sweep s-near "$(t 10:15:00.000)" $W2 cpid=6006
rec sweep s-grace "$(t 10:16:00.000)" $W2 cpid=6007 last="$(t 10:59:30.000)"
rec sweep s-reopen "$(t 10:16:30.000)" $W2 harness=codex entry=codex cpid=6008 last="$(t 10:59:10.000)" src=reopen
rec sweep s-ended "$(t 10:17:00.000)" $W2 cpid=6009 end="$(t 10:40:00.000)"
rec sweep s-old "$(t 08:10:00.000)" $W1 cpid=6010
sweep_ids="s-dead s-live s-reused s-cx-cmd s-cl-cmd s-near s-grace s-reopen s-ended s-old"
for id in $sweep_ids; do rec_text sweep "$id" > "$work/before-$id"; done
# changed <case> <id>...: the ids whose record differs from its saved copy, comma-joined.
changed() { local c="$1" id out=""; shift; for id in "$@"; do [ "$(rec_text "$c" "$id")" = "$(cat "$work/before-$id")" ] || out="$out,$id"; done; printf '%s' "${out#,}"; }
# sweep_case <case> [<table>]: rd_menu_sweep with AGENT_MENU_DIR at the case folder and the
# stand-in table, sourced as the menu does; the ids marked, sorted and comma-joined.
sweep_case() {
  (
    export AGENT_MENU_DIR="$work/$1"
    if [ -n "${2:-}" ]; then export AGENT_MENU_RECORD_PROCESSES="$2"; else unset AGENT_MENU_RECORD_PROCESSES; fi
    . "$script"
    rd_menu_sweep "$sweep_now" > /dev/null 2>&1
    for id in $RD_SWEPT; do printf '%s\n' "$id"; done | sort | awk '{ printf "%s%s", (NR > 1 ? "," : ""), $0 }'
  )
}
check sweep-marks-dead "s-dead,s-near,s-reused" "$(sweep_case sweep "$sweep_table")"
check sweep-gone-fields "$(sed -e 's/"end": null/"end": "'"$(t 11:00:00.000)"'"/' -e 's/"end_reason": null/"end_reason": "gone"/' "$work/before-s-dead")" "$(rec_text sweep s-dead)"
check sweep-leaves-live "" "$(changed sweep s-live s-cx-cmd s-cl-cmd)"
check sweep-leaves-grace "" "$(changed sweep s-grace s-reopen)"
check sweep-leaves-ended-and-earlier-warp "" "$(changed sweep s-ended s-old)"
check sweep-again-nothing "" "$(sweep_case sweep "$sweep_table")"
# The marked chats are closed at the next fresh start, the rest judged as before.
check sweep-then-restore "s-cl-cmd,s-cx-cmd,s-grace,s-live,s-old,s-reopen" "$(due_ids sweep $W3 | tr ',' '\n' | sort | awk '{ printf "%s%s", (NR > 1 ? "," : ""), $0 }')"

# When in doubt, nothing is marked: the process query fails or gives nothing, the table does
# not reach a Warp above the caller, the Warp above it is another one (or a reused pid), or the
# ancestry is injected without a table (so no real process query runs in a test).
rec sweep-fail f-dead "$(t 10:10:00.000)" $W2 cpid=6001
rec_text sweep-fail f-dead > "$work/before-f-dead"
table table-no-warp.txt "9000${TAB}8000${TAB}pwsh.exe${TAB}$(t 10:30:00.000)${TAB}pwsh" "8000${TAB}1${TAB}explorer.exe${TAB}$(t 07:00:00.000)${TAB}explorer.exe"; no_warp="$REPLY"
table table-other-warp.txt "$caller1" "8000${TAB}2500${TAB}pwsh.exe${TAB}$(t 10:29:00.000)${TAB}pwsh" "2500${TAB}1${TAB}warp.exe${TAB}$(t 10:05:00.000)${TAB}warp.exe"; other_warp="$REPLY"
table table-reused-warp.txt "$caller1" "$caller2" "2000${TAB}1${TAB}warp.exe${TAB}$(t 10:20:00.000)${TAB}warp.exe"; reused_warp="$REPLY"
table table-empty.txt ""; empty_table="$REPLY"
fails=""
for tbl in "$work/no-such-table.txt" "$empty_table" "$no_warp" "$other_warp" "$reused_warp"; do fails="$fails[$(sweep_case sweep-fail "$tbl")]|"; done
fails="$fails[$(AGENT_MENU_ANCESTRY=9000,8000,2000 sweep_case sweep-fail)]|"
check sweep-query-fails-marks-nothing "[]|[]|[]|[]|[]|[]|same" "$fails$([ -z "$(changed sweep-fail f-dead)" ] && echo same || echo changed)"
check sweep-fail-control "f-dead" "$(sweep_case sweep-fail "$sweep_table")"
# A command line that cannot be read could be the one resuming a chat: while a live process of
# a chat's harness (claude; codex, or the node hosting it, for Codex) has an empty command
# line, a chat of that harness whose own process is gone is not marked. The other harness's
# chats still are.
for c in sweep-unread-node sweep-unread-claude sweep-unread-ps; do
  rec "$c" u-cx "$(t 10:10:00.000)" $W2 harness=codex entry=codex cpid=6101
  rec "$c" u-cl "$(t 10:11:00.000)" $W2 cpid=6102
done
table table-unread-node.txt "$caller1" "$caller2" "$warp_row" "7400${TAB}2000${TAB}node.exe${TAB}$(t 10:20:00.000)${TAB}"; unread_node="$REPLY"
table table-unread-claude.txt "$caller1" "$caller2" "$warp_row" "7500${TAB}2000${TAB}/usr/local/bin/claude${TAB}$(t 10:20:00.000)${TAB} "; unread_claude="$REPLY"
check sweep-unreadable-command-line "u-cl|u-cx" "$(sweep_case sweep-unread-node "$unread_node")|$(sweep_case sweep-unread-claude "$unread_claude")"
# The live table: ps shows a process whose command line it cannot read as [name]; one `ps -A`
# call, through a stub first in PATH (lstart dates, as ps prints them).
mkdir -p "$work/bin"
cat > "$work/bin/ps" <<'STUB'
#!/usr/bin/env bash
echo "  9000  8000 Fri Nov 20 10:30:00 2026 bash agent-menu.sh"
echo "  8000  2000 Fri Nov 20 10:29:00 2026 -zsh"
echo "  2000     1 Fri Nov 20 10:00:00 2026 /Applications/Warp.app/Contents/MacOS/stable"
echo "  7600  2000 Fri Nov 20 10:20:00 2026 [codex]"
STUB
chmod +x "$work/bin/ps"
out="$(
  export AGENT_MENU_DIR="$work/sweep-unread-ps" PATH="$work/bin:$PATH" TZ=UTC
  unset AGENT_MENU_RECORD_PROCESSES
  . "$script"
  rd_sweep_table | awk -F '\t' '$1 == 7600 { printf "%s:%s:%s|", $3, $4, $5 }'
  rd_read_open_chats "$AGENT_MENU_DIR/open-chats"
  rd_iso_ms "$(t 10:00:00.000)"; w=$REPLY
  rd_gone_sweep 2000 "$w" "$sweep_now" > /dev/null 2>&1
  printf '%s' "$RD_SWEPT"
)"
check sweep-unreadable-ps-table "codex:Fri Nov 20 10:20:00 2026:|u-cl" "$out"

# --- 14. A gone record is closed outright, outside the burst rule: a sweep 3 s before a quit
# would otherwise read as part of the quit's burst and come back.
rec gone-burst a "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
rec gone-burst b "$(t 08:11:00.000)" $W1 end="$(t 09:00:00.200)"
rec gone-burst c "$(t 08:12:00.000)" $W1 end="$(t 08:59:57.000)" reason=gone
rec gone-burst d "$(t 08:13:00.000)" $W1 harness=codex entry=codex end="$(t 08:59:58.000)" reason=gone
check gone-closed-in-burst "a=due,b=due,c=closed,d=closed" "$(verdicts gone-burst $W2)"
r="$(reason gone-burst $W2 c)"
check gone-reason "marked gone by the sweep" "${r%%:*}"
# Beside a cut-off chat, the gone record is not taken for an X close or a burst either.
rec gone-cut x "$(t 08:10:00.000)" $W1
rec gone-cut y "$(t 08:11:00.000)" $W1 end="$(t 08:59:00.000)" reason=gone
check gone-beside-cut-off "x=due,y=closed" "$(verdicts gone-cut $W2)"

# --- 15. The reopen stamp: the record moves to the running Warp, last started now by `reopen`,
# its end cleared.
rec stamp st-1 "$(t 08:10:00.000)" $W1 end="$(t 09:00:00.000)"
rec_text stamp st-1 > "$work/before-st-1"
out="$(
  export AGENT_MENU_DIR="$work/stamp"
  . "$script"
  rd_iso_ms "$(t 12:00:00.750)"; w3=$REPLY
  rd_iso_ms "$(t 12:00:05.000)"; now=$REPLY
  rd_stamp_reopen st-1 3000 "$w3" "$now" && printf 'ok'
  rd_stamp_reopen st-none 3000 "$w3" "$now" || printf '|missing'
)"
want="$(sed -e 's/"last_start": "[^"]*"/"last_start": "'"$(t 12:00:05.000)"'"/' -e 's/"last_start_source": "startup"/"last_start_source": "reopen"/' \
  -e 's/"warp_pid": 1000/"warp_pid": 3000/' -e 's/"warp_start": "[^"]*"/"warp_start": "'"$(t 12:00:00.750)"'"/' \
  -e 's/"end": "[^"]*"/"end": null/' -e 's/"end_reason": "other"/"end_reason": null/' "$work/before-st-1")"
check stamp-reopen "ok|missing|$want" "$out|$(rec_text stamp st-1)"
check stamp-then-current "st-1=current" "$(verdicts stamp $W3)"

# --- 16. The restore log (--log, written before the prune): one block per restore, a line per
# record, the last 10 restores kept, no folder or other chat content; a log that cannot be
# written changes nothing else.
log_text() { [ -f "$work/$1/restore-log.txt" ] && cat "$work/$1/restore-log.txt"; }
rec log l-due "$(t 08:10:00.000)" $W1
rec log l-x "$(t 08:11:00.000)" $W1 end="$(t 08:30:00.000)"
rec log l-gone "$(t 08:12:00.000)" $W1 end="$(t 08:40:00.000)" reason=gone
run_due log $W2 --prune > /dev/null
check log-only-with-flag "no" "$([ -e "$work/log/restore-log.txt" ] && echo yes || echo no)"
rec log l-x "$(t 08:11:00.000)" $W1 end="$(t 08:30:00.000)"
rec log l-gone "$(t 08:12:00.000)" $W1 end="$(t 08:40:00.000)" reason=gone
run_due log $W2 --prune --log > /dev/null
check log-written "4|yes|l-due:claude:due:end=-:end_reason=-|l-x:claude:closed:end=$(t 08:30:00.000):end_reason=other|l-gone:claude:closed:end=$(t 08:40:00.000):end_reason=gone" \
  "$(log_text log | wc -l | tr -d ' ')|$(log_text log | head -1 | grep -Eq '^restore [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z warp 2000$' && echo yes || echo no)|$(log_text log | tail -n +2 | awk -F '\t' '{ printf "%s%s:%s:%s:%s:%s", (NR > 1 ? "|" : ""), $2, $3, $4, $5, $6 }')"
check log-no-chat-content "no" "$(log_text log | grep -q /work/ && echo yes || echo no)"
check log-before-prune "l-due.json" "$(folder_list log)"
for n in 1 2 3 4 5 6 7 8 9 10 11 12; do
  d=$n; [ "$d" -gt 9 ] && d=9
  printf 'restore 2026-11-0%sT00:00:00.000Z warp %s\n\told-%s\tclaude\tdue\tend=-\tend_reason=-\twhy\n' "$d" "$n" "$n"
done > "$work/log/restore-log.txt"
run_due log $W2 --log > /dev/null
heads="$(log_text log | grep '^restore ')"
check log-keeps-ten "10|restore 2026-11-04T00:00:00.000Z warp 4|restore 2026-11-09T00:00:00.000Z warp 12|yes" \
  "$(printf '%s\n' "$heads" | wc -l | tr -d ' ')|$(printf '%s\n' "$heads" | sed -n 1p)|$(printf '%s\n' "$heads" | sed -n 9p)|$(printf '%s\n' "$heads" | sed -n 10p | grep -q ' warp 2000$' && echo yes || echo no)"
rec log-fail l-due "$(t 08:10:00.000)" $W1
rec log-fail l-x "$(t 08:11:00.000)" $W1 end="$(t 08:30:00.000)"
mkdir -p "$work/log-fail/restore-log.txt"
out="$(run_due log-fail $W2 --prune --log 2>"$work/err" > "$work/out"; echo "exit=$?")"
check log-failure-harmless "l-due|exit=0||l-due.json|0" "$(cut -f1 "$work/out")|$out|$(cat "$work/err")|$(folder_list log-fail)|$(find "$work/log-fail" -name '*.tmp' | wc -l | tr -d ' ')"

if [ "$failures" -gt 0 ]; then echo "$failures FAILURE(S)"; exit 1; fi
echo "All $total cases passed."
