#!/usr/bin/env bash
# Tests for the chats skill's script on macOS and Linux (chats.sh; also runs under Git Bash on
# Windows): list (open and due chats, titles, this chat, outside Warp, the first-restore limit,
# no record), restore (the due chats in new tabs, one chat by id, refusals, --dry-run, the
# CLAUDE* and ANTHROPIC* strip) and open (project names and paths, a missing folder, the
# caller's harness, entry and mode, the prompt, a chat already open there and --anyway, the
# Warp guard), against fixture records, a fake process table and a stub link opener.
#
# Everything runs in a temp folder: AGENT_MENU_DIR, WARP_TAB_CONFIGS_DIR, CLAUDE_CONFIG_DIR and
# HOME point into it, AGENT_MENU_ANCESTRY and AGENT_MENU_PROCESS_SNAPSHOT stand in for the
# process table, and AGENT_MENU_OPEN_LINK records each link instead of opening Warp. No real
# record, config, tab config or Warp tab is touched. The script runs as its own process.
#   bash test-chats.sh
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
chats="$here/../scripts/chats.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" AGENT_MENU_DIR="$work/menu" WARP_TAB_CONFIGS_DIR="$work/tab_configs" CLAUDE_CONFIG_DIR="$work/claude"
unset AGENT_MENU_TEMP_DIR AGENT_MENU_REFRESHED CLAUDE_CODE_CHILD_SESSION ANTHROPIC_FIXTURE_VALUE AGENT_MENU_ENTRY AGENT_MENU_MODE XDG_CONFIG_HOME \
  AI_AGENT CLAUDECODE CODEX_THREAD_ID
menu="$AGENT_MENU_DIR"; oc="$menu/open-chats"; store="$CLAUDE_CONFIG_DIR/projects"; alt_store="$work/alt-store"
anc="$work/ancestry.tsv"; snap="$work/snapshot.tsv"; links="$work/links.log"; plog="$work/probe.log"
mkdir -p "$HOME" "$oc" "$WARP_TAB_CONFIGS_DIR"

total=0; failures=0
check() { # check <name> <expected> <actual>
  total=$((total + 1))
  if [ "$2" = "$3" ]; then echo "PASS  $1"
  else failures=$((failures + 1)); echo "FAIL  $1"; echo "      expected: <$2>"; echo "      got:      <$3>"; fi
}
nlines() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }
joined() { ls -A "$1" 2>/dev/null | paste -sd, -; }
jesc() { local s="${1//\\/\\\\}"; printf '%s' "${s//\"/\\\"}"; }
rt() { printf '2026-11-20T%sZ' "$1"; }
# run_chats <args>...: OUT, ERR and CODE from chats.sh run as its own process.
run_chats() {
  bash "$chats" "$@" > "$work/out" 2> "$work/err"; CODE=$?
  OUT="$(cat "$work/out")"; ERR="$(cat "$work/err")"
}
clear_run() { rm -f "$links" "$plog" "$WARP_TAB_CONFIGS_DIR"/agent-menu-reopen-* "$WARP_TAB_CONFIGS_DIR"/chats-open*; }
records() { local f; for f in "$1"/*.json; do [ -f "$f" ] && { printf '%s=' "${f##*/}"; cat "$f"; }; done; }

# The probe stands in for the agent: its folder, the two markers and its arguments.
printf '%s\n' '#!/usr/bin/env bash' 'log="$1"; shift' \
  'printf "%s|%s|%s|%s\n" "$PWD" "${AGENT_MENU_ENTRY:-}" "${AGENT_MENU_MODE:-}" "$*" >> "$log"' > "$work/probe.sh"
# The stub opener: the link, whether its config exists, any CLAUDE* or ANTHROPIC* variable it
# can see, and one other variable that must get through.
printf '%s\n' '#!/usr/bin/env bash' 'cfg="$WARP_TAB_CONFIGS_DIR/${1#warp://tab_config/}.toml"' \
  'leak="$(env | awk -F= '"'"'/^(CLAUDE|ANTHROPIC)/ { printf "%s%s", (n++ ? "," : ""), $1 }'"'"')"' \
  'printf "%s|%s|%s|%s\n" "$1" "$([ -f "$cfg" ] && echo yes || echo no)" "$leak" "${CHATS_TEST_KEEP:-}" >> "$CHATS_TEST_LINK_LOG"' > "$work/opener.sh"
chmod +x "$work/probe.sh" "$work/opener.sh"
export AGENT_MENU_ANCESTRY="$anc" AGENT_MENU_PROCESS_SNAPSHOT="$snap" AGENT_MENU_OPEN_LINK="$work/opener.sh" \
  CHATS_TEST_LINK_LOG="$links" CHATS_TEST_KEEP=kept

# --- The fixture: three Warp instances (W0 older, W1 closed last, W2 running now) and this
# script's own ancestry.
w0s="$(rt 06:00:00.125)"; w1s="$(rt 08:00:00.250)"; w2s="$(rt 10:00:00.500)"
set_ancestry() { # set_ancestry [<warp pid> <warp start>]: this script's parents upward
  { printf '8100\tbash\t%s\n7105\tclaude\t%s\n8000\tzsh\t%s\n' "$(rt 10:30:00.000)" "$(rt 10:20:00.000)" "$(rt 10:19:00.000)"
    [ -z "${1:-}" ] || printf '%s\twarp\t%s\n' "$1" "$2"
    printf '1\tinit\t%s\n' "$(rt 05:00:00.000)"; } > "$anc"
}
# The live processes besides the ancestry: c-open's chat (its record has whole seconds),
# d-alive's chat (in another Warp), s-new's chat (started as a resume of s-old, then /clear),
# and a later process that got d-gone's pid back. Then chats reopened after the restart whose
# records were not updated, found by their command lines (r-claude, r-codex, r-short), and two
# command lines that resume nothing listed: a longer id that starts with d-a, and k-codex's id
# before `resume`.
{ printf '7101\t8002\t%s\n7102\t8003\t%s\n7106\t8004\t%s\tclaude --resume s-old\n7107\t8005\t%s\n' \
    "$(rt 10:05:00.400)" "$(rt 08:30:00.000)" "$(rt 10:12:00.000)" "$(rt 11:00:00.000)"
  printf '7110\t8006\t%s\tnode /opt/claude/cli.js --resume r-claude\n' "$(rt 10:40:00.000)"
  printf '7111\t8007\t%s\tcodex resume --yolo r-codex\n' "$(rt 10:40:01.500)"
  printf '7112\t8008\t%s\tclaude -r r-short\n' "$(rt 10:40:03.000)"
  printf '7113\t8009\t%s\tclaude --resume d-a-copy\n' "$(rt 10:41:00.000)"
  printf '7114\t8010\t%s\tcodex k-codex resume --last\n' "$(rt 10:42:00.000)"; } > "$snap"
rchat=6000
# rec <dir> <id> <folder> <first> <warp pid> <warp start> [key=value...]: one record; keys
# harness, entry, mode, end, chat_pid, chat_start, last_start override the defaults.
rec() {
  local dir="$1" id="$2" folder="$3" first="$4" wpid="$5" wstart="$6" kv harness=claude entry=claude mode=null end=null reason=null cpid cstart last
  shift 6
  rchat=$((rchat + 1)); cpid=$rchat; cstart="$first"; last="$first"
  for kv in "$@"; do
    case "$kv" in
      harness=*) harness="${kv#*=}" ;; entry=*) entry="${kv#*=}" ;; mode=*) mode="\"${kv#*=}\"" ;;
      end=*) end="\"${kv#*=}\""; reason='"other"' ;; chat_pid=*) cpid="${kv#*=}" ;; chat_start=*) cstart="${kv#*=}" ;;
      last_start=*) last="${kv#*=}" ;;
    esac
  done
  mkdir -p "$dir"
  printf '{\n  "version": 1,\n  "session_id": "%s",\n  "harness": "%s",\n  "folder": "%s",\n  "entry": "%s",\n  "mode": %s,\n  "first_start": "%s",\n  "last_start": "%s",\n  "last_start_source": "startup",\n  "chat_pid": %s,\n  "chat_start": "%s",\n  "warp_pid": %s,\n  "warp_start": "%s",\n  "end": %s,\n  "end_reason": %s\n}\n' \
    "$id" "$harness" "$(jesc "$folder")" "$entry" "$mode" "$first" "$last" "$cpid" "$cstart" "$wpid" "$wstart" "$end" "$reason" > "$dir/$id.json"
}
# transcript <store> <folder> <id> <first message> [<tail line>]
transcript() {
  local d="$1/${2//[^A-Za-z0-9]/-}"
  mkdir -p "$d"
  { printf '{"parentUuid":null,"type":"user","message":{"role":"user","content":"%s"},"cwd":"%s","sessionId":"%s"}\n' "$(jesc "$4")" "$(jesc "$2")" "$3"
    printf '{"parentUuid":"u1","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"ok"}]},"cwd":"%s","sessionId":"%s"}\n' "$(jesc "$2")" "$3"
    [ -z "${5:-}" ] || printf '%s\n' "$5"; } > "$d/$3.jsonl"
}
toml_value() { sed -n "s/^$2 = \[\{0,1\}\"\(.*\)\"\]\{0,1\}\$/\1/p" "$1" | sed 's/\\\(.\)/\1/g'; }
shell_quote() { local q="'\\''"; printf "'%s'" "${1//\'/$q}"; }

fa="$work/work/a folder"; fb="$work/work/it's b"; fc="$work/work/c"; fo="$work/work/open"; fg="$work/work/gone"
# Folders with no chat in them, for open: a project by name, and one by its path.
fn="$work/work/fresh"; fq="$work/work/it's new"
mkdir -p "$fa" "$fb" "$fc" "$fo" "$fn" "$fq"
p="'$work/probe.sh' '$plog'"
{
  echo "projects_root: $work/work"
  echo "claude:"; echo "  args: --fixture-flag"; echo "  new: claude {args}"; echo "  resume: $p claude {args} --resume"
  echo "claude-alt:"; echo "  new: alt-launcher"; echo "  resume: $p alt-launcher --resume"
  echo "  mode: default"; echo "  mode: alt.example/v1"; echo "  alt.example/v1.resume: $p alt-mode-launcher {args} --resume"
  echo "  alt.example/v1.new: alt-mode-launcher {args}"
  echo "  alt.example/v1.sessions: $alt_store"
  echo "codex:"; echo "  resume: $p codex resume {args}"
} > "$menu/agents.yaml"
printf '1000\t%s\n' "$w1s" > "$menu/restore-state.txt"

# The Warp that closed last (W1): a quit ended d-a and d-b together; x-closed was closed with its
# X before; d-alive and d-gone have no end. d-alive's process still runs (in another Warp);
# d-gone's pid belongs to a later process, and its folder is gone. Codex records are judged apart
# from the quit: k-codex has no end, so it is due; k-exited ended inside Codex (for example with
# /exit), so it stays closed.
rec "$oc" d-a "$fa" "$(rt 08:10:00.000)" 1000 "$w1s" end="$(rt 09:00:00.000)"
rec "$oc" d-b "$fb" "$(rt 08:20:00.000)" 1000 "$w1s" entry=claude-alt mode=alt.example/v1 end="$(rt 09:00:00.100)"
rec "$oc" k-codex "$fc" "$(rt 08:25:00.000)" 1000 "$w1s" harness=codex entry=codex
rec "$oc" k-exited "$fc" "$(rt 08:15:00.000)" 1000 "$w1s" harness=codex entry=codex end="$(rt 08:50:00.000)"
rec "$oc" x-closed "$fc" "$(rt 08:05:00.000)" 1000 "$w1s" end="$(rt 08:40:00.000)"
rec "$oc" d-alive "$fa" "$(rt 08:30:00.000)" 1000 "$w1s" chat_pid=7102
rec "$oc" d-gone "$fg" "$(rt 08:35:00.000)" 1000 "$w1s" chat_pid=7107
# Chats the quit cut that are running again: reopened, but their records still show the old
# process (r-claude and r-short ended with the quit; r-codex has no end).
rec "$oc" r-claude "$fa" "$(rt 08:40:00.000)" 1000 "$w1s" end="$(rt 09:00:00.080)"
rec "$oc" r-short "$fb" "$(rt 08:42:00.000)" 1000 "$w1s" end="$(rt 09:00:00.090)"
rec "$oc" r-codex "$fc" "$(rt 08:45:00.000)" 1000 "$w1s" harness=codex entry=codex
# The running Warp (W2): c-open in another tab, c-self is the chat this script runs under (in
# the ancestry, not in the snapshot), c-ended closed in this Warp, and one tab that ran s-old
# then s-new after a /clear.
rec "$oc" c-open "$fo" "$(rt 10:05:00.000)" 2000 "$w2s" chat_pid=7101
rec "$oc" c-self "$fo" "$(rt 10:20:00.000)" 2000 "$w2s" chat_pid=7105
rec "$oc" c-ended "$fo" "$(rt 10:10:00.000)" 2000 "$w2s" end="$(rt 10:15:00.000)"
rec "$oc" s-old "$fa" "$(rt 10:12:00.000)" 2000 "$w2s" chat_pid=7106
rec "$oc" s-new "$fa" "$(rt 10:12:00.000)" 2000 "$w2s" chat_pid=7106 last_start="$(rt 10:25:00.000)"
transcript "$store" "$fo" c-open 'first message of c-open' '{"type":"ai-title","aiTitle":"Fix the login redirect"}'
transcript "$store" "$fo" c-self 'first message of c-self' '{"type":"last-prompt","lastPrompt":"Build the chats skill","sessionId":"c-self"}'
transcript "$store" "$fa" s-new 'first message of s-new' '{"type":"ai-title","aiTitle":"Second session in one tab"}'
transcript "$store" "$fa" d-a 'Draft the release notes'
transcript "$alt_store" "$fb" d-b 'On the other account'
transcript "$store" "$fc" x-closed 'A chat closed with its X'
transcript "$store" "$fa" r-claude 'Resumed after the restart'
transcript "$store" "$fb" r-short 'Resumed with the short flag'

# --- 1. list
set_ancestry 2000 "$w2s"
run_chats list
open_lines="open	claude	d-alive	$fa	(no transcript)
open	claude	r-claude	$fa	(record not updated) Resumed after the restart
open	claude	r-short	$fb	(record not updated) Resumed with the short flag
open	codex	r-codex	$fc	(record not updated) (no title)
open	claude	c-open	$fo	Fix the login redirect
open	claude	s-new	$fa	Second session in one tab
open	claude	c-self	$fo	(this chat) Build the chats skill"
want="$open_lines
due	claude	d-a	$fa	Draft the release notes
due	claude	d-b	$fb	On the other account
due	codex	k-codex	$fc	(no title)
due	claude	d-gone	$fg	(no transcript)"
check list-open-and-due "$want|0|" "$OUT|$CODE|$ERR"
before="$(records "$oc")"
check list-changes-nothing "yes|" "$([ "$before" = "$(records "$oc")" ] && echo yes || echo no)|$(joined "$WARP_TAB_CONFIGS_DIR")"
# Outside a Warp tab nothing is due; open chats are still listed.
set_ancestry
run_chats list
check list-outside-warp "$open_lines|0|yes" "$OUT|$CODE|$(case "$ERR" in *'not running in a Warp tab'*) echo yes ;; *) echo no ;; esac)"
set_ancestry 2000 "$w2s"
# Run from inside a reopened chat whose record was not updated: it is this chat.
printf '8100\tbash\t%s\n7110\tnode\t%s\n8006\tzsh\t%s\n2000\twarp\t%s\n1\tinit\t%s\n' \
  "$(rt 10:45:00.000)" "$(rt 10:40:00.000)" "$(rt 10:39:00.000)" "$w2s" "$(rt 05:00:00.000)" > "$anc"
run_chats list
check list-resumed-this-chat "open	claude	r-claude	$fa	(this chat) (record not updated) Resumed after the restart" "$(printf '%s\n' "$OUT" | grep 'r-claude')"
set_ancestry 2000 "$w2s"
# The first restore's limit: with no restore-state.txt only the Warp that closed last has due
# chats; once a restore has run, older ones count too.
export AGENT_MENU_DIR="$work/latest"
rec "$AGENT_MENU_DIR/open-chats" o-1 "$fa" "$(rt 06:10:00.000)" 900 "$w0s" end="$(rt 07:00:00.000)"
rec "$AGENT_MENU_DIR/open-chats" p-1 "$fb" "$(rt 08:10:00.000)" 1000 "$w1s" end="$(rt 09:00:00.000)"
run_chats list
check list-first-restore-latest-only "due	claude	p-1	$fb	(no transcript)" "$OUT"
printf '1000\t%s\n' "$w1s" > "$AGENT_MENU_DIR/restore-state.txt"
run_chats list
check list-after-a-restore-all-due "due	claude	o-1	$fa	(no transcript)
due	claude	p-1	$fb	(no transcript)" "$OUT"
# No record at all: nothing listed, a note, exit 0.
export AGENT_MENU_DIR="$work/empty"
run_chats list
check list-no-record "|0|yes|yes" "$OUT|$CODE|$(case "$ERR" in *'no open-chat record yet'*) echo yes ;; *) echo no ;; esac)|$(case "$ERR" in *'no open or due chats'*) echo yes ;; *) echo no ;; esac)"
export AGENT_MENU_DIR="$menu"

# --- 2. restore --dry-run: the plan, and nothing changes.
line_a="'$work/probe.sh' '$plog' claude --fixture-flag --resume d-a"
line_b="'$work/probe.sh' '$plog' alt-mode-launcher --resume d-b"
line_k="'$work/probe.sh' '$plog' codex resume k-codex"
clear_run
before="$(records "$oc")"
run_chats restore --dry-run
check restore-dry-run-plan "chats: not reopening chat d-alive: it is open now
chats: not reopening chat r-claude: it is open now
chats: not reopening chat r-short: it is open now
chats: not reopening chat r-codex: it is open now
chats: not reopening chat d-gone: its folder $fg no longer exists
chats: would reopen chat d-a in a new tab, in $fa: $line_a
chats: would reopen chat d-b in a new tab, in $fb: $line_b
chats: would reopen chat k-codex in a new tab, in $fc: $line_k|0" "$OUT|$CODE"
check restore-dry-run-changes-nothing "yes|0|" "$([ "$before" = "$(records "$oc")" ] && echo yes || echo no)|$(nlines "$links")|$(joined "$WARP_TAB_CONFIGS_DIR")"

# --- 3. restore: every due chat that is not open, in new tabs, in the order first opened.
clear_run
rm -rf "$work/oc-saved"; cp -R "$oc" "$work/oc-saved"
export CLAUDE_CODE_CHILD_SESSION=1 ANTHROPIC_FIXTURE_VALUE=x
started=$SECONDS
run_chats restore
elapsed=$((SECONDS - started))
unset CLAUDE_CODE_CHILD_SESSION ANTHROPIC_FIXTURE_VALUE
check restore-report "chats: not reopening chat d-alive: it is open now
chats: not reopening chat r-claude: it is open now
chats: not reopening chat r-short: it is open now
chats: not reopening chat r-codex: it is open now
chats: not reopening chat d-gone: its folder $fg no longer exists
chats: reopened chat d-a in a new tab, in $fa
chats: reopened chat d-b in a new tab, in $fb
chats: reopened chat k-codex in a new tab, in $fc|0|" "$OUT|$CODE|$ERR"
check restore-links-in-order-stripped "warp://tab_config/agent-menu-reopen-d-a|yes||kept
warp://tab_config/agent-menu-reopen-d-b|yes||kept
warp://tab_config/agent-menu-reopen-k-codex|yes||kept" "$(cat "$links")"
check restore-links-apart "yes" "$([ "$elapsed" -ge 2 ] && echo yes || echo no)"
# Each chat reopened is stamped with this Warp (W2), last started now by `reopen`, its end
# cleared, as the menu's restore does; nothing is pruned and no other record changes.
rfield() { sed -n "s/^  \"$2\": \(.*\)\$/\1/p" "$oc/$1.json" | sed 's/,$//'; }
check restore-stamps-reopened "d-a:2000:\"$w2s\":\"reopen\":null:null|d-b:2000:\"$w2s\":\"reopen\":null:null|k-codex:2000:\"$w2s\":\"reopen\":null:null|yes" \
  "$(for n in d-a d-b k-codex; do printf '%s:%s:%s:%s:%s:%s|' "$n" "$(rfield $n warp_pid)" "$(rfield $n warp_start)" "$(rfield $n last_start_source)" "$(rfield $n end)" "$(rfield $n end_reason)"; done)$([[ "$(rfield k-codex last_start)" > "$(rfield k-codex first_start)" ]] && echo yes || echo no)"
check restore-no-prune-others-unchanged "" \
  "$(for f in "$work/oc-saved"/*.json; do n="${f##*/}"; case "$n" in d-a.json|d-b.json|k-codex.json) continue ;; esac; cmp -s "$f" "$oc/$n" || printf '%s,' "$n"; done; [ "$(ls "$oc" | wc -l)" = "$(ls "$work/oc-saved" | wc -l)" ] || printf 'count')"
# The fixtures as they were, for the cases below.
rm -rf "$oc"; cp -R "$work/oc-saved" "$oc"
check restore-no-state-or-lock "1000	$w1s|" "$(cat "$menu/restore-state.txt")|$(cd "$menu" && ls restore-*.lock 2>/dev/null)"
check restore-tab-configs-written "agent-menu-reopen-d-a.toml,agent-menu-reopen-d-b.toml,agent-menu-reopen-k-codex.toml" "$(joined "$WARP_TAB_CONFIGS_DIR")"
cfg_b="$WARP_TAB_CONFIGS_DIR/agent-menu-reopen-d-b.toml"
cmd_b="$(toml_value "$cfg_b" commands)"
check restore-config-command "rm -f -- $(shell_quote "$cfg_b"); cd -- $(shell_quote "$fb") && export AGENT_MENU_ENTRY='claude-alt' AGENT_MENU_MODE='alt.example/v1' && $line_b; unset AGENT_MENU_ENTRY AGENT_MENU_MODE" "$cmd_b"
check restore-config-fields "it's b|$fb|# Warp tab config written by the chats skill: it reopens one chat and deletes itself." "$(toml_value "$cfg_b" name)|$(toml_value "$cfg_b" directory)|$(head -n 1 "$cfg_b")"
# Each config's command, run as a Warp tab runs it, against the probe.
for n in d-a d-b k-codex; do ( eval "$(toml_value "$WARP_TAB_CONFIGS_DIR/agent-menu-reopen-$n.toml" commands)" ); done
check restore-configs-run "$fa|claude||claude --fixture-flag --resume d-a
$fb|claude-alt|alt.example/v1|alt-mode-launcher --resume d-b
$fc|codex||codex resume k-codex" "$(cat "$plog")"
check restore-configs-gone-after-run "" "$(joined "$WARP_TAB_CONFIGS_DIR")"

# --- 4. restore <id>: any record, a closed one too; refusals for an open chat, this chat, an
# unknown id, a gone folder, and outside Warp.
clear_run
run_chats restore x-closed
check restore-id-closed-chat "0|warp://tab_config/agent-menu-reopen-x-closed|yes||kept|chats: reopened chat x-closed in a new tab, in $fc" "$CODE|$(cat "$links")|$OUT"
clear_run
run_chats restore c-ended
check restore-id-ended-in-this-warp "0|1" "$CODE|$(nlines "$links")"
clear_run
run_chats restore c-open
check restore-id-refuses-open "1|chats: not reopening chat c-open: it is open now in another tab, and a second copy would write to the same transcript|0" "$CODE|$ERR|$(nlines "$links")"
run_chats restore c-self
check restore-id-refuses-this-chat "1|chats: not reopening chat c-self: it is this chat, and a second copy would write to the same transcript|0" "$CODE|$ERR|$(nlines "$links")"
run_chats restore d-alive
check restore-id-refuses-open-elsewhere "1|0" "$CODE|$(nlines "$links")"
run_chats restore r-codex
check restore-id-refuses-resumed "1|chats: not reopening chat r-codex: it is open now in another tab, and a second copy would write to the same transcript|0" "$CODE|$ERR|$(nlines "$links")"
run_chats restore no-such-chat
check restore-id-unknown "1|chats: the open-chat record has no chat no-such-chat ($oc)" "$CODE|$ERR"
run_chats restore d-gone
check restore-id-folder-gone "1|chats: not reopening chat d-gone: its folder $fg no longer exists|0" "$CODE|$ERR|$(nlines "$links")"
run_chats restore x-closed --allow-new-window --dry-run
check restore-id-allow-new-window-accepted "0|chats: would reopen chat x-closed in a new tab, in $fc: '$work/probe.sh' '$plog' claude --fixture-flag --resume x-closed" "$CODE|$OUT"
set_ancestry
run_chats restore
check restore-outside-warp "1|chats: not running in a Warp tab: restore opens its tabs in the Warp this runs in|0" "$CODE|$ERR|$(nlines "$links")"
set_ancestry 2000 "$w2s"

# --- 5. Nothing due, and the command line.
export AGENT_MENU_DIR="$work/nothing-due"
printf '1000\t%s\n' "$w1s" | { mkdir -p "$AGENT_MENU_DIR"; cat > "$AGENT_MENU_DIR/restore-state.txt"; }
rec "$AGENT_MENU_DIR/open-chats" n-running "$fa" "$(rt 10:05:00.000)" 2000 "$w2s"
clear_run
run_chats restore
check restore-nothing-due "0|chats: no chats are due back|0" "$CODE|$OUT|$(nlines "$links")"
export AGENT_MENU_DIR="$menu"
run_chats help
check cli-help "0|usage: chats.sh list" "$CODE|${OUT%%$'\n'*}"
run_chats
check cli-no-command "2|usage: chats.sh list" "$CODE|${ERR%%$'\n'*}"
run_chats frobnicate
check cli-unknown-command "2|chats: unknown command 'frobnicate'" "$CODE|${ERR%%$'\n'*}"
run_chats list extra
check cli-list-no-arguments "2" "$CODE"
run_chats restore a-1 b-2
check cli-restore-one-id "2" "$CODE"
run_chats restore --bogus
check cli-restore-unknown-option "2|chats: unknown option --bogus" "$CODE|${ERR%%$'\n'*}"
run_chats restore ../x
check cli-restore-bad-id "2|0" "$CODE|$(nlines "$links")"
run_chats restore -DryRun
check cli-restore-powershell-switch "0|yes|0" "$CODE|$(case "$OUT" in *'would reopen chat d-a'*) echo yes ;; *) echo no ;; esac)|$(nlines "$links")"

# --- 6. open: a new chat of the caller's harness, with its entry and mode, in a folder named by
# a path or a project name. Each tab config written is run as a Warp tab runs it, with functions
# standing in for the CLIs.
oprobe() { printf '%s|%s|%s|%s\n' "$PWD" "${AGENT_MENU_ENTRY:-}" "${AGENT_MENU_MODE:-}" "$*" >> "$plog"; }
claude() { oprobe claude "$@"; }
codex() { oprobe codex "$@"; }
alt-launcher() { oprobe alt-launcher "$@"; }
alt-mode-launcher() { oprobe alt-mode-launcher "$@"; }
open_cfg="$WARP_TAB_CONFIGS_DIR/chats-open.toml"
open_ok="warp://tab_config/chats-open|yes||kept"
# run_open_tab: runs the open tab's command (when its config was written); prints what the
# probe saw.
run_open_tab() {
  if [ ! -f "$open_cfg" ]; then echo '<no config>'; return 0; fi
  ( eval "$(toml_value "$open_cfg" commands)" )
  cat "$plog" 2>/dev/null
}
has() { case "$1" in *"$2"*) echo yes ;; *) echo no ;; esac; }
set_ancestry 2000 "$w2s"
export AGENT_MENU_DIR="$menu"

# By project name, with a prompt; the caller is c-self, a Claude Code chat with no entry in its
# environment, so the claude block's `new` line runs. Its CLAUDE* variables stay out of the link.
clear_run
export CLAUDE_CODE_CHILD_SESSION=1 ANTHROPIC_FIXTURE_VALUE=x
run_chats open fresh "it's \$5 & \"more\""
unset CLAUDE_CODE_CHILD_SESSION ANTHROPIC_FIXTURE_VALUE
check open-project-name "0|chats: opened a new claude chat in a new tab, in $fn|$open_ok" "$CODE|${OUT##*$'\n'}|$(cat "$links" 2>/dev/null)"
check open-launch-line-reported "yes" "$(has "$OUT" "chats: launch line [claude --fixture-flag] - from $menu/agents.yaml ('claude' block, 'new' line)")"
check open-prompt-and-default-entry "$fn|claude||claude --fixture-flag it's \$5 & \"more\"" "$(run_open_tab)"
check open-config-gone-after-run "" "$(ls "$WARP_TAB_CONFIGS_DIR" | grep chats-open)"
# A project name in another case, and no prompt.
clear_run
run_chats open FRESH
check open-project-name-any-case "0|$fn|claude||claude --fixture-flag" "$CODE|$(run_open_tab)"
# By path: spaces and an apostrophe; and a relative one from the current folder.
clear_run
run_chats open "$fq" 'say "hi"'
check open-path "0|chats: opened a new claude chat in a new tab, in $fq|$fq|claude||claude --fixture-flag say \"hi\"" "$CODE|${OUT##*$'\n'}|$(run_open_tab)"
clear_run
cd "$work/work" || exit 1
run_chats open "./it's new"
cd "$here" || exit 1
check open-relative-path "0|chats: opened a new claude chat in a new tab, in $fq" "$CODE|${OUT##*$'\n'}"
# A folder that does not exist, and a name that is no project.
clear_run
run_chats open "$work/work/no such folder"
check open-missing-folder "1|chats: not opening a chat: there is no folder $work/work/no such folder|0|<no config>" "$CODE|$ERR|$(nlines "$links")|$(run_open_tab)"
run_chats open fres
check open-unknown-project "1|yes|yes|0" "$CODE|$(has "$ERR" "no project is named 'fres' under the projects root $work/work")|$(has "$ERR" 'projects with that in their name: fresh')|$(nlines "$links")"

# The caller's entry and mode: the entry's `new` line (the mode's own), and the tab records both.
clear_run
export AGENT_MENU_ENTRY=claude-alt AGENT_MENU_MODE=alt.example/v1
run_chats open fresh go
unset AGENT_MENU_ENTRY AGENT_MENU_MODE
check open-entry-and-mode "0|$fn|claude-alt|alt.example/v1|alt-mode-launcher go" "$CODE|$(run_open_tab)"
clear_run
export AGENT_MENU_ENTRY=claude-alt
run_chats open fresh
unset AGENT_MENU_ENTRY
check open-entry-without-mode "0|$fn|claude-alt||alt-launcher" "$CODE|$(run_open_tab)"
clear_run
export AGENT_MENU_ENTRY=gone-entry
run_chats open fresh
unset AGENT_MENU_ENTRY
check open-entry-gone-falls-back "0|yes|$fn|claude||claude --fixture-flag" "$CODE|$(has "$ERR" "no 'gone-entry' block")|$(run_open_tab)"

# The harness of a caller the record does not have: Warp's AI_AGENT, else refused.
printf '8100\tbash\t%s\n7990\tcodex\t%s\n8020\tzsh\t%s\n2000\twarp\t%s\n1\tinit\t%s\n' \
  "$(rt 10:45:00.000)" "$(rt 10:44:00.000)" "$(rt 10:43:00.000)" "$w2s" "$(rt 05:00:00.000)" > "$anc"
clear_run
export AI_AGENT=codex
run_chats open fresh
unset AI_AGENT
check open-codex-harness "0|chats: opened a new codex chat in a new tab, in $fn|$fn|codex||codex" "$CODE|${OUT##*$'\n'}|$(run_open_tab)"
clear_run
run_chats open fresh
check open-harness-unknown "1|yes|0" "$CODE|$(has "$ERR" 'cannot tell whether this runs in Claude Code or Codex')|$(nlines "$links")"
# No agents.yaml: the harness's standing Warp tab config, as the Windows launcher reads it.
clear_run
printf '%s\n' 'name = "codex"' '[[panes]]' 'commands = ["codex --from-standing \"two words\""]' > "$WARP_TAB_CONFIGS_DIR/codex.toml"
export AGENT_MENU_DIR="$work/no-config" AI_AGENT=codex
run_chats open "$fn" go
export AGENT_MENU_DIR="$menu"; unset AI_AGENT
rm -f "$WARP_TAB_CONFIGS_DIR/codex.toml"
check open-standing-config-fallback "0|$fn|||codex --from-standing two words go" "$CODE|$(run_open_tab)"
set_ancestry 2000 "$w2s"

# A chat already open in the folder: its list line, the --anyway hint, exit 3, nothing opened.
clear_run
run_chats open c go
check open-already-open "3|open	codex	r-codex	$fc	(record not updated) (no title)|yes|0|<no config>" "$CODE|$OUT|$(has "$ERR" '--anyway')|$(nlines "$links")|$(run_open_tab)"
run_chats open "$fo/"
check open-already-open-this-chat "3|open	claude	c-open	$fo	Fix the login redirect
open	claude	c-self	$fo	(this chat) Build the chats skill|yes|0" "$CODE|$OUT|$(has "$ERR" '2 chats are open')|$(nlines "$links")"
run_chats open c go --anyway
check open-anyway "0|$open_ok|$fc|claude||claude --fixture-flag go" "$CODE|$(cat "$links" 2>/dev/null)|$(run_open_tab)"

# The Warp guard: outside a Warp tab; --allow-new-window is accepted (no link check here).
clear_run
set_ancestry
run_chats open fresh
check open-outside-warp "1|chats: not running in a Warp tab: open opens its tab in the Warp this runs in|0" "$CODE|$ERR|$(nlines "$links")"
set_ancestry 2000 "$w2s"
run_chats open fresh --allow-new-window
check open-allow-new-window-accepted "0|$open_ok" "$CODE|$(cat "$links" 2>/dev/null)"

# The command line.
clear_run
run_chats open
check cli-open-needs-folder "2" "$CODE"
run_chats open fresh one two
check cli-open-one-prompt "2|0" "$CODE|$(nlines "$links")"
run_chats open --bogus fresh
check cli-open-unknown-option "2|chats: unknown option --bogus" "$CODE|${ERR%%$'\n'*}"
run_chats open fresh '-v fails'
check cli-open-prompt-with-dash "0|$fn|claude||claude --fixture-flag -v fails" "$CODE|$(run_open_tab)"
clear_run

if [ "$failures" -gt 0 ]; then echo "$failures FAILURE(S)"; exit 1; fi
echo "All $total cases passed."
