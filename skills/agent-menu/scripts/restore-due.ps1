<#
.SYNOPSIS
  restore-due - picks which recorded chats are due back when Warp starts fresh. It reads
  the open-chat record that restore-record.ps1 keeps and prints the chats to reopen, in
  the order they were first opened. Windows PowerShell 5.1. The macOS and Linux twin is
  restore-due.sh and prints the same lines.

.DESCRIPTION
      restore-due.ps1 -WarpPid <pid> -WarpStart <start> [-LatestOnly] [-Prune] [-Explain]

  -WarpPid and -WarpStart name the Warp instance running now: the warp.exe process id and
  its start time in UTC ISO-8601 (yyyy-MM-ddTHH:mm:ss.fffZ, the form the record uses).
  Chats recorded under it are running or already reopened, so they are never due. The rule
  for the earlier instances is in references/menu-details.md, "Which chats are due back".

  -LatestOnly, which the menu's first restore passes, keeps only the chats due from the
  earlier Warp instance that was active last; the chats due from older instances get the
  verdict `older` and are pruned with the closed ones, so a first restore does not reopen
  every quit of the last 30 days.

  Output: one line per due chat, the earliest first start first,
      <session id> TAB <harness> TAB <folder> TAB <entry> TAB <mode, empty when none>
  With -Explain, one line per record instead, in the same order, then one per file that is
  not a record:
      <due|closed|current|superseded|older|expired|skipped> TAB <session id or file name> TAB <why>
  Run as a process (powershell.exe -File) the lines are UTF-8 with LF line ends; called from
  PowerShell they are strings. A PowerShell caller can dot-source the script instead and use
  the functions below, which return the records as objects.

  Without -Prune it only reads. -Prune, which the restore passes once per fresh Warp start,
  then tidies the earlier instances' records on the same verdicts: it deletes the closed,
  superseded, older and expired ones and clears the end of each due one, so a chat that does
  not come back is still due at the next start. Records under the current instance and files
  that are not records are never touched. Exit code 0, or 2 on a bad argument.

  Dot-sourced (. restore-due.ps1) it defines these functions and runs nothing:
    Read-OpenChats [[-Dir] <open-chats folder>]
        the records; files that are not records are skipped
    Get-ChatTabs [-Records] <records>
        one record per tab, the newest session id of each chat process; sets
        superseded_by on the others
    Test-SameProcess <pid> <start ms> <pid> <start ms>
        whether two (pid, start) pairs name one process
    Get-ChatVerdicts <records> <warp pid> <warp start ms> [-LatestOnly]
        every record with its verdict and reason, in first-start order
    Get-DueChats <records> <warp pid> <warp start ms> [-LatestOnly]
        the due records, in first-start order
    Invoke-ChatPrune <verdicts>
        the -Prune step
    ConvertTo-EpochMs <ISO-8601 text>
        milliseconds since 1970, or $null
  A record object has the record's keys (session_id, harness, folder, entry, mode,
  first_start, last_start, end, end_reason, chat_pid, warp_pid) plus first_ms, last_ms,
  chat_start_ms, warp_start_ms and end_ms ($null when absent), file, superseded_by, verdict
  and reason. mode is '' when the record has none; entry falls back to the harness.

  Environment:
    AGENT_MENU_DIR   the agent-menu folder (default %LOCALAPPDATA%\agent-menu); the records
                     are in its open-chats folder
#>
param(
    [string]$WarpPid = '',
    [string]$WarpStart = '',
    [switch]$LatestOnly,
    [switch]$Prune,
    [switch]$Explain
)

# The burst window. The ends that fall within this many milliseconds of an earlier Warp's
# last end are one burst: the last thing that happened before that Warp went away. The
# laptop close test measured a quit ending three chats within 0.3 s and a window close
# within 25 ms; five SessionEnds at once took about 0.55 s of wall time under the record
# script, since each hook starts its own PowerShell, so the spread grows with the number of
# chats and with a busy machine. A tab's X fires its SessionEnd 1 to 2 s after the click,
# and in a live test a chat closed with its X ended 22 s before the quit burst. 5 s is about
# nine times the widest measured spread and still well inside that 22 s gap. A tab closed
# less than 5 s before a quit comes back, which costs one click; a window too narrow would
# leave out a chat of the quit, which is the failure that matters.
$script:BurstWindowMs = 5000
# A record of an earlier Warp last active longer ago than this, counted back from the
# current Warp's start, is expired and deleted on -Prune, due or not: Claude Code keeps a
# chat's transcript for 30 days by default (cleanupPeriodDays), and cannot resume it after.
$script:MaxAgeDays = 30
# Two start times of one process can differ a little: restore-record.sh records whole
# seconds (from `ps -o lstart`) while a caller may pass milliseconds. One process id with
# starts this close is one process; a reused id belongs to a process that started later.
$script:SameStartToleranceMs = 2000

# --- JSON without a JSON library, as in restore-record.ps1: a record is a flat object, and
# only top-level scalar fields are read. The first "key": scalar pair of each key wins:
# $null for null, an Int64 for a number, else the unescaped string.
$script:jsonPair = [regex]'"([A-Za-z0-9_]+)"\s*:\s*(?:(null)|(-?\d+)|"((?:[^"\\]|\\.)*)")'
function ConvertFrom-FlatJson([string]$Text) {
    $out = @{}
    foreach ($m in $script:jsonPair.Matches($Text)) {
        $k = $m.Groups[1].Value
        if ($out.ContainsKey($k)) { continue }
        if ($m.Groups[2].Success) { $out[$k] = $null }
        elseif ($m.Groups[3].Success) { $out[$k] = [int64]$m.Groups[3].Value }
        else { $out[$k] = [regex]::Unescape($m.Groups[4].Value) }
    }
    return $out
}

$script:isoTime = [regex]'^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.(\d{1,9}))?Z$'
function ConvertTo-EpochMs($Text) {
    if ($Text -isnot [string]) { return $null }
    $m = $script:isoTime.Match($Text)
    if (-not $m.Success) { return $null }
    $g = $m.Groups
    try {
        $t = [datetime]::new([int]$g[1].Value, [int]$g[2].Value, [int]$g[3].Value, [int]$g[4].Value, [int]$g[5].Value, [int]$g[6].Value, [DateTimeKind]::Utc)
    } catch { return $null }
    $ms = 0
    if ($g[7].Success) { $ms = [int](($g[7].Value + '00').Substring(0, 3)) }
    return [int64](($t.Ticks - 621355968000000000) / 10000) + $ms
}

function Get-OpenChatsDir {
    if ($env:AGENT_MENU_DIR) { $menuDir = $env:AGENT_MENU_DIR } else { $menuDir = [IO.Path]::Combine($env:LOCALAPPDATA, 'agent-menu') }
    return [IO.Path]::Combine($menuDir, 'open-chats')
}
function Get-OpenChatFiles([string]$Dir) {
    if (-not [IO.Directory]::Exists($Dir)) { return @() }
    $files = [IO.Directory]::GetFiles($Dir, '*.json')
    [Array]::Sort($files, [StringComparer]::Ordinal)
    return $files
}

# --- Reading one record file. Always returns an object; problem is $null for a record and
# says why for a file that is not one (it is then skipped, and never pruned).
$script:sessionIdPattern = '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'
$script:tabOrLineBreak = [regex]'[\t\r\n]'
function New-ChatRecord([string]$File) {
    return [pscustomobject]@{
        session_id = $null; harness = $null; folder = $null; entry = $null; mode = ''
        first_start = $null; last_start = $null; end = $null; end_reason = $null
        chat_pid = $null; warp_pid = $null
        first_ms = $null; last_ms = $null; chat_start_ms = $null; warp_start_ms = $null; end_ms = $null
        file = $File; text = $null; problem = $null; superseded_by = $null; verdict = $null; reason = $null
    }
}
function Read-ChatRecordFile([string]$File) {
    $r = New-ChatRecord $File
    try { $text = [IO.File]::ReadAllText($File) } catch { $r.problem = 'unreadable'; return $r }
    $r.text = $text
    $t = $text.Trim()
    if (-not ($t.StartsWith('{') -and $t.EndsWith('}'))) { $r.problem = 'not a whole JSON object'; return $r }
    $j = ConvertFrom-FlatJson $t
    $id = $j['session_id']
    if ($id -isnot [string] -or $id -cnotmatch $script:sessionIdPattern) { $r.problem = 'no usable session_id'; return $r }
    foreach ($k in 'harness', 'folder', 'first_start', 'last_start') {
        if ($j[$k] -isnot [string] -or $j[$k] -eq '') { $r.problem = "no $k"; return $r }
    }
    if ($j['warp_pid'] -isnot [long]) { $r.problem = 'no warp_pid'; return $r }
    $entry = $j['entry']; if ($entry -isnot [string] -or $entry -eq '') { $entry = $j['harness'] }
    $mode = $j['mode']; if ($mode -isnot [string]) { $mode = '' }
    foreach ($v in @($id, $j['harness'], $j['folder'], $entry, $mode)) {
        if ($script:tabOrLineBreak.IsMatch($v)) { $r.problem = 'a field holds a tab or line break'; return $r }
    }
    $r.first_ms = ConvertTo-EpochMs $j['first_start']
    $r.last_ms = ConvertTo-EpochMs $j['last_start']
    if ($null -eq $r.first_ms -or $null -eq $r.last_ms) { $r.problem = 'unreadable first_start or last_start'; return $r }
    $r.session_id = $id; $r.harness = $j['harness']; $r.folder = $j['folder']; $r.entry = $entry; $r.mode = $mode
    $r.first_start = $j['first_start']; $r.last_start = $j['last_start']
    $r.warp_pid = $j['warp_pid']; $r.warp_start_ms = ConvertTo-EpochMs $j['warp_start']
    if ($j['chat_pid'] -is [long]) { $r.chat_pid = $j['chat_pid'] }
    $r.chat_start_ms = ConvertTo-EpochMs $j['chat_start']
    # An end that cannot be read counts as no end: when in doubt, the chat comes back.
    $r.end_ms = ConvertTo-EpochMs $j['end']
    if ($null -ne $r.end_ms) { $r.end = $j['end'] }
    if ($j['end_reason'] -is [string]) { $r.end_reason = $j['end_reason'] }
    return $r
}

# The records in an open-chats folder; files that are not records are left out.
function Read-OpenChats([string]$Dir = (Get-OpenChatsDir)) {
    foreach ($f in Get-OpenChatFiles $Dir) {
        $r = Read-ChatRecordFile $f
        if ($null -eq $r.problem) { $r }
    }
}

function Test-SameProcess($PidA, $StartMsA, $PidB, $StartMsB) {
    if ($null -eq $PidA -or $null -eq $PidB -or [int64]$PidA -ne [int64]$PidB) { return $false }
    if ($null -eq $StartMsA -or $null -eq $StartMsB) { return $true }
    return ([math]::Abs([int64]$StartMsA - [int64]$StartMsB) -le $script:SameStartToleranceMs)
}

# One record per tab. A new session id in the same chat process (after /clear, an in-chat
# /resume or a fork) leaves the old id's record behind, often with no end; the records of
# one chat process are one tab, and the one with the latest last_start (a tie goes to the
# larger session id) is the tab's chat. The others get superseded_by set to its id.
function Test-StartedLater($A, $B) {
    if ($A.last_ms -ne $B.last_ms) { return ($A.last_ms -gt $B.last_ms) }
    return ([string]::CompareOrdinal($A.session_id, $B.session_id) -gt 0)
}
function Get-ChatTabs($Records) {
    $recs = @($Records)
    foreach ($r in $recs) { $r.superseded_by = $null }
    foreach ($r in $recs) {
        if ($null -eq $r.chat_pid -or $null -eq $r.chat_start_ms) { continue }
        $best = $r
        foreach ($o in $recs) {
            if ([object]::ReferenceEquals($o, $r) -or $null -eq $o.chat_pid -or $null -eq $o.chat_start_ms) { continue }
            if ((Test-SameProcess $o.chat_pid $o.chat_start_ms $r.chat_pid $r.chat_start_ms) -and (Test-StartedLater $o $best)) { $best = $o }
        }
        if (-not [object]::ReferenceEquals($best, $r)) { $r.superseded_by = $best.session_id }
    }
    foreach ($r in $recs) { if ($null -eq $r.superseded_by) { $r } }
}

function Format-Seconds([int64]$Ms) {
    return ('{0}.{1}' -f [math]::Truncate($Ms / 1000), [math]::Truncate(($Ms % 1000) / 100))
}
# The verdicts for the tabs of one earlier Warp instance (no superseded records).
# Codex sends a SessionEnd only when the chat is ended inside Codex (/exit, /quit, Ctrl+C,
# Ctrl+D); Warp closing a tab or quitting kills it without one. So a Codex chat with an end
# was closed by the user and stays closed, and one without an end comes back: a chat open at
# the quit and one closed with its tab's X look the same. Codex tabs are left out of the
# burst rule below, so their missing ends never make a quit look like a cut-off.
function Set-InstanceVerdicts($Tabs) {
    foreach ($r in @($Tabs | Where-Object { $_.harness -ceq 'codex' })) {
        if ($null -ne $r.end_ms) {
            $r.verdict = 'closed'; $r.reason = 'ended inside Codex (/exit, /quit, Ctrl+C or Ctrl+D): Codex sends a SessionEnd only then'
        } else {
            $r.verdict = 'due'; $r.reason = 'no SessionEnd: Codex sends none when Warp or its tab closes, so it was open at the close, or closed with its tab''s X'
        }
    }
    $Tabs = @($Tabs | Where-Object { $_.harness -cne 'codex' })
    $ended = @($Tabs | Where-Object { $null -ne $_.end_ms })
    $cut = @($Tabs | Where-Object { $null -eq $_.end_ms })
    foreach ($r in $cut) {
        $r.verdict = 'due'
        if ($r.end_reason) { $r.reason = 'carried over: due at an earlier Warp start and not reopened yet' }
        else { $r.reason = 'no SessionEnd: cut off with Warp (a force-kill, crash or restart), or its end hook failed' }
    }
    if ($ended.Count -eq 0) { return }
    $last = [int64]$ended[0].end_ms
    foreach ($r in $ended) { if ($r.end_ms -gt $last) { $last = [int64]$r.end_ms } }
    $burst = @($ended | Where-Object { $_.end_ms -ge $last - $script:BurstWindowMs })
    $burstStart = $last
    foreach ($r in $burst) { if ($r.end_ms -lt $burstStart) { $burstStart = [int64]$r.end_ms } }
    $window = Format-Seconds $script:BurstWindowMs
    if ($cut.Count -eq 0) {
        $burstVerdict = 'due'
        $burstReason = "ended in the last burst before Warp went away ($($burst.Count) within $window s)"
    } elseif ($burst.Count -lt 2) {
        $burstVerdict = 'closed'
        $burstReason = 'ended alone while other chats ran on until Warp was cut off: closed with its tab''s X'
    } elseif (@($cut | Where-Object { $_.last_ms -ge $burstStart }).Count -gt 0) {
        $burstVerdict = 'closed'
        $burstReason = 'ended in a burst while a chat started after it ran on: its window was closed'
    } else {
        $burstVerdict = 'due'
        $burstReason = "ended in the last burst before Warp went away ($($burst.Count) within $window s); the chats beside it with no SessionEnd had failed end hooks"
    }
    foreach ($r in $ended) {
        if ($r.end_ms -ge $burstStart) { $r.verdict = $burstVerdict; $r.reason = $burstReason }
        else { $r.verdict = 'closed'; $r.reason = "ended $(Format-Seconds ($burstStart - $r.end_ms)) s before the last burst: closed with its tab's X or its window" }
    }
}

# Every record with its verdict and reason, the earliest first start first (ties by
# session id):
#   current     under the current Warp instance: running, or already reopened
#   superseded  an older session id of a tab (Get-ChatTabs)
#   due         to be reopened
#   closed      closed by the user while Warp ran on
#   older       due, but from an older instance than the latest one (only with -LatestOnly)
#   expired     last active more than MaxAgeDays before the current Warp started
# With -LatestOnly, only the earlier instance active last (the latest start or end among its
# records) keeps its due chats: the first restore after the menu is set up brings back the
# Warp that closed last, not every Warp of the last 30 days.
function Get-InstanceActivity($Group) {
    $newest = [int64]0
    foreach ($r in $Group) {
        if ($r.last_ms -gt $newest) { $newest = [int64]$r.last_ms }
        if ($null -ne $r.end_ms -and $r.end_ms -gt $newest) { $newest = [int64]$r.end_ms }
    }
    return $newest
}
function Get-ChatVerdicts($Records, [int64]$WarpPid, [int64]$WarpStartMs, [switch]$LatestOnly) {
    $recs = @($Records)
    foreach ($r in $recs) { $r.verdict = $null; $r.reason = $null }
    [void](Get-ChatTabs $recs)
    $instances = New-Object System.Collections.Generic.List[object]
    foreach ($r in $recs) {
        if (Test-SameProcess $r.warp_pid $r.warp_start_ms $WarpPid $WarpStartMs) {
            $r.verdict = 'current'; $r.reason = 'under the current Warp: running, or already reopened'
            continue
        }
        if ($null -ne $r.superseded_by) {
            $r.verdict = 'superseded'; $r.reason = "an older session id of the tab that last ran $($r.superseded_by)"
            continue
        }
        $group = $null
        foreach ($g in $instances) {
            if (Test-SameProcess $g[0].warp_pid $g[0].warp_start_ms $r.warp_pid $r.warp_start_ms) { $group = $g; break }
        }
        if ($null -eq $group) { $group = New-Object System.Collections.Generic.List[object]; $instances.Add($group) }
        $group.Add($r)
    }
    foreach ($g in $instances) { Set-InstanceVerdicts $g }
    if ($LatestOnly -and $instances.Count -gt 1) {
        $latest = $instances[0]
        foreach ($g in $instances) { if ((Get-InstanceActivity $g) -gt (Get-InstanceActivity $latest)) { $latest = $g } }
        foreach ($g in $instances) {
            if ([object]::ReferenceEquals($g, $latest)) { continue }
            foreach ($r in $g) {
                if ($r.verdict -eq 'due') { $r.verdict = 'older'; $r.reason = 'due from an older Warp than the one that closed last: a first restore brings back only that one' }
            }
        }
    }
    $cutoff = $WarpStartMs - [int64]$script:MaxAgeDays * 86400000
    foreach ($r in $recs) {
        if ($r.verdict -eq 'current') { continue }
        $newest = $r.last_ms
        if ($null -ne $r.end_ms -and $r.end_ms -gt $newest) { $newest = $r.end_ms }
        if ($newest -lt $cutoff) { $r.verdict = 'expired'; $r.reason = "last active more than $($script:MaxAgeDays) days before this Warp started" }
    }
    $sorted = [object[]]$recs
    [Array]::Sort($sorted, [Comparison[object]] {
            param($a, $b)
            if ($a.first_ms -ne $b.first_ms) { return $a.first_ms.CompareTo($b.first_ms) }
            return [string]::CompareOrdinal($a.session_id, $b.session_id)
        })
    return $sorted
}

function Get-DueChats($Records, [int64]$WarpPid, [int64]$WarpStartMs, [switch]$LatestOnly) {
    foreach ($r in Get-ChatVerdicts $Records $WarpPid $WarpStartMs -LatestOnly:$LatestOnly) { if ($r.verdict -eq 'due') { $r } }
}

# --- -Prune: on the verdicts just made, delete the closed, superseded, older and expired
# records of the earlier instances and clear the end of their due ones. A file is changed only
# while it still holds the text that was read (a hook may have rewritten it since, on a resume).
$script:endPair = [regex]'"end"\s*:\s*"(?:[^"\\]|\\.)*"'
function Test-RecordUnchanged($R) {
    try { return ([IO.File]::ReadAllText($R.file) -ceq $R.text) } catch { return $false }
}
function Invoke-ChatPrune($Verdicts) {
    $done = 0
    foreach ($r in @($Verdicts)) {
        if ($r.verdict -eq 'closed' -or $r.verdict -eq 'superseded' -or $r.verdict -eq 'older' -or $r.verdict -eq 'expired') {
            if (Test-RecordUnchanged $r) {
                try { [IO.File]::Delete($r.file); $done++ } catch { }
            }
        } elseif ($r.verdict -eq 'due' -and $null -ne $r.end) {
            $new = $script:endPair.Replace($r.text, '"end": null', 1)
            if ($new -ceq $r.text -or -not (Test-RecordUnchanged $r)) { continue }
            $tmp = [IO.Path]::Combine([IO.Path]::GetDirectoryName($r.file), ".$($r.session_id).$PID.tmp")
            try {
                [IO.File]::WriteAllText($tmp, $new, [Text.UTF8Encoding]::new($false))
                [IO.File]::Replace($tmp, $r.file, [NullString]::Value)
                $done++
            } catch {
                try { [IO.File]::Delete($tmp) } catch { }
            }
        }
    }
    return $done
}

# --- The command line.
if ($MyInvocation.InvocationName -eq '.') { return }

# Started as its own process (powershell.exe -File <this script>): write UTF-8 bytes, since
# PowerShell would encode the lines in the console's code page.
function Test-FileEntry {
    $a = [Environment]::GetCommandLineArgs()
    for ($i = 0; $i -lt $a.Count - 1; $i++) {
        if ($a[$i] -match '^[-/]f(i(le?)?)?$') {
            try { return ([IO.Path]::GetFullPath($a[$i + 1]) -ieq $PSCommandPath) } catch { return $false }
        }
    }
    return $false
}
function Write-Lines($Lines) {
    $all = @($Lines)
    if ($all.Count -eq 0) { return }
    if (Test-FileEntry) {
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes(($all -join "`n") + "`n")
        $out = [Console]::OpenStandardOutput()
        $out.Write($bytes, 0, $bytes.Length)
        $out.Flush()
    } else {
        $all
    }
}

$warpPidValue = [int64]0
$warpStartMs = ConvertTo-EpochMs $WarpStart
if (-not [int64]::TryParse($WarpPid, [ref]$warpPidValue) -or $warpPidValue -le 0 -or $null -eq $warpStartMs) {
    [Console]::Error.WriteLine('usage: restore-due.ps1 -WarpPid <pid> -WarpStart <yyyy-MM-ddTHH:mm:ss.fffZ> [-LatestOnly] [-Prune] [-Explain]')
    exit 2
}
$dir = Get-OpenChatsDir
$verdicts = @(Get-ChatVerdicts @(Read-OpenChats $dir) $warpPidValue $warpStartMs -LatestOnly:$LatestOnly)
if ($Prune) { [void](Invoke-ChatPrune $verdicts) }
$lines = New-Object System.Collections.Generic.List[string]
if ($Explain) {
    foreach ($r in $verdicts) { $lines.Add(("{0}`t{1}`t{2}" -f $r.verdict, $r.session_id, $r.reason)) }
    foreach ($f in Get-OpenChatFiles $dir) {
        $r = Read-ChatRecordFile $f
        if ($null -ne $r.problem) { $lines.Add(("skipped`t{0}`t{1}" -f [IO.Path]::GetFileName($f), $r.problem)) }
    }
} else {
    foreach ($r in $verdicts) {
        if ($r.verdict -eq 'due') { $lines.Add(("{0}`t{1}`t{2}`t{3}`t{4}" -f $r.session_id, $r.harness, $r.folder, $r.entry, $r.mode)) }
    }
}
Write-Lines $lines
exit 0
