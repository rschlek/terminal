#!/usr/bin/env bash
# Tests for restore-record.sh, the open-chat record's hook script (macOS, Linux; also runs
# under Git Bash on Windows): a SessionStart writes the record, a resume keeps its first
# start, a SessionEnd writes the end time and reason, the agent-menu entry comes from
# AGENT_MENU_ENTRY (the harness name without it), chats with no Warp process above them,
# chats started inside another chat and print sessions are skipped, SessionEnds at once
# never share a file, and bad input exits 0 with no file.
#
# Everything runs in a temp folder: AGENT_MENU_DIR points into it and the process ancestry
# comes from a fixture file (AGENT_MENU_RECORD_ANCESTRY), so no real chat, Warp process or
# record is touched.
#   bash test-restore-record.sh
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
record="$here/../scripts/restore-record.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export AGENT_MENU_DIR="$work/menu"
unset CLAUDE_PID CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_SESSION_ATTENDED AGENT_MENU_ENTRY AGENT_MENU_MODE AGENT_MENU_RECORD_LOG
chats="$AGENT_MENU_DIR/open-chats"
TAB="$(printf '\t')"

total=0; failures=0
check() { # check <name> <expected> <actual>
  total=$((total + 1))
  if [ "$2" = "$3" ]; then echo "PASS  $1"
  else failures=$((failures + 1)); echo "FAIL  $1"; echo "      expected: <$2>"; echo "      got:      <$3>"; fi
}
# ancestry <name> <line>...: an ancestry fixture, `<pid> TAB <name> TAB <start> TAB <args>`
# per process from the hook's parent upward; prints its path.
ancestry() {
  local f="$work/$1.txt"; shift
  printf '%s\n' "$@" > "$f"
  printf '%s' "$f"
}
warp_chain="$(ancestry warp-chain "100${TAB}bash${TAB}2026-11-28T10:00:02.000Z${TAB}" "200${TAB}claude${TAB}2026-11-28T10:00:01.500Z${TAB}" \
  "300${TAB}zsh${TAB}2026-11-28T10:00:01.000Z${TAB}" "400${TAB}warp-terminal${TAB}2026-11-28T09:00:00.250Z${TAB}")"
nested="$(ancestry nested "100${TAB}bash${TAB}2026-11-28T10:00:05.000Z${TAB}" "150${TAB}claude${TAB}2026-11-28T10:00:04.000Z${TAB}" \
  "160${TAB}bash${TAB}2026-11-28T10:00:03.000Z${TAB}" "200${TAB}claude${TAB}2026-11-28T10:00:01.500Z${TAB}" \
  "300${TAB}zsh${TAB}2026-11-28T10:00:01.000Z${TAB}" "400${TAB}warp-terminal${TAB}2026-11-28T09:00:00.250Z${TAB}")"

# run <payload> [harness] [ancestry]: the script as a harness runs it; prints anything it
# printed, then its exit code. Markers come from the caller's environment.
run() {
  printf '%s' "$1" | AGENT_MENU_RECORD_ANCESTRY="${3:-$warp_chain}" bash "$record" "${2:-claude}"
  echo "exit=$?"
}
start_payload() { # start_payload <id> [source] [cwd token]
  printf '{"session_id":"%s","transcript_path":"/t/%s.jsonl","cwd":%s,"hook_event_name":"SessionStart","source":"%s","model":{"id":"m"}}' \
    "$1" "$1" "${3:-\"/work/proj\"}" "${2:-startup}"
}
end_payload() { # end_payload <id> [reason]
  printf '{"session_id":"%s","cwd":"/work/proj","prompt_id":"p","hook_event_name":"SessionEnd","reason":"%s"}' "$1" "${2:-other}"
}
field() { # field <id> <key>: the key's raw token in the record
  sed -n "s/^  \"$2\": //p" "$chats/$1.json" 2>/dev/null | sed 's/,$//'
}
is_iso() { [[ "$1" =~ ^\"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z\"$ ]] && echo yes || echo no; }
exists() { [ -f "$chats/$1.json" ] && echo yes || echo no; }
tmp_count() { find "$chats" -name '*.tmp' 2>/dev/null | wc -l | tr -d ' '; }

# --- 1. SessionStart writes the record.
special='"C:\\work\\it'"'"'s \"q\" caf\u00e9"'
check start-quiet "exit=0" "$(run "$(start_payload s-start startup "$special")")"
check start-fields "1|\"s-start\"|\"claude\"|$special|\"startup\"|200|\"2026-11-28T10:00:01.500Z\"|400|\"2026-11-28T09:00:00.250Z\"|null|null|null" \
  "$(for k in version session_id harness folder last_start_source chat_pid chat_start warp_pid warp_start end end_reason mode; do printf '%s|' "$(field s-start "$k")"; done | sed 's/|$//')"
check start-times "yes|yes" "$(is_iso "$(field s-start first_start)")|$([ "$(field s-start first_start)" = "$(field s-start last_start)" ] && echo yes || echo no)"
check start-file-format "{|  \"version\": 1,|  \"end_reason\": null|}|17" \
  "$(head -1 "$chats/s-start.json")|$(sed -n 2p "$chats/s-start.json")|$(sed -n 16p "$chats/s-start.json")|$(tail -1 "$chats/s-start.json")|$(wc -l < "$chats/s-start.json" | tr -d ' ')"
check start-no-temp-files "0" "$(tmp_count)"

# --- 2. The entry: no marker gives the harness's default entry; a marker gives its entry and mode.
check no-marker-default-entry '"claude"' "$(field s-start entry)"
codex_chain="$(ancestry codex-chain "110${TAB}codex${TAB}2026-11-28T10:00:01.000Z${TAB}" "120${TAB}bash${TAB}2026-11-28T10:00:00.000Z${TAB}" "130${TAB}Warp.exe${TAB}2026-11-28T09:00:00.000Z${TAB}")"
check no-marker-default-entry-codex 'exit=0|"codex"|"codex"|110|130' "$(run "$(start_payload s-codex)" codex "$codex_chain")|$(field s-codex entry)|$(field s-codex harness)|$(field s-codex chat_pid)|$(field s-codex warp_pid)"
check marker-gives-entry 'exit=0|"claude-personal"|"alt.example/v1"' \
  "$(export AGENT_MENU_ENTRY=claude-personal AGENT_MENU_MODE=alt.example/v1; run "$(start_payload s-marker)")|$(field s-marker entry)|$(field s-marker mode)"
check marker-empty-mode-is-null 'exit=0|"claude"|null' \
  "$(export AGENT_MENU_ENTRY=claude AGENT_MENU_MODE=; run "$(start_payload s-empty-mode)")|$(field s-empty-mode entry)|$(field s-empty-mode mode)"

# --- 3. A resume (same session id) keeps the first start and clears the earlier end.
first="$(field s-start first_start)"; last="$(field s-start last_start)"
run "$(end_payload s-start other)" > /dev/null
check resume-quiet "exit=0" "$(export AGENT_MENU_ENTRY=claude-personal; run "$(start_payload s-start resume '"/work/moved"')")"
check resume-keeps-first-start "$first|\"resume\"|null|null|\"/work/moved\"|\"claude-personal\"" \
  "$(field s-start first_start)|$(field s-start last_start_source)|$(field s-start end)|$(field s-start end_reason)|$(field s-start folder)|$(field s-start entry)"
# Not earlier (equal is possible where `date` has whole seconds only).
check resume-new-last-start "yes|yes" "$(is_iso "$(field s-start last_start)")|$([[ "$(field s-start last_start)" < "$last" ]] && echo no || echo yes)"
run "$(start_payload s-start compact)" > /dev/null
check compact-keeps-first-start "$first|\"compact\"" "$(field s-start first_start)|$(field s-start last_start_source)"

# --- 4. SessionEnd writes the end time and reason, and nothing else changes.
mfirst="$(field s-marker first_start)"
check end-quiet "exit=0" "$(run "$(end_payload s-marker prompt_input_exit)")"
check end-writes-time-and-reason "yes|\"prompt_input_exit\"|$mfirst|\"claude-personal\"|200" \
  "$(is_iso "$(field s-marker end)")|$(field s-marker end_reason)|$(field s-marker first_start)|$(field s-marker entry)|$(field s-marker chat_pid)"
check end-without-record-writes-nothing "exit=0|no" "$(run "$(end_payload s-never-started)")|$(exists s-never-started)"

# --- 5. A new session id in the same chat process (after /clear) takes that chat's first start.
first="$(field s-start first_start)"
run "$(end_payload s-start clear)" > /dev/null
check clear-new-id-keeps-tab-place "exit=0|$first|\"clear\"|\"clear\"" \
  "$(run "$(start_payload s-cleared clear)")|$(field s-cleared first_start)|$(field s-cleared last_start_source)|$(field s-start end_reason)"
other_chat="$(ancestry other-chat "101${TAB}bash${TAB}2026-11-28T11:00:02.000Z${TAB}" "201${TAB}claude${TAB}2026-11-28T11:00:01.000Z${TAB}" "300${TAB}zsh${TAB}2026-11-28T10:00:01.000Z${TAB}" "400${TAB}warp-terminal${TAB}2026-11-28T09:00:00.250Z${TAB}")"
run "$(start_payload s-other)" claude "$other_chat" > /dev/null
check other-chat-gets-own-first-start "yes" "$([ "$(field s-other first_start)" = "$(field s-other last_start)" ] && echo yes || echo no)"

# --- 6. Skipped: no Warp above the chat, a chat inside another chat, print sessions.
no_warp="$(ancestry no-warp "100${TAB}bash${TAB}-${TAB}" "200${TAB}claude${TAB}-${TAB}" "300${TAB}zsh${TAB}-${TAB}" "1${TAB}launchd${TAB}-${TAB}")"
check no-warp-ancestor-skipped "exit=0|no" "$(run "$(start_payload s-nowarp)" claude "$no_warp")|$(exists s-nowarp)"
check nested-agent-ancestor-skipped "exit=0|no" "$(run "$(start_payload s-nested)" claude "$nested")|$(exists s-nested)"
check nested-agent-ancestor-skipped-claude-pid "exit=0|no" "$(export CLAUDE_PID=150; run "$(start_payload s-nested-pid)" claude "$nested")|$(exists s-nested-pid)"
nested_codex="$(ancestry nested-codex "100${TAB}bash${TAB}-${TAB}" "110${TAB}codex${TAB}-${TAB}" "160${TAB}bash${TAB}-${TAB}" "200${TAB}claude${TAB}-${TAB}" "400${TAB}warp-terminal${TAB}-${TAB}")"
check nested-codex-under-claude-skipped "exit=0|no" "$(run "$(start_payload s-nested-codex)" codex "$nested_codex")|$(exists s-nested-codex)"
check print-session-skipped "exit=0|no|exit=0|no" \
  "$(export CLAUDE_CODE_ENTRYPOINT=sdk-cli; run "$(start_payload s-print)")|$(exists s-print)|$(export CLAUDE_CODE_SESSION_ATTENDED=0; run "$(start_payload s-print2)")|$(exists s-print2)"
check interactive-chat-recorded "exit=0|200" \
  "$(export CLAUDE_CODE_ENTRYPOINT=cli CLAUDE_CODE_SESSION_ATTENDED=1 CLAUDE_PID=200; run "$(start_payload s-interactive)")|$(field s-interactive chat_pid)"
# An npm-installed agent: a node wrapper right above the chat is part of it, not a nested agent.
wrapped="$(ancestry wrapped "100${TAB}sh${TAB}-${TAB}" "110${TAB}codex${TAB}-${TAB}" "120${TAB}node${TAB}-${TAB}node /usr/lib/node_modules/@openai/codex/bin/codex.js" "130${TAB}bash${TAB}-${TAB}" "140${TAB}/Applications/Warp.app/Contents/MacOS/stable${TAB}-${TAB}/Applications/Warp.app/Contents/MacOS/stable")"
check node-wrapper-is-part-of-chat "exit=0|110|140|null" "$(run "$(start_payload s-wrapped)" codex "$wrapped")|$(field s-wrapped chat_pid)|$(field s-wrapped warp_pid)|$(field s-wrapped warp_start)"

# --- 7. SessionEnds at once (a Warp quit ends every chat within a second) never share a file.
burst="b-one b-two b-three b-four b-five"
for id in $burst; do run "$(start_payload "$id")" > /dev/null; done
for id in $burst; do run "$(end_payload "$id" other)" > "$work/burst-$id.out" & done
wait
got=""
for id in $burst; do got="$got$(field "$id" session_id)=$(field "$id" end_reason)/$(is_iso "$(field "$id" end)")/$(cat "$work/burst-$id.out") "; done
check concurrent-ends-do-not-clobber "\"b-one\"=\"other\"/yes/exit=0 \"b-two\"=\"other\"/yes/exit=0 \"b-three\"=\"other\"/yes/exit=0 \"b-four\"=\"other\"/yes/exit=0 \"b-five\"=\"other\"/yes/exit=0 |0" "$got|$(tmp_count)"

# --- 8. Bad input exits 0 and writes nothing.
count_before="$(ls -A "$chats" | wc -l | tr -d ' ')"
check bad-input-garbage-stdin "exit=0" "$(run 'this is not json {{{')"
check bad-input-empty-stdin "exit=0" "$(run '')"
check bad-input-no-session-id "exit=0" "$(run '{"hook_event_name":"SessionStart","source":"startup","cwd":"/x"}')"
check bad-input-path-session-id "exit=0" "$(run "$(start_payload '../evil')")"
check bad-input-truncated-json "exit=0" "$(run '{"session_id":"s-trunc","hook_event_name":"SessionStart","cwd":"/')"
check bad-input-wrote-nothing "$count_before" "$(ls -A "$chats" | wc -l | tr -d ' ')"
check unknown-harness-ignored "exit=0|no" "$(run "$(start_payload s-harness)" gemini)|$(exists s-harness)"
# A debug log, when asked for, says why a session was skipped.
log="$work/record.log"
AGENT_MENU_RECORD_LOG="$log" run "$(start_payload s-logged)" claude "$nested" > /dev/null
check debug-log-says-why "yes" "$(grep -q 'SessionStart s-logged skipped: nested under claude 200' "$log" 2>/dev/null && echo yes || echo no)"

if [ "$failures" -gt 0 ]; then echo "$failures FAILURE(S)"; exit 1; fi
echo "All $total cases passed."
