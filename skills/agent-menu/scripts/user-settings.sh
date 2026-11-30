#!/usr/bin/env bash
# user-settings.sh - the changes the agent-menu setup makes to the user's own settings files
# (macOS, Linux), sourced by setup.sh and by the tests. The Windows twin is user-settings.ps1.
#
# - Warp's settings.toml gets `restore_session = false` under [general], so Warp's own
#   session restore does not reopen windows and tabs next to the agent menu's restore
#   (update_warp_restore, built on warp_restore_off).
# - Each harness listed by record_hook_targets gets the open-chat record's SessionStart and
#   SessionEnd hooks in its own settings file (update_record_hooks, built on
#   json_add_hook_group). A hook counts as present when any string in that event's list
#   holds the script path, compared without regard to slash direction or case.
#
# Both edits are splices done in awk (no python or jq): the rest of the file is kept byte
# for byte (key order, formatting, line ends, a BOM). A file is only written when something
# changes, through a temp file renamed into place (keeping the file's mode), and the first
# change keeps a copy of the file as it was next to it (<file>.bak-agent-menu, never
# overwritten). The update_* functions print the lines setup reports; with check=1 they
# print what they would do and write nothing. bash 3.2 or later, awk, coreutils.

US_TAB="$(printf '\t')"

# us_ends_with_newline <file>: exit 0 when the file's last byte is a line feed.
us_ends_with_newline() { [ -s "$1" ] && [ -z "$(tail -c 1 "$1")" ]; }

# us_replace <file> <new>: put <new> in place of <file> (created when missing), keeping the
# file's mode, and the first time copy the old file to <file>.bak-agent-menu. Prints the
# backup's path when it made one.
us_replace() {
  local file="$1" new="$2" tmp="$1.tmp-agent-menu.$$"
  if [ -f "$file" ]; then
    if [ ! -e "$file.bak-agent-menu" ]; then cp -p "$file" "$file.bak-agent-menu" && printf '%s\n' "$file.bak-agent-menu"; fi
    cp -p "$file" "$tmp" && cat "$new" > "$tmp" && mv -f "$tmp" "$file" && rm -f "$new"
  else
    mkdir -p "$(dirname "$file")" && mv -f "$new" "$file"
  fi
}

# --- Warp's settings.toml: [general] restore_session = false, as a line edit.

US_TOML_AWK="$(cat <<'AWK'
{ line[NR] = $0 }
END {
  n = NR; nl = ""; table = ""; gen = 0; last = 0; key = 0
  for (i = 1; i <= n; i++) {
    c = line[i]
    if (sub(/\r$/, "", c)) nl = "\r"
    if (c ~ /^[ \t]*\[\[/) { table = "[[]]"; continue }
    if (c ~ /^[ \t]*\[/) {
      name = c; sub(/^[ \t]*\[/, "", name); p = index(name, "]")
      if (p > 1 && substr(name, p + 1) ~ /^[ \t]*(#.*)?$/) {
        table = substr(name, 1, p - 1); gsub(/[ \t"\047]/, "", table)
        if (table == "general" && !gen) { gen = i; last = i }
        continue
      }
    }
    if (!key && table == "general" && c ~ /^[ \t]*restore_session[ \t]*=/) key = i
    if (!key && table == "" && c ~ /^[ \t]*general[ \t]*\.[ \t]*restore_session[ \t]*=/) key = i
    if (table == "general" && c !~ /^[ \t]*(#.*)?$/) last = i
  }
  if (key) {
    c = line[key]; cr = sub(/\r$/, "", c) ? "\r" : ""
    match(c, /^[^=]*=[ \t]*/); pre = substr(c, 1, RLENGTH); rest = substr(c, RLENGTH + 1)
    com = ""; if (match(rest, /[ \t]*#.*$/)) { com = substr(rest, RSTART); rest = substr(rest, 1, RSTART - 1) }
    sub(/[ \t]+$/, "", rest)
    if (rest == "false") { print "off"; exit }
    line[key] = pre "false" com cr; status = "set"
  } else if (gen) {
    for (i = n; i > last; i--) line[i + 1] = line[i]
    line[last + 1] = "restore_session = false" nl; n++; status = "added"
    if (last + 1 == n) trail = 1
  } else {
    if (n > 0 && line[n] !~ /^[ \t\r]*$/) line[++n] = nl
    line[++n] = "[general]" nl; line[++n] = "restore_session = false" nl; trail = 1; status = "added-table"
  }
  for (i = 1; i <= n; i++) printf "%s%s", line[i], (i < n || trail ? "\n" : "") > out
  print status
}
AWK
)"

# warp_restore_off <in> <out>: prints off (already false; <out> not written), set (the key
# had another value), added (the key was missing from [general]) or added-table (there was
# no [general]; one is appended), and writes the changed file to <out>. A trailing comment
# on the key's line is kept, and so is the file's line end style.
warp_restore_off() {
  local trail=0
  us_ends_with_newline "$1" && trail=1
  LC_ALL=C awk -v BINMODE=3 -v out="$2" -v trail="$trail" "$US_TOML_AWK" "$1"
}

# update_warp_restore <settings.toml> <check>: turns Warp's own session restore off. A
# missing or empty file means Warp has not been opened and onboarded yet, and Warp
# overwrites the file then, so it is left alone and the user is told to run setup again.
update_warp_restore() {
  local file="$1" check="$2" what="Warp's own session restore (restore_session under [general])" new st bak
  if [ ! -f "$file" ] || ! grep -q '[^[:space:]]' "$file"; then
    printf '%s\n' "no Warp settings at $file yet; $what was left as it is - open Warp once, then run setup again"
    return 0
  fi
  new="$file.new-agent-menu.$$"
  st="$(warp_restore_off "$file" "$new")"
  if [ "$st" = off ]; then rm -f "$new"; printf '%s\n' "$what is already off in $file"; return 0; fi
  if [ "$check" = 1 ]; then rm -f "$new"; printf '%s\n' "would turn off $what in $file"; return 0; fi
  bak="$(us_replace "$file" "$new")"
  [ -z "$bak" ] || printf '%s\n' "saved the previous $file as $bak"
  printf '%s\n' "turned off $what in $file; restart Warp if it does not pick the change up"
}

# --- A harness's settings JSON: the open-chat record's hook groups, as text splices.

US_JSON_AWK="$(cat <<'AWK'
function ws(i,   c) {
  while (i <= n) { c = substr(s, i, 1); if (c != " " && c != "\t" && c != "\n" && c != "\r") break; i++ }
  return i
}
function str_end(i,   c) {
  for (i++; i <= n; i++) { c = substr(s, i, 1); if (c == "\\") i++; else if (c == "\"") return i + 1 }
  return 0
}
function val_end(i,   c, j, cl) {
  c = substr(s, i, 1)
  if (c == "\"") return str_end(i)
  if (c == "{" || c == "[") {
    cl = (c == "{") ? "}" : "]"
    i = ws(i + 1)
    if (substr(s, i, 1) == cl) return i + 1
    while (1) {
      if (cl == "}") {
        if (substr(s, i, 1) != "\"") return 0
        j = str_end(i); if (!j) return 0
        i = ws(j); if (substr(s, i, 1) != ":") return 0
        i = ws(i + 1)
      }
      j = val_end(i); if (!j) return 0
      i = ws(j); c = substr(s, i, 1)
      if (c == ",") { i = ws(i + 1); continue }
      if (c == cl) return i + 1
      return 0
    }
  }
  if (c == "}" || c == "]" || c == ":" || c == ",") return 0
  j = i
  while (j <= n && substr(s, j, 1) ~ /[-+.0-9A-Za-z]/) j++
  return (j > i) ? j : 0
}
# items(i): the members of the valid object or array opening at i: ni of them, ik[k] the key
# token (objects), ist[k] the member's first character, ivs[k] / ive[k] its value's first
# character and the one after it; cpos the closing bracket.
function items(i,   cl, j) {
  cl = (substr(s, i, 1) == "{") ? "}" : "]"
  ni = 0; i = ws(i + 1)
  if (substr(s, i, 1) == cl) { cpos = i; return }
  while (1) {
    ni++; ist[ni] = i; ik[ni] = ""
    if (cl == "}") { j = str_end(i); ik[ni] = substr(s, i, j - i); i = ws(ws(j) + 1) }
    ivs[ni] = i; j = val_end(i); ive[ni] = j; i = ws(j)
    if (substr(s, i, 1) == ",") i = ws(i + 1); else { cpos = i; return }
  }
}
# Depth-marked lines (one digit, then the text), joined by "\n".
function wrap(key, open, body, cl,   m, a, k, out) {
  m = split(body, a, "\n"); out = "0\"" key "\": " open
  for (k = 1; k <= m; k++) out = out "\n" (substr(a[k], 1, 1) + 1) substr(a[k], 2)
  return out "\n0" cl
}
function render(body, base, pretty,   m, a, k, d, r, out) {
  m = split(body, a, "\n"); out = ""
  for (k = 1; k <= m; k++) {
    if (!pretty) { out = out substr(a[k], 2); continue }
    r = base; for (d = substr(a[k], 1, 1) + 0; d > 0; d--) r = r unit
    out = out (k > 1 ? nlc : "") r substr(a[k], 2)
  }
  return out
}
# insert(o, cnt, first, lastend, c, body): s with body added as the last member of the
# container opening at o (cnt members, the first starting at first, the last value ending
# before lastend, the closing bracket at c).
function insert(o, cnt, first, lastend, c, body,   gap, base, ls, outer) {
  if (cnt > 0) {
    gap = substr(s, o + 1, first - o - 1)
    if (pretty && index(gap, "\n")) {
      base = gap; sub(/^.*\n/, "", base)
      return substr(s, 1, lastend - 1) "," nlc render(body, base, 1) substr(s, lastend)
    }
    return substr(s, 1, lastend - 1) "," render(body, "", 0) substr(s, lastend)
  }
  if (pretty) {
    ls = o; while (ls > 1 && substr(s, ls - 1, 1) != "\n") ls--
    outer = substr(s, ls, o - ls); match(outer, /^[ \t]*/); outer = substr(outer, 1, RLENGTH)
    return substr(s, 1, o) nlc render(body, outer unit, 1) nlc outer substr(s, c)
  }
  return substr(s, 1, o) render(body, "", 0) substr(s, c)
}
# The last line keeps its own CR (records split on LF), so the file's final line end is LF.
function done(status, text) {
  if (status == "added") printf "%s%s%s", bom, text, (trail || fresh ? "\n" : "") > out
  print status; exit
}
{ s = (NR == 1) ? $0 : s "\n" $0 }
END {
  group = ENVIRON["US_GROUP"]
  needle = tolower(ENVIRON["US_NEEDLE"]); gsub(/\\/, "/", needle); gsub(/\/\/+/, "/", needle)
  bom = ""; if (substr(s, 1, 3) == "\357\273\277") { bom = substr(s, 1, 3); s = substr(s, 4) }
  fresh = 0; if (s ~ /^[ \t\r\n]*$/) { s = "{}"; fresh = 1 }
  n = length(s)
  nlc = index(s, "\r\n") ? "\r\n" : "\n"
  i = ws(1); e = val_end(i)
  if (!e || ws(e) <= n) done("invalid")
  if (substr(s, i, 1) != "{") done("not-object")
  top = i; items(top)
  unit = "  "; pretty = 1
  if (ni > 0) {
    gap = substr(s, top + 1, ist[1] - top - 1)
    if (index(gap, "\n")) { unit = gap; sub(/^.*\n/, "", unit) } else pretty = 0
  }
  hk = 0; for (k = 1; k <= ni; k++) if (ik[k] == "\"hooks\"") hk = k
  if (!hk) done("added", insert(top, ni, ist[1], ive[ni], cpos, wrap("hooks", "{", wrap(ev, "[", group, "]"), "}")))
  hs = ivs[hk]
  if (substr(s, hs, 1) != "{") done("not-object")
  items(hs)
  ek = 0; for (k = 1; k <= ni; k++) if (ik[k] == "\"" ev "\"") ek = k
  if (!ek) done("added", insert(hs, ni, ist[1], ive[ni], cpos, wrap(ev, "[", group, "]")))
  es = ivs[ek]; ee = ive[ek]
  if (substr(s, es, 1) != "[") done("not-array")
  span = tolower(substr(s, es, ee - es)); gsub(/\\/, "/", span); gsub(/\/\/+/, "/", span)
  if (index(span, needle)) done("present")
  items(es)
  done("added", insert(es, ni, ist[1], ive[ni], cpos, group))
}
AWK
)"

# json_add_hook_group <in> <out> <event> <group> <needle>: adds <group> (depth-marked lines:
# one digit, the nesting depth, then the text) to the hooks.<event> list of the settings
# JSON in <in> (a missing or empty file is an empty object) and prints the outcome:
# present (a string in that list holds <needle>), added (written to <out>), or, with <out>
# not written, invalid (not JSON), not-object (the file or its "hooks" is not an object) or
# not-array (hooks.<event> is not a list). The indent unit is the top-level object's first
# member's (two spaces when it has none); the line end is CRLF when the file has one.
json_add_hook_group() {
  local in="$1" trail=0
  [ -f "$in" ] || in=/dev/null
  us_ends_with_newline "$in" && trail=1
  US_GROUP="$4" US_NEEDLE="$5" LC_ALL=C awk -v BINMODE=3 -v out="$2" -v ev="$3" -v trail="$trail" "$US_JSON_AWK" "$in"
}

# --- The open-chat record's hooks: which harnesses, which files, which events.

# record_hook_targets: one line per harness whose own settings get the hooks - harness,
# label, the folder that must exist (the harness has run on this machine), its settings
# file, and its events as event:timeout-in-seconds, tab-separated. A second harness is one
# more line here, plus its hook shape in record_hook_group if that differs.
record_hook_targets() {
  local claude_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  printf '%s\t%s\t%s\t%s\t%s\n' claude 'Claude Code' "$claude_dir" "$claude_dir/settings.json" 'SessionStart:10 SessionEnd:5'
}

# us_json_string <s>: REPLY = s as a JSON string token.
us_json_string() {
  local s="$1"
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$US_TAB/\\t}"; s="${s//$'\n'/\\n}"; s="${s//$'\r'/\\r}"
  REPLY="\"$s\""
}

# record_hook_group <harness> <script> <timeout>: the hook group for one event as
# depth-marked lines - the record script run through bash in exec form (command plus
# args, so no shell quoting), the harness name as its argument.
record_hook_group() {
  us_json_string "$2"
  printf '%s\n' '0{' '1"hooks": [' '2{' '3"type": "command",' '3"command": "bash",' '3"args": [' \
    "4$REPLY," "4\"$1\"" '3],' "3\"timeout\": $3" '2}' '1]' '0}'
}

# us_join <word>...: the words joined with ", ".
us_join() { local out="${1:-}"; [ $# -eq 0 ] || shift; while [ $# -gt 0 ]; do out="$out, $1"; shift; done; printf '%s' "$out"; }

# update_record_hooks <menu dir> <check>: adds the record's hooks for every harness in
# record_hook_targets, pointing at restore-record.sh in the menu dir. A harness whose folder
# does not exist is skipped with a note; a settings file that is not a JSON object is left
# alone with a warning.
update_record_hooks() {
  local script="$1/restore-record.sh" check="$2" harness label dir file events spec ev cur next st bad bak what also i
  local added present
  while IFS="$US_TAB" read -r harness label dir file events; do
    what="the open-chat record's $label hooks"
    if [ ! -d "$dir" ]; then
      printf '%s\n' "no $label folder at $dir; $what were not added - run setup again after $label has started once"
      continue
    fi
    cur="$file"; added=""; present=""; bad=""; i=0
    for spec in $events; do
      ev="${spec%%:*}"; next="$file.new-agent-menu.$$.$i"; i=$((i + 1))
      st="$(json_add_hook_group "$cur" "$next" "$ev" "$(record_hook_group "$harness" "$script" "${spec#*:}")" "$script")"
      case "$st" in
        added) [ "$cur" = "$file" ] || rm -f "$cur"; cur="$next"; added="$added $ev" ;;
        present) present="$present $ev" ;;
        *) bad="$st"; break ;;
      esac
    done
    if [ -n "$bad" ]; then
      [ "$cur" = "$file" ] || rm -f "$cur"
      case "$bad" in
        invalid) bad="is not valid JSON" ;;
        not-array) bad="has a hooks entry that is not a list" ;;
        *) bad='is not a JSON object with a "hooks" object' ;;
      esac
      printf '%s\n' "WARNING: $file $bad; $what were not added - fix the file and run setup again"
      continue
    fi
    # shellcheck disable=SC2086
    if [ -z "$added" ]; then printf '%s\n' "$what ($(us_join $present)) are already in $file"; continue; fi
    # shellcheck disable=SC2086
    also=""; [ -z "$present" ] || also=" ($(us_join $present) was there already)"
    # shellcheck disable=SC2086
    if [ "$check" = 1 ]; then rm -f "$cur"; printf '%s\n' "would add $what ($(us_join $added)) to $file$also"; continue; fi
    bak="$(us_replace "$file" "$cur")"
    [ -z "$bak" ] || printf '%s\n' "saved the previous $file as $bak"
    # shellcheck disable=SC2086
    printf '%s\n' "added $what ($(us_join $added)) to $file$also"
  done <<EOF
$(record_hook_targets)
EOF
}
