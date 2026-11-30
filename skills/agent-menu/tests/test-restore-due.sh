#!/usr/bin/env bash
# Tests for restore-due.sh, the selector that picks which recorded chats are due back when
# Warp starts fresh (macOS, Linux; also runs under Git Bash on Windows): each kind of close
# (a single X, a quit, a window close, one of two windows, the only tab, a force-kill, a
# Windows restart), an X close before a quit or a force-kill, a failed end hook, a /clear in
# a tab, a chat already resumed into the current Warp, Codex chats (judged apart from the
# burst rule: no end is due, an end is closed), carry-over across starts, first-start
# order, the burst window's edge, files that are not records, pruning, the first restore's
# limit to the Warp that closed last (--latest-only), the output format, and the functions
# the menu can reuse.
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

if [ "$failures" -gt 0 ]; then echo "$failures FAILURE(S)"; exit 1; fi
echo "All $total cases passed."
