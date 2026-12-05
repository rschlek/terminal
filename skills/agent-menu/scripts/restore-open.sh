#!/usr/bin/env bash
# restore-open: reopens the chats that are due back when Warp starts fresh. agent-menu.sh
# sources it at every interactive start; on a fresh Warp start it opens each due chat after
# the first in a new Warp tab and hands the first back to the menu, which prints that chat's
# launch for its own tab to eval. macOS and Linux; bash 3.2 or later, nothing beyond ps,
# date and the platform's link opener. The Windows twin is restore-open.ps1.
#
# Source it after agent-menu.sh, whose functions it uses (menu_dir, agent_command,
# shell_quote); it defines functions only.
#
# A FRESH START is a Warp instance (the Warp process id and its start time) other than the one
# stored at the last restore, in restore-state.txt in the agent-menu folder. To keep the
# normal menu fast, the stored process is looked up first (one ps and one date): while it
# still runs with the stored start time, this tab is in that Warp and nothing more is done.
# Only otherwise does the menu walk up its parent processes to the nearest Warp process, by
# the open-chat record's rule (restore-record.sh), and compare that.
#
# ONE TAB RESTORES. The tab that creates restore-<pid>-<start ms>.lock for the current Warp
# (bash's noclobber, an exclusive create that fails when the file exists) restores; any other
# tab shows the normal menu. The winner stores the current Warp in restore-state.txt (a temp
# file renamed into place) and deletes the lock files of earlier Warps.
#
# THE RESTORE. restore-due.sh, run once with --prune, picks the due chats and tidies the record
# on the same verdicts, and with --log first appends them to restore-log.txt (the last 10
# restores kept); with no restore-state.txt yet (the first restore after setup) it also
# gets --latest-only, so only the Warp that closed last comes back. Each chat it reopens is
# stamped into the current Warp (rd_stamp_reopen: warp_pid, warp_start, last_start now,
# last_start_source `reopen`): a tab after its link opened, the first chat before it is handed
# back. So a reopened Codex chat, which records nothing until its first prompt, is judged under
# this Warp by the gone sweep and the next restore. For each due chat after the
# first, in the order first opened, a self-deleting tab config goes into Warp's tab_configs
# folder and is opened as warp://tab_config/<name> (with `open` on macOS, `xdg-open` on
# Linux), 1.5 s apart, from a subshell with the CLAUDE* and ANTHROPIC* variables unset. The
# config's one command deletes the config file, then `cd -- '<folder>' && export
# AGENT_MENU_ENTRY=... AGENT_MENU_MODE=... && <resume line> <session id>`, then unsets the two
# markers; the folder is in its directory field too. A chat whose entry is gone from
# agents.yaml, or whose folder no longer exists, is left out with a message and stays due.
#
# Functions:
#   ro_read_state                RO_STATE_PID, RO_STATE_START, RO_STATE_MS; exit 1 when none
#   ro_write_state <pid> <start>
#   ro_menu_warp                 RO_WARP_PID, RO_WARP_START (ISO), RO_WARP_MS; exit 1 when no Warp
#   ro_warp_running <pid> <ms>   exit 0 while that Warp process runs
#   ro_fresh_warp                RO_WARP_*, exit 0 on a fresh start (reads the state itself)
#   ro_enter_lock <pid> <ms>     exit 0 for the one tab that restores
#   ro_tab_config <dir> <id> <folder> <entry> <mode> <line> [<name>]
#                                RO_CFG_NAME, RO_CFG_PATH, RO_CFG_COMMAND, RO_CFG_TEXT; the
#                                config is named <name> when given (the chats skill's open),
#                                else agent-menu-reopen-<id>
#   ro_open_link <link>
#   ro_start_restore <scripts dir>
#                                the whole restore; exit 0 with RO_DIR, RO_LINE, RO_ENTRY,
#                                RO_MODE and RO_ID set to the first chat, exit 1 for the
#                                normal menu. Messages go to fd 3 (the menu's terminal).
#
# Environment (tests only):
#   AGENT_MENU_ANCESTRY    a file standing in for the process table: one
#                          `<pid><TAB><name><TAB><start>` line per process, from the menu's
#                          parent upward; a process not listed is not running
#   AGENT_MENU_OPEN_LINK   a program run as `<program> <link>` instead of open or xdg-open

# The pause between two reopened tabs, as on Windows.
RO_DELAY=1.5
# Every reopen tab config's file name starts with this, so leftovers can be told apart.
RO_PREFIX=agent-menu-reopen-
# Two start times of one process within this many milliseconds name the same process (the
# record keeps whole seconds here), as in restore-due.
RO_SAME_START_MS=2000

# ro_iso_ms <text>: REPLY = UTC ISO-8601 as milliseconds since 1970 (as rd_iso_ms in
# restore-due.sh, by the days-from-civil formula); exit 1 when unreadable.
ro_iso_ms() {
  local re='^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(\.([0-9]{1,9}))?Z$'
  local y m d hh mm ss fr ms era yoe doy doe
  [[ "$1" =~ $re ]] || return 1
  y=$((10#${BASH_REMATCH[1]})); m=$((10#${BASH_REMATCH[2]})); d=$((10#${BASH_REMATCH[3]}))
  hh=$((10#${BASH_REMATCH[4]})); mm=$((10#${BASH_REMATCH[5]})); ss=$((10#${BASH_REMATCH[6]}))
  fr="${BASH_REMATCH[8]}000"; ms=$((10#${fr:0:3}))
  ((y >= 1 && m >= 1 && m <= 12 && d >= 1 && d <= 31 && hh < 24 && mm < 60 && ss < 60)) || return 1
  ((m <= 2)) && y=$((y - 1))
  era=$((y / 400)); yoe=$((y - era * 400))
  doy=$(( (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1 ))
  doe=$((yoe * 365 + yoe / 4 - yoe / 100 + doy))
  REPLY=$(( ((era * 146097 + doe - 719468) * 86400 + hh * 3600 + mm * 60 + ss) * 1000 + ms ))
}
# ro_iso_start <start>: REPLY = a `ps -o lstart` start (or an ISO one, kept) as UTC ISO-8601,
# whole seconds, as restore-record.sh writes it.
ro_iso_start() {
  local e
  case "$1" in
    ''|-) return 1 ;;
    [0-9][0-9][0-9][0-9]-*T*) REPLY="$1"; return 0 ;;
  esac
  e="$(LC_ALL=C date -d "$1" +%s 2>/dev/null)" || e="$(LC_ALL=C date -j -f '%a %b %d %T %Y' "$1" +%s 2>/dev/null)" || return 1
  REPLY="$(date -u -d "@$e" +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null || date -u -r "$e" +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null)" || return 1
  [ -n "$REPLY" ]
}
# ro_is_warp <name> [args]: the record's rule - the program's file name starts with "warp",
# or it runs from a macOS app bundle whose path names Warp.
ro_is_warp() {
  local n="${1##*/}" a="${2:-$1}"
  n="${n##*\\}"
  case "$n" in [Ww][Aa][Rr][Pp]*) return 0 ;; esac
  case "$a" in *.app/Contents/MacOS/*) case "$a" in *[Ww][Aa][Rr][Pp]*) return 0 ;; esac ;; esac
  return 1
}

# --- The restore state: one `<warp pid><TAB><warp start>` line, the Warp last restored for.
ro_state_path() { printf '%s/restore-state.txt\n' "$(menu_dir)"; }
ro_read_state() {
  local f line p s
  f="$(ro_state_path)"
  [ -f "$f" ] || return 1
  line=""
  IFS= read -r line < "$f" || [ -n "$line" ] || return 1
  case "$line" in *"	"*) ;; *) return 1 ;; esac
  p="${line%%	*}"; s="${line#*	}"; s="${s%%[[:space:]]*}"
  [[ "$p" =~ ^[0-9]{1,10}$ ]] || return 1
  ro_iso_ms "$s" || return 1
  RO_STATE_PID="$p"; RO_STATE_START="$s"; RO_STATE_MS="$REPLY"
}
ro_write_state() {
  local f tmp
  f="$(ro_state_path)"; tmp="$f.$$.tmp"
  printf '%s\t%s\n' "$1" "$2" > "$tmp" && mv -f "$tmp" "$f" || { rm -f "$tmp"; return 1; }
}

# Warp's tab_configs folder; WARP_TAB_CONFIGS_DIR overrides it, as for setup.
ro_tab_configs_dir() {
  if [ -n "${WARP_TAB_CONFIGS_DIR:-}" ]; then printf '%s\n' "$WARP_TAB_CONFIGS_DIR"
  elif [ "$(uname -s)" = Darwin ]; then printf '%s\n' "$HOME/.warp/tab_configs"
  else printf '%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}/warp-terminal/tab_configs"; fi
}

# --- The nearest Warp process above the menu: `<pid> TAB <start>` from one ps snapshot walked
# in awk (as restore-record.sh does), or from the AGENT_MENU_ANCESTRY file in tests.
ro_warp_line() {
  if [ -n "${AGENT_MENU_ANCESTRY:-}" ]; then
    local p n s
    while IFS='	' read -r p n s; do
      [ -n "$p" ] || continue
      if ro_is_warp "$n"; then printf '%s\t%s\n' "$p" "$s"; return 0; fi
    done < "$AGENT_MENU_ANCESTRY"
    return 0
  fi
  LC_ALL=C ps -A -o pid= -o ppid= -o lstart= -o args= 2>/dev/null | awk -v start="$PPID" '
    function iswarp(nm, args,   n, parts) {
      n = split(nm, parts, "\\"); nm = parts[n]; sub(/.*\//, "", nm); nm = tolower(nm)
      return (substr(nm, 1, 4) == "warp" || (index(args, ".app/Contents/MacOS/") && index(tolower(args), "warp")))
    }
    $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ {
      pid = $1; ppid[pid] = $2; ls[pid] = $3 " " $4 " " $5 " " $6 " " $7
      a = ""; for (i = 8; i <= NF; i++) a = a (i > 8 ? " " : "") $i; args[pid] = a
    }
    END {
      p = start
      for (n = 0; n < 64 && (p in ppid); n++) {
        split(args[p], w, " ")
        if (iswarp(w[1], args[p])) { print p "\t" ls[p]; exit }
        if (ppid[p] == p || ppid[p] == 0) break
        p = ppid[p]
      }
    }'
}
ro_menu_warp() {
  local line
  line="$(ro_warp_line)"
  [ -n "$line" ] || return 1
  RO_WARP_PID="${line%%	*}"
  ro_iso_start "${line#*	}" || return 1
  RO_WARP_START="$REPLY"
  ro_iso_ms "$RO_WARP_START" || return 1
  RO_WARP_MS="$REPLY"
}
# ro_warp_running <pid> <start ms>: exit 0 while a Warp process with this id and start time
# runs: one ps and one date.
ro_warp_running() {
  local out lst a1 a2 a3 a4 a5 args e ms d
  if [ -n "${AGENT_MENU_ANCESTRY:-}" ]; then
    local p n s
    while IFS='	' read -r p n s; do
      [ "$p" = "$1" ] && ro_is_warp "$n" && ro_iso_ms "$s" || continue
      d=$((REPLY - $2)); [ "$d" -lt 0 ] && d=$((-d))
      [ "$d" -le "$RO_SAME_START_MS" ] && return 0
    done < "$AGENT_MENU_ANCESTRY"
    return 1
  fi
  out="$(LC_ALL=C ps -p "$1" -o lstart= -o args= 2>/dev/null)" || return 1
  out="${out#"${out%%[![:space:]]*}"}"
  [ -n "$out" ] || return 1
  # lstart is five words (Sun Nov 29 19:21:49 2026); the arguments follow.
  read -r a1 a2 a3 a4 a5 args <<EOF
$out
EOF
  lst="$a1 $a2 $a3 $a4 $a5"
  ro_is_warp "${args%% *}" "$args" || return 1
  e="$(LC_ALL=C date -d "$lst" +%s 2>/dev/null)" || e="$(LC_ALL=C date -j -f '%a %b %d %T %Y' "$lst" +%s 2>/dev/null)" || return 1
  ms=$((e * 1000)); d=$((ms - $2)); [ "$d" -lt 0 ] && d=$((-d))
  [ "$d" -le "$RO_SAME_START_MS" ]
}
ro_fresh_warp() {
  RO_HAD_STATE=0
  if ro_read_state; then
    RO_HAD_STATE=1
    ro_warp_running "$RO_STATE_PID" "$RO_STATE_MS" && return 1
  fi
  ro_menu_warp || return 1
  if [ "$RO_HAD_STATE" = 1 ] && [ "$RO_STATE_PID" = "$RO_WARP_PID" ]; then
    local d=$((RO_STATE_MS - RO_WARP_MS)); [ "$d" -lt 0 ] && d=$((-d))
    [ "$d" -le "$RO_SAME_START_MS" ] && return 1
  fi
  return 0
}

# --- The lock: an exclusive create of one file per Warp instance.
ro_lock_path() { printf '%s/restore-%s-%s.lock\n' "$(menu_dir)" "$1" "$2"; }
ro_enter_lock() {
  local f
  f="$(ro_lock_path "$1" "$2")"
  mkdir -p "$(menu_dir)" 2>/dev/null
  ( set -C; printf '%s\n' "$$" > "$f" ) 2>/dev/null
}
ro_clear_old_locks() {
  local keep f
  keep="$(ro_lock_path "$1" "$2")"
  for f in "$(menu_dir)"/restore-*.lock; do
    [ -e "$f" ] && [ "$f" != "$keep" ] && rm -f -- "$f"
  done
  return 0
}

# --- The reopen tab config for one due chat. A TOML basic string escapes \ and ".
ro_toml() { local s="${1//\\/\\\\}"; printf '"%s"' "${s//\"/\\\"}"; }
ro_tab_config() {
  local dir="$1" id="$2" folder="$3" entry="$4" mode="$5" line="$6" title
  RO_CFG_NAME="${7:-$RO_PREFIX$id}"
  RO_CFG_PATH="$dir/$RO_CFG_NAME.toml"
  RO_CFG_COMMAND="rm -f -- $(shell_quote "$RO_CFG_PATH"); cd -- $(shell_quote "$folder") && export AGENT_MENU_ENTRY=$(shell_quote "$entry") AGENT_MENU_MODE=$(shell_quote "$mode") && $line; unset AGENT_MENU_ENTRY AGENT_MENU_MODE"
  title="${folder%/}"; title="${title##*/}"; [ -n "$title" ] || title="$folder"
  RO_CFG_TEXT="# Warp tab config written by the agent menu at a fresh Warp start: it reopens one chat and deletes itself.
name = $(ro_toml "$title")

[[panes]]
id = \"main\"
type = \"terminal\"
directory = $(ro_toml "$folder")
commands = [$(ro_toml "$RO_CFG_COMMAND")]
"
}

# --- Opening a link, its output kept off the menu's stdout (the tab evals that).
ro_open_link() {
  if [ -n "${AGENT_MENU_OPEN_LINK:-}" ]; then "$AGENT_MENU_OPEN_LINK" "$1" > /dev/null 2>&1 < /dev/null
  elif [ "$(uname -s)" = Darwin ]; then open "$1" > /dev/null 2>&1 < /dev/null
  else xdg-open "$1" > /dev/null 2>&1 < /dev/null; fi
}
# ro_strip_agent_env: unset every CLAUDE* and ANTHROPIC* variable (call it in a subshell). A
# defensive strip: a running Warp builds the tab from its own environment, and a Claude Code
# chat's own variables would reach the new tab's chat only through a link that starts a new Warp.
ro_strip_agent_env() {
  local v names
  names="$(compgen -e 2>/dev/null)" || names="$(env | awk -F= '/^[A-Za-z_][A-Za-z0-9_]*=/ { print $1 }')"
  for v in $names; do
    case "$v" in CLAUDE*|ANTHROPIC*) unset "$v" ;; esac
  done
}

# --- The whole restore, run by the menu before its home screen.
ro_start_restore() {
  local scripts="$1" tabdir due first=1 n=0 id harness folder entry mode line
  local names=() paths=() texts=() ids=()
  ro_fresh_warp || return 1
  [ -f "$scripts/restore-due.sh" ] || return 1
  ro_enter_lock "$RO_WARP_PID" "$RO_WARP_MS" || return 1
  ro_write_state "$RO_WARP_PID" "$RO_WARP_START"
  ro_clear_old_locks "$RO_WARP_PID" "$RO_WARP_MS"
  if [ "$RO_HAD_STATE" = 1 ]; then
    due="$(bash "$scripts/restore-due.sh" --warp-pid "$RO_WARP_PID" --warp-start "$RO_WARP_START" --log --prune 2>/dev/null)"
  else
    due="$(bash "$scripts/restore-due.sh" --warp-pid "$RO_WARP_PID" --warp-start "$RO_WARP_START" --log --prune --latest-only 2>/dev/null)"
  fi
  # shellcheck source=restore-due.sh
  . "$scripts/restore-due.sh" 2>/dev/null || true
  tabdir="$(ro_tab_configs_dir)"
  rm -f -- "$tabdir/$RO_PREFIX"*.toml 2>/dev/null
  RO_DIR=""; RO_LINE=""; RO_ENTRY=""; RO_MODE=""; RO_ID=""
  while IFS='	' read -r id harness folder entry mode; do
    [ -n "$id" ] || continue
    if [ ! -d "$folder" ]; then
      printf 'agent-menu: not reopening chat %s: its folder %s no longer exists\n' "$id" "$folder" >&3
      continue
    fi
    if ! line="$(agent_command "$entry" resume "$mode" 2>/dev/null)"; then
      printf "agent-menu: not reopening chat %s: agents.yaml has no '%s' entry with a resume line\n" "$id" "$entry" >&3
      continue
    fi
    line="$line $id"
    n=$((n + 1))
    if [ "$first" = 1 ]; then
      first=0; RO_DIR="$folder"; RO_LINE="$line"; RO_ENTRY="$entry"; RO_MODE="$mode"; RO_ID="$id"
      continue
    fi
    ro_tab_config "$tabdir" "$id" "$folder" "$entry" "$mode" "$line"
    names+=("$RO_CFG_NAME"); paths+=("$RO_CFG_PATH"); texts+=("$RO_CFG_TEXT"); ids+=("$id")
  done <<EOF
$due
EOF
  [ "$n" -gt 0 ] || return 1
  printf 'agent-menu: reopening %s chat(s) that were open when Warp closed\n' "$n" >&3
  if [ "${#names[@]}" -gt 0 ]; then
    mkdir -p "$tabdir" 2>/dev/null
    (
      ro_strip_agent_env
      i=0
      while [ "$i" -lt "${#names[@]}" ]; do
        [ "$i" -gt 0 ] && sleep "$RO_DELAY"
        if printf '%s' "${texts[i]}" > "${paths[i]}" && ro_open_link "warp://tab_config/${names[i]}"; then
          ro_stamp "${ids[i]}"
        else printf 'agent-menu: could not reopen chat %s\n' "${ids[i]}" >&3; fi
        i=$((i + 1))
      done
    )
  fi
  ro_stamp "$RO_ID"
  return 0
}
# ro_stamp <session id>: the reopen stamp (restore-due.sh's rd_stamp_reopen) for the current Warp.
ro_stamp() {
  command -v rd_stamp_reopen > /dev/null 2>&1 || return 0
  rd_stamp_reopen "$1" "$RO_WARP_PID" "$RO_WARP_MS" > /dev/null 2>&1 || true
}
