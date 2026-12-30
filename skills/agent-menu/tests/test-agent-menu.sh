#!/usr/bin/env bash
# Tests for agent-menu.sh and setup.sh (macOS, Linux; also runs under Git Bash on
# Windows): the agents.yaml reader ({args} substitution, quoted values verbatim), the
# project listing (project.yaml fields, sort order, recent.tsv), scripted menu sessions
# (keys from a file through AGENT_MENU_TTY_IN), the restore at a fresh Warp start
# (restore-open.sh, against an injected process table and a stub link opener), the setup
# script, `host: tmux` (the host line, Warp's output unchanged, session names, the running
# chats, and the menu end to end on private tmux servers, skipped where tmux is missing), and
# `layout: projects` (the layout line, the classic screens unchanged, the list, a folder's screen,
# the status lines, the colors, the recent chats with their states, and claude-chat-state.sh against
# made-up session files and processes).
#
# Everything runs in a temp folder: AGENT_MENU_DIR, WARP_TAB_CONFIGS_DIR, WARP_SETTINGS_FILE,
# CODEX_HOME and HOME point into it, so no real config, tab config, settings file or Warp tab
# is touched.
#   bash test-agent-menu.sh
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
scripts="$here/../scripts"
work="$(mktemp -d)"
# The two private tmux servers of section 8.
real_tmux="$(command -v tmux || true)"; inner_server="agent-menu-test-$$"; outer_server="$inner_server-terminal"
cleanup() {
  if [ -n "$real_tmux" ]; then
    TMUX_TMPDIR="$work" "$real_tmux" -L "$outer_server" kill-server 2>/dev/null
    TMUX_TMPDIR="$work" "$real_tmux" -L "$inner_server" kill-server 2>/dev/null
  fi
  rm -rf "$work"
}
trap cleanup EXIT
export HOME="$work/home" AGENT_MENU_DIR="$work/menu" WARP_TAB_CONFIGS_DIR="$work/tab_configs"
export WARP_SETTINGS_FILE="$work/warp/settings.toml" CODEX_HOME="$work/codex-none"
unset CLAUDE_CONFIG_DIR AGENT_MENU_TEMP_DIR AGENT_MENU_REFRESHED AGENT_MENU_PROCESS_SNAPSHOT
# No color but in the cases about color, which clear this.
export NO_COLOR=1
# One time zone, so that a file's time reads the same everywhere.
export TZ=UTC
mkdir -p "$HOME" "$AGENT_MENU_DIR" "$WARP_TAB_CONFIGS_DIR"
# No Warp above the menu (an empty stand-in for the process table), so no menu run here
# restores, except in 4d, which sets its own.
unset AGENT_MENU_OPEN_LINK
: > "$work/no-warp.tsv"; export AGENT_MENU_ANCESTRY="$work/no-warp.tsv"
# shellcheck source=../scripts/agent-menu.sh
. "$scripts/agent-menu.sh"

total=0; failures=0
check() { # check <name> <expected> <actual>
  total=$((total + 1))
  if [ "$2" = "$3" ]; then echo "PASS  $1"
  else failures=$((failures + 1)); echo "FAIL  $1"; echo "      expected: <$2>"; echo "      got:      <$3>"; fi
}

# --- 1. The config reader.
root="$work/projects"
quoted="--fixture-flag --model fixture-model --config 'model_reasoning_effort=\"high\"'"
{
  echo "# a comment"
  echo "projects_root: \"$root\""
  echo
  echo "claude:"; echo "  args: --fixture-flag"; echo "  new: claude {args}"; echo "  resume: claude {args} --resume"
  echo
  echo "codex:"; echo "  args: $quoted"; echo "  new: codex {args}"; echo "  resume: codex resume {args}"
  echo "  resume_all: codex resume --all {args}"
  echo
  printf 'bare:\r\n    # an indented comment\r\n  args:\r\n  resume: bare {args} --resume\r\n  note: keeps # this and '"'"'quotes'"'"'   \r\n'
  echo
  echo "np:"; echo "  args: --fixture-flag"; echo "  resume: np {args} --resume"
  echo '  new_project: np {args} "Create a new project in this folder."'
  echo "npbare:"; echo "  args:"; echo '  new_project: npbare {args} "Create a new project."'
} > "$AGENT_MENU_DIR/agents.yaml"
check config-projects-root-unquoted "$root" "$(projects_root)"
check config-codex-new-verbatim "codex $quoted" "$(agent_command codex new)"
check config-codex-resume "codex resume $quoted" "$(agent_command codex resume)"
check config-codex-resume-all "codex resume --all $quoted" "$(agent_command codex resume_all)"
check config-claude-resume "claude --fixture-flag --resume" "$(agent_command claude resume)"
check config-resume-all-falls-back "claude --fixture-flag --resume" "$(agent_command claude resume_all)"
check config-empty-args-dropped "bare --resume" "$(agent_command bare resume)"
check config-missing-new-defaults "bare" "$(agent_command bare new)"
check config-missing-block "1" "$(agent_command nope new >/dev/null 2>&1; echo $?)"
check config-hash-and-quotes-kept "keeps # this and 'quotes'" "$(cfg_get bare note)"
check menu-print-mode "codex resume $quoted" "$(bash "$scripts/agent-menu.sh" --print codex resume)"
check config-new-project 'np --fixture-flag "Create a new project in this folder."' "$(agent_command np new_project)"
check config-new-project-empty-args 'npbare "Create a new project."' "$(agent_command npbare new_project)"
check config-new-project-absent "1" "$(agent_command claude new_project >/dev/null 2>&1; echo $?)"
check menu-print-new-project 'np --fixture-flag "Create a new project in this folder."' "$(bash "$scripts/agent-menu.sh" --print np new_project)"
check menu-print-new-project-absent "1|agent-menu: no 'new_project' line for 'claude' in $AGENT_MENU_DIR/agents.yaml" "$(e="$(bash "$scripts/agent-menu.sh" --print claude new_project 2>&1 >/dev/null)"; echo "$?|$e")"

# --- 2. project.yaml fields.
y="$work/p.yaml"
{
  echo 'project: demo'; echo 'scope: personal   # trailing comment'; echo 'summary: >'
  echo '  A folded summary'; echo '  over two lines.'; echo 'title: "Quoted # not a comment"'
  echo "other: 'it''s single'"; echo 'links:'; echo '  repo: x'
} > "$y"
check yaml-comment-stripped "personal" "$(yaml_field "$y" scope)"
check yaml-folded-joined "A folded summary over two lines." "$(yaml_field "$y" summary)"
check yaml-double-quoted "Quoted # not a comment" "$(yaml_field "$y" title)"
check yaml-single-quoted "it's single" "$(yaml_field "$y" other)"
check yaml-absent "" "$(yaml_field "$y" missing)"

# --- 3. Listing and sort order.
for n in alpha Beta gamma .hidden delta; do mkdir -p "$root/$n"; done
echo x > "$root/loose-file.txt"
printf 'project: gamma\nscope: work # c\nsummary: "The gamma project"\n' > "$root/gamma/project.yaml"
printf 'project: alpha\nsummary: >-\n  Folded\n  alpha.\n' > "$root/alpha/project.yaml"
names() { list_projects "$root" | while IFS= read -r l; do printf '%s,' "${l%%	*}"; done; }
check list-alphabetical-when-no-recent "alpha,Beta,delta,gamma," "$(names)"
check list-reads-project-yaml "gamma	$root/gamma	work	The gamma project" "$(list_projects "$root" | grep '^gamma')"
check list-folded-summary "alpha	$root/alpha		Folded alpha." "$(list_projects "$root" | grep '^alpha')"
save_recent "$root/gamma"; save_recent "$root/delta"; save_recent "$work/not-under-root"; save_recent "$root/gamma"
check list-recent-first-then-alpha "gamma,delta,alpha,Beta," "$(names)"
check recent-file-deduped "3" "$(wc -l < "$(recent_file)" | tr -d ' ')"
check recent-file-newest-first "$root/gamma" "$(head -1 "$(recent_file)" | cut -f2)"
check list-missing-root "" "$(list_projects "$work/nope")"
check menu-list-mode "gamma" "$(bash "$scripts/agent-menu.sh" --list | head -1 | cut -f1)"
check menu-list-pinned-row "+ new project	$root		|5" "$(bash "$scripts/agent-menu.sh" --list np | head -1)|$(bash "$scripts/agent-menu.sh" --list np | wc -l | tr -d ' ')"
check menu-list-key-absent-unchanged "$(bash "$scripts/agent-menu.sh" --list)" "$(bash "$scripts/agent-menu.sh" --list claude)"

# --- 4. Scripted sessions: keys from a file, the drawing to another, stdout = the eval line.
UP=$'\033[A'; DOWN=$'\033[B'; ENTER=$'\n'; TAB=$'\t'; ESC=$'\033'
session_raw() { # session_raw <agent> <keys>: the launch exactly as the menu prints it
  printf '%s' "$2" > "$work/keys"
  AGENT_MENU_TTY_IN="$work/keys" AGENT_MENU_TTY_OUT="$work/screen" bash "$scripts/agent-menu.sh" "$1"
}
# session <agent> <keys>: the launch line without the open-chat record's markers (the
# export before the command and the unset line after it), checked on their own below.
session() {
  session_raw "$@" | sed -e "1s/ && export AGENT_MENU_ENTRY='[^']*' AGENT_MENU_MODE='[^']*' && / \&\& /" -e '/^unset AGENT_MENU_ENTRY AGENT_MENU_MODE$/d'
}
check session-home "cd -- '$HOME' && claude --fixture-flag" "$(session claude "$ENTER")"
check session-resume-all "cd -- '$HOME' && codex resume --all $quoted" "$(session codex "$DOWN$ENTER")"
check session-escape "" "$(session claude "$ESC")"
check session-project-filter "cd -- '$root/alpha' && codex $quoted" "$(session codex "$DOWN$DOWN${ENTER}alp${ENTER}")"
check session-recorded "$root/alpha" "$(head -1 "$(recent_file)" | cut -f2)"
check session-project-resume "cd -- '$root/alpha' && claude --fixture-flag --resume" "$(session claude "$DOWN$DOWN${ENTER}${TAB}${ENTER}")"
# The recent order is now alpha, gamma, delta, then Beta: down three, up one = delta.
check session-project-move "cd -- '$root/delta' && claude --fixture-flag" "$(session claude "$DOWN$DOWN${ENTER}${DOWN}${DOWN}${DOWN}${UP}${ENTER}")"
check session-screen-drawn "yes" "$(grep -q 'NEW session' "$work/screen" && echo yes || echo no)"
# The eval line works: run it in a subshell with a stub agent on PATH.
mkdir -p "$work/bin"; printf '#!/usr/bin/env bash\npwd > "%s"\nprintf "%%s\\n" "$@" >> "%s"\n' "$work/ran" "$work/ran" > "$work/bin/codex"
chmod +x "$work/bin/codex"
line="$(session codex "$DOWN$DOWN${ENTER}gam${ENTER}")"
( PATH="$work/bin:$PATH"; eval "$line" )
check session-eval-runs-in-folder "$(cd "$root/gamma" && pwd)|--fixture-flag|--model|fixture-model|--config|model_reasoning_effort=\"high\"" "$(paste -sd'|' "$work/ran")"
# The open-chat record's markers: exported for the command, unset on the second line.
check session-marker-lines "cd -- '$HOME' && export AGENT_MENU_ENTRY='claude' AGENT_MENU_MODE='' && claude --fixture-flag
unset AGENT_MENU_ENTRY AGENT_MENU_MODE" "$(session_raw claude "$ENTER")"
printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "${AGENT_MENU_ENTRY-unset}" "${AGENT_MENU_MODE-unset}" > "%s"\n' "$work/marker" > "$work/bin/codex"
line="$(session_raw codex "$DOWN$DOWN${ENTER}gam${ENTER}")"
check session-marker-reaches-agent "codex||unset|unset" "$(PATH="$work/bin:$PATH"; AGENT_MENU_ENTRY=leaked; eval "$line"; printf '%s|%s|%s' "$(cat "$work/marker")" "${AGENT_MENU_ENTRY-unset}" "${AGENT_MENU_MODE-unset}")"

# The pinned `+ new project` row (np has a new_project line; claude does not).
first="$(list_projects "$root" | head -1 | cut -f2)"
recent_before="$(cat "$(recent_file)")"
check session-new-project "cd -- '$root' && np --fixture-flag \"Create a new project in this folder.\"" "$(session np "$DOWN$DOWN${ENTER}${UP}${ENTER}")"
check session-new-project-screen "yes" "$(grep -qF '> + new project' "$work/screen" && echo yes || echo no)"
check session-new-project-not-recorded "$recent_before" "$(cat "$(recent_file)")"
check session-new-project-default-first "cd -- '$first' && np --fixture-flag" "$(session np "$DOWN$DOWN${ENTER}${ENTER}")"
check session-new-project-survives-filter "cd -- '$root' && np --fixture-flag \"Create a new project in this folder.\"" "$(session np "$DOWN$DOWN${ENTER}zzz${ENTER}")"
check session-new-project-hidden-in-resume "cd -- '$first' && np --fixture-flag --resume" "$(session np "$DOWN$DOWN${ENTER}${TAB}${UP}${ENTER}")"
session claude "$DOWN$DOWN${ENTER}${ESC}${ESC}" > /dev/null
check session-no-row-without-key "no" "$(grep -qF '+ new project' "$work/screen" && echo yes || echo no)"
# An empty projects root: the view still opens, with the pinned row selected.
mkdir -p "$work/empty-root" "$work/menu-empty"
printf 'projects_root: %s\nnp:\n  new_project: np {args} new\n' "$work/empty-root" > "$work/menu-empty/agents.yaml"
# The home screen is Home, Resume, Project... in either case; start_in: projects_root adds
# Projects root last and opens Resume in the projects root instead of the home folder. Home
# comes first, so it is the one selected when the menu opens.
check entries-default "home,resume,project" "$(bash "$scripts/agent-menu.sh" --entries | cut -f1 | paste -sd,)"
check entries-default-resume-home "resume	$HOME" "$(bash "$scripts/agent-menu.sh" --entries | grep '^resume')"
cp "$AGENT_MENU_DIR/agents.yaml" "$work/agents.base"
{ echo "start_in: projects_root"; cat "$work/agents.base"; } > "$AGENT_MENU_DIR/agents.yaml"
check entries-start-in-root "home	$HOME|resume	$root|project	$root|root	$root" "$(bash "$scripts/agent-menu.sh" --entries | paste -sd'|')"
check session-root-home-first "cd -- '$HOME' && claude --fixture-flag" "$(session claude "$ENTER")"
check session-root-screen "yes|yes" "$(grep -qF '> Home' "$work/screen" && echo yes || echo no)|$(grep -qF '   Projects root' "$work/screen" && echo yes || echo no)"
check session-root-resume "cd -- '$root' && codex resume --all $quoted" "$(session codex "$DOWN$ENTER")"
check session-root-project "cd -- '$root/gamma' && codex $quoted" "$(session codex "$DOWN$DOWN${ENTER}gam${ENTER}")"
check session-root-root "cd -- '$root' && claude --fixture-flag" "$(session claude "$DOWN$DOWN$DOWN$ENTER")"
{ echo "start_in: projects_root"; echo "projects_root: $work/nope"; grep -v '^projects_root:' "$work/agents.base"; } > "$AGENT_MENU_DIR/agents.yaml"
check entries-start-in-missing-root "home,resume,project|resume	$HOME" "$(bash "$scripts/agent-menu.sh" --entries | cut -f1 | paste -sd,)|$(bash "$scripts/agent-menu.sh" --entries | grep '^resume')"
# home_folder: the folder Home (and Resume with start_in home) starts in. Unset or empty it is
# the home folder. Set, its path is worked out from the text alone: --entries never creates it,
# and only a launch there makes it. Only ~, ~/ and a path starting with / are accepted; anything
# else is refused with one message and the home folder. It never moves Resume, Project or
# Projects root off the projects root under start_in: projects_root. HOME is a temp folder here.
cp "$work/agents.base" "$AGENT_MENU_DIR/agents.yaml"
check home-folder-unset "home	$HOME|resume	$HOME" "$(bash "$scripts/agent-menu.sh" --entries | head -2 | paste -sd'|')"
{ echo "home_folder:"; cat "$work/agents.base"; } > "$AGENT_MENU_DIR/agents.yaml"
check home-folder-empty "home	$HOME|resume	$HOME|$root" "$(bash "$scripts/agent-menu.sh" --entries | head -2 | paste -sd'|')|$(projects_root)"
mkdir -p "$work/hub-existing"
{ echo "home_folder: $work/hub-existing"; cat "$work/agents.base"; } > "$AGENT_MENU_DIR/agents.yaml"
check home-folder-existing "home	$work/hub-existing|resume	$work/hub-existing|project	$root" "$(bash "$scripts/agent-menu.sh" --entries | paste -sd'|')"
hub="$work/hub-missing/inner"
{ echo "start_in: projects_root"; echo "home_folder: \"$hub/\""; cat "$work/agents.base"; } > "$AGENT_MENU_DIR/agents.yaml"
check home-folder-start-in-root "home	$hub|resume	$root|project	$root|root	$root|no" "$(bash "$scripts/agent-menu.sh" --entries | paste -sd'|')|$([ -e "$work/hub-missing" ] && echo yes || echo no)"
check session-home-folder-root-resume "cd -- '$root' && codex resume --all $quoted|no" "$(session codex "$DOWN$ENTER")|$([ -e "$work/hub-missing" ] && echo yes || echo no)"
{ echo "start_in: home"; echo "home_folder: \"$hub/\""; cat "$work/agents.base"; } > "$AGENT_MENU_DIR/agents.yaml"
check home-folder-missing-dry-not-created "home	$hub|resume	$hub|project	$root|no" "$(bash "$scripts/agent-menu.sh" --entries | paste -sd'|')|$([ -e "$work/hub-missing" ] && echo yes || echo no)"
check session-home-folder-esc-not-created "|no" "$(session claude "$ESC")|$([ -e "$work/hub-missing" ] && echo yes || echo no)"
check session-home-folder-screen "yes" "$(grep -q "Home  *fresh session in $hub" "$work/screen" && echo yes || echo no)"
check session-home-folder-resume-created "cd -- '$hub' && codex resume --all $quoted|yes" "$(session codex "$DOWN$ENTER")|$([ -d "$hub" ] && echo yes || echo no)"
rm -rf "$work/hub-missing"
check session-home-folder-home-created "cd -- '$hub' && claude --fixture-flag|yes" "$(session claude "$ENTER")|$([ -d "$hub" ] && echo yes || echo no)"
{ echo "start_in: projects_root"; echo "home_folder: $hub"; cat "$work/agents.base"; } > "$AGENT_MENU_DIR/agents.yaml"
check session-home-folder-root-home "cd -- '$hub' && claude --fixture-flag" "$(session claude "$ENTER")"
{ echo "home_folder: ~/hub"; cat "$work/agents.base"; } > "$AGENT_MENU_DIR/agents.yaml"
check home-folder-tilde "home	$HOME/hub|resume	$HOME/hub|no" "$(bash "$scripts/agent-menu.sh" --entries | head -2 | paste -sd'|')|$([ -e "$HOME/hub" ] && echo yes || echo no)"
check session-home-folder-tilde-created "cd -- '$HOME/hub' && claude --fixture-flag|yes" "$(session claude "$ENTER")|$([ -d "$HOME/hub" ] && echo yes || echo no)"
{ echo "home_folder: ~"; cat "$work/agents.base"; } > "$AGENT_MENU_DIR/agents.yaml"
check home-folder-tilde-alone "home	$HOME|resume	$HOME" "$(bash "$scripts/agent-menu.sh" --entries | head -2 | paste -sd'|')"
# A file where the folder should be, or in its way: the launch says so and starts in $HOME.
: > "$work/hub-is-a-file"
for spot in "$work/hub-is-a-file" "$work/hub-is-a-file/sub"; do
  { echo "home_folder: $spot"; cat "$work/agents.base"; } > "$AGENT_MENU_DIR/agents.yaml"
  out="$(session claude "$ENTER" 2>"$work/home-folder-err")"
  check "session-home-folder-file-falls-back${spot#"$work/hub-is-a-file"}" "cd -- '$HOME' && claude --fixture-flag|yes" "$out|$(grep -q "could not use the home_folder $spot (a file has that name\|could not use the home_folder $spot (it cannot be created" "$work/home-folder-err" && echo yes || echo no)"
done
# Refused forms: nothing created, one message naming the value and the accepted forms.
for bad in chats ./chats 'hub2/inner' '$HOME/chats' '~bob/x' '%USERPROFILE%\chats' 'D:chats'; do
  { echo "home_folder: $bad"; cat "$work/agents.base"; } > "$AGENT_MENU_DIR/agents.yaml"
  before="$(ls -A "$HOME" "$work" | paste -sd'|')"
  out="$(bash "$scripts/agent-menu.sh" --entries 2>"$work/home-folder-err" | head -2 | paste -sd'|')"
  sout="$(session claude "$ENTER" 2>/dev/null)"
  after="$(ls -A "$HOME" "$work" | grep -v '^keys$\|^screen$' | paste -sd'|')"
  before="$(printf '%s\n' "$before" | tr '|' '\n' | grep -v '^keys$\|^screen$' | paste -sd'|')"
  check "home-folder-refused $bad" "home	$HOME|resume	$HOME|1|yes|cd -- '$HOME' && claude --fixture-flag|same" \
    "$out|$(grep -c . "$work/home-folder-err")|$(grep -qF "home_folder '$bad' is not a folder path the menu accepts (use ~, ~/<folder>, or a full path starting with /); starting in $HOME instead" "$work/home-folder-err" && echo yes || echo no)|$sout|$([ "$before" = "$after" ] && echo same || echo "changed: $after")"
done
cp "$work/agents.base" "$AGENT_MENU_DIR/agents.yaml"
check session-new-project-empty-root "cd -- '$work/empty-root' && np new" "$(AGENT_MENU_DIR="$work/menu-empty" session np "$DOWN$DOWN${ENTER}${ENTER}")"

# --- 4b. The session list: fake Claude Code session files in a temp config dir. The temp
# folder check is pointed at a fixture folder, since the whole test lives in a temp dir.
export CLAUDE_CONFIG_DIR="$work/claude" AGENT_MENU_TEMP_DIR="$work/fake-temp"
P="$CLAUDE_CONFIG_DIR/projects"
mkdir -p "$work/fake-temp/x"
jesc() { local s="${1//\\/\\\\}"; printf '%s' "${s//\"/\\\"}"; }
sess() { # sess <folder> <id> <touch-stamp> <line>...: one session file, newline after each line
  local d="$P/$1" id="$2" t="$3"; shift 3
  mkdir -p "$d"; printf '%s\n' "$@" > "$d/$id.jsonl"; touch -t "$t" "$d/$id.jsonl"
}
uline() { # uline <cwd> <content-json> [branch]: a user line carrying the folder
  printf '{"parentUuid":null,"isSidechain":false,"type":"user","message":{"role":"user","content":%s},"uuid":"u1","cwd":"%s","sessionId":"x","version":"2.1.290","gitBranch":"%s"}' "$2" "$(jesc "$1")" "${3:-}"
}
mline() { printf '{"type":"mode","mode":"normal","sessionId":"x"}'; }
aline() { printf '{"parentUuid":"u1","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"ok"}]},"cwd":"%s","sessionId":"x"}' "$(jesc "$1")"; }
long="01234567890123456789012345678901234567890123456789012345678901234567890123456789"
sess f-alpha s-ai 202601010900 "$(mline)" "$(uline "$root/alpha" '"first prompt"' feature/x)" "$(aline "$root/alpha")" \
  '{"type":"ai-title","aiTitle":"Old title","sessionId":"x"}' '{"type":"last-prompt","lastPrompt":"later prompt","sessionId":"x"}' \
  '{"type":"ai-title","aiTitle":"Second title","sessionId":"x"}' '{"type":"ai-title","aiTitle":"Second title","sessionId":"x"}'
sess f-gamma s-noai 202601010800 "$(mline)" "$(uline "$root/gamma" '"first gamma prompt"' HEAD)" \
  '{"type":"last-prompt","lastPrompt":"an earlier prompt","sessionId":"x"}' '{"type":"last-prompt","lastPrompt":"the last prompt","sessionId":"x"}'
sess f-root s-array 202601010700 '{"type":"queue-operation","operation":"enqueue","sessionId":"x"}' \
  "$(uline "$root" '[{"type":"text","text":"array text  with\nnewline"},{"type":"text","text":"second block"}]')"
sess f-delta s-multi 202601010600 "$(mline)" "$(uline "$root/delta" '"multi first"')" "$(aline "$root/delta")" "$(uline "$root/alpha" '"resumed elsewhere"')" "$(aline "$root/alpha")"
sess f-beta s-partial 202601010500 "$(uline "$root/Beta" '"partial"')" '{"type":"ai-title","aiTitle":"Complete title","sessionId":"x"}'
printf '%s' '{"type":"ai-title","aiTitle":"cut of' >> "$P/f-beta/s-partial.jsonl"; touch -t 202601010500 "$P/f-beta/s-partial.jsonl"
sess f-alpha s-long 202601010400 "$(uline "$root/alpha" '"long"')" "{\"type\":\"ai-title\",\"aiTitle\":\"$long\",\"sessionId\":\"x\"}"
sess f-alpha s-escape 202601010300 "$(uline "$root/alpha" '"esc"')" '{"type":"ai-title","aiTitle":"say \"hi\" \\ tab\u0009end","sessionId":"x"}'
sess f-temp s-temp 202601011000 "$(uline "$work/fake-temp/x" '"in temp"')"
sess f-alpha s-nouser 202601010950 "$(mline)" "{\"type\":\"attachment\",\"cwd\":\"$(jesc "$root/alpha")\",\"sessionId\":\"x\"}" '{"type":"ai-title","aiTitle":"No user","sessionId":"x"}'
sess f-gone s-gone 202601010850 "$(uline "$work/deleted-folder" '"gone"')"
mkdir -p "$P/f-alpha/s-ai/subagents"
printf '%s\n' "$(uline "$root/alpha" '"subagent"')" > "$P/f-alpha/s-ai/subagents/agent-1.jsonl"; touch -t 202601011100 "$P/f-alpha/s-ai/subagents/agent-1.jsonl"
echo "not a session" > "$P/f-alpha/notes.txt"
expected="s-ai	$root/alpha	feature/x	Second title
s-noai	$root/gamma		the last prompt
s-array	$root		array text with newline
s-multi	$root/delta		multi first
s-partial	$root/Beta		Complete title
s-long	$root/alpha		${long:0:57}...
s-escape	$root/alpha		say \"hi\" \\ tab end"
got="$(bash "$scripts/agent-menu.sh" --sessions claude)"
check sessions-list "$expected" "$got"
check sessions-ids "s-ai,s-noai,s-array,s-multi,s-partial,s-long,s-escape" "$(printf '%s\n' "$got" | cut -f1 | paste -sd,)"
check sessions-cap "2" "$(list_sessions 2 | wc -l | tr -d ' ')"
check sessions-off-for-codex "" "$(bash "$scripts/agent-menu.sh" --sessions codex)"
check sessions-folder-relative "alpha|$root|$work/elsewhere" "$(session_folder "$root/alpha" "$root")|$(session_folder "$root" "$root")|$(session_folder "$work/elsewhere" "$root")"
check sessions-age "now|5m|3h|2d|3w" "$(format_age 30)|$(format_age 300)|$(format_age 10800)|$(format_age 172800)|$(format_age 1900000)"
check sessions-unescape 'a "q" \ b c?ZZd' "$(json_unescape 'a \"q\" \\ b\nc\uZZd')"
check session-resume-original "cd -- '$root/alpha' && claude --fixture-flag --resume s-ai" "$(session claude "$DOWN$ENTER$ENTER")"
check session-resume-screen "yes" "$(grep -q 'RESUME a chat from any folder' "$work/screen" && echo yes || echo no)"
check session-resume-filter "cd -- '$root/gamma' && claude --fixture-flag --resume s-noai" "$(session claude "$DOWN${ENTER}last$ENTER")"
check session-resume-root "cd -- '$root' && claude --fixture-flag --resume s-array" "$(session claude "$DOWN${ENTER}array$ENTER")"
check session-resume-move "cd -- '$root/delta' && claude --fixture-flag --resume s-multi" "$(session claude "$DOWN$ENTER$DOWN$DOWN$DOWN$UP$DOWN$ENTER")"
check session-resume-other-folder "cd -- '$root/gamma' && claude --fixture-flag --resume s-ai" "$(session claude "$DOWN$ENTER${TAB}gam$ENTER")"
check session-resume-other-screen "yes" "$(grep -q 'REOPEN in a folder' "$work/screen" && echo yes || echo no)"
check session-resume-escape "" "$(session claude "$DOWN$ENTER$TAB")"
recent_before="$(cat "$(recent_file)")"
session claude "$DOWN$ENTER${TAB}gam$ENTER" > /dev/null
check session-resume-not-recorded "$recent_before" "$(cat "$(recent_file)")"
# Opting in another block, opting out the claude block, and an empty store.
awk '{ print } $0 == "codex:" { print "  session_list: claude" } $0 == "claude:" { print "  session_list: off" }' "$work/agents.base" > "$AGENT_MENU_DIR/agents.yaml"
check session-list-opt-in "cd -- '$root/alpha' && codex resume $quoted s-ai" "$(session codex "$DOWN$ENTER$ENTER")"
check session-list-opt-out "cd -- '$HOME' && claude --fixture-flag --resume" "$(session claude "$DOWN$ENTER")"
cp "$work/agents.base" "$AGENT_MENU_DIR/agents.yaml"
mkdir -p "$work/claude-empty/projects"
check session-list-empty-falls-back "cd -- '$HOME' && claude --fixture-flag --resume" "$(CLAUDE_CONFIG_DIR="$work/claude-empty" session claude "$DOWN$ENTER")"
check session-list-missing-store-falls-back "cd -- '$HOME' && claude --fixture-flag --resume" "$(CLAUDE_CONFIG_DIR="$work/no-claude" session claude "$DOWN$ENTER")"

# --- 4b2. Chats open in another tab: fixture open-chat records beside a fake process snapshot
# (AGENT_MENU_PROCESS_SNAPSHOT). Each record is open only while it is its chat process's
# newest, has no end, and a live process has its chat_pid and chat_start.
printf '%s\n' "7000	1	2026-11-29T09:00:00.000Z" "9101	8101	2026-11-29T10:00:00.400Z" "9102	8102	2026-11-29T10:00:02.000Z" \
  "9104	8104	2026-11-29T11:00:00.000Z" "9105	8105	2026-11-29T10:00:05.000Z" "8101	7000	-" "8102	7000	-" "8104	7000	-" \
  "8105	7000	-" "501	9105	2026-11-29T10:30:00.000Z" "500	501	2026-11-29T10:30:01.000Z" > "$work/snapshot.tsv"
# 9101 and 9102 are chats (9101's record has whole seconds), 9104 got a closed chat's pid back,
# and 9105 is a chat above the menu's own process 500 (the current tab).
export AGENT_MENU_PROCESS_SNAPSHOT="$work/snapshot.tsv"
ocrec() { # ocrec <dir> <id> <chat pid> <chat start> <last start> [<end>]: one open-chat record
  local end=null reason=null
  [ -z "${6:-}" ] || { end="\"$6\""; reason='"prompt_input_exit"'; }
  mkdir -p "$1"
  printf '{\n  "version": 1,\n  "session_id": "%s",\n  "harness": "claude",\n  "folder": "%s",\n  "entry": "claude",\n  "mode": null,\n  "first_start": "2026-11-29T10:00:01.000Z",\n  "last_start": "%s",\n  "last_start_source": "startup",\n  "chat_pid": %s,\n  "chat_start": "%s",\n  "warp_pid": 7000,\n  "warp_start": "2026-11-29T09:00:00.000Z",\n  "end": %s,\n  "end_reason": %s\n}\n' \
    "$2" "$(jesc "$root")" "$5" "$3" "$4" "$end" "$reason" > "$1/$2.json"
}
open_list() { open_chat_ids "$1" "${2:-12345}" | LC_ALL=C sort | paste -sd, -; }
# Two chats open, one just closed: the two are marked, the closed one is the top unmarked row
# and the row the list starts on, so Enter alone reopens it.
oc="$AGENT_MENU_DIR/open-chats"
ocrec "$oc" s-ai 9101 2026-11-29T10:00:00.000Z 2026-11-29T10:00:01.000Z
ocrec "$oc" s-noai 9102 2026-11-29T10:00:02.000Z 2026-11-29T10:00:03.000Z
ocrec "$oc" s-array 9103 2026-11-29T10:00:04.000Z 2026-11-29T10:00:05.000Z 2026-11-29T10:20:00.000Z
check open-two-open-one-closed "s-ai	$root/alpha	feature/x	(open) Second title
s-noai	$root/gamma		(open) the last prompt
s-array	$root		array text with newline
$(printf '%s\n' "$expected" | tail -n 4)" "$(bash "$scripts/agent-menu.sh" --sessions claude)"
check open-ids "s-ai,s-noai" "$(open_list "$oc")"
check session-open-starts-on-closed "cd -- '$root' && claude --fixture-flag --resume s-array" "$(session claude "$DOWN$ENTER$ENTER")"
check session-open-marked-screen "yes" "$(grep -qF '(open) Second title' "$work/screen" && grep -qF '(open) the last prompt' "$work/screen" && echo yes || echo no)"
# Picking an open chat asks first: any key but y goes back to the list, y opens it anyway,
# with Enter in its own folder or with Tab in another.
check session-open-asks-then-back "cd -- '$root' && claude --fixture-flag --resume s-array" "$(session claude "$DOWN$ENTER$UP$UP${ENTER}n$DOWN$DOWN$ENTER")"
check session-open-asks-screen "yes" "$(grep -qF 'this chat is open in another tab' "$work/screen" && echo yes || echo no)"
check session-open-confirmed "cd -- '$root/alpha' && claude --fixture-flag --resume s-ai" "$(session claude "$DOWN$ENTER$UP$UP${ENTER}y")"
check session-open-tab-confirmed "cd -- '$root/gamma' && claude --fixture-flag --resume s-ai" "$(session claude "$DOWN$ENTER$UP$UP${TAB}ygam$ENTER")"
# A /clear or in-chat /resume in one tab: the older session id of the same chat process is
# superseded, not open; the tab's newest id is.
ocrec "$work/oc-superseded" s-old 9102 2026-11-29T10:00:02.000Z 2026-11-29T10:01:00.000Z
ocrec "$work/oc-superseded" s-new 9102 2026-11-29T10:00:02.000Z 2026-11-29T10:05:00.000Z
check open-superseded "s-new" "$(open_list "$work/oc-superseded")"
# A dead process with no end (Warp cut off, or a failed end hook): not open.
ocrec "$work/oc-dead" s-dead 9103 2026-11-29T10:00:04.000Z 2026-11-29T10:00:05.000Z
check open-dead-process "" "$(open_list "$work/oc-dead")"
# The chat's pid reused by a later process (start time an hour off): not open.
ocrec "$work/oc-reused" s-reused 9104 2026-11-29T10:00:00.000Z 2026-11-29T10:00:01.000Z
check open-pid-reused "" "$(open_list "$work/oc-reused")"
# An end recorded while the process lingers: closed, not open.
ocrec "$work/oc-ended" s-ended 9102 2026-11-29T10:00:02.000Z 2026-11-29T10:00:03.000Z 2026-11-29T10:10:00.000Z
check open-ended-alive "" "$(open_list "$work/oc-ended")"
# The chat in the current tab's own ancestry is never marked; seen from elsewhere it is.
ocrec "$work/oc-self" s-self 9105 2026-11-29T10:00:05.000Z 2026-11-29T10:00:06.000Z
check open-own-ancestry "|s-self" "$(open_list "$work/oc-self" 500)|$(open_list "$work/oc-self" 12345)"
# No records folder: nothing is marked and the list is as before.
rm -rf "$oc"
check open-no-records-folder "|$expected" "$(open_list "$oc")|$(bash "$scripts/agent-menu.sh" --sessions claude)"
unset AGENT_MENU_PROCESS_SNAPSHOT

# --- 4c. Modes. No mode lines: no modes, --modes prints nothing, lines unchanged, no mode row.
check modes-none "||" "$(agent_modes claude)|$(selected_mode claude)|$(bash "$scripts/agent-menu.sh" --modes claude)"
check modes-none-print "claude --fixture-flag --resume" "$(bash "$scripts/agent-menu.sh" --print claude resume)"
session claude "$ESC" > /dev/null
check modes-none-no-row "no" "$(grep -qF ' mode  ' "$work/screen" && echo yes || echo no)"
# A block with modes: the first uses the block's lines; the second overrides new, resume,
# new_project and sessions; its lines get args only where they say {args}.
alt="alt.example/v1"; alt_store="$work/claude-alt/projects"
{
  cat "$work/agents.base"
  echo "mc:"; echo "  args: --fixture-flag"; echo "  new: mc {args}"; echo "  resume: mc {args} --resume"
  echo '  new_project: mc {args} "Create."'; echo "  session_list: claude"
  echo "  mode: First"; echo "  mode: $alt"; echo "  mode: First"
  echo "  $alt.new: alt-launch"; echo "  $alt.resume: alt-launch --resume"
  echo "  $alt.new_project: alt-launch {args} \"Create.\""; echo "  $alt.sessions: \"$alt_store\""
} > "$AGENT_MENU_DIR/agents.yaml"
check modes-parsed-in-order "First|$alt" "$(agent_modes mc | paste -sd'|')"
check modes-key-with-slash-and-dots "\"$alt_store\"" "$(cfg_get mc "$alt.sessions")"
check modes-first-uses-block "mc --fixture-flag|mc --fixture-flag --resume" "$(agent_command mc new First)|$(agent_command mc resume First)"
check modes-override-new "alt-launch" "$(agent_command mc new "$alt")"
check modes-override-resume "alt-launch --resume" "$(agent_command mc resume "$alt")"
check modes-resume-all-follows-mode "alt-launch --resume" "$(agent_command mc resume_all "$alt")"
check modes-override-new-project-args 'alt-launch --fixture-flag "Create."' "$(agent_command mc new_project "$alt")"
check modes-sessions-dir "$alt_store|$(claude_projects_dir)" "$(sessions_dir mc "$alt")|$(sessions_dir mc First)"
check modes-next-wraps "$alt|First|First" "$(next_mode mc First)|$(next_mode mc "$alt")|$(next_mode mc gone)"
check modes-memory-default-first "First" "$(selected_mode mc)"
save_mode mc "$alt"; save_mode other x; save_mode mc "$alt"
check modes-memory-saved "$alt" "$(selected_mode mc)"
check modes-memory-one-line-per-agent "2|mc	$alt" "$(wc -l < "$(mode_file)" | tr -d ' ')|$(head -1 "$(mode_file)")"
check modes-menu-print-remembered "alt-launch" "$(bash "$scripts/agent-menu.sh" --print mc new)"
check modes-menu-print-mode-param "mc --fixture-flag" "$(bash "$scripts/agent-menu.sh" --mode first --print mc new)"
check modes-menu-mode-param-not-saved "$alt" "$(selected_mode mc)"
check modes-menu-unknown-mode "1|agent-menu: the 'mc' block has no mode 'nope' (modes: First, $alt)" "$(e="$(bash "$scripts/agent-menu.sh" --mode nope --print mc new 2>&1 >/dev/null)"; echo "$?|$e")"
check modes-menu-modes "First		$(claude_projects_dir)|$alt	*	$alt_store" "$(bash "$scripts/agent-menu.sh" --modes mc | paste -sd'|')"
mkdir -p "$alt_store/f-alt"; uline "$root/gamma" '"alt prompt"' > "$alt_store/f-alt/s-alt.jsonl"; echo >> "$alt_store/f-alt/s-alt.jsonl"
check modes-sessions-from-mode-store "s-alt	$root/gamma		alt prompt" "$(bash "$scripts/agent-menu.sh" --sessions mc)"
check modes-sessions-default-store "7|s-ai" "$(bash "$scripts/agent-menu.sh" --mode First --sessions mc | wc -l | tr -d ' ')|$(bash "$scripts/agent-menu.sh" --mode First --sessions mc | head -1 | cut -f1)"
check modes-list-pinned-row-follows-mode "+ new project" "$(bash "$scripts/agent-menu.sh" --list mc | head -1 | cut -f1)"
# Scripted sessions: the remembered mode's lines, M on the home screen cycles and is
# remembered, Shift+M in the session list switches stores, lower-case m filters there.
check modes-session-new-remembered "cd -- '$HOME' && alt-launch" "$(session mc "$ENTER")"
check modes-session-marker-mode "cd -- '$HOME' && export AGENT_MENU_ENTRY='mc' AGENT_MENU_MODE='$alt' && alt-launch" "$(session_raw mc "$ENTER" | head -1)"
check modes-session-row-drawn "yes" "$(grep -qF "[$alt]" "$work/screen" && grep -qF 'M mode' "$work/screen" && echo yes || echo no)"
check modes-session-m-cycles "cd -- '$HOME' && mc --fixture-flag" "$(session mc "m$ENTER")"
check modes-session-m-saved "First" "$(selected_mode mc)"
check modes-session-resume-default-store "cd -- '$root/alpha' && mc --fixture-flag --resume s-ai" "$(session mc "$DOWN$ENTER$ENTER")"
check modes-session-shift-m-switches-store "cd -- '$root/gamma' && alt-launch --resume s-alt" "$(session mc "$DOWN${ENTER}M$ENTER")"
check modes-session-shift-m-saved "$alt" "$(selected_mode mc)"
check modes-session-project-shift-m "cd -- '$(list_projects "$root" | head -1 | cut -f2)' && mc --fixture-flag --resume" "$(session mc "$DOWN$DOWN${ENTER}M$TAB$ENTER")"
check modes-session-lower-m-filters "cd -- '$root/gamma' && mc --fixture-flag" "$(session mc "$DOWN$DOWN${ENTER}gamm$ENTER")"
cp "$work/agents.base" "$AGENT_MENU_DIR/agents.yaml"; rm -f "$(mode_file)"
unset CLAUDE_CONFIG_DIR AGENT_MENU_TEMP_DIR

# --- 4d. The restore at a fresh Warp start (restore-open.sh), in its own temp folders: the
# fresh-start check against an injected ancestry and stored state, the first-restore limit,
# the generated tab configs (then run against a probe), the order, nothing due, chats that
# cannot come back, the two-tab race, the CLAUDE* and ANTHROPIC* strip, the reopen stamp,
# the restore log, the gone sweep at menu start, and a stub opener that records each link
# instead of opening Warp.
. "$scripts/restore-open.sh"
menu_saved="$AGENT_MENU_DIR"; tabs_saved="$WARP_TAB_CONFIGS_DIR"
rw="$work/restore"
export AGENT_MENU_DIR="$rw/menu" WARP_TAB_CONFIGS_DIR="$rw/tab_configs"
oc="$AGENT_MENU_DIR/open-chats"; anc="$rw/ancestry.tsv"; links="$rw/links.log"; plog="$rw/probe.log"
mkdir -p "$oc" "$WARP_TAB_CONFIGS_DIR"
# The probe stands in for the agent: its folder, the two markers and its arguments.
printf '%s\n' '#!/usr/bin/env bash' 'log="$1"; shift' \
  'printf "%s|%s|%s|%s\n" "$PWD" "${AGENT_MENU_ENTRY:-}" "${AGENT_MENU_MODE:-}" "$*" >> "$log"' > "$rw/probe.sh"
# The stub opener: the link, whether its config exists, any CLAUDE* or ANTHROPIC* variable it
# can see, and one other variable that must get through.
printf '%s\n' '#!/usr/bin/env bash' 'cfg="$WARP_TAB_CONFIGS_DIR/${1#warp://tab_config/}.toml"' \
  'leak="$(env | awk -F= '"'"'/^(CLAUDE|ANTHROPIC)/ { printf "%s%s", (n++ ? "," : ""), $1 }'"'"')"' \
  'printf "%s|%s|%s|%s\n" "$1" "$([ -f "$cfg" ] && echo yes || echo no)" "$leak" "${RESTORE_TEST_KEEP:-}" >> "$RESTORE_TEST_LINK_LOG"' > "$rw/opener.sh"
chmod +x "$rw/probe.sh" "$rw/opener.sh"
export AGENT_MENU_ANCESTRY="$anc" AGENT_MENU_OPEN_LINK="$rw/opener.sh" RESTORE_TEST_LINK_LOG="$links" RESTORE_TEST_KEEP=kept
rt() { printf '2026-11-20T%sZ' "$1"; }
set_ancestry() { # set_ancestry [<warp pid> <warp start> [<name>]]: the menu's parent upward
  { printf '8000\tbash\t%s\n' "$(rt 07:00:00.000)"
    [ -z "${1:-}" ] || printf '%s\t%s\t%s\n' "$1" "${3:-warp}" "$2"
    printf '1\tinit\t%s\n' "$(rt 05:00:00.000)"; } > "$anc"
}
rchat=6000
rrec() { # rrec <id> <folder> <first start> <warp pid> <warp start> [<end> [<entry> [<mode> [<harness>]]]]
  local end=null reason=null entry="${7:-claude}" mode=null
  [ -z "${6:-}" ] || { end="\"$6\""; reason='"other"'; }
  [ -z "${8:-}" ] || mode="\"$8\""
  rchat=$((rchat + 1))
  printf '{\n  "version": 1,\n  "session_id": "%s",\n  "harness": "%s",\n  "folder": "%s",\n  "entry": "%s",\n  "mode": %s,\n  "first_start": "%s",\n  "last_start": "%s",\n  "last_start_source": "startup",\n  "chat_pid": %s,\n  "chat_start": "%s",\n  "warp_pid": %s,\n  "warp_start": "%s",\n  "end": %s,\n  "end_reason": %s\n}\n' \
    "$1" "${9:-claude}" "$(jesc "$2")" "$entry" "$mode" "$3" "$3" "$rchat" "$3" "$4" "$5" "$end" "$reason" > "$oc/$1.json"
}
clear_restore() {
  rm -rf "$oc" "$WARP_TAB_CONFIGS_DIR" "$links" "$plog" "$AGENT_MENU_DIR"/restore-*
  mkdir -p "$oc" "$WARP_TAB_CONFIGS_DIR"
}
joined() { ls -A "$1" 2>/dev/null | paste -sd, -; }
nlines() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }
w0s="$(rt 06:00:00.000)"; w1s="$(rt 08:00:00.000)"; w2s="$(rt 10:00:00.000)"
fa="$rw/work/a folder"; fb="$rw/work/it's b"; fc="$rw/work/c"
mkdir -p "$fa" "$fb" "$fc"
# Two entries: claude, and claude-alt, an entry that signs in as another account, with a mode.
{
  echo "claude:"; echo "  args: --fixture-flag"; echo "  new: claude {args}"; echo "  resume: '$rw/probe.sh' '$plog' claude {args} --resume"
  echo "claude-alt:"; echo "  new: alt-launcher"; echo "  resume: '$rw/probe.sh' '$plog' alt-launcher --resume"
  echo "  mode: default"; echo "  mode: alt.example/v1"; echo "  alt.example/v1.resume: '$rw/probe.sh' '$plog' alt-mode-launcher {args} --resume"
  echo "codex:"; echo "  args: --no-daemon --fixture-codex"; echo "  resume: '$rw/probe.sh' '$plog' codex resume {args}"
} > "$AGENT_MENU_DIR/agents.yaml"
exec 3>"$rw/screen"

# Fresh start or not: the stored Warp against the one above the menu.
set_ancestry
check restore-not-in-warp "1" "$(ro_fresh_warp; echo $?)"
set_ancestry 2000 "$w2s"
check restore-fresh-no-state "0|2000|$w2s|0" "$(ro_fresh_warp; echo "$?|$RO_WARP_PID|$RO_WARP_START|$RO_HAD_STATE")"
ro_write_state 1000 "$w1s"
check restore-fresh-earlier-warp "0|2000|1" "$(ro_fresh_warp; echo "$?|$RO_WARP_PID|$RO_HAD_STATE")"
ro_write_state 2000 "$w2s"
check restore-not-fresh-same-warp "1" "$(ro_fresh_warp; echo $?)"
ro_write_state 2000 "$w1s"
check restore-fresh-pid-reused "0" "$(ro_fresh_warp; echo $?)"
ro_write_state 2000 "$(rt 10:00:01.500)"
check restore-not-fresh-whole-seconds "1" "$(ro_fresh_warp; echo $?)"
set_ancestry 2000 "$w2s" "/Applications/Warp.app/Contents/MacOS/stable"
check restore-warp-app-bundle "0|2000" "$(ro_menu_warp; echo "$?|$RO_WARP_PID")"
check restore-running-needs-warp "1" "$(ro_warp_running 8000 1795158000000; echo $?)"
ro_write_state 2000 "$w2s"
check restore-state-round-trip "2000	$w2s|2000|$w2s" "$(cat "$(ro_state_path)")|$(ro_read_state; echo "$RO_STATE_PID|$RO_STATE_START")"
echo "not a state" > "$(ro_state_path)"
check restore-state-garbage "1" "$(ro_read_state; echo $?)"
check restore-lock-once "0|1" "$(ro_enter_lock 4242 123; echo "$?|$(ro_enter_lock 4242 123; echo $?)")"

# Three chats due back from the last Warp, one closed with its X before the quit, one running
# in this Warp already. The files sort in another order than the chats were first opened.
new_three_due() {
  clear_restore
  ro_write_state 1000 "$w1s"
  rrec zz-a "$fa" "$(rt 08:10:00.000)" 1000 "$w1s" "$(rt 09:00:00.000)"
  rrec mm-b "$fb" "$(rt 08:20:00.000)" 1000 "$w1s" "$(rt 09:00:00.100)" claude-alt alt.example/v1
  rrec aa-c "$fc" "$(rt 08:30:00.000)" 1000 "$w1s" "$(rt 09:00:00.200)"
}
set_ancestry 2000 "$w2s"
new_three_due
ro_iso_ms "$w1s"; : > "$AGENT_MENU_DIR/restore-1000-$REPLY.lock"
rrec x-closed "$fc" "$(rt 08:05:00.000)" 1000 "$w1s" "$(rt 08:40:00.000)"
rrec r-running "$fa" "$(rt 10:05:00.000)" 2000 "$w2s"
running_text="$(cat "$oc/r-running.json")"
echo "a leftover" > "$WARP_TAB_CONFIGS_DIR/agent-menu-reopen-old.toml"
echo "a standing config" > "$WARP_TAB_CONFIGS_DIR/claude.toml"
export CLAUDE_CODE_CHILD_SESSION=1 ANTHROPIC_FIXTURE_VALUE=x
started=$SECONDS
ro_start_restore "$scripts"; rc=$?
elapsed=$((SECONDS - started))
check restore-first-chat-here "0|zz-a|$fa|claude||'$rw/probe.sh' '$plog' claude --fixture-flag --resume zz-a" "$rc|$RO_ID|$RO_DIR|$RO_ENTRY|$RO_MODE|$RO_LINE"
check restore-links-in-order "warp://tab_config/agent-menu-reopen-mm-b|yes||kept
warp://tab_config/agent-menu-reopen-aa-c|yes||kept" "$(cat "$links")"
check restore-links-apart "yes" "$([ "$elapsed" -ge 1 ] && echo yes || echo no)"
check restore-strip-put-back "1|x" "${CLAUDE_CODE_CHILD_SESSION:-}|${ANTHROPIC_FIXTURE_VALUE:-}"
unset CLAUDE_CODE_CHILD_SESSION ANTHROPIC_FIXTURE_VALUE
check restore-state-stored "2000	$w2s" "$(cat "$(ro_state_path)")"
ro_iso_ms "$w2s"
check restore-lock-kept-old-cleared "restore-2000-$REPLY.lock" "$(cd "$AGENT_MENU_DIR" && ls restore-*.lock | paste -sd, -)"
check restore-pruned-once "aa-c.json,mm-b.json,r-running.json,zz-a.json|yes|yes" "$(joined "$oc")|$(grep -q '"end": null,' "$oc/zz-a.json" && echo yes || echo no)|$([ "$(cat "$oc/r-running.json")" = "$running_text" ] && echo yes || echo no)"
# Each chat reopened moves to the new Warp at once (the reopen stamp), before its own
# SessionStart, and the restore is logged: one block, a line per record, no folder.
rfield() { sed -n "s/^  \"$2\": \(.*\)\$/\1/p" "$oc/$1.json" | sed 's/,$//'; }
check restore-stamps-reopened "zz-a:2000:\"$w2s\":\"reopen\":null:null|mm-b:2000:\"$w2s\":\"reopen\":null:null|aa-c:2000:\"$w2s\":\"reopen\":null:null|yes" \
  "$(for n in zz-a mm-b aa-c; do printf '%s:%s:%s:%s:%s:%s|' "$n" "$(rfield $n warp_pid)" "$(rfield $n warp_start)" "$(rfield $n last_start_source)" "$(rfield $n end)" "$(rfield $n end_reason)"; done)$([[ "$(rfield zz-a last_start)" > "$(rfield zz-a first_start)" ]] && echo yes || echo no)"
rlog="$AGENT_MENU_DIR/restore-log.txt"
check restore-log-written "12|yes|x-closed:closed,zz-a:due,mm-b:due,aa-c:due,r-running:current|no" \
  "$(nlines "$rlog")|$(head -1 "$rlog" | grep -Eq '^restore [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z warp 2000$' && echo yes || echo no)|$(grep "^$TAB" "$rlog" | awk -F '\t' '{ printf "%s%s:%s", (NR > 1 ? "," : ""), $2, $4 }')|$(grep -qF "$rw" "$rlog" && echo yes || echo no)"
# The restore's own steps in the last block, each `<step> <time> <what>`, the time dropped here.
log_steps() {
  awk '/^restore / { n = 0; delete s; next } /^\t/ { next }
    { if (match($0, /^[^ ]+ [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]\.[0-9][0-9][0-9]Z /)) { split($0, w, " "); r = w[1] " " substr($0, RLENGTH + 1) } else r = "BAD " $0; s[++n] = r }
    END { for (i = 1; i <= n; i++) printf "%s%s", (i > 1 ? "|" : ""), s[i] }' "$rlog"
}
check restore-log-normal-path "probe dev.warp.Warp cannot-tell|path normal|link mm-b|link aa-c|here zz-a|done stamped=zz-a,mm-b,aa-c warp=2000 recorded=2000" "$(log_steps)"
check restore-tab-configs-written "agent-menu-reopen-aa-c.toml,agent-menu-reopen-mm-b.toml,claude.toml" "$(joined "$WARP_TAB_CONFIGS_DIR")"
cfg_b="$WARP_TAB_CONFIGS_DIR/agent-menu-reopen-mm-b.toml"
toml_value() { sed -n "s/^$2 = \[\{0,1\}\"\(.*\)\"\]\{0,1\}\$/\1/p" "$1" | sed 's/\\\(.\)/\1/g'; }
cmd_b="$(toml_value "$cfg_b" commands)"
want_b="rm -f -- $(shell_quote "$cfg_b"); cd -- $(shell_quote "$fb") && export AGENT_MENU_ENTRY='claude-alt' AGENT_MENU_MODE='alt.example/v1' && '$rw/probe.sh' '$plog' alt-mode-launcher --resume mm-b; unset AGENT_MENU_ENTRY AGENT_MENU_MODE"
check restore-config-command "$want_b" "$cmd_b"
check restore-config-deletes-itself-first "yes" "$(case "$cmd_b" in "rm -f -- $(shell_quote "$cfg_b"); "*) echo yes ;; *) echo no ;; esac)"
check restore-config-fields "it's b|$fb|yes" "$(toml_value "$cfg_b" name)|$(toml_value "$cfg_b" directory)|$(grep -qx '\[\[panes\]\]' "$cfg_b" && grep -qx 'type = "terminal"' "$cfg_b" && echo yes || echo no)"
# Each config's command, run as a Warp tab runs it, against the probe.
cmd_c="$(toml_value "$WARP_TAB_CONFIGS_DIR/agent-menu-reopen-aa-c.toml" commands)"
( eval "$cmd_b" ); ( eval "$cmd_c" )
check restore-config-runs "$fb|claude-alt|alt.example/v1|alt-mode-launcher --resume mm-b
$fc|claude||claude --fixture-flag --resume aa-c" "$(cat "$plog")"
check restore-config-gone-after-run "claude.toml" "$(joined "$WARP_TAB_CONFIGS_DIR")"
# A further tab: the stored Warp is this one, so the normal menu, and nothing else opens.
check restore-further-tab-normal-menu "1|2" "$(ro_start_restore "$scripts"; echo "$?|$(nlines "$links")")"

# The menu itself: on a fresh start it reopens the others and prints the first chat's launch,
# with the markers, instead of drawing the menu.
new_three_due
out="$(session_raw claude "$ESC")"
check restore-menu-prints-first-chat "cd -- $(shell_quote "$fa") && export AGENT_MENU_ENTRY='claude' AGENT_MENU_MODE='' && '$rw/probe.sh' '$plog' claude --fixture-flag --resume zz-a
unset AGENT_MENU_ENTRY AGENT_MENU_MODE" "$out"
check restore-menu-opened-others "2|yes" "$(nlines "$links")|$(grep -qF 'agent-menu: reopening 3 chat(s)' "$work/screen" && echo yes || echo no)"
( eval "$out" )
check restore-menu-line-runs "$fa|claude||claude --fixture-flag --resume zz-a" "$(cat "$plog")"
check restore-menu-next-tab "" "$(session claude "$ESC")"

# The first restore (no state stored yet) brings back only the Warp that closed last; the due
# chats of older Warps are pruned.
clear_restore
rrec o-1 "$fa" "$(rt 06:10:00.000)" 900 "$w0s" "$(rt 07:00:00.000)"
rrec o-2 "$fb" "$(rt 06:20:00.000)" 900 "$w0s" "$(rt 07:00:00.100)"
rrec p-1 "$fc" "$(rt 08:10:00.000)" 1000 "$w1s" "$(rt 09:00:00.000)"
rrec p-2 "$fa" "$(rt 08:20:00.000)" 1000 "$w1s" "$(rt 09:00:00.050)"
ro_start_restore "$scripts"
check restore-first-run-latest-only "p-1|warp://tab_config/agent-menu-reopen-p-2|yes||kept" "$RO_ID|$(cat "$links")"
check restore-first-run-older-pruned "p-1.json,p-2.json|2000	$w2s" "$(joined "$oc")|$(cat "$(ro_state_path)")"

# Nothing due: no tab opens and the menu shows; the start is still stored.
clear_restore
ro_write_state 1000 "$w1s"
rrec r-now "$fa" "$(rt 10:05:00.000)" 2000 "$w2s"
check restore-nothing-due "1|0|2000	$w2s" "$(ro_start_restore "$scripts"; echo "$?|$(nlines "$links")|$(cat "$(ro_state_path)")")"
clear_restore
ro_write_state 1000 "$w1s"
check restore-no-records "1|0" "$(ro_start_restore "$scripts"; echo "$?|$(nlines "$links")")"

# Codex chats beside a Claude Code chat: Codex sends no SessionEnd when Warp closes, so its open
# chats have none; one ended inside Codex earlier stays closed; the lone Claude end is the quit.
# Each Codex chat comes back through the codex entry's resume line with its id, in its folder.
clear_restore
ro_write_state 1000 "$w1s"
rrec cx-1 "$fb" "$(rt 08:10:00.000)" 1000 "$w1s" "" codex "" codex
rrec cl-2 "$fa" "$(rt 08:20:00.000)" 1000 "$w1s" "$(rt 09:00:00.000)"
rrec cx-3 "$fc" "$(rt 08:30:00.000)" 1000 "$w1s" "" codex "" codex
rrec cx-exited "$fc" "$(rt 08:05:00.000)" 1000 "$w1s" "$(rt 08:40:00.000)" codex "" codex
ro_start_restore "$scripts"; rc=$?
check restore-codex-first-chat-here "0|cx-1|$fb|codex|'$rw/probe.sh' '$plog' codex resume --no-daemon --fixture-codex cx-1" "$rc|$RO_ID|$RO_DIR|$RO_ENTRY|$RO_LINE"
check restore-codex-links "warp://tab_config/agent-menu-reopen-cl-2|yes||kept
warp://tab_config/agent-menu-reopen-cx-3|yes||kept" "$(cat "$links")"
( eval "$(toml_value "$WARP_TAB_CONFIGS_DIR/agent-menu-reopen-cl-2.toml" commands)" ); ( eval "$(toml_value "$WARP_TAB_CONFIGS_DIR/agent-menu-reopen-cx-3.toml" commands)" )
check restore-codex-config-runs "$fa|claude||claude --fixture-flag --resume cl-2
$fc|codex||codex resume --no-daemon --fixture-codex cx-3" "$(cat "$plog")"
check restore-codex-exited-pruned "cl-2.json,cx-1.json,cx-3.json" "$(joined "$oc")"

# A chat whose folder is gone, or whose entry is gone from agents.yaml, is left out with a
# message and stays due for the next fresh start.
clear_restore
ro_write_state 1000 "$w1s"
rrec g-gone "$rw/work/deleted" "$(rt 08:10:00.000)" 1000 "$w1s" "$(rt 09:00:00.000)"
rrec h-noentry "$fa" "$(rt 08:20:00.000)" 1000 "$w1s" "$(rt 09:00:00.100)" gone-entry
rrec i-ok "$fc" "$(rt 08:30:00.000)" 1000 "$w1s" "$(rt 09:00:00.200)"
: > "$rw/screen"
ro_start_restore "$scripts"
check restore-skips-what-cannot-come-back "i-ok|0|yes|yes" "$RO_ID|$(nlines "$links")|$(grep -qF "not reopening chat g-gone: its folder $rw/work/deleted no longer exists" "$rw/screen" && echo yes || echo no)|$(grep -qF "not reopening chat h-noentry: agents.yaml has no 'gone-entry' entry" "$rw/screen" && echo yes || echo no)"
check restore-left-out-stays-due "g-gone,h-noentry,i-ok" "$(bash "$scripts/restore-due.sh" --warp-pid 3000 --warp-start "$(rt 12:00:00.000)" | cut -f1 | paste -sd, -)"

# Two menu tabs starting at the same moment: exactly one restores.
new_three_due
printf '%s\n' '#!/usr/bin/env bash' '. "$1/agent-menu.sh"; . "$1/restore-open.sh"; exec 3>/dev/null' ': > "$2"' \
  'while [ ! -e "$3" ]; do sleep 0.01; done' \
  'if ro_start_restore "$1"; then printf "%s" "$RO_ID" > "$4"; else printf menu > "$4"; fi' > "$rw/race.sh"
for n in 1 2; do bash "$rw/race.sh" "$scripts" "$rw/ready$n" "$rw/go" "$rw/out$n" & done
for _ in $(seq 1 600); do [ -e "$rw/ready1" ] && [ -e "$rw/ready2" ] && break; sleep 0.05; done
: > "$rw/go"
wait
check restore-two-tabs-one-restores "menu,zz-a|2" "$(printf '%s\n' "$(cat "$rw/out1" 2>/dev/null)" "$(cat "$rw/out2" 2>/dev/null)" | sort | paste -sd, -)|$(nlines "$links")"

# One window: a simulated split. AGENT_MENU_WARP_LOCK stands in for Warp's bus name (some Warp
# owns it while the file exists; its line names that Warp). The split opener records each link
# as the stub does, and on the first one plays the Warp that link started: for new-warp it
# takes the name as Warp 3000, for lock-only it takes it without saying which Warp it is, for
# no-lock it never takes it, and for dies it takes it as Warp 3000 and lets it go again at the
# second link. The stand-in's path has a {channel} in it, so each channel has its own file; the
# restore asks only about Stable's.
printf '%s\n' '#!/usr/bin/env bash' '"$RESTORE_TEST_STUB" "$1"' \
  'if [ -e "$RESTORE_TEST_SPLIT_DONE" ]; then' \
  '  if [ "$RESTORE_TEST_SPLIT" = dies ] && [ ! -e "$RESTORE_TEST_SPLIT_DONE.2" ]; then : > "$RESTORE_TEST_SPLIT_DONE.2"; rm -f "$RESTORE_TEST_STABLE_LOCK"; fi' \
  '  exit 0' \
  'fi' \
  ': > "$RESTORE_TEST_SPLIT_DONE"' \
  'case "$RESTORE_TEST_SPLIT" in' \
  '  new-warp|dies) printf "3000\t%s\n" "$RESTORE_TEST_B_START" > "$RESTORE_TEST_STABLE_LOCK" ;;' \
  '  lock-only) : > "$RESTORE_TEST_STABLE_LOCK" ;;' \
  'esac' > "$rw/split-opener.sh"
chmod +x "$rw/split-opener.sh"
bs="$(rt 10:30:00.000)"
export RESTORE_TEST_STUB="$rw/opener.sh" AGENT_MENU_OPEN_LINK="$rw/split-opener.sh" AGENT_MENU_WARP_LOCK="$rw/warp-lock-{channel}" \
  RESTORE_TEST_STABLE_LOCK="$rw/warp-lock-Stable" RESTORE_TEST_SPLIT_DONE="$rw/split-done" RESTORE_TEST_B_START="$bs"
reset_split() { rm -f "$rw"/warp-lock-* "$RESTORE_TEST_SPLIT_DONE" "$RESTORE_TEST_SPLIT_DONE.2"; export RESTORE_TEST_SPLIT="$1"; new_three_due; : > "$rw/screen"; }
stamp_of() { printf '%s:%s:%s:%s' "$1" "$(rfield "$1" warp_pid)" "$(rfield "$1" warp_start)" "$(rfield "$1" last_start_source)"; }
set_ancestry 2000 "$w2s"

# Some Warp owns the name: today's restore.
reset_split new-warp
printf '2000\t%s\n' "$w2s" > "$RESTORE_TEST_STABLE_LOCK"; : > "$RESTORE_TEST_SPLIT_DONE"
check restore-split-probe "0|2000" "$(ro_link_lock --owner; echo "$?|$RO_LOCK_PID")"
ro_start_restore "$scripts"; rc=$?
check restore-lock-held-first-chat-here "0|zz-a|warp://tab_config/agent-menu-reopen-mm-b|yes||kept,warp://tab_config/agent-menu-reopen-aa-c|yes||kept|2000	$w2s" \
  "$rc|$RO_ID|$(paste -sd, - < "$links")|$(cat "$(ro_state_path)")"
check restore-log-lock-held "probe warp-lock-Stable held|path normal|link mm-b|link aa-c|here zz-a|done stamped=zz-a,mm-b,aa-c warp=2000 recorded=2000" "$(log_steps)"

# No Warp owns it: every chat goes by link, the first one first, into the Warp the first link
# started; that Warp is stored and every chat stamped into it; this tab runs none of them.
reset_split new-warp
check restore-split-probe-no-owner "1" "$(ro_link_lock; echo $?)"
export CLAUDE_CODE_CHILD_SESSION=1
ro_start_restore "$scripts"; rc=$?
unset CLAUDE_CODE_CHILD_SESSION
check restore-split-this-tab-runs-none "1|yes" "$rc|$(grep -qF 'agent-menu: the reopened chats are in the Warp window that started for them (Warp process 3000); this tab runs none of them' "$rw/screen" && echo yes || echo no)"
check restore-split-all-by-link-in-order "warp://tab_config/agent-menu-reopen-zz-a|yes||kept
warp://tab_config/agent-menu-reopen-mm-b|yes||kept
warp://tab_config/agent-menu-reopen-aa-c|yes||kept" "$(cat "$links")"
check restore-split-new-warp-stored "3000	$bs" "$(cat "$(ro_state_path)")"
check restore-split-stamped-into-new-warp "zz-a:3000:\"$bs\":\"reopen\"|mm-b:3000:\"$bs\":\"reopen\"|aa-c:3000:\"$bs\":\"reopen\"" "$(stamp_of zz-a)|$(stamp_of mm-b)|$(stamp_of aa-c)"
check restore-log-split-path "probe warp-lock-Stable not-held|path split|link zz-a|wait held warp=3000|reprobe held|link mm-b|reprobe held|link aa-c|done stamped=zz-a,mm-b,aa-c warp=3000 recorded=3000" "$(log_steps)"
( eval "$(toml_value "$WARP_TAB_CONFIGS_DIR/agent-menu-reopen-zz-a.toml" commands)" )
check restore-split-first-config-runs "$fa|claude||claude --fixture-flag --resume zz-a" "$(cat "$plog")"
# A menu tab opened in the new Warp does not restore again.
set_ancestry 3000 "$bs"
check restore-split-new-warp-tab-normal-menu "1|1|3" "$(ro_fresh_warp; echo "$?|$(ro_start_restore "$scripts"; echo $?)|$(nlines "$links")")"
set_ancestry 2000 "$w2s"

# The new Warp takes the name but cannot be told apart: all go by link still, and the state and
# the stamps stay with this tab's Warp.
reset_split lock-only
RO_LOCK_TRIES=3
ro_start_restore "$scripts"; rc=$?
check restore-split-unknown-warp "1|3|2000	$w2s|zz-a:2000:\"$w2s\":\"reopen\"|aa-c:2000:\"$w2s\":\"reopen\"|yes" \
  "$rc|$(nlines "$links")|$(cat "$(ro_state_path)")|$(stamp_of zz-a)|$(stamp_of aa-c)|$(grep -qF 'the reopened chats are in another Warp window' "$rw/screen" && echo yes || echo no)"

# No Warp takes the name after the first link: the first chat is not stamped (its link may have
# opened nothing), the others are not sent (each would start yet another Warp), and all stay due.
reset_split no-lock
ro_start_restore "$scripts"; rc=$?
check restore-split-no-lock-stops "1|warp://tab_config/agent-menu-reopen-zz-a|yes||kept|zz-a:1000:\"$w1s\":\"startup\"|mm-b:1000:\"$w1s\":\"startup\"|2000	$w2s|yes|yes|no" \
  "$rc|$(cat "$links")|$(stamp_of zz-a)|$(stamp_of mm-b)|$(cat "$(ro_state_path)")|$(grep -qF 'the link for chat zz-a was sent, but no Warp took the bus name in time, so that chat may not have opened' "$rw/screen" && echo yes || echo no)|$(grep -qF 'all 3 chat(s) stay due' "$rw/screen" && echo yes || echo no)|$(grep -qF 'this tab runs none' "$rw/screen" && echo yes || echo no)"
RO_LOCK_TRIES=60
check restore-log-no-lock-stop "probe warp-lock-Stable not-held|path split|link zz-a|wait not-held after N s|done stamped=- warp=- recorded=2000" \
  "$(log_steps | sed 's/not-held after [0-9][0-9.]* s/not-held after N s/')"

# The new Warp lets the name go partway (it died): the probe before the next link finds no
# owner, so the unsent chat is not sent and stays due; the ones sent are stamped.
reset_split dies
ro_start_restore "$scripts"; rc=$?
check restore-split-lock-lost-stops "1|2|zz-a:3000:\"$bs\":\"reopen\"|mm-b:3000:\"$bs\":\"reopen\"|aa-c:1000:\"$w1s\":\"startup\"|yes" \
  "$rc|$(nlines "$links")|$(stamp_of zz-a)|$(stamp_of mm-b)|$(stamp_of aa-c)|$(grep -qF 'no longer owns its bus name, so the other 1 chat(s) are not reopened now' "$rw/screen" && echo yes || echo no)"
check restore-log-lock-lost-stop "probe warp-lock-Stable not-held|path split|link zz-a|wait held warp=3000|reprobe held|link mm-b|reprobe not-held|done stamped=zz-a,mm-b warp=3000 recorded=3000" "$(log_steps)"
# Another channel's Warp (Preview) owns its own name and Stable's is free: a warp:// link still
# starts a new Stable Warp, so the restore takes the split path.
reset_split new-warp
printf '4000\t%s\n' "$w2s" > "$rw/warp-lock-Preview"
ro_start_restore "$scripts"; rc=$?
check restore-split-other-channel-held "1|3|warp://tab_config/agent-menu-reopen-zz-a|3000	$bs" "$rc|$(nlines "$links")|$(head -1 "$links" | cut -d'|' -f1)|$(cat "$(ro_state_path)")"

# The menu itself: no launch for the tab to run, and the menu shows.
reset_split new-warp
check restore-split-menu-shows "|3|3000	$bs" "$(session_raw claude "$ESC")|$(nlines "$links")|$(cat "$(ro_state_path)")"
rm -f "$rw"/warp-lock-* "$RESTORE_TEST_SPLIT_DONE" "$RESTORE_TEST_SPLIT_DONE.2"
unset AGENT_MENU_WARP_LOCK RESTORE_TEST_SPLIT RESTORE_TEST_SPLIT_DONE RESTORE_TEST_B_START RESTORE_TEST_STUB RESTORE_TEST_STABLE_LOCK
export AGENT_MENU_OPEN_LINK="$rw/opener.sh"

# The gone sweep at menu start, against a stand-in process table: the menu under Warp 2000,
# whose chat s-dead is gone and s-live runs. With the ancestry injected and no table, it
# marks nothing and asks for no live process table.
clear_restore
ro_write_state 2000 "$w2s"
rrec s-dead "$fa" "$(rt 10:10:00.000)" 2000 "$w2s"
rrec s-live "$fb" "$(rt 10:11:00.000)" 2000 "$w2s"
live_pid="$(rfield s-live chat_pid)"
printf '%s\n' "9000${TAB}8000${TAB}bash${TAB}$(rt 10:30:00.000)${TAB}bash agent-menu.sh" "8000${TAB}2000${TAB}bash${TAB}$(rt 10:29:00.000)${TAB}bash" \
  "2000${TAB}1${TAB}warp${TAB}$w2s${TAB}warp" "$live_pid${TAB}2000${TAB}claude${TAB}$(rt 10:11:00.000)${TAB}claude" > "$rw/sweep-table.txt"
cp "$oc/s-dead.json" "$rw/s-dead.before"
check menu-sweep-needs-the-table "|same" "$(session claude "$ESC")|$(cmp -s "$oc/s-dead.json" "$rw/s-dead.before" && echo same || echo changed)"
check menu-sweep-marks-gone "|\"gone\"|yes|null" \
  "$(export AGENT_MENU_RECORD_PROCESSES="$rw/sweep-table.txt"; session claude "$ESC")|$(rfield s-dead end_reason)|$([ "$(rfield s-dead end)" != null ] && echo yes || echo no)|$(rfield s-live end)"

# The strip on its own: removed in the subshell, and only the agent's variables.
check restore-strip-env "unset|unset|kept" "$(export CLAUDE_FIXTURE_X=1 ANTHROPIC_FIXTURE_Y=2; ro_strip_agent_env; printf '%s|%s|%s' "${CLAUDE_FIXTURE_X:-unset}" "${ANTHROPIC_FIXTURE_Y:-unset}" "${RESTORE_TEST_KEEP:-unset}")"
exec 3>&-
unset AGENT_MENU_OPEN_LINK RESTORE_TEST_LINK_LOG RESTORE_TEST_KEEP
export AGENT_MENU_DIR="$menu_saved" WARP_TAB_CONFIGS_DIR="$tabs_saved" AGENT_MENU_ANCESTRY="$work/no-warp.tsv"

# --- 5. Setup, against temp folders only.
export AGENT_MENU_DIR="$work/menu2"
tabs="$WARP_TAB_CONFIGS_DIR"
standing() { # standing <name> <command>
  local enc="${2//\\/\\\\}"; enc="${enc//\"/\\\"}"
  printf 'name = "%s"\n\n[[panes]]\nid = "main"\ntype = "terminal"\ncommands = ["%s"]\n' "$1" "$enc" > "$tabs/$1.toml"
}
standing claude "claude --fixture-flag"
standing codex "codex $quoted"
standing claude-resume "claude --fixture-flag --resume"
before="$(cat "$tabs/claude.toml")"
msg="$(bash "$scripts/setup.sh" --check)"
check setup-check-changes-nothing "no|no|same" "$([ -f "$AGENT_MENU_DIR/agents.yaml" ] && echo yes || echo no)|$([ -f "$AGENT_MENU_DIR/agent-menu.sh" ] && echo yes || echo no)|$([ "$(cat "$tabs/claude.toml")" = "$before" ] && echo same || echo changed)"
check setup-check-reports-flags "yes" "$(printf '%s' "$msg" | grep -qF "launches 'codex' with flags: $quoted" && printf '%s' "$msg" | grep -q 'claude-resume.toml is redundant' && echo yes || echo no)"
msg="$(bash "$scripts/setup.sh" --carry-args --projects-root "$work/fixture root")"
check setup-created-config "$work/fixture root" "$(projects_root)"
check setup-template-starts-home "home|home,resume,project" "$(cfg_get "" start_in)|$(home_entries | cut -f1 | paste -sd,)"
check setup-carried-args "codex resume $quoted" "$(agent_command codex resume)"
check setup-installed-script "yes" "$([ -f "$AGENT_MENU_DIR/agent-menu.sh" ] && echo yes || echo no)"
check setup-installed-record-script "yes" "$([ -f "$AGENT_MENU_DIR/restore-record.sh" ] && echo yes || echo no)"
check setup-installed-due-script "yes" "$([ -f "$AGENT_MENU_DIR/restore-due.sh" ] && echo yes || echo no)"
check setup-installed-open-script "yes" "$([ -f "$AGENT_MENU_DIR/restore-open.sh" ] && echo yes || echo no)"
check setup-tab-command "commands = [\"eval \\\"\$(bash '$AGENT_MENU_DIR/agent-menu.sh' codex)\\\"\"]" "$(grep '^commands' "$tabs/codex.toml")"
check setup-kept-resume-file "yes" "$([ -f "$tabs/claude-resume.toml" ] && echo yes || echo no)"
check setup-backed-up-old-tab "$before" "$(cat "$AGENT_MENU_DIR"/backup/claude.*.toml)"
echo "# user edit" >> "$AGENT_MENU_DIR/agents.yaml"
edited="$(cat "$AGENT_MENU_DIR/agents.yaml")"
msg="$(bash "$scripts/setup.sh")"
check setup-rerun-keeps-config "$edited" "$(cat "$AGENT_MENU_DIR/agents.yaml")"
check setup-rerun-tab-current "yes" "$(printf '%s' "$msg" | grep -q 'claude.toml is current' && echo yes || echo no)"

# Explicit --agent-args wins over --carry-args for its agent, and may be empty.
export AGENT_MENU_DIR="$work/menu3"
standing claude "claude --fixture-flag"
standing codex "codex $quoted"
bash "$scripts/setup.sh" --carry-args --agent-args 'claude=--explicit-flag' --agent-args 'codex=' > /dev/null
check setup-explicit-args "claude --explicit-flag --resume|codex" "$(agent_command claude resume)|$(agent_command codex new)"
msg="$(bash "$scripts/setup.sh" --agent-args 'claude=--other')"
check setup-explicit-args-existing-config "yes|claude --explicit-flag" "$(printf '%s' "$msg" | grep -q 'not applied' && echo yes || echo no)|$(agent_command claude new)"

# --- 6. Self-refresh: a fake plugin cache with one folder per version.
check version-cmp "1|0|0|1|0|0|-1|1" "$(version_cmp 1.10.0 1.9.9)|$(version_cmp 1.4.0 1.4.0)|$(version_cmp 1.4 1.4.0)|$(version_cmp v2.0.0 1.99.99)|$(version_cmp 1.4.0-beta 1.4.0)|$(version_cmp garbage 1.4.0)|$(version_cmp 1.3.1 1.4.0)|$(version_cmp 1.4.1 1.4.0)"
fake_plugin() { # fake_plugin <folder> <version> [marker]: a copy of this plugin's agent-menu at that version
  local d="$1"
  rm -rf "$d"; mkdir -p "$d/.claude-plugin" "$d/skills/agent-menu"
  printf '{\n  "name": "terminal",\n  "version": "%s"\n}\n' "$2" > "$d/.claude-plugin/plugin.json"
  cp -R "$scripts" "$d/skills/agent-menu/scripts"; cp -R "$here/../templates" "$d/skills/agent-menu/templates"
  [ -z "${3:-}" ] || printf '# %s\n' "$3" | tee -a "$d/skills/agent-menu/scripts/agent-menu.sh" "$d/skills/agent-menu/scripts/restore-due.sh" "$d/skills/agent-menu/scripts/restore-open.sh" >>"$d/skills/agent-menu/scripts/restore-record.sh"
}
export AGENT_MENU_DIR="$work/menu4"
cache="$work/cache/terminal"
fake_plugin "$cache/1.4.0" 1.4.0
bash "$cache/1.4.0/skills/agent-menu/scripts/setup.sh" --projects-root "$root" > /dev/null
rec="$AGENT_MENU_DIR/plugin-source.txt"
check refresh-record-written "$cache/1.4.0|terminal|1.4.0" "$(record_get "$rec" plugin)|$(record_get "$rec" name)|$(record_get "$rec" version)"
installed="$AGENT_MENU_DIR/agent-menu.sh"
check refresh-same-version-untouched "home,resume,project|no" "$(bash "$installed" --entries | cut -f1 | paste -sd,)|$(grep -q 'marker-1.5.0' "$installed" && echo yes || echo no)"
cfg_before="$(cat "$AGENT_MENU_DIR/agents.yaml")"
fake_plugin "$cache/1.5.0" 1.5.0 marker-1.5.0
fake_plugin "$cache/1.3.1" 1.3.1 marker-1.3.1
out="$(bash "$installed" --entries 2>"$work/refresh-err")"
check refresh-newer-sibling "home,resume,project|yes|$cache/1.5.0|1.5.0" "$(printf '%s\n' "$out" | cut -f1 | paste -sd,)|$(grep -q 'marker-1.5.0' "$installed" && echo yes || echo no)|$(record_get "$rec" plugin)|$(record_get "$rec" version)"
check refresh-record-script "yes" "$(grep -q 'marker-1.5.0' "$AGENT_MENU_DIR/restore-record.sh" && echo yes || echo no)"
check refresh-due-script "yes" "$(grep -q 'marker-1.5.0' "$AGENT_MENU_DIR/restore-due.sh" && echo yes || echo no)"
check refresh-open-script "yes" "$(grep -q 'marker-1.5.0' "$AGENT_MENU_DIR/restore-open.sh" && echo yes || echo no)"
check refresh-keeps-config "$cfg_before" "$(cat "$AGENT_MENU_DIR/agents.yaml")"
check refresh-quiet "" "$(cat "$work/refresh-err")"
check refresh-not-again "1" "$(bash "$installed" --entries > /dev/null; grep -c 'marker-1.5.0' "$installed")"
# With `host: tmux`, set up without the restore scripts, a refresh does not bring them in.
export AGENT_MENU_DIR="$work/menu5"
bash "$cache/1.4.0/skills/agent-menu/scripts/setup.sh" --host tmux > /dev/null
check refresh-tmux-no-restore-scripts "yes|agent-menu.sh,agents.yaml,claude-chat-state.sh,plugin-source.txt" "$(bash "$AGENT_MENU_DIR/agent-menu.sh" --entries > /dev/null; grep -q 'marker-1.5.0' "$AGENT_MENU_DIR/agent-menu.sh" && echo yes || echo no)|$(ls "$AGENT_MENU_DIR" | paste -sd, -)"
export AGENT_MENU_DIR="$work/menu4"
# A record that is not a version, or a plugin that is gone: the menu runs as it is, silently.
write_source_record "$AGENT_MENU_DIR" "$cache/1.5.0" terminal garbage
fake_plugin "$cache/1.6.0" 1.6.0 marker-1.6.0
check refresh-garbage-version "no" "$(bash "$installed" --entries > /dev/null; grep -q 'marker-1.6.0' "$installed" && echo yes || echo no)"
rm -rf "$work/cache"
write_source_record "$AGENT_MENU_DIR" "$cache/1.5.0" terminal 1.5.0
check refresh-source-gone "home,resume,project|" "$(bash "$installed" --entries 2>"$work/refresh-err" | cut -f1 | paste -sd,)|$(cat "$work/refresh-err")"
# A plugin folder updated in place (not named after its version): the manifest is compared.
fake_plugin "$work/checkout" 1.5.0
write_source_record "$AGENT_MENU_DIR" "$work/checkout" terminal 1.5.0
check refresh-in-place-same "no" "$(bash "$installed" --entries > /dev/null; grep -q 'marker-in-place' "$installed" && echo yes || echo no)"
fake_plugin "$work/checkout" 1.5.1 marker-in-place
check refresh-in-place-newer "yes|1.5.1" "$(bash "$installed" --entries > /dev/null; grep -q 'marker-in-place' "$installed" && echo yes || echo no)|$(record_get "$rec" version)"
# Another plugin's manifest in a sibling folder is never taken.
mkdir -p "$work/cache2/x"; fake_plugin "$work/cache2/x/2.0.0" 2.0.0 marker-other
sed -i.bak 's/"terminal"/"other"/' "$work/cache2/x/2.0.0/.claude-plugin/plugin.json"
fake_plugin "$work/cache2/x/1.0.0" 1.0.0
write_source_record "$AGENT_MENU_DIR" "$work/cache2/x/1.0.0" terminal 1.0.0
check refresh-other-plugin-ignored "no" "$(bash "$installed" --entries > /dev/null; grep -q 'marker-other' "$installed" && echo yes || echo no)"

# --- 7. The host line: where chats run. Warp (missing, `warp`, or a value the menu does not
# know) is the menu as it was, and never calls tmux: a stub logs any call.
export AGENT_MENU_DIR="$work/menu-host" CLAUDE_CONFIG_DIR="$work/claude" AGENT_MENU_TEMP_DIR="$work/fake-temp"
unset TMUX TMUX_PANE
mkdir -p "$AGENT_MENU_DIR" "$work/stub"
printf 'projects_root: %s\nclaude:\n  args: --fixture-flag\n  new: claude {args}\n  resume: claude {args} --resume\n' "$root" > "$work/host.base"
host_config() { { [ $# -eq 0 ] || printf '%s\n' "$1"; cat "$work/host.base"; } > "$AGENT_MENU_DIR/agents.yaml"; }
host_config; check host-missing "warp|" "$(menu_host 2>&1)|$(cfg_get "" host)"
for v in "warp|warp" "tmux|tmux" '"tmux"|tmux' "'tmux'|tmux" "tmux   |tmux" "|warp"; do
  host_config "host: ${v%|*}"; check "host-value <${v%|*}>" "${v##*|}|$root" "$(menu_host 2>&1)|$(projects_root)"
done
host_config "host: screen"
check host-unknown "warp|agent-menu: host 'screen' is not one the menu knows (use warp or tmux); using warp" "$(menu_host 2>"$work/host-err")|$(cat "$work/host-err")"

printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\n[ "$2" != list-sessions ] || cat "%s" 2>/dev/null\nif [ "$2 $3" = "list-panes -a" ]; then for f in "%s"-*; do [ -f "$f" ] && printf "%%s\\t%%s\\n" "${f##*-}" "$(cat "$f")"; done\nelif [ "$2" = list-panes ]; then cat "%s-${4%%:}" 2>/dev/null; fi\n[ "$2" != display-message ] || echo client-1\n' "$work/stub.log" "$work/stub.sessions" "$work/stub.title" "$work/stub.title" > "$work/stub/tmux"
chmod +x "$work/stub/tmux"
# The title a stub session's pane has, in stub.title-<session id>; none without the file.
printf '1\t100\t$1\talpha\tattached\tclaude\t%s\n' "$root/alpha" > "$work/stub.sessions"
stubbed() { ( PATH="$work/stub:$PATH"; "$@" ); }
plain_screen() { sed -e $'s/\033\\[[0-9?]*[A-Za-z]//g' -e $'s/\r//g' "$work/screen"; }
host_config; : > "$work/stub.log"
want_home="$(stubbed session_raw claude "$ENTER" 2>&1)"; want_screen="$(cat "$work/screen")"
check host-warp-launch "cd -- '$HOME' && export AGENT_MENU_ENTRY='claude' AGENT_MENU_MODE='' && claude --fixture-flag
unset AGENT_MENU_ENTRY AGENT_MENU_MODE" "$want_home"
check host-warp-screen " claude

 > Home           fresh session in $HOME
   Resume         past claude chats from every folder, newest first
   Project...     pick a project, fresh session there (Tab there: resume)

 Up/Down move   Enter select   Esc cancel" "$(plain_screen | head -7)"
for v in warp screen; do
  host_config "host: $v"
  check "host-$v-same-launch" "$want_home" "$(stubbed session_raw claude "$ENTER" 2>/dev/null)"
  check "host-$v-same-screen" "$want_screen" "$(cat "$work/screen")"
done
check host-warp-never-calls-tmux "" "$(cat "$work/stub.log")"

# Session names, with a function standing in for tmux.
check tmux-name-sanitised "my-app-v2|a-b|S-x|keep_this-1|home|chat|chat" \
  "$(chat_session_name /x/my.app:v2)|$(chat_session_name '/x/ a  b ')|$(chat_session_name '/x/#S;x')|$(chat_session_name /x/keep_this-1/)|$(chat_session_name "$HOME")|$(chat_session_name /x/...)|$(chat_session_name /)"
check tmux-name-unique "beta|alpha-3|alph" "$(tmux() { printf 'alpha\nalpha-2\nalpha-4\nAlpha\n'; }; printf '%s|%s|%s' "$(free_session_name beta)" "$(free_session_name alpha)" "$(free_session_name alph)")"
check tmux-name-unique-no-server "alpha" "$(tmux() { return 1; }; free_session_name alpha)"
check tmux-arg-semicolon 'a;b|a\;|' "$(tmux_arg 'a;b'; printf '%s|' "$REPLY"; tmux_arg 'a;'; printf '%s|' "$REPLY")"

# The running chats: only the menu's own sessions, the last one attached to first.
printf '1\t100\t$1\talpha\tdetached\tclaude\t%s\n\t900\t$2\tother\tattached\t\t/x\n1\t300\t$3\tgamma\tattached\tcodex\t%s\n' "$root/alpha" "$work/elsewhere" > "$work/stub.sessions"
host_config "host: tmux"
check tmux-running-list "gamma	attached	codex	$work/elsewhere
alpha	detached	claude	$root/alpha" "$(stubbed bash "$scripts/agent-menu.sh" --running)"
check tmux-running-screen "| claude|| Running chats| > gamma                    attached  codex    $work/elsewhere|   alpha                    detached  claude   alpha||   Home           fresh session in $HOME|" \
  "|$(stubbed session_raw claude "$ESC" 2>&1; plain_screen | head -7 | cut -c1-200 | paste -sd'|')|"
# A chat's title is a last column here, after the folder.
echo '* Fix the parser' > "$work/stub.title-\$1"
stubbed session_raw claude "$ESC" > /dev/null 2>&1
check tmux-running-title "   alpha                    detached  claude   alpha            Fix the parser" "$(plain_screen | grep '^   alpha ' | head -1)"
rm -f "$work"/stub.title-*
: > "$work/stub.log"
check tmux-running-pick-prints-nothing "" "$(TMUX=x,1,0 TMUX_PANE=%7 stubbed session_raw claude "$DOWN$ENTER" 2>&1)"
check tmux-running-pick-switches "yes" "$(grep -qF 'switch-client -c client-1 -t $1' "$work/stub.log" && grep -qF '@agent_menu_back client-1 %7' "$work/stub.log" && echo yes || echo no)"
# More chats than fit (24 rows when the terminal has no size): the list scrolls with the
# selection, and no screen is taller than the terminal.
for i in $(seq 1 20); do printf '1\t%s\t$%s\tchat-%s\tdetached\tclaude\t/x\n' "$((500 - i))" "$i" "$i"; done > "$work/stub.sessions"
stubbed session_raw claude "$(printf "$DOWN%.0s" $(seq 1 14))$ESC" > /dev/null 2>&1
check tmux-running-scrolls "yes|yes|no|23" "$(plain_screen | grep -q '^ > chat-15 ' && echo yes || echo no)|$(plain_screen | grep -qF '7 more, Up/Down scrolls' && echo yes || echo no)|$(plain_screen | grep -q 'chat-16 ' && echo yes || echo no)|$(plain_screen | awk '/Esc cancel/ { print NR; exit }')"
: > "$work/stub.sessions"
stubbed session_raw claude "$ESC" > /dev/null 2>&1
check tmux-running-none-no-section "$(printf '%s\n' "$want_screen" | sed -e $'s/\033\\[[0-9?]*[A-Za-z]//g' -e $'s/\r//g' | head -7)" "$(plain_screen | head -7)"

# --- 7b. The layout line: what the home screen is. Missing, `classic` or a value the menu does
# not know is the menu as it was.
# Without recent chats, which have their own part below.
layout_config() { host_config "layout: projects"$'\n'"recent_chats: 0${1:+$'\n'$1}"; }
# frame <text>: the last screen drawn that holds the text, without control sequences and the
# spaces at the ends of its lines.
frame() {
  local all part found="" end=$'A\r'
  all="$(cat "$work/screen")"
  while [[ "$all" == *"$end"* ]]; do
    part="${all%%"$end"*}"; all="${all#*"$end"}"
    [[ "$part" == *"$1"* ]] && found="$part"
  done
  printf '%s\n' "$found" | sed -e $'s/\033\\[[0-9?]*[A-Za-z]\\{0,1\\}//g' -e $'s/\r//g' -e 's/ *$//'
}
host_config; check layout-missing "classic" "$(menu_layout 2>&1)"
for v in "classic|classic" "projects|projects" '"projects"|projects' "'projects'|projects" "projects   |projects" "|classic"; do
  host_config "layout: ${v%|*}"; check "layout-value <${v%|*}>" "${v##*|}|$root" "$(menu_layout 2>&1)|$(projects_root)"
done
host_config "layout: grid"
check layout-unknown "classic|agent-menu: layout 'grid' is not one the menu knows (use classic or projects); using classic" "$(menu_layout 2>"$work/layout-err")|$(cat "$work/layout-err")"
session_raw claude "$ENTER" > /dev/null 2>"$work/layout-err"
check layout-unknown-said-once "1" "$(grep -c "layout 'grid'" "$work/layout-err")"
for v in classic grid; do
  host_config "layout: $v"
  check "layout-$v-same-launch" "$want_home" "$(session_raw claude "$ENTER" 2>/dev/null)"
  check "layout-$v-same-screen" "$want_screen" "$(cat "$work/screen")"
done

# The menu starts on an empty screen, the scrollback kept; the classic one in a Warp tab draws
# where it is, in no color, with or without NO_COLOR.
starts_with() { [[ "$(cat "$work/screen")" == "$1"* ]] && echo yes || echo no; }
wipe=$'\033[H\033[2J'
check layout-classic-warp-no-wipe "no" "$(grep -qF "$wipe" "$work/screen" && echo yes || echo no)"
NO_COLOR='' TERM=xterm session_raw claude "$ENTER" > /dev/null 2>&1
check layout-classic-never-in-color "$want_screen" "$(cat "$work/screen")"
host_config "host: tmux"; stubbed session_raw claude "$ESC" > /dev/null 2>&1
check layout-classic-tmux-wipes "yes" "$(starts_with "$wipe")"
layout_config; session_raw claude "$ESC" > /dev/null
check layout-projects-wipes "yes" "$(starts_with "$wipe")"

# The list: a home folder that is no project first and set apart, then the project view's folders
# in its order.
rm -f "$(recent_file)"
in_order() { bash "$scripts/agent-menu.sh" --entries | sed -e "s|$root/||" -e "s|$HOME|~|" -e 's/	/ /' | paste -sd, -; }
layout_config
check layout-entries "home ~,project alpha,project Beta,project delta,project gamma" "$(in_order)"
layout_config "start_in: projects_root"
check layout-entries-start-in-ignored "home ~,project alpha,project Beta,project delta,project gamma" "$(in_order)"
layout_config
save_recent "$root/gamma"
check layout-entries-recent-first "home ~,project gamma,project alpha,project Beta,project delta" "$(in_order)"
session claude "$ESC" > /dev/null
check layout-list-screen " claude

 > Home (default)           chats in $HOME

 Projects
   gamma                    The gamma project
   alpha                    Folded alpha.
   Beta
   delta

 filter: _
 type to filter   Up/Down move   Enter select   Esc cancel" "$(frame Home | cut -c1-200)"
check layout-escape "" "$(session claude "$ESC")"
# Enter twice is a fresh chat in the home folder, as Enter alone is in the classic layout.
check layout-home-new "cd -- '$HOME' && claude --fixture-flag" "$(session claude "$ENTER$ENTER")"
check layout-home-not-recorded "$root/gamma" "$(cut -f2 "$(recent_file)")"
check layout-project-new "cd -- '$root/Beta' && claude --fixture-flag" "$(session claude "$DOWN$DOWN$DOWN$ENTER$ENTER")"
check layout-project-recorded "$root/Beta" "$(head -1 "$(recent_file)" | cut -f2)"
check layout-filter "cd -- '$root/delta' && claude --fixture-flag" "$(session claude "DEL$ENTER$ENTER")"
check layout-filter-hides-the-rest " claude

 Projects
 > delta" "$(frame 'filter: DEL_' | head -4)"
session claude "home" > /dev/null
check layout-filter-finds-home "yes|no" "$(frame 'filter: home_' | grep -q '^ > Home (default)' && echo yes || echo no)|$(frame 'filter: home_' | grep -q alpha && echo yes || echo no)"
check layout-filter-no-match "|yes" "$(session claude "zzz$ENTER")|$(frame 'filter: zzz_' | grep -q '^   no match$' && echo yes || echo no)"
# home_folder: the entry's folder, found by its name too, made only when a chat starts there.
hub="$work/layout-hub"
layout_config "home_folder: $hub"
check layout-home-folder "home $hub|no" "$(in_order | cut -d, -f1)|$(session claude "$ENTER$ESC$ESC"; [ -e "$hub" ] && echo yes || echo no)"
check layout-home-folder-created "cd -- '$hub' && claude --fixture-flag|yes" "$(session claude "layout-h$ENTER$ENTER")|$([ -d "$hub" ] && echo yes || echo no)"
rm -rf "$hub"
# A home folder that is a project: one row, the first of the projects, marked as the default, and
# in every other way the home entry (its place, its order, nothing recorded).
layout_config "home_folder: $root/alpha"
check layout-home-project-entries "home alpha,project delta,project Beta,project gamma" "$(in_order)"
session claude "$ESC" > /dev/null
check layout-home-project-first " claude

 Projects
 > alpha (default)          Folded alpha.
   delta
   Beta
   gamma                    The gamma project

 filter: _
 type to filter   Up/Down move   Enter select   Esc cancel" "$(frame Projects)"
recent_before="$(cat "$(recent_file)")"
check layout-home-project-new "cd -- '$root/alpha' && claude --fixture-flag|yes" "$(session claude "$ENTER$ENTER")|$([ "$(cat "$(recent_file)")" = "$recent_before" ] && echo yes || echo no)"
check layout-home-project-filter "cd -- '$root/alpha' && claude --fixture-flag|1" "$(session claude "ALPH$ENTER$ENTER")|$(frame 'filter: ALPH_' | grep -c alpha)"
check layout-home-project-filtered-out " Projects| > delta" "$(session claude "del$ESC"; frame 'filter: del_' | sed -n '3,4p' | paste -sd'|' -)"
session claude "$ENTER$ESC$ESC" > /dev/null
check layout-home-project-escape-to-list "yes" "$(frame Projects | grep -q '^ > alpha (default)' && echo yes || echo no)"
# The only project: no word of a list without projects.
mkdir -p "$work/one/hub"
printf 'layout: projects\nrecent_chats: 0\nprojects_root: %s\nhome_folder: %s\nclaude:\n  new: claude {args}\n' "$work/one" "$work/one/hub" > "$AGENT_MENU_DIR/agents.yaml"
session claude "$ESC" > /dev/null
check layout-home-project-alone " Projects| > hub (default)|| filter: _" "$(frame Projects | sed -n '3,6p' | paste -sd'|' -)"
# No projects root: the home folder still works and the list says what to set.
printf 'layout: projects\nrecent_chats: 0\nclaude:\n  new: claude {args}\n' > "$AGENT_MENU_DIR/agents.yaml"
check layout-no-projects-root "cd -- '$HOME' && claude|yes" "$(session claude "$ENTER$ENTER")|$(frame 'chats in' | grep -q '^   no projects root - set projects_root in ' && echo yes || echo no)"

# A folder's screen: New chat, then the chats started there, newest first. A project's include
# those started below it, not those of a folder whose name starts the same; the home folder's are
# only its own.
layout_config; rm -f "$(recent_file)"
mkdir -p "$root/alpha/sub" "$root/alpha-two" "$root/no-chats" "$HOME/below"
sess f-alpha-sub s-sub 202601010830 "$(uline "$root/alpha/sub" '"in the subfolder"' feature/y)"
sess f-alpha-two s-two 202601010840 "$(uline "$root/alpha-two" '"in alpha-two"')"
sess f-home s-home 202601010100 "$(uline "$HOME" '"in the home folder"')"
sess f-home-sub s-home-sub 202601010200 "$(uline "$HOME/below" '"below the home folder"')"
no_age() { sed -E 's/ +[0-9]+[mhdw]  /  AGE  /; s/ +[0-9]+[mhdw]$/  AGE/'; }
session claude "alpha$ENTER" > /dev/null
check layout-folder-screen " claude  -  alpha                   $root/alpha

 > New chat
   Second title  AGE  feature/x
   in the subfolder  AGE  in sub  feature/y
   ${long:0:57}...  AGE
   say \"hi\" \\ tab end  AGE" "$(frame 'New chat' | head -7 | no_age)"
check layout-folder-hints " filter: _
 type to filter   Up/Down move   Enter select   Tab another folder   Esc back" "$(frame 'New chat' | tail -2)"
check layout-folder-resume "cd -- '$root/alpha' && claude --fixture-flag --resume s-ai|$root/alpha" "$(session claude "alpha$ENTER$DOWN$ENTER")|$(head -1 "$(recent_file)" | cut -f2)"
check layout-folder-resume-below "cd -- '$root/alpha/sub' && claude --fixture-flag --resume s-sub" "$(session claude "alpha$ENTER$DOWN$DOWN$ENTER")"
check layout-folder-filter "cd -- '$root/alpha' && claude --fixture-flag --resume s-escape" "$(session claude "alpha${ENTER}HI$ENTER")"
check layout-folder-filter-keeps-new "cd -- '$root/alpha' && claude --fixture-flag" "$(session claude "alpha${ENTER}zzz$ENTER")"
check layout-folder-up-to-new "cd -- '$root/alpha' && claude --fixture-flag" "$(session claude "alpha$ENTER$DOWN$DOWN$UP$UP$UP$ENTER")"
session claude "$ENTER" > /dev/null
check layout-home-chats " > New chat
   in the home folder  AGE" "$(frame 'New chat' | sed -n '3,5p' | no_age)"
# The same for a home folder that is a project: the chats started below it are left out.
cp "$AGENT_MENU_DIR/agents.yaml" "$work/layout.keep"; layout_config "home_folder: $root/alpha"
session claude "$ENTER" > /dev/null
check layout-home-project-chats "yes|no" "$(frame 'New chat' | grep -q 'Second title' && echo yes || echo no)|$(frame 'New chat' | grep -q 'in the subfolder' && echo yes || echo no)"
cp "$work/layout.keep" "$AGENT_MENU_DIR/agents.yaml"
check layout-folder-no-chats "cd -- '$root/no-chats' && claude --fixture-flag|yes" "$(session claude "no-ch$ENTER$DOWN$ENTER")|$(frame 'New chat' | grep -q '^   no past chats here$' && echo yes || echo no)"
# Tab reopens the chat in another folder, which is not a project opened.
save_recent "$root/delta"
check layout-folder-tab "cd -- '$root/gamma' && claude --fixture-flag --resume s-ai|$root/delta" "$(session claude "alpha$ENTER$DOWN${TAB}gam$ENTER")|$(head -1 "$(recent_file)" | cut -f2)"
# The newest chats of a folder are found however many newer ones other folders have.
MENU_HOME="$HOME"
check layout-folder-cap "s-multi|s-ai,s-sub" "$(list_sessions 1 "" "$root/delta" | cut -f1)|$(list_sessions 2 "" "$root/alpha" | cut -f1 | paste -sd, -)"
# A projects root reached through a symbolic link: a chat records the real path.
ln -s "$root" "$work/linked-root" 2>/dev/null
if [ -L "$work/linked-root" ]; then check layout-folder-linked "s-noai" "$(list_sessions 40 "" "$work/linked-root/gamma" | cut -f1)"; fi
MENU_HOME=""
# Esc goes back to the list as it was left, and from there out.
check layout-folder-escape "" "$(session claude "gam$ENTER$ESC")"
check layout-folder-escape-to-list "yes" "$(frame 'filter: gam_' | grep -q '^ > gamma ' && echo yes || echo no)"
# A chat open in another tab is marked and asked about, as in Resume.
export AGENT_MENU_PROCESS_SNAPSHOT="$work/snapshot.tsv"
ocrec "$AGENT_MENU_DIR/open-chats" s-ai 9101 2026-11-29T10:00:00.000Z 2026-11-29T10:00:01.000Z
check layout-folder-open-asks "cd -- '$root/alpha' && claude --fixture-flag --resume s-ai|yes" "$(session claude "alpha$ENTER$DOWN${ENTER}y")|$(frame '(open) Second title' | grep -qF 'this chat is open in another tab' && echo yes || echo no)"
rm -rf "$AGENT_MENU_DIR/open-chats"; unset AGENT_MENU_PROCESS_SNAPSHOT

# Without a session list: New chat and Resume, the resume line in that folder.
printf 'codex:\n  args: --fixture-flag\n  new: codex {args}\n  resume: codex resume {args}\n  resume_all: codex resume --all {args}\n' >> "$AGENT_MENU_DIR/agents.yaml"
session codex "gam$ENTER" > /dev/null
check layout-no-list-screen " codex  -  gamma                    $root/gamma

 > New chat
   Resume" "$(frame 'New chat' | head -4)"
check layout-no-list-hints " Up/Down move   Enter select   Esc back" "$(frame 'New chat' | tail -1)"
check layout-no-list-new "cd -- '$root/gamma' && codex --fixture-flag" "$(session codex "gam$ENTER$ENTER")"
check layout-no-list-resume "cd -- '$root/gamma' && codex resume --fixture-flag" "$(session codex "gam$ENTER$DOWN$ENTER")"
check layout-no-list-resume-home "cd -- '$HOME' && codex resume --fixture-flag" "$(session codex "$ENTER${DOWN}x$ENTER")"
awk '{ print } $0 == "claude:" { print "  session_list: off" }' "$AGENT_MENU_DIR/agents.yaml" > "$work/layout-off" && cp "$work/layout-off" "$AGENT_MENU_DIR/agents.yaml"
check layout-list-off "cd -- '$root/alpha' && claude --fixture-flag --resume" "$(session claude "alpha$ENTER$DOWN$ENTER")"

# The new-project row above the projects, never filtered out; Shift+M cycles the mode in both
# screens, and a folder's chats follow it.
layout_config; rm -f "$(recent_file)"
printf 'mc:\n  args: --fixture-flag\n  new: mc {args}\n  resume: mc {args} --resume\n  new_project: mc {args} "Create."\n  session_list: claude\n  mode: First\n  mode: other\n  other.new: alt-launch\n  other.resume: alt-launch --resume\n  other.sessions: %s\n  mode: plain\n  plain.session_list: off\n' "$alt_store" >> "$AGENT_MENU_DIR/agents.yaml"
session mc "$ESC" > /dev/null
check layout-new-project-row " mode  [First]| other | plain     (Shift+M: next mode)| mc|| > Home (default)           chats in $HOME|| Projects|   + new project|   alpha                    Folded alpha." "$(frame Home | head -8 | paste -sd'|' -)"
check layout-new-project "cd -- '$root' && mc --fixture-flag \"Create.\"|no" "$(session mc "$DOWN$ENTER")|$([ -e "$(recent_file)" ] && echo yes || echo no)"
check layout-new-project-survives-filter "cd -- '$root' && mc --fixture-flag \"Create.\"" "$(session mc "zzz$ENTER")"
check layout-filter-before-new-project "cd -- '$root/gamma' && mc --fixture-flag" "$(session mc "gamm$ENTER$ENTER")"
check layout-mode-in-list "cd -- '$root/gamma' && alt-launch|other" "$(session mc "gamM$ENTER$ENTER")|$(selected_mode mc)"
check layout-mode-store "cd -- '$root/gamma' && alt-launch --resume s-alt" "$(session mc "gam$ENTER$DOWN$ENTER")"
check layout-mode-in-folder "cd -- '$root/gamma' && mc --fixture-flag --resume|plain" "$(session mc "gam${ENTER}M$DOWN$ENTER")|$(selected_mode mc)"
rm -f "$(mode_file)"

# --- 7c. Recent chats. First with `host: tmux`, no past chats and no chat_state_command: the open
# chats, idle, the one used last first. In a plain locale, so with the ASCII marks.
lc_all_before="${LC_ALL-unset}"; export LC_ALL=C
no_past="$work/claude-empty"
recent_config() { host_config "layout: projects"$'\n'"host: tmux${1:+$'\n'$1}"; }
open_row() { printf '1\t%s\t$%s\t%s\tdetached\tclaude\t%s\t%s\n' "$1" "$1" "$2" "$3" "$4"; } # open_row <number> <name> <folder> <activity>
recent_config
{ open_row 3 gamma "$root/gamma" 1767261600; open_row 1 alpha-2 "$root/alpha" 1767258000; } > "$work/stub.sessions"
CLAUDE_CONFIG_DIR="$no_past" stubbed session_raw claude "$ESC" > /dev/null 2>&1
check recent-open-first " claude

 Recent chats                                     Project  Last active
>o gamma                                          gamma    Thu Jan 1, 10:00 AM
 o alpha                                          alpha    Thu Jan 1, 9:00 AM
   All chats...

   Home (default)           chats in $HOME

 Projects
   gamma                    The gamma project" "$(frame Home | head -11)"
: > "$work/stub.log"
check recent-open-pick "|yes" "$(CLAUDE_CONFIG_DIR="$no_past" TMUX=x,1,0 TMUX_PANE=%7 stubbed session_raw claude "alph$ENTER" 2>&1)|$(grep -qF 'switch-client -c client-1 -t $1' "$work/stub.log" && echo yes || echo no)"
check recent-open-filtered " Recent chats                                     Project  Last active|>o alpha                                          alpha    Thu Jan 1, 9:00 AM|| Projects|   alpha                    Folded alpha.|   alpha-two" "$(frame 'filter: alph_' | sed -n '3,8p' | paste -sd'|' -)"
check recent-open-by-session-name "yes" "$(CLAUDE_CONFIG_DIR="$no_past" stubbed session_raw claude "pha-2$ESC" > /dev/null 2>&1; frame 'filter: pha-2_' | grep -q '^>o alpha ' && echo yes || echo no)"
# The title of its terminal, without the status mark in front, says what an open chat is about;
# the host's name and the agent's say nothing.
echo '* Fix the parser' > "$work/stub.title-\$1"
for v in "$(hostname)" "* Claude Code" "claude" ""; do
  echo "$v" > "$work/stub.title-\$3"
  CLAUDE_CONFIG_DIR="$no_past" stubbed session_raw claude "$ESC" > /dev/null 2>&1
  check "recent-open-title <$([ "$v" = "$(hostname)" ] && echo host || echo "$v")>" "gamma|Fix the parser" "$(frame Home | sed -n '4,5p' | cut -c4-49 | sed 's/ *$//' | paste -sd'|' -)"
done
rm -f "$work/stub.title-\$3"

export CLAUDE_CONFIG_DIR="$no_past"
# The status lines, above the recent chats: the first three of what status_command prints, read
# once however many keys come, and no section when it prints nothing, fails or takes too long.
status_config() { recent_config "home_folder: $root/gamma"$'\n'"$1"; }
status_top() { stubbed session_raw claude "${1:-}$ESC" > /dev/null 2>&1; frame Projects | sed -n '3,9p' | paste -sd'|' -; }
chats_top=" Recent chats                                     Project  Last active|>o gamma                                          gamma    Thu Jan 1, 10:00 AM"
no_status="$chats_top| o Fix the parser                                 alpha    Thu Jan 1, 9:00 AM|   All chats...|| Projects|   gamma (default)          The gamma project"
status_config ""
check layout-status-no-key "$no_status" "$(status_top)"
status_config "status_command: echo run >> '$work/status.runs'; echo 'load 0.10'; echo 'disk 40%'"
check layout-status-two-lines " Status|   load 0.10|   disk 40%||$chats_top| o Fix the parser                                 alpha    Thu Jan 1, 9:00 AM" "$(status_top)"
# Keys, a filter and a folder's screen do not read it again; coming back from a chat does.
rm -f "$work/status.runs"; status_top "$DOWN$DOWN${UP}gam$DOWN$ENTER" > /dev/null
check layout-status-run-once "yes|1" "$(frame 'New chat' | grep -q '^ > New chat' && echo yes || echo no)|$(grep -c run "$work/status.runs")"
rm -f "$work/status.runs"; status_top "$ENTER" > /dev/null
check layout-status-run-after-chat "2" "$(grep -c run "$work/status.runs")"
status_config "status_command: seq 1 5"
check layout-status-three-at-most " Status|   1|   2|   3||$chats_top" "$(status_top)"
for v in "false" "echo text; exit 3" "true" "echo '  '" "no-such-command-here"; do
  status_config "status_command: $v"; check "layout-status-none <$v>" "$no_status" "$(status_top)"
done
# Too slow: ended after two seconds, with what it started.
status_config "status_command: echo text; sleep 31.7 & sleep 31.7"
began=$SECONDS; got="$(status_top)"
check layout-status-too-slow "$no_status|yes" "$got|$([ $((SECONDS - began)) -lt 8 ] && echo yes || echo no)"
if ps -A -o args= > /dev/null 2>&1; then check layout-status-too-slow-ended "0" "$(ps -A -o args= | grep -c '^sleep 31\.7')"; fi
# Colors and tabs in its output are taken out, and a line is cut to the width as any other.
status_config "status_command: printf '\\033[31mred\\033[0m\\tx\\r\\n%0100d\\n' 0"
check layout-status-cleaned " Status|   red x|   $(printf '%076d' 0)" "$(status_top | cut -d'|' -f1-3)"
check layout-status-classic "" "$(host_config "status_command: echo text"; session claude "$ESC"; plain_screen | grep -e Status -e text)"

# Colors: one per line, set before its text and reset at its end, with the cut on the text alone.
# painted <text>: the last line drawn that holds the text, its escape character as ^[.
painted() { tr -d '\r' < "$work/screen" | sed -e $'s/^\033\\[K//' -e $'s/\033/^[/g' | grep -F -- "$1" | tail -1; }
in_color() { NO_COLOR='' TERM="${2:-xterm}" stubbed session_raw claude "$1$ESC" > /dev/null 2>&1; }
status_config "status_command: echo 'load 0.10'"
wide="$(printf 'word %.0s' $(seq 1 30))"; echo "* $wide" > "$work/stub.title-\$1"
in_color ""
check layout-color-headers "^[[1;33m Status^[[0m|^[[1;32m Recent chats                                     Project  Last active^[[0m|^[[1;36m Projects^[[0m" "$(painted Status)|$(painted Recent)|$(painted ' Projects')"
check layout-color-rows "   load 0.10|^[[7m>^[[2mo^[[22m gamma                                          gamma    Thu Jan 1, 10:00 AM^[[0m|^[[35m   gamma (default)          The gamma project^[[0m|   delta                    " "$(painted load)|$(painted '>')|$(painted '(default)')|$(painted '   delta')"
check layout-color-cut " ^[[2mo^[[22m ${wide:0:42}...  alpha    Thu Jan 1, 9:00 AM^[[0m" "$(painted word)"
check layout-color-cut-on-text $'\033[1;32mabc\033[0m|\033[7m>\033[32mo\033[39m a\033[0m|\033[7m>\033[32m\033[39m\033[0m|abcd' \
  "$(cut_styled $'\033[1;32mabcdef' 3; printf '%s|' "$REPLY"; cut_styled $'\033[7m>\033[32mo\033[39m abc' 4; printf '%s|' "$REPLY"; cut_styled $'\033[7m>\033[32mo\033[39m abc' 1; printf '%s|' "$REPLY"; cut_styled abcdef 4; printf '%s' "$REPLY")"
in_color "$DOWN$DOWN$DOWN"
check layout-color-selected-default "^[[35;7m > gamma (default)          The gamma project^[[0m" "$(painted ' > ')"
in_color "$DOWN$DOWN$DOWN$DOWN"
check layout-color-selected-project "^[[7m > alpha                    Folded alpha.^[[0m" "$(painted ' > ')"
# No color: only the escape sequences that move the cursor and clear, and the same text.
no_sgr() { grep -q $'\033\\[[0-9;]*m' "$work/screen" && echo no || echo yes; }
in_color ""; got="$(plain_screen | sed $'s/\033\\[[0-9;]*m//g')"
for v in "1|xterm" "0|xterm" "|dumb"; do
  NO_COLOR="${v%|*}" TERM="${v#*|}" stubbed session_raw claude "$ESC" > /dev/null 2>&1
  check "layout-no-color <$v>" "yes|yes" "$(no_sgr)|$([ "$(plain_screen)" = "$got" ] && echo yes || echo no)"
done
rm -f "$work"/stub.title-*
export CLAUDE_CONFIG_DIR="$work/claude"

# What chat_state_command says: the order, the marks, the words. Chats at work or waiting first,
# then the rest, open or closed, each part by last activity. A chat it leaves out is idle with
# tmux's time, as is one whose line says something else.
states="$work/states"
state_config() { recent_config "chat_state_command: cat '$states'"$'\n'"${1:-}"; }
recent() { stubbed bash "$scripts/agent-menu.sh" --recent "${1:-claude}" 2>&1; }
brief() { cut -f1,2 | sed 's/	/ /' | paste -sd, -; }
state_config
{ open_row 1 one "$root/alpha" 1767258000; open_row 2 two "$root/alpha" 1767258001; open_row 3 three "$root/gamma" 1767258002
  open_row 4 four "$HOME" 1767258003; open_row 5 five "$root/alpha/sub" 1767265200; } > "$work/stub.sessions"
for i in 1 2 3 4 5; do echo "* Chat $i" > "$work/stub.title-\$$i"; done
printf '$1\tidle\t1767254400\tid-1\r\n$2\tworking\t1767250000\n$3\twaiting\t1767250005\tid-3\n$4\tasleep\tsoon\tnot an id\n$9\tworking\t1\tid-9\n' > "$states"
check recent-states "waiting	three	gamma	1767250005	Now - waiting on you	Chat 3
working	two	alpha	1767250000	Now	Chat 2
idle	five	alpha	1767265200	Thu Jan 1, 11:00 AM	Chat 5
idle	four	home	1767258003	Thu Jan 1, 9:00 AM	Chat 4
closed	s-ai	alpha	1767258000	Thu Jan 1, 9:00 AM	Second title" "$(recent)"
stubbed session_raw claude "$ESC" > /dev/null 2>&1
check recent-marks ">? Chat 3                                         gamma    Now - waiting on you
 * Chat 2                                         alpha    Now
 o Chat 5                                         alpha    Thu Jan 1, 11:00 AM
 o Chat 4                                         home     Thu Jan 1, 9:00 AM
   Second title                                   alpha    Thu Jan 1, 9:00 AM
   All chats..." "$(frame Home | sed -n '4,9p')"
NO_COLOR='' TERM=xterm stubbed session_raw claude "$ESC" > /dev/null 2>&1
check recent-mark-colors "^[[7m>^[[33m?^[[39m Chat 3| ^[[32m*^[[39m Chat 2| ^[[2mo^[[22m Chat 5|   Second title" \
  "$(painted 'Chat 3' | sed 's/  .*//')|$(painted 'Chat 2' | sed 's/  .*//')|$(painted 'Chat 5' | sed 's/  .*//')|$(painted 'Second title' | sed 's/\(title\) .*/\1/')"
utf8="$(locale -a 2>/dev/null | grep -i 'utf-\{0,1\}8$' | head -1)"
if [ -n "$utf8" ]; then
  LC_ALL="$utf8" stubbed session_raw claude "$ESC" > /dev/null 2>&1
  # The columns are counted in characters, so the marks move nothing.
  check recent-marks-utf8 $'>\xe2\x97\x90 Chat 3                                         gamma    Now \xc2\xb7 waiting on you\n \xe2\x97\x8f Chat 2                                         alpha    Now\n \xe2\x97\x8b Chat 5                                         alpha    Thu Jan 1, 11:00 AM|   All chats\xe2\x80\xa6' \
    "$(frame Home | sed -n '4,6p')|$(frame Home | sed -n 9p)"
fi

# One list: a chat that is open is not among the closed ones too, known by its id, or without one
# by its folder and title. Closed ones are in the order of their last message, whatever touched
# the file later.
state_config "recent_chats: 4"
open_row 1 one "$root/alpha" 1767258000 > "$work/stub.sessions"
printf '$1\tidle\t1767254400\ts-ai\n' > "$states"
check recent-open-not-closed-by-id "closed s-two,closed s-sub,idle one,closed s-noai" "$(recent | brief)"
printf '$1\tidle\t1767254400\n' > "$states"; echo '* Second title' > "$work/stub.title-\$1"
check recent-open-not-closed-by-title "closed s-two,closed s-sub,idle one,closed s-noai" "$(recent | brief)"
echo '* Chat 1' > "$work/stub.title-\$1"
check recent-other-title-both "closed s-ai,closed s-two,closed s-sub,idle one" "$(recent | brief)"
sess f-late s-late 202601011200 "$(uline "$root/gamma" '"asked long ago"' | sed 's/}$/,"timestamp":"2025-12-31T23:30:00.123Z"}/')" \
  '{"type":"system","subtype":"informational","content":"a notice","timestamp":"2026-01-01T12:00:00.000Z"}'
sess f-late s-newer 202601011100 "$(uline "$root/gamma" '"asked later"' | sed 's/}$/,"timestamp":"2026-01-01T10:59:59.000Z"}/')"
check recent-last-message "closed	s-newer	gamma	1767265199	Thu Jan 1, 10:59 AM	asked later" "$(recent | head -1)"
recent_config "recent_chats: 20"; : > "$work/stub.sessions"
check recent-last-message-order "yes" "$(recent | awk -F'\t' '$2 == "s-late" { ok = ($4 == 1767223800 && last >= $4) } { last = $4 } END { print ok ? "yes" : "no" }')"
rm -rf "$P/f-late"
# No useful title on its terminal: the chat's title in the store, and without one the project.
state_config "recent_chats: 1"; open_row 1 one "$root/alpha" 1767258000 > "$work/stub.sessions"
echo '* Claude Code' > "$work/stub.title-\$1"
printf '$1\tworking\t1767254400\ts-ai\n' > "$states"; check recent-title-from-store "Second title" "$(recent | cut -f6)"
printf '$1\tworking\t1767254400\tno-such-chat\n' > "$states"; check recent-title-from-project "alpha" "$(recent | cut -f6)"
# A chat that began with a slash command is not called after what that leaves in it.
sess f-slash s-slash 202601011300 "$(uline "$root/gamma" '"<command-name>/model</command-name>"')" "$(uline "$root/gamma" '"the real question"')"
check recent-title-slash-command "the real question" "$(: > "$work/stub.sessions"; recent | cut -f6)"
rm -rf "$P/f-slash"

# The size rule: recent_chats rows (5 without the key), and every chat at work or waiting past it.
for n in "|5" "recent_chats: 3|3" "recent_chats: '2'|2" "recent_chats: 0|0" "recent_chats: |5"; do
  recent_config "${n%|*}"; check "recent-size <${n%|*}>" "${n##*|}" "$(recent | grep -c .)"
done
recent_config "recent_chats: many"
check recent-size-refused "agent-menu: recent_chats 'many' is not a number of rows (0 to 999); using 5|6" "$(recent | head -1)|$(recent | grep -c .)"
for i in 1 2 3 4 5 6 7 8; do open_row "$i" "c$i" "$root/alpha" "$((1767260000 + i))"; echo "* Chat $i" > "$work/stub.title-\$$i"; done > "$work/stub.sessions"
for i in 1 2 3 4 5 6 7; do printf '$%s\t%s\t%s\tid-%s\n' "$i" "$([ $((i % 2)) = 0 ] && echo waiting || echo working)" "$((1767250000 + i))" "$i"; done > "$states"
state_config
check recent-more-than-five-busy "working c7,waiting c6,working c5,waiting c4,working c3,waiting c2,working c1" "$(recent | brief)"
stubbed session_raw claude "$ESC" > /dev/null 2>&1
check recent-more-than-five-drawn "7|yes" "$(frame Home | grep -c ' Now')|$(frame Home | grep -q '^   All chats' && echo yes || echo no)"
state_config "recent_chats: 0"
check recent-zero-still-busy "7" "$(recent | grep -c .)"
grep -v '^\$[4-7]' "$states" > "$states.few" && mv "$states.few" "$states"; state_config
check recent-idle-fill-the-rest "working c3,waiting c2,working c1,idle c8,idle c7" "$(recent | brief)"
# An open chat past the rule is found by the filter.
: > "$work/stub.log"
TMUX=x,1,0 TMUX_PANE=%7 stubbed session_raw claude "Chat 4$ENTER" > /dev/null 2>&1
check recent-filter-finds-hidden-open "yes" "$(grep -qF 'switch-client -c client-1 -t $4' "$work/stub.log" && echo yes || echo no)"

# Without the command, or when it fails, is too slow or prints something else: every open chat is
# idle with tmux's time.
printf '$1\tworking\t1767254400\tid-1\n' > "$states"
{ open_row 1 one "$root/alpha" 1767268800; open_row 2 two "$root/alpha" 1767268801; } > "$work/stub.sessions"
want="idle	two	alpha	1767268801	Thu Jan 1, 12:00 PM	Chat 2
idle	one	alpha	1767268800	Thu Jan 1, 12:00 PM	Chat 1"
recent_config; check recent-no-state-command "$want" "$(recent | head -2)"
for v in "cat '$states'; exit 3" "no-such-command-here" "true" "echo nonsense" "cat '$states'; sleep 31.6"; do
  recent_config "chat_state_command: $v"; began=$SECONDS
  check "recent-state-command-none <${v##*; }>" "$want|yes" "$(recent | head -2)|$([ $((SECONDS - began)) -lt 5 ] && echo yes || echo no)"
done

# Enter: an open chat is shown, a closed one resumed in its folder, `All chats` opens the session
# list, where an open chat is marked and Enter goes to it instead of opening it twice.
recent_config; : > "$work/stub.sessions"; rm -f "$work"/stub.title-*
check recent-warp-pick "cd -- '$root/alpha' && claude --fixture-flag --resume s-ai" "$(host_config "layout: projects"; session claude "$ENTER")"
check recent-warp-pick-second "cd -- '$root/alpha-two' && claude --fixture-flag --resume s-two" "$(session claude "$DOWN$ENTER")"
check recent-warp-all "cd -- '$root/alpha' && claude --fixture-flag --resume s-ai|yes" "$(session claude "All ch$ENTER$ENTER")|$(frame RESUME | grep -q 'RESUME a chat from any folder' && echo yes || echo no)"
check recent-all-escape-to-list "yes" "$(session claude "$DOWN$DOWN$DOWN$DOWN$DOWN$ENTER$ESC$ESC"; frame Home | grep -q '^>  All chats\.\.\.$' && echo yes || echo no)"
# The project a typed name finds comes before its past chats, and a past chat's own title finds it.
check recent-filter-project-first "cd -- '$root/gamma' && claude --fixture-flag" "$(session claude "gam$ENTER$ENTER")"
check recent-filter-title "cd -- '$root/alpha' && claude --fixture-flag --resume s-ai" "$(session claude "SECOND$ENTER")"
# A chat open in another Warp tab is left out: it cannot be shown from here.
export AGENT_MENU_PROCESS_SNAPSHOT="$work/snapshot.tsv"
ocrec "$AGENT_MENU_DIR/open-chats" s-ai 9101 2026-11-29T10:00:00.000Z 2026-11-29T10:00:01.000Z
check recent-warp-open-left-out "s-two" "$(recent | head -1 | cut -f2)"
rm -rf "$AGENT_MENU_DIR/open-chats"; unset AGENT_MENU_PROCESS_SNAPSHOT
# Another mode has another store, and so other chats.
printf 'mc:\n  args:\n  new: mc {args}\n  resume: mc {args} --resume\n  session_list: claude\n  mode: first\n  mode: other\n  other.sessions: %s\n' "$alt_store" >> "$AGENT_MENU_DIR/agents.yaml"
check recent-follows-mode "cd -- '$root/gamma' && mc --resume s-alt" "$(session mc "${DOWN}M$UP$UP$UP$UP$ENTER")"
rm -f "$(mode_file)"
# Without a session list, `All chats` is the agent's own resume line in the home folder.
printf 'codex:\n  new: codex\n  resume_all: codex resume --all\n' >> "$AGENT_MENU_DIR/agents.yaml"
awk '{ print } $0 == "layout: projects" { print "host: tmux" }' "$AGENT_MENU_DIR/agents.yaml" > "$work/recent-codex" && cp "$work/recent-codex" "$AGENT_MENU_DIR/agents.yaml"
open_row 1 one "$root/alpha" 1767268800 > "$work/stub.sessions"
stubbed session_raw codex "$DOWN$ENTER$ESC" > /dev/null 2>&1
check recent-no-list "yes|yes" "$(frame Home | grep -q '^ o alpha\|^>o alpha' && echo yes || echo no)|$(grep -qF "$HOME> codex resume --all" "$work/screen" && echo yes || echo no)"
state_config; echo '* Chat 1' > "$work/stub.title-\$1"; printf '$1\tidle\t1767254400\ts-ai\n' > "$states"; : > "$work/stub.log"
TMUX=x,1,0 TMUX_PANE=%7 stubbed session_raw claude "All ch${ENTER}second$ENTER" > /dev/null 2>&1
check recent-all-enters-open "yes|yes|no" "$(frame '(open) Second title' | grep -q '^ > (open) Second title' && echo yes || echo no)|$(grep -qF 'switch-client -c client-1 -t $1' "$work/stub.log" && echo yes || echo no)|$(grep -q new-session "$work/stub.log" && echo yes || echo no)"

# Refreshing keeps the selection on its chat: moved, ended and now closed, or gone.
AGENT=claude; MODE=""; SESSION_KIND=claude; ROOT="$root"; MENU_HOME="$HOME"; HAVE_TMUX=1; MENU_HOST=tmux; RECENT_MAX=5; HOST_NAME=""
refreshed() { # refreshed <item> <sessions> <states>: what the item is after they changed
  reload_recent chat >/dev/null 2>&1; load_recent; printf '%s' "$2" > "$work/stub.sessions"; printf '%s' "$3" > "$states"; reload_recent "$1"; printf '%s|' "$REPLY"
}
s1="$(open_row 1 one "$root/alpha" 1767268800)"$'\n'; s2="$(open_row 2 two "$root/alpha" 1767268801)"$'\n'
printf '%s' "$s1$s2" > "$work/stub.sessions"; printf '$1\tidle\t1767268800\ts-ai\n' > "$states"
check recent-selection-kept "chat 0|chat 0|all|" "$(PATH="$work/stub:$PATH"; load_recent
  printf '$1\tworking\t1767268800\ts-ai\n' > "$states"; reload_recent "chat 1"; printf '%s|' "$REPLY"
  printf '%s' "$s2" > "$work/stub.sessions"; load_open; printf '%s' "$s1" > "$work/stub.sessions"; load_recent; : > "$work/stub.sessions"; reload_recent "chat 0"; printf '%s|' "$REPLY"
  reload_recent all; printf '%s|' "$REPLY")"
printf '%s' "$s1$s2" > "$work/stub.sessions"; : > "$states"
check recent-selection-gone "chat gone" "$(PATH="$work/stub:$PATH"; load_recent; : > "$work/stub.sessions"; reload_recent "chat 0"; printf '%s' "$REPLY")"
# What was read of the store is read again only when the file changed.
check recent-store-read-once "yes|0|1" "$(PATH="$work/stub:$PATH"; load_past 3; first="${PAST[*]}"; reads=0
  eval "real_$(declare -f read_session)"; read_session() { reads=$((reads + 1)); real_read_session "$@"; }
  load_past 3; [ "$first" = "${PAST[*]}" ] && printf 'yes|%s|' "$reads"; touch -t 202601010901 "$P/f-alpha/s-ai.jsonl"; load_past 3; printf '%s' "$reads")"
touch -t 202601010900 "$P/f-alpha/s-ai.jsonl"
HAVE_TMUX=0; MENU_HOST=warp; MENU_HOME=""; ROOT=""; MODE=""; HOST_NAME=""

# Dates, in the zone of the user; the day before is found across a change of the clocks.
when() { last_active "$(( $1 ))" "$2"; printf '%s|' "$REPLY"; }
now=1798670400 # Wed Dec 30 2026, 22:40 UTC
check recent-dates "Today, 10:40 PM|Today, 12:00 AM|Yesterday, 11:59 PM|Yesterday, 12:00 AM|Mon Dec 28, 11:59 PM|Tue Dec 1, 12:05 PM||" \
  "$(when now "$now"; when 1798588800 "$now"; when 1798588799 "$now"; when 1798502400 "$now"; when 1798502399 "$now"; when 1796126700 "$now"; when 0 "$now")"
if [ "$(TZ=America/New_York date +%Z)" != "$(TZ=UTC date +%Z)" ]; then
  # Nov 1 2026 has 25 hours there, Mar 14 2027 has 23: half past midnight and late in the day after.
  check recent-dates-clock-change "Yesterday, 11:30 PM|Yesterday, 12:30 AM|Yesterday, 12:30 AM|" \
    "$(export TZ=America/New_York; when 1793593800 1793597400; when 1793507400 1793680200; when 1805002200 1805167800)"
fi

# The project a chat belongs to.
ROOT="$root"; MENU_HOME="$work/chats"
check recent-project-label "alpha|alpha|home|home|projects|elsewhere" "$(for v in "$root/alpha" "$root/alpha/sub/deep/" "$HOME" "$work/chats" "$root" /x/elsewhere; do project_label "$v"; echo "$REPLY"; done | paste -sd'|' -)"
MENU_HOME="$root/alpha"; check recent-project-label-home-project "alpha" "$(project_label "$root/alpha"; echo "$REPLY")"
ROOT=""; MENU_HOME=""

# On a narrow terminal the project's column goes, and nothing is wider than the terminal.
rows=(); offset=0; all=1; RC_STATE=(working closed); RC_DESC=("A chat with quite a long title indeed" Short); RC_PROJ=(alpha beta); RC_WHEN=(Now "Mon Dec 28, 12:40 PM"); TTY_W=46
recent_section 1 2 0 1
check recent-narrow " Recent chats            Last active
 * A chat with quite...  Now
>  Short                 Mon Dec 28, 12:40 PM
   All chats..." "$(printf '%s\n' "${rows[@]}" | sed '/^$/d')"
TTY_W=80

# Many chats at work: the list scrolls, `All chats` and the home folder stay in view, and no screen
# is taller than the terminal.
for i in $(seq 1 20); do open_row "$i" "chat-$i" "/x/chat-$i" "$((1767260000 - i))"; done > "$work/stub.sessions"
for i in $(seq 1 20); do printf '$%s\tworking\t%s\n' "$i" "$((1767250000 - i))"; done > "$states"
rm -f "$work"/stub.title-*
fourteen="$(printf "$DOWN%.0s" $(seq 1 14))"
state_config; stubbed session_raw claude "$fourteen$ESC" > /dev/null 2>&1
check recent-scrolls "yes|yes|yes|yes|24" "$(frame '>* chat-15 ' | grep -q '^>\* chat-15 ' && echo yes || echo no)|$(frame '>* chat-15 ' | grep -q ' more, Up/Down scrolls' && echo yes || echo no)|$(frame '>* chat-15 ' | grep -q '^   All chats' && echo yes || echo no)|$(frame '>* chat-15 ' | grep -q '^   Home (default)' && echo yes || echo no)|$(frame '>* chat-15 ' | wc -l | tr -d ' ')"
state_config "home_folder: $root/gamma"$'\n'"status_command: seq 1 3"
stubbed session_raw claude "$fourteen$ESC" > /dev/null 2>&1
check recent-with-status "yes|   gamma (default)          The gamma project" "$([ "$(frame '>* chat-15 ' | wc -l)" -le 24 ] && echo yes || echo no)|$(frame '>* chat-15 ' | grep default)"

# claude-chat-state.sh: made-up session files, panes and processes (ids no real process has).
helper="$scripts/claude-chat-state.sh"; cs="$work/chat-state"; mkdir -p "$cs/bin" "$cs/config/sessions"
printf '#!/usr/bin/env bash\ncat "%s"\n' "$cs/panes" > "$cs/bin/tmux"
printf '#!/usr/bin/env bash\ncat "%s"\n' "$cs/procs" > "$cs/bin/ps"
chmod +x "$cs/bin/tmux" "$cs/bin/ps"
helped() { CLAUDE_CONFIG_DIR="$cs/config" PATH="$cs/bin:$PATH" bash "$helper" | LC_ALL=C sort; }
# csess <pid> <id> <status> <status time> [<more>]: a session file, without a newline at its end.
csess() { printf '{"pid":%s,"sessionId":"%s","cwd":"/x","startedAt":1767250000123,"name":"says \\"status\\":\\"waiting\\" in its name","status":"%s"%s%s}' "$1" "$2" "$3" "${4:+,\"statusUpdatedAt\":$4}" "${5:-}" > "$cs/config/sessions/$1.json"; }
printf '1\t$1\t90000100\n1\t$2\t90000200\n1\t$3\t90000300\n1\t$4\t90000400\n1\t$5\t90000500\n\t$6\t90000600\n1\t$7\t90000700\n' > "$cs/panes"
{ for i in 1 2 3 4 5 6 7; do printf '90000%s00 1 Ss bash menu\n90000%s01 90000%s00 Sl+ claude\n' "$i" "$i" "$i"; done
  printf '%s\n' '90000102 90000101 Sl node /x/@example/mcp/cli.js' '90000103 90000101 S /bin/sh -c ~/bin/statusline.sh' '90000104 90000101 Z sleep' '90000105 90000101 S caffeinate -i' \
    '90000402 90000401 Ss /bin/bash -c source /x/shell-snapshots/s.sh && grep mcp x' '90000202 90000201 Ss /bin/bash -c claude -p' '90000203 90000202 S claude -p'; } > "$cs/procs"
csess 90000101 id-1 idle 1767250100999; csess 90000201 id-2 waiting 1767250200000; csess 90000203 id-2-inner busy 1767250299000
csess 90000301 id-3 busy 1767250300000; csess 90000401 id-4 idle 1767250400000; csess 90000501 id-5 "something new" ""
csess 90000601 id-6 busy 1767250600000; csess 90000801 id-gone busy 1767250800000; echo '{"pid":900' > "$cs/config/sessions/90000701.json.tmp"
check state-helper "\$1	idle	1767250100	id-1
\$2	waiting	1767250200	id-2
\$3	working	1767250300	id-3
\$4	working	1767250400	id-4
\$5	idle	1767250000	id-5" "$(helped)"
# A half written file gives no more than an idle chat, and a process id used again gives none.
printf '{"pid":90000701,"sess' > "$cs/config/sessions/90000701.json"
check state-helper-half-written "\$7	idle	0	" "$(helped | tail -1)"
rm -f "$cs/config/sessions"/*
if [ -r "/proc/$$/stat" ]; then
  printf '1\t$1\t%s\n' "$$" > "$cs/panes"; printf '%s 1 Ss bash\n' "$$" > "$cs/procs"
  start="$(sed 's/.*) //' "/proc/$$/stat" | cut -d' ' -f20)"
  csess "$$" id-now busy 1767250100000 ",\"procStart\":\"$start\""; got="$(helped)"
  csess "$$" id-old busy 1767250100000 ',"procStart":"1"'
  check state-helper-process-id-used-again "\$1	working	1767250100	id-now|" "$got|$(helped)"
fi
rm -f "$cs/config/sessions"/*; check state-helper-no-chats "|0" "$(helped)|$(CLAUDE_CONFIG_DIR="$cs/none" PATH="$cs/bin:$PATH" bash "$helper"; echo $?)"
printf '#!/bin/sh\nexit 1\n' > "$cs/bin/tmux"; check state-helper-no-tmux-server "1" "$(CLAUDE_CONFIG_DIR="$cs/config" PATH="$cs/bin:$PATH" bash "$helper"; echo $?)"
if [ "$lc_all_before" = unset ]; then unset LC_ALL; else LC_ALL="$lc_all_before"; fi
: > "$work/stub.sessions"
rm -rf "$root/alpha/sub" "$root/alpha-two" "$root/no-chats" "$HOME/below" "$P/f-alpha-sub" "$P/f-alpha-two" "$P/f-home" "$P/f-home-sub"

# --- 8. The menu with `host: tmux` end to end, on two private tmux servers (-L, sockets in the
# temp folder): the menu's chats run on the inner one, and the outer one is the terminal the
# menu is used in. No other tmux server is reached. The inner server's tmux.conf sets the options
# that would work against the menu (a detached session destroyed, a client moved to another
# session when its own ends, a pane kept after its program), which the menu overrides.
if [ -z "$real_tmux" ]; then echo "SKIP  tmux end to end: tmux is not installed"
else
  export TMUX_TMPDIR="$work"
  # The launch lines name a stub, never a real agent CLI.
  printf 'host: tmux\nprojects_root: %s\nclaude:\n  args: --fixture-flag\n  new: stub-chat {args}\n  resume: stub-chat {args} --resume\nbroken:\n  new: no-such-agent-command\n' "$root" > "$AGENT_MENU_DIR/agents.yaml"
  # A folder name with what tmux treats specially: a dot, a format, a separator at the end.
  odd="$root/my.app #S;"; mkdir -p "$odd" "$work/e2e" "$work/notmux"
  printf 'set -g destroy-unattached on\nset -g detach-on-destroy off\nset -wg remain-on-exit on\n' > "$work/e2e/tmux.conf"
  printf '#!/usr/bin/env bash\nexec "%s" -L "%s" -f "%s" "$@"\n' "$real_tmux" "$inner_server" "$work/e2e/tmux.conf" > "$work/e2e/tmux"
  # The stub chat: its folder and arguments to a file, then lines until `quit`.
  printf '#!/usr/bin/env bash\n{ pwd; printf "%%s\\n" "$@"; } > "%s"\necho "STUB CHAT $*"\nwhile IFS= read -r l; do [ "$l" != quit ] || exit 0; done\n' "$work/chat.ran" > "$work/e2e/stub-chat"
  chmod +x "$work/e2e/tmux" "$work/e2e/stub-chat"
  inner() { "$work/e2e/tmux" "$@"; }
  outer() { "$real_tmux" -L "$outer_server" -f /dev/null "$@"; }
  screen_has() { outer capture-pane -p -t '=term:' 2>/dev/null | grep -qF -- "$1"; }
  screen_lacks() { ! screen_has "$1"; }
  screen_like() { outer capture-pane -p -t '=term:' 2>/dev/null | grep -q -- "$1"; }   # a regular expression
  screen_unlike() { ! screen_like "$1"; }
  attached_to() { [ "$(inner list-clients -F '#{client_session}' 2>/dev/null | LC_ALL=C sort | paste -sd, -)" = "$1" ]; }
  # within <command...>: yes once it succeeds, no after ten seconds.
  within() { local i; for ((i = 0; i < 200; i++)); do "$@" && { echo yes; return; }; sleep 0.05; done; echo no; }
  # step <command...>: a step the next keys depend on; only a timeout is reported.
  step() { [ "$(within "$@")" = yes ] || check "e2e-step $*" yes "no, on screen: $(outer capture-pane -p -t term | grep . | paste -sd'|' -)"; }
  keys() { outer send-keys -t term "$@"; }
  # terminal <PATH> <command>: the command in a fresh outer terminal, then what it printed on stdout.
  terminal() {
    outer kill-session -t '=term' 2>/dev/null
    printf 'export PATH=%s SHELL=%s\nunset TMUX TMUX_PANE\n%s\necho "LEFT $? <$(cat "%s")>"\nexec cat\n' "$(shell_quote "$1")" "$(shell_quote "$BASH")" "$2" "$work/menu.out" > "$work/term.sh"
    : > "$work/menu.out"
    outer new-session -d -s term -x 110 -y 30 "bash '$work/term.sh'"
  }
  menu_run="bash '$scripts/agent-menu.sh'"
  # One session that stays, so the outer server does not exit between two terminals.
  outer new-session -d -s keep cat
  terminal "$work/e2e:$PATH" "echo A LINE BEFORE; $menu_run claude > '$work/menu.out'"
  check e2e-menu-shown "yes|no" "$(within screen_has '> Home')|$(screen_has 'Running chats' && echo yes || echo no)"
  # top_line: the first line on the screen.
  top_line() { outer capture-pane -p -t '=term:' | sed -n 1p; }
  check e2e-menu-on-empty-screen " claude" "$(top_line)"
  keys Down Down Enter; step screen_has 'NEW session'
  keys -l my; keys Enter
  check e2e-chat-shown "yes" "$(within screen_has 'STUB CHAT --fixture-flag')"
  check e2e-chat-folder-and-line "$odd|--fixture-flag" "$(paste -sd'|' "$work/chat.ran")"
  check e2e-chat-session "my-app-S|1|1|$odd" "$(inner list-sessions -F '#{session_name}|#{@agent_menu}|#{session_attached}|#{session_path}')"
  inner new-session -d -s unrelated cat \; set-option -t unrelated destroy-unattached off
  keys C-b d
  check e2e-detach-back-to-menu "yes|yes" "$(within screen_has '> my-app-S                 detached  claude   my.app #S;')|$(screen_lacks unrelated && echo yes || echo no)"
  check e2e-detach-line-gone " claude|yes" "$(top_line)|$(screen_lacks '[detached' && echo yes || echo no)"
  check e2e-chat-still-runs "my-app-S	detached	claude	$odd" "$(LC_ALL=C PATH="$work/e2e:$PATH" bash "$scripts/agent-menu.sh" --running)"
  keys Enter
  check e2e-reattach "yes|yes" "$(within attached_to my-app-S)|$(within screen_has 'STUB CHAT')"
  keys C-b d; step screen_has 'Running chats'
  # A second chat in the same folder, then a past chat from the session list.
  keys Down Down Down Enter; step screen_has 'NEW session'
  keys -l my; keys Enter
  check e2e-second-chat-suffix "yes" "$(within attached_to my-app-S-2)"
  step screen_has 'STUB CHAT'; keys C-c
  check e2e-chat-end-back-to-menu "yes|my-app-S,unrelated" "$(within screen_has '> my-app-S ')|$(inner list-sessions -F '#{session_name}' | LC_ALL=C sort | paste -sd, -)"
  check e2e-chat-end-line-gone " claude|yes" "$(top_line)|$(screen_lacks '[exited]' && echo yes || echo no)"
  keys Down Down Enter; step screen_has 'RESUME a chat from any folder'; keys Enter
  check e2e-resume "yes|$root/alpha|--fixture-flag|--resume|s-ai" "$(within attached_to alpha)|$(step screen_has 'STUB CHAT'; paste -sd'|' "$work/chat.ran")"
  # A chat that ends while the menu is on screen leaves the list without a key.
  keys C-b d; step screen_has '> alpha                    detached'
  inner kill-session -t '=alpha'
  check e2e-list-refreshes "yes" "$(within screen_lacks 'alpha                    detached')"
  keys Escape
  check e2e-escape-leaves "yes" "$(within screen_has 'LEFT 0 <>')"
  check e2e-nothing-of-warp "no|no" "$([ -e "$AGENT_MENU_DIR/open-chats" ] && echo yes || echo no)|$([ -e "$AGENT_MENU_DIR/restore-state.txt" ] && echo yes || echo no)"

  # Through eval, as a tab config runs it: the menu prints nothing for the shell.
  terminal "$work/e2e:$PATH" "eval \"\$($menu_run broken | tee '$work/menu.out')\""
  step screen_has 'Running chats'; keys Down Enter
  check e2e-failed-chat-waits "yes" "$(within screen_has 'the chat ended at once (exit status 127)')"
  keys Enter
  check e2e-failed-chat-back-to-menu "yes" "$(within screen_has 'Running chats')"
  keys Escape
  check e2e-eval-prints-nothing "yes" "$(within screen_has 'LEFT 0 <>')"

  # The menu itself inside tmux: the client is switched, not nested, and comes back at the end,
  # though another session was used last.
  inner new-session -d -s hub -x 110 -y 29 "PATH=$(shell_quote "$work/e2e:$PATH") $menu_run claude" \; set-option -t hub destroy-unattached off
  terminal "$work/e2e:$PATH" "tmux attach-session -t hub"
  step screen_has 'Running chats'; keys Down Down Down Enter
  step screen_has 'NEW session'; keys -l gamma; keys Enter
  check e2e-inside-switches "yes|1" "$(within attached_to gamma)|$(inner list-clients | wc -l | tr -d ' ')"
  step screen_has 'STUB CHAT --fixture-flag'
  outer new-session -d -s other "bash -c 'unset TMUX; exec $(shell_quote "$work/e2e/tmux") attach-session -t unrelated'"
  step attached_to gamma,unrelated; outer send-keys -t other x
  keys quit Enter
  check e2e-inside-end-back-to-menu "yes|yes" "$(within attached_to hub,unrelated)|$(within screen_has '> my-app-S ')"

  # The projects layout: a chat started from a folder's screen, detached, first in the list, and
  # gone from it once it ends; the selection moves on to the chat in its place.
  { echo "layout: projects"; echo "status_command: echo run >> '$work/status.runs'; echo status \$(grep -c run '$work/status.runs')"; cat "$AGENT_MENU_DIR/agents.yaml"; } > "$work/layout.yaml" && cp "$work/layout.yaml" "$AGENT_MENU_DIR/agents.yaml"
  rm -f "$work/status.runs"
  terminal "$work/e2e:$PATH" "$menu_run claude > '$work/menu.out'"
  step screen_has 'Home (default)'; keys -l delt; step screen_has 'filter: delt_'; keys Enter
  step screen_has 'New chat'
  check e2e-layout-folder "yes|yes" "$(within screen_has 'multi first')|$(screen_lacks 'Second title' && echo yes || echo no)"
  keys Enter
  check e2e-layout-chat "yes|$root/delta" "$(within attached_to delta,unrelated)|$(step screen_has 'STUB CHAT --fixture-flag'; head -1 "$work/chat.ran")"
  keys C-b d
  check e2e-layout-running-first "yes|yes" "$(within screen_like '^>. delta  *delta  *Today, ')|$(screen_has 'Home (default)' && echo yes || echo no)"
  check e2e-layout-status-again " claude|yes" "$(top_line)|$(screen_has 'status 2' && echo yes || echo no)"
  inner kill-session -t '=delta'
  check e2e-layout-list-refreshes "yes|yes" "$(within screen_unlike 'delta  *delta  *Today, ')|$(within screen_like '^>. my\.app #S;  *my\.app #S;  *Today, ')"
  keys Escape
  check e2e-layout-escape-leaves "yes" "$(within screen_has 'LEFT 0 <>')"
  # A launch that fails: what was said about it stays, above the menu.
  terminal "$work/e2e:$PATH" "$menu_run broken > '$work/menu.out'"
  step screen_has 'Home (default)'; keys -l delt; step screen_has 'filter: delt_'; keys Enter
  step screen_has 'New chat'; keys Down Enter
  check e2e-layout-failure-stays "yes|yes" "$(within screen_has "has no 'resume' line")|$(within screen_has 'Home (default)')"
  keys Escape; step screen_has 'LEFT 0 <>'
  grep -v -e '^layout:' -e '^status_command:' "$work/layout.yaml" > "$AGENT_MENU_DIR/agents.yaml"

  # Without tmux: one line says so, and the chat runs in the menu's own terminal.
  for t in bash cat cut date dirname grep head mkdir mv paste ps sed sort stat stty tail tr tty awk; do
    t="$(command -v "$t")" && ln -s "$t" "$work/notmux/${t##*/}"
  done
  ln -s "$work/e2e/stub-chat" "$work/notmux/stub-chat"
  terminal "$work/notmux" "$menu_run claude 2>'$work/notmux.err' > '$work/menu.out'"
  check e2e-no-tmux-menu "yes|agent-menu: tmux is not installed; chats run directly in this terminal until it is" "$(within screen_has '> Home')|$(cat "$work/notmux.err")"
  keys Enter
  check e2e-no-tmux-runs-directly "yes|$HOME|--fixture-flag" "$(within screen_has 'STUB CHAT --fixture-flag')|$(paste -sd'|' "$work/chat.ran")"
  # Ctrl+C ends that chat, not the menu.
  keys C-c; step screen_has '> Home'; keys Escape
  check e2e-no-tmux-back-to-menu "yes" "$(within screen_has 'LEFT 0 <>')"
fi

if [ "$failures" -gt 0 ]; then echo "$failures FAILURE(S)"; exit 1; fi
echo "All $total cases passed."
