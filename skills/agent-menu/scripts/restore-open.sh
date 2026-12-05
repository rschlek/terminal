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
# restores kept), and the restore then adds a line for each of its own steps to that block
# (ro_log: the lock probe, the path, each chat sent by link or handed to this tab, the split
# path's waits and re-probes, and what was stamped); with no restore-state.txt yet (the first
# restore after setup) it also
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
# ONE WINDOW (Linux). A warp:// link starts a new Warp process, which hands the link to the
# running Warp over D-Bus only when some Warp owns Warp's well-known bus name (dev.warp.Warp
# for the release build, one name per channel). Warp asks for the name once, at startup, and
# without queueing, so a Warp that started while the previous one was still closing never owns
# it. With no owner, the first link starts a second Warp with a window of its own, and every
# later link joins that one. So before the first link the restore asks the session bus whether
# any Warp name has an owner (ro_link_lock, through busctl, gdbus or dbus-send, whichever is
# installed). While one has, or when it cannot tell (macOS, where the system hands a link to
# the running app; no bus or no tool), the restore runs as described above. With no owner
# (ro_split_restore) the first chat goes by link too, ahead of the others, so every chat lands
# in the new Warp's window; after the first link the restore waits (up to 15 s) for a Warp to
# own the name before it sends the next, takes that owner as the new Warp, stamps every chat
# into it and stores it in restore-state.txt, so a menu tab opened there does not restore again.
# This tab runs no chat: it says where the chats went and shows the menu. When no Warp owns the
# name by then, the first chat is not stamped (its link may have opened nothing) and the others
# are not sent (each would start yet another Warp): every chat stays due. Before each later
# link the name is asked about again; when no Warp owns it any more, the unsent chats stay due.
# Only dev.warp.Warp is asked about: the restore's links are warp://, the Stable build's scheme.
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
#   ro_link_lock [--owner]       exit 0 while some Warp owns a Warp bus name (with --owner,
#                                RO_LOCK_PID and RO_LOCK_START name it when known), 1 when
#                                none does, 2 when it cannot tell
#   ro_start_restore <scripts dir>
#                                the whole restore; exit 0 with RO_DIR, RO_LINE, RO_ENTRY,
#                                RO_MODE and RO_ID set to the first chat, exit 1 for the
#                                normal menu. Messages go to fd 3 (the menu's terminal).
#
# Environment (tests only):
#   AGENT_MENU_ANCESTRY    a file standing in for the process table: one
#                          `<pid><TAB><name><TAB><start>` line per process, from the menu's
#                          parent upward; a process not listed is not running
#   AGENT_MENU_OPEN_LINK   a program run as `<program> <link>` instead of open or xdg-open;
#                          while it is set, ro_link_lock cannot tell unless
#                          AGENT_MENU_WARP_LOCK is set
#   AGENT_MENU_WARP_LOCK   a file standing in for the bus name: while it exists some Warp owns
#                          the name, and its line `<pid><TAB><start>` names that Warp; a
#                          {channel} in the path stands for Stable, the channel probed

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

# --- Where a link goes (Linux): whether some Warp owns the well-known bus name a warp:// link
# reaches. Each channel has its own name (Warp's app id) and its own link scheme; the restore's
# links are always warp://, the Stable build's scheme, so only the Stable name is asked about:
# a Preview or Dev Warp owning its own name cannot take a warp:// link.
RO_WARP_BUS_NAMES="dev.warp.Warp"
# After the first link of a split restore: up to RO_LOCK_TRIES probes, RO_LOCK_POLL s apart.
RO_LOCK_TRIES=60
RO_LOCK_POLL=0.25
# ro_dbus <method> <name>: REPLY = the one value of the bus daemon's reply (a number, true or
# false); exit 1 on an error reply, 2 with no D-Bus tool installed.
ro_dbus() {
  local out
  if command -v busctl > /dev/null 2>&1; then
    out="$(busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus "$1" s "$2" 2>/dev/null < /dev/null)" || return 1
  elif command -v gdbus > /dev/null 2>&1; then
    out="$(gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus --method "org.freedesktop.DBus.$1" "$2" 2>/dev/null < /dev/null)" || return 1
  elif command -v dbus-send > /dev/null 2>&1; then
    out="$(dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus "org.freedesktop.DBus.$1" "string:$2" 2>/dev/null < /dev/null)" || return 1
  else
    return 2
  fi
  REPLY="$(printf '%s\n' "$out" | grep -oE 'true|false|[0-9]+' | tail -n 1)"
  [ -n "$REPLY" ]
}
ro_link_lock() {
  local line="" n pid f
  RO_LOCK_PID=""; RO_LOCK_START=""
  if [ -n "${AGENT_MENU_WARP_LOCK:-}" ]; then
    # A {channel} in the stand-in's path stands for the channel the link reaches, Stable.
    f="${AGENT_MENU_WARP_LOCK//\{channel\}/Stable}"
    [ -e "$f" ] || return 1
    IFS= read -r line < "$f" || true
    case "$line" in *"	"*) RO_LOCK_PID="${line%%	*}"; RO_LOCK_START="${line#*	}" ;; esac
    return 0
  fi
  [ -z "${AGENT_MENU_OPEN_LINK:-}" ] || return 2
  [ "$(uname -s)" = Linux ] || return 2
  ro_dbus NameHasOwner org.freedesktop.DBus && [ "$REPLY" = true ] || return 2
  for n in $RO_WARP_BUS_NAMES; do
    ro_dbus NameHasOwner "$n" || return 2
    [ "$REPLY" = true ] || continue
    if [ "${1:-}" = --owner ] && ro_dbus GetConnectionUnixProcessID "$n"; then
      pid="$REPLY"
      line="$(LC_ALL=C ps -p "$pid" -o lstart= 2>/dev/null)"
      line="${line#"${line%%[![:space:]]*}"}"
      if [ -n "$line" ] && ro_iso_start "$line"; then RO_LOCK_PID="$pid"; RO_LOCK_START="$REPLY"; fi
    fi
    return 0
  done
  return 1
}
# ro_wait_new_warp: after the first link of a split restore, wait until some Warp owns the
# name; RO_NEW_PID, RO_NEW_START and RO_NEW_MS name it when it is known and not this tab's
# Warp. Exit 1 when no Warp owns it within the tries.
ro_wait_new_warp() {
  local n=0 rc
  RO_NEW_PID=""; RO_NEW_START=""; RO_NEW_MS=""
  while :; do
    ro_link_lock --owner; rc=$?
    if [ "$rc" != 1 ]; then
      if [ "$rc" = 0 ] && [ -n "$RO_LOCK_PID" ] && [ "$RO_LOCK_PID" != "$RO_WARP_PID" ] && ro_iso_ms "$RO_LOCK_START"; then
        RO_NEW_PID="$RO_LOCK_PID"; RO_NEW_START="$RO_LOCK_START"; RO_NEW_MS="$REPLY"
      fi
      return 0
    fi
    n=$((n + 1)); [ "$n" -lt "$RO_LOCK_TRIES" ] || return 1
    sleep "$RO_LOCK_POLL"
  done
}
# --- The restore's own lines in restore-log.txt, appended to the block restore-due just wrote
# (so they are kept and pruned with it), one per step, the time second:
#   probe <time> <lock name> held|not-held|cannot-tell
#   path <time> normal|split
#   link <time> <session id>        a chat sent by link (link-failed: it could not be opened)
#   here <time> <session id>        the first chat, handed to this tab to run (normal path)
#   wait <time> held warp=<pid>|held warp=unknown|not-held after <n> s   (split path)
#   reprobe <time> held|not-held|cannot-tell   before each later link (split path)
#   done <time> stamped=<ids or -> warp=<pid or -> recorded=<pid>
# Session ids and process ids only, as in the rest of the log. Best effort.
ro_log() {
  local f t=-
  f="$(menu_dir)/restore-log.txt"
  [ -f "$f" ] || return 0
  if command -v rd_now_ms > /dev/null 2>&1 && rd_now_ms 2>/dev/null; then rd_ms_iso "$REPLY"; t="$REPLY"; fi
  printf '%s %s %s\n' "$1" "$t" "${2//[[:cntrl:]]/ }" >> "$f" 2>/dev/null
  return 0
}
# The bus name the restore asks about, as the log names it (the stand-in file's name in tests).
ro_lock_name() {
  if [ -n "${AGENT_MENU_WARP_LOCK:-}" ]; then local f="${AGENT_MENU_WARP_LOCK//\{channel\}/Stable}"; printf '%s\n' "${f##*/}"
  else printf '%s\n' "${RO_WARP_BUS_NAMES%% *}"; fi
}
# ro_split_restore <tab configs dir>: no Warp owns the name, so the first link starts a new
# Warp. Every chat (RO_S_NAMES, RO_S_PATHS, RO_S_TEXTS, RO_S_IDS, the first chat first) goes by
# link; after the first one the restore waits for the new Warp before the next, and asks again
# before each later link. A chat is stamped only once a Warp owns the name after its link; when
# none does, it and every unsent chat stay due (a chat that does not come back is worse than a
# rare second copy). This tab runs none of them.
ro_split_restore() {
  local i=0 sent=0 waited=0 held=1 left rc t0 secs stamped="" wpid
  RO_NEW_PID=""
  printf 'agent-menu: reopening %s chat(s) that were open when Warp closed, all in a new tab: no running Warp owns its bus name (this Warp most likely started while an earlier one was still closing), so the first warp:// link starts a new Warp in a window of its own\n' "${#RO_S_NAMES[@]}" >&3
  mkdir -p "$1" 2>/dev/null
  while [ "$i" -lt "${#RO_S_NAMES[@]}" ]; do
    if [ "$sent" -gt 0 ]; then
      sleep "$RO_DELAY"
      # The Warp the chats went to must still own the name, or this link would start yet
      # another Warp.
      ro_link_lock; rc=$?
      case "$rc" in 0) ro_log reprobe held ;; 1) ro_log reprobe not-held ;; *) ro_log reprobe cannot-tell ;; esac
      if [ "$rc" = 1 ]; then
        printf 'agent-menu: the Warp the reopened chats went to no longer owns its bus name, so the other %s chat(s) are not reopened now (each would start yet another Warp); they stay due: quit Warp fully, start it again, and they come back\n' "$((${#RO_S_NAMES[@]} - i))" >&3
        break
      fi
    fi
    if printf '%s' "${RO_S_TEXTS[i]}" > "${RO_S_PATHS[i]}" && ( ro_strip_agent_env; ro_open_link "warp://tab_config/${RO_S_NAMES[i]}" ); then
      ro_log link "${RO_S_IDS[i]}"
      sent=$((sent + 1))
      if [ "$waited" = 0 ]; then
        waited=1
        t0=""; rd_now_ms 2>/dev/null && t0="$REPLY"
        ro_wait_new_warp || held=0
        if [ "$held" = 0 ]; then
          secs="?"; [ -n "$t0" ] && rd_now_ms 2>/dev/null && secs="$(( (REPLY - t0) / 1000 )).$(( (REPLY - t0) % 1000 / 100 ))"
          ro_log wait "not-held after $secs s"
        elif [ -n "$RO_NEW_PID" ]; then ro_log wait "held warp=$RO_NEW_PID"
        else ro_log wait "held warp=unknown"; fi
      fi
      if [ "$held" = 0 ]; then
        # No Warp confirmed the first link: its chat may not have opened, so it is not
        # stamped, and nothing more is sent. Every chat stays due.
        left=$((${#RO_S_NAMES[@]} - i - 1))
        printf 'agent-menu: the link for chat %s was sent, but no Warp took the bus name in time, so that chat may not have opened and the other %s chat(s) are not reopened now (each would start yet another Warp); all %s chat(s) stay due: quit Warp fully, start it again, and they come back\n' "${RO_S_IDS[i]}" "$left" "${#RO_S_NAMES[@]}" >&3
        break
      fi
      if [ -n "$RO_NEW_PID" ] && command -v rd_stamp_reopen > /dev/null 2>&1; then
        rd_stamp_reopen "${RO_S_IDS[i]}" "$RO_NEW_PID" "$RO_NEW_MS" > /dev/null 2>&1 || true
      else ro_stamp "${RO_S_IDS[i]}"; fi
      stamped="${stamped:+$stamped,}${RO_S_IDS[i]}"
    else
      printf 'agent-menu: could not reopen chat %s\n' "${RO_S_IDS[i]}" >&3
      ro_log link-failed "${RO_S_IDS[i]}"
    fi
    i=$((i + 1))
  done
  wpid=-; [ -n "$stamped" ] && wpid="${RO_NEW_PID:-$RO_WARP_PID}"
  ro_log done "stamped=${stamped:--} warp=$wpid recorded=${RO_NEW_PID:-$RO_WARP_PID}"
  if [ -n "$RO_NEW_PID" ]; then
    ro_write_state "$RO_NEW_PID" "$RO_NEW_START"
    printf 'agent-menu: the reopened chats are in the Warp window that started for them (Warp process %s); this tab runs none of them\n' "$RO_NEW_PID" >&3
  elif [ "$sent" -gt 0 ] && [ "$held" = 1 ]; then
    printf 'agent-menu: the reopened chats are in another Warp window; this tab runs none of them\n' >&3
  fi
  return 0
}

# --- The whole restore, run by the menu before its home screen.
ro_start_restore() {
  local scripts="$1" tabdir due first=1 n=0 id harness folder entry mode line rc stamped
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
  # No Warp owns the bus name: the first link would start a new Warp, so every chat goes there
  # by link (ONE WINDOW above), and this tab shows the menu.
  ro_link_lock; rc=$?
  case "$rc" in 0) ro_log probe "$(ro_lock_name) held" ;; 1) ro_log probe "$(ro_lock_name) not-held" ;; *) ro_log probe "$(ro_lock_name) cannot-tell" ;; esac
  if [ "$rc" = 1 ]; then ro_log path split; else ro_log path normal; fi
  if [ "$rc" = 1 ]; then
    ro_tab_config "$tabdir" "$RO_ID" "$RO_DIR" "$RO_ENTRY" "$RO_MODE" "$RO_LINE"
    RO_S_NAMES=("$RO_CFG_NAME"); RO_S_PATHS=("$RO_CFG_PATH"); RO_S_TEXTS=("$RO_CFG_TEXT"); RO_S_IDS=("$RO_ID")
    local k=0
    while [ "$k" -lt "${#names[@]}" ]; do
      RO_S_NAMES+=("${names[k]}"); RO_S_PATHS+=("${paths[k]}"); RO_S_TEXTS+=("${texts[k]}"); RO_S_IDS+=("${ids[k]}")
      k=$((k + 1))
    done
    ro_split_restore "$tabdir"
    return 1
  fi
  printf 'agent-menu: reopening %s chat(s) that were open when Warp closed\n' "$n" >&3
  stamped="$RO_ID"
  if [ "${#names[@]}" -gt 0 ]; then
    mkdir -p "$tabdir" 2>/dev/null
    # The subshell prints the ids it stamped (and nothing else) for the log's done line.
    stamped="$stamped$(
      ro_strip_agent_env
      i=0
      while [ "$i" -lt "${#names[@]}" ]; do
        [ "$i" -gt 0 ] && sleep "$RO_DELAY"
        if printf '%s' "${texts[i]}" > "${paths[i]}" && ro_open_link "warp://tab_config/${names[i]}"; then
          ro_log link "${ids[i]}"
          ro_stamp "${ids[i]}"
          printf ',%s' "${ids[i]}"
        else
          printf 'agent-menu: could not reopen chat %s\n' "${ids[i]}" >&3
          ro_log link-failed "${ids[i]}"
        fi
        i=$((i + 1))
      done
    )"
  fi
  ro_stamp "$RO_ID"
  ro_log here "$RO_ID"
  ro_log done "stamped=$stamped warp=$RO_WARP_PID recorded=$RO_WARP_PID"
  return 0
}
# ro_stamp <session id>: the reopen stamp (restore-due.sh's rd_stamp_reopen) for the current Warp.
ro_stamp() {
  command -v rd_stamp_reopen > /dev/null 2>&1 || return 0
  rd_stamp_reopen "$1" "$RO_WARP_PID" "$RO_WARP_MS" > /dev/null 2>&1 || true
}
