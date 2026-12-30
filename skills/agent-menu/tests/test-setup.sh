#!/usr/bin/env bash
# Tests for what the agent-menu setup changes outside its own folder on macOS and Linux (also
# runs under Git Bash on Windows): the open-chat record's hooks in Claude Code's
# settings.json and in Codex's hooks.json or config.toml, and restore_session = false in
# Warp's settings.toml (setup.sh with user-settings.sh).
#
# Every case runs setup, or the editing functions it uses, against a temp folder: HOME,
# AGENT_MENU_DIR, CLAUDE_CONFIG_DIR, CODEX_HOME, WARP_SETTINGS_FILE and
# WARP_TAB_CONFIGS_DIR point into it, so no real settings file, tab config or Warp tab is
# touched. Covered: a first run (hooks and the Warp key added, exact text), a second run
# changing nothing (same bytes, same file, no duplicate, no new backup), --check, the hooks
# already installed by hand
# (slash direction and case ignored), a settings file with other settings and hooks (kept
# byte for byte), one event missing, an earlier setup's SessionStart timeout of 10 raised to
# 30 in place, a BOM with CRLF and tabs, a minified file, files that
# are not usable JSON, no Claude Code folder, each Warp case (true, false, missing key, no
# [general], a dotted key, CRLF, a comment, no file, an empty file), and Codex: no folder,
# no hooks.json, a hooks.json with other hooks, a config.toml with inline hooks (then the
# tables go there), each with a second run, hooks there by hand, one event there, the hooks
# in the other file, an event as a plain key, CRLF, the ACTION line asking the user to
# trust the hooks in /hooks, and an earlier setup's SessionStart timeout of 10 raised to 30
# in hooks.json, in config.toml (CRLF, trust tables kept) and in the other file, with an
# ACTION line asking to trust it again, and a higher one (60) left alone.
# --host tmux (only the menu and the config are written, --check says so, a later run follows
# the config's own line, an existing config is never rewritten) and --host warp (the default).
#   bash test-setup.sh
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
scripts="$here/../scripts"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home"
unset XDG_CONFIG_HOME XDG_DATA_HOME AGENT_MENU_REFRESHED CODEX_HOME
mkdir -p "$HOME"
# shellcheck source=../scripts/user-settings.sh
. "$scripts/user-settings.sh"

total=0; failures=0
check() { # check <name> <expected> <actual>
  total=$((total + 1))
  if [ "$2" = "$3" ]; then echo "PASS  $1"
  else failures=$((failures + 1)); echo "FAIL  $1"; echo "      expected: <$2>"; echo "      got:      <$3>"; fi
}
ok() { if "$@"; then echo yes; else echo no; fi; }
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
bytes() { if [ -f "$1" ]; then od -An -tx1 "$1" | tr -d ' \n'; else echo '<none>'; fi; }
inode() { ls -di "$1" | awk '{print $1}'; }

# use_case <name>: a fresh temp folder for one case, with the overrides pointing into it and
# Claude Code's folder and Warp's settings folder present (empty).
use_case() {
  local d="$work/$1"
  export AGENT_MENU_DIR="$d/menu" CLAUDE_CONFIG_DIR="$d/claude" CODEX_HOME="$d/codex" WARP_SETTINGS_FILE="$d/warp/settings.toml"
  export WARP_TAB_CONFIGS_DIR="$d/tab_configs"
  mkdir -p "$CLAUDE_CONFIG_DIR" "$d/warp"
  json="$CLAUDE_CONFIG_DIR/settings.json"; toml="$WARP_SETTINGS_FILE"; hook="$AGENT_MENU_DIR/restore-record.sh"
}
run_setup() { bash "$scripts/setup.sh" "$@" 2>&1; }
leftovers() { find "$CLAUDE_CONFIG_DIR" "$(dirname "$toml")" -name '*-agent-menu*' ! -name '*.bak-agent-menu' | wc -l | tr -d ' '; }
# fill <text>: REPLY = the text with {e} and {smile} (raw UTF-8), {esc} (the JSON escape
# backslash-u-00e9, kept escaped in the file) and {path} filled in.
e="$(printf '\303\251')"; smile="$(printf '\360\237\230\200')"; esc="$(printf '\\')u00e9"
fill() {
  local t="$1"
  t="${t//\{e\}/$e}"; t="${t//\{smile\}/$smile}"; t="${t//\{esc\}/$esc}"; t="${t//\{path\}/${hook:-}}"
  REPLY="$t"
}

warp_base='[appearance]
theme = "fixture"

[general]
default_session_mode = "tab_config"
default_tab_config_path = "/fixture/claude.toml"

[terminal.input]
honor_ps1 = true
'
warp_after='[appearance]
theme = "fixture"

[general]
default_session_mode = "tab_config"
default_tab_config_path = "/fixture/claude.toml"
restore_session = false

[terminal.input]
honor_ps1 = true
'

# The two groups setup writes into a file that has no hooks, at two spaces per level.
fresh_json='{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash",
            "args": [
              "{path}",
              "claude"
            ],
            "timeout": 30
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash",
            "args": [
              "{path}",
              "claude"
            ],
            "timeout": 5
          }
        ]
      }
    ]
  }
}
'

# --- 1. A first run on a machine with neither, then a second run.
use_case fresh
printf '%s' "$warp_base" > "$toml"
msg="$(run_setup --check)"
check check-changes-nothing "no yes yes" "$(ok test -e "$json") $(ok test "$(cat "$toml"; printf x)" = "${warp_base}x") $(ok has "$msg" 'check only')"
check check-reports "yes yes" "$(ok has "$msg" "would add the open-chat record's Claude Code hooks (SessionStart, SessionEnd) to $json") $(ok has "$msg" "would turn off Warp's own session restore (restore_session under [general]) in $toml")"

msg="$(run_setup)"
fill "$fresh_json"; check first-run-hooks-exact "${REPLY}x" "$(cat "$json" 2>/dev/null; printf x)"
check first-run-hook-script-installed yes "$(ok test -f "$hook")"
check first-run-no-backup-of-new-file no "$(ok test -e "$json.bak-agent-menu")"
check first-run-warp-off "${warp_after}x" "$(cat "$toml"; printf x)"
check first-run-warp-backup "${warp_base}x" "$(cat "$toml.bak-agent-menu" 2>/dev/null; printf x)"
check first-run-reports "yes yes yes" "$(ok has "$msg" "added the open-chat record's Claude Code hooks (SessionStart, SessionEnd) to $json") $(ok has "$msg" "turned off Warp's own session restore (restore_session under [general]) in $toml") $(ok has "$msg" "saved the previous $toml as $toml.bak-agent-menu")"
check first-run-no-temp-files 0 "$(leftovers)"

jb="$(bytes "$json")"; tb="$(bytes "$toml")"; bb="$(bytes "$toml.bak-agent-menu")"; ji="$(inode "$json")"; ti="$(inode "$toml")"
msg="$(run_setup)"
check rerun-same-bytes "$jb $tb" "$(bytes "$json") $(bytes "$toml")"
check rerun-not-rewritten "$ji $ti" "$(inode "$json") $(inode "$toml")"
check rerun-backups-kept "$bb no" "$(bytes "$toml.bak-agent-menu") $(ok test -e "$json.bak-agent-menu")"
check rerun-reports "yes yes no no" "$(ok has "$msg" "the open-chat record's Claude Code hooks (SessionStart, SessionEnd) are already in $json") $(ok has "$msg" "Warp's own session restore (restore_session under [general]) is already off in $toml") $(ok has "$msg" "setup: added") $(ok has "$msg" 'turned off')"
check rerun-no-duplicate 2 "$(grep -c -F "\"$hook\"" "$json")"
msg="$(run_setup --check)"
check rerun-check-reports-current "yes yes no" "$(ok has "$msg" 'are already in') $(ok has "$msg" 'is already off') $(ok has "$msg" would)"

# --- 2. The hooks as installed by hand: exec form, after other groups, one per line; the
# same path in another case and with doubled slashes counts as present.
use_case by-hand
printf '[general]\nrestore_session = false\n' > "$toml"
hand_json='{
  "env": {
    "GREETING": "h{e}llo {smile} {esc} \"q\" \\ x"
  },
  "permissions": {
    "allow": [
      "Bash(git status:*)"
    ]
  },
  "hooks": {
    "SessionStart": [
      {
        "matcher": "startup",
        "hooks": [
          {
            "type": "command",
            "command": "echo start"
          }
        ]
      },
      {"hooks":[{"type":"command","command":"bash","args":["{path}","claude"],"timeout":30}]}
    ],
    "SessionEnd": [
      {"hooks":[{"type":"command","command":"bash","args":["{path}","claude"],"timeout":5}]}
    ]
  },
  "nested": [[1, 2.50, -3e2], {"a": {"b": [true, false, null]}}]
}
'
fill "$hand_json"; printf '%s' "$REPLY" > "$json"
before="$(bytes "$json")"; tbefore="$(bytes "$toml")"
msg="$(run_setup)"
check by-hand-unchanged "$before no" "$(bytes "$json") $(ok test -e "$json.bak-agent-menu")"
check by-hand-reports-present yes "$(ok has "$msg" 'hooks (SessionStart, SessionEnd) are already in')"
check warp-already-false-unchanged "$tbefore no yes" "$(bytes "$toml") $(ok test -e "$toml.bak-agent-menu") $(ok has "$msg" 'is already off')"
other="$(printf '%s' "$hook" | tr '[:lower:]' '[:upper:]' | sed 's#/#//#g')"
fill "$hand_json"; printf '%s' "${REPLY//"$hook"/$other}" > "$json"
before="$(bytes "$json")"
msg="$(run_setup)"
check by-hand-case-and-slashes-ignored "$before yes" "$(bytes "$json") $(ok has "$msg" 'are already in')"

# --- 3. A settings file with other settings and hooks: the groups are appended, the rest
# kept byte for byte, a backup of the original kept, and a second run changes nothing.
use_case existing
printf '%s' "$warp_base" > "$toml"
existing='{
  "$schema": "https://json.schemastore.org/claude-code-settings.json",
  "env": {
    "GREETING": "h{e}llo {smile} {esc} \"q\" \\ x"
  },
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "echo pre"
          }
        ]
      }
    ],
    "SessionStart": [
      {
        "matcher": "startup",
        "hooks": [
          {
            "type": "command",
            "command": "echo start",
            "timeout": 3
          }
        ]
      }
    ]
  },
  "nested": [[1, 2.50, -3e2], {"a": {"b": [true, false, null]}}],
  "alwaysThinkingEnabled": true
}
'
expected='{
  "$schema": "https://json.schemastore.org/claude-code-settings.json",
  "env": {
    "GREETING": "h{e}llo {smile} {esc} \"q\" \\ x"
  },
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "echo pre"
          }
        ]
      }
    ],
    "SessionStart": [
      {
        "matcher": "startup",
        "hooks": [
          {
            "type": "command",
            "command": "echo start",
            "timeout": 3
          }
        ]
      },
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash",
            "args": [
              "{path}",
              "claude"
            ],
            "timeout": 30
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash",
            "args": [
              "{path}",
              "claude"
            ],
            "timeout": 5
          }
        ]
      }
    ]
  },
  "nested": [[1, 2.50, -3e2], {"a": {"b": [true, false, null]}}],
  "alwaysThinkingEnabled": true
}
'
fill "$existing"; orig="$REPLY"; printf '%s' "$orig" > "$json"
msg="$(run_setup)"
fill "$expected"; check existing-exact "${REPLY}x" "$(cat "$json"; printf x)"
check existing-backup-is-original "${orig}x" "$(cat "$json.bak-agent-menu" 2>/dev/null; printf x)"
check existing-reports-backup yes "$(ok has "$msg" "saved the previous $json as $json.bak-agent-menu")"
before="$(bytes "$json")"
msg="$(run_setup)"
check existing-rerun-unchanged "$before ${orig}x" "$(bytes "$json") $(cat "$json.bak-agent-menu"; printf x)"

# --- 4. One event already there: only the other is added.
use_case one-missing
json_add_hook_group "" "$json" SessionStart "$(record_hook_group claude "$hook" 10)" "$hook" > /dev/null
msg="$(run_setup)"
check one-missing-adds-the-other "1 1 yes" "$(grep -c '"SessionStart"' "$json") $(grep -c '"SessionEnd"' "$json") $(ok has "$msg" "hooks (SessionEnd) to $json (SessionStart was there already)")"
check one-missing-then-present present "$(json_add_hook_group "$json" "$work/x.json" SessionEnd "$(record_hook_group claude "$hook" 5)" "$hook")"
check one-missing-raises-the-old-timeout "1 yes" "$(grep -c '"timeout": 30' "$json") $(ok has "$msg" "raised the open-chat record's Claude Code SessionStart hook timeout from 10 to 30 s in $json")"

# --- 4b. Hooks from an earlier setup, SessionStart at 10 seconds (BOM, CRLF): setup raises
# just that number to 30 and keeps every other byte; another hook's timeout and SessionEnd's
# stay; a second run changes nothing.
use_case old-timeout
printf '[general]\nrestore_session = false\n' > "$toml"
old_json='{
  "hooks": {
    "SessionStart": [
      {
        "matcher": "startup",
        "hooks": [
          { "type": "command", "command": "echo start", "timeout": 10 }
        ]
      },
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash",
            "args": ["{path}", "claude"],
            "timeout": {t}
          }
        ]
      }
    ],
    "SessionEnd": [
      {"hooks":[{"type":"command","command":"bash","args":["{path}","claude"],"timeout":5}]}
    ]
  },
  "model": "x"
}
'
crlf_bom() { printf '\357\273\277'; printf '%s' "$1" | sed 's/$/\r/'; }
fill "$old_json"; crlf_bom "${REPLY//\{t\}/10}" > "$json"; old_bytes="$(bytes "$json")"
fill "$old_json"; crlf_bom "${REPLY//\{t\}/30}" > "$work/old-timeout-want.json"; want_bytes="$(bytes "$work/old-timeout-want.json")"
msg="$(run_setup --check)"
check old-timeout-check-changes-nothing "$old_bytes yes" "$(bytes "$json") $(ok has "$msg" "would raise the open-chat record's Claude Code SessionStart hook timeout from 10 to 30 s in $json")"
msg="$(run_setup)"
check old-timeout-raised-in-place "$want_bytes" "$(bytes "$json")"
check old-timeout-backup-is-original "$old_bytes" "$(bytes "$json.bak-agent-menu")"
check old-timeout-reports "yes yes no" "$(ok has "$msg" "the open-chat record's Claude Code hooks (SessionStart, SessionEnd) are already in $json") $(ok has "$msg" "raised the open-chat record's Claude Code SessionStart hook timeout from 10 to 30 s in $json") $(ok has "$msg" 'added the open-chat')"
before="$(bytes "$json")"; bi="$(inode "$json")"
msg="$(run_setup)"
check old-timeout-rerun-unchanged "$before $bi no yes 0" "$(bytes "$json") $(inode "$json") $(ok has "$msg" raise) $(ok has "$msg" 'are already in') $(leftovers)"
# A timeout at or above 30, or none (the harness's default), is kept; a fraction below is raised.
one='{"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "bash", "args": ["{path}", "claude"]{t}}]}]}}'
fill "$one"; printf '%s' "${REPLY//\{t\}/, \"timeout\": 45}" > "$work/t45.json"; printf '%s' "${REPLY//\{t\}/}" > "$work/tnone.json"
printf '%s' "${REPLY//\{t\}/, \"timeout\": 9.5}" > "$work/t95.json"; printf '%s' "${REPLY//\{t\}/, \"timeout\": 30}" > "$work/t30.json"
check timeout-high-or-missing-kept "kept kept no" "$(json_raise_hook_timeout "$work/t45.json" "$work/t45b.json" SessionStart 30 "$hook") $(json_raise_hook_timeout "$work/tnone.json" "$work/tnoneb.json" SessionStart 30 "$hook") $(ok test -e "$work/t45b.json")"
check timeout-fraction-raised "raised 9.5 $(bytes "$work/t30.json")" "$(json_raise_hook_timeout "$work/t95.json" "$work/t95b.json" SessionStart 30 "$hook") $(bytes "$work/t95b.json")"

# --- 5. Files the hooks cannot go into are left alone; the rest of setup still runs.
bad_case() { # bad_case <name> <json> <message>
  use_case "bad-$1"
  printf '%s' "$2" > "$json"; printf '%s' "$warp_base" > "$toml"
  msg="$(run_setup)"
  check "bad-json-$1-left-alone" "$2 no yes ${warp_after}x" "$(cat "$json") $(ok test -e "$json.bak-agent-menu") $(ok has "$msg" "WARNING: $json $3") $(cat "$toml"; printf x)"
}
bad_case invalid '{"a": 1,,}' 'is not valid JSON'
bad_case array '[1, 2]' 'is not a JSON object'
bad_case hooks-array '{"hooks": []}' 'is not a JSON object'
bad_case event-object '{"hooks": {"SessionEnd": {}}}' 'has a hooks entry that is not a list'
bad_case unterminated '{"a": "b}' 'is not valid JSON'
bad_case trailing '{} {}' 'is not valid JSON'

# --- 6. No Claude Code folder: nothing is created.
use_case no-claude
rm -rf "$CLAUDE_CONFIG_DIR"; printf '%s' "$warp_base" > "$toml"
msg="$(run_setup)"
check no-claude-folder-skipped "no yes" "$(ok test -e "$CLAUDE_CONFIG_DIR") $(ok has "$msg" "no Claude Code folder at $CLAUDE_CONFIG_DIR")"
unset CLAUDE_CONFIG_DIR
msg="$(run_setup)"
check claude-dir-defaults-to-home "yes" "$(ok has "$msg" "no Claude Code folder at $HOME/.claude")"

# --- 7. Warp: no settings file, an empty one, and the line edits.
use_case no-warp
msg="$(run_setup)"
check warp-no-file-not-created "no yes yes" "$(ok test -e "$toml") $(ok has "$msg" "no Warp settings at $toml yet") $(ok test -f "$json")"
: > "$toml"
msg="$(run_setup)"
check warp-empty-file-left-alone "0 yes" "$(wc -c < "$toml" | tr -d ' ') $(ok has "$msg" 'no Warp settings')"
unset WARP_SETTINGS_FILE
msg="$(run_setup --check)"
if [ "$(uname -s)" = Darwin ]; then want="$HOME/.warp/settings.toml"; else want="$HOME/.config/warp-terminal/settings.toml"; fi
check warp-path-default yes "$(ok has "$msg" "no Warp settings at $want yet")"

warp_case() { # warp_case <name> <input (printf format)> <status> <output (printf format)>
  local in="$work/w-$1.toml" out="$work/w-$1.out" st
  # shellcheck disable=SC2059
  printf "$2" > "$in"; rm -f "$out"
  st="$(warp_restore_off "$in" "$out")"
  [ -f "$out" ] || cp "$in" "$out"
  # shellcheck disable=SC2059
  check "warp-$1" "$3 $(printf "$4" | od -An -c | tr -s ' \n' ' ')" "$st $(od -An -c < "$out" | tr -s ' \n' ' ')"
}
warp_case true-to-false '[general]\nfoo = 1\nrestore_session = true\n\n[x]\n' set '[general]\nfoo = 1\nrestore_session = false\n\n[x]\n'
warp_case comment-kept '[general]\n  restore_session=true   # mine\n' set '[general]\n  restore_session=false   # mine\n'
warp_case already-false '[general]\nrestore_session = false # mine\n' off '[general]\nrestore_session = false # mine\n'
warp_case missing-key '[general]\nfoo = 1\n\n# about x\n[x]\na = 1\n' added '[general]\nfoo = 1\nrestore_session = false\n\n# about x\n[x]\na = 1\n'
warp_case empty-general-last '[a]\nb = 1\n[general]' added '[a]\nb = 1\n[general]\nrestore_session = false\n'
warp_case no-general '[x]\na = 1' added-table '[x]\na = 1\n\n[general]\nrestore_session = false\n'
warp_case subtable-only '[general.sub]\na = 1\n' added-table '[general.sub]\na = 1\n\n[general]\nrestore_session = false\n'
warp_case dotted-root 'general.restore_session = true\n[x]\n' set 'general.restore_session = false\n[x]\n'
warp_case other-table-key '[x]\nrestore_session = true\n[general]\nfoo = 1\n' added '[x]\nrestore_session = true\n[general]\nfoo = 1\nrestore_session = false\n'
warp_case case-sensitive '[General]\nRestore_Session = true\n' added-table '[General]\nRestore_Session = true\n\n[general]\nrestore_session = false\n'
warp_case array-line-not-a-table 'k = [\n  [1, 2],\n]\n[general]\nfoo = 1' added 'k = [\n  [1, 2],\n]\n[general]\nfoo = 1\nrestore_session = false\n'
warp_case crlf '[general]\r\nfoo = 1\r\n\r\n[x]\r\n' added '[general]\r\nfoo = 1\r\nrestore_session = false\r\n\r\n[x]\r\n'

# --- 8. File formats: a BOM with CRLF and tab indents, a minified file, an empty object, an
# empty event list, the script named inside a command string.
hook="/fixture dir/agent-menu/restore-record.sh"
g10="$(record_hook_group claude "$hook" 10)"; g5="$(record_hook_group claude "$hook" 5)"
printf '\357\273\277{\r\n\t"a": 1\r\n}\r\n' > "$work/bom.json"
json_add_hook_group "$work/bom.json" "$work/bom1.json" SessionStart "$g10" "$hook" > /dev/null
json_add_hook_group "$work/bom1.json" "$work/bom2.json" SessionEnd "$g5" "$hook" > /dev/null
head5="$(head -c 20 "$work/bom2.json" | od -An -c | tr -s ' \n' ' ')"
check bom-crlf-tabs-kept " 357 273 277 { \r \n \t \" a \" : 1 , \r \n \t \" h o " "$head5"
check bom-crlf-tabs-no-bare-lf "$(tr -cd '\n' < "$work/bom2.json" | wc -c | tr -d ' ')" "$(tr -cd '\r' < "$work/bom2.json" | wc -c | tr -d ' ')"
check bom-crlf-tabs-present present "$(json_add_hook_group "$work/bom2.json" "$work/bom3.json" SessionStart "$g10" "$hook")"
printf '{"a":1}' > "$work/min.json"
json_add_hook_group "$work/min.json" "$work/min2.json" SessionStart "$g10" "$hook" > /dev/null
check minified-stays-on-one-line '{"a":1,"hooks": {"SessionStart": [{"hooks": [{"type": "command","command": "bash","args": ["/fixture dir/agent-menu/restore-record.sh","claude"],"timeout": 10}]}]}}' "$(cat "$work/min2.json")"
cut='    ],
    "SessionEnd"'
fill "${fresh_json%%"$cut"*}"; start_only="$REPLY    ]
  }
}
"
printf '{}\n' > "$work/empty.json"
g30="$(record_hook_group claude "$hook" 30)"
json_add_hook_group "$work/empty.json" "$work/empty2.json" SessionStart "$g30" "$hook" > /dev/null
check empty-object "${start_only}x" "$(cat "$work/empty2.json"; printf x)"
printf '{\n  "hooks": {\n    "SessionStart": []\n  }\n}\n' > "$work/list.json"
json_add_hook_group "$work/list.json" "$work/list2.json" SessionStart "$g30" "$hook" > /dev/null
check empty-event-list "${start_only}x" "$(cat "$work/list2.json"; printf x)"
printf '{"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "bash %s claude"}]}]}}' "'$hook'" > "$work/cmd.json"
check present-in-a-command-string present "$(json_add_hook_group "$work/cmd.json" "$work/cmd2.json" SessionStart "$g10" "$hook")"

# --- 9. Codex: the hooks go in hooks.json, or in config.toml when that file already
# declares hooks inline; each event once, in either file.
use_codex() {
  use_case "$1"
  mkdir -p "$CODEX_HOME"
  cjson="$CODEX_HOME/hooks.json"; ctoml="$CODEX_HOME/config.toml"; cmd="bash '$hook' codex"
}
# cfill <text>: REPLY = the text with {e} and {cmd} filled in.
cfill() { local t="$1"; t="${t//\{e\}/$e}"; t="${t//\{cmd\}/$cmd}"; REPLY="$t"; }
codex_action="ACTION: in Codex, run /hooks and trust the open-chat record's hooks (SessionStart, SessionEnd); Codex skips a new or changed hook until it is trusted"

use_case codex-none
msg="$(run_setup)"
check codex-no-folder-skipped "no yes no" "$(ok test -e "$CODEX_HOME") $(ok has "$msg" "no Codex folder at $CODEX_HOME; the open-chat record's Codex hooks were not added - run setup again after Codex has started once") $(ok has "$msg" ACTION)"

# No hooks.json, and a config.toml with trust state but no hook tables: hooks.json is made.
use_codex codex-fresh
state_only='model = "gpt-fixture"

[hooks.state."hooks.json:session_start[0]:hooks[0]"]
trusted_hash = "sha256:aaaa"
'
printf '%s' "$state_only" > "$ctoml"
msg="$(run_setup --check)"
check codex-check-changes-nothing "no ${state_only}x" "$(ok test -e "$cjson") $(cat "$ctoml"; printf x)"
check codex-check-reports "yes yes no" "$(ok has "$msg" "would add the open-chat record's Codex hooks (SessionStart, SessionEnd) to $cjson") $(ok has "$msg" "  Codex runs them only after the user trusts them in /hooks") $(ok has "$msg" ACTION)"
codex_json_fresh='{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "{cmd}",
            "timeout": 30
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "{cmd}",
            "timeout": 3
          }
        ]
      }
    ]
  }
}
'
msg="$(run_setup)"
cfill "$codex_json_fresh"; check codex-hooks-json-created-exact "${REPLY}x" "$(cat "$cjson" 2>/dev/null; printf x)"
check codex-config-without-inline-hooks-untouched "${state_only}x no no" "$(cat "$ctoml"; printf x) $(ok test -e "$ctoml.bak-agent-menu") $(ok test -e "$cjson.bak-agent-menu")"
check codex-first-run-reports "yes yes" "$(ok has "$msg" "added the open-chat record's Codex hooks (SessionStart, SessionEnd) to $cjson") $(ok has "$msg" "$codex_action")"
before="$(bytes "$cjson")"; bi="$(inode "$cjson")"
msg="$(run_setup)"
check codex-rerun-unchanged "$before $bi yes no" "$(bytes "$cjson") $(inode "$cjson") $(ok has "$msg" "the open-chat record's Codex hooks (SessionStart, SessionEnd) are already in $cjson") $(ok has "$msg" ACTION)"

# A hooks.json with other hooks: the groups are appended and the rest kept byte for byte.
use_codex codex-json-others
codex_others='{
  "description": "fixture hooks",
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "echo pre", "timeout": 5 }
        ]
      }
    ],
    "SessionStart": [
      {
        "matcher": "startup|resume",
        "hooks": [
          { "type": "command", "command": "echo start", "statusMessage": "h{e}llo" }
        ]
      }
    ]
  }
}
'
codex_others_after='{
  "description": "fixture hooks",
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "echo pre", "timeout": 5 }
        ]
      }
    ],
    "SessionStart": [
      {
        "matcher": "startup|resume",
        "hooks": [
          { "type": "command", "command": "echo start", "statusMessage": "h{e}llo" }
        ]
      },
      {
        "hooks": [
          {
            "type": "command",
            "command": "{cmd}",
            "timeout": 30
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "{cmd}",
            "timeout": 3
          }
        ]
      }
    ]
  }
}
'
cfill "$codex_others"; others="$REPLY"; printf '%s' "$others" > "$cjson"
msg="$(run_setup)"
cfill "$codex_others_after"; check codex-json-others-exact "${REPLY}x" "$(cat "$cjson"; printf x)"
check codex-json-others-backup "${others}x" "$(cat "$cjson.bak-agent-menu" 2>/dev/null; printf x)"
before="$(bytes "$cjson")"
msg="$(run_setup)"
check codex-json-others-rerun-unchanged "$before yes" "$(bytes "$cjson") $(ok has "$msg" 'Codex hooks (SessionStart, SessionEnd) are already in')"

# A config.toml that declares hooks inline: the tables go there, after the hook tables, and
# no hooks.json is made. Trust-state tables (quoted keys with brackets) and other tables
# after the hooks are kept as they are.
inline_toml='model = "gpt-fixture"
approval_policy = "on-request"

[features]
codex_hooks = true

[hooks.state."config.toml:post_tool_use[0]:hooks[0]"]
trusted_hash = "sha256:aaaa"

[hooks.state."config.toml:session_end[0]:hooks[0]"]
trusted_hash = "sha256:bbbb"

[[hooks.PostToolUse]]
matcher = "Bash"

[[hooks.PostToolUse.hooks]]
type = "command"
command = "echo post"
timeout = 30

[[hooks.Stop]]

[[hooks.Stop.hooks]]
type = "command"
command = '"'"'echo stop'"'"'

[[hooks.SessionEnd]]

[[hooks.SessionEnd.hooks]]
type = "command"
command = "echo end"
timeout = 2

[mcp_servers.fixture]
command = "fixture-server"
args = ["--x", "[not a table]"]
'
inline_toml_after='model = "gpt-fixture"
approval_policy = "on-request"

[features]
codex_hooks = true

[hooks.state."config.toml:post_tool_use[0]:hooks[0]"]
trusted_hash = "sha256:aaaa"

[hooks.state."config.toml:session_end[0]:hooks[0]"]
trusted_hash = "sha256:bbbb"

[[hooks.PostToolUse]]
matcher = "Bash"

[[hooks.PostToolUse.hooks]]
type = "command"
command = "echo post"
timeout = 30

[[hooks.Stop]]

[[hooks.Stop.hooks]]
type = "command"
command = '"'"'echo stop'"'"'

[[hooks.SessionEnd]]

[[hooks.SessionEnd.hooks]]
type = "command"
command = "echo end"
timeout = 2

[[hooks.SessionEnd]]

[[hooks.SessionEnd.hooks]]
type = "command"
command = "{cmd}"
timeout = 3

[[hooks.SessionStart]]

[[hooks.SessionStart.hooks]]
type = "command"
command = "{cmd}"
timeout = 30

[mcp_servers.fixture]
command = "fixture-server"
args = ["--x", "[not a table]"]
'
use_codex codex-toml-inline
printf '%s' "$inline_toml" > "$ctoml"
msg="$(run_setup --check)"
check codex-toml-check-reports "yes ${inline_toml}x" "$(ok has "$msg" "would add the open-chat record's Codex hooks (SessionStart, SessionEnd) to $ctoml") $(cat "$ctoml"; printf x)"
msg="$(run_setup)"
cfill "$inline_toml_after"; check codex-toml-inline-exact "${REPLY}x" "$(cat "$ctoml"; printf x)"
check codex-toml-no-hooks-json no "$(ok test -e "$cjson")"
check codex-toml-backup "${inline_toml}x" "$(cat "$ctoml.bak-agent-menu" 2>/dev/null; printf x)"
check codex-toml-reports "yes yes yes" "$(ok has "$msg" "added the open-chat record's Codex hooks (SessionStart, SessionEnd) to $ctoml") $(ok has "$msg" "saved the previous $ctoml as $ctoml.bak-agent-menu") $(ok has "$msg" "$codex_action")"
before="$(bytes "$ctoml")"; bi="$(inode "$ctoml")"
msg="$(run_setup)"
check codex-toml-rerun-unchanged "$before $bi no yes no" "$(bytes "$ctoml") $(inode "$ctoml") $(ok test -e "$cjson") $(ok has "$msg" "Codex hooks (SessionStart, SessionEnd) are already in $ctoml") $(ok has "$msg" ACTION)"
check codex-toml-no-temp-files 0 "$(find "$CODEX_HOME" -name '*-agent-menu*' ! -name '*.bak-agent-menu' | wc -l | tr -d ' ')"

# The hooks already there by hand, in other spellings: a basic string with escapes, other
# case, a command_windows key; one event only; in the other file; a form setup cannot extend.
by_hand_toml='[[hooks.SessionStart]]
[[hooks.SessionStart.hooks]]
type = "command"
command = "powershell.exe -File \"C:\\Fixture\\Agent-Menu\\Restore-Record.ps1\" codex"

[[hooks.SessionEnd]]
[[hooks.SessionEnd.hooks]]
type = "command"
command = "bash /fixture/restore-record.sh codex"
command_windows = "powershell.exe -File C:/fixture/restore-record.ps1 codex"
'
use_codex codex-toml-by-hand
printf '%s' "$by_hand_toml" > "$ctoml"
msg="$(run_setup)"
check codex-toml-by-hand-unchanged "${by_hand_toml}x no no yes" "$(cat "$ctoml"; printf x) $(ok test -e "$cjson") $(ok test -e "$ctoml.bak-agent-menu") $(ok has "$msg" "Codex hooks (SessionStart, SessionEnd) are already in $ctoml")"

use_codex codex-toml-one
one_toml='[[hooks.SessionEnd]]
[[hooks.SessionEnd.hooks]]
type = "command"
command = "bash '"'"'/fixture/restore-record.sh'"'"' codex"'
printf '%s' "$one_toml" > "$ctoml"
msg="$(run_setup)"
check codex-toml-one-adds-the-other "${one_toml}

$(record_hook_toml_block codex "$hook" SessionStart 30)
x yes yes" "$(cat "$ctoml"; printf x) $(ok has "$msg" "Codex hooks (SessionStart) to $ctoml (SessionEnd was there already)") $(ok has "$msg" "trust the open-chat record's hooks (SessionStart);")"

use_codex codex-other-file
stop_toml='[[hooks.Stop]]
[[hooks.Stop.hooks]]
type = "command"
command = "echo stop"
'
printf '%s' "$stop_toml" > "$ctoml"
cfill "$codex_json_fresh"; printf '%s' "$REPLY" > "$cjson"
msg="$(run_setup)"
check codex-present-in-the-other-file "${stop_toml}x yes" "$(cat "$ctoml"; printf x) $(ok has "$msg" "Codex hooks (SessionStart, SessionEnd) are already in $cjson")"

use_codex codex-toml-static
printf '[hooks]\nSessionStart = []\n' > "$ctoml"
msg="$(run_setup)"
check codex-toml-static-left-alone "[hooks]
SessionStart = []
x no yes" "$(cat "$ctoml"; printf x) $(ok test -e "$cjson") $(ok has "$msg" "WARNING: $ctoml declares hooks.SessionStart in a form setup cannot add to; the open-chat record's Codex hooks were not added - fix the file and run setup again")"

# Line ends and indents: CRLF kept, the hook tables' key indent used, no final line end.
printf '[[hooks.Stop]]\r\n  [[hooks.Stop.hooks]]\r\n  type = "command"\r\n  command = "echo stop"' > "$work/crlf.toml"
st="$(toml_hooks "$work/crlf.toml" "$work/crlf2.toml" SessionStart "$(printf '%s\n' '[[hooks.SessionStart]]' '' '[[hooks.SessionStart.hooks]]' 'type = "command"' 'timeout = 10')" '' 'restore-record\..* codex$')"
check codex-toml-crlf-indent "added $(printf '[[hooks.Stop]]\r\n  [[hooks.Stop.hooks]]\r\n  type = "command"\r\n  command = "echo stop"\r\n\r\n[[hooks.SessionStart]]\r\n\r\n[[hooks.SessionStart.hooks]]\r\n  type = "command"\r\n  timeout = 10\r\n' | od -An -tx1 | tr -d ' \n')" "$st $(bytes "$work/crlf2.toml")"

# --- 10. Codex hooks from an earlier setup, SessionStart at 10 seconds: setup writes 30 on a
# fresh install and raises just that number to 30 in whichever file holds the hook, keeping
# every other byte (SessionEnd's 3, another hook's 10, the trust tables); Codex's trust is
# tied to a hash that covers the timeout, so setup asks the user to trust the hook again.
codex_raise="ACTION: in Codex, run /hooks and trust the open-chat record's hooks (SessionStart) again; a raised timeout changes a hook's hash, and Codex skips a changed hook until it is trusted"
use_codex codex-fresh-30
msg="$(run_setup)"
check codex-fresh-json-start-30 "1 1" "$(grep -c '"timeout": 30' "$cjson" 2>/dev/null) $(grep -c '"timeout": 3$' "$cjson" 2>/dev/null)"
use_codex codex-fresh-toml-30
printf '%s' "$stop_toml" > "$ctoml"
msg="$(run_setup)"
cfill '[[hooks.SessionStart.hooks]]
type = "command"
command = "{cmd}"
timeout = 30
'; block="$REPLY"
check codex-fresh-toml-start-30 "yes yes" "$(ok has "$(cat "$ctoml")" "$block") $(ok has "$(cat "$ctoml")" "command = \"$cmd\"
timeout = 3")"

codex_json_old='{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          { "type": "command", "command": "echo start", "timeout": 10 }
        ]
      },
      {
        "hooks": [
          {
            "type": "command",
            "command": "{cmd}",
            "timeout": {t}
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "{cmd}",
            "timeout": 3
          }
        ]
      }
    ]
  }
}
'
use_codex codex-json-old-timeout
cfill "$codex_json_old"; old="${REPLY//\{t\}/10}"; new="${REPLY//\{t\}/30}"
printf '%s' "$old" > "$cjson"
msg="$(run_setup --check)"
check codex-json-old-timeout-check "${old}x yes yes no" "$(cat "$cjson"; printf x) $(ok has "$msg" "would raise the open-chat record's Codex SessionStart hook timeout from 10 to 30 s in $cjson") $(ok has "$msg" "  Codex runs a raised hook only after the user trusts it again in /hooks") $(ok has "$msg" ACTION)"
msg="$(run_setup)"
check codex-json-old-timeout-raised "${new}x" "$(cat "$cjson"; printf x)"
check codex-json-old-timeout-backup "${old}x" "$(cat "$cjson.bak-agent-menu" 2>/dev/null; printf x)"
check codex-json-old-timeout-reports "yes yes yes no" "$(ok has "$msg" "the open-chat record's Codex hooks (SessionStart, SessionEnd) are already in $cjson") $(ok has "$msg" "raised the open-chat record's Codex SessionStart hook timeout from 10 to 30 s in $cjson") $(ok has "$msg" "$codex_raise") $(ok has "$msg" "added the open-chat record's Codex")"
before="$(bytes "$cjson")"; bi="$(inode "$cjson")"
msg="$(run_setup)"
check codex-json-old-timeout-rerun-unchanged "$before $bi no no" "$(bytes "$cjson") $(inode "$cjson") $(ok has "$msg" raise) $(ok has "$msg" ACTION)"

codex_toml_old='model = "gpt-fixture"

[hooks.state."config.toml:session_start[1]:hooks[0]"]
trusted_hash = "sha256:cccc"

[[hooks.SessionStart]]
matcher = "startup"

[[hooks.SessionStart.hooks]]
type = "command"
command = "echo start"
timeout = 10

[[hooks.SessionStart]]

[[hooks.SessionStart.hooks]]
type = "command"
command = "{cmd}"
timeout = {t}

[[hooks.SessionEnd]]

[[hooks.SessionEnd.hooks]]
type = "command"
command = "{cmd}"
timeout = 3'
use_codex codex-toml-old-timeout
cfill "$codex_toml_old"
printf '%s\n' "${REPLY//\{t\}/10}" | sed 's/$/\r/' > "$ctoml"; old_bytes="$(bytes "$ctoml")"
printf '%s\n' "${REPLY//\{t\}/30}" | sed 's/$/\r/' > "$work/codex-toml-old-want.toml"; want_bytes="$(bytes "$work/codex-toml-old-want.toml")"
msg="$(run_setup --check)"
check codex-toml-old-timeout-check "$old_bytes yes yes no" "$(bytes "$ctoml") $(ok has "$msg" "would raise the open-chat record's Codex SessionStart hook timeout from 10 to 30 s in $ctoml") $(ok has "$msg" "  Codex runs a raised hook only after the user trusts it again in /hooks") $(ok has "$msg" ACTION)"
msg="$(run_setup)"
check codex-toml-old-timeout-raised "$want_bytes" "$(bytes "$ctoml")"
check codex-toml-old-timeout-backup "$old_bytes no" "$(bytes "$ctoml.bak-agent-menu") $(ok test -e "$cjson")"
check codex-toml-old-timeout-reports "yes yes yes no" "$(ok has "$msg" "the open-chat record's Codex hooks (SessionStart, SessionEnd) are already in $ctoml") $(ok has "$msg" "raised the open-chat record's Codex SessionStart hook timeout from 10 to 30 s in $ctoml") $(ok has "$msg" "$codex_raise") $(ok has "$msg" "added the open-chat record's Codex")"
before="$(bytes "$ctoml")"; bi="$(inode "$ctoml")"
msg="$(run_setup)"
check codex-toml-old-timeout-rerun-unchanged "$before $bi no no 0" "$(bytes "$ctoml") $(inode "$ctoml") $(ok has "$msg" raise) $(ok has "$msg" ACTION) $(find "$CODEX_HOME" -name '*-agent-menu*' ! -name '*.bak-agent-menu' | wc -l | tr -d ' ')"

# A higher timeout (60, set by hand) is left alone in either file: --check finds nothing to
# raise, and a run writes no byte, makes no backup and asks for no trust.
for kind in json toml; do
  use_codex "codex-$kind-high-timeout"
  if [ "$kind" = json ]; then f="$cjson"; cfill "$codex_json_old"; else f="$ctoml"; cfill "$codex_toml_old"; fi
  printf '%s' "${REPLY//\{t\}/60}" > "$f"
  before="$(bytes "$f")"; bi="$(inode "$f")"
  msg="$(run_setup --check)"
  check "codex-$kind-high-timeout-check" "yes no no no" "$(ok has "$msg" "the open-chat record's Codex hooks (SessionStart, SessionEnd) are already in $f") $(ok has "$msg" "would raise") $(ok has "$msg" "would add the open-chat record's Codex") $(ok has "$msg" "trusts it again")"
  msg="$(run_setup)"
  check "codex-$kind-high-timeout-kept" "$before $bi no no no 0" "$(bytes "$f") $(inode "$f") $(ok test -e "$f.bak-agent-menu") $(ok has "$msg" raise) $(ok has "$msg" "ACTION: in Codex") $(find "$CODEX_HOME" -name '*-agent-menu*' ! -name '*.bak-agent-menu' | wc -l | tr -d ' ')"
done

# The hook in the other file: config.toml declares other hooks inline, hooks.json holds the
# record's at 10; hooks.json is raised and config.toml left as it is.
use_codex codex-other-file-old-timeout
printf '%s' "$stop_toml" > "$ctoml"
cfill "$codex_json_fresh"; fresh="$REPLY"; t30='"timeout": 30'; t10='"timeout": 10'; old="${REPLY//"$t30"/$t10}"
printf '%s' "$old" > "$cjson"
msg="$(run_setup)"
check codex-other-file-old-timeout-raised "${fresh}x ${stop_toml}x no ${old}x" "$(cat "$cjson"; printf x) $(cat "$ctoml"; printf x) $(ok test -e "$ctoml.bak-agent-menu") $(cat "$cjson.bak-agent-menu" 2>/dev/null; printf x)"
check codex-other-file-old-timeout-reports "yes yes yes yes" "$(ok has "$msg" "Codex hooks (SessionStart, SessionEnd) are already in $cjson") $(ok has "$msg" "saved the previous $cjson as $cjson.bak-agent-menu") $(ok has "$msg" "raised the open-chat record's Codex SessionStart hook timeout from 10 to 30 s in $cjson") $(ok has "$msg" "$codex_raise")"

# toml_raise_hook_timeout: a timeout at or above 30, or none, is kept; one before the command,
# a fraction, and a trailing comment are handled; another event's table is not touched.
pat='restore-record\..* codex$'
tone() { printf '[[hooks.SessionStart]]\n[[hooks.SessionStart.hooks]]\n%scommand = '"'"'bash /fixture/restore-record.sh codex'"'"'\n%s' "$1" "$2"; }
tone '' 'timeout = 45
' > "$work/tt45.toml"; tone '' '' > "$work/ttnone.toml"; tone '' 'timeout = 10
' > "$work/tt10.toml"
tone '  timeout =  9.5   # seconds
' '' > "$work/tt95.toml"; tone '  timeout =  30   # seconds
' '' > "$work/tt30.toml"
check codex-toml-timeout-high-or-missing-kept "kept kept kept no" "$(toml_raise_hook_timeout "$work/tt45.toml" "$work/tt45b.toml" SessionStart 30 '' "$pat") $(toml_raise_hook_timeout "$work/ttnone.toml" "$work/ttnoneb.toml" SessionStart 30 '' "$pat") $(toml_raise_hook_timeout "$work/tt10.toml" "$work/tt10b.toml" SessionEnd 30 '' "$pat") $(ok test -e "$work/tt45b.toml")"
check codex-toml-timeout-comment-kept "raised 9.5 $(bytes "$work/tt30.toml")" "$(toml_raise_hook_timeout "$work/tt95.toml" "$work/tt95b.toml" SessionStart 30 '' "$pat") $(bytes "$work/tt95b.toml")"

# --- 11. --host. tmux: the menu script and the config only, nothing of Warp's; the flag is
# written into a config setup creates and never into one that exists. Without it: as before.
# A stub stands in for tmux, so the report does not depend on this machine.
mkdir -p "$work/tmux-bin"; printf '#!/bin/sh\necho "tmux 3.3a"\n' > "$work/tmux-bin/tmux"; chmod +x "$work/tmux-bin/tmux"
tmux_setup() { PATH="$work/tmux-bin:$PATH" run_setup "$@"; }
files() { (cd "$1" 2>/dev/null && find . -type f | LC_ALL=C sort | sed 's|^\./||' | paste -sd, -); }
hosts() { grep '^host:' "$AGENT_MENU_DIR/agents.yaml" | paste -sd, -; }
use_host() { use_case "$1"; mkdir -p "$CODEX_HOME"; printf '%s' "$warp_base" > "$toml"; printf '{}\n' > "$json"; }
use_host host-tmux
msg="$(tmux_setup --check --host tmux)"
check host-tmux-check-reports "yes yes yes no no no" "$(ok has "$msg" "  host: tmux (from --host)") $(ok has "$msg" "no Warp tab configs, no open-chat record, no change to Warp's settings") $(ok has "$msg" "found tmux 3.3a") $(ok has "$msg" "would ") $(ok has "$msg" ".toml") $(ok has "$msg" hooks)"
check host-tmux-check-changes-nothing "no no" "$(ok test -e "$AGENT_MENU_DIR") $(ok test -e "$WARP_TAB_CONFIGS_DIR")"
msg="$(tmux_setup --host tmux --projects-root /fixture/projects)"
check host-tmux-installs "agent-menu.sh,agents.yaml,claude-chat-state.sh,plugin-source.txt host: tmux yes" "$(files "$AGENT_MENU_DIR") $(hosts) $(ok grep -qxF 'projects_root: /fixture/projects' "$AGENT_MENU_DIR/agents.yaml")"
check host-tmux-leaves-warp-and-agents "no settings.json  settings.toml {} yes" "$(ok test -e "$WARP_TAB_CONFIGS_DIR") $(files "$CLAUDE_CONFIG_DIR") $(files "$CODEX_HOME") $(files "$(dirname "$toml")") $(cat "$json") $([ "$(cat "$toml")" = "${warp_base%$'\n'}" ] && echo yes || echo no)"
check host-tmux-says-how-to-start "yes yes" "$(ok has "$msg" "start the claude menu with: bash '$AGENT_MENU_DIR/agent-menu.sh' claude") $(ok has "$msg" "start the codex menu with: bash '$AGENT_MENU_DIR/agent-menu.sh' codex")"
check host-tmux-says-chat-state "yes" "$(ok has "$msg" "chat_state_command: bash '$AGENT_MENU_DIR/claude-chat-state.sh'")"
# A second run without the flag follows the config's own line.
before="$(cat "$AGENT_MENU_DIR/agents.yaml")"
tmux_setup > /dev/null
check host-tmux-rerun-follows-config "agent-menu.sh,agents.yaml,claude-chat-state.sh,plugin-source.txt no yes" "$(files "$AGENT_MENU_DIR") $(ok test -e "$WARP_TAB_CONFIGS_DIR") $([ "$before" = "$(cat "$AGENT_MENU_DIR/agents.yaml")" ] && echo yes || echo no)"
# tmux missing: said, and setup goes on.
msg="$(command() { [ "$2" != tmux ] || return 1; builtin command "$@"; }; export -f command; run_setup --check)"
check host-tmux-missing-reported "yes" "$(ok has "$msg" "WARNING: tmux is not installed; until it is, the menu runs chats directly in its own terminal")"
# An existing config is never rewritten: the flag that differs from it is reported.
use_host host-existing
run_setup > /dev/null
check host-default-config "host: warp agent-menu.sh,agents.yaml,plugin-source.txt,restore-due.sh,restore-open.sh,restore-record.sh claude.toml,codex.toml" "$(hosts) $(files "$AGENT_MENU_DIR") $(files "$WARP_TAB_CONFIGS_DIR")"
before="$(cat "$AGENT_MENU_DIR/agents.yaml")"
msg="$(tmux_setup --host tmux)"
check host-existing-config-kept "yes yes" "$([ "$before" = "$(cat "$AGENT_MENU_DIR/agents.yaml")" ] && echo yes || echo no) $(ok has "$msg" "WARNING: --host tmux not applied: the config exists and the menu runs chats in warp; set 'host: tmux' in it")"
# --host warp is the default spelled out: the same files and the same report.
use_host host-warp-flag
want="$(run_setup --host warp)"; want="${want//"$work/host-warp-flag"/DIR}"; warp_files="$(files "$work/host-warp-flag")"
use_host host-no-flag
msg="$(run_setup)"; msg="${msg//"$work/host-no-flag"/DIR}"
check host-warp-same-as-default "yes yes" "$([ "$(printf '%s\n' "$want" | grep -vF '  host: warp (from --host)')" = "$msg" ] && echo yes || echo no) $([ "$warp_files" = "$(files "$work/host-no-flag")" ] && echo yes || echo no)"
check host-bad-value "2 setup.sh: --host takes warp or tmux (got: screen) no" "$(out="$(run_setup --host screen)"; echo "$? $out") $(ok has "$(files "$work")" screen)"

if [ "$failures" -gt 0 ]; then echo "$failures FAILURE(S)"; exit 1; fi
echo "All $total cases passed."
