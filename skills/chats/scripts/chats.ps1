<#
.SYNOPSIS
  chats - lists the Claude Code and Codex chats open in Warp tabs now and the chats due back
  since Warp last closed, and reopens chats in new tabs of the running Warp window. Windows
  PowerShell 5.1. The macOS and Linux twin is chats.sh and prints the same lines.

.DESCRIPTION
      chats.ps1 list
      chats.ps1 restore [<session id>] [--dry-run] [--allow-new-window]
      chats.ps1 open <folder or project> [<first prompt>] [--anyway] [--allow-new-window]
      chats.ps1 help

  It reads the agent menu's open-chat record (open-chats\ in the agent-menu folder) through
  the plugin's own agent-menu scripts, dot-sourced from ..\..\agent-menu\scripts: the record
  and the due rule from restore-due.ps1; the current Warp, the reopen tab configs and the link
  from restore-open.ps1; agents.yaml, the session store and the process snapshot from
  agent-config.ps1. It never prunes the record (the menu's restore at a fresh Warp start owns
  that) and never changes agents.yaml.

  OPEN. A record is open when it is the newest record of its chat process (not superseded
  after a /clear or an in-chat /resume), has no end, and its chat process is alive: a process
  with the record's chat_pid whose start time is within 2 s of chat_start (a missing start
  matches on the id alone). That is the agent menu's Resume "(open)" mark, except that the
  chat this script runs under counts too; it is marked "(this chat)".
  A chat is open too when a live process's command line resumes its session id (Claude Code:
  the whole id after --resume or -r, or --resume=<id>; Codex: the whole id as an argument
  after `resume`), whatever its record says, unless that process is the chat process of
  another chat's newest record (the tab moved on after a /clear or an in-chat /resume). This
  catches a reopened chat whose record was not updated: a Claude Code SessionStart hook that
  did not run, or a Codex chat, which is recorded only at its first prompt. Its title starts
  with "(record not updated)".

  DUE. restore-due's verdict against the current Warp, the nearest Warp process above this
  script, with -LatestOnly while no restore has run yet (no restore-state.txt), as the menu's
  restore decides it. Records under the current Warp are never due. A due chat whose process
  is alive (it runs in another Warp instance) is listed as open and never reopened. Outside
  a Warp tab nothing is due.

  list   One line per chat, the open chats first, then the due ones, each group in the order
         the chats were first opened:
             <open|due> TAB <harness> TAB <session id> TAB <folder> TAB <title>
         The title comes from Claude Code's session store, as the menu's Resume reads it (the
         entry's mode's `sessions` store when set); "(no transcript)" when the store has no
         file for the chat, "(no title)" for a harness without a store reader. Notes go to
         stderr. Exit 0.

  restore
         With no id, reopens every due chat that is not open, each in a new tab of the running
         Warp window, in the order first opened, 1.5 s apart. With an id, reopens that one
         chat from any record (a closed one too). The calling chat stays as it is. A chat that
         is open now is never reopened: without an id it is skipped with a message, with an id
         the command refuses. A chat whose folder is gone or whose entry has no resume line in
         agents.yaml is skipped (with an id: refused). Each tab comes from restore-open's
         self-deleting tab config and opens through warp://tab_config/<name> with the CLAUDE*
         and ANTHROPIC* variables removed. --dry-run prints what it would open and changes
         nothing. Exit 0, 1 on a refusal, 2 on bad arguments.

         Before the first link it checks that the link reaches this Warp. A warp:// link
         starts a new warp.exe, which hands the link to the running Warp only when a Warp
         holds Warp's single-instance lock (a named mutex); with no holder the new process
         becomes a second Warp and opens the tab in a new window of its own. So restore
         refuses when no Warp holds the lock, or when another Warp process of the same
         program runs beside this one (the link would reach whichever holds the lock).
         --allow-new-window opens the tabs anyway.

  open   Starts a NEW chat of the calling harness in a new tab of the running Warp window, in
         a folder: a path (relative to the current folder; ~ is the home folder), or a
         project name, a folder directly under the agent menu's projects root as its Project
         list shows them (agent-config's Get-ProjectList; a plain name is looked up there
         first, matched exactly, else ignoring case). The optional prompt, one argument,
         becomes the chat's first prompt. An argument that starts with - and holds no space is
         an option; -- ends the options.
         The chat gets the caller's setup: the agents.yaml entry and mode in the caller's
         AGENT_MENU_ENTRY and AGENT_MENU_MODE, launched with that entry's `new` line (the
         mode's own when it sets one); without an entry, the harness's default (agents.yaml's
         claude or codex block, else Warp's standing tab config, else the bare command). The
         harness is the calling chat's: its record's harness when it is in the record, else
         Warp's AI_AGENT, else CLAUDECODE (Claude Code) or CODEX_THREAD_ID (Codex).
         The tab comes from the new-warp-chat launcher (..\..\new-warp-chat\scripts), which
         writes the self-deleting tab config, bakes the prompt in, and opens the link with
         the CLAUDE* and ANTHROPIC* variables removed.
         A chat already open in that folder (open as list decides it, this chat included)
         stops it: it prints that chat's list line (state, harness, session id, folder,
         title) on stdout and says on stderr that --anyway opens a second one, and opens
         nothing. It refuses outside a Warp tab, and when the link would not reach this Warp
         (the check above) unless --allow-new-window. Exit 0 opened, 1 refused, 2 bad
         arguments, 3 a chat is already open there.

  help   This usage. Exit 0.

  Environment (tests only), besides the agent menu's own (AGENT_MENU_DIR, WARP_TAB_CONFIGS_DIR,
  CLAUDE_CONFIG_DIR, AGENT_MENU_ANCESTRY, AGENT_MENU_PROCESS_SNAPSHOT, AGENT_MENU_OPEN_LINK; a
  snapshot line may carry the process's command line as a fourth field):
    CHATS_WARP_LOCK        the mutex name the link check probes instead of Warp's
    CHATS_WARP_PROCESSES   a file standing in for the Warp processes, one
                           `<pid><TAB><name><TAB><parent pid>` line per process
  With AGENT_MENU_OPEN_LINK set, each link check runs only when its stand-in is set.
#>

# Read before anything is dot-sourced.
$script:ChatsArgv = @($args)
$script:ChatsSelf = $PSCommandPath
$script:ChatsMenuScripts = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', 'agent-menu', 'scripts'))
$script:ChatsLauncher = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', 'new-warp-chat', 'scripts', 'new-warp-chat.ps1'))

# --- Output. Run as its own process (powershell.exe -File <this script>), the lines are
# written as UTF-8 bytes with LF line ends, since PowerShell would encode them in the
# console's code page; called from PowerShell they are strings (stdout) or host error lines.
function Test-ChatsFileEntry {
    $a = [Environment]::GetCommandLineArgs()
    for ($i = 0; $i -lt $a.Count - 1; $i++) {
        if ($a[$i] -match '^[-/]f(i(le?)?)?$') {
            try { return ([IO.Path]::GetFullPath($a[$i + 1]) -ieq $script:ChatsSelf) } catch { return $false }
        }
    }
    return $false
}
$script:ChatsRaw = Test-ChatsFileEntry
function Write-ChatsLine([string]$Text, [switch]$Err) {
    if ($script:ChatsRaw) {
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes($Text + "`n")
        if ($Err) { $s = [Console]::OpenStandardError() } else { $s = [Console]::OpenStandardOutput() }
        $s.Write($bytes, 0, $bytes.Length)
        $s.Flush()
    } elseif ($Err) {
        $Host.UI.WriteErrorLine($Text)
    } else {
        Write-Output $Text
    }
}

$script:ChatsUsage = @(
    'usage: chats.ps1 list',
    '       chats.ps1 restore [<session id>] [--dry-run] [--allow-new-window]',
    '       chats.ps1 open <folder or project> [<first prompt>] [--anyway] [--allow-new-window]',
    '       chats.ps1 help'
)

foreach ($f in 'agent-config.ps1', 'restore-due.ps1', 'restore-open.ps1') {
    if (-not [IO.File]::Exists([IO.Path]::Combine($script:ChatsMenuScripts, $f))) {
        Write-ChatsLine "chats: the agent menu's $f is missing from $($script:ChatsMenuScripts)" -Err
        exit 1
    }
}
. ([IO.Path]::Combine($script:ChatsMenuScripts, 'agent-config.ps1'))
. ([IO.Path]::Combine($script:ChatsMenuScripts, 'restore-due.ps1'))
. ([IO.Path]::Combine($script:ChatsMenuScripts, 'restore-open.ps1'))

# --- The process table: one CIM Win32_Process query, as agent-config's Get-ProcessSnapshot
# takes it (@{ <pid> = @{ Parent; StartMs } }), each process with its CommandLine too ($null
# when Windows withholds it). AGENT_MENU_PROCESS_SNAPSHOT stands in for it as for the menu; an
# optional fourth field there is the command line.
function Get-ChatsProcesses {
    if ($env:AGENT_MENU_PROCESS_SNAPSHOT) {
        $snap = Get-ProcessSnapshot
        foreach ($line in [IO.File]::ReadAllLines($env:AGENT_MENU_PROCESS_SNAPSHOT)) {
            $f = $line.Split([char]9, 4)
            if ($f.Count -eq 4 -and $f[0] -match '^\d+$' -and $snap.ContainsKey([int64]$f[0])) { $snap[[int64]$f[0]].CommandLine = $f[3] }
        }
        return $snap
    }
    $snap = @{}
    foreach ($p in Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, CreationDate, CommandLine) {
        $start = $null
        if ($p.CreationDate) { $start = ConvertTo-UnixMs $p.CreationDate.ToUniversalTime() }
        $snap[[int64]$p.ProcessId] = @{ Parent = [int64]$p.ParentProcessId; StartMs = $start; CommandLine = $p.CommandLine }
    }
    return $snap
}

# Whether a command line resumes a chat comes from restore-due.ps1 (Split-CommandLine and
# Test-ResumesChat), which the agent menu's gone sweep uses too: for Claude Code the whole id
# after --resume or -r (or in --resume=<id>), for Codex the whole id as any argument after
# `resume`.

# Open by command line. A live process whose command line resumes a chat's session id runs
# that chat even when the record does not show it: Claude Code's SessionStart hook may not
# have updated the record, and Codex records a chat only at its first prompt. Such a chat is
# open (chats_open, chats_resumed; chats_self when the process is in -Chain). A process that
# is the chat process of another chat's newest record does not count: that tab moved on to the
# other chat (a /clear or an in-chat /resume keeps the command line it started with).
function Set-ResumedChats($Records, $Snap, $Chain) {
    $claims = @($Records | Where-Object { $null -eq $_.superseded_by -and $null -ne $_.chat_pid })
    foreach ($r in $Records) {
        if ($r.chats_open -or ($r.harness -cne 'claude' -and $r.harness -cne 'codex')) { continue }
        $id = [string]$r.session_id
        if (-not $id) { continue }
        foreach ($procPid in @($Snap.Keys)) {
            $p = $Snap[$procPid]
            $line = [string]$p.CommandLine
            if (-not $line.Contains($id)) { continue }
            if (-not (Test-ResumesChat (Split-CommandLine $line) $r.harness $id)) { continue }
            $other = $false
            foreach ($c in $claims) {
                if ($c.session_id -cne $id -and (Test-SameProcess $c.chat_pid $c.chat_start_ms $procPid $p.StartMs)) { $other = $true; break }
            }
            if ($other) { continue }
            $r.chats_open = $true
            $r.chats_resumed = $true
            foreach ($a in $Chain) {
                if (Test-SameProcess $procPid $p.StartMs $a.Pid $a.StartMs) { $r.chats_self = $true; break }
            }
        }
    }
}

# --- The chats: every record with its verdict, plus open and this-chat marks, and the Warp
# this script runs in.
#   @{ Warp = @{ Pid; StartMs; Start } or $null; Records = <records, first-start order> }
# Each record gets chats_open, chats_self, chats_resumed (open by command line only) and
# chats_state ('open', 'due' or '').
function Get-ChatsContext {
    $chain = @(Get-MenuAncestry)
    # The nearest Warp above, by restore-open's rule (Get-MenuWarp), from the same walk.
    $warp = $null
    foreach ($p in $chain) {
        if (-not (Test-WarpName $p.Name)) { continue }
        if ($null -ne $p.StartMs) { $warp = @{ Pid = [int64]$p.Pid; StartMs = [int64]$p.StartMs; Start = (ConvertTo-RestoreIso $p.StartMs); Name = $p.Name } }
        break
    }
    $records = @(Read-OpenChats)
    if ($null -ne $warp) {
        $latestOnly = ($null -eq (Read-RestoreState))
        $ordered = @(Get-ChatVerdicts $records $warp.Pid $warp.StartMs -LatestOnly:$latestOnly)
    } else {
        # No Warp above: nothing is due. The verdicts against no Warp (process id 0) still give
        # the first-start order and the superseded marks.
        $ordered = @(Get-ChatVerdicts $records 0 0)
    }
    foreach ($r in $ordered) {
        $r | Add-Member -NotePropertyName chats_open -NotePropertyValue $false -Force
        $r | Add-Member -NotePropertyName chats_self -NotePropertyValue $false -Force
        $r | Add-Member -NotePropertyName chats_resumed -NotePropertyValue $false -Force
        $r | Add-Member -NotePropertyName chats_state -NotePropertyValue '' -Force
    }
    if ($ordered.Count -gt 0) {
        $snap = Get-ChatsProcesses
        # Open: as agent-config's Get-OpenChatIds decides it, from one process snapshot, except
        # that a chat in this script's own ancestry is open too (and is this chat).
        $live = @($ordered | Where-Object { $null -eq $_.superseded_by -and $null -eq $_.end_ms -and $null -ne $_.chat_pid })
        foreach ($r in $live) {
            $chatPid = [int64]$r.chat_pid
            foreach ($a in $chain) {
                if (Test-SameProcess $chatPid $r.chat_start_ms $a.Pid $a.StartMs) { $r.chats_self = $true; break }
            }
            $alive = $snap.ContainsKey($chatPid) -and (Test-SameProcess $chatPid $r.chat_start_ms $chatPid $snap[$chatPid].StartMs)
            if ($alive -or $r.chats_self) { $r.chats_open = $true }
        }
        # And open when a live process's command line resumes the chat.
        Set-ResumedChats $ordered $snap $chain
    }
    foreach ($r in $ordered) {
        if ($r.chats_open) { $r.chats_state = 'open' }
        elseif ($null -ne $warp -and $r.verdict -eq 'due') { $r.chats_state = 'due' }
    }
    return @{ Warp = $warp; Records = $ordered }
}

# The transcript of one Claude Code chat: <store>\<folder>\<id>.jsonl, the folder being any.
function Find-ClaudeTranscript([string]$ProjectsDir, [string]$Id) {
    if (-not $ProjectsDir -or -not [IO.Directory]::Exists($ProjectsDir)) { return $null }
    foreach ($d in [IO.Directory]::GetDirectories($ProjectsDir)) {
        $f = [IO.Path]::Combine($d, "$Id.jsonl")
        if ([IO.File]::Exists($f)) { return $f }
    }
    return $null
}
# A chat's title, as the menu's Resume shows it: from the session store its entry and mode
# read (agent-config's Get-SessionsDir), for a Claude Code chat.
function Get-ChatTitle($Config, $Rec) {
    if ($Rec.harness -cne 'claude') { return '(no title)' }
    $file = Find-ClaudeTranscript (Get-SessionsDir $Config $Rec.entry "$($Rec.mode)") $Rec.session_id
    if (-not $file) { return '(no transcript)' }
    $s = $null
    try { $s = Read-ClaudeSession $file } catch { $s = $null }
    if ($null -eq $s) { return '(untitled)' }
    return $s.Title
}

function Get-ChatsConfig { return (Read-AgentConfig (Join-Path (Get-AgentMenuDir) 'agents.yaml')) }

# One chat's list line: <state> TAB <harness> TAB <session id> TAB <folder> TAB <title>.
function Format-ChatsLine($Config, $Rec, [string]$State) {
    $title = Get-ChatTitle $Config $Rec
    if ($Rec.chats_resumed) { $title = "(record not updated) $title" }
    if ($Rec.chats_self) { $title = "(this chat) $title" }
    return ("{0}`t{1}`t{2}`t{3}`t{4}" -f $State, $Rec.harness, $Rec.session_id, $Rec.folder, $title)
}

# --- list
function Invoke-ChatsList([string[]]$Rest) {
    if ($Rest.Count -gt 0) { Write-ChatsLine "chats: list takes no arguments" -Err; foreach ($u in $script:ChatsUsage) { Write-ChatsLine $u -Err }; return 2 }
    $ctx = Get-ChatsContext
    $config = Get-ChatsConfig
    if (-not [IO.Directory]::Exists((Get-OpenChatsDir))) {
        Write-ChatsLine "chats: there is no open-chat record yet ($(Get-OpenChatsDir)); the agent menu's record hooks write it" -Err
    }
    if ($null -eq $ctx.Warp) {
        Write-ChatsLine 'chats: not running in a Warp tab, so no chat is listed as due (due back is decided against the Warp this runs in)' -Err
    }
    $n = 0
    foreach ($state in 'open', 'due') {
        foreach ($r in $ctx.Records) {
            if ($r.chats_state -cne $state) { continue }
            Write-ChatsLine (Format-ChatsLine $config $r $state)
            $n++
        }
    }
    if ($n -eq 0) { Write-ChatsLine 'chats: no open or due chats' -Err }
    return 0
}

# --- The link check (Windows). A warp:// link starts a new warp.exe (Warp registers itself as
# the handler with "<warp.exe>" "%0"), and that process forwards the link to the running Warp
# over a named pipe only when another Warp holds the single-instance lock, a named mutex
# Local\Warp<channel>_SingleInstance. With no holder it becomes a second Warp and opens the
# link in a new window of its own. A Warp that started while an earlier one was still closing
# never takes the lock, so after a quick restart every link opens a new window until Warp is
# restarted again.
$script:WarpChannels = 'Stable', 'Preview', 'Dev', 'Local', 'Oss'
function Test-WarpLinkLock {
    if ($env:CHATS_WARP_LOCK) { $names = @($env:CHATS_WARP_LOCK) }
    else { $names = @(foreach ($c in $script:WarpChannels) { "Local\Warp$($c)_SingleInstance" }) }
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
# The other Warp programs running beside this one: the processes with this Warp's file name
# whose parent is not a Warp process (Warp's own helper, the crash-recovery process, is a
# child of the Warp it watches).
function Get-OtherWarpPids($Warp) {
    $procs = @()
    if ($env:CHATS_WARP_PROCESSES) {
        foreach ($line in [IO.File]::ReadAllLines($env:CHATS_WARP_PROCESSES)) {
            $f = $line.Split("`t")
            if ($f.Count -lt 3 -or $f[0] -notmatch '^\d+$' -or $f[2] -notmatch '^\d+$') { continue }
            $procs += @{ Pid = [int64]$f[0]; Name = $f[1]; Parent = [int64]$f[2] }
        }
    } else {
        foreach ($p in Get-CimInstance Win32_Process -Filter "Name LIKE 'warp%'" -Property Name, ProcessId, ParentProcessId) {
            $procs += @{ Pid = [int64]$p.ProcessId; Name = $p.Name; Parent = [int64]$p.ParentProcessId }
        }
    }
    $warpPids = @{}
    foreach ($p in $procs) { if (Test-WarpName $p.Name) { $warpPids[$p.Pid] = $true } }
    $mine = [IO.Path]::GetFileName("$($Warp.Name)")
    $others = @()
    foreach ($p in $procs) {
        if ($p.Pid -eq $Warp.Pid -or $warpPids.ContainsKey($p.Parent)) { continue }
        if ([IO.Path]::GetFileName($p.Name) -ieq $mine) { $others += $p.Pid }
    }
    return , $others
}
# Why a link might not open a tab in this Warp's window, or $null when it will.
function Get-WarpLinkProblem($Warp) {
    $testing = [bool]$env:AGENT_MENU_OPEN_LINK
    if (-not $testing -or $env:CHATS_WARP_LOCK) {
        if (-not (Test-WarpLinkLock)) {
            return 'no running Warp holds Warp''s single-instance lock (this Warp most likely started while an earlier one was still closing), so a warp:// link would start a second Warp in a new window'
        }
    }
    if (-not $testing -or $env:CHATS_WARP_PROCESSES) {
        $others = Get-OtherWarpPids $Warp
        if ($others.Count -gt 0) {
            return "another Warp (process $($others -join ', ')) runs beside this one (process $($Warp.Pid)), and a warp:// link opens in whichever of them holds Warp's single-instance lock, which may be the other one's window"
        }
    }
    return $null
}

# --- restore
function Invoke-ChatsRestore([string[]]$Rest) {
    $id = $null; $dryRun = $false; $allowNewWindow = $false
    foreach ($a in $Rest) {
        $opt = ($a -replace '^-+', '' -replace '-', '').ToLowerInvariant()
        if ($a.StartsWith('-')) {
            if ($opt -eq 'dryrun') { $dryRun = $true; continue }
            if ($opt -eq 'allownewwindow') { $allowNewWindow = $true; continue }
            Write-ChatsLine "chats: unknown option $a" -Err; foreach ($u in $script:ChatsUsage) { Write-ChatsLine $u -Err }; return 2
        }
        if ($null -ne $id) { Write-ChatsLine 'chats: restore takes at most one session id' -Err; foreach ($u in $script:ChatsUsage) { Write-ChatsLine $u -Err }; return 2 }
        if ($a -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$') { Write-ChatsLine "chats: '$a' is not a session id" -Err; return 2 }
        $id = $a
    }
    $ctx = Get-ChatsContext
    if ($null -eq $ctx.Warp) {
        Write-ChatsLine 'chats: not running in a Warp tab: restore opens its tabs in the Warp this runs in' -Err
        return 1
    }
    $config = Get-ChatsConfig
    $tabDir = Get-WarpTabConfigsDir
    $targets = @()
    if ($null -ne $id) {
        $rec = @($ctx.Records | Where-Object { $_.session_id -ceq $id })
        if ($rec.Count -eq 0) {
            Write-ChatsLine "chats: the open-chat record has no chat $id ($(Get-OpenChatsDir))" -Err
            return 1
        }
        if ($rec[0].chats_open) {
            $whose = if ($rec[0].chats_self) { 'it is this chat' } else { 'it is open now in another tab' }
            Write-ChatsLine "chats: not reopening chat ${id}: $whose, and a second copy would write to the same transcript" -Err
            return 1
        }
        $targets = @($rec[0])
    } else {
        foreach ($r in $ctx.Records) {
            if ($r.verdict -ne 'due') { continue }
            if ($r.chats_open) { Write-ChatsLine "chats: not reopening chat $($r.session_id): it is open now"; continue }
            $targets += $r
        }
        if ($targets.Count -eq 0) { Write-ChatsLine 'chats: no chats are due back'; return 0 }
    }
    $plans = @()
    foreach ($r in $targets) {
        $why = $null
        $p = $null
        if (-not (Test-Path -LiteralPath $r.folder -PathType Container)) { $why = "its folder $($r.folder) no longer exists" }
        else {
            $p = New-ReopenTabConfig $config $r $tabDir
            if ($null -eq $p) { $why = "agents.yaml has no '$($r.entry)' entry with a resume line" }
        }
        if ($null -ne $why) {
            if ($null -ne $id) { Write-ChatsLine "chats: not reopening chat $($r.session_id): $why" -Err; return 1 }
            Write-ChatsLine "chats: not reopening chat $($r.session_id): $why"
            continue
        }
        $p.Text = $p.Text -replace '^#[^\n]*', '# Warp tab config written by the chats skill: it reopens one chat and deletes itself.'
        $plans += @{ Chat = $r; Plan = $p }
    }
    if ($plans.Count -eq 0) { Write-ChatsLine 'chats: nothing to reopen'; return 0 }
    $problem = Get-WarpLinkProblem $ctx.Warp
    if ($dryRun) {
        foreach ($x in $plans) { Write-ChatsLine "chats: would reopen chat $($x.Chat.session_id) in a new tab, in $($x.Chat.folder): $($x.Plan.Line)" }
        if ($null -ne $problem) {
            $stop = if ($allowNewWindow) { 'would open them anyway (--allow-new-window)' } else { 'would stop before opening any' }
            Write-ChatsLine "chats: and $stop`: $problem"
        }
        return 0
    }
    if ($null -ne $problem -and -not $allowNewWindow) {
        Write-ChatsLine "chats: not opening any tab: $problem" -Err
        Write-ChatsLine 'chats: quit Warp fully and start it again, then restore; or pass --allow-new-window to open the tabs anyway' -Err
        return 1
    }
    if (-not [IO.Directory]::Exists($tabDir)) { [void][IO.Directory]::CreateDirectory($tabDir) }
    $script:ChatsFailed = 0
    Invoke-WithoutAgentEnv {
        for ($i = 0; $i -lt $plans.Count; $i++) {
            if ($i -gt 0) { Start-Sleep -Milliseconds $script:ReopenDelayMs }
            $x = $plans[$i]
            try {
                [IO.File]::WriteAllText($x.Plan.Path, $x.Plan.Text, [Text.UTF8Encoding]::new($false))
                Open-WarpLink "warp://tab_config/$($x.Plan.Name)"
                Write-ChatsLine "chats: reopened chat $($x.Chat.session_id) in a new tab, in $($x.Chat.folder)"
                # The reopen stamp, as the menu's restore does it: the record moves to this Warp
                # now, before the chat's own SessionStart (a Codex chat sends none until its first
                # prompt), so the gone sweep judges it under this Warp.
                [void](Set-ReopenStamp $x.Chat.session_id $ctx.Warp)
            } catch {
                Write-ChatsLine "chats: could not reopen chat $($x.Chat.session_id): $($_.Exception.Message)" -Err
                $script:ChatsFailed++
            }
        }
    }
    if ($script:ChatsFailed -gt 0) { return 1 }
    return 0
}

# --- open
$script:ChatsOpenTab = 'chats-open'     # the launcher's tab name: its self-deleting config's name
$script:ChatsAlreadyOpen = 3            # the exit code when a chat is open in the folder already

# A folder as typed, made comparable: forward slashes as backslashes, no trailing one (but
# the root's).
function ConvertTo-ChatsFolderKey([string]$Path) {
    $p = "$Path".Replace('/', '\')
    if ($p.Length -gt 3) { $p = $p.TrimEnd('\') }
    return $p
}

# The folder an `open` argument names, @{ Path } or @{ Error }. A plain name (no separator,
# drive, ~, . or ..) is looked up first among the projects of the menu's Project list (the
# folders directly under projects_root, agent-config's Get-ProjectList): exactly, else
# ignoring case. Otherwise, or when no project has that name, it is a path, relative to the
# current folder, a leading ~ the home folder.
function Resolve-ChatsFolder($Config, [string]$Arg) {
    $root = Get-ProjectsRoot $Config
    $plain = ($Arg -notmatch '[\\/:]') -and ($Arg -cne '.') -and ($Arg -cne '..') -and -not $Arg.StartsWith('~')
    $rows = @()
    if ($plain -and $root) {
        $rows = Get-ProjectList $root      # one array (the function returns it whole)
        $hit = @($rows | Where-Object { $_.Name -ceq $Arg })
        if ($hit.Count -eq 0) { $hit = @($rows | Where-Object { $_.Name -ieq $Arg }) }
        if ($hit.Count -eq 1) { return @{ Path = (ConvertTo-ChatsFolderKey $hit[0].Path) } }
        if ($hit.Count -gt 1) { return @{ Error = "'$Arg' matches more than one project under ${root}: $(($hit | ForEach-Object { $_.Name }) -join ', ')" } }
    }
    $full = $null
    try { $full = [IO.Path]::GetFullPath([IO.Path]::Combine((Get-Location).ProviderPath, (ConvertTo-ConfigPath $Arg))) } catch { $full = $null }
    if ($null -ne $full -and [IO.Directory]::Exists($full)) { return @{ Path = (ConvertTo-ChatsFolderKey $full) } }
    $shown = if ($null -ne $full) { $full } else { $Arg }
    if (-not $plain) { return @{ Error = "there is no folder $shown" } }
    if (-not $root) { return @{ Error = "there is no folder $shown, and agents.yaml sets no projects_root to look the name up in" } }
    $near = @($rows | Where-Object { $_.Name.IndexOf($Arg, [StringComparison]::OrdinalIgnoreCase) -ge 0 } | ForEach-Object { $_.Name })
    $msg = "no project is named '$Arg' under the projects root $root, and there is no folder $shown"
    if ($near.Count -gt 0) { $msg += "; projects with that in their name: $($near -join ', ')" }
    return @{ Error = $msg }
}

# The harness the calling chat runs in, 'claude' or 'codex', or $null: its own record when the
# record has it, else Warp's per-pane AI_AGENT, else the harness's own variables (CLAUDECODE
# for Claude Code, CODEX_THREAD_ID for Codex).
function Get-ChatsHarness($Records) {
    foreach ($r in $Records) {
        if ($r.chats_self -and ($r.harness -ceq 'claude' -or $r.harness -ceq 'codex')) { return $r.harness }
    }
    $agent = "$env:AI_AGENT".ToLowerInvariant()
    if ($agent.StartsWith('claude')) { return 'claude' }
    if ($agent.StartsWith('codex')) { return 'codex' }
    if ($env:CLAUDECODE) { return 'claude' }
    if ($env:CODEX_THREAD_ID) { return 'codex' }
    return $null
}

function Invoke-ChatsOpen([string[]]$Rest) {
    $pos = @(); $anyway = $false; $allowNewWindow = $false; $optionsDone = $false
    foreach ($a in $Rest) {
        if (-not $optionsDone -and $a -ceq '--') { $optionsDone = $true; continue }
        if (-not $optionsDone -and $a.Length -gt 1 -and $a.StartsWith('-') -and $a -notmatch '\s') {
            $opt = ($a -replace '^-+', '' -replace '-', '').ToLowerInvariant()
            if ($opt -eq 'anyway') { $anyway = $true; continue }
            if ($opt -eq 'allownewwindow') { $allowNewWindow = $true; continue }
            Write-ChatsLine "chats: unknown option $a" -Err; foreach ($u in $script:ChatsUsage) { Write-ChatsLine $u -Err }; return 2
        }
        $pos += $a
    }
    if ($pos.Count -lt 1 -or $pos.Count -gt 2 -or "$($pos[0])".Trim() -eq '') {
        Write-ChatsLine 'chats: open takes a folder or project name and at most one prompt (quote the prompt as one argument)' -Err
        foreach ($u in $script:ChatsUsage) { Write-ChatsLine $u -Err }
        return 2
    }
    $prompt = if ($pos.Count -gt 1) { [string]$pos[1] } else { '' }
    $config = Get-ChatsConfig
    $where = Resolve-ChatsFolder $config ([string]$pos[0])
    if ($where.Error) { Write-ChatsLine "chats: not opening a chat: $($where.Error)" -Err; return 1 }
    $folder = $where.Path
    $ctx = Get-ChatsContext
    $key = ConvertTo-ChatsFolderKey $folder
    $here = @($ctx.Records | Where-Object { $_.chats_open -and ((ConvertTo-ChatsFolderKey $_.folder) -ieq $key) })
    if ($here.Count -gt 0 -and -not $anyway) {
        foreach ($r in $here) { Write-ChatsLine (Format-ChatsLine $config $r 'open') }
        $what = if ($here.Count -eq 1) { 'a chat is' } else { "$($here.Count) chats are" }
        Write-ChatsLine "chats: not opening a new chat: $what open in $folder already (above)" -Err
        Write-ChatsLine 'chats: run open again with --anyway to open a second chat there' -Err
        return $script:ChatsAlreadyOpen
    }
    if ($null -eq $ctx.Warp) {
        Write-ChatsLine 'chats: not running in a Warp tab: open opens its tab in the Warp this runs in' -Err
        return 1
    }
    $harness = Get-ChatsHarness $ctx.Records
    if ($null -eq $harness) {
        Write-ChatsLine 'chats: cannot tell whether this runs in Claude Code or Codex (no record of this chat, and none of AI_AGENT, CLAUDECODE or CODEX_THREAD_ID is set)' -Err
        return 1
    }
    if (-not [IO.File]::Exists($script:ChatsLauncher)) {
        Write-ChatsLine "chats: the new-warp-chat launcher is missing: $($script:ChatsLauncher)" -Err
        return 1
    }
    $problem = Get-WarpLinkProblem $ctx.Warp
    if ($null -ne $problem -and -not $allowNewWindow) {
        Write-ChatsLine "chats: not opening a tab: $problem" -Err
        Write-ChatsLine 'chats: quit Warp fully and start it again, then open; or pass --allow-new-window to open the tab anyway' -Err
        return 1
    }
    # The caller's own entry and mode; without an entry the launcher resolves the harness's
    # default.
    $launch = @{ TabName = $script:ChatsOpenTab; LaunchCmd = $harness; StartIn = $folder }
    $entry = "$env:AGENT_MENU_ENTRY".Trim()
    if ($entry) {
        $launch.Entry = $entry
        $mode = "$env:AGENT_MENU_MODE".Trim()
        if ($mode) { $launch.Mode = $mode }
    }
    $seed = $null
    if ($prompt.Trim() -ne '') {
        $seed = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'chats-open-' + [guid]::NewGuid().ToString('N') + '.txt')
        [IO.File]::WriteAllText($seed, $prompt, [Text.UTF8Encoding]::new($false))
        $launch.SeedFile = $seed
    }
    try {
        foreach ($o in @(& $script:ChatsLauncher @launch 3>&1)) {
            if ($o -is [Management.Automation.WarningRecord]) { Write-ChatsLine "chats: $($o.Message)" -Err }
            else { Write-ChatsLine "$o" }
        }
    } catch {
        Write-ChatsLine "chats: could not open the chat: $($_.Exception.Message)" -Err
        return 1
    } finally {
        if ($null -ne $seed -and [IO.File]::Exists($seed)) { try { [IO.File]::Delete($seed) } catch { } }
    }
    Write-ChatsLine "chats: opened a new $harness chat in a new tab, in $folder"
    return 0
}

# --- The commands. Each takes the arguments after its name and returns the exit code; a new
# command is one function and one line here, plus its usage line.
$script:ChatsFailed = 0
$script:ChatsCommands = @{
    'list'    = { param($Rest) Invoke-ChatsList $Rest }
    'restore' = { param($Rest) Invoke-ChatsRestore $Rest }
    'open'    = { param($Rest) Invoke-ChatsOpen $Rest }
}
$command = ''
if ($script:ChatsArgv.Count -gt 0) { $command = "$($script:ChatsArgv[0])" }
$rest = [string[]]@()
if ($script:ChatsArgv.Count -gt 1) { $rest = [string[]]@($script:ChatsArgv[1..($script:ChatsArgv.Count - 1)]) }
if ($command -in @('help', '-h', '--help', '-help', '/?')) {
    foreach ($u in $script:ChatsUsage) { Write-ChatsLine $u }
    exit 0
}
if (-not $script:ChatsCommands.ContainsKey($command)) {
    if ($command) { Write-ChatsLine "chats: unknown command '$command'" -Err }
    foreach ($u in $script:ChatsUsage) { Write-ChatsLine $u -Err }
    exit 2
}
$code = 0
foreach ($o in @(& $script:ChatsCommands[$command] $rest)) {
    if ($o -is [int]) { $code = $o } else { Write-Output $o }
}
exit $code
