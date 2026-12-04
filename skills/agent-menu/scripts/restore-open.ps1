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
  (Write-RestoreLog), the last 10 restores kept. With no restore-state.txt yet (the first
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
    Invoke-StartRestore <config> [-DryRun]
                                    the whole restore; the first chat, @{ Dir; Line; Entry; Mode;
                                    Id }, or $null for the normal menu. -DryRun (the menu's
                                    -NoLaunch) changes nothing and prints the tabs it would open.

  Environment (tests only):
    AGENT_MENU_ANCESTRY    a file standing in for the process table: one
                           `<pid><TAB><name><TAB><start>` line per process, from the tab
                           shell's parent upward; a process not listed is not running
    AGENT_MENU_OPEN_LINK   a script run as `& <script> <link>` instead of Start-Process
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
    $rest = @($plans | Select-Object -Skip 1)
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
                        continue
                    }
                    [void](Set-ReopenStamp $rest[$i].Chat.session_id $warp)
                }
            }
        }
    }
    $first = $plans[0]
    if (-not $DryRun) { [void](Set-ReopenStamp $first.Chat.session_id $warp) }
    return @{ Dir = $first.Chat.folder; Line = $first.Plan.Line; Entry = $first.Chat.entry; Mode = "$($first.Chat.mode)"; Id = $first.Chat.session_id }
}
