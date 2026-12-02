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

  A record the gone sweep marked (end_reason `gone`, below) is closed outright: the sweep
  saw its chat process gone while its Warp still ran, and its end is the sweep's time, not
  the close's, so it never joins the burst rule.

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
  that are not records are never touched. -Log first appends one block to restore-log.txt
  in the agent-menu folder (Write-RestoreLog, below); a log that cannot be written is
  skipped. Exit code 0, or 2 on a bad argument.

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
    Write-RestoreLog <verdicts> <warp pid> [<now ms>] [<log file>]
        appends one block to the restore log (the -Log step); never throws
    Set-ReopenStamp <session id> <warp> [<now ms>]
        stamps a chat the restore reopens: warp_pid and warp_start of <warp> (@{ Pid;
        StartMs }), last_start now, last_start_source `reopen`, no end
    Invoke-GoneSweep <records> <warp> <process table> [<now ms>]
        the gone sweep for one running Warp; returns the records it marked
    Invoke-MenuSweep [<now ms>]
        the whole sweep as the menu runs it: the records, one process query, the Warp
        above this process
    Test-ResumesChat <arguments> <harness> <session id>, Split-CommandLine <command line>
        whether a command line resumes a chat (the chats skill uses them too)
    ConvertTo-EpochMs <ISO-8601 text>
        milliseconds since 1970, or $null
  A record object has the record's keys (session_id, harness, folder, entry, mode,
  first_start, last_start, end, end_reason, chat_pid, warp_pid) plus first_ms, last_ms,
  chat_start_ms, warp_start_ms and end_ms ($null when absent), file, superseded_by, verdict
  and reason. mode is '' when the record has none; entry falls back to the harness.

  THE GONE SWEEP. Nothing tells the record when a chat's tab is closed with its X: Codex
  sends no SessionEnd then, and Claude Code's may not land (Windows ends a closed tab's
  processes 5 s after the close, and a busy machine can miss that). So the menu at its start
  and restore-record.ps1 at a chat's SessionStart look for chats that are gone. A record is
  marked when its warp_pid and warp_start name the Warp that runs the caller (the nearest
  Warp process above it), it has no end, it was last started (or stamped by a reopen) more
  than 60 s ago, and its chat is not alive: no running process has its chat_pid with a start
  within 2 s of chat_start, and no running process's command line resumes its session id
  (Test-ResumesChat). The mark is `end` = now and `end_reason` = `gone`. Records of earlier
  Warps are left to the verdicts above. When in doubt nothing is marked: no Warp found, no
  process table, a table that does not hold that Warp, a record with a start time that
  cannot be read or an end that is not null, or, for a chat whose own process is gone, a live
  process of its harness (claude; codex or node for Codex) whose command line is empty or
  cannot be read. With no candidate record there is no process
  query at all, and at most one with command lines otherwise.

  Environment:
    AGENT_MENU_DIR               the agent-menu folder (default %LOCALAPPDATA%\agent-menu);
                                 the records are in its open-chats folder
    AGENT_MENU_RECORD_PROCESSES  tests only: a file standing in for the sweep's process
                                 table, one `<pid><TAB><parent pid><TAB><name><TAB><start>
                                 <TAB><command line>` line per process, the first being the
                                 caller's own; a file that cannot be read is a failed query.
                                 With AGENT_MENU_ANCESTRY or AGENT_MENU_RECORD_ANCESTRY set
                                 and no table, the sweep marks nothing
#>
param(
    [string]$WarpPid = '',
    [string]$WarpStart = '',
    [switch]$LatestOnly,
    [switch]$Prune,
    [switch]$Explain,
    [switch]$Log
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
# The gone sweep leaves a record alone for this long after its last start (or its reopen
# stamp), so a chat that is still starting is never marked.
$script:GoneGraceMs = 60000
# The end_reason the gone sweep writes, and the last_start_source of a reopen stamp.
$script:GoneReason = 'gone'
$script:ReopenSource = 'reopen'
# The restore log keeps this many restores.
$script:RestoreLogKeep = 10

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
# A chat the gone sweep marked is closed outright, Codex or not, and left out of the burst
# rule too: the sweep saw its process gone while that Warp still ran, and its end is the
# sweep's time, so it would read as a close at a time nothing closed.
function Test-SweptGone($R) { return ($R.end_reason -ceq $script:GoneReason -and $null -ne $R.end_ms) }
function Set-InstanceVerdicts($Tabs) {
    foreach ($r in @($Tabs | Where-Object { Test-SweptGone $_ })) {
        $r.verdict = 'closed'; $r.reason = 'marked gone by the sweep: its chat process had ended while that Warp still ran (closed with its tab''s X, or its end hook did not land)'
    }
    $Tabs = @($Tabs | Where-Object { -not (Test-SweptGone $_) })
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

# --- Rewriting some fields of a record file in place: each "key": <scalar> token named in
# -Tokens (an ordered map of key to its new JSON token) is replaced, the rest of the text kept
# byte for byte, through a temp file renamed over the record. $false when a key is missing or
# the write fails.
function ConvertFrom-EpochMs([int64]$Ms) {
    return ([datetime]::new(621355968000000000 + $Ms * 10000, [DateTimeKind]::Utc)).ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture)
}
function Get-NowMs { return [int64](([datetime]::UtcNow.Ticks - 621355968000000000) / 10000) }
function Set-RecordTokens([string]$File, [string]$Text, $Tokens) {
    $new = $Text
    foreach ($k in @($Tokens.Keys)) {
        $m = [regex]::Match($new, '"' + $k + '"\s*:\s*(?:null|-?\d+|"(?:[^"\\]|\\.)*")')
        if (-not $m.Success) { return $false }
        $new = $new.Substring(0, $m.Index) + '"' + $k + '": ' + $Tokens[$k] + $new.Substring($m.Index + $m.Length)
    }
    $tmp = [IO.Path]::Combine([IO.Path]::GetDirectoryName($File), ".$([IO.Path]::GetFileNameWithoutExtension($File)).$PID.tmp")
    try {
        [IO.File]::WriteAllText($tmp, $new, [Text.UTF8Encoding]::new($false))
        [IO.File]::Replace($tmp, $File, [NullString]::Value)
        return $true
    } catch {
        try { [IO.File]::Delete($tmp) } catch { }
        return $false
    }
}

# --- The reopen stamp. A chat the restore reopens moves to the running Warp at once, before
# its own SessionStart (a Codex chat sends none until its first prompt): its warp_pid and
# warp_start become that Warp's, last_start now and last_start_source `reopen`, and any end
# is cleared, as a SessionStart would. The gone sweep then judges it under that Warp, after
# its grace, and the next restore sees it as part of that Warp.
function Set-ReopenStamp([string]$Id, $Warp, [int64]$NowMs = (Get-NowMs), [string]$Dir = (Get-OpenChatsDir)) {
    $file = [IO.Path]::Combine($Dir, "$Id.json")
    try { $text = [IO.File]::ReadAllText($file) } catch { return $false }
    $tokens = [ordered]@{
        last_start = '"' + (ConvertFrom-EpochMs $NowMs) + '"'; last_start_source = '"' + $script:ReopenSource + '"'
        warp_pid = [string][int64]$Warp.Pid; warp_start = '"' + (ConvertFrom-EpochMs ([int64]$Warp.StartMs)) + '"'
        end = 'null'; end_reason = 'null'
    }
    return (Set-RecordTokens $file $text $tokens)
}

# --- The restore log: restore-log.txt in the agent-menu folder, one block per restore,
#   restore <time> warp <new Warp pid>
#   <TAB><session id><TAB><harness><TAB><verdict><TAB>end=<end or -><TAB>end_reason=<or -><TAB><why>
# one line per record, the last RestoreLogKeep blocks kept. Session ids, verdicts and times
# only, never what a chat holds. Writing it is best effort: any failure is swallowed.
function Get-RestoreLogPath {
    if ($env:AGENT_MENU_DIR) { $menuDir = $env:AGENT_MENU_DIR } else { $menuDir = [IO.Path]::Combine($env:LOCALAPPDATA, 'agent-menu') }
    return [IO.Path]::Combine($menuDir, 'restore-log.txt')
}
function Write-RestoreLog($Verdicts, [int64]$WarpPid, [int64]$NowMs = (Get-NowMs), [string]$Path = (Get-RestoreLogPath)) {
    try {
        $clean = { param($s) if ($null -eq $s -or "$s" -eq '') { '-' } else { [regex]::Replace("$s", '[\x00-\x1f]', ' ') } }
        $block = New-Object System.Collections.Generic.List[string]
        $block.Add(('restore {0} warp {1}' -f (ConvertFrom-EpochMs $NowMs), $WarpPid))
        foreach ($r in @($Verdicts)) {
            $block.Add(("`t{0}`t{1}`t{2}`tend={3}`tend_reason={4}`t{5}" -f (& $clean $r.session_id), (& $clean $r.harness), (& $clean $r.verdict), (& $clean $r.end), (& $clean $r.end_reason), (& $clean $r.reason)))
        }
        $old = @()
        if ([IO.File]::Exists($Path)) { $old = @([IO.File]::ReadAllLines($Path)) }
        $starts = @(for ($i = 0; $i -lt $old.Count; $i++) { if ($old[$i].StartsWith('restore ')) { $i } })
        $keep = @()
        if ($starts.Count -gt 0) {
            $from = $starts[[math]::Max(0, $starts.Count - ($script:RestoreLogKeep - 1))]
            if ($script:RestoreLogKeep -gt 1) { $keep = @($old[$from..($old.Count - 1)]) }
        }
        $text = ((@($keep) + @($block)) -join "`n") + "`n"
        $tmp = "$Path.$PID.tmp"
        [IO.File]::WriteAllText($tmp, $text, [Text.UTF8Encoding]::new($false))
        try {
            if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) } else { [IO.File]::Move($tmp, $Path) }
        } catch {
            try { [IO.File]::Delete($tmp) } catch { }
        }
    } catch { }
}

# --- Whether a command line resumes a chat (shared with the chats skill). The arguments of a
# command line: split at whitespace outside double quotes, the quotes dropped, close enough to
# how Windows programs split theirs for finding a session id. A chat is resumed by the whole id
# after --resume or -r (or in --resume=<id>) for Claude Code, and by the whole id as any
# argument after `resume` for Codex.
function Split-CommandLine([string]$Line) {
    $out = New-Object 'System.Collections.Generic.List[string]'
    foreach ($m in [regex]::Matches($Line, '(?:"[^"]*"|[^\s"]+)+')) { $out.Add($m.Value.Replace('"', '')) }
    return , $out.ToArray()
}
function Test-ResumesChat([string[]]$Argv, [string]$Harness, [string]$Id) {
    if ($Harness -ceq 'claude') {
        for ($i = 0; $i -lt $Argv.Count; $i++) {
            if ($Argv[$i] -ceq "--resume=$Id") { return $true }
            if (($Argv[$i] -ceq '--resume' -or $Argv[$i] -ceq '-r') -and $i + 1 -lt $Argv.Count -and $Argv[$i + 1] -ceq $Id) { return $true }
        }
    } elseif ($Harness -ceq 'codex') {
        $after = $false
        foreach ($a in $Argv) {
            if ($after -and $a -ceq $Id) { return $true }
            if ($a -ceq 'resume') { $after = $true }
        }
    }
    return $false
}

# --- The gone sweep (the header has the rule). A process table is @{ <pid> = <entry> }, an
# entry being either a hashtable @{ Parent; Name; StartMs; CommandLine } or a Win32_Process
# object from System.Management with ParentProcessId, Name, CreationDate and CommandLine;
# entries are read only as needed, since reading every process costs more than the query.
$script:wmiTime = [regex]'^(\d{14}\.\d{6})([+-]\d{3})$'
function ConvertFrom-WmiTimeMs($Text) {
    $m = $script:wmiTime.Match([string]$Text)
    if (-not $m.Success) { return $null }
    try { $local = [datetime]::ParseExact($m.Groups[1].Value, 'yyyyMMddHHmmss.ffffff', [Globalization.CultureInfo]::InvariantCulture) } catch { return $null }
    # The local start as WMI rendered it and its offset from UTC in minutes.
    return [int64](($local.Ticks - [int64]$m.Groups[2].Value * 600000000 - 621355968000000000) / 10000)
}
function Get-EntryStartMs($P) {
    if ($P -is [hashtable]) { return $P['StartMs'] }
    return (ConvertFrom-WmiTimeMs $P['CreationDate'])
}
function Get-EntryParent($P) {
    if ($P -is [hashtable]) { return [int64]$P['Parent'] }
    return [int64]$P['ParentProcessId']
}
# A file standing in for the table (tests): `<pid><TAB><parent pid><TAB><name><TAB><start>
# <TAB><command line>` per line, the first line the caller's own process.
function Read-ProcessTableFile([string]$File) {
    $table = @{}
    $self = $null
    foreach ($line in [IO.File]::ReadAllLines($File)) {
        $f = $line.Split([char]9, 5)
        if ($f.Count -lt 2 -or $f[0] -notmatch '^\d+$' -or $f[1] -notmatch '^\d+$') { continue }
        $id = [int64]$f[0]
        if ($null -eq $self) { $self = $id }
        $table[$id] = @{ Parent = [int64]$f[1]; Name = $(if ($f.Count -gt 2) { $f[2] } else { '' })
            StartMs = $(if ($f.Count -gt 3) { ConvertTo-EpochMs $f[3] } else { $null }); CommandLine = $(if ($f.Count -gt 4) { $f[4] } else { '' }) }
    }
    if ($table.Count -eq 0) { return $null }
    return @{ Self = $self; Table = $table }
}
# The sweep's one process query, with command lines: @{ Self = <this process>; Table }, or
# $null when it fails or gives nothing. A WMI query through System.Management, which needs no
# module load, unlike the CIM cmdlets; it costs about the same with or without CommandLine.
function Get-SweepProcessTable {
    try {
        if ($env:AGENT_MENU_RECORD_PROCESSES) { return (Read-ProcessTableFile $env:AGENT_MENU_RECORD_PROCESSES) }
        if ($env:AGENT_MENU_ANCESTRY -or $env:AGENT_MENU_RECORD_ANCESTRY) { return $null }
        $table = @{}
        foreach ($p in ([wmisearcher]'SELECT ProcessId, ParentProcessId, Name, CreationDate, CommandLine FROM Win32_Process').Get()) { $table[[int64]$p['ProcessId']] = $p }
        if ($table.Count -eq 0) { return $null }
        return @{ Self = [int64]$PID; Table = $table }
    } catch {
        return $null
    }
}
# The nearest Warp process above a process, @{ Pid; StartMs }, by the record's rule (its file
# name starts with "warp"), walking parent ids at most 64 steps and stopping at a parent that
# started after its child (a reused process id); $null when there is none or its start is unknown.
function Find-TableWarp($Table, [int64]$From) {
    $cur = $From
    $child = $Table[$cur]
    for ($n = 0; $n -lt 64 -and $null -ne $child; $n++) {
        $parentId = Get-EntryParent $child
        if ($parentId -eq $cur) { break }
        $parent = $Table[$parentId]
        if ($null -eq $parent) { break }
        $ps = Get-EntryStartMs $parent
        $cs = Get-EntryStartMs $child
        if ($null -ne $ps -and $null -ne $cs -and $ps -gt $cs) { break }
        if ([IO.Path]::GetFileName([string]$parent['Name']).ToLowerInvariant().StartsWith('warp')) {
            if ($null -eq $ps) { return $null }
            return @{ Pid = $parentId; StartMs = [int64]$ps }
        }
        $cur = $parentId
        $child = $parent
    }
    return $null
}
# The records the sweep may mark, before the Warp is known: a Claude Code or Codex chat with
# `"end": null`, its chat and Warp process ids and start times readable, last started more than
# GoneGraceMs ago.
$script:endNull = [regex]'"end"\s*:\s*null'
function Get-GoneCandidates($Records, [int64]$NowMs) {
    foreach ($r in @($Records)) {
        if ($r.harness -cne 'claude' -and $r.harness -cne 'codex') { continue }
        if ($null -ne $r.end_ms -or -not $script:endNull.IsMatch([string]$r.text)) { continue }
        if ($null -eq $r.chat_pid -or $null -eq $r.chat_start_ms -or $null -eq $r.warp_start_ms) { continue }
        if ($r.last_ms -gt $NowMs - $script:GoneGraceMs) { continue }
        $r
    }
}
# Alive: a process with the record's chat_pid and a start within 2 s of chat_start (a start
# that cannot be read counts as a match), or any process whose command line resumes the chat.
# A command line that cannot be read could be the one that resumes the chat, so when the chat's
# own process is gone and any live process of its harness (claude for Claude Code; codex, or the
# node that hosts it, for Codex) has an empty or unreadable command line, the chat counts as
# alive. Reading a property of a WMI object is slow next to a string search, so the command
# lines are read once per sweep (Get-TableCommandInfo) and passed in.
function Test-ChatProcessRuns($R, $Table) {
    $p = $Table[[int64]$R.chat_pid]
    return ($null -ne $p -and (Test-SameProcess $R.chat_pid $R.chat_start_ms $R.chat_pid (Get-EntryStartMs $p)))
}
$script:harnessProcesses = @{ claude = @('claude'); codex = @('codex', 'node') }
# @{ Lines = the readable command lines; Unreadable = @{ <harness> = $true } for each harness
# with a live process whose command line is empty or cannot be read }.
function Get-TableCommandInfo($Table) {
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $unreadable = @{}
    foreach ($q in $Table.Values) {
        $l = $null
        try { $l = [string]$q['CommandLine'] } catch { $l = '' }
        if ($l.Trim()) { $lines.Add($l); continue }
        $n = ''
        try { $n = [IO.Path]::GetFileNameWithoutExtension([string]$q['Name']).ToLowerInvariant() } catch { }
        foreach ($h in $script:harnessProcesses.Keys) { if ($script:harnessProcesses[$h] -contains $n) { $unreadable[$h] = $true } }
    }
    return @{ Lines = $lines; Unreadable = $unreadable }
}
function Test-ChatResumed($R, $Info) {
    if ($Info.Unreadable.ContainsKey([string]$R.harness)) { return $true }
    $id = [string]$R.session_id
    foreach ($line in $Info.Lines) {
        if (-not $line.Contains($id)) { continue }
        if (Test-ResumesChat (Split-CommandLine $line) $R.harness $id) { return $true }
    }
    return $false
}
function Test-ChatAlive($R, $Table, $Info = $null) {
    if (Test-ChatProcessRuns $R $Table) { return $true }
    if ($null -eq $Info) { $Info = Get-TableCommandInfo $Table }
    return (Test-ChatResumed $R $Info)
}
function Invoke-GoneSweep($Records, $Warp, $Table, [int64]$NowMs = (Get-NowMs)) {
    if ($null -eq $Warp -or $null -eq $Warp.StartMs -or $null -eq $Table) { return }
    $mine = @(Get-GoneCandidates $Records $NowMs | Where-Object { Test-SameProcess $_.warp_pid $_.warp_start_ms $Warp.Pid $Warp.StartMs })
    if ($mine.Count -eq 0) { return }
    # A table that does not hold the running Warp itself is not a whole process table.
    $w = $Table[[int64]$Warp.Pid]
    if ($null -eq $w) { return }
    $ws = Get-EntryStartMs $w
    if ($null -eq $ws -or -not (Test-SameProcess $Warp.Pid $Warp.StartMs $Warp.Pid $ws)) { return }
    $maybe = @($mine | Where-Object { -not (Test-ChatProcessRuns $_ $Table) })
    if ($maybe.Count -eq 0) { return }
    $info = Get-TableCommandInfo $Table
    $tokens = [ordered]@{ end = '"' + (ConvertFrom-EpochMs $NowMs) + '"'; end_reason = '"' + $script:GoneReason + '"' }
    foreach ($r in $maybe) {
        if (Test-ChatResumed $r $info) { continue }
        if (-not (Test-RecordUnchanged $r)) { continue }
        if (Set-RecordTokens $r.file $r.text $tokens) { $r }
    }
}
# Whether a process with this id and start time runs: one lookup, no snapshot.
function Test-ProcessRunning($Id, $StartMs) {
    try {
        $p = [Diagnostics.Process]::GetProcessById([int]$Id)
        $ms = [int64](($p.StartTime.ToUniversalTime().Ticks - 621355968000000000) / 10000)
        return (Test-SameProcess $Id $StartMs $Id $ms)
    } catch {
        return $false
    }
}
# The sweep as the menu runs it at its start: no process query unless a candidate exists and
# its Warp still runs (a cheap lookup per record), then one query, the Warp above this process
# in it, and Invoke-GoneSweep. Returns the records it marked.
function Invoke-MenuSweep([int64]$NowMs = (Get-NowMs)) {
    if (($env:AGENT_MENU_ANCESTRY -or $env:AGENT_MENU_RECORD_ANCESTRY) -and -not $env:AGENT_MENU_RECORD_PROCESSES) { return }
    $records = @(Read-OpenChats)
    $candidates = @(Get-GoneCandidates $records $NowMs)
    if ($candidates.Count -eq 0) { return }
    if (-not $env:AGENT_MENU_RECORD_PROCESSES) {
        $running = $false
        foreach ($r in $candidates) { if (Test-ProcessRunning $r.warp_pid $r.warp_start_ms) { $running = $true; break } }
        if (-not $running) { return }
    }
    $t = Get-SweepProcessTable
    if ($null -eq $t) { return }
    $warp = Find-TableWarp $t.Table $t.Self
    if ($null -eq $warp) { return }
    Invoke-GoneSweep $records $warp $t.Table $NowMs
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
    [Console]::Error.WriteLine('usage: restore-due.ps1 -WarpPid <pid> -WarpStart <yyyy-MM-ddTHH:mm:ss.fffZ> [-LatestOnly] [-Prune] [-Explain] [-Log]')
    exit 2
}
$dir = Get-OpenChatsDir
$verdicts = @(Get-ChatVerdicts @(Read-OpenChats $dir) $warpPidValue $warpStartMs -LatestOnly:$LatestOnly)
if ($Log) { Write-RestoreLog $verdicts $warpPidValue }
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
