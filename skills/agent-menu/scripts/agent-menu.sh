#!/usr/bin/env bash
# agent-menu: the menu a standing Warp tab runs for one agent CLI - a fresh session in
# the home folder, the agent's own resume list, or a fresh or resumed session in a
# project. macOS and Linux; bash 3.2 or later, nothing beyond coreutils, sed and awk.
#
# A child process cannot change its parent shell's directory, so the menu does not run
# the agent itself. It draws on /dev/tty and prints the launch on stdout, which the tab
# config evals in the tab's own shell (bash or zsh):
#
#   eval "$(bash '<AGENT_MENU_DIR>/agent-menu.sh' claude)"
#
# The printed launch is `cd -- '<folder>' && export AGENT_MENU_ENTRY='<agent>'
# AGENT_MENU_MODE='<mode>' && <command line>` on one line and `unset AGENT_MENU_ENTRY
# AGENT_MENU_MODE` on a second, so when the agent exits the user is at a prompt in that
# folder, and the two markers (read by the open-chat record's SessionStart hook,
# restore-record.sh) reach only the command. Esc on the home screen prints nothing: plain
# prompt.
#
#   agent-menu.sh <agent>                    interactive; prints the line to eval
#   agent-menu.sh --print <agent> <mode>     print the composed command line (new|resume|resume_all|new_project)
#   agent-menu.sh --list [<agent>]           print the project rows: name TAB path TAB scope TAB summary
#                                            (with an agent whose block has new_project, the
#                                            pinned `+ new project` row comes first)
#   agent-menu.sh --entries                  print the home screen's entries: key TAB folder (with
#                                            `layout: projects`, home and then each other project)
#   agent-menu.sh --running                  print the running chats of `host: tmux`: session TAB
#                                            attached|detached TAB agent TAB folder
#   agent-menu.sh --recent <agent>           print the Recent chats of `layout: projects`:
#                                            working|waiting|idle|closed TAB session, or a closed
#                                            chat's id TAB project TAB last active (unix seconds)
#                                            TAB the same in words TAB description
#   agent-menu.sh --sessions <agent>         print the session list: id TAB folder TAB branch TAB title,
#                                            `(open) ` before the title of a chat open in another
#                                            tab (nothing when the agent's list is off)
#
# Home screen: Home (`new` in the home folder, selected when the menu opens), Resume
# (`resume_all`, else `resume`, in the home folder), Project... (the project view). The home
# folder is $HOME, or the top-level `home_folder` when set (created when a chat starts there). With
# `start_in: projects_root` and an existing projects root, Resume opens in projects_root
# instead and a last entry, Projects root (`new` in projects_root), is added. Project view: folders
# directly under projects_root, recently opened first; type to filter, Up/Down, Enter = new there, Tab toggles resume, Esc = back.
# When the agent's block has a `new_project` line, a pinned first row `+ new project` (new
# mode only, never filtered out) runs that line in projects_root and records nothing.
#
# Session list: when the agent's block has `session_list: claude` (the default for a block
# named `claude`), Resume opens the past chats of every folder, newest first, read from
# Claude Code's session store: title, folder, age, branch. Type to filter, Enter reopens the
# chat in the folder it was started in (the `resume` line plus the session id), Tab picks
# another folder from the project view and reopens it there, Esc goes back. With no readable
# chats, Resume runs the plain resume line as before. A chat still running in another tab (the
# open-chat record plus a live process check) is marked "(open)"; the list starts on the newest
# chat that is not, and Enter or Tab on an open one asks first: y opens a second copy, any
# other key goes back.
#
# `layout: projects` (top level; default `classic`, the screens above) makes the home screen one
# list with one filter, in sections: Status (what the optional `status_command` prints), Recent
# chats (the open ones of `host: tmux` and the last closed ones, `recent_chats` rows of them, with
# what the optional `chat_state_command` says about the open ones), then the project view's folders. The home folder is the first of
# these, marked as the default, when it is a folder in the projects root, and has a row of its own
# above them when it is not. Picking a folder opens its own screen: New chat, then the chats
# started there, newest first (without a session list: New chat and Resume). Esc there goes back to
# the list. This home screen is in color, unless NO_COLOR is set or TERM is `dumb`.
#
# Restore at a fresh Warp start: the first interactive start in a Warp instance other than the
# one stored at the last restore reopens the chats that were open when the last Warp closed
# (restore-open.sh, beside this script): each one after the first in a new tab, and this tab
# prints the first one's launch instead of showing the menu. Any later tab shows the menu.
#
# `host: tmux` (top level; default `warp`, all of the above) is for a server reached over SSH.
# The menu then prints nothing for a shell to eval: it starts each chat in a detached tmux
# session of its own, in the chat's folder, and attaches to it (inside tmux it switches the
# client there instead). Detaching, or the chat ending, comes back to the menu, whose home
# screen lists the chats still running first. Nothing of the restore above runs. Run it plainly:
#
#   bash '<AGENT_MENU_DIR>/agent-menu.sh' claude
#
# Self-refresh: the installed copy carries plugin-source.txt (written by setup). When the
# plugin it came from has a newer version, the menu copies the newer script over itself and
# runs it; on any failure it runs as it is. agents.yaml is never touched.
#
# Config: $AGENT_MENU_DIR/agents.yaml, AGENT_MENU_DIR defaulting to
# ${XDG_CONFIG_HOME:-$HOME/.config}/agent-menu. Flat format, read line by line: top-level
# `key: value`; an agent block is `name:` alone, then indented `key: value` lines. Values
# run verbatim to end of line (quotes kept, no inline comments); `{args}` is replaced by
# the block's args (placeholder and the spaces before it dropped when args is empty).
# Recent projects: $AGENT_MENU_DIR/recent.tsv, `<unix-seconds> TAB <path>`, newest first.
#
# Sourcing this file (tests) defines the functions without running the menu.

menu_dir() { printf '%s\n' "${AGENT_MENU_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-menu}"; }

# --- Config: cfg_get <section> <key>. Section "" is the top level. Exit 1 when absent.
# Re-reads the file each call; it is a handful of lines.
cfg_get() {
  local want_sec="$1" want_key="$2" file line sec="" key val
  local re_top='^([A-Za-z0-9_.-]+):([[:space:]]+(.*))?$'
  # A block key runs to the first colon, so a mode-scoped key such as `example.org/v1.new`
  # (any character but a colon) reads as one key.
  local re_sub='^[[:space:]]+([^:[:space:]][^:]*):([[:space:]]+(.*))?$'
  local all=0
  [ "${3:-}" = all ] && all=1
  file="$(menu_dir)/agents.yaml"
  [ -f "$file" ] || return 1
  local found=1
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    # drop trailing whitespace
    while [ -n "$line" ] && [[ "${line: -1}" == [[:space:]] ]]; do line="${line%?}"; done
    case "$line" in ''|'#'*) continue ;; esac
    if [[ "$line" =~ ^[[:space:]]*# ]]; then continue; fi
    if [[ "$line" =~ $re_top ]]; then
      key="${BASH_REMATCH[1]}"; val="${BASH_REMATCH[3]}"
      if [ -z "$want_sec" ] && [ "$key" = "$want_key" ]; then printf '%s\n' "$val"; return 0; fi
      if [ -z "$val" ]; then sec="$key"; else sec=""; fi
    elif [[ "$line" =~ $re_sub ]]; then
      key="${BASH_REMATCH[1]}"; val="${BASH_REMATCH[3]}"
      while [[ "$key" == *[[:space:]] ]]; do key="${key%?}"; done
      if [ -n "$sec" ] && [ "$sec" = "$want_sec" ] && [ "$key" = "$want_key" ]; then
        printf '%s\n' "$val"; found=0
        [ "$all" = 1 ] || return 0
      fi
    fi
  done < "$file"
  return $found
}

# --- Modes. A block may list `mode: <name>` lines, one per mode, in the order the menu
# cycles them; the first is the default. `<name>.<key>: value` overrides `<key>` for that
# mode (new, resume, resume_all, new_project, args, sessions, session_list); a key the mode
# does not override comes from the block. With no mode lines the block has no modes.

# agent_modes <agent>: the modes in order, one per line, duplicates dropped.
agent_modes() {
  local m seen=$'\n'
  while IFS= read -r m; do
    while [[ "$m" == [[:space:]]* ]]; do m="${m#?}"; done
    [ -n "$m" ] || continue
    case "$seen" in *$'\n'"$m"$'\n'*) continue ;; esac
    seen="$seen$m"$'\n'
    printf '%s\n' "$m"
  done <<EOF
$(cfg_get "$1" mode all)
EOF
}

# block_value <agent> <mode> <key>: `<mode>.<key>` when the mode sets it, else `<key>`;
# exit 1 when neither is set.
block_value() {
  if [ -n "$2" ] && cfg_get "$1" "$2.$3"; then return 0; fi
  cfg_get "$1" "$3"
}

# The mode-memory file: one `<agent> TAB <mode>` line per agent.
mode_file() { printf '%s\n' "$(menu_dir)/modes.tsv"; }

# selected_mode <agent>: the remembered mode while the block still lists it, else the
# first; empty when the block has no modes.
selected_mode() {
  local modes saved="" line m
  modes="$(agent_modes "$1")"
  [ -n "$modes" ] || return 0
  if [ -f "$(mode_file)" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      [ "${line%%	*}" = "$1" ] && saved="${line#*	}"
    done < "$(mode_file)"
  fi
  if [ -n "$saved" ]; then
    while IFS= read -r m; do [ "$m" = "$saved" ] && { printf '%s\n' "$m"; return 0; }; done <<EOF
$modes
EOF
  fi
  printf '%s\n' "${modes%%$'\n'*}"
}

# save_mode <agent> <mode>
save_mode() {
  local f tmp line
  f="$(mode_file)"; mkdir -p "$(dirname "$f")"; tmp="$f.tmp.$$"
  printf '%s\t%s\n' "$1" "$2" > "$tmp"
  if [ -f "$f" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      [ "${line%%	*}" = "$1" ] || printf '%s\n' "$line" >> "$tmp"
    done < "$f"
  fi
  mv -f "$tmp" "$f"
}

# resolve_mode <agent> <name>: the listed mode, matched exactly, else ignoring case; exit 1
# when the block has no such mode.
resolve_mode() {
  local m lower
  lower="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"
  while IFS= read -r m; do [ -n "$m" ] && [ "$m" = "$2" ] && { printf '%s\n' "$m"; return 0; }; done <<EOF
$(agent_modes "$1")
EOF
  while IFS= read -r m; do
    [ -n "$m" ] && [ "$(printf '%s' "$m" | tr '[:upper:]' '[:lower:]')" = "$lower" ] && { printf '%s\n' "$m"; return 0; }
  done <<EOF
$(agent_modes "$1")
EOF
  return 1
}

# next_mode <agent> <mode>: the mode after it in the cycle (wraps; the first when unlisted).
next_mode() {
  local modes m first="" hit=0
  modes="$(agent_modes "$1")"
  while IFS= read -r m; do
    [ -n "$first" ] || first="$m"
    if [ "$hit" = 1 ]; then printf '%s\n' "$m"; return 0; fi
    [ "$m" = "$2" ] && hit=1
  done <<EOF
$modes
EOF
  printf '%s\n' "$first"
}

# cfg_has_block <agent>: exit 0 when the config has a `<agent>:` line.
cfg_has_block() {
  local file line
  file="$(menu_dir)/agents.yaml"
  [ -f "$file" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    while [ -n "$line" ] && [[ "${line: -1}" == [[:space:]] ]]; do line="${line%?}"; done
    [ "$line" = "$1:" ] && return 0
  done < "$file"
  return 1
}

# projects_root: quotes stripped, a leading ~ expanded; empty when unset.
projects_root() {
  local v
  v="$(cfg_get "" projects_root)" || v=""
  case "$v" in \"*\") v="${v#\"}"; v="${v%\"}" ;; \'*\') v="${v#\'}"; v="${v%\'}" ;; esac
  case "$v" in '~') v="$HOME" ;; '~/'*) v="$HOME/${v#\~/}" ;; esac
  printf '%s\n' "$v"
}

# The menu's home folder: where Home starts a fresh chat, and Resume opens without
# `start_in: projects_root`. The optional top-level home_folder names it; unset or empty, it
# is $HOME. The value is a path in one of these forms, quotes stripped: ~ alone, ~/<folder>,
# or a full path starting with /. Anything else (a relative path, an unexpanded $VAR, ~user)
# is refused: the menu says so once on stderr and uses $HOME, and nothing is created.
# menu_home works the path out from the text alone (no file system access, so --entries, the
# restore and an unreachable mount cost nothing); the menu works it out once (MENU_HOME)
# before the home screen, and makes the folder only when a chat is about to start in it
# (ensure_menu_home).
HOME_FOLDER_FORMS="~, ~/<folder>, or a full path starting with /"
# home_folder_path: the path the value names, or exit 1 when it is not an accepted form.
home_folder_path() {
  local v
  v="$(cfg_get "" home_folder)" || v=""
  case "$v" in \"*\") v="${v#\"}"; v="${v%\"}" ;; \'*\') v="${v#\'}"; v="${v%\'}" ;; esac
  case "$v" in
    '') printf '%s\n' "$HOME"; return 0 ;;
    '~') v="$HOME" ;;
    '~/'*) v="$HOME/${v#\~/}" ;;
    /*) ;;
    *) return 1 ;;
  esac
  while [ "${#v}" -gt 1 ] && [ "${v%/}" != "$v" ]; do v="${v%/}"; done
  printf '%s\n' "$v"
}
menu_home() {
  local dir v
  if dir="$(home_folder_path)"; then printf '%s\n' "$dir"; return 0; fi
  v="$(cfg_get "" home_folder)" || v=""
  echo "agent-menu: home_folder '$v' is not a folder path the menu accepts (use $HOME_FOLDER_FORMS); starting in $HOME instead" >&2
  printf '%s\n' "$HOME"
}
# ensure_menu_home <dir>: the menu's home folder made ready for a chat about to start in it:
# kept when it is a folder, created when missing; when it cannot be (a file in the way, no
# access), a message on stderr and $HOME instead.
ensure_menu_home() {
  local why=""
  if [ "$1" = "$HOME" ] || [ -d "$1" ]; then printf '%s\n' "$1"; return 0; fi
  if [ -e "$1" ]; then why="a file has that name"
  elif ! mkdir -p -- "$1" 2>/dev/null; then why="it cannot be created"; fi
  if [ -z "$why" ]; then printf '%s\n' "$1"; return 0; fi
  echo "agent-menu: could not use the home_folder $1 ($why); starting in $HOME instead" >&2
  printf '%s\n' "$HOME"
}

# menu_host: where chats run, from the optional top-level host - `warp` (the default: the
# launch is printed for the tab's shell to eval) or `tmux` (each chat in a tmux session of its
# own). Any other value is refused with a message on stderr, and is `warp`.
menu_host() {
  local v
  v="$(cfg_get "" host)" || v=""
  case "$v" in \"*\") v="${v#\"}"; v="${v%\"}" ;; \'*\') v="${v#\'}"; v="${v%\'}" ;; esac
  case "$v" in
    ''|warp) printf 'warp\n' ;;
    tmux) printf 'tmux\n' ;;
    *) echo "agent-menu: host '$v' is not one the menu knows (use warp or tmux); using warp" >&2
      printf 'warp\n' ;;
  esac
}

# menu_layout: what the home screen is, from the optional top-level layout - `classic` (the
# default: Home, Resume, Project...) or `projects` (one list: the home folder, then every
# other project). Any other value is refused with a message on stderr, and is `classic`.
menu_layout() {
  local v
  v="$(cfg_get "" layout)" || v=""
  case "$v" in \"*\") v="${v#\"}"; v="${v%\"}" ;; \'*\') v="${v#\'}"; v="${v%\'}" ;; esac
  case "$v" in
    ''|classic) printf 'classic\n' ;;
    projects) printf 'projects\n' ;;
    *) echo "agent-menu: layout '$v' is not one the menu knows (use classic or projects); using classic" >&2
      printf 'classic\n' ;;
  esac
}

# menu_recent: how many rows Recent chats has with `layout: projects`, from the optional top-level
# recent_chats (5 when missing). Chats at work or waiting for the user are shown past it. Any
# value but a number of up to three digits is refused with a message on stderr, and is 5.
menu_recent() {
  local v
  v="$(cfg_get "" recent_chats)" || v=""
  case "$v" in \"*\") v="${v#\"}"; v="${v%\"}" ;; \'*\') v="${v#\'}"; v="${v%\'}" ;; esac
  case "$v" in
    '') printf '5\n' ;;
    *[!0-9]*|????*) echo "agent-menu: recent_chats '$v' is not a number of rows (0 to 999); using 5" >&2
      printf '5\n' ;;
    *) printf '%s\n' "$((10#$v))" ;;
  esac
}

# home_entries: the home screen's entries in order, one `key TAB folder` line each.
# Without `start_in: projects_root` the menu is home, resume, project, with resume in the
# menu's home folder (menu_home: home_folder when set, else $HOME). With the key set and an
# existing projects root it is home, resume, project, root (a fresh session in the projects
# root), and resume opens in the projects root too, where those sessions were started. Home
# runs in the menu's home folder either way, and comes first, so it is the one selected when
# the menu opens. With `layout: projects` it is home, then one `project` line per folder in the
# projects root (but not the home folder again), whatever start_in says.
home_entries() {
  local root start home_dir line
  root="$(projects_root)"
  home_dir="${MENU_HOME:-$(menu_home)}"
  if [ "${MENU_LAYOUT:-$(menu_layout)}" = projects ]; then
    printf 'home\t%s\n' "$home_dir"
    list_projects "$root" | while IFS= read -r line; do
      line="${line#*	}"; line="${line%%	*}"
      [ "$line" = "$home_dir" ] || printf 'project\t%s\n' "$line"
    done
    return 0
  fi
  start="$(cfg_get "" start_in)" || start=""
  if [ "$start" = projects_root ] && [ -n "$root" ] && [ -d "$root" ]; then
    printf 'home\t%s\nresume\t%s\nproject\t%s\nroot\t%s\n' "$home_dir" "$root" "$root" "$root"
  else
    printf 'home\t%s\nresume\t%s\nproject\t%s\n' "$home_dir" "$home_dir" "$root"
  fi
}

# agent_command <agent> <new|resume|resume_all|new_project> [<mode>]: the composed line,
# exit 1 when absent. With a mode, the mode's `<mode>.<kind>` line wins (a mode's
# resume_all falls back to the mode's resume first) and {args} is `<mode>.args` when set.
agent_command() {
  local agent="$1" mode="$2" am="${3:-}" line args
  cfg_has_block "$agent" || return 1
  if [ -n "$am" ] && line="$(cfg_get "$agent" "$am.$mode")"; then :
  elif [ -n "$am" ] && [ "$mode" = resume_all ] && line="$(cfg_get "$agent" "$am.resume")"; then :
  elif line="$(cfg_get "$agent" "$mode")"; then :
  elif [ "$mode" = resume_all ] && line="$(cfg_get "$agent" resume)"; then :
  elif [ "$mode" = new ]; then line="$agent {args}"
  else return 1; fi
  [ -n "$line" ] || return 1
  args="$(block_value "$agent" "$am" args)" || args=""
  if [ -z "$args" ]; then
    # drop the placeholder and the whitespace before it
    while [[ "$line" == *' {args}'* ]]; do line="${line/ \{args\}/\{args\}}"; done
    line="${line//\{args\}/}"
  else
    line="${line//\{args\}/$args}"
  fi
  while [[ "$line" == ' '* ]]; do line="${line# }"; done
  while [[ "$line" == *' ' ]]; do line="${line% }"; done
  printf '%s\n' "$line"
}

# yaml_field <file> <key>: one top-level scalar from a project.yaml (trailing # comment,
# quotes, and folded > / literal | block scalars joined with spaces).
yaml_field() {
  local file="$1" name="$2" line v found=0 out=""
  local re_key="^${name}:([[:space:]]+(.*))?\$"
  local re_dq='^"(([^"\\]|\\.)*)"' re_sq="^'(([^']|'')*)'" re_block='^[>|][+-]?[0-9]?$'
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    if [ "$found" = 1 ]; then
      [[ "$line" =~ ^[[:space:]]*$ ]] && continue
      [[ "$line" =~ ^[[:space:]] ]] || break
      while [[ "$line" == [[:space:]]* ]]; do line="${line#?}"; done
      while [ -n "$line" ] && [[ "${line: -1}" == [[:space:]] ]]; do line="${line%?}"; done
      if [ -z "$out" ]; then out="$line"; else out="$out $line"; fi
      continue
    fi
    [[ "$line" =~ $re_key ]] || continue
    v="${BASH_REMATCH[2]}"
    while [ -n "$v" ] && [[ "${v: -1}" == [[:space:]] ]]; do v="${v%?}"; done
    if [[ "$v" =~ $re_dq ]]; then
      v="${BASH_REMATCH[1]}"; v="${v//\\\"/\"}"; v="${v//\\\\/\\}"; printf '%s\n' "$v"; return 0
    fi
    if [[ "$v" =~ $re_sq ]]; then
      v="${BASH_REMATCH[1]}"; v="${v//\'\'/\'}"; printf '%s\n' "$v"; return 0
    fi
    case "$v" in '#'*) v="" ;; esac
    v="${v%%[[:space:]]#*}"
    while [ -n "$v" ] && [[ "${v: -1}" == [[:space:]] ]]; do v="${v%?}"; done
    if [ -z "$v" ] || [[ "$v" =~ $re_block ]]; then found=1; continue; fi
    printf '%s\n' "$v"; return 0
  done < "$file"
  printf '%s\n' "$out"
}

# --- Recent projects (newest first; file order is the sort order).
recent_file() { printf '%s\n' "$(menu_dir)/recent.tsv"; }

save_recent() {
  local p="$1" f tmp line n=1
  f="$(recent_file)"
  mkdir -p "$(dirname "$f")"
  tmp="$f.tmp.$$"
  printf '%s\t%s\n' "$(date +%s)" "$p" > "$tmp"
  if [ -f "$f" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      [ "${line#*	}" = "$p" ] && continue
      [ -n "${line#*	}" ] || continue
      n=$((n + 1)); [ "$n" -le 200 ] || break
      printf '%s\n' "$line" >> "$tmp"
    done < "$f"
  fi
  mv -f "$tmp" "$f"
}

# list_projects <root>: name TAB path TAB scope TAB summary, recent first, then by name.
list_projects() {
  local root="${1%/}" d name f rank line scope summary k
  [ -n "$root" ] && [ -d "$root" ] || return 0
  f="$(recent_file)"
  {
    for d in "$root"/*/; do
      [ -d "$d" ] || continue
      d="${d%/}"; name="${d##*/}"
      case "$name" in .*) continue ;; esac
      rank=999999
      if [ -f "$f" ]; then
        k=0
        while IFS= read -r line || [ -n "$line" ]; do
          if [ "${line#*	}" = "$d" ]; then rank=$k; break; fi
          k=$((k + 1))
        done < "$f"
      fi
      scope=""; summary=""
      if [ -f "$d/project.yaml" ]; then
        scope="$(yaml_field "$d/project.yaml" scope)"
        summary="$(yaml_field "$d/project.yaml" summary)"
      fi
      printf '%06d\t%s\t%s\t%s\t%s\n' "$rank" "$name" "$d" "$scope" "$summary"
    done
  } | LC_ALL=C sort -t '	' -k1,1n -k2,2f | while IFS= read -r line; do printf '%s\n' "${line#*	}"; done
}

# --- The session list: past chats from every folder, for an agent whose block turns it
# on. `session_list: claude` reads Claude Code's on-disk session store; `off` (or any other
# value) keeps the agent's own resume command. With no key, a block named `claude` gets
# `claude` and every other block `off`, so existing configs need no change.
session_list_kind() {
  local v
  if v="$(block_value "$1" "${2:-}" session_list)"; then :
  elif [ "$1" = claude ]; then v=claude
  else v=off; fi
  [ "$v" = claude ] && printf 'claude\n'
  return 0
}

# Claude Code keeps one <session-id>.jsonl per chat under <config dir>/projects/<folder>,
# the config dir being CLAUDE_CONFIG_DIR or ~/.claude. The folder name encodes the chat's
# working folder lossily, so the real folder is read from the file instead.
claude_projects_dir() { printf '%s\n' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"; }

# sessions_dir <agent> [<mode>]: the store that agent and mode read - its `sessions` value
# (a path; quotes removed, ~ expanded) when set, else Claude Code's default store above.
sessions_dir() {
  local v
  if v="$(block_value "$1" "${2:-}" sessions)" && [ -n "$v" ]; then
    case "$v" in \"*\") v="${v#\"}"; v="${v%\"}" ;; \'*\') v="${v#\'}"; v="${v%\'}" ;; esac
    case "$v" in '~') v="$HOME" ;; '~/'*) v="$HOME/${v#\~/}" ;; esac
    printf '%s\n' "$v"
  else
    claude_projects_dir
  fi
}

# json_unescape <body>: a JSON string body decoded; \" \\ \/ kept as the character,
# \n \r \t \b \f and control-character \u escapes become a space.
# The menu calls _unescape and _title, which set REPLY instead of printing, so reading a
# session forks no subshells for them.
json_unescape() { _unescape "$1"; printf '%s' "$REPLY"; }
_unescape() {
  local s="$1" out="" pre c h ch
  while [ -n "$s" ]; do
    case "$s" in
      \\*)
        c="${s:1:1}"; s="${s:2}"
        case "$c" in
          n|r|t|b|f) out="$out " ;;
          u)
            h="${s:0:4}"
            if ! [[ "$h" =~ ^[0-9a-fA-F]{4}$ ]]; then out="$out?"; continue; fi
            s="${s:4}"
            if [ $((16#$h)) -lt 32 ]; then out="$out "
            else ch=""; printf -v ch "\\u$h" 2>/dev/null || ch="?"; [[ "$ch" == '\u'* ]] && ch="?"; out="$out$ch"; fi ;;
          *) out="$out$c" ;;
        esac ;;
      *) pre="${s%%\\*}"; out="$out$pre"; s="${s:${#pre}}" ;;
    esac
  done
  REPLY="$out"
}

# format_title <text>: whitespace runs collapsed, cut to 60 characters.
format_title() { _title "$1"; printf '%s' "$REPLY"; }
_title() {
  local t="$1"
  t="${t//$'\t'/ }"
  while [[ "$t" == *'  '* ]]; do t="${t//  / }"; done
  t="${t# }"; t="${t% }"
  if [ "${#t}" -gt 60 ]; then t="${t:0:57}..."; fi
  REPLY="$t"
}

# format_age <seconds>: now, 12m, 5h, 3d, then weeks.
format_age() {
  local s="$1"
  if [ "$s" -lt 60 ]; then printf 'now'
  elif [ "$s" -lt 3600 ]; then printf '%sm' $((s / 60))
  elif [ "$s" -lt 86400 ]; then printf '%sh' $((s / 3600))
  elif [ "$s" -lt $((14 * 86400)) ]; then printf '%sd' $((s / 86400))
  else printf '%sw' $((s / 604800)); fi
}

# path_under <path> <dir>: exit 0 when path is dir or below it (either separator, any case).
path_under() {
  local p="${1//\\//}" d="${2//\\//}"
  while [[ "$p" == */ ]]; do p="${p%/}"; done
  while [[ "$d" == */ ]]; do d="${d%/}"; done
  [ -n "$d" ] && [ -n "$p" ] || return 1
  local r=1
  shopt -q nocasematch && local had=1 || local had=0
  shopt -s nocasematch
  if [[ "$p" == "$d" || "$p" == "$d"/* ]]; then r=0; fi
  [ "$had" = 1 ] || shopt -u nocasematch
  return $r
}

# skipped_folder <cwd>: exit 0 for a throwaway folder - the temp folders (AGENT_MENU_TEMP_DIR
# replaces them, for tests) and the Windows system folder.
skipped_folder() {
  local t
  if [ -n "${AGENT_MENU_TEMP_DIR:-}" ]; then
    path_under "$1" "$AGENT_MENU_TEMP_DIR" && return 0
  else
    case "${1//\\//}" in */[Aa]pp[Dd]ata/[Ll]ocal/[Tt]emp|*/[Aa]pp[Dd]ata/[Ll]ocal/[Tt]emp/*) return 0 ;; esac
    for t in "${TMPDIR:-}" /tmp /var/tmp /private/tmp /var/folders /private/var/folders "${TEMP:-}" "${TMP:-}"; do
      [ -n "$t" ] && path_under "$1" "$t" && return 0
    done
  fi
  [ -n "${SYSTEMROOT:-}" ] && path_under "$1" "$SYSTEMROOT" && return 0
  return 1
}

# file_mtime <file>...: `<unix-seconds> TAB <bytes> TAB <path>` per file (GNU stat, else BSD).
file_mtime() {
  if stat -c '%Y' / > /dev/null 2>&1; then stat -c '%Y	%s	%n' -- "$@" 2>/dev/null
  else stat -f '%m%t%z%t%N' -- "$@" 2>/dev/null; fi
}

# read_session <file> <bytes>: sets RS_CWD, RS_BRANCH, RS_USER (1 when the file has a user
# message), RS_TITLE and RS_LAST (when the newest message in the tail was written, in unix
# seconds; with none there, the newest line of any kind; empty without one) from the head and tail only; exit 1 when the head has no working
# folder. The ORIGINAL folder is the first "cwd"
# in the file (a chat resumed elsewhere records later lines with the new folder). The first
# 40 lines of the first 256 KB are read (4 MB when no folder turns up in those), and the
# last 64 KB. Title: the last ai-title in the tail, else the last last-prompt, else the
# first user message's text (a string or the first text block of an array).
read_session() {
  local f="$1" size="${2:-0}" head limit cut tail_out utext ai lp
  RS_CWD=""; RS_BRANCH=""; RS_USER=0; RS_TITLE=""; RS_LAST=""
  for limit in 262144 4194304; do
    cut=0; [ "$size" -gt "$limit" ] && cut=1
    head="$(head -c "$limit" "$f" 2>/dev/null | awk -v cut="$cut" '
      { lines[NR] = $0 }
      END {
        n = NR; if (cut && n > 1) n = n - 1; if (n > 40) n = 40
        for (i = 1; i <= n; i++) {
          l = lines[i]
          if (!gotcwd && match(l, /"cwd":"([^"\\]|\\.)*"/)) {
            gotcwd = 1; cwd = substr(l, RSTART + 7, RLENGTH - 8)
            if (match(l, /"gitBranch":"([^"\\]|\\.)*"/)) br = substr(l, RSTART + 13, RLENGTH - 14)
          }
          if (!gottext && index(l, "\"type\":\"user\"") && match(l, /"message":\{"role":"user","content":/)) {
            user = 1; rest = substr(l, RSTART + RLENGTH)
            if (match(rest, /^"([^"\\]|\\.)*"/)) { gottext = 1; ut = substr(rest, 2, RLENGTH - 2) }
            else if (match(rest, /"type":"text","text":"([^"\\]|\\.)*"/)) { gottext = 1; ut = substr(rest, RSTART + 22, RLENGTH - 23) }
            # What a slash command leaves in the chat is not something the user wrote.
            if (ut ~ /^<(local-command|command)-/) { gottext = 0; ut = "" }
          }
          if (gotcwd && gottext) break
        }
        if (gotcwd) printf "%s\t%s\t%s\t%s\n", cwd, br, user + 0, ut
      }')"
    [ -n "$head" ] && break
    [ "$size" -gt "$limit" ] || break
  done
  [ -n "$head" ] || return 1
  RS_CWD="${head%%	*}"; head="${head#*	}"
  RS_BRANCH="${head%%	*}"; head="${head#*	}"
  RS_USER="${head%%	*}"; utext="${head#*	}"
  tail_out="$(tail -c 65536 "$f" 2>/dev/null | awk '
    match($0, /^\{"type":"ai-title","aiTitle":"([^"\\]|\\.)*"/) { ai = substr($0, 31, RLENGTH - 31) }
    match($0, /^\{"type":"last-prompt","lastPrompt":"([^"\\]|\\.)*"/) { lp = substr($0, 37, RLENGTH - 37) }
    index($0, "\"type\":\"user\"") { u = 1 }
    {
      # ISO 8601 in UTC, so the newest is the last one in text order. Lines that are no message
      # do not count beside one: notices are written to a chat that is only kept open too.
      l = $0; said = index(l, "\"type\":\"user\"") || index(l, "\"type\":\"assistant\"")
      while (match(l, /"timestamp":"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9][^"]*Z"/)) {
        t = substr(l, RSTART + 13, 19); if (t > any) any = t; if (said && t > ts) ts = t
        l = substr(l, RSTART + RLENGTH)
      }
    }
    function unix(t,   y, m, d) {   # days since 1970 counted in years that start in March
      y = substr(t, 1, 4) + 0; m = substr(t, 6, 2) + 0; d = substr(t, 9, 2) + 0
      if (m <= 2) { y--; m += 12 }
      d = 365 * y + int(y / 4) - int(y / 100) + int(y / 400) + int((153 * (m - 3) + 2) / 5) + d - 719469
      return d * 86400 + substr(t, 12, 2) * 3600 + substr(t, 15, 2) * 60 + substr(t, 18, 2)
    }
    END { if (ts == "") ts = any; if (ts != "") ts = sprintf("%.0f", unix(ts)); printf "%s\t%s\t%s\t%s\n", u + 0, ts, ai, lp }')"
  [ "${tail_out%%	*}" = 1 ] && RS_USER=1
  tail_out="${tail_out#*	}"; RS_LAST="${tail_out%%	*}"
  tail_out="${tail_out#*	}"; ai="${tail_out%%	*}"; lp="${tail_out#*	}"
  _unescape "$ai"; _title "$REPLY"; RS_TITLE="$REPLY"
  [ -n "$RS_TITLE" ] || { _unescape "$lp"; _title "$REPLY"; RS_TITLE="$REPLY"; }
  [ -n "$RS_TITLE" ] || { _unescape "$utext"; _title "$REPLY"; RS_TITLE="$REPLY"; }
  [ -n "$RS_TITLE" ] || RS_TITLE="(untitled)"
  _unescape "$RS_BRANCH"; RS_BRANCH="$REPLY"; [ "$RS_BRANCH" = HEAD ] && RS_BRANCH=""
  _unescape "$RS_CWD"; RS_CWD="$REPLY"
  return 0
}

# folder_part <cwd> <folder> <the folder's real path>: for a chat started in cwd, exit 0 when it
# is one of that folder's, with REPLY = where below the folder it started ('' for the folder
# itself). A project has the chats started anywhere in it; the menu's home folder only those
# started right there, since every other folder may lie below it. The real path is there because
# a chat records its folder with symbolic links resolved.
folder_part() {
  local d
  for d in "$2" "$3"; do
    path_under "$1" "$d" || continue
    d="${d%/}"; REPLY="${1:${#d}}"; REPLY="${REPLY#/}"; REPLY="${REPLY%/}"
    [ -z "$REPLY" ] || [ "$2" != "$MENU_HOME" ] || continue
    return 0
  done
  return 1
}
real_folder() { (cd -- "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"; }

# files_naming <folder> <its real path> <file>...: the session files whose first 40 lines name
# the folder, or a path that starts with it, as a chat's folder. One awk over all the files, so
# that a folder with few chats does not cost a read_session for every chat in the store; which
# of them are the folder's is for folder_part to say. (An awk without nextfile takes it for a
# variable and reads each file to its end.)
files_naming() {
  local a="${1%/}" b="${2%/}"
  shift 2
  a="${a//\\/\\\\}"; a="${a//\"/\\\"}"; b="${b//\\/\\\\}"; b="${b//\"/\\\"}"
  NAMED_A='"cwd":"'"$a" NAMED_B='"cwd":"'"$b" LC_ALL=C awk '
    FNR == 1 { hit = 0 }
    FNR > 40 || hit { nextfile; next }
    index($0, ENVIRON["NAMED_A"]) || index($0, ENVIRON["NAMED_B"]) { print FILENAME; hit = 1 }' "$@" 2>/dev/null
}

# session_row <file> <bytes> <mtime>: REPLY = the chat's row in the session list,
# `id TAB cwd TAB branch TAB mtime TAB title`, with read_session's variables; exit 1 when the
# list leaves the file out.
session_row() {
  local id="${1##*/}"
  id="${id%.jsonl}"
  [[ "$id" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
  read_session "$1" "$2" && [ "$RS_USER" = 1 ] || return 1
  skipped_folder "$RS_CWD" && return 1
  [ -d "$RS_CWD" ] || return 1
  REPLY="$id	$RS_CWD	$RS_BRANCH	$3	$RS_TITLE"
}

# list_sessions [<max>] [<store>] [<folder>]: the session list of a store (default: Claude Code's), newest first by file time, at most max (40) rows,
# with a folder only that folder's chats (folder_part):
# `id TAB cwd TAB branch TAB mtime TAB title`. Only <projects>/<folder>/<id>.jsonl files
# count (subfolders, where subagent transcripts live, are never entered). A file is left
# out when it has no user message, no working folder, a folder that no longer exists, or
# a throwaway folder.
list_sessions() {
  local max="${1:-40}" dir="${2:-}" folder="${3:-}" real="" files=() f line mt size path row kept=0
  [ -n "$dir" ] || dir="$(claude_projects_dir)"
  [ -d "$dir" ] || return 0
  for f in "$dir"/*/*.jsonl; do [ -f "$f" ] && files+=("$f"); done
  [ "${#files[@]}" -gt 0 ] || return 0
  if [ -n "$folder" ]; then
    real="$(real_folder "$folder")"; line="$(files_naming "$folder" "$real" "${files[@]}")"
    [ -n "$line" ] || return 0
    files=()
    while IFS= read -r f; do files+=("$f"); done <<EOF
$line
EOF
  fi
  while IFS= read -r line; do
    [ "$kept" -lt "$max" ] || break
    mt="${line%%	*}"; line="${line#*	}"; size="${line%%	*}"; path="${line#*	}"
    session_row "$path" "$size" "$mt" || continue
    row="$REPLY"
    [ -z "$folder" ] || folder_part "$RS_CWD" "$folder" "$real" || continue
    printf '%s\n' "$row"
    kept=$((kept + 1))
  done <<EOF
$(file_mtime "${files[@]}" | LC_ALL=C sort -t '	' -k1,1nr)
EOF
}

# session_folder <cwd> <root>: the folder relative to the projects root when under it, else
# the full path (the root itself shows as its full path).
session_folder() {
  local c="$1" r="$2" rel
  if [ -n "$r" ] && path_under "$c" "$r"; then
    while [[ "$r" == */ || "$r" == *\\ ]]; do r="${r%?}"; done
    rel="${c:${#r}}"; while [[ "$rel" == /* || "$rel" == \\* ]]; do rel="${rel#?}"; done
    if [ -n "$rel" ]; then printf '%s\n' "$rel"; return; fi
  fi
  printf '%s\n' "$c"
}

# --- Chats open in another tab. The session list marks a chat "(open)" when the open-chat
# record (restore-record.sh) shows it running in a Warp tab now: its record is the newest of
# its chat process (not superseded), has no end, and its chat process is alive - a process
# with the record's chat_pid whose start time matches chat_start, within restore-due.sh's
# tolerance (a missing start matches on the process id alone). A chat whose process is an
# ancestor of the menu itself is the current tab and is never marked. The record is read
# through restore-due.sh, installed next to this script; without it, or with no record that
# could be open, nothing is marked and no process snapshot is taken.

# process_snapshot: one `<pid> TAB <parent pid> TAB <start>` line per process from a single
# `ps` call, the start being ps's lstart text. AGENT_MENU_PROCESS_SNAPSHOT (tests only) names
# a file standing in for it, the start in UTC ISO-8601 (or -). Git Bash's ps has no -o, so
# there the snapshot is empty and nothing is marked.
process_snapshot() {
  if [ -n "${AGENT_MENU_PROCESS_SNAPSHOT:-}" ]; then cat "$AGENT_MENU_PROCESS_SNAPSHOT" 2>/dev/null; return 0; fi
  LC_ALL=C ps -A -o pid= -o ppid= -o lstart= 2>/dev/null |
    awk '$1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ { print $1 "\t" $2 "\t" $3 " " $4 " " $5 " " $6 " " $7 }'
}

# start_ms <start>: REPLY = a process start (UTC ISO-8601, or lstart text, which goes through
# `date` as restore-record.sh reads it) in milliseconds since 1970; exit 1 when unreadable.
start_ms() {
  local e
  case "$1" in ''|-) return 1 ;; [0-9][0-9][0-9][0-9]-*T*) rd_iso_ms "$1"; return ;; esac
  e="$(LC_ALL=C date -d "$1" +%s 2>/dev/null)" || e="$(LC_ALL=C date -j -f '%a %b %d %T %Y' "$1" +%s 2>/dev/null)" || return 1
  [[ "$e" =~ ^[0-9]+$ ]] || return 1
  REPLY=$((e * 1000))
}

# open_chat_ids <open-chats folder> [<self pid>]: the session ids of the chats open in another
# tab, one per line. The self pid (default: this shell) is where the current tab's ancestry
# starts; tests pass another.
open_chat_ids() {
  local dir="$1" self="${2:-$$}" here="." i want="" alive pid st ms
  case "${BASH_SOURCE[0]}" in */*) here="${BASH_SOURCE[0]%/*}" ;; esac
  [ -d "$dir" ] && [ -f "$here/restore-due.sh" ] || return 0
  # shellcheck source=restore-due.sh
  . "$here/restore-due.sh" || return 0
  rd_read_open_chats "$dir"
  rd_chat_tabs
  for ((i = 0; i < CR_N; i++)); do
    [ -z "${CR_SUP[i]}" ] && [ -z "${CR_END_MS[i]}" ] && [ -n "${CR_CPID[i]}" ] && want="$want ${CR_CPID[i]}"
  done
  [ -n "$want" ] || return 0
  # The wanted chat processes that are alive and outside the current tab: `pid TAB start`.
  alive="$(process_snapshot | awk -F $'\t' -v self="$self" -v want="$want" '
    { ppid[$1] = $2; st[$1] = $3 }
    END {
      p = self
      for (n = 0; n < 64 && (p in ppid); n++) { mine[p] = 1; if (ppid[p] == p) break; p = ppid[p] }
      k = split(want, w, " ")
      for (j = 1; j <= k; j++) if ((w[j] in ppid) && !(w[j] in mine) && !(w[j] in done)) { done[w[j]] = 1; print w[j] "\t" st[w[j]] }
    }')"
  [ -n "$alive" ] || return 0
  for ((i = 0; i < CR_N; i++)); do
    [ -z "${CR_SUP[i]}" ] && [ -z "${CR_END_MS[i]}" ] && [ -n "${CR_CPID[i]}" ] || continue
    while IFS=$'\t' read -r pid st; do
      [ "$pid" = "${CR_CPID[i]}" ] || continue
      ms=""; start_ms "$st" && ms="$REPLY"
      rd_same_process "${CR_CPID[i]}" "${CR_CSTART_MS[i]}" "$pid" "$ms" && printf '%s\n' "${CR_ID[i]}"
      break
    done <<EOF
$alive
EOF
  done
  return 0
}

# --- Self-refresh. Setup writes plugin-source.txt next to the installed script:
#   plugin: <the plugin folder it was copied from>   name: <plugin>   version: <version>
# At start the installed menu looks for a newer copy of that plugin: the recorded folder
# itself (updated in place) and, when the folder is named after its version (a plugin cache
# keeps one folder per version), its sibling version folders. The newest one whose manifest
# names the same plugin and is newer than the recorded version wins.

# record_get <file> <key>: one `key: value` line of a flat file.
record_get() {
  local line
  [ -f "$1" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    case "$line" in "$2: "*) printf '%s\n' "${line#"$2: "}"; return 0 ;; esac
  done < "$1"
  return 1
}

# manifest_field <plugin-root> <name|version>: from .claude-plugin (else .codex-plugin)/plugin.json.
manifest_field() {
  local m text re
  for m in "$1/.claude-plugin/plugin.json" "$1/.codex-plugin/plugin.json"; do
    [ -f "$m" ] || continue
    text="$(< "$m")"
    re="\"$2\"[[:space:]]*:[[:space:]]*\"([^\"]*)\""
    if [[ "$text" =~ $re ]]; then printf '%s\n' "${BASH_REMATCH[1]}"; return 0; fi
    [ "$2" = name ] && return 1
  done
  return 1
}

# version_cmp <a> <b>: prints 1, 0 or -1 (1.10.0 > 1.9.9); 0 when either is not a version.
# A suffix after the numbers (-beta, +sha) is ignored.
version_cmp() {
  local re='^[[:space:]]*v?([0-9]+)(\.([0-9]+))?(\.([0-9]+))?' a=() b=() i
  [[ "$1" =~ $re ]] || { echo 0; return; }
  a=("${BASH_REMATCH[1]}" "${BASH_REMATCH[3]:-0}" "${BASH_REMATCH[5]:-0}")
  [[ "$2" =~ $re ]] || { echo 0; return; }
  b=("${BASH_REMATCH[1]}" "${BASH_REMATCH[3]:-0}" "${BASH_REMATCH[5]:-0}")
  for i in 0 1 2; do
    if [ "$((10#${a[$i]}))" -gt "$((10#${b[$i]}))" ]; then echo 1; return; fi
    if [ "$((10#${a[$i]}))" -lt "$((10#${b[$i]}))" ]; then echo -1; return; fi
  done
  echo 0
}

# newer_plugin <root> <name> <version>: prints the newest plugin folder newer than version,
# exit 1 when there is none.
newer_plugin() {
  local root="${1%/}" name="$2" best="" bestv="$3" c v n leaf parent cands=()
  [ -d "$root" ] && cands+=("$root")
  leaf="${root##*/}"; parent="${root%/*}"
  if [[ "$leaf" =~ ^v?[0-9]+\.[0-9]+ ]] && [ -n "$parent" ] && [ "$parent" != "$root" ] && [ -d "$parent" ]; then
    for c in "$parent"/*/; do
      c="${c%/}"
      [ -d "$c" ] && [ "$c" != "$root" ] && [[ "${c##*/}" =~ ^v?[0-9]+\.[0-9]+ ]] && cands+=("$c")
    done
  fi
  for c in ${cands[@]+"${cands[@]}"}; do
    v="$(manifest_field "$c" version)" || continue
    n="$(manifest_field "$c" name)" || n=""
    if [ -n "$name" ] && [ -n "$n" ] && [ "$n" != "$name" ]; then continue; fi
    [ -f "$c/skills/agent-menu/scripts/agent-menu.sh" ] || continue
    if [ "$(version_cmp "$v" "$bestv")" = 1 ]; then best="$c"; bestv="$v"; fi
  done
  [ -n "$best" ] || return 1
  printf '%s\n' "$best"
}

write_source_record() { # write_source_record <menu-dir> <plugin-root> <name> <version>
  local tmp="$1/plugin-source.txt.tmp.$$"
  {
    echo '# Written by the agent-menu setup: the plugin folder these scripts came from. The menu'
    echo '# refreshes itself from a newer copy of that plugin. Safe to delete.'
    printf 'plugin: %s\nname: %s\nversion: %s\n' "$2" "$3" "$4"
  } > "$tmp" && mv -f "$tmp" "$1/plugin-source.txt"
}

# refresh_menu <menu-dir>: exit 0 when the script there was replaced from a newer plugin
# (the caller then runs the new copy); exit 1 when there is no record, nothing newer, or
# any step fails - the menu then runs as it is, without a message.
refresh_menu() {
  local d="$1" rec root name version newer f
  rec="$d/plugin-source.txt"
  [ -f "$rec" ] || return 1
  root="$(record_get "$rec" plugin)" && version="$(record_get "$rec" version)" || return 1
  name="$(record_get "$rec" name)" || name=""
  [ -n "$root" ] && [ -n "$version" ] || return 1
  newer="$(newer_plugin "$root" "$name" "$version")" || return 1
  cp -f "$newer/skills/agent-menu/scripts/agent-menu.sh" "$d/agent-menu.sh.tmp.$$" 2>/dev/null &&
    mv -f "$d/agent-menu.sh.tmp.$$" "$d/agent-menu.sh" || { rm -f "$d/agent-menu.sh.tmp.$$"; return 1; }
  for f in restore-record.sh restore-due.sh restore-open.sh; do
    [ -f "$newer/skills/agent-menu/scripts/$f" ] || continue
    # Setup leaves the restore scripts out with `host: tmux`; so does the refresh.
    [ -f "$d/$f" ] || [ "$(menu_host)" != tmux ] || continue
    cp -f "$newer/skills/agent-menu/scripts/$f" "$d/$f.tmp.$$" 2>/dev/null &&
      mv -f "$d/$f.tmp.$$" "$d/$f" || rm -f "$d/$f.tmp.$$"
  done
  # The chat state helper is the other way round: only with `host: tmux`.
  f=claude-chat-state.sh
  if [ -f "$newer/skills/agent-menu/scripts/$f" ] && { [ -f "$d/$f" ] || [ "$(menu_host)" = tmux ]; }; then
    cp -f "$newer/skills/agent-menu/scripts/$f" "$d/$f.tmp.$$" 2>/dev/null &&
      mv -f "$d/$f.tmp.$$" "$d/$f" || rm -f "$d/$f.tmp.$$"
  fi
  write_source_record "$d" "$newer" "$(manifest_field "$newer" name || true)" "$(manifest_field "$newer" version)" 2>/dev/null || true
  return 0
}

# --- Chats in tmux (`host: tmux`). Each chat is a tmux session of its own on the user's
# default tmux server (or the one the menu runs in), marked with the user option
# `@agent_menu 1`, so the menu lists its own chats and no other session. Sessions are
# addressed by tmux's session id once they exist; names are for the user. Nothing here needs
# a tmux newer than 3.3.
MENU_HOST=warp; HAVE_TMUX=0; MENU_SELF=""

# tmux_cmd <tmux arguments>: -u because tmux otherwise replaces tabs and non-ASCII letters with
# underscores when the locale is not UTF-8, as it often is not over SSH. The menu's own two
# descriptors are not passed on, or a tmux server started here would keep them open.
tmux_cmd() { tmux -u "$@" 3>&- 4<&-; }

# chat_session_name <folder>: a session name for a chat there: the folder's name, `home` for
# the home folder. tmux takes no dot or colon in a name and expands `#`, so anything but an
# ASCII letter, a digit, _ and - becomes a dash.
chat_session_name() {
  local n="${1%/}"
  if [ "$n" = "${HOME%/}" ]; then printf 'home\n'; return 0; fi
  n="$(printf '%s' "${n##*/}" | LC_ALL=C tr -cs 'A-Za-z0-9_-' '-')"
  while [ "${n#-}" != "$n" ]; do n="${n#-}"; done
  while [ "${n%-}" != "$n" ]; do n="${n%-}"; done
  printf '%s\n' "${n:-chat}"
}

# free_session_name <name>: the name, or the name with the first of -2, -3, ... that no
# session on the server has, whoever started it.
free_session_name() {
  local taken name="$1" n=1
  taken=$'\n'"$(tmux_cmd list-sessions -F '#{session_name}' 2>/dev/null)"$'\n'
  while [[ "$taken" == *$'\n'"$name"$'\n'* ]]; do n=$((n + 1)); name="$1-$n"; done
  printf '%s\n' "$name"
}

# running_chats: the chats the menu started that still run, the one attached to last first (the
# newest, when two were in the same second):
# `session id TAB name TAB attached|detached TAB agent TAB folder TAB last activity` (the folder it
# started in; tmux's time of the last key or attach, in unix seconds).
running_chats() {
  local T=$'\t' line
  tmux_cmd list-sessions -F "#{@agent_menu}$T#{?session_last_attached,#{session_last_attached},#{session_created}}$T#{session_id}$T#{session_name}$T#{?session_attached,attached,detached}$T#{@agent_menu_agent}$T#{session_path}$T#{session_activity}" 2>/dev/null |
    LC_ALL=C sort -t "$T" -k2,2nr -k3.2,3nr |
    while IFS= read -r line; do
      case "$line" in "1$T"*) line="${line#*"$T"}"; printf '%s\n' "${line#*"$T"}" ;; esac
    done
}

# tmux_arg <s>: REPLY = s as one tmux argument (a `;` at the end would end the command there).
tmux_arg() { REPLY="$1"; case "$1" in *\;) REPLY="${1%;}\\;" ;; esac; }

# start_chat <folder> <command line>: starts the chat in a new detached session; CHAT_ID = its
# session id, or exit 1 (tmux has said why). The session runs this script's --tmux-chat with
# the menu's own PATH, since the tmux server may have been started with another. The options
# that would end the session on a detach, or keep it after the chat, are set off for it,
# whatever the user's tmux.conf says.
start_chat() {
  local name dir line
  name="$(free_session_name "$(chat_session_name "$1")")"
  tmux_arg "$1"; dir="$REPLY"; tmux_arg "$2"; line="$REPLY"
  CHAT_ID="$(tmux_cmd new-session -d -P -F '#{session_id}' -s "$name" -x "$TTY_W" -y "$TTY_H" -c "${dir//\#/##}" \
    env "PATH=$PATH" bash "$MENU_SELF" --tmux-chat "$dir" "$line" \; \
    set-option -t "=$name:" @agent_menu 1 \; \
    set-option -t "=$name:" @agent_menu_agent "$AGENT" \; \
    set-option -t "=$name:" destroy-unattached off \; \
    set-option -w -t "=$name:" remain-on-exit off)" && [ -n "$CHAT_ID" ]
}

# enter_chat <session id>: shows the chat. Outside tmux it attaches and returns when the user
# detaches or the chat ends. Inside tmux it switches the menu's client to the chat and returns
# at once; @agent_menu_back tells the chat's session which client to bring back to which pane.
enter_chat() {
  local client term
  tmux_cmd has-session -t "$1" 2>/dev/null || { echo "agent-menu: that chat has ended" >&2; return 1; }
  if [ -n "${TMUX:-}" ]; then
    client="$(tmux_cmd display-message -p '#{client_name}')"
    tmux_cmd set-option -t "$1:" detach-on-destroy off \; \
      set-option -t "$1:" @agent_menu_back "$client ${TMUX_PANE:-}" \; \
      switch-client -c "$client" -t "$1"
    return
  fi
  tmux_cmd set-option -t "$1:" detach-on-destroy on \; set-option -u -t "$1:" @agent_menu_back
  # tmux reads and writes the terminal through its stdin and refuses /dev/tty by that name, so
  # when stdin is not the terminal itself the device `ps` names is opened for both.
  term="$(tty 2>/dev/null)" || term=/dev/tty
  if [ "$term" != /dev/tty ]; then tmux_cmd attach-session -t "$1" >&3 2>&3; return; fi
  term="$(ps -o tty= -p $$ 2>/dev/null)"; term="/dev/${term//[[:space:]]/}"
  tmux_cmd attach-session -t "$1" <>"$term" >&3 2>&3
}

# run_line <folder> <command line>: runs a launch line in its folder with the user's shell. Not
# an interactive one: that would read the user's startup files again (which may start this
# menu), and Ctrl+Z in the chat would hand the terminal back to a shell with nothing left to
# run. So a line names a program on PATH, not an alias or a shell function.
run_line() { ( cd -- "$1" && exec "${SHELL:-/bin/sh}" -c "$2" ); }

# tmux_chat <folder> <command line>: what a chat's session runs (--tmux-chat, internal). A
# chat that fails at once (a command not found, a chat id that is gone) waits for Enter, since
# its message would vanish with the session. Then a client that came from a menu inside tmux is
# sent back to that menu's pane; any other client is let go by the session's end.
tmux_chat() {
  local rc began=$SECONDS back client
  trap : INT   # Ctrl+C is the chat's; this shell goes on to the lines below
  run_line "$1" "$2"; rc=$?
  if [ "$rc" != 0 ] && [ "$rc" != 130 ] && [ $((SECONDS - began)) -lt 10 ]; then
    printf '\nagent-menu: the chat ended at once (exit status %s). Press Enter to go back to the menu.\n' "$rc"
    IFS= read -r _ || true
  fi
  back="$(tmux_cmd show-options -qv -t "${TMUX_PANE:-}" @agent_menu_back 2>/dev/null)"
  client="${back% *}"
  if [ -n "$back" ] && tmux_cmd list-clients -t "${TMUX_PANE:-}" -F '#{client_name}' 2>/dev/null | grep -qxF -- "$client"; then
    tmux_cmd switch-client -c "$client" -t "${back##* }" 2>/dev/null
  fi
  return "$rc"
}

# --- Drawing on /dev/tty: a fixed block of rows redrawn in place with relative cursor
# moves; every row is cut to the terminal width so nothing wraps.
TTY_W=80; TTY_H=24; REGION=0
# Colors (SGR codes) of the home screen with `layout: projects`, from the terminal's own basic
# colors. MENU_COLOR stays 0 on the classic screens, with NO_COLOR (https://no-color.org) set to
# anything but an empty value, and with TERM=dumb.
MENU_COLOR=0
SGR_STATUS_HEAD="1;33"; SGR_CHATS_HEAD="1;32"; SGR_PROJECTS_HEAD="1;36"; SGR_HOME="35"
tty_size() {
  local s
  s="$(stty size <&4 2>/dev/null)" || s=""
  if [ -n "$s" ]; then TTY_H="${s%% *}"; TTY_W="${s##* }"; fi
  [ "$TTY_W" -gt 40 ] 2>/dev/null || TTY_W=80
  [ "$TTY_H" -gt 10 ] 2>/dev/null || TTY_H=24
}
# clear_screen: the whole screen emptied and the block's top row at its top. The scrollback is
# left alone: it may hold what the user did before the menu.
clear_screen() { printf '\033[H\033[2J' >&3; REGION=0; }
# styled <sgr codes> <text>: REPLY = the text with its color as an escape sequence in front (draw
# resets it at the end of the line); the text alone without color.
styled() {
  REPLY="$2"
  [ "$MENU_COLOR" = 0 ] || [ -z "$1" ] || REPLY=$'\033['"$1m$2"
}
# add_row <1 when selected> <sgr codes> <text>: a list's row, added to its caller's rows. The
# selected one has the `>` and, in color, is drawn in reverse.
add_row() {
  if [ "$1" = 1 ]; then styled "${2:+$2;}7" " > $3"; else styled "$2" "   $3"; fi
  rows+=("$REPLY")
}
# cut_styled <text> <width>: REPLY = the text cut to that many characters. Its color sequences
# are kept and not counted, and are reset at its end.
cut_styled() {
  local l="$1" w="$2" pre out="" any=0
  while [[ "$l" == *$'\033['* ]]; do
    pre="${l%%$'\033['*}"; l="${l#*$'\033['}"; any=1
    out="$out${pre:0:$w}"$'\033['"${l%%m*}m"; l="${l#*m}"
    w=$((w > ${#pre} ? w - ${#pre} : 0))
  done
  REPLY="$out${l:0:$w}"
  [ "$any" = 0 ] || REPLY="$REPLY"$'\033[0m'
}
# draw <line>...: paint the lines from the region's top row, cursor back to that top row.
draw() {
  local n=$# i=0 l w out=""
  # Measured at every draw: a terminal can change its size without telling the menu, for
  # example when it leaves a full-screen program and gets its own margins back.
  tty_size; w=$((TTY_W - 1))
  for l in "$@"; do
    i=$((i + 1))
    cut_styled "$l" "$w"
    out="$out"$'\r\033[K'"$REPLY"
    [ "$i" -lt "$n" ] && out="$out"$'\n'
  done
  [ "$n" -gt 1 ] && out="$out"$'\033['"$((n - 1))"'A'
  printf '%s\r' "$out" >&3
  REGION=$n
}
clear_region() {
  local blanks=() i
  for ((i = 0; i < REGION; i++)); do blanks+=(""); done
  [ "$REGION" -gt 0 ] && draw "${blanks[@]}"
}
# Short escape timeout where bash supports fractions (4+); 3.2 waits a whole second.
if [ "${BASH_VERSINFO[0]:-3}" -ge 4 ]; then ESC_WAIT=0.05; else ESC_WAIT=1; fi
# read_key [<seconds>]: sets KEY to up|down|enter|tab|esc|backspace|char:<c>|other, or to
# refresh when no key came in that many seconds (bash 3.2 gives a timeout and the end of input
# the same status, so the clock tells them apart).
read_key() {
  local k rest began=$SECONDS
  IFS= read -rsn1 ${1:+-t "$1"} -d '' k <&4 || {
    KEY=esc; [ -n "${1:-}" ] && [ $((SECONDS - began)) -ge 1 ] && KEY=refresh; return; }
  case "$k" in
    $'\033')
      rest=""
      IFS= read -rsn2 -t "$ESC_WAIT" -d '' rest <&4 || true
      case "$rest" in '[A'|'OA') KEY=up ;; '[B'|'OB') KEY=down ;; '') KEY=esc ;; *) KEY=other ;; esac ;;
    $'\n'|$'\r') KEY=enter ;;
    $'\t') KEY=tab ;;
    $'\177'|$'\b') KEY=backspace ;;
    [A-Za-z0-9._\ -]) KEY="char:$k" ;;
    *) KEY=other ;;
  esac
}

# --- Modes in the menu. MODE is the selected mode ('' without modes); set_mode recomputes
# what depends on it. mode_row is the line drawn on top of every screen when the agent
# has modes: the selected mode in brackets.
MODE=""; MODE_COUNT=0; AGENT_MODES=""
set_mode() {
  MODE="$1"
  HAS_NP=0; has_new_project "$AGENT" "$MODE" && HAS_NP=1
  SESSION_KIND="$(session_list_kind "$AGENT" "$MODE")"
}
step_mode() { # exit 0 when the mode changed
  [ "$MODE_COUNT" -gt 1 ] || return 1
  set_mode "$(next_mode "$AGENT" "$MODE")"
  save_mode "$AGENT" "$MODE" 2>/dev/null || true
  return 0
}
mode_row() { # mode_row <hint>
  local out=" mode  " m first=1
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    [ "$first" = 1 ] || out="$out|"
    first=0
    if [ "$m" = "$MODE" ]; then out="$out[$m]"; else out="$out $m "; fi
  done <<EOF
$AGENT_MODES
EOF
  [ "$MODE_COUNT" -gt 1 ] && out="$out    ($1)"
  printf '%s' "$out"
}
# with_mode_row <hint> <rows...>: sets ROWS to the rows, with the mode row first when the
# agent has modes.
with_mode_row() {
  local hint="$1"; shift
  ROWS=("$@")
  [ "$MODE_COUNT" -gt 0 ] && ROWS=("$(mode_row "$hint")" "$@")
  return 0
}
MODE_KEY_HOME=""; MODE_KEY_PICK=""

# pane_text <pane title>: REPLY = what the title an agent gave its terminal says the chat is about.
# tmux's default title is the host name (HOST_NAME), which says nothing: empty then. A leading
# status mark (one symbol and a space) is cut.
HOST_NAME=""
pane_text() {
  REPLY="${1//[[:cntrl:]]/ }"
  case "$REPLY" in [!A-Za-z0-9]*' '*) REPLY="${REPLY#* }" ;; esac
  if [ "$REPLY" = "$HOST_NAME" ] || [ "$REPLY" = "${HOST_NAME%%.*}" ]; then REPLY=""; fi
}

# load_running: RUN_IDS and RUN_ROWS, the running chats on the classic home screen (`host: tmux` only).
RUN_IDS=(); RUN_ROWS=()
load_running() {
  local line id name state agent folder title
  RUN_IDS=(); RUN_ROWS=()
  [ "$HAVE_TMUX" = 1 ] || return 0
  HOST_NAME="$(hostname 2>/dev/null)"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    id="${line%%	*}"; line="${line#*	}"; name="${line%%	*}"; line="${line#*	}"
    state="${line%%	*}"; line="${line#*	}"; agent="${line%%	*}"; folder="${line#*	}"; folder="${folder%%	*}"
    RUN_IDS+=("$id")
    pane_text "$(tmux_cmd list-panes -t "$id:" -F '#{pane_title}' 2>/dev/null | head -n 1)"; title="$REPLY"
    if [ -n "$title" ]; then
      RUN_ROWS+=("$(printf '%-24s %-9s %-8s %-16s %s' "$name" "$state" "$agent" "$(session_folder "$folder" "$ROOT")" "$title")")
    else
      RUN_ROWS+=("$(printf '%-24s %-9s %-8s %s' "$name" "$state" "$agent" "$(session_folder "$folder" "$ROOT")")")
    fi
  done <<EOF
$(running_chats)
EOF
}

# running_section <selected, or -1> <rows that fit> <row>...: adds the Running chats list to its
# caller's rows, scrolled by its caller's offset so that the selected row shows; nothing when
# there are no rows.
running_section() {
  local run="$1" vis="$2" nrun i=0 text
  shift 2; nrun=$#
  [ "$nrun" -gt 0 ] || return 0
  [ "$run" -ge $((offset + vis)) ] && offset=$((run - vis + 1))
  [ "$run" -ge 0 ] && [ "$run" -lt "$offset" ] && offset=$run
  [ "$offset" -gt 0 ] && [ $((offset + vis)) -gt "$nrun" ] && offset=$((nrun > vis ? nrun - vis : 0))
  rows+=(" Running chats")
  for text in "$@"; do
    if [ "$i" -ge "$offset" ] && [ "$i" -lt $((offset + vis)) ]; then add_row "$((i == run))" "" "$text"; fi
    i=$((i + 1))
  done
  [ "$nrun" -gt "$vis" ] && add_row 0 "" "$((nrun - vis)) more, Up/Down scrolls"
  rows+=("")
}

# load_status: STATUS_ROWS, the Status section of the home screen with `layout: projects`: the first
# three lines of what the optional top-level status_command prints, and nothing when it prints
# nothing, fails or takes longer than STATUS_WAIT seconds. Read once for each round of the menu
# (pick_launch), never on a key.
STATUS_ROWS=(); STATUS_WAIT=2
load_status() {
  local cmd out line
  STATUS_ROWS=()
  cmd="$(cfg_get "" status_command)" && [ -n "$cmd" ] || return 0
  out="$(command_output "$STATUS_WAIT" "$cmd" 2>/dev/null | status_text)" && [[ "$out" == *[![:space:]]* ]] || return 0
  while IFS= read -r line; do STATUS_ROWS+=("$line"); done <<EOF
$out
EOF
}
# status_text: the first three lines of its input, without escape sequences and control characters,
# which would upset the drawing.
status_text() {
  head -n 3 | sed -e $'s/\033\\[[0-9;?]*[A-Za-z]//g' -e $'s/\033[(][A-Z0-9]//g' | LC_ALL=C tr '\t' ' ' | LC_ALL=C tr -d '\000-\011\013-\037\177'
}
# command_output <seconds> <command line>: what the command prints; nothing, and exit 1, when it
# fails or takes longer. Run with the user's shell, as a launch line is, but away from
# the terminal: no input, and a process group of its own, so that it cannot take the menu's keys
# and is ended with all it started when its time is up. Its output goes through a file, since a
# process it leaves behind would hold a pipe open.
command_output() (
  out="$(mktemp "${TMPDIR:-/tmp}/agent-menu.XXXXXX")" || exit 1
  trap 'rm -f "$out"' EXIT
  set -m
  "${SHELL:-/bin/sh}" -c "$2" < /dev/null > "$out" 3>&- 4<&- &
  pid=$!
  set +m
  ( sleep "$1"; kill -KILL -- "-$pid" ) > /dev/null 3>&- 4<&- &
  timer=$!
  wait "$pid"; rc=$?
  kill "$timer"
  [ "$rc" = 0 ] || exit 1
  cat "$out"
)

# --- Recent chats (`layout: projects`): the open chats of `host: tmux` and the chats closed last,
# in one list. What an open chat is doing is the agent's own business, so the menu asks a command
# for it, the optional top-level chat_state_command (claude-chat-state.sh, beside this script, is
# one). It prints a line for each open chat it knows:
#   <tmux session id> TAB <working|waiting|idle> TAB <last active, unix seconds> TAB <chat id>
# The chat id, the one the resume line takes, may be left out. It gets CHAT_STATE_WAIT seconds.
# A chat it says nothing about is idle, with tmux's own time of the last key or attach.
CHAT_STATE_WAIT=1

# load_open: the open chats, OP_N of them: OP_ID (tmux's session id), OP_NAME, OP_AGENT, OP_DIR,
# OP_STATE, OP_LAST, OP_CHAT (the chat's id, or empty) and OP_TITLE (or empty).
OP_N=0; OP_ID=(); OP_NAME=(); OP_AGENT=(); OP_DIR=(); OP_STATE=(); OP_LAST=(); OP_CHAT=(); OP_TITLE=()
load_open() {
  local T=$'\t' N=$'\n' list titles states="" cmd line id rest state last chat
  OP_N=0; OP_ID=(); OP_NAME=(); OP_AGENT=(); OP_DIR=(); OP_STATE=(); OP_LAST=(); OP_CHAT=(); OP_TITLE=()
  [ "$HAVE_TMUX" = 1 ] || return 0
  list="$(running_chats)"; [ -n "$list" ] || return 0
  [ -n "$HOST_NAME" ] || HOST_NAME="$(hostname 2>/dev/null)"
  titles="$N$(tmux_cmd list-panes -a -F "#{session_id}$T#{pane_title}" 2>/dev/null)$N"
  if cmd="$(cfg_get "" chat_state_command)" && [ -n "$cmd" ]; then
    states="$(command_output "$CHAT_STATE_WAIT" "$cmd" 2>/dev/null)" || states=""
  fi
  states="$N${states//$'\r'/}$N"
  while IFS= read -r line; do
    id="${line%%"$T"*}"; line="${line#*"$T"}"
    OP_ID+=("$id"); OP_NAME+=("${line%%"$T"*}"); line="${line#*"$T"}"; line="${line#*"$T"}"
    OP_AGENT+=("${line%%"$T"*}"); line="${line#*"$T"}$T"
    OP_DIR+=("${line%%"$T"*}"); last="${line#*"$T"}"; last="${last%%"$T"*}"
    state=idle; chat=""
    if [[ "$states" == *"$N$id$T"* ]]; then
      rest="${states#*"$N$id$T"}"; rest="${rest%%"$N"*}$T"
      case "${rest%%"$T"*}" in working) state=working ;; waiting) state=waiting ;; esac
      rest="${rest#*"$T"}"
      [[ "${rest%%"$T"*}" =~ ^[0-9]{1,12}$ ]] && last="$((10#${rest%%"$T"*}))"
      rest="${rest#*"$T"}"; rest="${rest%%"$T"*}"
      [[ "$rest" =~ ^[A-Za-z0-9._-]+$ ]] && chat="$rest"
    fi
    [[ "$last" =~ ^[0-9]+$ ]] || last=0
    OP_STATE+=("$state"); OP_LAST+=("$last"); OP_CHAT+=("$chat")
    REPLY=""
    if [[ "$titles" == *"$N$id$T"* ]]; then rest="${titles#*"$N$id$T"}"; pane_text "${rest%%"$N"*}"; _title "$REPLY"; fi
    OP_TITLE+=("$REPLY")
    OP_N=$((OP_N + 1))
  done <<EOF
$list
EOF
}

# open_chat_marks: OPEN_IDS, the open chats the session list marks, and OPEN_CHATS, with
# `host: tmux`, their tmux sessions: `<chat id> TAB <tmux session id>` a line.
OPEN_CHATS=""
open_chat_marks() {
  local i
  OPEN_IDS=$'\n'; OPEN_CHATS=$'\n'
  if [ "$MENU_HOST" = warp ]; then OPEN_IDS=$'\n'"$(open_chat_ids "$(menu_dir)/open-chats")"$'\n'; return 0; fi
  for ((i = 0; i < OP_N; i++)); do
    [ -n "${OP_CHAT[i]}" ] || continue
    OPEN_IDS="$OPEN_IDS${OP_CHAT[i]}"$'\n'; OPEN_CHATS="$OPEN_CHATS${OP_CHAT[i]}	${OP_ID[i]}"$'\n'
  done
}

# load_past <count>: PAST, at least that many of the chats that are not open (OPEN_IDS), when the
# store has them: `id TAB cwd TAB last active TAB title`. Those active last are among them. An
# agent may touch the file of a chat it only keeps open, so the file's time is no more than the
# latest a chat can have been active: files are read, newest first, until enough chats were
# active after the time of the next one. What was read is kept (PC_KEYS, PC_ROWS) and a file read
# again only once it has changed, since the list is made every two seconds.
PAST=(); PC_KEYS=(); PC_ROWS=(); PC_STORE=""
load_past() {
  local max="$1" dir f files=() keys=() rows=() line mt path id row last newer i j=0
  PAST=()
  [ "$max" -gt 0 ] && [ -n "$SESSION_KIND" ] || return 0
  dir="$(sessions_dir "$AGENT" "$MODE")"
  for f in "$dir"/*/*.jsonl; do [ -f "$f" ] && files+=("$f"); done
  [ "${#files[@]}" -gt 0 ] || return 0
  while IFS= read -r line; do
    mt="${line%%	*}"; path="${line#*	}"; path="${path#*	}"
    newer=0
    for row in ${PAST[@]+"${PAST[@]}"}; do
      last="${row#*	}"; last="${last#*	}"; [ "${last%%	*}" -lt "$mt" ] || newer=$((newer + 1))
    done
    [ "$newer" -lt "$max" ] || break
    id="${path##*/}"; id="${id%.jsonl}"
    case "$OPEN_IDS" in *$'\n'"$id"$'\n'*) continue ;; esac
    row=-
    # Both lists are in the files' order, so the search goes on from the last one found.
    for ((i = 0; i < ${#PC_KEYS[@]}; i++)); do
      if [ "${PC_KEYS[j]}" = "$line" ]; then row="${PC_ROWS[j]}"; break; fi
      j=$(((j + 1) % ${#PC_KEYS[@]}))
    done
    if [ "$row" = - ]; then
      row=""; f="${line#*	}"
      if session_row "$path" "${f%%	*}" "$mt"; then
        # A line can name a later time than its own; no line was written after the file's time.
        last="$RS_LAST"; if [ -z "$last" ] || [ "$last" -gt "$mt" ]; then last="$mt"; fi
        row="$id	$RS_CWD	$last	$RS_TITLE"
      fi
    fi
    keys+=("$line"); rows+=("$row")
    [ -z "$row" ] || PAST+=("$row")
  done <<EOF
$(file_mtime "${files[@]}" | LC_ALL=C sort -t '	' -k1,1nr)
EOF
  PC_KEYS=(${keys[@]+"${keys[@]}"}); PC_ROWS=(${rows[@]+"${rows[@]}"})
}

# date_text <unix seconds> <strftime format>: REPLY = the local time in that format, in English.
date_text() {
  if [ "${BASH_VERSINFO[0]:-3}" -ge 5 ]; then LC_ALL=C printf -v REPLY "%($2)T" "$1"
  else REPLY="$(LC_ALL=C date -d "@$1" "+$2" 2>/dev/null || LC_ALL=C date -r "$1" "+$2" 2>/dev/null)"; fi
}
# last_active <unix seconds> <now>: REPLY = `Today, 2:40 PM`, `Yesterday, 7:48 PM`, or
# `Mon Dec 28, 2:40 PM`; empty for no time.
last_active() {
  local day hour rest today yesterday
  REPLY=""; [ "$1" -gt 0 ] || return 0
  date_text "$2" '%Y%m%d %H %M'; today="${REPLY%% *}"; hour="${REPLY#* }"
  # Around noon of the day before, whatever a change of the clocks did to either day.
  date_text "$(($2 - (10#${hour% *} + 12) * 3600))" '%Y%m%d'; yesterday="$REPLY"
  date_text "$1" '%Y%m%d|%a %b|%d|%I|%M %p'
  day="${REPLY%%|*}"; rest="${REPLY#*|}"
  case "$day" in
    "$today") REPLY=Today ;;
    "$yesterday") REPLY=Yesterday ;;
    *) REPLY="${rest%%|*}"; day="${rest#*|}"; day="${day%%|*}"; REPLY="$REPLY ${day#0}" ;;
  esac
  rest="${rest#*|}"; rest="${rest#*|}"; hour="${rest%%|*}"
  REPLY="$REPLY, ${hour#0}:${rest#*|}"
}

# project_label <folder>: REPLY = the project a chat's folder belongs to: the name of the folder in
# the projects root it is in or below, `home` for the home folder, else its own name.
ROOT_REAL=""
project_label() {
  local c="${1//\\//}" r
  while [ "${#c}" -gt 1 ] && [ "${c%/}" != "$c" ]; do c="${c%/}"; done
  REPLY=home
  [ "$c" != "${HOME%/}" ] || return 0
  for r in "$ROOT" "$ROOT_REAL"; do
    [ -n "$r" ] && path_under "$c" "$r" || continue
    while [ "${r%/}" != "$r" ]; do r="${r%/}"; done
    r="${c:${#r}}"; r="${r#/}"
    [ -z "$r" ] || { REPLY="${r%%/*}"; return 0; }
  done
  [ "$c" = "$MENU_HOME" ] || REPLY="${c##*/}"
}

# set_marks: the marks of Recent chats, plain ASCII when the locale is not UTF-8. They are written
# as bytes, so that this file stays ASCII.
MARK_WORKING="*"; MARK_WAITING="?"; MARK_IDLE="o"; MARK_DOT="-"; MARK_MORE="..."
set_marks() {
  case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
    *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*)
      MARK_WORKING=$'\xe2\x97\x8f'; MARK_WAITING=$'\xe2\x97\x90'; MARK_IDLE=$'\xe2\x97\x8b'
      MARK_DOT=$'\xc2\xb7'; MARK_MORE=$'\xe2\x80\xa6' ;;
    *) MARK_WORKING="*"; MARK_WAITING="?"; MARK_IDLE="o"; MARK_DOT="-"; MARK_MORE="..." ;;
  esac
}

# load_recent: the rows of Recent chats, RC_N of them in order: the chats at work or waiting, then
# the others, each part the last active first. RC_KEY (`open <tmux session id>` or `past <chat
# id>`), RC_CHAT (the chat's id, or empty), RC_STATE (working, waiting, idle, closed), RC_DESC,
# RC_PROJ, RC_DIR, RC_LAST, RC_WHEN. RC_SHOWN is how many of them the size rule leaves: the first
# RECENT_MAX, or all that are at work or waiting when those are more.
RC_N=0; RC_SHOWN=0; RECENT_MAX=5
RC_KEY=(); RC_CHAT=(); RC_STATE=(); RC_DESC=(); RC_PROJ=(); RC_DIR=(); RC_LAST=(); RC_WHEN=()
load_recent() {
  local now i j n lines="" row busy=0 unknown=0 what id dir last title
  RC_N=0; RC_KEY=(); RC_CHAT=(); RC_STATE=(); RC_DESC=(); RC_PROJ=(); RC_DIR=(); RC_LAST=(); RC_WHEN=()
  load_open; open_chat_marks
  for ((i = 0; i < OP_N; i++)); do
    n=1; case "${OP_STATE[i]}" in working|waiting) n=0; busy=$((busy + 1)) ;; esac
    [ -n "${OP_CHAT[i]}" ] || unknown=$((unknown + 1))
    lines="$lines$n	${OP_LAST[i]}	open	$i"$'\n'
  done
  RC_SHOWN=$((busy > RECENT_MAX ? busy : RECENT_MAX))
  # An open chat of unknown id may be among the past ones, and is left out there below.
  load_past "$((RECENT_MAX > 0 ? RECENT_MAX + unknown : 0))"
  for ((j = 0; j < ${#PAST[@]}; j++)); do
    row="${PAST[j]#*	}"; dir="${row%%	*}"; row="${row#*	}"; last="${row%%	*}"; title="${row#*	}"
    # Without its id an open chat is known by its folder and title.
    for ((i = 0; i < OP_N; i++)); do
      [ -z "${OP_CHAT[i]}" ] && [ "${OP_TITLE[i]}" = "$title" ] && [ "${OP_DIR[i]%/}" = "$dir" ] && continue 2
    done
    lines="${lines}1	$last	past	$j"$'\n'
  done
  [ -n "$lines" ] || { RC_SHOWN=0; return 0; }
  now="$(date +%s)"
  while IFS='	' read -r n last what i; do
    if [ "$what" = open ]; then
      dir="${OP_DIR[i]}"; id="${OP_CHAT[i]}"
      RC_KEY+=("open ${OP_ID[i]}"); RC_STATE+=("${OP_STATE[i]}")
      project_label "$dir"; RC_PROJ+=("$REPLY")
      open_title "$i"; RC_DESC+=("${REPLY:-${RC_PROJ[RC_N]}}")
    else
      row="${PAST[i]}"; id="${row%%	*}"; row="${row#*	}"; dir="${row%%	*}"
      RC_KEY+=("past $id"); RC_STATE+=(closed); RC_DESC+=("${row##*	}")
      project_label "$dir"; RC_PROJ+=("$REPLY")
    fi
    case "${RC_STATE[RC_N]}" in
      working) REPLY=Now ;;
      waiting) REPLY="Now $MARK_DOT waiting on you" ;;
      *) last_active "$last" "$now" ;;
    esac
    RC_WHEN+=("$REPLY"); RC_CHAT+=("$id"); RC_DIR+=("$dir"); RC_LAST+=("$last")
    RC_N=$((RC_N + 1))
  done <<EOF
$(printf '%s' "$lines" | LC_ALL=C sort -t '	' -k1,1n -k2,2nr -k3,3 -k4,4n)
EOF
  [ "$RC_SHOWN" -le "$RC_N" ] || RC_SHOWN=$RC_N
}
# open_title <n>: REPLY = what open chat n is about: the title of its terminal, or, when that says
# nothing (none, or only the agent's name), its title in the session store; empty without either.
open_title() {
  local t="${OP_TITLE[$1]}" agent="${OP_AGENT[$1]}" mode="" f
  case "$t" in
    ''|"$agent"|'Claude Code'|Claude|claude|Codex|codex) ;;
    *) REPLY="$t"; return 0 ;;
  esac
  REPLY=""; [ -n "${OP_CHAT[$1]}" ] || return 0
  [ "$agent" != "$AGENT" ] || mode="$MODE"
  [ -n "$(session_list_kind "$agent" "$mode")" ] || return 0
  for f in "$(sessions_dir "$agent" "$mode")"/*/"${OP_CHAT[$1]}.jsonl"; do
    [ -f "$f" ] && read_session "$f" "$(wc -c < "$f")" && [ "$RS_USER" = 1 ] || continue
    [ "$RS_TITLE" = "(untitled)" ] || REPLY="$RS_TITLE"
    [ "$RS_TITLE" != "(untitled)" ] || REPLY=""
    return 0
  done
  REPLY=""
}

# fit <text> <width>: REPLY = the text in exactly that many characters: cut, or spaces after it.
fit() {
  local pad
  if [ "${#1}" -gt "$2" ]; then
    REPLY="${1:0:$(($2 > ${#MARK_MORE} ? $2 - ${#MARK_MORE} : 0))}$MARK_MORE"
  else printf -v pad '%*s' "$(($2 - ${#1}))" ""; REPLY="$1$pad"; fi
}

# recent_section <selected, or -1> <rows that fit> <index>...: adds Recent chats to its caller's
# rows: the RC_* rows with these indexes, scrolled by its caller's offset so that the selected one
# shows, then `All chats` when its caller's all is 1 (selected when the number is that of the row
# after the last chat); nothing when there is neither. The `>` of the selected row stands before
# its mark, so that marks and texts stay in line.
ALL_CHATS_LABEL="All chats"
recent_section() {
  local run="$1" vis="$2" n i=0 k w pw=7 dw mark on off text
  shift 2; n=$#
  [ $((n + all)) -gt 0 ] || return 0
  [ "$run" -ge $((offset + vis)) ] && [ "$run" -lt "$n" ] && offset=$((run - vis + 1))
  [ "$run" -ge 0 ] && [ "$run" -lt "$offset" ] && offset=$run
  [ $((offset + vis)) -gt "$n" ] && offset=$((n > vis ? n - vis : 0))
  # The columns: 3 for the mark, the description, the project (7 to 16), and 20 for the time, two
  # spaces between them. On a narrow terminal the project goes first.
  w=$((TTY_W - 1 - 3 - 2 - 20))
  for k in "$@"; do [ "${#RC_PROJ[k]}" -le "$pw" ] || pw=${#RC_PROJ[k]}; done
  [ "$pw" -le 16 ] || pw=16
  dw=$((w - pw - 2)); [ "$dw" -ge 20 ] || { pw=0; dw=$w; }
  [ "$dw" -ge 12 ] || dw=12
  [ "$dw" -le 60 ] || dw=60
  fit "Recent chats" $((dw + 2)); text=" $REPLY  "
  [ "$pw" = 0 ] || { fit Project "$pw"; text="$text$REPLY  "; }
  styled "$SGR_CHATS_HEAD" "${text}Last active"; rows+=("$REPLY")
  for k in "$@"; do
    if [ "$i" -ge "$offset" ] && [ "$i" -lt $((offset + vis)) ]; then
      case "${RC_STATE[k]}" in
        working) mark="$MARK_WORKING"; on=32; off=39 ;;
        waiting) mark="$MARK_WAITING"; on=33; off=39 ;;
        idle) mark="$MARK_IDLE"; on=2; off=22 ;;
        *) mark=" "; on="" ;;
      esac
      [ "$MENU_COLOR" = 0 ] || [ -z "$on" ] || mark=$'\033['"${on}m$mark"$'\033['"${off}m"
      fit "${RC_DESC[k]}" "$dw"; text="$mark $REPLY  "
      [ "$pw" = 0 ] || { fit "${RC_PROJ[k]}" "$pw"; text="$text$REPLY  "; }
      recent_row "$((i == run))" "$text${RC_WHEN[k]}"
    fi
    i=$((i + 1))
  done
  [ "$n" -gt "$vis" ] && recent_row 0 "  $((n - vis)) more, Up/Down scrolls"
  [ "$all" = 0 ] || recent_row "$((run == n))" "  $ALL_CHATS_LABEL$MARK_MORE"
  rows+=("")
}
recent_row() { # recent_row <1 when selected> <mark, space, text>: as add_row, for this section
  if [ "$1" = 1 ]; then styled 7 ">$2"; rows+=("$REPLY"); else rows+=(" $2"); fi
}

# root_problem: why there are no projects to list; nothing when the projects root is there.
root_problem() {
  if [ -z "$ROOT" ]; then printf 'no projects root - set projects_root in %s\n' "$CONFIG"
  elif [ ! -d "$ROOT" ]; then printf 'projects root %s not found - set projects_root in %s\n' "$ROOT" "$CONFIG"; fi
}

# home_menu: the home screen. Sets PICK to the entry picked, `chat` with PICK_CHAT for a
# running chat, or '' on Esc. With running chats their list comes first and its top row is
# selected (run, -1 when an entry is); it is read again every two seconds without a key.
home_menu() {
  local sel=0 i n text note note_p keys=() labels=() notes=() rows line run=-1 offset=0 nrun=0 vis=0 cur poll=""
  note_p="$(root_problem)"
  [ -n "$note_p" ] || note_p="pick a project, fresh session there (Tab there: resume)"
  while IFS= read -r line; do
    keys+=("${line%%	*}")
    case "${line%%	*}" in
      root) labels+=("Projects root"); notes+=("fresh session in $ROOT") ;;
      home) labels+=("Home"); notes+=("fresh session in ${line#*	}") ;;
      project) labels+=("Project..."); notes+=("$note_p") ;;
      resume)
        labels+=("Resume"); notes+=("${line#*	}") ;;
    esac
  done <<EOF
$(home_entries)
EOF
  n=${#keys[@]}
  if [ "$HAVE_TMUX" = 1 ]; then
    poll=2; load_running; nrun=${#RUN_IDS[@]}
    [ "$nrun" -gt 0 ] && run=0
    vis=$((TTY_H - n - 8)); [ "$vis" -lt 3 ] && vis=3
  fi
  while :; do
    rows=(" $AGENT" "")
    running_section "$run" "$vis" ${RUN_ROWS[@]+"${RUN_ROWS[@]}"}
    for ((i = 0; i < n; i++)); do
      note="${notes[$i]}"
      if [ "${keys[$i]}" = resume ]; then
        # Follows the mode's session list.
        if [ -n "$SESSION_KIND" ]; then note="past $AGENT chats from every folder, newest first"
        else note="the $AGENT resume list in ${notes[$i]}"; fi
      fi
      text="$(printf '%-14s %s' "${labels[$i]}" "$note")"
      if [ "$i" = "$sel" ] && [ "$run" -lt 0 ]; then rows+=(" > $text"); else rows+=("   $text"); fi
    done
    rows+=("" " Up/Down move   Enter select   ${MODE_KEY_HOME}Esc cancel")
    with_mode_row "M: next mode" "${rows[@]}"
    draw "${ROWS[@]}"
    read_key "$poll"
    case "$KEY" in
      up)
        if [ "$run" -gt 0 ]; then run=$((run - 1))
        elif [ "$run" = 0 ]; then :
        elif [ "$sel" -gt 0 ]; then sel=$((sel - 1))
        else run=$((nrun - 1)); fi ;;
      down)
        if [ "$run" -ge 0 ]; then
          run=$((run + 1)); [ "$run" -lt "$nrun" ] || { run=-1; sel=0; }
        elif [ "$sel" -lt $((n - 1)) ]; then sel=$((sel + 1)); fi ;;
      refresh)
        # The selection stays on its chat; when that one is gone, on the row in its place.
        cur=""; [ "$run" -ge 0 ] && cur="${RUN_IDS[$run]}"
        load_running
        [ "${#RUN_IDS[@]}" = "$nrun" ] || clear_region
        nrun=${#RUN_IDS[@]}
        [ "$run" -lt "$nrun" ] || run=$((nrun - 1))
        for ((i = 0; i < nrun; i++)); do [ "${RUN_IDS[$i]}" = "$cur" ] && run=$i; done ;;
      char:m|char:M) step_mode ;;
      esc) clear_region; PICK=""; return ;;
      enter)
        clear_region
        if [ "$run" -ge 0 ]; then PICK=chat; PICK_CHAT="${RUN_IDS[$run]}"; else PICK="${keys[$sel]}"; fi
        return ;;
    esac
  done
}

# has_new_project <agent> [<mode>]: exit 0 when the pinned `+ new project` row applies (the
# block, or the mode, has a new_project line and the projects root exists).
has_new_project() {
  local root
  root="$(projects_root)"
  [ -n "$root" ] && [ -d "$root" ] && agent_command "$1" new_project "${2:-}" > /dev/null
}
NEW_PROJECT_LABEL="+ new project"

# load_projects [<home folder>]: the project rows, for the project view and the projects layout's
# list: sets its caller's names, paths and texts (each row as shown). A project that is the home
# folder given is left out of them: HOME_TEXT is its row, marked as the default, else empty.
HOME_TEXT=""
load_projects() {
  local line name path rest text rows first="" mixed=0 seen=0
  names=(); paths=(); texts=(); HOME_TEXT=""
  # The scope column is drawn only when the projects name two or more scopes: a column that
  # says the same thing on every row that has one tells nothing.
  rows="$(list_projects "$ROOT")"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    rest="${line#*	}"; rest="${rest#*	}"; rest="${rest%%	*}"
    [ -n "$rest" ] || continue
    if [ "$seen" = 0 ]; then first="$rest"; seen=1
    elif [ "$rest" != "$first" ]; then mixed=1; break; fi
  done <<EOF
$rows
EOF
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    name="${line%%	*}"; rest="${line#*	}"
    path="${rest%%	*}"; rest="${rest#*	}"
    [ "$path" != "${1:-}" ] || name="$name (default)"
    if [ "$mixed" = 1 ]; then printf -v text '%-24s %-10s %s' "$name" "${rest%%	*}" "${rest#*	}"
    else printf -v text '%-24s %s' "$name" "${rest#*	}"; fi
    if [ "$path" = "${1:-}" ]; then HOME_TEXT="$text"; continue; fi
    names+=("$name"); paths+=("$path"); texts+=("$text")
  done <<EOF
$rows
EOF
}

# match_names <filter> <name>...: VIEW = the indexes of the names that hold the filter's text,
# all of them for an empty filter. Case is ignored: the screens that filter set nocasematch.
VIEW=()
match_names() {
  local filter="$1" i=0 name
  shift; VIEW=()
  for name in "$@"; do
    if [ -z "$filter" ] || [[ "$name" == *"$filter"* ]]; then VIEW+=("$i"); fi
    i=$((i + 1))
  done
}

# home_list: the home screen with `layout: projects`: the status lines, then one list with one
# filter: the recent chats and `All chats`, the menu's home folder, the `+ new project` row and
# every other project. The home folder is the first row under the Projects header when it is a
# project, and
# has a row above that header when it is not. Sets PICK as home_menu does: `folder` with PICK_DIR
# for the home folder or a project, `chat` with PICK_CHAT for an open chat, `past` with PICK_CHAT
# (its id) and PICK_DIR for a closed one, `resume` for `All chats`, `new_project`, or '' on Esc.
# LIST_FILTER and LIST_DIR (the folder last opened, or `all` for `All chats`) bring the list back
# as it was when the user comes back from that screen.
LIST_FILTER=""; LIST_DIR=""; PICK_DIR=""
# reload_recent <item>: reads the recent chats again; REPLY = the same item after it: a chat by its
# key, else by its chat id; `chat gone` for one no longer there.
reload_recent() {
  local item="$1" key="" chat="" i
  case "$item" in chat*) key="${RC_KEY[${item#chat }]}"; chat="${RC_CHAT[${item#chat }]}" ;; esac
  load_recent
  REPLY="$item"; [ -n "$key" ] || return 0
  REPLY="chat gone"
  for ((i = 0; i < RC_N; i++)); do
    if [ "${RC_KEY[i]}" = "$key" ]; then REPLY="chat $i"; return 0; fi
    if [ -n "$chat" ] && [ "${RC_CHAT[i]}" = "$chat" ]; then REPLY="chat $i"; fi
  done
}
home_list() {
  local names=() paths=() texts=() items=() chats=() rows filter="$LIST_FILTER" want="" sel=0 typed=0
  local offset=0 below=0 tall=0 nchat first np room vis prows i r cur problem poll="" home_names=Home
  local home_in=0 nstatus all rc_names
  problem="$(root_problem)"; load_projects "$MENU_HOME"
  if [ -n "$HOME_TEXT" ]; then
    # The home folder is a project, found by its name as any other.
    home_in=1; home_names="${MENU_HOME##*/}"
  else
    # The filter finds the Home row by its label and, with home_folder set, by that folder's name.
    [ "$MENU_HOME" = "$HOME" ] || home_names="Home ${MENU_HOME##*/}"
    printf -v HOME_TEXT '%-24s chats in %s' "Home (default)" "$MENU_HOME"
  fi
  [ "$HAVE_TMUX" = 0 ] || poll=2
  load_recent
  if [ "$LIST_DIR" = all ]; then want=all
  elif [ -n "$LIST_DIR" ]; then
    want=home
    for ((i = 0; i < ${#paths[@]}; i++)); do [ "${paths[$i]}" = "$LIST_DIR" ] && want="project $i"; done
  fi
  shopt -s nocasematch
  while :; do
    # The rows the filter leaves, in order: `chat <n>`, `all`, `home`, `new_project` (never
    # filtered out), `project <n>`. A filter looks at every chat that was read, so an open one
    # past the size rule is found too.
    items=(); chats=(); all=0; rc_names=()
    for ((i = 0; i < RC_N; i++)); do
      [ -z "$filter" ] && [ "$i" -ge "$RC_SHOWN" ] && break
      cur="${RC_KEY[i]}"; r=""
      # An open chat is found by its session's name too.
      case "$cur" in open*) for ((np = 0; np < OP_N; np++)); do [ "${OP_ID[np]}" != "${cur#open }" ] || r="${OP_NAME[np]}"; done ;; esac
      rc_names+=("${RC_DESC[i]} ${RC_PROJ[i]} $r")
    done
    match_names "$filter" ${rc_names[@]+"${rc_names[@]}"}
    for i in ${VIEW[@]+"${VIEW[@]}"}; do items+=("chat $i"); chats+=("$i"); done
    nchat=${#items[@]}
    if [ "$RC_SHOWN" -gt 0 ]; then
      match_names "$filter" "$ALL_CHATS_LABEL"; all=${#VIEW[@]}
      [ "$all" = 0 ] || items+=(all)
    fi
    # What the other lines leave goes to the projects; the recent chats get up to half of it,
    # more when the projects need less, and at least their usual number while three projects show.
    room=$((TTY_H - 6 - HAS_NP - (MODE_COUNT > 0 ? 1 : 0))); vis=0
    # No status on a terminal too short for it and at least a row of everything else.
    nstatus=${#STATUS_ROWS[@]}
    [ $((room - nstatus)) -ge 9 ] || nstatus=0
    [ "$nstatus" = 0 ] || room=$((room - nstatus - 2))
    match_names "$filter" "$home_names"
    [ "${#VIEW[@]}" -gt 0 ] && { items+=(home); room=$((room - 2 + home_in)); }
    if [ $((nchat + all)) -gt 0 ]; then
      room=$((room - 2 - all)); vis=$((room / 2))
      [ $((room - ${#names[@]})) -gt "$vis" ] && vis=$((room - ${#names[@]}))
      r=$((RECENT_MAX < room - 3 ? RECENT_MAX : room - 3)); [ "$r" -gt "$vis" ] && vis=$r
      # A line of its own says how many are out of sight.
      [ "$nchat" -gt "$vis" ] && { room=$((room - 1)); vis=$((vis - 1)); }
      [ "$vis" -gt "$nchat" ] && vis=$nchat
      [ "$vis" -lt 1 ] && [ "$nchat" -gt 0 ] && vis=1
      room=$((room - vis))
    fi
    prows=${#names[@]}
    [ "$prows" -gt "$room" ] && prows=$((room > 1 ? room : 1))
    [ "$HAS_NP" = 1 ] && items+=(new_project)
    first=${#items[@]}
    match_names "$filter" ${names[@]+"${names[@]}"}
    for i in ${VIEW[@]+"${VIEW[@]}"}; do items+=("project $i"); done
    np=$((${#items[@]} - first))
    if [ "$typed" = 1 ]; then
      # The first row found, an open chat before a folder and a folder before a closed chat: a
      # project's name also finds its past chats, and still opens the project. `All chats` and
      # `+ new project` only when there is no other.
      typed=0; sel=0; below=0; offset=0; cur=9
      for ((i = 0; i < ${#items[@]}; i++)); do
        case "${items[i]}" in
          chat*) r=2; case "${RC_KEY[${items[i]#chat }]}" in open*) r=0 ;; esac ;;
          home|project*) r=1 ;;
          all) r=3 ;;
          *) r=4 ;;
        esac
        [ "$r" -ge "$cur" ] || { cur=$r; sel=$i; }
      done
    elif [ -n "$want" ]; then
      r=0
      for ((i = 0; i < ${#items[@]}; i++)); do [ "${items[$i]}" = "$want" ] && { sel=$i; r=1; }; done
      # A chat that is gone: the one in its place, or the last one.
      case "$want" in chat*) [ "$r" = 1 ] || [ "$sel" -lt "$nchat" ] || sel=$((nchat > 0 ? nchat - 1 : 0)) ;; esac
    fi
    want=""
    [ "$sel" -lt "${#items[@]}" ] || sel=$((${#items[@]} > 0 ? ${#items[@]} - 1 : 0))
    r=$((sel - first))
    [ "$r" -ge $((below + prows)) ] && below=$((r - prows + 1))
    [ "$r" -lt "$below" ] && below=$((r > 0 ? r : 0))
    rows=(" $AGENT" "")
    if [ "$nstatus" -gt 0 ]; then
      styled "$SGR_STATUS_HEAD" " Status"; rows+=("$REPLY")
      for cur in "${STATUS_ROWS[@]}"; do add_row 0 "" "$cur"; done
      rows+=("")
    fi
    recent_section "$((sel < nchat + all ? sel : -1))" "$vis" ${chats[@]+"${chats[@]}"}
    i=$((nchat + all)); styled "$SGR_PROJECTS_HEAD" " Projects"; cur="$REPLY"
    [ "$home_in" = 0 ] || rows+=("$cur")
    if [ "${items[$i]:-}" = home ]; then
      add_row "$((i == sel))" "$SGR_HOME" "$HOME_TEXT"; i=$((i + 1))
      [ "$home_in" = 1 ] || rows+=("")
    fi
    [ "$home_in" = 1 ] || rows+=("$cur")
    [ "$HAS_NP" = 0 ] || add_row "$((i == sel))" "" "$NEW_PROJECT_LABEL"
    for ((r = below; r < below + prows; r++)); do
      if [ "$r" -ge "$np" ]; then rows+=(""); continue; fi
      i="${items[$((first + r))]#project }"; add_row "$((first + r == sel))" "" "${texts[$i]}"
    done
    if [ "${#names[@]}" -eq 0 ] && [ "$home_in" = 0 ]; then rows+=("   ${problem:-no projects in $ROOT}")
    elif [ $((np - below - prows)) -gt 0 ]; then rows+=("   ... $((np - below - prows)) more")
    elif [ $((${#items[@]} - HAS_NP)) -eq 0 ]; then rows+=("   no match")
    else rows+=(""); fi
    # The filter line stays where it is while typing takes rows away.
    while [ "${#rows[@]}" -lt "$tall" ]; do rows+=(""); done
    tall=${#rows[@]}
    rows+=(" filter: ${filter}_" " type to filter   Up/Down move   ${MODE_KEY_PICK}Enter select   Esc cancel")
    with_mode_row "Shift+M: next mode" "${rows[@]}"
    draw "${ROWS[@]}"
    read_key "$poll"
    cur="${items[$sel]:-}"
    case "$KEY" in
      up) [ "$sel" -gt 0 ] && sel=$((sel - 1)) ;;
      down) [ "$sel" -lt $((${#items[@]} - 1)) ] && sel=$((sel + 1)) ;;
      refresh)
        # The selection stays on its row, also when that chat has ended and is now a closed one.
        i=$RC_SHOWN; reload_recent "$cur"; want="$REPLY"
        [ "$RC_SHOWN" = "$i" ] || { clear_region; tall=0; } ;;
      backspace) [ -n "$filter" ] && { filter="${filter%?}"; typed=1; } ;;
      esc) shopt -u nocasematch; clear_region; PICK=""; return ;;
      enter)
        [ -n "$cur" ] || continue
        shopt -u nocasematch; clear_region
        case "$cur" in
          chat*)
            i="${cur#chat }"; r="${RC_KEY[i]}"
            PICK="${r%% *}"; PICK_CHAT="${r#* }"; PICK_DIR="${RC_DIR[i]}"
            [ "$PICK" = past ] || PICK=chat
            return ;;
          all) PICK=resume; LIST_FILTER="$filter"; LIST_DIR=all; return ;;
          new_project) PICK=new_project; return ;;
          home) PICK_DIR="$MENU_HOME" ;;
          *) PICK_DIR="${paths[${cur#project }]}" ;;
        esac
        PICK=folder; LIST_FILTER="$filter"; LIST_DIR="$PICK_DIR"; return ;;
      char:*)
        # Shift+M cycles the mode, as in the project view (a lower-case m is filter text).
        if [ "$KEY" = char:M ] && [ "$MODE_COUNT" -gt 1 ]; then
          # Each mode has its own session list.
          step_mode; reload_recent "$cur"; want="$REPLY"
        else filter="$filter${KEY#char:}"; typed=1; fi ;;
    esac
  done
}

# project_picker [<chat title>]: sets CHOICE_DIR and CHOICE_MODE (new_project for the pinned
# row), or CHOICE_DIR="" on Esc. With a chat title it only picks a folder to reopen that
# chat in: no Tab toggle and no pinned row.
project_picker() {
  local pick_for="${1:-}" names=() paths=() texts=()
  load_projects
  local filter="" mode=new sel=0 offset=0 nrows i r view=() rows head hint more text
  local pin=0 on_pin=0 prows
  [ -n "$pick_for" ] && mode=pick
  nrows=$((TTY_H - 8)); [ "$nrows" -gt 12 ] && nrows=12; [ "$nrows" -lt 3 ] && nrows=3
  shopt -s nocasematch
  while :; do
    match_names "$filter" ${names[@]+"${names[@]}"}; view=(${VIEW[@]+"${VIEW[@]}"})
    pin=0; [ "$HAS_NP" = 1 ] && [ "$mode" = new ] && pin=1
    if [ "$pin" = 0 ]; then on_pin=0; elif [ "${#view[@]}" -eq 0 ]; then on_pin=1; fi
    prows=$((nrows - pin))
    [ "$sel" -ge "${#view[@]}" ] && sel=$(( ${#view[@]} > 0 ? ${#view[@]} - 1 : 0 ))
    [ "$sel" -lt "$offset" ] && offset=$sel
    [ "$sel" -ge $((offset + prows)) ] && offset=$((sel - prows + 1))
    if [ "$mode" = pick ]; then head=" $AGENT  -  REOPEN in a folder: "; hint="$pick_for"
    elif [ "$mode" = resume ]; then head=" $AGENT  -  RESUME a session"; hint="(Tab: switch to new)"
    else head=" $AGENT  -  NEW session"; hint="(Tab: switch to resume)"; fi
    rows=("$(printf '%-34s%s' "$head" "$hint")" "")
    if [ "$pin" = 1 ]; then
      if [ "$on_pin" = 1 ]; then rows+=(" > $NEW_PROJECT_LABEL"); else rows+=("   $NEW_PROJECT_LABEL"); fi
    fi
    for ((r = 0; r < prows; r++)); do
      i=$((offset + r))
      if [ "$i" -lt "${#view[@]}" ]; then
        text="${texts[${view[$i]}]}"
        if [ "$i" = "$sel" ] && [ "$on_pin" = 0 ]; then rows+=(" > $text"); else rows+=("   $text"); fi
      else
        rows+=("")
      fi
    done
    more=$(( ${#view[@]} - offset - prows ))
    if [ "$more" -gt 0 ]; then rows+=("   ... $more more")
    elif [ "${#view[@]}" -eq 0 ]; then rows+=("   no match")
    else rows+=(""); fi
    if [ "$mode" = pick ]; then
      rows+=(" filter: ${filter}_" " type to filter   Up/Down move   Enter reopen the chat here   Esc back to the chats")
      with_mode_row "a chat reopens in the mode it was listed in" "${rows[@]}"
    else
      rows+=(" filter: ${filter}_" " type to filter   Up/Down move   Tab new/resume   ${MODE_KEY_PICK}Enter select   Esc back")
      with_mode_row "Shift+M: next mode" "${rows[@]}"
    fi
    draw "${ROWS[@]}"
    read_key
    case "$KEY" in
      up)
        if [ "$on_pin" = 1 ]; then :
        elif [ "$sel" -gt 0 ]; then sel=$((sel - 1))
        elif [ "$pin" = 1 ]; then on_pin=1; fi ;;
      down)
        if [ "$on_pin" = 1 ]; then [ "${#view[@]}" -gt 0 ] && { on_pin=0; sel=0; }
        elif [ "$sel" -lt $(( ${#view[@]} - 1 )) ]; then sel=$((sel + 1)); fi ;;
      tab) if [ "$mode" = new ]; then mode=resume; elif [ "$mode" = resume ]; then mode=new; fi ;;
      backspace) [ -n "$filter" ] && { filter="${filter%?}"; sel=0; on_pin=0; } ;;
      esc) shopt -u nocasematch; clear_region; CHOICE_DIR=""; return ;;
      enter)
        if [ "$on_pin" = 1 ]; then
          shopt -u nocasematch; clear_region
          CHOICE_DIR="$ROOT"; CHOICE_MODE=new_project; return
        elif [ "${#view[@]}" -gt 0 ]; then
          shopt -u nocasematch; clear_region
          CHOICE_DIR="${paths[${view[$sel]}]}"; CHOICE_MODE="$mode"; return
        fi ;;
      char:*)
        # Shift+M cycles the mode (a lower-case m is filter text); not while picking a folder.
        if [ "$KEY" = char:M ] && [ "$mode" != pick ] && [ "$MODE_COUNT" -gt 1 ]; then step_mode
        else filter="$filter${KEY#char:}"; sel=0; on_pin=0; fi ;;
    esac
  done
}

# load_sessions: SESSIONS from the selected mode's store, only SESSION_DIR's chats when that is
# set (read again only after a change of mode or folder).
LOADED_MODE="-"; SESSION_DIR=""
load_sessions() {
  local s
  [ "$LOADED_MODE" = "$MODE	$SESSION_DIR" ] && return 0
  SESSIONS=()
  if [ -n "$SESSION_KIND" ]; then
    while IFS= read -r s; do [ -n "$s" ] && SESSIONS+=("$s"); done <<EOF
$(list_sessions 40 "$(sessions_dir "$AGENT" "$MODE")" "$SESSION_DIR")
EOF
  fi
  LOADED_MODE="$MODE	$SESSION_DIR"
}

# session_picker: the session list (SESSIONS, list_sessions rows). Sets SESSION_IDX (an
# index into SESSIONS) and SESSION_OTHER (1: Tab, pick another folder), or SESSION_IDX=""
# on Esc; SESSION_RELOAD=1 when Shift+M changed the mode (the caller reloads and reopens).
# Filters on title and folder. A chat in OPEN_IDS (still running in another tab; newline
# separated, newline first and last) is marked "(open)"; the list starts on the newest chat
# that is not, and Enter or Tab on an open one asks first: only y goes on. With `host: tmux` Enter
# goes to the open chat itself instead: SESSION_ENTER is then its tmux session (OPEN_CHATS).
# With SESSION_DIR set (`layout: projects`) it is that folder's screen: `New chat` is pinned
# above the folder's chats and selected first, and in a mode without a session list a pinned
# `Resume` stands in for them. SESSION_IDX is then also `new` or `resume`.
OPEN_IDS=$'\n'; SESSION_ENTER=""
session_picker() {
  SESSION_RELOAD=0; SESSION_ENTER=""
  local ids=() cwds=() branches=() ages=() titles=() folders=() opens=() line rest now
  local pinned=() pin=0 on_pin=-1 head real=""
  now="$(date +%s)"
  if [ -n "$SESSION_DIR" ]; then
    real="$(real_folder "$SESSION_DIR")"
    pinned=("New chat"); [ -n "$SESSION_KIND" ] || pinned+=("Resume")
    pin=${#pinned[@]}; on_pin=0
    head="${SESSION_DIR##*/}"; [ "$SESSION_DIR" != "$MENU_HOME" ] || head="Home (default)"
    head="$(printf '%-34s%s' " $AGENT  -  $head" "  $SESSION_DIR")"
  else head="$(printf '%-44s%s' " $AGENT  -  RESUME a chat from any folder" "(Tab: reopen in another folder)")"; fi
  for line in "${SESSIONS[@]}"; do
    ids+=("${line%%	*}"); rest="${line#*	}"
    cwds+=("${rest%%	*}"); rest="${rest#*	}"
    branches+=("${rest%%	*}"); rest="${rest#*	}"
    ages+=("$(format_age $((now - ${rest%%	*})))"); titles+=("${rest#*	}")
    if [ "$pin" -gt 0 ]; then REPLY=""; folder_part "${cwds[${#cwds[@]} - 1]}" "$SESSION_DIR" "$real"; folders+=("$REPLY")
    else folders+=("$(session_folder "${cwds[${#cwds[@]} - 1]}" "$ROOT")"); fi
    case "$OPEN_IDS" in *$'\n'"${line%%	*}"$'\n'*) opens+=(1) ;; *) opens+=(0) ;; esac
  done
  local filter="" sel=0 offset=0 nrows i r j view=() rows more text title asking="" where=" in another tab"
  [ "$MENU_HOST" = warp ] || where=""
  # After a tab is closed by accident the newest chat not open is the one just closed, so
  # Enter alone brings it back.
  [ "$pin" -gt 0 ] || for ((i = 0; i < ${#ids[@]}; i++)); do [ "${opens[$i]}" = 0 ] && { sel=$i; break; }; done
  nrows=$((TTY_H - 8)); [ "$nrows" -gt 15 ] && nrows=15; [ "$nrows" -lt 3 ] && nrows=3
  nrows=$((nrows - pin))
  shopt -s nocasematch
  while :; do
    view=()
    for ((i = 0; i < ${#ids[@]}; i++)); do
      if [ -z "$filter" ] || [[ "${titles[$i]}" == *"$filter"* ]] || [[ "${folders[$i]}" == *"$filter"* ]]; then view+=("$i"); fi
    done
    [ "$sel" -ge "${#view[@]}" ] && sel=$(( ${#view[@]} > 0 ? ${#view[@]} - 1 : 0 ))
    [ "$sel" -lt "$offset" ] && offset=$sel
    [ "$sel" -ge $((offset + nrows)) ] && offset=$((sel - nrows + 1))
    [ "$pin" -gt 0 ] && [ "$on_pin" -lt 0 ] && [ "${#view[@]}" -eq 0 ] && on_pin=0
    rows=("$head" "")
    for ((i = 0; i < pin; i++)); do
      if [ "$i" = "$on_pin" ]; then rows+=(" > ${pinned[$i]}"); else rows+=("   ${pinned[$i]}"); fi
    done
    for ((r = 0; r < nrows; r++)); do
      i=$((offset + r))
      if [ "$i" -lt "${#view[@]}" ]; then
        j="${view[$i]}"
        title="${titles[$j]}"; [ "${opens[$j]}" = 1 ] && title="(open) $title"
        if [ "$pin" -gt 0 ]; then text="$(printf '%-50s %4s  %s%s' "$title" "${ages[$j]}" "${folders[$j]:+in ${folders[$j]}  }" "${branches[$j]}")"
        else text="$(printf '%-50s %-24s %4s  %s' "$title" "${folders[$j]}" "${ages[$j]}" "${branches[$j]}")"; fi
        if [ "$i" = "$sel" ] && [ "$on_pin" -lt 0 ]; then rows+=(" > $text"); else rows+=("   $text"); fi
      else
        rows+=("")
      fi
    done
    more=$(( ${#view[@]} - offset - nrows ))
    if [ "$more" -gt 0 ]; then rows+=("   ... $more more")
    elif [ "$pin" -gt 1 ]; then rows+=("")
    elif [ "${#ids[@]}" -eq 0 ] && [ "$pin" = 1 ]; then rows+=("   no past chats here")
    elif [ "${#ids[@]}" -eq 0 ]; then rows+=("   no chats in this mode's store")
    elif [ "${#view[@]}" -eq 0 ]; then rows+=("   no match")
    else rows+=(""); fi
    if [ -n "$asking" ]; then rows+=(" filter: ${filter}_" " this chat is open${where}:   y open a second copy here   any other key back")
    elif [ "$pin" -gt 1 ]; then rows+=("" " Up/Down move   Enter select   ${MODE_KEY_PICK}Esc back")
    elif [ "$pin" = 1 ]; then rows+=(" filter: ${filter}_" " type to filter   Up/Down move   Enter select   Tab another folder   ${MODE_KEY_PICK}Esc back")
    else rows+=(" filter: ${filter}_" " type to filter   Up/Down move   Enter reopen in its folder   Tab another folder   ${MODE_KEY_PICK}Esc back"); fi
    with_mode_row "Shift+M: next mode" "${rows[@]}"
    draw "${ROWS[@]}"
    read_key
    # A second copy of a running chat would write to the same transcript: y opens it anyway (a
    # Warp tab cannot be focused from here), any other key goes back.
    if [ -n "$asking" ]; then
      if [ "$KEY" = char:y ] || [ "$KEY" = char:Y ]; then
        shopt -u nocasematch; clear_region
        SESSION_IDX="${view[$sel]}"; SESSION_OTHER=0; [ "$asking" = tab ] && SESSION_OTHER=1
        return
      fi
      asking=""; continue
    fi
    case "$KEY" in
      up)
        if [ "$on_pin" -ge 0 ]; then [ "$on_pin" -gt 0 ] && on_pin=$((on_pin - 1))
        elif [ "$sel" -gt 0 ]; then sel=$((sel - 1))
        else on_pin=$((pin - 1)); fi ;;
      down)
        if [ "$on_pin" -ge 0 ]; then
          if [ "$on_pin" -lt $((pin - 1)) ]; then on_pin=$((on_pin + 1))
          elif [ "${#view[@]}" -gt 0 ]; then on_pin=-1; sel=0; fi
        elif [ "$sel" -lt $(( ${#view[@]} - 1 )) ]; then sel=$((sel + 1)); fi ;;
      backspace)
        [ -n "$filter" ] && { filter="${filter%?}"; sel=0; on_pin=-1; [ -n "$filter" ] || [ "$pin" = 0 ] || on_pin=0; } ;;
      esc) shopt -u nocasematch; clear_region; SESSION_IDX=""; return ;;
      enter|tab)
        if [ "$on_pin" -ge 0 ]; then
          [ "$KEY" = enter ] || continue
          shopt -u nocasematch; clear_region
          SESSION_IDX=new; [ "$on_pin" = 0 ] || SESSION_IDX=resume
          SESSION_OTHER=0; return
        elif [ "${#view[@]}" -gt 0 ]; then
          if [ "${opens[${view[$sel]}]}" = 1 ]; then
            r="${ids[${view[$sel]}]}"
            if [ "$KEY" = tab ] || [ "$MENU_HOST" = warp ]; then asking="$KEY"; continue; fi
            SESSION_ENTER="${OPEN_CHATS#*$'\n'"$r	"}"; SESSION_ENTER="${SESSION_ENTER%%$'\n'*}"
          fi
          shopt -u nocasematch; clear_region
          SESSION_IDX="${view[$sel]}"; SESSION_OTHER=0; [ "$KEY" = tab ] && SESSION_OTHER=1
          return
        fi ;;
      char:*)
        if [ "$KEY" = char:M ] && [ "$MODE_COUNT" -gt 1 ]; then
          step_mode; shopt -u nocasematch; SESSION_IDX=""; SESSION_RELOAD=1; return
        fi
        # Nothing to filter without a session list.
        [ "$pin" -gt 1 ] || { filter="$filter${KEY#char:}"; sel=0; on_pin=-1; } ;;
    esac
  done
}

# shell_quote <s>: one single-quoted word for the evaluating shell.
shell_quote() { local q="'\\''"; printf "'%s'" "${1//\'/$q}"; }

main() {
  # What a chat's tmux session runs (start_chat); not for the command line.
  if [ "${1:-}" = --tmux-chat ]; then tmux_chat "${2:-}" "${3:-}"; return; fi
  # Self-refresh: an installed copy (plugin-source.txt beside it) that finds a newer plugin
  # replaces itself and runs the new copy with the same arguments.
  local self_dir="."
  case "${BASH_SOURCE[0]}" in */*) self_dir="${BASH_SOURCE[0]%/*}" ;; esac
  if [ -z "${AGENT_MENU_REFRESHED:-}" ] && refresh_menu "$self_dir" 2>/dev/null; then
    AGENT_MENU_REFRESHED=1 exec bash "$self_dir/agent-menu.sh" "$@"
  fi
  # The menu's home folder and layout, worked out once below (home_entries works them out itself
  # until then).
  MENU_HOME=""; MENU_LAYOUT=""
  # --mode <name> first: use that mode instead of the remembered one (not saved).
  local mode_arg="" agent_arg=""
  if [ "${1:-}" = --mode ]; then
    [ -n "${2:-}" ] || { echo "usage: agent-menu.sh --mode <name> <agent | --print ... | --sessions ...>" >&2; return 2; }
    mode_arg="$2"; shift 2
  fi
  case "${1:-}" in --print|--sessions|--modes|--list|--recent) agent_arg="${2:-}" ;; -*|'') ;; *) agent_arg="$1" ;; esac
  local am=""
  if [ -n "$agent_arg" ] && cfg_has_block "$agent_arg"; then
    if [ -n "$mode_arg" ]; then
      am="$(resolve_mode "$agent_arg" "$mode_arg")" || {
        local list; list="$(agent_modes "$agent_arg")"; list="${list//$'\n'/, }"
        echo "agent-menu: the '$agent_arg' block has no mode '$mode_arg' (modes: $list)" >&2; return 1; }
    else
      am="$(selected_mode "$agent_arg")"
    fi
  fi
  case "${1:-}" in
    --print)
      [ -n "${2:-}" ] && [ -n "${3:-}" ] || { echo "usage: agent-menu.sh --print <agent> <new|resume|resume_all|new_project>" >&2; return 2; }
      agent_command "$2" "$3" "$am" || { echo "agent-menu: no '$3' line for '$2' in $(menu_dir)/agents.yaml" >&2; return 1; }
      return 0 ;;
    --modes)
      [ -n "${2:-}" ] || { echo "usage: agent-menu.sh --modes <agent>" >&2; return 2; }
      cfg_has_block "$2" || return 0
      local m remembered
      remembered="$(selected_mode "$2")"
      while IFS= read -r m; do
        [ -n "$m" ] || continue
        if [ "$m" = "$remembered" ]; then printf '%s\t*\t%s\n' "$m" "$(sessions_dir "$2" "$m")"
        else printf '%s\t\t%s\n' "$m" "$(sessions_dir "$2" "$m")"; fi
      done <<EOF
$(agent_modes "$2")
EOF
      return 0 ;;
    --list)
      if [ -n "${2:-}" ] && has_new_project "$2" "$am"; then printf '%s\t%s\t\t\n' "$NEW_PROJECT_LABEL" "$(projects_root)"; fi
      list_projects "$(projects_root)"; return 0 ;;
    --entries) home_entries; return 0 ;;
    --running)
      if command -v tmux > /dev/null 2>&1; then running_chats | cut -f2-5; fi
      return 0 ;;
    --recent)
      [ -n "${2:-}" ] || { echo "usage: agent-menu.sh --recent <agent>" >&2; return 2; }
      cfg_has_block "$2" || return 0
      local i n name
      AGENT="$2"; MODE="$am"; SESSION_KIND="$(session_list_kind "$AGENT" "$MODE")"
      MENU_HOST="$(menu_host)"; ROOT="$(projects_root)"; MENU_HOME="$(menu_home)"
      [ "$MENU_HOST" != tmux ] || ! command -v tmux > /dev/null 2>&1 || HAVE_TMUX=1
      [ -z "$ROOT" ] || ROOT_REAL="$(real_folder "$ROOT")"
      RECENT_MAX="$(menu_recent)"; set_marks; load_recent
      for ((i = 0; i < RC_SHOWN; i++)); do
        name="${RC_KEY[i]#* }"
        for ((n = 0; n < OP_N; n++)); do [ "open ${OP_ID[n]}" != "${RC_KEY[i]}" ] || name="${OP_NAME[n]}"; done
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${RC_STATE[i]}" "$name" "${RC_PROJ[i]}" "${RC_LAST[i]}" "${RC_WHEN[i]}" "${RC_DESC[i]}"
      done
      return 0 ;;
    --sessions)
      [ -n "${2:-}" ] || { echo "usage: agent-menu.sh --sessions <agent>" >&2; return 2; }
      cfg_has_block "$2" || return 0
      if [ -n "$(session_list_kind "$2" "$am")" ]; then
        local open_ids
        open_ids=$'\n'"$(open_chat_ids "$(menu_dir)/open-chats")"$'\n'
        list_sessions 40 "$(sessions_dir "$2" "$am")" | while IFS= read -r line; do
          local id="${line%%	*}" rest="${line#*	}" cwd branch title
          cwd="${rest%%	*}"; rest="${rest#*	}"; branch="${rest%%	*}"; rest="${rest#*	}"; title="${rest#*	}"
          case "$open_ids" in *$'\n'"$id"$'\n'*) title="(open) $title" ;; esac
          printf '%s\t%s\t%s\t%s\n' "$id" "$cwd" "$branch" "$title"
        done
      fi
      return 0 ;;
    ''|-*) echo "usage: agent-menu.sh [--mode <name>] <agent> | --print <agent> <kind> | --list [<agent>] | --entries | --running | --recent <agent> | --sessions <agent> | --modes <agent>" >&2; return 2 ;;
  esac
  AGENT="$1"; CONFIG="$(menu_dir)/agents.yaml"
  if [ ! -f "$CONFIG" ]; then echo "agent-menu: no config at $CONFIG - run the agent-menu setup" >&2; return 1; fi
  if ! cfg_has_block "$AGENT"; then echo "agent-menu: $CONFIG has no '$AGENT' block" >&2; return 1; fi
  # Keys come from fd 4 and drawing goes to fd 3, both the terminal; the two
  # AGENT_MENU_TTY_* variables swap in files so tests can script a session.
  exec 3>"${AGENT_MENU_TTY_OUT:-/dev/tty}" 4<"${AGENT_MENU_TTY_IN:-/dev/tty}" || { echo "agent-menu: no terminal" >&2; return 1; }
  # The menu starts on an empty screen, but for the classic one in a Warp tab. Cleared before the
  # config's values are read, so that a message about one of them stays, above the menu.
  if [ "$(menu_host 2>/dev/null)" = tmux ] || [ "$(menu_layout 2>/dev/null)" = projects ]; then clear_screen; fi
  MENU_HOST="$(menu_host)"
  if [ "$MENU_HOST" = tmux ]; then
    MENU_SELF="$(cd "$self_dir" && pwd)/${BASH_SOURCE[0]##*/}"
    # Not for the environment of a tmux server started from here.
    unset AGENT_MENU_REFRESHED
    if command -v tmux > /dev/null 2>&1; then HAVE_TMUX=1
    else echo "agent-menu: tmux is not installed; chats run directly in this terminal until it is" >&2; fi
  fi
  ROOT="$(projects_root)"
  MENU_HOME="$(menu_home)"; MENU_LAYOUT="$(menu_layout)"
  if [ "$MENU_LAYOUT" = projects ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-}" != dumb ]; then MENU_COLOR=1; fi
  if [ "$MENU_LAYOUT" = projects ]; then
    RECENT_MAX="$(menu_recent)"; set_marks
    [ -z "$ROOT" ] || ROOT_REAL="$(real_folder "$ROOT")"
  fi
  AGENT_MODES="$(agent_modes "$AGENT")"
  MODE_COUNT=0; [ -n "$AGENT_MODES" ] && MODE_COUNT="$(printf '%s\n' "$AGENT_MODES" | grep -c .)"
  if [ "$MODE_COUNT" -gt 1 ]; then MODE_KEY_HOME="M mode   "; MODE_KEY_PICK="Shift+M mode   "; fi
  SESSIONS=()
  set_mode "$am"
  tty_size
  # Restore at a fresh Warp start (restore-open.sh): the chats due back after the first open in
  # new tabs, and this tab becomes the first one instead of showing the menu.
  if [ "$MENU_HOST" = warp ] && [ -f "$self_dir/restore-open.sh" ] && . "$self_dir/restore-open.sh" && ro_start_restore "$self_dir"; then
    if [ -n "$RO_MODE" ]; then printf '[%s] %s> %s\n' "$RO_MODE" "$RO_DIR" "$RO_LINE" >&3
    else printf '%s> %s\n' "$RO_DIR" "$RO_LINE" >&3; fi
    printf 'cd -- %s && export AGENT_MENU_ENTRY=%s AGENT_MENU_MODE=%s && %s\nunset AGENT_MENU_ENTRY AGENT_MENU_MODE\n' \
      "$(shell_quote "$RO_DIR")" "$(shell_quote "$RO_ENTRY")" "$(shell_quote "$RO_MODE")" "$RO_LINE"
    return 0
  fi
  # The gone sweep (restore-due.sh): the chats recorded under this Warp whose process is gone
  # (closed with their tab's X, which Codex reports to no hook and Claude Code's end hook may
  # miss) get end_reason `gone`, so the next restore leaves them closed. One `ps` call, and only
  # when a record is due a check.
  if [ "$MENU_HOST" = warp ] && [ -f "$self_dir/restore-due.sh" ] && . "$self_dir/restore-due.sh" 2>/dev/null; then
    rd_menu_sweep > /dev/null 2>&1 || true
  fi
  printf '\033[?25l' >&3
  trap 'printf "\033[?25h" >&3' EXIT
  trap 'clear_region; exit 130' INT
  if [ "$MENU_HOST" = warp ]; then pick_launch; return; fi
  # With `host: tmux` the menu comes back after each chat, until Esc, on an empty screen: tmux
  # leaves a line there for each chat left. Only when a launch failed, or the menu had something
  # to say about it, does what is there stay, above the menu.
  MENU_LEFT=0
  while :; do
    MENU_SAID=0
    pick_launch || MENU_SAID=1
    [ "$MENU_LEFT" = 0 ] || return 0
    REGION=0; LOADED_MODE="-"; sleep 0.3 2>/dev/null; tty_size
    if [ "$MENU_SAID" = 0 ]; then clear_screen; else printf '\r\033[J' >&3; fi
  done
}

# host_chat <folder> <command line>: starts the picked launch in tmux and shows it, or, without
# tmux, runs it in this terminal.
host_chat() {
  if [ "$HAVE_TMUX" = 1 ]; then start_chat "$1" "$2" && enter_chat "$CHAT_ID"
  elif [ -t 0 ]; then run_line "$1" "$2" >&3 2>&3
  else run_line "$1" "$2" <&4 >&3 2>&3; fi
}

# lend_terminal <command...>: runs it with the cursor shown and Ctrl+C left to the chat, which
# would otherwise end the menu too.
lend_terminal() {
  local rc=0
  trap : INT; printf '\033[?25h' >&3
  "$@" || rc=$?
  trap 'clear_region; exit 130' INT; printf '\033[?25l' >&3
  return "$rc"
}

# pick_launch: one round of the menu: the user picks, and the launch is printed for the tab's
# shell or, with `host: tmux`, started here. MENU_LEFT=1 when Esc left the menu.
pick_launch() {
  local dir="" mode="" sid="" s in_home=0
  LIST_FILTER=""; LIST_DIR=""
  [ "$MENU_LAYOUT" != projects ] || load_status
  while :; do
    if [ "$MENU_LAYOUT" = projects ]; then home_list; else home_menu; fi
    case "$PICK" in
      '') MENU_LEFT=1; return 0 ;;
      chat) lend_terminal enter_chat "$PICK_CHAT"; return ;;
      past) sid="$PICK_CHAT"; dir="$PICK_DIR"; mode=resume; break ;;
      root) dir="$ROOT"; mode=new; break ;;
      home) dir="$(home_entries | sed -n 's/^home	//p')"; mode=new; in_home=1; break ;;
      new_project) dir="$ROOT"; mode=new_project; break ;;
      resume|folder)
        # `folder` is a pick in the projects layout's list: the session list of that folder alone.
        SESSION_DIR=""; [ "$PICK" = resume ] || SESSION_DIR="$PICK_DIR"
        if [ -n "$SESSION_KIND$SESSION_DIR" ]; then
          load_sessions
          # The "(open)" marks, read once per Resume: from the record of Warp tabs, or from tmux
          # and the chat_state_command.
          load_open; open_chat_marks
          if [ "${#SESSIONS[@]}" -gt 0 ] || [ -n "$SESSION_DIR" ]; then
            while :; do
              session_picker
              if [ "$SESSION_RELOAD" = 1 ]; then load_sessions; continue; fi
              if [ -n "$SESSION_ENTER" ]; then lend_terminal enter_chat "$SESSION_ENTER"; return; fi
              case "$SESSION_IDX" in
                '') break ;;
                new|resume) mode="$SESSION_IDX"; dir="$SESSION_DIR"; break ;;
              esac
              s="${SESSIONS[$SESSION_IDX]}"
              if [ "$SESSION_OTHER" = 0 ]; then sid="${s%%	*}"; s="${s#*	}"; dir="${s%%	*}"; break; fi
              [ -n "$ROOT" ] && [ -d "$ROOT" ] || continue
              project_picker "${s##*	}"
              if [ -n "$CHOICE_DIR" ]; then sid="${s%%	*}"; dir="$CHOICE_DIR"; break; fi
            done
            [ -n "$sid$mode" ] || continue
            [ -n "$mode" ] || mode=resume
            # A project counts as opened, as in the project view, unless the chat went elsewhere.
            if [ -n "$SESSION_DIR" ]; then
              if [ "$SESSION_DIR" = "$MENU_HOME" ]; then [ "$dir" != "$MENU_HOME" ] || in_home=1
              elif [ "$SESSION_OTHER" = 0 ]; then save_recent "$SESSION_DIR"; fi
            fi
            break
          fi
        fi
        # The projects layout has no such entry: `All chats` runs the line in the home folder.
        dir="$(home_entries | sed -n 's/^resume	//p')"; mode=resume_all
        [ -n "$dir" ] || dir="$MENU_HOME"
        [ "$dir" != "$MENU_HOME" ] || in_home=1
        break ;;
      project)
        [ -n "$ROOT" ] && [ -d "$ROOT" ] || continue
        [ -n "$(list_projects "$ROOT")" ] || [ "$HAS_NP" = 1 ] || continue
        project_picker
        if [ -n "$CHOICE_DIR" ]; then
          dir="$CHOICE_DIR"; mode="$CHOICE_MODE"
          [ "$mode" = new_project ] || save_recent "$dir"
          break
        fi ;;
    esac
  done
  local line
  if ! line="$(agent_command "$AGENT" "$mode" "$MODE")"; then
    echo "agent-menu: the '$AGENT' block in $CONFIG has no '$mode' line" >&2; return 1
  fi
  [ -z "$sid" ] || line="$line $sid"
  # The home folder (home_folder) is created, or found unusable, only now that a chat starts there.
  if [ "$in_home" = 1 ]; then
    s="$dir"; dir="$(ensure_menu_home "$s")"
    [ "$dir" = "$s" ] || MENU_SAID=1
  fi
  if [ -n "$MODE" ]; then printf '[%s] %s> %s\n' "$MODE" "$dir" "$line" >&3
  else printf '%s> %s\n' "$dir" "$line" >&3; fi
  if [ "$MENU_HOST" = tmux ]; then lend_terminal host_chat "$dir" "$line"; return; fi
  # The open-chat record's markers, for the command only: the second line unsets them.
  printf 'cd -- %s && export AGENT_MENU_ENTRY=%s AGENT_MENU_MODE=%s && %s\nunset AGENT_MENU_ENTRY AGENT_MENU_MODE\n' \
    "$(shell_quote "$dir")" "$(shell_quote "$AGENT")" "$(shell_quote "$MODE")" "$line"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
