<#
.SYNOPSIS
  The changes the agent-menu setup makes to the user's own settings files (Windows),
  dot-sourced by setup.ps1 and by the tests. The bash twin is user-settings.sh.

.DESCRIPTION
  - Warp's settings.toml gets `restore_session = false` under [general], so Warp's own
    session restore does not reopen windows and tabs next to the agent menu's restore
    (Update-WarpRestore, built on Set-WarpRestoreOff).
  - Each harness listed in Get-RecordHookTargets gets the open-chat record's SessionStart
    and SessionEnd hooks in its own settings (Update-RecordHooks): Claude Code in its
    settings.json; Codex in its config.toml when that file already declares hooks inline,
    else in its hooks.json (Add-JsonHookGroup, Add-TomlHookBlock). A hook counts as present
    when a string in that event's hooks holds the script path (Claude Code) or names a
    restore-record script with the argument codex (Codex), compared without regard to
    slash direction or case. An installed SessionStart hook whose timeout is below the one
    setup writes has just that number raised, in whichever of the harness's files holds it
    (Set-JsonHookTimeout, Set-TomlHookTimeout).

  All edits are splices: the rest of the file is kept byte for byte (key order,
  formatting, line ends, a BOM). A file is only written when something changes, through
  a temp file renamed into place, and the first change keeps a copy of the file as it was
  next to it (<file>.bak-agent-menu, never overwritten). The Update-* functions return the
  lines setup reports; with -Check they report what they would do and write nothing.
  Windows PowerShell 5.1; no ConvertFrom-Json, which loses formatting.
#>

# --- Files: strict UTF-8 in, the same bytes out.

# Read-SettingsText: @{ Exists; Text; Bom; Valid }. Valid is false when the file is not
# UTF-8 (it is then left alone, since rewriting would change bytes it did not mean to).
function Read-SettingsText([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @{ Exists = $false; Text = ''; Bom = $false; Valid = $true } }
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $skip = if ($bom) { 3 } else { 0 }
    try { $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes, $skip, $bytes.Length - $skip) }
    catch { return @{ Exists = $true; Text = ''; Bom = $bom; Valid = $false } }
    return @{ Exists = $true; Text = $text; Bom = $bom; Valid = $true }
}

# Write-SettingsText: writes Text (UTF-8, with a BOM only when the file had one) through a
# temp file in the same folder. The first time it replaces an existing file it copies the
# old one to BackupPath; returns that path when it made the copy, else ''.
function Write-SettingsText([string]$Path, [string]$Text, [bool]$Bom, [string]$BackupPath) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $made = ''
    $exists = Test-Path -LiteralPath $Path -PathType Leaf
    if ($exists -and $BackupPath -and -not (Test-Path -LiteralPath $BackupPath)) {
        Copy-Item -LiteralPath $Path -Destination $BackupPath
        $made = $BackupPath
    }
    $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($Text)
    if ($Bom) { $bytes = [byte[]](@(0xEF, 0xBB, 0xBF) + $bytes) }
    $tmp = "$Path.tmp-agent-menu"
    [System.IO.File]::WriteAllBytes($tmp, $bytes)
    if ($exists) {
        try { [System.IO.File]::Replace($tmp, $Path, [NullString]::Value) }
        catch { [System.IO.File]::Copy($tmp, $Path, $true); Remove-Item -LiteralPath $tmp -Force }
    } else {
        [System.IO.File]::Move($tmp, $Path)
    }
    return $made
}

# --- Warp's settings.toml: [general] restore_session = false, as a line edit.

# Set-WarpRestoreOff: @{ Status; Text }. Status: off (already false; Text unchanged), set
# (the key was there with another value), added (the key was missing from [general]) or
# added-table (there was no [general]; one is appended). A trailing comment on the key's
# line is kept, and so is the file's line end style.
function Set-WarpRestoreOff([string]$Text) {
    $nl = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($piece in [regex]::Split($Text, '(?<=\n)')) { $lines.Add($piece) }
    if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') { $lines.RemoveAt($lines.Count - 1) }
    $table = ''; $general = -1; $last = -1; $key = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $c = $lines[$i].TrimEnd("`r", "`n")
        if ($c -match '^\s*\[\[') { $table = '[[]]'; continue }
        if ($c -match '^\s*\[([^\[\]]+)\]\s*(#.*)?$') {
            $table = $Matches[1] -replace '[\s"'']', ''
            if ($table -ceq 'general' -and $general -lt 0) { $general = $i; $last = $i }
            continue
        }
        if ($key -lt 0 -and $table -ceq 'general' -and $c -cmatch '^\s*restore_session\s*=') { $key = $i }
        if ($key -lt 0 -and $table -eq '' -and $c -cmatch '^\s*general\s*\.\s*restore_session\s*=') { $key = $i }
        if ($table -ceq 'general' -and $c -notmatch '^\s*(#.*)?$') { $last = $i }
    }
    if ($key -ge 0) {
        $line = $lines[$key]
        $end = $line.Substring($line.TrimEnd("`r", "`n").Length)
        $m = [regex]::Match($line.Substring(0, $line.Length - $end.Length), '^([^=]*=[ \t]*)([^#]*?)([ \t]*(#.*)?)$')
        if ($m.Groups[2].Value -ceq 'false') { return @{ Status = 'off'; Text = $Text } }
        $lines[$key] = $m.Groups[1].Value + 'false' + $m.Groups[3].Value + $end
        return @{ Status = 'set'; Text = ($lines -join '') }
    }
    if ($general -ge 0) {
        if (-not $lines[$last].EndsWith("`n")) { $lines[$last] += $nl }
        $lines.Insert($last + 1, "restore_session = false$nl")
        return @{ Status = 'added'; Text = ($lines -join '') }
    }
    $out = $Text
    if ($out.Length -gt 0 -and -not $out.EndsWith("`n")) { $out += $nl }
    if ($out.Trim().Length -gt 0 -and -not $out.EndsWith("$nl$nl")) { $out += $nl }
    return @{ Status = 'added-table'; Text = ($out + "[general]${nl}restore_session = false$nl") }
}

# Update-WarpRestore: turns Warp's own session restore off in the settings file at Path.
# A missing or empty file means Warp has not been opened and onboarded yet, and Warp
# overwrites the file then, so it is left alone and the user is told to run setup again.
function Update-WarpRestore([string]$Path, [switch]$Check) {
    $what = "Warp's own session restore (restore_session under [general])"
    $read = Read-SettingsText $Path
    if (-not $read.Exists -or ($read.Valid -and $read.Text.Trim().Length -eq 0)) {
        return @("no Warp settings at $Path yet; $what was left as it is - open Warp once, then run setup again")
    }
    if (-not $read.Valid) { return @("WARNING: $Path is not UTF-8 text; $what was left as it is") }
    $r = Set-WarpRestoreOff $read.Text
    if ($r.Status -eq 'off') { return @("$what is already off in $Path") }
    if ($Check) { return @("would turn off $what in $Path") }
    $msgs = @()
    $bak = Write-SettingsText $Path $r.Text $read.Bom "$Path.bak-agent-menu"
    if ($bak) { $msgs += "saved the previous $Path as $bak" }
    $msgs += "turned off $what in $Path; restart Warp if it does not pick the change up"
    return $msgs
}

# --- A harness's settings JSON: the open-chat record's hook groups, as text splices.

# ConvertTo-PathKey: a path or a JSON text compared for the script path: lower case, every
# backslash (a Windows separator, or a JSON escape) a slash, runs of slashes one slash.
function ConvertTo-PathKey([string]$Text) { return (($Text.ToLowerInvariant() -replace '\\', '/') -replace '/{2,}', '/') }

# ConvertTo-JsonString: s as a JSON string token.
function ConvertTo-JsonString([string]$s) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    foreach ($ch in $s.ToCharArray()) {
        if ($ch -eq '"') { [void]$sb.Append('\"') }
        elseif ($ch -eq '\') { [void]$sb.Append('\\') }
        elseif ([int]$ch -lt 0x20) { [void]$sb.Append(('\u{0:x4}' -f [int]$ch)) }
        else { [void]$sb.Append($ch) }
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

# Get-JsonTokens: the tokens of a JSON text (strings, punctuation, bare scalars) as regex
# matches, or $null when anything but JSON whitespace lies between them.
function Get-JsonTokens([string]$Text) {
    $tokens = New-Object System.Collections.Generic.List[object]
    $pos = 0
    foreach ($m in [regex]::Matches($Text, '"(?:[^"\\]|\\.)*"|[{}\[\]:,]|[^ \t\r\n{}\[\]:,"]+')) {
        if ($m.Index -gt $pos -and $Text.Substring($pos, $m.Index - $pos) -notmatch '^[ \t\r\n]*\z') { return $null }
        $tokens.Add($m); $pos = $m.Index + $m.Length
    }
    if ($Text.Substring($pos) -notmatch '^[ \t\r\n]*\z') { return $null }
    return ,$tokens
}

# Skip-JsonValue: the index of the token after the value that starts at token T, or -1
# when the tokens there are not a JSON value.
function Skip-JsonValue($Tok, [int]$T) {
    if ($T -ge $Tok.Count) { return -1 }
    $v = $Tok[$T].Value
    if ($v -eq '{' -or $v -eq '[') {
        $close = if ($v -eq '{') { '}' } else { ']' }
        $T++
        if ($T -lt $Tok.Count -and $Tok[$T].Value -eq $close) { return $T + 1 }
        while ($true) {
            if ($v -eq '{') {
                if ($T + 1 -ge $Tok.Count -or $Tok[$T].Value[0] -ne '"' -or $Tok[$T + 1].Value -ne ':') { return -1 }
                $T += 2
            }
            $T = Skip-JsonValue $Tok $T
            if ($T -lt 0 -or $T -ge $Tok.Count) { return -1 }
            if ($Tok[$T].Value -eq ',') { $T++; continue }
            if ($Tok[$T].Value -eq $close) { return $T + 1 }
            return -1
        }
    }
    if ($v -in @('}', ']', ':', ',')) { return -1 }
    return $T + 1
}

# Get-JsonItems: the members of the (valid) object or array that opens at token T:
# @{ Close = <closing token>; Items = @(@{ Key; First; Value; End }) }, with the member's
# key token text (objects), its first token (the key for objects), its value's first token,
# and the token after the value.
function Get-JsonItems($Tok, [int]$T) {
    $isObject = $Tok[$T].Value -eq '{'
    $close = if ($isObject) { '}' } else { ']' }
    $items = @()
    $i = $T + 1
    if ($Tok[$i].Value -eq $close) { return @{ Close = $i; Items = $items } }
    while ($true) {
        $first = $i; $key = $null
        if ($isObject) { $key = $Tok[$i].Value; $i += 2 }
        $end = Skip-JsonValue $Tok $i
        $items += , @{ Key = $key; First = $first; Value = $i; End = $end }
        if ($Tok[$end].Value -eq ',') { $i = $end + 1 } else { return @{ Close = $end; Items = $items } }
    }
}

# Hook groups travel as depth-marked lines: one digit (the nesting depth, 0-9) and then the
# line's text, so they can be indented to match the file they go into.
function Add-JsonDepth([string[]]$Lines, [int]$By) { return @($Lines | ForEach-Object { [string]([int][string]$_[0] + $By) + $_.Substring(1) }) }
function New-JsonMember([string]$Key, [string]$Open, [string[]]$Body, [string]$Close) {
    return @("0$(ConvertTo-JsonString $Key): $Open") + (Add-JsonDepth $Body 1) + @("0$Close")
}
function Format-JsonLines([string[]]$Lines, [string]$Base, [string]$Unit, [string]$Nl, [bool]$Pretty) {
    if (-not $Pretty) { return (($Lines | ForEach-Object { $_.Substring(1) }) -join '') }
    return (($Lines | ForEach-Object { $Base + ($Unit * [int][string]$_[0]) + $_.Substring(1) }) -join $Nl)
}

# Add-JsonItem: Text with Lines added as the last member of the container whose opening
# token is Open (Items from Get-JsonItems). Pretty: on its own line, indented like the
# members already there (or one Unit in from the container's line when it is empty);
# a container written on one line, or a minified file, gets it inline.
function Add-JsonItem([string]$Text, $Tok, [int]$Open, $Items, [string[]]$Lines, [string]$Unit, [string]$Nl, [bool]$Pretty) {
    $openAt = $Tok[$Open].Index
    if ($Items.Items.Count -gt 0) {
        $lastTok = $Tok[$Items.Items[-1].End - 1]
        $at = $lastTok.Index + $lastTok.Length
        $gap = $Text.Substring($openAt + 1, $Tok[$Items.Items[0].First].Index - $openAt - 1)
        if ($Pretty -and $gap.Contains("`n")) {
            $base = $gap.Substring($gap.LastIndexOf([char]10) + 1)
            $insert = ',' + $Nl + (Format-JsonLines $Lines $base $Unit $Nl $true)
        } else {
            $insert = ',' + (Format-JsonLines $Lines '' '' '' $false)
        }
        return $Text.Substring(0, $at) + $insert + $Text.Substring($at)
    }
    $closeAt = $Tok[$Items.Close].Index
    if ($Pretty) {
        $lineStart = if ($openAt -gt 0) { $Text.LastIndexOf([char]10, $openAt - 1) + 1 } else { 0 }
        $outer = [regex]::Match($Text.Substring($lineStart, $openAt - $lineStart), '^[ \t]*').Value
        $insert = $Nl + (Format-JsonLines $Lines ($outer + $Unit) $Unit $Nl $true) + $Nl + $outer
    } else {
        $insert = Format-JsonLines $Lines '' '' '' $false
    }
    return $Text.Substring(0, $openAt + 1) + $insert + $Text.Substring($closeAt)
}

# Test-HookString: whether a hook's string, compared by ConvertTo-PathKey, holds Needle or
# matches Pattern (either may be empty).
function Test-HookString([string]$Value, [string]$Needle, [string]$Pattern) {
    $key = ConvertTo-PathKey $Value
    return [bool](($Needle -and $key.Contains((ConvertTo-PathKey $Needle))) -or ($Pattern -and $key -match $Pattern))
}

# Add-JsonHookGroup: @{ Status; Text } for adding Group (depth-marked lines) to the
# hooks.<Event> list of a settings JSON text. Status: present (a string in that list passes
# Test-HookString with Needle or Pattern; Text unchanged), added, or, with Text unchanged,
# invalid (not JSON), not-object (the text or its "hooks" is not an object) or not-array
# (hooks.<Event> is not a list). Empty text is an empty object; the result then ends with
# a line end. The indent unit is the top-level object's first member's (two spaces when
# it has none); the line end is CRLF when the text has one.
function Add-JsonHookGroup([string]$Text, [string]$Event, [string[]]$Group, [string]$Needle, [string]$Pattern = '') {
    $src = $Text; $new = $false
    if ($src -match '^[ \t\r\n]*\z') { $src = '{}'; $new = $true }
    $tok = Get-JsonTokens $src
    if ($null -eq $tok -or $tok.Count -eq 0 -or (Skip-JsonValue $tok 0) -ne $tok.Count) { return @{ Status = 'invalid'; Text = $Text } }
    if ($tok[0].Value -ne '{') { return @{ Status = 'not-object'; Text = $Text } }
    $nl = if ($src.Contains("`r`n")) { "`r`n" } else { "`n" }
    $top = Get-JsonItems $tok 0
    $unit = '  '; $pretty = $true
    if ($top.Items.Count -gt 0) {
        $gap = $src.Substring($tok[0].Index + 1, $tok[$top.Items[0].First].Index - $tok[0].Index - 1)
        if ($gap.Contains("`n")) { $unit = $gap.Substring($gap.LastIndexOf([char]10) + 1) } else { $pretty = $false }
    }
    $hooks = $null
    foreach ($it in $top.Items) { if ($it.Key -ceq '"hooks"') { $hooks = $it } }
    if ($null -eq $hooks) {
        $lines = New-JsonMember 'hooks' '{' (New-JsonMember $Event '[' $Group ']') '}'
        $out = Add-JsonItem $src $tok 0 $top $lines $unit $nl $pretty
    } else {
        if ($tok[$hooks.Value].Value -ne '{') { return @{ Status = 'not-object'; Text = $Text } }
        $h = Get-JsonItems $tok $hooks.Value
        $ev = $null
        foreach ($it in $h.Items) { if ($it.Key -ceq (ConvertTo-JsonString $Event)) { $ev = $it } }
        if ($null -eq $ev) {
            $out = Add-JsonItem $src $tok $hooks.Value $h (New-JsonMember $Event '[' $Group ']') $unit $nl $pretty
        } else {
            if ($tok[$ev.Value].Value -ne '[') { return @{ Status = 'not-array'; Text = $Text } }
            for ($i = $ev.Value; $i -lt $ev.End; $i++) {
                $v = $tok[$i].Value
                if ($v[0] -eq '"' -and (Test-HookString $v.Substring(1, $v.Length - 2) $Needle $Pattern)) { return @{ Status = 'present'; Text = $Text } }
            }
            $out = Add-JsonItem $src $tok $ev.Value (Get-JsonItems $tok $ev.Value) $Group $unit $nl $pretty
        }
    }
    if ($new) { $out += $nl }
    return @{ Status = 'added'; Text = $out }
}

# Set-JsonHookTimeout: @{ Status; Text; From } for raising, in the hooks.<Event> list of a
# settings JSON text, the "timeout" of each hook that passes Test-HookString with Needle or
# Pattern, where it is a number below Timeout. Status raised: only those numbers change, From
# holds what they were. Status kept, with Text unchanged: no such hook, none with a timeout
# below Timeout (a hook with no timeout has the harness's default), or not a settings object.
function Set-JsonHookTimeout([string]$Text, [string]$Event, [string]$Needle, [string]$Pattern, [int]$Timeout) {
    $kept = @{ Status = 'kept'; Text = $Text; From = @() }
    $tok = Get-JsonTokens $Text
    if ($null -eq $tok -or $tok.Count -eq 0 -or (Skip-JsonValue $tok 0) -ne $tok.Count -or $tok[0].Value -ne '{') { return $kept }
    $hooks = $null
    foreach ($it in (Get-JsonItems $tok 0).Items) { if ($it.Key -ceq '"hooks"') { $hooks = $it } }
    if ($null -eq $hooks -or $tok[$hooks.Value].Value -ne '{') { return $kept }
    $ev = $null
    foreach ($it in (Get-JsonItems $tok $hooks.Value).Items) { if ($it.Key -ceq (ConvertTo-JsonString $Event)) { $ev = $it } }
    if ($null -eq $ev -or $tok[$ev.Value].Value -ne '[') { return $kept }
    $low = @()
    foreach ($group in (Get-JsonItems $tok $ev.Value).Items) {
        if ($tok[$group.Value].Value -ne '{') { continue }
        foreach ($list in (Get-JsonItems $tok $group.Value).Items) {
            if ($list.Key -cne '"hooks"' -or $tok[$list.Value].Value -ne '[') { continue }
            foreach ($hook in (Get-JsonItems $tok $list.Value).Items) {
                if ($tok[$hook.Value].Value -ne '{') { continue }
                $ours = $false
                for ($i = $hook.Value; $i -lt $hook.End -and -not $ours; $i++) {
                    $v = $tok[$i].Value
                    if ($v[0] -eq '"' -and (Test-HookString $v.Substring(1, $v.Length - 2) $Needle $Pattern)) { $ours = $true }
                }
                if (-not $ours) { continue }
                foreach ($m in (Get-JsonItems $tok $hook.Value).Items) {
                    $n = 0.0
                    if ($m.Key -ceq '"timeout"' -and $m.End -eq $m.Value + 1 -and
                        [double]::TryParse($tok[$m.Value].Value, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n) -and
                        $n -lt $Timeout) { $low += $tok[$m.Value] }
                }
            }
        }
    }
    if ($low.Count -eq 0) { return $kept }
    $out = $Text
    for ($i = $low.Count - 1; $i -ge 0; $i--) { $out = $out.Substring(0, $low[$i].Index) + [string]$Timeout + $out.Substring($low[$i].Index + $low[$i].Length) }
    return @{ Status = 'raised'; Text = $out; From = @($low | ForEach-Object { $_.Value }) }
}

# --- A harness's config.toml: hook tables declared inline, as line edits (Codex).

# Split-TextLines: the lines of a text, each with its own line end (the last may have none).
function Split-TextLines([string]$Text) {
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($piece in [regex]::Split($Text, '(?<=\n)')) { $lines.Add($piece) }
    if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') { $lines.RemoveAt($lines.Count - 1) }
    return ,$lines
}

# Read-TomlHeader: for a table header line, @{ Array; Parts } (the dotted key's parts with
# quotes removed, so [hooks.state."a[0]:b"] is hooks / state / a[0]:b), else $null.
function Read-TomlHeader([string]$Line) {
    $s = $Line.TrimStart(' ', "`t")
    if (-not $s.StartsWith('[')) { return $null }
    $array = $s.StartsWith('[[')
    $i = if ($array) { 2 } else { 1 }
    $parts = @(); $cur = ''
    while ($i -lt $s.Length) {
        $c = $s[$i]
        if ($c -eq '"') {
            $j = $i + 1
            while ($j -lt $s.Length -and $s[$j] -ne '"') { if ($s[$j] -eq '\') { $j++ }; $j++ }
            if ($j -ge $s.Length) { return $null }
            $cur += $s.Substring($i + 1, $j - $i - 1); $i = $j + 1; continue
        }
        if ($c -eq "'") {
            $j = $s.IndexOf("'", $i + 1)
            if ($j -lt 0) { return $null }
            $cur += $s.Substring($i + 1, $j - $i - 1); $i = $j + 1; continue
        }
        if ($c -eq '.') { $parts += $cur.Trim(); $cur = ''; $i++; continue }
        if ($c -eq ']') {
            $parts += $cur.Trim()
            $rest = $s.Substring($i + 1)
            if ($array) { if (-not $rest.StartsWith(']')) { return $null }; $rest = $rest.Substring(1) }
            if ($rest -notmatch '^\s*(#.*)?$') { return $null }
            return @{ Array = $array; Parts = $parts }
        }
        $cur += $c; $i++
    }
    return $null
}

# ConvertFrom-TomlString: the text of a TOML string value (literal or basic; anything else
# as written).
function ConvertFrom-TomlString([string]$Value) {
    if ($Value.StartsWith("'''") -or $Value.StartsWith('"""')) { return $Value }
    if ($Value -match "^'([^']*)'") { return $Matches[1] }
    if ($Value -match '^"((?:[^"\\]|\\.)*)"') { return ($Matches[1] -replace '\\(.)', '$1') }
    return $Value
}

# ConvertTo-TomlString: s as a TOML literal string, or a basic string when it holds a quote
# or a line end.
function ConvertTo-TomlString([string]$s) {
    if ($s -notmatch "['`r`n]") { return "'$s'" }
    return '"' + (($s -replace '\\', '\\') -replace '"', '\"' -replace "`r", '\r' -replace "`n", '\n') + '"'
}

# Read-TomlHooks: what a config.toml holds for hooks under Event: @{ Inline (it declares
# hooks inline: a [[hooks.<Event>]] or [[hooks.<Event>.hooks]] table, an event key in
# [hooks], or a root hooks.<Event> key; [hooks.state...] trust tables do not count);
# Present (a command, command_windows or commandWindows string in Event's tables passes
# Test-HookString); Static (Event is declared as a key or a plain table, which an appended
# [[hooks.<Event>]] cannot extend); At (the line after which a new group goes: the last
# content line of Event's last table, else of the last hook table, else -1 for the end);
# Indent (the key indent the hook tables use); Lines; Nl }.
function Read-TomlHooks([string]$Text, [string]$Event, [string]$Needle, [string]$Pattern) {
    $lines = Split-TextLines $Text
    $r = @{ Inline = $false; Present = $false; Static = $false; At = -1; Indent = ''; Lines = $lines
            Nl = $(if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }) }
    $root = $true; $hooksTable = $false; $hooksArray = $false; $family = $false
    $indentSet = $false; $familyLast = -1; $hooksLast = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $c = $lines[$i].TrimEnd("`r", "`n")
        $h = Read-TomlHeader $c
        if ($null -ne $h) {
            $root = $false; $p = $h.Parts
            $hooksTable = (-not $h.Array) -and $p.Count -eq 1 -and $p[0] -ceq 'hooks'
            $hooksArray = $h.Array -and $p[0] -ceq 'hooks' -and ($p.Count -eq 2 -or ($p.Count -eq 3 -and $p[2] -ceq 'hooks'))
            $family = $p.Count -ge 2 -and $p[0] -ceq 'hooks' -and $p[1] -ceq $Event
            if ($hooksArray) { $r.Inline = $true; $hooksLast = $i }
            if ($family) { $familyLast = $i; if (-not $h.Array -and $p.Count -eq 2) { $r.Static = $true } }
            continue
        }
        if ($c -match '^\s*(#.*)?$') { continue }
        if ($family) { $familyLast = $i }
        if ($hooksArray) {
            $hooksLast = $i
            if (-not $indentSet) { $r.Indent = [regex]::Match($c, '^[ \t]*').Value; $indentSet = $true }
        }
        if ($hooksTable -and $c -cmatch '^\s*([A-Z][A-Za-z]*)\s*=') { $r.Inline = $true; if ($Matches[1] -ceq $Event) { $r.Static = $true } }
        if ($root -and $c -cmatch '^\s*hooks\s*\.\s*([A-Z][A-Za-z]*)\s*[.=]') { $r.Inline = $true; if ($Matches[1] -ceq $Event) { $r.Static = $true } }
        if ($family -and $c -cmatch '^\s*(command|command_windows|commandWindows)\s*=\s*(.*)$') {
            if (Test-HookString (ConvertFrom-TomlString $Matches[2]) $Needle $Pattern) { $r.Present = $true }
        }
    }
    $r.At = if ($familyLast -ge 0) { $familyLast } else { $hooksLast }
    return $r
}

# Add-TomlHookBlock: @{ Status; Text } for adding Block (lines: table headers and key
# lines, unindented) to a config.toml that declares hooks inline. Status: present, added,
# or not-array (Event is declared in a form a new [[hooks.<Event>]] table cannot extend;
# Text unchanged). The block goes after Event's last table (else after the last hook
# table), after a blank line, with the key indent the hook tables use.
function Add-TomlHookBlock([string]$Text, [string]$Event, [string[]]$Block, [string]$Needle, [string]$Pattern) {
    $r = Read-TomlHooks $Text $Event $Needle $Pattern
    if ($r.Present) { return @{ Status = 'present'; Text = $Text } }
    if ($r.Static) { return @{ Status = 'not-array'; Text = $Text } }
    $lines = $r.Lines; $nl = $r.Nl
    $new = @('') + @($Block | ForEach-Object { if ($_ -eq '' -or $_.StartsWith('[')) { $_ } else { $r.Indent + $_ } })
    $at = if ($r.At -ge 0) { $r.At } else { $lines.Count - 1 }
    if ($at -lt 0) { $new = $new[1..($new.Count - 1)] }
    elseif (-not $lines[$at].EndsWith("`n")) { $lines[$at] += $nl }
    $lines.Insert($at + 1, (($new | ForEach-Object { $_ + $nl }) -join ''))
    return @{ Status = 'added'; Text = ($lines -join '') }
}

# Set-TomlHookTimeout: @{ Status; Text; From } for raising, in a config.toml text, the
# timeout of each [[hooks.<Event>.hooks]] table whose command, command_windows or
# commandWindows string passes Test-HookString with Needle or Pattern, where it is a number
# below Timeout. Status raised: only those numbers change (the line's spacing, a trailing
# comment and its line end are kept), From holds what they were. Status kept, with Text
# unchanged: no such table, or none with a timeout below Timeout (a table with no timeout
# has the harness's default).
function Set-TomlHookTimeout([string]$Text, [string]$Event, [string]$Needle, [string]$Pattern, [int]$Timeout) {
    $lines = Split-TextLines $Text
    $low = @(); $handler = $false; $ours = $false; $times = @()
    for ($i = 0; $i -le $lines.Count; $i++) {
        $c = ''; $h = $null
        if ($i -lt $lines.Count) { $c = $lines[$i].TrimEnd("`r", "`n"); $h = Read-TomlHeader $c }
        if ($i -eq $lines.Count -or $null -ne $h) {
            if ($handler -and $ours) { $low += $times }
            if ($null -eq $h) { break }
            $p = $h.Parts
            $handler = $h.Array -and $p.Count -eq 3 -and $p[0] -ceq 'hooks' -and $p[1] -ceq $Event -and $p[2] -ceq 'hooks'
            $ours = $false; $times = @()
            continue
        }
        if (-not $handler) { continue }
        if ($c -cmatch '^\s*(command|command_windows|commandWindows)\s*=\s*(.*)$' -and (Test-HookString (ConvertFrom-TomlString $Matches[2]) $Needle $Pattern)) { $ours = $true }
        $m = [regex]::Match($c, '^([ \t]*timeout[ \t]*=[ \t]*)([-+]?[0-9]+(?:\.[0-9]+)?(?:[eE][-+]?[0-9]+)?)([ \t]*(?:#.*)?)$')
        $n = 0.0
        if ($m.Success -and [double]::TryParse($m.Groups[2].Value, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n) -and $n -lt $Timeout) {
            $times += @{ Line = $i; Pre = $m.Groups[1].Value; Value = $m.Groups[2].Value; Post = $m.Groups[3].Value + $lines[$i].Substring($c.Length) }
        }
    }
    if ($low.Count -eq 0) { return @{ Status = 'kept'; Text = $Text; From = @() } }
    foreach ($l in $low) { $lines[$l.Line] = $l.Pre + [string]$Timeout + $l.Post }
    return @{ Status = 'raised'; Text = ($lines -join ''); From = @($low | ForEach-Object { $_.Value }) }
}

# --- The open-chat record's hooks: which harnesses, which files, which events.

# Get-RecordHookTargets: one entry per harness whose own settings get the hooks - the
# folder that must exist (the harness has run on this machine), its JSON hooks file, its
# config.toml when hooks may be declared inline there (they are added there when it
# already declares some, so the harness keeps one source of hooks), how an installed hook
# is recognised (Needle: a string holding the script path; Pattern: a string matching),
# whether the harness asks the user to trust new hooks, and each event with its timeout in
# seconds (Raise: an installed hook's lower timeout is raised to it, in either file).
# Another harness is one more entry here, plus its hook shape in Get-RecordHookCommand.
# SessionStart gets 30 seconds in both harnesses: when several chats start at once (a restore
# after Warp starts, or Claude Code and Codex chats started together) each hook run can take
# many times its usual second. Codex's SessionEnd stays at 3, its maximum there. Codex ties a
# hook's trust to a hash that covers its timeout, so a raised Codex hook is skipped until the
# user trusts it again in /hooks; setup says so.
function Get-RecordHookTargets([string]$MenuDir) {
    $script = Join-Path $MenuDir 'restore-record.ps1'
    $claudeDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
    $codexDir = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
    return @(
        @{ Harness = 'claude'; Label = 'Claude Code'; Dir = $claudeDir; Json = (Join-Path $claudeDir 'settings.json'); Toml = ''
           Needle = $script; Pattern = ''; Trust = $false
           Events = @(@{ Name = 'SessionStart'; Timeout = 30; Raise = $true }, @{ Name = 'SessionEnd'; Timeout = 5 }) },
        @{ Harness = 'codex'; Label = 'Codex'; Dir = $codexDir; Json = (Join-Path $codexDir 'hooks.json'); Toml = (Join-Path $codexDir 'config.toml')
           Needle = ''; Pattern = 'restore-record\..* codex$'; Trust = $true
           Events = @(@{ Name = 'SessionStart'; Timeout = 30; Raise = $true }, @{ Name = 'SessionEnd'; Timeout = 3 }) }
    )
}

# Get-RecordHookCommand: the codex hook's command string - Windows PowerShell running the
# record script (its path quoted) with the harness name as its argument. Codex runs it
# through cmd.exe, so it is one string, not exec form.
function Get-RecordHookCommand([string]$Harness, [string]$ScriptPath) {
    return "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$ScriptPath`" $Harness"
}

# Get-RecordHookGroup: the hook group for one event as depth-marked lines. Claude Code: the
# record script run through Windows PowerShell in exec form (command plus args, so no
# shell quoting), the path with forward slashes. Codex: one command string.
function Get-RecordHookGroup([string]$Harness, [string]$ScriptPath, [int]$Timeout) {
    $lines = @('0{', '1"hooks": [', '2{', '3"type": "command",')
    if ($Harness -eq 'codex') {
        $lines += '3"command": ' + (ConvertTo-JsonString (Get-RecordHookCommand $Harness $ScriptPath)) + ','
    } else {
        $lines += @('3"command": "powershell.exe",', '3"args": [')
        $hookArgs = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', ($ScriptPath -replace '\\', '/'), $Harness)
        for ($i = 0; $i -lt $hookArgs.Count; $i++) {
            $lines += '4' + (ConvertTo-JsonString $hookArgs[$i]) + $(if ($i -lt $hookArgs.Count - 1) { ',' } else { '' })
        }
        $lines += '3],'
    }
    return $lines + @("3`"timeout`": $Timeout", '2}', '1]', '0}')
}

# Get-RecordHookTomlBlock: the same group as config.toml tables (Codex only).
function Get-RecordHookTomlBlock([string]$Harness, [string]$ScriptPath, [string]$Event, [int]$Timeout) {
    return @("[[hooks.$Event]]", '', "[[hooks.$Event.hooks]]", 'type = "command"',
        ('command = ' + (ConvertTo-TomlString (Get-RecordHookCommand $Harness $ScriptPath))), "timeout = $Timeout")
}

# Update-RecordHooks: adds the record's hooks for every harness in Get-RecordHookTargets,
# pointing at restore-record.ps1 in MenuDir. An event counts as done when either of the
# harness's files has its hook; an event marked Raise then has a lower timeout of its hook
# raised in whichever file holds it, reported on its own line (with an ACTION line when the
# harness asks the user to trust changed hooks). A harness whose folder does not exist is
# skipped with a note; a file setup cannot add to safely is left alone with a warning.
function Update-RecordHooks([string]$MenuDir, [switch]$Check) {
    $msgs = @()
    $script = Join-Path $MenuDir 'restore-record.ps1'
    foreach ($t in Get-RecordHookTargets $MenuDir) {
        $what = "the open-chat record's $($t.Label) hooks"
        if (-not (Test-Path -LiteralPath $t.Dir -PathType Container)) {
            $msgs += "no $($t.Label) folder at $($t.Dir); $what were not added - run setup again after $($t.Label) has started once"
            continue
        }
        $json = Read-SettingsText $t.Json
        $toml = if ($t.Toml) { Read-SettingsText $t.Toml } else { @{ Exists = $false; Text = ''; Bom = $false; Valid = $true } }
        if (-not $json.Valid) { $msgs += "WARNING: $($t.Json) is not UTF-8 text; $what were not added"; continue }
        if (-not $toml.Valid) { $msgs += "WARNING: $($t.Toml) is not UTF-8 text; $what were not added"; continue }
        $inToml = $toml.Exists -and (Read-TomlHooks $toml.Text '' '' '').Inline
        $file = if ($inToml) { $t.Toml } else { $t.Json }
        $read = if ($inToml) { $toml } else { $json }
        $text = $read.Text; $added = @(); $present = @(); $presentIn = @(); $bad = ''; $badEvent = ''
        foreach ($e in $t.Events) {
            if ($inToml -and $json.Exists -and (Add-JsonHookGroup $json.Text $e.Name @('0{}') $t.Needle $t.Pattern).Status -eq 'present') { $present += $e.Name; $presentIn += $t.Json; continue }
            if (-not $inToml -and $toml.Exists -and (Read-TomlHooks $toml.Text $e.Name $t.Needle $t.Pattern).Present) { $present += $e.Name; $presentIn += $t.Toml; continue }
            if ($inToml) { $r = Add-TomlHookBlock $text $e.Name (Get-RecordHookTomlBlock $t.Harness $script $e.Name $e.Timeout) $t.Needle $t.Pattern }
            else { $r = Add-JsonHookGroup $text $e.Name (Get-RecordHookGroup $t.Harness $script $e.Timeout) $t.Needle $t.Pattern }
            if ($r.Status -eq 'added') { $added += $e.Name; $text = $r.Text }
            elseif ($r.Status -eq 'present') { $present += $e.Name; $presentIn += $file }
            else { $bad = $r.Status; $badEvent = $e.Name; break }
        }
        if ($bad) {
            $why = if ($inToml) { "declares hooks.$badEvent in a form setup cannot add to" }
                   else { @{ 'invalid' = 'is not valid JSON'; 'not-object' = 'is not a JSON object with a "hooks" object'; 'not-array' = 'has a hooks entry that is not a list' }[$bad] }
            $msgs += "WARNING: $file $why; $what were not added - fix the file and run setup again"
            continue
        }
        # Raise a lower timeout where the hook is: the file setup adds to, or the other one.
        $otherFile = if ($inToml) { $t.Json } else { $t.Toml }
        $other = if ($inToml) { $json } else { $toml }
        $otherText = $other.Text
        $raised = @(); $raisedEvents = @()
        foreach ($e in $t.Events) {
            if (-not $e.Raise) { continue }
            foreach ($side in @('file', 'other')) {
                if ($side -eq 'other' -and -not $other.Exists) { continue }
                $isToml = ($side -eq 'file') -eq $inToml
                $src = if ($side -eq 'file') { $text } else { $otherText }
                $r = if ($isToml) { Set-TomlHookTimeout $src $e.Name $t.Needle $t.Pattern $e.Timeout } else { Set-JsonHookTimeout $src $e.Name $t.Needle $t.Pattern $e.Timeout }
                if ($r.Status -ne 'raised') { continue }
                if ($side -eq 'file') { $text = $r.Text; $where = $file } else { $otherText = $r.Text; $where = $otherFile }
                $raised += "the open-chat record's $($t.Label) $($e.Name) hook timeout from $(@($r.From | Select-Object -Unique) -join ', ') to $($e.Timeout) s in $where"
                if ($raisedEvents -notcontains $e.Name) { $raisedEvents += $e.Name }
            }
        }
        if ($added.Count -eq 0) { $msgs += "$what ($($present -join ', ')) are already in $((@($file, $t.Json, $t.Toml) | Where-Object { $presentIn -contains $_ } | Select-Object -Unique) -join ' and ')" }
        if ($added.Count -eq 0 -and $raised.Count -eq 0) { continue }
        $also = if ($present.Count -gt 0) { " ($($present -join ', ') was there already)" } else { '' }
        if ($Check) {
            if ($added.Count -gt 0) {
                $msgs += "would add $what ($($added -join ', ')) to $file$also"
                if ($t.Trust) { $msgs += "  $($t.Label) runs them only after the user trusts them in /hooks" }
            }
            foreach ($line in $raised) { $msgs += "would raise $line" }
            if ($raised.Count -gt 0 -and $t.Trust) { $msgs += "  $($t.Label) runs a raised hook only after the user trusts it again in /hooks" }
            continue
        }
        if ($text -cne $read.Text) {
            $bak = Write-SettingsText $file $text $read.Bom "$file.bak-agent-menu"
            if ($bak) { $msgs += "saved the previous $file as $bak" }
        }
        if ($otherText -cne $other.Text) {
            $bak = Write-SettingsText $otherFile $otherText $other.Bom "$otherFile.bak-agent-menu"
            if ($bak) { $msgs += "saved the previous $otherFile as $bak" }
        }
        if ($added.Count -gt 0) {
            $msgs += "added $what ($($added -join ', ')) to $file$also"
            if ($t.Trust) { $msgs += "ACTION: in $($t.Label), run /hooks and trust the open-chat record's hooks ($($added -join ', ')); $($t.Label) skips a new or changed hook until it is trusted" }
        }
        foreach ($line in $raised) { $msgs += "raised $line" }
        if ($raised.Count -gt 0 -and $t.Trust) { $msgs += "ACTION: in $($t.Label), run /hooks and trust the open-chat record's hooks ($($raisedEvents -join ', ')) again; a raised timeout changes a hook's hash, and $($t.Label) skips a changed hook until it is trusted" }
    }
    return $msgs
}
