<#
.SYNOPSIS
  restore-open - reopens the chats that are due back when Warp starts fresh. The agent menu
  dot-sources it at every start; on a fresh Warp start it opens each due chat after the
  first in a new Warp tab and hands the first back to the menu, whose own tab then becomes
  that chat. Windows PowerShell 5.1. The macOS and Linux twin is restore-open.sh.

.DESCRIPTION
  Dot-source it after agent-config.ps1, whose functions it uses; it defines functions only.

  A FRESH START is a Warp instance (the warp.exe process id and its start time) other than
  the one stored at the last restore, in restore-state.txt in the agent-menu folder. To keep
  the normal menu fast, the stored process is looked up first: while it still runs with the
  stored start time, this tab is in that Warp and nothing more is done (one small file read
  and one process lookup). The menu makes that check itself before it loads this script
  (Test-RestoredWarpRunning in agent-menu.ps1), and Get-FreshWarp makes it again. Only
  otherwise does the menu walk up the tab shell's parent processes to the nearest Warp
  process, the same one the open-chat record keeps for each chat started in this tab, and
  compare that.

  ONE TAB RESTORES. Two menu tabs may start at nearly the same moment. The tab that creates
  restore-<pid>-<start ms>.lock for the current Warp (an exclusive create, which fails when
  the file exists) restores; any other tab shows the normal menu. The winner stores the
  current Warp in restore-state.txt (a temp file renamed into place), so later tabs take the
  fast path, and deletes the lock files of earlier Warps.

  THE RESTORE. restore-due.ps1 picks the due chats for the current Warp and prunes the record
  once, on the same verdicts; just before the prune it appends the verdicts to restore-log.txt
  (Write-RestoreLog), the last 10 restores kept, and the restore then adds a line for each of
  its own steps to that block (Add-RestoreLogLine: the lock probe, the path, each chat sent by
  link or handed to this tab, the split path's waits and re-probes, and what was stamped). With no restore-state.txt yet (the first
  restore after setup) it brings back only the chats of the Warp that closed last
  (-LatestOnly). Chats already running are recorded under the current Warp, so they are never
  due. Each chat it reopens is stamped into the current Warp (Set-ReopenStamp: warp_pid,
  warp_start, last_start now, last_start_source `reopen`): a tab after its link opened, the
  first chat before it is handed back. So a reopened Codex chat, which records nothing until
  its first prompt, is judged under this Warp by the gone sweep and the next restore. For each due chat after
  the first, in the order first opened, a self-deleting tab config goes into Warp's
  tab_configs folder and is opened with Start-Process "warp://tab_config/<name>", 1.5 s
  apart, with the CLAUDE* and ANTHROPIC* variables removed from the process for the call (a
  defensive strip: they would reach the new tab's chat only if the link started a new Warp). The
  config's first command deletes the config file, so nothing is left in Warp's + menu; the
  folder is in its directory field and a Set-Location; then it sets AGENT_MENU_ENTRY and
  AGENT_MENU_MODE to the chat's entry and mode and runs the entry's resume line with the
  session id. The first chat is returned to the menu, which runs it in its own tab.

  A chat whose entry is gone from agents.yaml, or whose folder no longer exists, is left out
  with a message. Its record stays due, so it comes back at a later fresh start (or through
  Resume). A reopen config that Warp never opened is deleted at the next restore.

  ONE WINDOW. A warp:// link starts a new warp.exe, which hands the link to the running Warp
  only when some Warp holds Warp's single-instance lock (the named mutex
  Local\Warp<channel>_SingleInstance); a Warp that started while the previous one was still
  closing never takes it. With no holder, the first link starts a second Warp with a window of
  its own, and every later link joins that one. So before the first link the restore probes
  the lock (Test-WarpLinkLock, the chats skill's check). While some Warp holds it, the restore
  runs as described above. With no holder (Invoke-SplitRestore) the first chat goes by link
  too, ahead of the others, so every chat lands in the new Warp's window; after the first link
  the restore waits (up to 15 s) for a Warp to hold the lock before it sends the next, finds
  the new Warp (the one Warp program started since that link that is not this tab's Warp and
  not a child of a Warp), stamps every chat into it and stores it in restore-state.txt, so a
  menu tab opened there does not restore again. This tab runs no chat: it says where the chats
  went and shows the menu. When no Warp holds the lock by then, the first chat is not stamped
  (its link may have opened nothing) and the others are not sent (each would start yet another
  Warp): every chat stays due. Before each later link the lock is probed again; when it is no
  longer held, the unsent chats stay due. The restore's links are warp://, the Stable build's
  scheme, so only the Stable lock is probed: another channel's Warp holding its own lock cannot
  take them.

  Functions:
    Read-RestoreState               the stored Warp, @{ Pid; Start; StartMs }, or $null
    Write-RestoreState <warp>
    Get-MenuWarp                    the nearest Warp process above the tab shell, or $null
    Test-WarpRunning <pid> <start ms>
    Get-FreshWarp <state>           the current Warp on a fresh start, else $null
    Enter-RestoreLock <warp>        $true for the one tab that restores
    New-ReopenTabConfig <config> <chat> <tab configs folder>
                                    @{ Name; Path; Text; Command; Line }, $null without a resume line
    Invoke-WithoutAgentEnv <scriptblock>
                                    runs it with the CLAUDE* and ANTHROPIC* variables removed
    Open-WarpLink <link>
    Test-WarpLinkLock               $true while some Warp holds a single-instance lock
    Get-WarpProcesses               the Warp processes, @{ Pid; Name; Parent; StartMs } each
    Find-NewWarp <warp> <since ms>  the one Warp program started since then, or $null
    Invoke-StartRestore <config> [-DryRun]
                                    the whole restore; the first chat, @{ Dir; Line; Entry; Mode;
                                    Id }, or $null for the normal menu. -DryRun (the menu's
                                    -NoLaunch) changes nothing and prints the tabs it would open.

  Environment (tests only):
    AGENT_MENU_ANCESTRY    a file standing in for the process table: one
                           `<pid><TAB><name><TAB><start>` line per process, from the tab
                           shell's parent upward; a process not listed is not running
    AGENT_MENU_OPEN_LINK   a script run as `& <script> <link>` instead of Start-Process. While
                           it is set, the lock is probed only when CHATS_WARP_LOCK is set, and
                           the Warp processes are read only from CHATS_WARP_PROCESSES
    CHATS_WARP_LOCK        the mutex name the lock probe opens instead of Warp's; a {channel}
                           in it stands for each channel probed (only Stable for the restore)
    CHATS_WARP_PROCESSES   a file standing in for the Warp processes: one
                           `<pid><TAB><name><TAB><parent pid>[<TAB><start>]` line each
#>

# The pause between two reopened tabs: the prototype opened them 1.5 s apart, and each one
# then opened in the same window, in order.
$script:ReopenDelayMs = 1500
# Every reopen tab config's file name starts with this, so leftovers can be told apart.
$script:ReopenPrefix = 'agent-menu-reopen-'
# Two start times of one process within this many milliseconds name the same process (the
# bash record keeps whole seconds), as in restore-due.
$script:RestoreSameStartMs = 2000

$script:restoreIso = [regex]'^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.(\d{1,9}))?Z$'
function ConvertTo-RestoreMs([string]$Text) {
    $m = $script:restoreIso.Match("$Text")
    if (-not $m.Success) { return $null }
    $g = $m.Groups
    try { $t = [datetime]::new([int]$g[1].Value, [int]$g[2].Value, [int]$g[3].Value, [int]$g[4].Value, [int]$g[5].Value, [int]$g[6].Value, [DateTimeKind]::Utc) }
    catch { return $null }
    $ms = 0
    if ($g[7].Success) { $ms = [int](($g[7].Value + '00').Substring(0, 3)) }
    return [int64](($t.Ticks - 621355968000000000) / 10000) + $ms
}
function ConvertTo-RestoreIso([int64]$Ms) {
    return ([datetime]::new(621355968000000000 + $Ms * 10000, [DateTimeKind]::Utc)).ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture)
}

# --- The restore state: one `<warp pid><TAB><warp start>` line, the Warp last restored for.
function Get-RestoreStatePath { return (Join-Path (Get-AgentMenuDir) 'restore-state.txt') }
function Read-RestoreState {
    $path = Get-RestoreStatePath
    if (-not [IO.File]::Exists($path)) { return $null }
    try { $text = [IO.File]::ReadAllText($path) } catch { return $null }
    $m = [regex]::Match($text, '^\s*(\d{1,10})\t(\S+)')
    if (-not $m.Success) { return $null }
    $ms = ConvertTo-RestoreMs $m.Groups[2].Value
    if ($null -eq $ms) { return $null }
    return @{ Pid = [int64]$m.Groups[1].Value; Start = $m.Groups[2].Value; StartMs = $ms }
}
function Write-RestoreState($Warp) {
    $path = Get-RestoreStatePath
    $tmp = "$path.$PID.tmp"
    [IO.File]::WriteAllText($tmp, ("{0}`t{1}`n" -f $Warp.Pid, $Warp.Start), [Text.UTF8Encoding]::new($false))
    try {
        if ([IO.File]::Exists($path)) { [IO.File]::Replace($tmp, $path, [NullString]::Value) } else { [IO.File]::Move($tmp, $path) }
    } catch {
        try { [IO.File]::Delete($tmp) } catch { }
        throw
    }
}

# Warp's tab_configs folder; WARP_TAB_CONFIGS_DIR overrides it, as for setup and new-warp-chat.
function Get-WarpTabConfigsDir {
    if ($env:WARP_TAB_CONFIGS_DIR) { return $env:WARP_TAB_CONFIGS_DIR }
    return (Join-Path $env:APPDATA 'warp\Warp\data\tab_configs')
}

# --- The processes above the tab shell (the menu runs in the tab's own PowerShell), nearest
# first, @{ Pid; Name; StartMs } each: one process snapshot (CIM Win32_Process) walked in
# memory, as in restore-record.ps1, or the AGENT_MENU_ANCESTRY file in tests.
function Get-MenuAncestry {
    $chain = New-Object System.Collections.Generic.List[object]
    if ($env:AGENT_MENU_ANCESTRY) {
        foreach ($line in [IO.File]::ReadAllLines($env:AGENT_MENU_ANCESTRY)) {
            if ($line.Trim() -eq '') { continue }
            $f = $line.Split("`t")
            $ms = $null
            if ($f.Count -gt 2) { $ms = ConvertTo-RestoreMs $f[2].Trim() }
            $chain.Add(@{ Pid = [int64]$f[0]; Name = $(if ($f.Count -gt 1) { $f[1] } else { '' }); StartMs = $ms })
        }
        return $chain
    }
    $procs = @{}
    foreach ($p in Get-CimInstance Win32_Process -Property Name, ProcessId, ParentProcessId, CreationDate) {
        if ($null -eq $p.CreationDate) { continue }
        $procs[[int64]$p.ProcessId] = @{ Name = $p.Name; Parent = [int64]$p.ParentProcessId; Created = $p.CreationDate.ToFileTimeUtc() }
    }
    $cur = [int64]$PID
    for ($n = 0; $n -lt 64; $n++) {
        if (-not $procs.ContainsKey($cur)) { break }
        $parentId = $procs[$cur].Parent
        if ($parentId -eq $cur -or -not $procs.ContainsKey($parentId)) { break }
        $parent = $procs[$parentId]
        if ($parent.Created -gt $procs[$cur].Created) { break }     # a reused pid: the real parent is gone
        $chain.Add(@{ Pid = $parentId; Name = $parent.Name; StartMs = [int64](($parent.Created - 116444736000000000) / 10000) })
        $cur = $parentId
    }
    return $chain
}
# A Warp process, by the record's rule: its file name starts with "warp".
function Test-WarpName([string]$Name) {
    return [IO.Path]::GetFileName("$Name").ToLowerInvariant().StartsWith('warp')
}
function Get-MenuWarp {
    foreach ($p in Get-MenuAncestry) {
        if (-not (Test-WarpName $p.Name)) { continue }
        if ($null -eq $p.StartMs) { return $null }
        return @{ Pid = [int64]$p.Pid; StartMs = [int64]$p.StartMs; Start = (ConvertTo-RestoreIso $p.StartMs) }
    }
    return $null
}
# Whether a Warp process with this id and start time still runs: one process lookup.
function Test-WarpRunning([int64]$WarpPid, [int64]$StartMs) {
    if ($env:AGENT_MENU_ANCESTRY) {
        foreach ($p in Get-MenuAncestry) {
            if ($p.Pid -eq $WarpPid -and (Test-WarpName $p.Name) -and $null -ne $p.StartMs -and [math]::Abs($p.StartMs - $StartMs) -le $script:RestoreSameStartMs) { return $true }
        }
        return $false
    }
    try {
        $p = [Diagnostics.Process]::GetProcessById([int]$WarpPid)
        if (-not (Test-WarpName $p.ProcessName)) { return $false }
        $ms = [int64](($p.StartTime.ToUniversalTime().Ticks - 621355968000000000) / 10000)
        return ([math]::Abs($ms - $StartMs) -le $script:RestoreSameStartMs)
    } catch {
        return $false
    }
}
# The current Warp, @{ Pid; Start; StartMs }, when this is a fresh start; $null when the tab
# is in the Warp last restored for, or in no Warp at all.
function Get-FreshWarp($State) {
    if ($null -ne $State -and (Test-WarpRunning $State.Pid $State.StartMs)) { return $null }
    $warp = Get-MenuWarp
    if ($null -eq $warp) { return $null }
    if ($null -ne $State -and $State.Pid -eq $warp.Pid -and [math]::Abs($State.StartMs - $warp.StartMs) -le $script:RestoreSameStartMs) { return $null }
    return $warp
}

# --- The lock: an exclusive create of one file per Warp instance. Exactly one caller gets
# $true; the file stays until a later Warp's restore deletes it.
function Get-RestoreLockPath($Warp) { return (Join-Path (Get-AgentMenuDir) ('restore-{0}-{1}.lock' -f $Warp.Pid, $Warp.StartMs)) }
function Enter-RestoreLock($Warp) {
    $path = Get-RestoreLockPath $Warp
    try {
        $dir = Split-Path -Parent $path
        if (-not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
        $fs = New-Object IO.FileStream($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $b = [Text.Encoding]::ASCII.GetBytes("$PID`n"); $fs.Write($b, 0, $b.Length) } finally { $fs.Dispose() }
        return $true
    } catch {
        return $false
    }
}
function Clear-OldRestoreLocks($Warp) {
    $keep = Split-Path -Leaf (Get-RestoreLockPath $Warp)
    foreach ($f in [IO.Directory]::GetFiles((Get-AgentMenuDir), 'restore-*.lock')) {
        if ([IO.Path]::GetFileName($f) -cne $keep) { try { [IO.File]::Delete($f) } catch { } }
    }
}

# --- The reopen tab config for one due chat (a record from restore-due).
# A PowerShell single-quoted literal: every character PowerShell reads as a single quote is
# doubled, the curly ones too, as in new-warp-chat.
function ConvertTo-PsLiteral([string]$Text) {
    $quoteClass = "['" + [char]0x2018 + [char]0x2019 + [char]0x201A + [char]0x201B + "]"
    return "'" + ($Text -replace $quoteClass, '$0$0') + "'"
}
# A TOML basic string: backslash and double quote escaped, control characters as \uXXXX.
function ConvertTo-TomlString([string]$Text) {
    $s = $Text.Replace('\', '\\').Replace('"', '\"')
    $s = [regex]::Replace($s, '[\x00-\x1f\x7f]', { param($m) '\u{0:X4}' -f [int][char]$m.Value })
    return '"' + $s + '"'
}
function New-ReopenTabConfig($Config, $Chat, [string]$TabConfigsDir) {
    $mode = "$($Chat.mode)"
    $line = Get-SessionResumeCommand $Config $Chat.entry $Chat.session_id $mode
    if ($null -eq $line) { return $null }
    $name = $script:ReopenPrefix + $Chat.session_id
    $path = Join-Path $TabConfigsDir "$name.toml"
    $command = 'Remove-Item -LiteralPath ' + (ConvertTo-PsLiteral $path) + ' -ErrorAction SilentlyContinue; ' +
        'Set-Location -LiteralPath ' + (ConvertTo-PsLiteral $Chat.folder) + ' -ErrorAction Stop; ' +
        '$env:AGENT_MENU_ENTRY = ' + (ConvertTo-PsLiteral $Chat.entry) + '; $env:AGENT_MENU_MODE = ' + (ConvertTo-PsLiteral $mode) + '; ' +
        $line + '; Remove-Item Env:\AGENT_MENU_ENTRY, Env:\AGENT_MENU_MODE -ErrorAction SilentlyContinue'
    $title = [IO.Path]::GetFileName($Chat.folder.TrimEnd('\', '/'))
    if (-not $title) { $title = $Chat.folder }
    $text = "# Warp tab config written by the agent menu at a fresh Warp start: it reopens one chat and deletes itself.`n" +
        "name = $(ConvertTo-TomlString $title)`n`n[[panes]]`nid = `"main`"`ntype = `"terminal`"`n" +
        "directory = $(ConvertTo-TomlString $Chat.folder)`ncommands = [$(ConvertTo-TomlString $command)]`n"
    return @{ Name = $name; Path = $path; Text = $text; Command = $command; Line = $line }
}
function Remove-StaleReopenConfigs([string]$TabConfigsDir) {
    if (-not [IO.Directory]::Exists($TabConfigsDir)) { return }
    foreach ($f in [IO.Directory]::GetFiles($TabConfigsDir, "$($script:ReopenPrefix)*.toml")) { try { [IO.File]::Delete($f) } catch { } }
}

# --- Opening a link. A Claude Code chat's CLAUDE* variables (CLAUDE_CODE_CHILD_SESSION among
# them) turn off a new chat's transcript when they reach it, so they and the ANTHROPIC* ones
# are removed for the call and put back after it. The strip is defensive: a running Warp builds
# the tab from its own environment, so the tab gets none of them (observed); only a link that
# starts a new Warp (no Warp holds the single-instance lock) would carry them into that Warp
# and its tabs. The new-warp-chat launcher uses this too.
function Invoke-WithoutAgentEnv([scriptblock]$Script) {
    $saved = @{}
    foreach ($v in @(Get-ChildItem Env: | Where-Object { $_.Name -match '^(CLAUDE|ANTHROPIC)' })) {
        $saved[$v.Name] = $v.Value
        Remove-Item -LiteralPath "Env:\$($v.Name)"
    }
    try { & $Script }
    finally { foreach ($k in $saved.Keys) { Set-Item -LiteralPath "Env:\$k" -Value $saved[$k] } }
}
function Open-WarpLink([string]$Link) {
    if ($env:AGENT_MENU_OPEN_LINK) { & $env:AGENT_MENU_OPEN_LINK $Link | Out-Null; return }
    Start-Process $Link
}

# --- Where a link goes. A warp:// link starts a new warp.exe (Warp registers itself as the
# handler with "<warp.exe>" "%0"), and that process forwards the link to the running Warp over
# a named pipe only when another Warp holds the single-instance lock, a named mutex
# Local\Warp<channel>_SingleInstance. With no holder it becomes a second Warp and opens the
# link in a new window of its own. A Warp that started while an earlier one was still closing
# never takes the lock, so after a quick restart the first link starts a second Warp, which
# then holds the lock, and every later link joins it. The chats skill's link check uses this
# probe too, on every channel. Each channel has its own lock and its own link scheme; the
# restore's links are always warp://, which Windows hands to the Stable build, so the restore
# probes only the Stable lock ($script:RestoreLinkChannel): a Preview or Dev Warp holding its
# own lock cannot take a warp:// link. CHATS_WARP_LOCK (tests) names the mutex instead; a
# {channel} in it stands for the channel name.
$script:WarpChannels = 'Stable', 'Preview', 'Dev', 'Local', 'Oss'
$script:RestoreLinkChannel = 'Stable'
function Test-WarpLinkLock([string[]]$Channels = $script:WarpChannels) {
    if ($env:CHATS_WARP_LOCK -and $env:CHATS_WARP_LOCK.Contains('{channel}')) { $names = @(foreach ($c in $Channels) { $env:CHATS_WARP_LOCK.Replace('{channel}', $c) }) }
    elseif ($env:CHATS_WARP_LOCK) { $names = @($env:CHATS_WARP_LOCK) }
    else { $names = @(foreach ($c in $Channels) { "Local\Warp$($c)_SingleInstance" }) }
    foreach ($n in $names) {
        $m = $null
        try {
            if ([Threading.Mutex]::TryOpenExisting($n, [ref]$m)) { $m.Dispose(); return $true }
        } catch [UnauthorizedAccessException] {
            return $true
        } catch { }
    }
    return $false
}
# The Warp processes (file name starting with "warp"), @{ Pid; Name; Parent; StartMs } each:
# one CIM query, or the CHATS_WARP_PROCESSES file in tests (StartMs $null without a start).
function Get-WarpProcesses {
    $procs = New-Object System.Collections.Generic.List[object]
    if ($env:CHATS_WARP_PROCESSES) {
        foreach ($line in [IO.File]::ReadAllLines($env:CHATS_WARP_PROCESSES)) {
            $f = $line.Split("`t")
            if ($f.Count -lt 3 -or $f[0] -notmatch '^\d+$' -or $f[2] -notmatch '^\d+$') { continue }
            $ms = $null
            if ($f.Count -gt 3) { $ms = ConvertTo-RestoreMs $f[3].Trim() }
            $procs.Add(@{ Pid = [int64]$f[0]; Name = $f[1]; Parent = [int64]$f[2]; StartMs = $ms })
        }
    } elseif (-not $env:AGENT_MENU_OPEN_LINK) {
        foreach ($p in Get-CimInstance Win32_Process -Filter "Name LIKE 'warp%'" -Property Name, ProcessId, ParentProcessId, CreationDate) {
            $ms = $null
            if ($null -ne $p.CreationDate) { $ms = [int64](($p.CreationDate.ToFileTimeUtc() - 116444736000000000) / 10000) }
            $procs.Add(@{ Pid = [int64]$p.ProcessId; Name = $p.Name; Parent = [int64]$p.ParentProcessId; StartMs = $ms })
        }
    }
    return , $procs
}
# The new Warp a link started: the one Warp program (a Warp process whose parent is not a Warp
# process, so not Warp's crash-recovery helper) other than this tab's Warp that started at or
# after SinceMs (to the same 2 s as elsewhere). $null when there is none, or more than one.
function Find-NewWarp($Warp, [int64]$SinceMs) {
    $procs = Get-WarpProcesses
    $warpPids = @{}
    foreach ($p in $procs) { if (Test-WarpName $p.Name) { $warpPids[$p.Pid] = $true } }
    $found = @()
    foreach ($p in $procs) {
        if (-not (Test-WarpName $p.Name) -or $p.Pid -eq $Warp.Pid -or $warpPids.ContainsKey($p.Parent) -or $null -eq $p.StartMs) { continue }
        if ($p.StartMs -lt $SinceMs - $script:RestoreSameStartMs) { continue }
        $found += $p
    }
    if ($found.Count -ne 1) { return $null }
    return @{ Pid = [int64]$found[0].Pid; StartMs = [int64]$found[0].StartMs; Start = (ConvertTo-RestoreIso $found[0].StartMs) }
}
# Whether the first link would start a new Warp: no Warp holds the lock. In tests (a stub link
# opener) the lock is probed only when CHATS_WARP_LOCK names one.
function Test-LinkStartsNewWarp { return ((Get-RestoreProbe) -ceq 'not-held') }
# The probe's result for the log: held, not-held, or not-probed (tests without CHATS_WARP_LOCK).
function Get-RestoreProbe {
    if ($env:AGENT_MENU_OPEN_LINK -and -not $env:CHATS_WARP_LOCK) { return 'not-probed' }
    if (Test-WarpLinkLock $script:RestoreLinkChannel) { return 'held' }
    return 'not-held'
}
# The lock the restore probes, as the log names it.
function Get-RestoreLockName {
    if ($env:CHATS_WARP_LOCK) { return $env:CHATS_WARP_LOCK.Replace('{channel}', $script:RestoreLinkChannel) }
    return "Local\Warp$($script:RestoreLinkChannel)_SingleInstance"
}

# --- The restore's own lines in restore-log.txt, appended to the block restore-due just wrote
# (so they are kept and pruned with it), one per step, the time second:
#   probe <time> <lock name> held|not-held|not-probed
#   path <time> normal|split
#   link <time> <session id>        a chat sent by link (link-failed: it could not be opened)
#   here <time> <session id>        the first chat, handed to this tab to run (normal path)
#   wait <time> held warp=<pid>|held warp=unknown|not-held after <n> s   (split path)
#   reprobe <time> held|not-held    before each later link (split path)
#   done <time> stamped=<ids or -> warp=<pid or -> recorded=<pid>
# Session ids and process ids only, as in the rest of the log. Best effort.
function Add-RestoreLogLine([string]$Event, [string]$Text) {
    try {
        $path = Get-RestoreLogPath
        if (-not [IO.File]::Exists($path)) { return }
        $line = '{0} {1} {2}' -f $Event, (ConvertTo-RestoreIso (Get-NowEpochMs)), ([regex]::Replace($Text, '[\x00-\x1f]', ' '))
        [IO.File]::AppendAllText($path, "$line`n", [Text.UTF8Encoding]::new($false))
    } catch { }
}
function Format-RestoreIds($Ids) { if (@($Ids).Count -eq 0) { return '-' }; return (@($Ids) -join ',') }

# --- The split restore: no Warp holds the lock, so the first link starts a new Warp. Every
# chat goes by link, the first one first; after it, the restore waits for the new Warp to hold
# the lock before the next link (which would otherwise start yet another Warp), then records
# that Warp, and probes the lock again before each later link. A chat is stamped only once a
# Warp holds the lock after its link; when none does, it and every unsent chat stay due (a
# chat that does not come back is worse than a rare second copy). This tab runs no chat.
# Returns $null (the normal menu).
$script:NewWarpWaitMs = 15000
$script:NewWarpPollMs = 250
function Get-NowEpochMs { return [int64](([DateTime]::UtcNow.Ticks - 621355968000000000) / 10000) }
function Invoke-SplitRestore($Plans, $Warp, [string]$TabDir, [switch]$DryRun) {
    $why = 'no running Warp holds Warp''s single-instance lock (this Warp most likely started while an earlier one was still closing), so the first warp:// link starts a new Warp in a window of its own'
    if ($DryRun) {
        Write-Host "agent-menu: $why; every chat would open there by link, and this tab would show the menu"
        foreach ($r in $Plans) { Write-Host "agent-menu: would reopen in a new tab, in $($r.Chat.folder): $($r.Plan.Line)" }
        return $null
    }
    Write-Host ('agent-menu: reopening {0} chat(s) that were open when Warp closed, all in a new tab: {1}' -f $Plans.Count, $why) -ForegroundColor DarkGray
    if (-not [IO.Directory]::Exists($TabDir)) { [void][IO.Directory]::CreateDirectory($TabDir) }
    $s = @{ Target = $null; Held = $true; Sent = 0; Waited = $false; Lost = $false }
    $stamped = New-Object System.Collections.Generic.List[string]
    Invoke-WithoutAgentEnv {
        for ($i = 0; $i -lt $Plans.Count; $i++) {
            if ($s.Sent -gt 0) {
                Start-Sleep -Milliseconds $script:ReopenDelayMs
                # The Warp the chats went to must still hold the lock, or this link would start
                # yet another Warp.
                $still = Test-WarpLinkLock $script:RestoreLinkChannel
                Add-RestoreLogLine 'reprobe' $(if ($still) { 'held' } else { 'not-held' })
                if (-not $still) {
                    $s.Lost = $true
                    Write-Host "agent-menu: the Warp the reopened chats went to no longer holds the single-instance lock, so the other $($Plans.Count - $i) chat(s) are not reopened now (each would start yet another Warp); they stay due: quit Warp fully, start it again, and they come back" -ForegroundColor Yellow
                    break
                }
            }
            $x = $Plans[$i]
            $sinceMs = Get-NowEpochMs
            try {
                [IO.File]::WriteAllText($x.Plan.Path, $x.Plan.Text, [Text.UTF8Encoding]::new($false))
                Open-WarpLink "warp://tab_config/$($x.Plan.Name)"
            } catch {
                Write-Host "agent-menu: could not reopen chat $($x.Chat.session_id): $($_.Exception.Message)" -ForegroundColor Yellow
                Add-RestoreLogLine 'link-failed' $x.Chat.session_id
                continue
            }
            Add-RestoreLogLine 'link' $x.Chat.session_id
            $s.Sent++
            if (-not $s.Waited) {
                # The first link sent: wait for the Warp it started to hold the lock, and find it.
                $s.Waited = $true
                $sw = [Diagnostics.Stopwatch]::StartNew()
                while ($true) {
                    if (Test-WarpLinkLock $script:RestoreLinkChannel) {
                        $s.Target = Find-NewWarp $Warp $sinceMs
                        if ($null -ne $s.Target -or $sw.ElapsedMilliseconds -ge $script:NewWarpWaitMs) { break }
                    } elseif ($sw.ElapsedMilliseconds -ge $script:NewWarpWaitMs) { $s.Held = $false; break }
                    Start-Sleep -Milliseconds $script:NewWarpPollMs
                }
                if (-not $s.Held) { Add-RestoreLogLine 'wait' ('not-held after {0} s' -f [math]::Round($sw.ElapsedMilliseconds / 1000, 1)) }
                elseif ($null -ne $s.Target) { Add-RestoreLogLine 'wait' "held warp=$($s.Target.Pid)" }
                else { Add-RestoreLogLine 'wait' 'held warp=unknown' }
            }
            if (-not $s.Held) {
                # No Warp confirmed the first link: its chat may not have opened, so it is not
                # stamped, and nothing more is sent. Every chat stays due.
                Write-Host "agent-menu: the link for chat $($x.Chat.session_id) was sent, but no Warp took the single-instance lock within $([int]($script:NewWarpWaitMs / 1000)) s, so that chat may not have opened and the other $($Plans.Count - $i - 1) chat(s) are not reopened now (each would start yet another Warp); all $($Plans.Count) chat(s) stay due: quit Warp fully, start it again, and they come back" -ForegroundColor Yellow
                break
            }
            $stampWarp = $Warp
            if ($null -ne $s.Target) { $stampWarp = $s.Target }
            [void](Set-ReopenStamp $x.Chat.session_id $stampWarp)
            $stamped.Add($x.Chat.session_id)
        }
    }
    $stampPid = '-'
    if ($stamped.Count -gt 0) { $stampPid = $(if ($null -ne $s.Target) { $s.Target.Pid } else { $Warp.Pid }) }
    $recorded = $(if ($null -ne $s.Target) { $s.Target.Pid } else { $Warp.Pid })
    Add-RestoreLogLine 'done' "stamped=$(Format-RestoreIds $stamped) warp=$stampPid recorded=$recorded"
    if ($null -ne $s.Target) {
        Write-RestoreState $s.Target
        Write-Host "agent-menu: the reopened chats are in the Warp window that started for them (Warp process $($s.Target.Pid)); this tab runs none of them" -ForegroundColor Yellow
    } elseif ($s.Sent -gt 0 -and $s.Held) {
        Write-Host 'agent-menu: the reopened chats are in another Warp window; this tab runs none of them' -ForegroundColor Yellow
    }
    return $null
}

# --- The whole restore, run by the menu before its home screen.
function Invoke-StartRestore($Config, [switch]$DryRun) {
    $state = Read-RestoreState
    $warp = Get-FreshWarp $state
    if ($null -eq $warp) { return $null }
    $dueScript = Join-Path $PSScriptRoot 'restore-due.ps1'
    if (-not [IO.File]::Exists($dueScript)) { return $null }
    if (-not $DryRun) {
        if (-not (Enter-RestoreLock $warp)) { return $null }
        Write-RestoreState $warp
        Clear-OldRestoreLocks $warp
    }
    $firstRestore = ($null -eq $state)
    . $dueScript
    $verdicts = @(Get-ChatVerdicts @(Read-OpenChats) $warp.Pid $warp.StartMs -LatestOnly:$firstRestore)
    if (-not $DryRun) {
        Write-RestoreLog $verdicts $warp.Pid
        [void](Invoke-ChatPrune $verdicts)
    }
    $tabDir = Get-WarpTabConfigsDir
    if (-not $DryRun) { Remove-StaleReopenConfigs $tabDir }
    $plans = New-Object System.Collections.Generic.List[object]
    foreach ($c in $verdicts) {
        if ($c.verdict -ne 'due') { continue }
        if (-not (Test-Path -LiteralPath $c.folder -PathType Container)) {
            Write-Host "agent-menu: not reopening chat $($c.session_id): its folder $($c.folder) no longer exists" -ForegroundColor Yellow
            continue
        }
        $p = New-ReopenTabConfig $Config $c $tabDir
        if ($null -eq $p) {
            Write-Host "agent-menu: not reopening chat $($c.session_id): agents.yaml has no '$($c.entry)' entry with a resume line" -ForegroundColor Yellow
            continue
        }
        $plans.Add(@{ Chat = $c; Plan = $p })
    }
    if ($plans.Count -eq 0) { return $null }
    # No Warp holds the single-instance lock: the first link would start a new Warp, so every
    # chat goes there by link (ONE WINDOW above), and this tab shows the menu.
    $probe = Get-RestoreProbe
    if (-not $DryRun) {
        Add-RestoreLogLine 'probe' "$(Get-RestoreLockName) $probe"
        Add-RestoreLogLine 'path' $(if ($probe -ceq 'not-held') { 'split' } else { 'normal' })
    }
    if ($probe -ceq 'not-held') { return (Invoke-SplitRestore $plans $warp $tabDir -DryRun:$DryRun) }
    $rest = @($plans | Select-Object -Skip 1)
    $stamped = New-Object System.Collections.Generic.List[string]
    if ($DryRun) {
        foreach ($r in $rest) { Write-Host "agent-menu: would reopen in a new tab, in $($r.Chat.folder): $($r.Plan.Line)" }
    } else {
        Write-Host ('agent-menu: reopening {0} chat(s) that were open when Warp closed' -f $plans.Count) -ForegroundColor DarkGray
        if ($rest.Count -gt 0) {
            if (-not [IO.Directory]::Exists($tabDir)) { [void][IO.Directory]::CreateDirectory($tabDir) }
            Invoke-WithoutAgentEnv {
                for ($i = 0; $i -lt $rest.Count; $i++) {
                    if ($i -gt 0) { Start-Sleep -Milliseconds $script:ReopenDelayMs }
                    $p = $rest[$i].Plan
                    try {
                        [IO.File]::WriteAllText($p.Path, $p.Text, [Text.UTF8Encoding]::new($false))
                        Open-WarpLink "warp://tab_config/$($p.Name)"
                    } catch {
                        Write-Host "agent-menu: could not reopen chat $($rest[$i].Chat.session_id): $($_.Exception.Message)" -ForegroundColor Yellow
                        Add-RestoreLogLine 'link-failed' $rest[$i].Chat.session_id
                        continue
                    }
                    Add-RestoreLogLine 'link' $rest[$i].Chat.session_id
                    [void](Set-ReopenStamp $rest[$i].Chat.session_id $warp)
                    $stamped.Add($rest[$i].Chat.session_id)
                }
            }
        }
    }
    $first = $plans[0]
    if (-not $DryRun) {
        [void](Set-ReopenStamp $first.Chat.session_id $warp)
        $stamped.Insert(0, $first.Chat.session_id)
        Add-RestoreLogLine 'here' $first.Chat.session_id
        Add-RestoreLogLine 'done' "stamped=$(Format-RestoreIds $stamped) warp=$($warp.Pid) recorded=$($warp.Pid)"
    }
    return @{ Dir = $first.Chat.folder; Line = $first.Plan.Line; Entry = $first.Chat.entry; Mode = "$($first.Chat.mode)"; Id = $first.Chat.session_id }
}
