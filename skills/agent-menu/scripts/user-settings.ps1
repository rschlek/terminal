<#
.SYNOPSIS
  The changes the agent-menu setup makes to the user's own settings files (Windows),
  dot-sourced by setup.ps1 and by the tests. The bash twin is user-settings.sh.

.DESCRIPTION
  - Warp's settings.toml gets `restore_session = false` under [general], so Warp's own
    session restore does not reopen windows and tabs next to the agent menu's restore
    (Update-WarpRestore, built on Set-WarpRestoreOff).
  - Each harness listed in Get-RecordHookTargets gets the open-chat record's SessionStart
    and SessionEnd hooks in its own settings file (Update-RecordHooks, built on
    Add-JsonHookGroup). A hook counts as present when any string in that event's list
    holds the script path, compared without regard to slash direction or case.

  Both edits are splices: the rest of the file is kept byte for byte (key order,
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

# Add-JsonHookGroup: @{ Status; Text } for adding Group (depth-marked lines) to the
# hooks.<Event> list of a settings JSON text. Status: present (a string in that list holds
# Needle, compared by ConvertTo-PathKey; Text unchanged), added, or, with Text unchanged,
# invalid (not JSON), not-object (the text or its "hooks" is not an object) or not-array
# (hooks.<Event> is not a list). Empty text is an empty object; the result then ends with
# a line end. The indent unit is the top-level object's first member's (two spaces when
# it has none); the line end is CRLF when the text has one.
function Add-JsonHookGroup([string]$Text, [string]$Event, [string[]]$Group, [string]$Needle) {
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
            $lastTok = $tok[$ev.End - 1]
            $span = $src.Substring($tok[$ev.Value].Index, $lastTok.Index + $lastTok.Length - $tok[$ev.Value].Index)
            if ((ConvertTo-PathKey $span).Contains((ConvertTo-PathKey $Needle))) { return @{ Status = 'present'; Text = $Text } }
            $out = Add-JsonItem $src $tok $ev.Value (Get-JsonItems $tok $ev.Value) $Group $unit $nl $pretty
        }
    }
    if ($new) { $out += $nl }
    return @{ Status = 'added'; Text = $out }
}

# --- The open-chat record's hooks: which harnesses, which files, which events.

# Get-RecordHookTargets: one entry per harness whose own settings get the hooks - the
# folder that must exist (the harness has run on this machine), its settings file, and
# each event with its timeout in seconds. A second harness is one more entry here, plus
# its hook shape in Get-RecordHookGroup if that differs.
function Get-RecordHookTargets {
    $claudeDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
    return @(
        @{ Harness = 'claude'; Label = 'Claude Code'; Dir = $claudeDir; File = (Join-Path $claudeDir 'settings.json')
           Events = @(@{ Name = 'SessionStart'; Timeout = 10 }, @{ Name = 'SessionEnd'; Timeout = 5 }) }
    )
}

# Get-RecordHookGroup: the hook group for one event, as depth-marked lines - the record
# script run through Windows PowerShell in exec form (command plus args, so no shell
# quoting), the path with forward slashes, the harness name as its argument.
function Get-RecordHookGroup([string]$Harness, [string]$ScriptPath, [int]$Timeout) {
    $lines = @('0{', '1"hooks": [', '2{', '3"type": "command",', '3"command": "powershell.exe",', '3"args": [')
    $hookArgs = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', ($ScriptPath -replace '\\', '/'), $Harness)
    for ($i = 0; $i -lt $hookArgs.Count; $i++) {
        $lines += '4' + (ConvertTo-JsonString $hookArgs[$i]) + $(if ($i -lt $hookArgs.Count - 1) { ',' } else { '' })
    }
    return $lines + @('3],', "3`"timeout`": $Timeout", '2}', '1]', '0}')
}

# Update-RecordHooks: adds the record's hooks for every harness in Get-RecordHookTargets,
# pointing at restore-record.ps1 in MenuDir. A harness whose folder does not exist is
# skipped with a note; a settings file that is not a JSON object is left alone with a
# warning.
function Update-RecordHooks([string]$MenuDir, [switch]$Check) {
    $msgs = @()
    $script = Join-Path $MenuDir 'restore-record.ps1'
    foreach ($t in Get-RecordHookTargets) {
        $what = "the open-chat record's $($t.Label) hooks"
        if (-not (Test-Path -LiteralPath $t.Dir -PathType Container)) {
            $msgs += "no $($t.Label) folder at $($t.Dir); $what were not added - run setup again after $($t.Label) has started once"
            continue
        }
        $read = Read-SettingsText $t.File
        if (-not $read.Valid) { $msgs += "WARNING: $($t.File) is not UTF-8 text; $what were not added"; continue }
        $text = $read.Text; $added = @(); $present = @(); $bad = ''
        foreach ($e in $t.Events) {
            $r = Add-JsonHookGroup $text $e.Name (Get-RecordHookGroup $t.Harness $script $e.Timeout) $script
            if ($r.Status -eq 'added') { $added += $e.Name; $text = $r.Text }
            elseif ($r.Status -eq 'present') { $present += $e.Name }
            else { $bad = $r.Status; break }
        }
        if ($bad) {
            $why = @{ 'invalid' = 'is not valid JSON'; 'not-object' = 'is not a JSON object with a "hooks" object'; 'not-array' = 'has a hooks entry that is not a list' }[$bad]
            $msgs += "WARNING: $($t.File) $why; $what were not added - fix the file and run setup again"
            continue
        }
        if ($added.Count -eq 0) { $msgs += "$what ($($present -join ', ')) are already in $($t.File)"; continue }
        $also = if ($present.Count -gt 0) { " ($($present -join ', ') was there already)" } else { '' }
        if ($Check) { $msgs += "would add $what ($($added -join ', ')) to $($t.File)$also"; continue }
        $bak = Write-SettingsText $t.File $text $read.Bom "$($t.File).bak-agent-menu"
        if ($bak) { $msgs += "saved the previous $($t.File) as $bak" }
        $msgs += "added $what ($($added -join ', ')) to $($t.File)$also"
    }
    return $msgs
}
