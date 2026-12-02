<#
.SYNOPSIS
  restore-record - keeps the open-chat record: one small JSON file per chat that
  runs in a Warp tab, written from the chat's SessionStart and SessionEnd hooks.
  Windows PowerShell 5.1. The macOS and Linux twin is restore-record.sh.

.DESCRIPTION
  A harness runs it as a command hook with the hook's JSON on stdin and the harness
  name (claude | codex) as the only argument:
      powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File <menu folder>\restore-record.ps1 claude
  (Codex runs a hook command through cmd.exe /C, so the codex hook is the same line.)
  It reads session_id, cwd, hook_event_name, source (SessionStart) and reason
  (SessionEnd), writes <AGENT_MENU_DIR>\open-chats\<session id>.json, prints nothing
  and always exits 0, so it never blocks or slows a chat beyond its own run time.

  SessionStart records a chat only when it is a real chat in a Warp tab: the chat
  process (CLAUDE_PID for Claude Code, else the nearest claude or codex ancestor) has
  a Warp process above it and no other claude or codex process in between (a chat
  started from inside another chat's tool is skipped), and for Claude Code it is not
  a print session (CLAUDE_CODE_ENTRYPOINT sdk-*, or CLAUDE_CODE_SESSION_ATTENDED=0).
  The ancestry is walked from the hook's own process up to the first Warp process, in one
  process table (a single WMI Win32_Process query).

  Codex runs a chat's hooks in the process that holds the chat's session. That is the
  chat's own codex.exe only when Codex runs without its shared background server (the
  daemon_auto_start feature, on by default): with `--no-daemon`, or a launch the server
  cannot take, such as one with a `-c` override other than a feature flag. A session in
  the background server has `codex app-server` above its hooks, not the chat's tab: such a
  start is skipped, by its arguments where the ancestry has them, and otherwise because
  the walk finds another codex process (the chat that started the server) or no Warp
  process above it. Codex sends SessionStart with the chat's first prompt, not when the
  chat opens, and SessionEnd only when the chat is ended inside Codex.
  The record keeps the folder, the agent-menu entry (AGENT_MENU_ENTRY, set by the
  agent menu and the new-warp-chat launcher; the harness name when unset) and mode
  (AGENT_MENU_MODE), the first and last start, the chat and Warp process ids with
  their start times, and the end. A record that exists already (a resume or a
  compaction keeps the session id) keeps its first start and loses any earlier end;
  a new session id in a chat process that already has a record (after /clear, an
  in-chat /resume or a fork) takes that record's first start, so the tab keeps its
  place.

  After recording a chat, SessionStart runs the gone sweep (restore-due.ps1, beside this
  script, has the rule): the other chats recorded under the same Warp whose process is
  gone get end = now and end_reason `gone`. It reuses the walk's process table (the one
  query also reads each process's command line) and does nothing unless another record
  was last written more than the sweep's 60 s grace ago.

  SessionEnd only updates an existing record (end time and reason): no ancestry, so
  it fits the harness's short SessionEnd budget. A session without a record is left
  alone. Each file is written to a temp file and renamed into place, so readers never
  see half a file and the burst of SessionEnds at a Warp quit never shares a file.

  Times are UTC ISO-8601 with milliseconds. Nothing secret is read or written.

  Environment:
    AGENT_MENU_DIR               the agent-menu folder (default %LOCALAPPDATA%\agent-menu)
    AGENT_MENU_RECORD_LOG        a file to append one line per run to (debugging)
    AGENT_MENU_RECORD_ANCESTRY   tests only: a file standing in for the process
                                 ancestry, one `<pid><TAB><name><TAB><start><TAB><args>`
                                 line per process from the hook's parent upward
    AGENT_MENU_RECORD_PROCESSES  tests only: a file standing in for the process table, one
                                 `<pid><TAB><parent pid><TAB><name><TAB><start><TAB><args>`
                                 line per process, the first line being the hook's own
                                 process; the walk and the gone sweep run on it as on the
                                 live table (with an injected ancestry there is no table,
                                 and the sweep marks nothing)
#>
param([Parameter(Position = 0)][string]$Harness = '')

$script:runLog = ''
function Get-UtcStamp([datetime]$When) {
    return $When.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture)
}
function Write-RecordLog([string]$Text) {
    if (-not $env:AGENT_MENU_RECORD_LOG) { return }
    try { [IO.File]::AppendAllText($env:AGENT_MENU_RECORD_LOG, ('{0} {1} {2}' -f (Get-UtcStamp ([datetime]::UtcNow)), $Harness, $Text) + "`r`n") } catch { }
}

$recordKeys = @('version', 'session_id', 'harness', 'folder', 'entry', 'mode', 'first_start', 'last_start', 'last_start_source',
    'chat_pid', 'chat_start', 'warp_pid', 'warp_start', 'end', 'end_reason')

# --- JSON without a JSON library (loading one costs more than the rest of the run): the
# hook payload and the record are flat objects, and only top-level scalar fields are read.
# ConvertFrom-FlatJson returns @{ key = value } for every "key": scalar pair, the first
# one of each key winning: $null for null, an Int64 for a number, else the unescaped string.
$jsonPair = [regex]'"([A-Za-z0-9_]+)"\s*:\s*(?:(null)|(-?\d+)|"((?:[^"\\]|\\.)*)")'
function ConvertFrom-FlatJson([string]$Text) {
    $out = @{}
    foreach ($m in $jsonPair.Matches($Text)) {
        $k = $m.Groups[1].Value
        if ($out.ContainsKey($k)) { continue }
        if ($m.Groups[2].Success) { $out[$k] = $null }
        elseif ($m.Groups[3].Success) { $out[$k] = [int64]$m.Groups[3].Value }
        else { $out[$k] = [regex]::Unescape($m.Groups[4].Value) }
    }
    return $out
}
$controlChar = [regex]'[\x00-\x1f]'
function ConvertTo-JsonText($Value) {
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [int] -or $Value -is [long]) { return [string]$Value }
    $s = ([string]$Value).Replace('\', '\\').Replace('"', '\"')
    if ($controlChar.IsMatch($s)) { $s = $controlChar.Replace($s, { param($m) '\u{0:x4}' -f [int][char]$m.Value }) }
    return '"' + $s + '"'
}
# The record file, fixed key order, one key per line: the same text restore-record.sh writes.
function Write-ChatRecord([string]$Dir, [string]$Id, $Record) {
    $lines = [Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $recordKeys.Count; $i++) {
        $k = $recordKeys[$i]
        $sep = if ($i -lt $recordKeys.Count - 1) { ',' } else { '' }
        $lines.Add(('  "{0}": {1}{2}' -f $k, (ConvertTo-JsonText $Record[$k]), $sep))
    }
    $text = "{`n" + ($lines -join "`n") + "`n}`n"
    $file = [IO.Path]::Combine($Dir, "$Id.json")
    $tmp = [IO.Path]::Combine($Dir, ".$Id.$PID.tmp")
    [IO.File]::WriteAllText($tmp, $text, [Text.UTF8Encoding]::new($false))
    for ($try = 0; ; $try++) {
        try {
            if ([IO.File]::Exists($file)) { [IO.File]::Replace($tmp, $file, [NullString]::Value) } else { [IO.File]::Move($tmp, $file) }
            return
        } catch {
            if ($try -ge 4) { try { [IO.File]::Delete($tmp) } catch { }; throw }
            [Threading.Thread]::Sleep(25)
        }
    }
}
function Read-ChatRecord([string]$File) {
    try {
        $text = [IO.File]::ReadAllText($File)
        if (-not $text.TrimStart().StartsWith('{')) { return $null }
        return (ConvertFrom-FlatJson $text)
    } catch { return $null }
}

# --- The ancestry: one entry per process from this script's parent up to the first Warp
# process (at most 64), each @{ Pid; Name; Start (UTC DateTime or $null); Args }.
# The process table is one WMI query (Win32_Process through System.Management, which needs
# no module load, unlike the CIM cmdlets). A WMI query costs about the same whether it returns
# one process or all of them, so one query beats one per step of the walk; only the processes
# on the chain have their parent, name and start read. A parent that started after its child
# is a reused process id (the real parent is gone): the walk stops there. The query also reads
# each process's command line, for the gone sweep (it costs no measurable time more); the walk
# itself never reads it, so a live entry's Args stays empty. The table is kept in
# $script:processTable for the sweep ($null with an injected ancestry).
$script:processTable = $null
function ConvertFrom-WmiDate($Text) {
    # yyyymmddHHMMSS.mmmmmm and the offset from UTC in minutes: the local start time as WMI
    # rendered it, so the offset gives the exact UTC time, even in a daylight-saving change.
    if ([string]$Text -notmatch '^(\d{14}\.\d{6})([+-]\d{3})$') { return $null }
    $local = [datetime]::ParseExact($Matches[1], 'yyyyMMddHHmmss.ffffff', [Globalization.CultureInfo]::InvariantCulture)
    return [datetime]::SpecifyKind($local.AddMinutes(-[int]$Matches[2]), [DateTimeKind]::Utc)
}
function ConvertFrom-IsoStart([string]$Text) {
    if ($Text -notmatch '^\d{4}-') { return $null }
    return [datetime]::Parse($Text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]'AdjustToUniversal, AssumeUniversal')
}
# Get-ProcessEntry: @{ Parent; Name; Start; StartMs; Args; CommandLine } for a process in the
# table, or $null. A live table holds the WMI objects; an entry is read from its object the
# first time. StartMs and CommandLine are the shape restore-due's sweep reads.
function ConvertTo-StartMs($Start) {
    if ($null -eq $Start) { return $null }
    return [int64](($Start.Ticks - 621355968000000000) / 10000)
}
function Get-ProcessEntry($Table, [int64]$Id) {
    $p = $Table[$Id]
    if ($null -eq $p -or $p -is [hashtable]) { return $p }
    $start = ConvertFrom-WmiDate $p['CreationDate']
    $e = @{ Parent = [int64]$p['ParentProcessId']; Name = [string]$p['Name']; Start = $start; StartMs = (ConvertTo-StartMs $start); Args = ''; CommandLine = [string]$p['CommandLine'] }
    $Table[$Id] = $e
    return $e
}
function Get-Ancestry {
    $chain = [Collections.Generic.List[object]]::new()
    if ($env:AGENT_MENU_RECORD_ANCESTRY) {
        foreach ($line in [IO.File]::ReadAllLines($env:AGENT_MENU_RECORD_ANCESTRY)) {
            if ($line.Trim() -eq '') { continue }
            $f = $line.Split("`t")
            $start = $null
            if ($f.Count -gt 2) { $start = ConvertFrom-IsoStart $f[2] }
            $chain.Add(@{ Pid = [int64]$f[0]; Name = $f[1]; Start = $start; Args = $(if ($f.Count -gt 3) { $f[3] } else { '' }) })
        }
        return , $chain
    }
    $table = @{}
    $cur = [int64]$PID
    if ($env:AGENT_MENU_RECORD_PROCESSES) {
        $cur = -1
        foreach ($line in [IO.File]::ReadAllLines($env:AGENT_MENU_RECORD_PROCESSES)) {
            $f = $line.Split("`t")
            if ($f.Count -lt 2 -or $f[0] -notmatch '^\d+$' -or $f[1] -notmatch '^\d+$') { continue }
            if ($cur -lt 0) { $cur = [int64]$f[0] }
            $start = $null; if ($f.Count -gt 3) { $start = ConvertFrom-IsoStart $f[3] }
            $procArgs = ''; if ($f.Count -gt 4) { $procArgs = $f[4] }
            $table[[int64]$f[0]] = @{ Parent = [int64]$f[1]; Name = $(if ($f.Count -gt 2) { $f[2] } else { '' })
                Start = $start; StartMs = (ConvertTo-StartMs $start); Args = $procArgs; CommandLine = $procArgs }
        }
    } else {
        foreach ($p in ([wmisearcher]'SELECT ProcessId, ParentProcessId, Name, CreationDate, CommandLine FROM Win32_Process').Get()) { $table[[int64]$p['ProcessId']] = $p }
    }
    if ($table.Count -gt 0) { $script:processTable = $table }
    $child = Get-ProcessEntry $table $cur
    for ($n = 0; $n -lt 64 -and $null -ne $child; $n++) {
        $parentId = $child.Parent
        if ($parentId -eq $cur) { break }
        $parent = Get-ProcessEntry $table $parentId
        if ($null -eq $parent) { break }
        if ($null -ne $parent.Start -and $null -ne $child.Start -and $parent.Start -gt $child.Start) { break }     # a reused pid
        $entry = @{ Pid = $parentId; Name = $parent.Name; Start = $parent.Start; Args = $parent.Args }
        $chain.Add($entry)
        if ((Get-ProcessKind $entry) -eq 'warp') { break }
        $cur = $parentId
        $child = $parent
    }
    return , $chain
}

# What a process is: claude | codex | warp | '' (anything else). A node or bun process
# counts as an agent when its arguments name the agent's package (live snapshots carry no
# arguments, so only an injected ancestry can show one on Windows).
function Get-ProcessKind($Proc) {
    $n = ([IO.Path]::GetFileName([string]$Proc.Name)).ToLowerInvariant()
    if ($n.EndsWith('.exe')) { $n = $n.Substring(0, $n.Length - 4) }
    if ($n -eq 'claude' -or $n -eq 'codex') { return $n }
    if ($n -eq 'node' -or $n -eq 'bun') {
        if ($Proc.Args -match '@anthropic-ai[\\/]claude-code') { return 'claude' }
        if ($Proc.Args -match '@openai[\\/]codex') { return 'codex' }
        return ''
    }
    if ($n.StartsWith('warp') -or ([string]$Proc.Args -match 'Warp[^/\\]*\.app[/\\]')) { return 'warp' }
    return ''
}
function Test-Wrapper($Proc) {
    $n = ([IO.Path]::GetFileName([string]$Proc.Name)).ToLowerInvariant()
    return ($n -eq 'node' -or $n -eq 'node.exe' -or $n -eq 'bun' -or $n -eq 'bun.exe')
}
# Codex's shared background server, `codex app-server` (`--managed-daemon` when the chat
# started it): its sessions belong to whichever chat is connected, not to one tab.
function Test-CodexServer($Proc) {
    $a = [string]$Proc.Args
    return ($a -match '(^|\s)--managed-daemon(\s|$)' -or $a -match '^\s*(?:"[^"]*"|\S+)\s+app-server(\s|$)')
}

function Invoke-SessionStart($Payload, [string]$Dir, [string]$Id, [datetime]$Now) {
    if ($Harness -eq 'claude') {
        $entryPoint = '' + $env:CLAUDE_CODE_ENTRYPOINT
        if ($entryPoint -like 'sdk*' -or $env:CLAUDE_CODE_SESSION_ATTENDED -eq '0') { return 'skipped: print session' }
    }
    $chain = Get-Ancestry
    # The chat process: CLAUDE_PID when it is an ancestor, else the nearest process of the harness.
    $chat = -1
    if ($Harness -eq 'claude' -and $env:CLAUDE_PID) {
        for ($i = 0; $i -lt $chain.Count; $i++) { if ([string]$chain[$i].Pid -eq $env:CLAUDE_PID.Trim()) { $chat = $i; break } }
    }
    if ($chat -lt 0) {
        for ($i = 0; $i -lt $chain.Count; $i++) { if ((Get-ProcessKind $chain[$i]) -eq $Harness) { $chat = $i; break } }
    }
    if ($chat -lt 0) { return 'skipped: no chat process' }
    $chatProc = $chain[$chat]
    if ($Harness -eq 'codex' -and (Test-CodexServer $chatProc)) { return 'skipped: the chat runs in Codex''s shared background server (launch it with --no-daemon)' }
    $j = $chat + 1
    # A node or bun wrapper right above the chat (an npm launcher) is part of the chat.
    while ($j -lt $chain.Count -and (Get-ProcessKind $chain[$j]) -eq $Harness -and (Test-Wrapper $chain[$j])) { $j++ }
    $warp = $null
    for (; $j -lt $chain.Count; $j++) {
        $kind = Get-ProcessKind $chain[$j]
        if ($kind -eq 'claude' -or $kind -eq 'codex') { return "skipped: nested under $($chain[$j].Name) $($chain[$j].Pid)" }
        if ($kind -eq 'warp') { $warp = $chain[$j]; break }
    }
    if ($null -eq $warp) { return 'skipped: no Warp process above the chat' }

    $nowText = Get-UtcStamp $Now
    $chatStart = $null; if ($chatProc.Start) { $chatStart = Get-UtcStamp $chatProc.Start }
    $warpStart = $null; if ($warp.Start) { $warpStart = Get-UtcStamp $warp.Start }
    $file = [IO.Path]::Combine($Dir, "$Id.json")
    $old = $null
    if ([IO.File]::Exists($file)) { $old = Read-ChatRecord $file }
    $first = $nowText
    if ($null -ne $old -and $old['first_start']) {
        $first = [string]$old['first_start']
    } elseif ($chatStart -and [IO.Directory]::Exists($Dir)) {
        # A new id in a chat process that already has a record keeps the tab's place.
        $since = $chatProc.Start.AddSeconds(-1)
        foreach ($f in [IO.Directory]::GetFiles($Dir, '*.json')) {
            if ([IO.File]::GetLastWriteTimeUtc($f) -lt $since) { continue }
            $r = Read-ChatRecord $f
            if ($null -eq $r -or [string]$r['session_id'] -eq $Id) { continue }
            if ([string]$r['chat_pid'] -eq [string]$chatProc.Pid -and [string]$r['chat_start'] -eq $chatStart -and $r['first_start'] -and [string]::CompareOrdinal([string]$r['first_start'], $first) -lt 0) {
                $first = [string]$r['first_start']
            }
        }
    }
    $entry = ('' + $env:AGENT_MENU_ENTRY).Trim()
    if (-not $entry) { $entry = $Harness }
    $mode = ('' + $env:AGENT_MENU_MODE).Trim()
    if (-not $mode) { $mode = $null }
    $record = @{
        version = 1; session_id = $Id; harness = $Harness; folder = $Payload.cwd; entry = $entry; mode = $mode
        first_start = $first; last_start = $nowText; last_start_source = $Payload.source
        chat_pid = [int64]$chatProc.Pid; chat_start = $chatStart; warp_pid = [int64]$warp.Pid; warp_start = $warpStart
        end = $null; end_reason = $null
    }
    if (-not [IO.Directory]::Exists($Dir)) { [void][IO.Directory]::CreateDirectory($Dir) }
    Write-ChatRecord $Dir $Id $record
    try { Invoke-StartSweep $Dir $warp $Now } catch { $script:runLog += "; sweep failed: $($_.Exception.Message)" }
    if ($null -ne $old) { return "updated (source $($Payload.source))" }
    return "recorded (source $($Payload.source))"
}

# The gone sweep for the Warp this chat runs in (restore-due.ps1 has the rule), on the walk's
# own process table. restore-due.ps1 is loaded only when some other record was last written
# before the sweep's grace began: a record written since cannot be due a mark (a start, a
# reopen stamp or an end rewrote it).
$sweepGraceMs = 60000     # restore-due.ps1's GoneGraceMs
function Invoke-StartSweep([string]$Dir, $Warp, [datetime]$Now) {
    if ($null -eq $script:processTable -or $null -eq $Warp.Start) { return }
    $due = [IO.Path]::Combine($PSScriptRoot, 'restore-due.ps1')
    if (-not [IO.File]::Exists($due)) { return }
    $limit = $Now.AddMilliseconds(-$sweepGraceMs)
    $older = $false
    foreach ($f in [IO.Directory]::GetFiles($Dir, '*.json')) { if ([IO.File]::GetLastWriteTimeUtc($f) -le $limit) { $older = $true; break } }
    if (-not $older) { return }
    . $due
    $marked = @(Invoke-GoneSweep @(Read-OpenChats $Dir) @{ Pid = [int64]$Warp.Pid; StartMs = (ConvertTo-StartMs $Warp.Start) } $script:processTable (ConvertTo-StartMs $Now))
    if ($marked.Count -gt 0) { $script:runLog += "; marked gone: $(@($marked | ForEach-Object { $_.session_id }) -join ' ')" }
}

function Invoke-SessionEnd($Payload, [string]$Dir, [string]$Id, [datetime]$Now) {
    $file = [IO.Path]::Combine($Dir, "$Id.json")
    if (-not [IO.File]::Exists($file)) { return 'no record' }
    $record = Read-ChatRecord $file
    if ($null -eq $record) { return 'unreadable record left as it is' }
    $record['end'] = Get-UtcStamp $Now
    $record['end_reason'] = $Payload.reason
    Write-ChatRecord $Dir $Id $record
    return "ended ($($Payload.reason))"
}

try {
    $now = [datetime]::UtcNow
    if ($Harness -ne 'claude' -and $Harness -ne 'codex') { Write-RecordLog "unknown harness '$Harness'"; exit 0 }
    if (-not [Console]::IsInputRedirected) { exit 0 }
    $raw = [IO.StreamReader]::new([Console]::OpenStandardInput(), [Text.UTF8Encoding]::new($false)).ReadToEnd()
    $raw = $raw.Trim()
    if (-not ($raw.StartsWith('{') -and $raw.EndsWith('}'))) { Write-RecordLog 'stdin is not a JSON object'; exit 0 }
    $payload = ConvertFrom-FlatJson $raw
    $id = '' + $payload.session_id
    $hookEvent = '' + $payload.hook_event_name
    if ($id -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$') { Write-RecordLog "$hookEvent no usable session_id"; exit 0 }
    if ($env:AGENT_MENU_DIR) { $menuDir = $env:AGENT_MENU_DIR } else { $menuDir = [IO.Path]::Combine($env:LOCALAPPDATA, 'agent-menu') }
    $dir = [IO.Path]::Combine($menuDir, 'open-chats')
    if ($hookEvent -eq 'SessionStart') { $outcome = Invoke-SessionStart $payload $dir $id $now }
    elseif ($hookEvent -eq 'SessionEnd') { $outcome = Invoke-SessionEnd $payload $dir $id $now }
    else { $outcome = 'ignored' }
    Write-RecordLog "$hookEvent $id $outcome$script:runLog"
} catch {
    Write-RecordLog "error: $($_.Exception.Message)"
}
exit 0
