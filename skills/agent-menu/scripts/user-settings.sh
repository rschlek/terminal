#!/usr/bin/env bash
# user-settings.sh - the changes the agent-menu setup makes to the user's own settings files
# (macOS, Linux), sourced by setup.sh and by the tests. The Windows twin is user-settings.ps1.
#
# - Warp's settings.toml gets `restore_session = false` under [general], so Warp's own
#   session restore does not reopen windows and tabs next to the agent menu's restore
#   (update_warp_restore, built on warp_restore_off).
# - Each harness listed by record_hook_targets gets the open-chat record's SessionStart and
#   SessionEnd hooks in its own settings (update_record_hooks): Claude Code in its
#   settings.json; Codex in its config.toml when that file already declares hooks inline,
#   else in its hooks.json (json_add_hook_group, toml_hooks). A hook counts as present when
#   a string in that event's hooks holds the script path (Claude Code) or names a
#   restore-record script with the argument codex (Codex), compared without regard to slash
#   direction or case. An installed SessionStart hook whose timeout is below the one setup
#   writes has just that number raised, in whichever of the harness's files holds it
#   (json_raise_hook_timeout, toml_raise_hook_timeout).
#
# All edits are splices done in awk (no python or jq): the rest of the file is kept byte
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
  out = ENVIRON["US_OUT"]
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
  US_OUT="$2" LC_ALL=C awk -v BINMODE=3 -v trail="$trail" "$US_TOML_AWK" < "$1"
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

US_JSON_LIB="$(cat <<'AWK'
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
AWK
)"
US_JSON_AWK="$US_JSON_LIB
$(cat <<'AWK'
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
  out = ENVIRON["US_OUT"]
  group = ENVIRON["US_GROUP"]; pattern = ENVIRON["US_PATTERN"]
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
  if (needle != "" && index(span, needle)) done("present")
  for (j = es; pattern != "" && j < ee; j++) {
    if (substr(s, j, 1) != "\"") continue
    k = str_end(j); t = tolower(substr(s, j + 1, k - j - 2)); gsub(/\\/, "/", t); gsub(/\/\/+/, "/", t)
    if (t ~ pattern) done("present")
    j = k - 1
  }
  items(es)
  done("added", insert(es, ni, ist[1], ive[ni], cpos, group))
}
AWK
)"

# json_add_hook_group <in> <out> <event> <group> <needle> [<pattern>]: adds <group>
# (depth-marked lines: one digit, the nesting depth, then the text) to the hooks.<event>
# list of the settings JSON in <in> (a missing or empty file is an empty object) and prints
# the outcome: present (that list holds <needle>, or a string in it matches the extended
# regular expression <pattern>; either may be empty; compared lowercased, with backslashes
# as slashes), added (written to <out>), or, with <out>
# not written, invalid (not JSON), not-object (the file or its "hooks" is not an object) or
# not-array (hooks.<event> is not a list). The indent unit is the top-level object's first
# member's (two spaces when it has none); the line end is CRLF when the file has one.
json_add_hook_group() {
  local in="$1" trail=0
  [ -f "$in" ] || in=/dev/null
  us_ends_with_newline "$in" && trail=1
  US_GROUP="$4" US_NEEDLE="$5" US_PATTERN="${6:-}" US_OUT="$2" LC_ALL=C awk -v BINMODE=3 -v ev="$3" -v trail="$trail" "$US_JSON_AWK" < "$in"
}

US_JSON_TIMEOUT_AWK="$US_JSON_LIB
$(cat <<'AWK'
function hit(v) {
  v = tolower(v); gsub(/\\/, "/", v); gsub(/\/\/+/, "/", v)
  return (needle != "" && index(v, needle)) || (pattern != "" && v ~ pattern)
}
# ours(a, b): 1 when a string in s from a up to b holds the needle or matches the pattern.
function ours(a, b,   j, k) {
  for (j = a; j < b; j++) {
    if (substr(s, j, 1) != "\"") continue
    k = str_end(j); if (hit(substr(s, j + 1, k - j - 2))) return 1
    j = k - 1
  }
  return 0
}
# member(o, key): the first character of the value of key in the object opening at o, or 0.
function member(o, key,   k) {
  items(o)
  for (k = 1; k <= ni; k++) if (ik[k] == "\"" key "\"") return ivs[k]
  return 0
}
{ s = (NR == 1) ? $0 : s "\n" $0 }
END {
  out = ENVIRON["US_OUT"]; pattern = ENVIRON["US_PATTERN"]
  needle = tolower(ENVIRON["US_NEEDLE"]); gsub(/\\/, "/", needle); gsub(/\/\/+/, "/", needle)
  bom = ""; if (substr(s, 1, 3) == "\357\273\277") { bom = substr(s, 1, 3); s = substr(s, 4) }
  n = length(s)
  i = ws(1); e = val_end(i)
  if (!e || ws(e) <= n || substr(s, i, 1) != "{") { print "kept"; exit }
  hs = member(i, "hooks"); if (!hs || substr(s, hs, 1) != "{") { print "kept"; exit }
  es = member(hs, ev); if (!es || substr(s, es, 1) != "[") { print "kept"; exit }
  items(es); ng = ni; for (k = 1; k <= ng; k++) gs[k] = ivs[k]
  nl = 0
  for (g = 1; g <= ng; g++) {
    if (substr(s, gs[g], 1) != "{") continue
    ls = member(gs[g], "hooks"); if (!ls || substr(s, ls, 1) != "[") continue
    items(ls); nh = ni; for (k = 1; k <= nh; k++) { hst[k] = ivs[k]; hen[k] = ive[k] }
    for (h = 1; h <= nh; h++) {
      if (substr(s, hst[h], 1) != "{" || !ours(hst[h], hen[h])) continue
      items(hst[h])
      for (k = 1; k <= ni; k++) {
        if (ik[k] != "\"timeout\"") continue
        v = substr(s, ivs[k], ive[k] - ivs[k])
        if (v ~ /^-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$/ && v + 0 < want + 0) { nl++; at[nl] = ivs[k]; len[nl] = ive[k] - ivs[k]; was[nl] = v }
      }
    }
  }
  if (!nl) { print "kept"; exit }
  for (k = nl; k >= 1; k--) s = substr(s, 1, at[k] - 1) want substr(s, at[k] + len[k])
  printf "%s%s%s", bom, s, (trail ? "\n" : "") > out
  r = "raised"; for (k = 1; k <= nl; k++) if (!(was[k] in seen)) { seen[was[k]] = 1; r = r " " was[k] }
  print r
}
AWK
)"

# json_raise_hook_timeout <in> <out> <event> <timeout> <needle> [<pattern>]: raises, in the
# hooks.<event> list of the settings JSON in <in>, the "timeout" of each hook that holds
# <needle> or a string matching <pattern> (as in json_add_hook_group), where it is a number
# below <timeout>. Prints raised and the old values (the file, with only those numbers
# changed, written to <out>), or kept (nothing written: no such hook, none with a timeout
# below <timeout> - a hook with no timeout has the harness's default - or not a settings
# object).
json_raise_hook_timeout() {
  local trail=0
  [ -f "$1" ] || { echo kept; return 0; }
  us_ends_with_newline "$1" && trail=1
  US_NEEDLE="$5" US_PATTERN="${6:-}" US_OUT="$2" LC_ALL=C awk -v BINMODE=3 -v ev="$3" -v want="$4" -v trail="$trail" "$US_JSON_TIMEOUT_AWK" < "$1"
}

# --- A harness's config.toml: hook tables declared inline, as line edits (Codex).

US_TOML_LIB="$(cat <<'AWK'
function trim(v) { gsub(/^[ \t]+|[ \t]+$/, "", v); return v }
# header(c): 1 when c is a table header; harr (an array table), np and part[1..np] (the
# dotted key's parts with quotes removed, so [hooks.state."a[0]:b"] is hooks / state / a[0]:b).
function header(c,   L, i, j, ch, cur, rest) {
  sub(/^[ \t]+/, "", c)
  if (substr(c, 1, 1) != "[") return 0
  harr = (substr(c, 1, 2) == "[[")
  i = harr ? 3 : 2; L = length(c); np = 0; cur = ""
  while (i <= L) {
    ch = substr(c, i, 1)
    if (ch == "\"") {
      j = i + 1
      while (j <= L && substr(c, j, 1) != "\"") { if (substr(c, j, 1) == "\\") j++; j++ }
      if (j > L) return 0
      cur = cur substr(c, i + 1, j - i - 1); i = j + 1; continue
    }
    if (ch == "'") {
      j = index(substr(c, i + 1), "'"); if (!j) return 0
      cur = cur substr(c, i + 1, j - 1); i = i + j + 1; continue
    }
    if (ch == ".") { part[++np] = trim(cur); cur = ""; i++; continue }
    if (ch == "]") {
      part[++np] = trim(cur); rest = substr(c, i + 1)
      if (harr) { if (substr(rest, 1, 1) != "]") return 0; rest = substr(rest, 2) }
      return (rest ~ /^[ \t]*(#.*)?$/)
    }
    cur = cur ch; i++
  }
  return 0
}
# tstr(v): the text of a TOML string value (literal or basic; anything else as written).
function tstr(v,   r, o, i, ch) {
  if (substr(v, 1, 3) == "'''" || substr(v, 1, 3) == "\"\"\"") return v
  if (match(v, /^'[^']*'/)) return substr(v, 2, RLENGTH - 2)
  if (match(v, /^"([^"\\]|\\.)*"/)) {
    r = substr(v, 2, RLENGTH - 2); o = ""
    for (i = 1; i <= length(r); i++) { ch = substr(r, i, 1); if (ch == "\\") { i++; ch = substr(r, i, 1) }; o = o ch }
    return o
  }
  return v
}
function hit(v) {
  v = tolower(v); gsub(/\\/, "/", v); gsub(/\/\/+/, "/", v)
  return (needle != "" && index(v, needle)) || (pattern != "" && v ~ pattern)
}
AWK
)"
US_HOOKS_TOML_AWK="$US_TOML_LIB
$(cat <<'AWK'
{ line[NR] = $0 }
END {
  out = ENVIRON["US_OUT"]
  needle = tolower(ENVIRON["US_NEEDLE"]); gsub(/\\/, "/", needle); gsub(/\/\/+/, "/", needle)
  pattern = ENVIRON["US_PATTERN"]
  n = NR; cr = ""; bom = ""
  if (substr(line[1], 1, 3) == "\357\273\277") { bom = substr(line[1], 1, 3); line[1] = substr(line[1], 4) }
  root = 1; htab = 0; harrt = 0; fam = 0; indset = 0; flast = 0; hlast = 0
  inline = 0; present = 0; static = 0; indent = ""
  for (i = 1; i <= n; i++) {
    c = line[i]; if (sub(/\r$/, "", c)) cr = "\r"
    if (header(c)) {
      root = 0
      htab = !harr && np == 1 && part[1] == "hooks"
      harrt = harr && part[1] == "hooks" && (np == 2 || (np == 3 && part[3] == "hooks"))
      fam = np >= 2 && part[1] == "hooks" && part[2] == ev
      if (harrt) { inline = 1; hlast = i }
      if (fam) { flast = i; if (!harr && np == 2) static = 1 }
      continue
    }
    if (c ~ /^[ \t]*(#.*)?$/) continue
    if (fam) flast = i
    if (harrt) { hlast = i; if (!indset) { match(c, /^[ \t]*/); indent = substr(c, 1, RLENGTH); indset = 1 } }
    if (htab && c ~ /^[ \t]*[A-Z][A-Za-z]*[ \t]*=/) {
      inline = 1; k = c; sub(/^[ \t]*/, "", k); sub(/[ \t]*=.*$/, "", k); if (k == ev) static = 1
    }
    if (root && c ~ /^[ \t]*hooks[ \t]*\.[ \t]*[A-Z][A-Za-z]*[ \t]*[.=]/) {
      inline = 1; k = c; sub(/^[ \t]*hooks[ \t]*\.[ \t]*/, "", k); match(k, /^[A-Za-z]*/); if (substr(k, 1, RLENGTH) == ev) static = 1
    }
    if (fam && match(c, /^[ \t]*(command|command_windows|commandWindows)[ \t]*=[ \t]*/) && hit(tstr(substr(c, RLENGTH + 1)))) present = 1
  }
  if (out == "") { print (inline ? "inline" : "none"), (present ? "present" : "absent"); exit }
  if (present) { print "present"; exit }
  if (static) { print "not-array"; exit }
  at = flast ? flast : (hlast ? hlast : n)
  if (at == n && n > 0 && !trail) line[n] = line[n] cr
  m = split(ENVIRON["US_BLOCK"], b, "\n"); k = 0
  for (i = 1; i <= at; i++) o[++k] = line[i]
  if (at > 0) o[++k] = cr
  for (j = 1; j <= m; j++) { t = b[j]; if (t != "" && substr(t, 1, 1) != "[") t = indent t; o[++k] = t cr }
  for (i = at + 1; i <= n; i++) o[++k] = line[i]
  printf "%s", bom > out
  for (i = 1; i <= k; i++) printf "%s%s", o[i], (i < k || trail || at == n ? "\n" : "") > out
  print "added"
}
AWK
)"

# toml_hooks <in> <out> <event> <block> <needle> <pattern>: what the config.toml in <in>
# holds for hooks under <event>, and adding <block> (table headers and key lines,
# unindented, one per line) there. With <out> empty it prints two words: inline or none (the
# file declares hooks inline: a [[hooks.<event>]] or [[hooks.<event>.hooks]] table, an event
# key in [hooks], or a root hooks.<event> key; [hooks.state...] trust tables do not count),
# then present or absent (a command, command_windows or commandWindows string in <event>'s
# tables holds <needle> or matches <pattern>, as in json_add_hook_group). With <out> set it
# prints present, not-array (<event> is declared as a key or a plain table, which a new
# [[hooks.<event>]] cannot extend; nothing written) or added: the block goes after
# <event>'s last table (else after the last hook table), after a blank line, with the key
# indent the hook tables use, and the file is written to <out>.
toml_hooks() {
  local trail=0
  us_ends_with_newline "$1" && trail=1
  US_BLOCK="$4" US_NEEDLE="$5" US_PATTERN="$6" US_OUT="$2" LC_ALL=C awk -v BINMODE=3 -v ev="$3" -v trail="$trail" "$US_HOOKS_TOML_AWK" < "$1"
}

US_TOML_TIMEOUT_AWK="$US_TOML_LIB
$(cat <<'AWK'
# num(c): the value of a timeout key line (its comment and spacing cut), or "" when it is not
# a plain number.
function num(c,   v) {
  if (!match(c, /^[ \t]*timeout[ \t]*=[ \t]*/)) return ""
  v = substr(c, RLENGTH + 1); sub(/[ \t]*#.*$/, "", v); sub(/[ \t]+$/, "", v)
  return (v ~ /^[-+]?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$/) ? v : ""
}
{ line[NR] = $0 }
END {
  out = ENVIRON["US_OUT"]
  needle = tolower(ENVIRON["US_NEEDLE"]); gsub(/\\/, "/", needle); gsub(/\/\/+/, "/", needle)
  pattern = ENVIRON["US_PATTERN"]
  n = NR; bom = ""
  if (substr(line[1], 1, 3) == "\357\273\277") { bom = substr(line[1], 1, 3); line[1] = substr(line[1], 4) }
  hd = 0; mine = 0; nt = 0; nl = 0
  for (i = 1; i <= n + 1; i++) {
    if (i <= n) { c = line[i]; sub(/\r$/, "", c) }
    if (i > n || header(c)) {
      if (hd && mine) for (k = 1; k <= nt; k++) low[++nl] = tl[k]
      if (i > n) break
      hd = harr && np == 3 && part[1] == "hooks" && part[2] == ev && part[3] == "hooks"
      mine = 0; nt = 0; continue
    }
    if (!hd) continue
    if (match(c, /^[ \t]*(command|command_windows|commandWindows)[ \t]*=[ \t]*/) && hit(tstr(substr(c, RLENGTH + 1)))) mine = 1
    v = num(c); if (v != "" && v + 0 < want + 0) tl[++nt] = i
  }
  if (!nl) { print "kept"; exit }
  r = "raised"
  for (k = 1; k <= nl; k++) {
    i = low[k]; c = line[i]; cr = sub(/\r$/, "", c) ? "\r" : ""; v = num(c)
    match(c, /^[ \t]*timeout[ \t]*=[ \t]*/); pre = substr(c, 1, RLENGTH); rest = substr(c, RLENGTH + 1)
    line[i] = pre want substr(rest, length(v) + 1) cr
    if (!(v in seen)) { seen[v] = 1; r = r " " v }
  }
  printf "%s", bom > out
  for (i = 1; i <= n; i++) printf "%s%s", line[i], (i < n || trail ? "\n" : "") > out
  print r
}
AWK
)"

# toml_raise_hook_timeout <in> <out> <event> <timeout> <needle> [<pattern>]: raises, in the
# config.toml in <in>, the timeout of each [[hooks.<event>.hooks]] table whose command,
# command_windows or commandWindows string holds <needle> or matches <pattern> (as in
# toml_hooks), where it is a number below <timeout>. Prints raised and the old values (the
# file, with only those numbers changed - the line's spacing, a trailing comment and its line
# end kept - written to <out>), or kept (nothing written: no such table, or none with a
# timeout below <timeout> - a table with no timeout has the harness's default).
toml_raise_hook_timeout() {
  local trail=0
  [ -f "$1" ] || { echo kept; return 0; }
  us_ends_with_newline "$1" && trail=1
  US_NEEDLE="$5" US_PATTERN="${6:-}" US_OUT="$2" LC_ALL=C awk -v BINMODE=3 -v ev="$3" -v want="$4" -v trail="$trail" "$US_TOML_TIMEOUT_AWK" < "$1"
}

# --- The open-chat record's hooks: which harnesses, which files, which events.

# record_hook_targets <menu dir>: one line per harness whose own settings get the hooks,
# tab-separated, "-" for an empty field: harness, label, the folder that must exist (the
# harness has run on this machine), its JSON hooks file, its config.toml when hooks may be
# declared inline there (they are added there when it already declares some, so the
# harness keeps one source of hooks), its events as event:timeout-in-seconds, how an
# installed hook is recognised (a string holding this text; a string matching this extended
# regular expression), 1 when the harness asks the user to trust new hooks, and the events
# whose installed hook has a lower timeout raised to the event's (in either file). Another
# harness is one more line here, plus its hook shape in record_hook_command.
# SessionStart gets 30 seconds in both harnesses: when several chats start at once (a restore
# after Warp starts, or Claude Code and Codex chats started together) each hook run can take
# many times its usual second. Codex's SessionEnd stays at 3, its maximum there. Codex ties a
# hook's trust to a hash that covers its timeout, so a raised Codex hook is skipped until the
# user trusts it again in /hooks; setup says so.
record_hook_targets() {
  local claude_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}" codex_dir="${CODEX_HOME:-$HOME/.codex}"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    claude 'Claude Code' "$claude_dir" "$claude_dir/settings.json" - 'SessionStart:30 SessionEnd:5' "$1/restore-record.sh" - 0 SessionStart \
    codex Codex "$codex_dir" "$codex_dir/hooks.json" "$codex_dir/config.toml" 'SessionStart:30 SessionEnd:3' - 'restore-record\..* codex$' 1 SessionStart
}

# us_json_string <s>: REPLY = s as a JSON string token.
us_json_string() {
  local s="$1"
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$US_TAB/\\t}"; s="${s//$'\n'/\\n}"; s="${s//$'\r'/\\r}"
  REPLY="\"$s\""
}

# us_toml_string <s>: REPLY = s as a TOML literal string, or a basic string when it holds a
# quote or a line end.
us_toml_string() {
  local s="$1"
  case "$s" in
    *"'"* | *$'\n'* | *$'\r'*) ;;
    *) REPLY="'$s'"; return ;;
  esac
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$'\r'/\\r}"; s="${s//$'\n'/\\n}"
  REPLY="\"$s\""
}

# record_hook_command <harness> <script>: REPLY = the codex hook's command string - bash
# running the record script (its path in single quotes) with the harness name as its
# argument. Codex runs it through the user's shell, so it is one string, not exec form.
record_hook_command() {
  local sq="'" q="'\\''" p="$2"
  p="${p//$sq/$q}"
  REPLY="bash '$p' $1"
}

# record_hook_group <harness> <script> <timeout>: the hook group for one event as
# depth-marked lines. Claude Code: the record script run through bash in exec form
# (command plus args, so no shell quoting), the harness name as its argument. Codex: one
# command string.
record_hook_group() {
  if [ "$1" = codex ]; then
    record_hook_command "$1" "$2"; us_json_string "$REPLY"
    printf '%s\n' '0{' '1"hooks": [' '2{' '3"type": "command",' "3\"command\": $REPLY," "3\"timeout\": $3" '2}' '1]' '0}'
    return
  fi
  us_json_string "$2"
  printf '%s\n' '0{' '1"hooks": [' '2{' '3"type": "command",' '3"command": "bash",' '3"args": [' \
    "4$REPLY," "4\"$1\"" '3],' "3\"timeout\": $3" '2}' '1]' '0}'
}

# record_hook_toml_block <harness> <script> <event> <timeout>: the same group as config.toml
# tables (Codex only).
record_hook_toml_block() {
  record_hook_command "$1" "$2"; us_toml_string "$REPLY"
  printf '%s\n' "[[hooks.$3]]" '' "[[hooks.$3.hooks]]" 'type = "command"' "command = $REPLY" "timeout = $4"
}

# us_join <word>...: the words joined with ", ".
us_join() { local out="${1:-}"; [ $# -eq 0 ] || shift; while [ $# -gt 0 ]; do out="$out, $1"; shift; done; printf '%s' "$out"; }

# update_record_hooks <menu dir> <check>: adds the record's hooks for every harness in
# record_hook_targets, pointing at restore-record.sh in the menu dir. An event counts as
# done when either of the harness's files has its hook; an event listed to raise then has a
# lower timeout of its hook raised in whichever file holds it, reported on its own line
# (with an ACTION line when the harness asks the user to trust changed hooks). A harness
# whose folder does not exist is skipped with a note; a file setup cannot add to safely is
# left alone with a warning.
update_record_hooks() {
  local script="$1/restore-record.sh" check="$2" harness label dir json toml events needle pattern trust raise
  local file other in_toml spec ev cur next st bad bad_ev bak what also where i added present pin_file pin_other raised line
  local ocur raised_ev side f c
  while IFS="$US_TAB" read -r harness label dir json toml events needle pattern trust raise; do
    [ "$toml" != - ] || toml=""; [ "$needle" != - ] || needle=""; [ "$pattern" != - ] || pattern=""
    what="the open-chat record's $label hooks"
    if [ ! -d "$dir" ]; then
      printf '%s\n' "no $label folder at $dir; $what were not added - run setup again after $label has started once"
      continue
    fi
    in_toml=0
    if [ -n "$toml" ] && [ -f "$toml" ]; then
      case "$(toml_hooks "$toml" "" "" "" "" "")" in inline*) in_toml=1 ;; esac
    fi
    file="$json"; other="$toml"
    [ "$in_toml" = 0 ] || { file="$toml"; other="$json"; }
    cur="$file"; added=""; present=""; bad=""; bad_ev=""; pin_file=0; pin_other=0; i=0
    for spec in $events; do
      ev="${spec%%:*}"
      if [ "$in_toml" = 1 ] && [ -f "$json" ] && [ "$(json_add_hook_group "$json" /dev/null "$ev" '0{}' "$needle" "$pattern")" = present ]; then
        present="$present $ev"; pin_other=1; continue
      fi
      if [ "$in_toml" = 0 ] && [ -n "$toml" ] && [ -f "$toml" ]; then
        case "$(toml_hooks "$toml" "" "$ev" "" "$needle" "$pattern")" in *" present") present="$present $ev"; pin_other=1; continue ;; esac
      fi
      next="$file.new-agent-menu.$$.$i"; i=$((i + 1))
      if [ "$in_toml" = 1 ]; then
        st="$(toml_hooks "$cur" "$next" "$ev" "$(record_hook_toml_block "$harness" "$script" "$ev" "${spec#*:}")" "$needle" "$pattern")"
      else
        st="$(json_add_hook_group "$cur" "$next" "$ev" "$(record_hook_group "$harness" "$script" "${spec#*:}")" "$needle" "$pattern")"
      fi
      case "$st" in
        added) [ "$cur" = "$file" ] || rm -f "$cur"; cur="$next"; added="$added $ev" ;;
        present) present="$present $ev"; pin_file=1 ;;
        *) bad="$st"; bad_ev="$ev"; break ;;
      esac
    done
    if [ -n "$bad" ]; then
      [ "$cur" = "$file" ] || rm -f "$cur"
      if [ "$in_toml" = 1 ]; then bad="declares hooks.$bad_ev in a form setup cannot add to"
      else
        case "$bad" in
          invalid) bad="is not valid JSON" ;;
          not-array) bad="has a hooks entry that is not a list" ;;
          *) bad='is not a JSON object with a "hooks" object' ;;
        esac
      fi
      printf '%s\n' "WARNING: $file $bad; $what were not added - fix the file and run setup again"
      continue
    fi
    # Raise a lower timeout where the hook is: the file setup adds to, or the other one.
    raised=""; raised_ev=""; ocur="$other"
    if [ "$raise" != - ]; then
      for spec in $events; do
        ev="${spec%%:*}"
        case " $raise " in *" $ev "*) ;; *) continue ;; esac
        for side in file other; do
          if [ "$side" = file ]; then f="$file"; c="$cur"
          else f="$other"; c="$ocur"; { [ -n "$f" ] && [ -f "$f" ]; } || continue
          fi
          next="$f.new-agent-menu.$$.$i"; i=$((i + 1))
          if [ -n "$toml" ] && [ "$f" = "$toml" ]; then
            st="$(toml_raise_hook_timeout "$c" "$next" "$ev" "${spec#*:}" "$needle" "$pattern")"
          else
            st="$(json_raise_hook_timeout "$c" "$next" "$ev" "${spec#*:}" "$needle" "$pattern")"
          fi
          case "$st" in
            raised*)
              [ "$c" = "$f" ] || rm -f "$c"
              if [ "$side" = file ]; then cur="$next"; else ocur="$next"; fi
              # shellcheck disable=SC2086
              raised="$raised${raised:+
}the open-chat record's $label $ev hook timeout from $(us_join ${st#raised }) to ${spec#*:} s in $f"
              case " $raised_ev " in *" $ev "*) ;; *) raised_ev="$raised_ev $ev" ;; esac ;;
          esac
        done
      done
    fi
    if [ -z "$added" ]; then
      where=""; [ "$pin_file" = 0 ] || where="$file"
      [ "$pin_other" = 0 ] || where="${where:+$where and }$other"
      # shellcheck disable=SC2086
      printf '%s\n' "$what ($(us_join $present)) are already in $where"
      [ -n "$raised" ] || continue
    fi
    # shellcheck disable=SC2086
    also=""; [ -z "$present" ] || also=" ($(us_join $present) was there already)"
    if [ "$check" = 1 ]; then
      [ "$cur" = "$file" ] || rm -f "$cur"
      [ "$ocur" = "$other" ] || rm -f "$ocur"
      if [ -n "$added" ]; then
        # shellcheck disable=SC2086
        printf '%s\n' "would add $what ($(us_join $added)) to $file$also"
        [ "$trust" != 1 ] || printf '%s\n' "  $label runs them only after the user trusts them in /hooks"
      fi
      [ -z "$raised" ] || printf '%s\n' "$raised" | while IFS= read -r line; do printf '%s\n' "would raise $line"; done
      [ -z "$raised" ] || [ "$trust" != 1 ] || printf '%s\n' "  $label runs a raised hook only after the user trusts it again in /hooks"
      continue
    fi
    if [ "$cur" != "$file" ]; then
      bak="$(us_replace "$file" "$cur")"
      [ -z "$bak" ] || printf '%s\n' "saved the previous $file as $bak"
    fi
    if [ "$ocur" != "$other" ]; then
      bak="$(us_replace "$other" "$ocur")"
      [ -z "$bak" ] || printf '%s\n' "saved the previous $other as $bak"
    fi
    if [ -n "$added" ]; then
      # shellcheck disable=SC2086
      printf '%s\n' "added $what ($(us_join $added)) to $file$also"
      # shellcheck disable=SC2086
      [ "$trust" != 1 ] || printf '%s\n' "ACTION: in $label, run /hooks and trust the open-chat record's hooks ($(us_join $added)); $label skips a new or changed hook until it is trusted"
    fi
    [ -z "$raised" ] || printf '%s\n' "$raised" | while IFS= read -r line; do printf '%s\n' "raised $line"; done
    # shellcheck disable=SC2086
    [ -z "$raised" ] || [ "$trust" != 1 ] || printf '%s\n' "ACTION: in $label, run /hooks and trust the open-chat record's hooks ($(us_join $raised_ev)) again; a raised timeout changes a hook's hash, and $label skips a changed hook until it is trusted"
  done <<EOF
$(record_hook_targets "$1")
EOF
}
