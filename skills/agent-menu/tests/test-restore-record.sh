#!/usr/bin/env bash
# Tests for restore-record.sh, the open-chat record's hook script (macOS, Linux; also runs
# under Git Bash on Windows): a SessionStart writes the record, a resume keeps its first
# start, a SessionEnd writes the end time and reason, the agent-menu entry comes from
# AGENT_MENU_ENTRY (the harness name without it), chats with no Warp process above them,
# chats started inside another chat and print sessions are skipped, a Codex chat is recorded
# from its own codex process and one in Codex's shared background server is skipped,
# SessionEnds at once never share a file, bad input exits 0 with no file, and the walk over
# the process table stops at the first Warp process, at a missing parent and after 64 steps,
# and the gone sweep after a SessionStart marks a dead chat of the same Warp and nothing else.
#
# Everything runs in a temp folder: AGENT_MENU_DIR points into it and the process ancestry
# comes from a fixture file (AGENT_MENU_RECORD_ANCESTRY), or the process table the walk runs
# on does (AGENT_MENU_RECORD_PROCESSES), so no real chat, Warp process or record is touched.
#   bash test-restore-record.sh
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
record="$here/../scripts/restore-record.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export AGENT_MENU_DIR="$work/menu"
unset CLAUDE_PID CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_SESSION_ATTENDED AGENT_MENU_ENTRY AGENT_MENU_MODE AGENT_MENU_RECORD_LOG AGENT_MENU_RECORD_ANCESTRY AGENT_MENU_RECORD_PROCESSES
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

# --- 6b. Codex as it runs: the hook through `$SHELL -lc`, the chat's codex binary (its session
# in the chat's own process, run with --no-daemon), the tab's shell, Warp. Codex's payload has a
# string model.
codex_start() { # codex_start <id> [source]
  printf '{"session_id":"%s","transcript_path":"/home/u/.codex/sessions/2026/11/30/rollout-%s.jsonl","cwd":"/work/cx","hook_event_name":"SessionStart","model":"gpt-x","permission_mode":"default","source":"%s"}' "$1" "$1" "${2:-startup}"
}
codex_end() {
  printf '{"session_id":"%s","transcript_path":null,"cwd":"/work/cx","hook_event_name":"SessionEnd","model":"gpt-x","permission_mode":"default","reason":"other"}' "$1"
}
codex_live="$(ancestry codex-live "500${TAB}zsh${TAB}2026-11-30T10:00:05.000Z${TAB}/bin/zsh -lc bash restore-record.sh codex" \
  "510${TAB}codex${TAB}2026-11-30T10:00:01.000Z${TAB}/opt/codex/bin/codex --no-daemon" \
  "530${TAB}zsh${TAB}2026-11-30T09:59:00.000Z${TAB}-zsh" "540${TAB}/Applications/Warp.app/Contents/MacOS/stable${TAB}2026-11-30T09:00:00.000Z${TAB}/Applications/Warp.app/Contents/MacOS/stable")"
cid=019ad0f2-1c3e-7a51-9d0e-2b6c8f4a1e77
check codex-chain-recorded 'exit=0|"codex"|"codex-alt"|"/work/cx"|510|"2026-11-30T10:00:01.000Z"|540|"startup"|null' \
  "$(export AGENT_MENU_ENTRY=codex-alt; run "$(codex_start $cid)" codex "$codex_live")|$(field $cid harness)|$(field $cid entry)|$(field $cid folder)|$(field $cid chat_pid)|$(field $cid chat_start)|$(field $cid warp_pid)|$(field $cid last_start_source)|$(field $cid end)"
cfirst="$(field $cid first_start)"
sleep 0.02 2>/dev/null || sleep 1
check codex-resume-keeps-first-start "exit=0|$cfirst|\"resume\"" \
  "$(export AGENT_MENU_ENTRY=codex-alt; run "$(codex_start $cid resume)" codex "$codex_live")|$(field $cid first_start)|$(field $cid last_start_source)"
check codex-end-writes-other "exit=0|yes|\"other\"|$cfirst|\"codex-alt\"" \
  "$(run "$(codex_end $cid)" codex)|$(is_iso "$(field $cid end)")|$(field $cid end_reason)|$(field $cid first_start)|$(field $cid entry)"
# A session in Codex's shared background server: its hooks run under `codex app-server`, not
# under the chat's tab. Skipped by its arguments, or else because the server's parent is the
# chat that started it (a nested codex), or is gone (no Warp above).
codex_server="$(ancestry codex-server "600${TAB}zsh${TAB}-${TAB}" "610${TAB}codex${TAB}-${TAB}/opt/codex/bin/codex app-server --managed-daemon" \
  "510${TAB}codex${TAB}-${TAB}/opt/codex/bin/codex" "530${TAB}zsh${TAB}-${TAB}-zsh" "540${TAB}warp-terminal${TAB}-${TAB}")"
clog="$work/codex.log"
check codex-background-server-skipped "exit=0|no|yes" \
  "$(AGENT_MENU_RECORD_LOG="$clog" run "$(codex_start s-cx-server)" codex "$codex_server")|$(exists s-cx-server)|$(grep -q "s-cx-server skipped: the chat runs in Codex's shared background server" "$clog" && echo yes || echo no)"
codex_server2="$(ancestry codex-server2 "600${TAB}zsh${TAB}-${TAB}" "610${TAB}codex${TAB}-${TAB}/opt/codex/bin/codex app-server --listen unix://" "530${TAB}zsh${TAB}-${TAB}-zsh" "540${TAB}warp-terminal${TAB}-${TAB}")"
check codex-background-server-skipped-app-server-arg "exit=0|no" "$(run "$(codex_start s-cx-server2)" codex "$codex_server2")|$(exists s-cx-server2)"
codex_server3="$(ancestry codex-server3 "600${TAB}zsh${TAB}-${TAB}" "610${TAB}codex${TAB}-${TAB}" "510${TAB}codex${TAB}-${TAB}" "530${TAB}zsh${TAB}-${TAB}" "540${TAB}warp-terminal${TAB}-${TAB}")"
codex_server4="$(ancestry codex-server4 "600${TAB}zsh${TAB}-${TAB}" "610${TAB}codex${TAB}-${TAB}")"
check codex-background-server-skipped-no-args "exit=0|no|exit=0|no" \
  "$(run "$(codex_start s-cx-server3)" codex "$codex_server3")|$(exists s-cx-server3)|$(run "$(codex_start s-cx-server4)" codex "$codex_server4")|$(exists s-cx-server4)"
# A prompt that only mentions the server is not the server.
codex_prompt="$(ancestry codex-prompt "600${TAB}zsh${TAB}-${TAB}" "610${TAB}codex${TAB}-${TAB}codex --no-daemon fix the app-server tests" "530${TAB}zsh${TAB}-${TAB}" "540${TAB}warp-terminal${TAB}-${TAB}")"
check codex-prompt-naming-server-recorded "exit=0|610" "$(run "$(codex_start s-cx-prompt)" codex "$codex_prompt")|$(field s-cx-prompt chat_pid)"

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

# --- 9. The walk over the process table (AGENT_MENU_RECORD_PROCESSES: one
# `<pid> TAB <parent pid> TAB <name> TAB <start> TAB <args>` line per process, the first being
# the hook's own), the same walk `ps` gets.
run_walk() { # run_walk <payload> <table> [harness]
  printf '%s' "$1" | AGENT_MENU_RECORD_PROCESSES="$2" bash "$record" "${3:-claude}"
  echo "exit=$?"
}
# Above the first Warp sit another claude and another Warp: CLAUDE_PID names that claude, and
# the walk never reaches it, so the chat is the nearest claude under the first Warp.
table="$(ancestry table-warp "90${TAB}100${TAB}bash${TAB}2026-12-01T10:00:03.000Z${TAB}" \
  "100${TAB}200${TAB}bash${TAB}2026-12-01T10:00:02.000Z${TAB}" "200${TAB}300${TAB}claude${TAB}2026-12-01T10:00:01.500Z${TAB}" \
  "300${TAB}400${TAB}zsh${TAB}2026-12-01T10:00:01.000Z${TAB}-zsh" "400${TAB}450${TAB}warp-terminal${TAB}2026-12-01T09:00:00.250Z${TAB}" \
  "450${TAB}500${TAB}claude${TAB}2026-12-01T08:00:00.000Z${TAB}" "500${TAB}1${TAB}warp-terminal${TAB}2026-12-01T07:00:00.000Z${TAB}" \
  "1${TAB}0${TAB}launchd${TAB}${TAB}")"
check walk-records-chain 'exit=0|200|"2026-12-01T10:00:01.500Z"|400|"2026-12-01T09:00:00.250Z"' \
  "$(run_walk "$(start_payload w-chain)" "$table")|$(field w-chain chat_pid)|$(field w-chain chat_start)|$(field w-chain warp_pid)|$(field w-chain warp_start)"
check walk-stops-at-first-warp 'exit=0|200|400' \
  "$(CLAUDE_PID=450 run_walk "$(start_payload w-stop)" "$table")|$(field w-stop chat_pid)|$(field w-stop warp_pid)"
# A parent that is not running (not in the table) ends the walk, as does a process that is its own parent.
orphan="$(ancestry table-orphan "90${TAB}100${TAB}bash${TAB}-${TAB}" "100${TAB}200${TAB}bash${TAB}-${TAB}" \
  "200${TAB}999${TAB}claude${TAB}-${TAB}" "400${TAB}1${TAB}warp-terminal${TAB}-${TAB}")"
self="$(ancestry table-self "90${TAB}100${TAB}bash${TAB}-${TAB}" "100${TAB}200${TAB}bash${TAB}-${TAB}" "200${TAB}200${TAB}claude${TAB}-${TAB}")"
check walk-stops-at-missing-parent "exit=0|no|exit=0|no" \
  "$(run_walk "$(start_payload w-orphan)" "$orphan")|$(exists w-orphan)|$(run_walk "$(start_payload w-self)" "$self")|$(exists w-self)"
# At most 64 processes above the hook: a Warp 64th is found, a Warp 65th is not.
long_table() { # long_table <name> <processes between the chat and Warp>
  local f="$work/$1.txt" i
  printf '%s\n' "90${TAB}100${TAB}bash${TAB}${TAB}" "100${TAB}1000${TAB}claude${TAB}${TAB}" > "$f"
  for ((i = 0; i < $2; i++)); do printf '%s\n' "$((1000 + i))${TAB}$((1001 + i))${TAB}sh${TAB}${TAB}" >> "$f"; done
  printf '%s\n' "$((1000 + $2))${TAB}1${TAB}warp-terminal${TAB}${TAB}" >> "$f"
  printf '%s' "$f"
}
check walk-stops-after-64 "exit=0|1062|exit=0|no" \
  "$(run_walk "$(start_payload w-64)" "$(long_table table-64 62)")|$(field w-64 warp_pid)|$(run_walk "$(start_payload w-65)" "$(long_table table-65 63)")|$(exists w-65)"
# The table's arguments reach the Codex server check, as an injected ancestry's do.
cx_table="$(ancestry table-cx-server "590${TAB}600${TAB}bash${TAB}-${TAB}" "600${TAB}610${TAB}zsh${TAB}-${TAB}" \
  "610${TAB}510${TAB}codex${TAB}-${TAB}/opt/codex/bin/codex app-server --managed-daemon" "510${TAB}530${TAB}codex${TAB}-${TAB}" \
  "530${TAB}540${TAB}zsh${TAB}-${TAB}" "540${TAB}1${TAB}warp-terminal${TAB}-${TAB}")"
check walk-codex-server-skipped "exit=0|no" "$(run_walk "$(codex_start w-cx-server)" "$cx_table" codex)|$(exists w-cx-server)"
# With no stand-in, the walk asks `ps` for one process at a time: a stub `ps` first in PATH
# answers as macOS does (the hook's parent is whatever process id it is asked first), and
# logs each process asked for. The walk stops at Warp (here the app bundle's `stable`) and
# never asks for the process above it.
mkdir -p "$work/bin"
cat > "$work/bin/ps" <<'STUB'
#!/usr/bin/env bash
pid=""; while [ $# -gt 0 ]; do [ "$1" = -p ] && pid="$2"; shift; done
printf '%s\n' "$pid" >> "$PS_STUB_LOG"
case "$pid" in
  200) echo "  300 Tue Dec  1 10:00:01 2026 /usr/local/bin/claude --resume" ;;
  300) echo "  400 Tue Dec  1 10:00:00 2026 -zsh" ;;
  400) echo "    1 Tue Dec  1 09:00:00 2026 /Applications/Warp.app/Contents/MacOS/stable" ;;
  1) echo "    0 Tue Dec  1 08:00:00 2026 /sbin/launchd" ;;
  *) echo "  200 Tue Dec  1 10:00:02 2026 bash -c hook" ;;
esac
STUB
chmod +x "$work/bin/ps"
export PS_STUB_LOG="$work/ps.log"
# Its own folder, so no record above is old enough for the gone sweep to ask `ps` for more.
check walk-asks-ps-per-process 'exit=0|200|"2026-12-01T10:00:01.000Z"|400|"2026-12-01T09:00:00.000Z"|4|no' \
  "$(printf '%s' "$(start_payload w-ps)" | AGENT_MENU_DIR="$work/menu-ps" PATH="$work/bin:$PATH" TZ=UTC bash "$record" claude; echo "exit=$?")|$(chats="$work/menu-ps/open-chats" field w-ps chat_pid)|$(chats="$work/menu-ps/open-chats" field w-ps chat_start)|$(chats="$work/menu-ps/open-chats" field w-ps warp_pid)|$(chats="$work/menu-ps/open-chats" field w-ps warp_start)|$(wc -l < "$PS_STUB_LOG" | tr -d ' ')|$(grep -qx 1 "$PS_STUB_LOG" && echo yes || echo no)"

# --- 10. The gone sweep after a SessionStart: the records of the same Warp whose chat is gone
# are marked (end now, end_reason gone), from one `ps -A` table, asked for only when such a
# record exists. A chat alive by its command line, one inside the 60 s grace and one from an
# earlier Warp are left alone; with an injected ancestry, or when `ps -A` fails, nothing is
# swept. Its own folder, so the records above stay out of it.
sweep_dir="$work/sweep-menu"
mkdir -p "$sweep_dir/open-chats"
fixture() { # fixture <id> <harness> <chat pid> <start> <last start> <warp pid> <warp start>
  printf '{\n  "version": 1,\n  "session_id": "%s",\n  "harness": "%s",\n  "folder": "/work/%s",\n  "entry": "%s",\n  "mode": null,\n  "first_start": "%s",\n  "last_start": "%s",\n  "last_start_source": "startup",\n  "chat_pid": %s,\n  "chat_start": "%s",\n  "warp_pid": %s,\n  "warp_start": "%s",\n  "end": null,\n  "end_reason": null\n}\n' \
    "$1" "$2" "$1" "$2" "$4" "$5" "$3" "$4" "$6" "$7" > "$sweep_dir/open-chats/$1.json"
  cp "$sweep_dir/open-chats/$1.json" "$work/before-$1"
}
# hook_changed <id>...: the ids whose record differs from the copy fixture saved, comma-joined.
hook_changed() { local id out=""; for id in "$@"; do cmp -s "$sweep_dir/open-chats/$id.json" "$work/before-$id" || out="$out,$id"; done; printf '%s' "${out#,}"; }
fresh="$(. "$here/../scripts/restore-due.sh"; rd_now_ms; rd_ms_iso $((REPLY - 10000)); printf '%s' "$REPLY")"
sweep_fixtures() { # sweep_fixtures <warp pid> <warp start> <day>
  fixture h-dead claude 700 "$3T09:10:00.000Z" "$3T09:10:00.000Z" "$1" "$2"
  fixture h-cx codex 701 "$3T09:11:00.000Z" "$3T09:11:00.000Z" "$1" "$2"
  fixture h-grace claude 702 "$3T09:12:00.000Z" "$fresh" "$1" "$2"
  fixture h-old claude 703 2026-11-29T09:10:00.000Z 2026-11-29T09:10:00.000Z 1000 2026-11-29T09:00:00.000Z
}
sweep_fixtures 410 2026-11-30T09:00:00.250Z 2026-11-30
hook_table="$(ancestry table-sweep "90${TAB}100${TAB}bash${TAB}2026-11-30T10:00:03.000Z${TAB}" "100${TAB}200${TAB}bash${TAB}2026-11-30T10:00:02.000Z${TAB}" \
  "200${TAB}300${TAB}claude${TAB}2026-11-30T10:00:01.500Z${TAB}claude" "300${TAB}410${TAB}zsh${TAB}2026-11-30T10:00:01.000Z${TAB}-zsh" \
  "410${TAB}1${TAB}warp-terminal${TAB}2026-11-30T09:00:00.250Z${TAB}" "7100${TAB}410${TAB}codex${TAB}2026-11-30T09:30:00.000Z${TAB}codex resume --no-daemon h-cx" \
  "1${TAB}0${TAB}launchd${TAB}${TAB}")"
hook_ancestry="$(ancestry ancestry-sweep "100${TAB}bash${TAB}2026-11-30T10:00:02.000Z${TAB}" "200${TAB}claude${TAB}2026-11-30T10:00:01.500Z${TAB}" \
  "300${TAB}zsh${TAB}2026-11-30T10:00:01.000Z${TAB}" "410${TAB}warp-terminal${TAB}2026-11-30T09:00:00.250Z${TAB}")"
check hook-sweep-needs-the-table "exit=0|yes|" \
  "$(AGENT_MENU_DIR="$sweep_dir" run "$(start_payload h-new1)" claude "$hook_ancestry")|$([ -f "$sweep_dir/open-chats/h-new1.json" ] && echo yes || echo no)|$(hook_changed h-dead h-cx h-grace h-old)"
sweep_log="$work/sweep-record.log"
out="$(AGENT_MENU_DIR="$sweep_dir" AGENT_MENU_RECORD_LOG="$sweep_log" run_walk "$(start_payload h-new2)" "$hook_table")"
dead="$sweep_dir/open-chats/h-dead.json"
check hook-sweep-marks-dead "exit=0|h-dead|yes|same|yes" \
  "$out|$(hook_changed h-dead h-cx h-grace h-old)|$(grep -Eq '"end": "[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z",' "$dead" && grep -q '"end_reason": "gone"' "$dead" && echo yes || echo no)|$(sed -e 's/"end": "[^"]*"/"end": null/' -e 's/"end_reason": "gone"/"end_reason": null/' "$dead" | cmp -s - "$work/before-h-dead" && echo same || echo differs)|$(grep -q 'SessionStart h-new2 recorded.*; marked gone: h-dead' "$sweep_log" && echo yes || echo no)"
check hook-sweep-own-record-written "200|410|null" "$(chats="$sweep_dir/open-chats" field h-new2 chat_pid)|$(chats="$sweep_dir/open-chats" field h-new2 warp_pid)|$(chats="$sweep_dir/open-chats" field h-new2 end)"
# The live path: the walk asks `ps` per process, the sweep asks `ps -A` once. A stub that fails
# on -A marks nothing; one that answers it (lstart dates, as ps prints them) marks the dead
# chat and finds the Codex chat alive by its command line.
rm -f "$sweep_dir/open-chats/"*.json
sweep_fixtures 400 2026-11-30T09:00:00.000Z 2026-11-30
mkdir -p "$work/bin-sweep"
cat > "$work/bin-sweep/ps" <<'STUB'
#!/usr/bin/env bash
pid=""; all=0; while [ $# -gt 0 ]; do [ "$1" = -p ] && pid="$2"; [ "$1" = -A ] && all=1; shift; done
if [ "$all" = 1 ]; then
  echo A >> "$PS_STUB_LOG"
  [ "$PS_STUB_ALL" = fail ] && exit 1
  echo "  100   200 Mon Nov 30 10:00:02 2026 bash -c hook"
  echo "  200   300 Mon Nov 30 10:00:01 2026 /usr/local/bin/claude --resume"
  echo "  300   400 Mon Nov 30 10:00:00 2026 -zsh"
  echo "  400     1 Mon Nov 30 09:00:00 2026 /Applications/Warp.app/Contents/MacOS/stable"
  echo " 7100   400 Mon Nov 30 09:30:00 2026 /opt/codex/bin/codex resume --no-daemon h-cx"
  exit 0
fi
printf '%s\n' "$pid" >> "$PS_STUB_LOG"
case "$pid" in
  200) echo "  300 Mon Nov 30 10:00:01 2026 /usr/local/bin/claude --resume" ;;
  300) echo "  400 Mon Nov 30 10:00:00 2026 -zsh" ;;
  400) echo "    1 Mon Nov 30 09:00:00 2026 /Applications/Warp.app/Contents/MacOS/stable" ;;
  *) echo "  200 Mon Nov 30 10:00:02 2026 bash -c hook" ;;
esac
STUB
chmod +x "$work/bin-sweep/ps"
run_stub() { # run_stub <id> <fail|table>: a SessionStart with the stub `ps`; its exit code, then the -A asks
  : > "$PS_STUB_LOG"
  printf '%s' "$(start_payload "$1")" | AGENT_MENU_DIR="$sweep_dir" PS_STUB_ALL="$2" PATH="$work/bin-sweep:$PATH" TZ=UTC bash "$record" claude
  printf 'exit=%s|%s' "$?" "$(grep -c '^A$' "$PS_STUB_LOG")"
}
check hook-sweep-ps-fails-marks-nothing "exit=0|1|yes|" \
  "$(run_stub h-ps1 fail)|$([ -f "$sweep_dir/open-chats/h-ps1.json" ] && echo yes || echo no)|$(hook_changed h-dead h-cx h-grace h-old)"
check hook-sweep-ps-table "exit=0|1|h-dead" "$(run_stub h-ps2 table)|$(hook_changed h-dead h-cx h-grace h-old)"

if [ "$failures" -gt 0 ]; then echo "$failures FAILURE(S)"; exit 1; fi
echo "All $total cases passed."
