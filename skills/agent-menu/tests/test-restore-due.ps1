<#
.SYNOPSIS
  Tests for restore-due.ps1, the selector that picks which recorded chats are due back when
  Warp starts fresh: each kind of close (a single X, a quit, a window close, one of two
  windows, the only tab, a force-kill, a Windows restart), an X close before a quit or a
  force-kill, a failed end hook, a /clear in a tab, a chat already resumed into the current
  Warp, Codex chats (judged apart from the burst rule: no end is due, an end is closed),
  carry-over across starts, first-start order, the burst window's edge, files that are
  not records, pruning, the first restore's limit to the Warp that closed last (-LatestOnly),
  the output format, the functions the menu can reuse, the gone sweep against a stand-in
  process table, gone records closed inside a burst, the reopen stamp, and the restore log.

.DESCRIPTION
  Each case writes fixture records into its own temp folder (AGENT_MENU_DIR points at it)
  and runs the script the way the restore does, in a new powershell.exe; no real record is
  read or touched.
  Run under Windows PowerShell 5.1: powershell -NoProfile -File test-restore-due.ps1
#>
[CmdletBinding()]
param(
    [string]$WorkDir = (Join-Path $env:TEMP ("restore-due-tests-" + [guid]::NewGuid().ToString("N").Substring(0, 8)))
)
$ErrorActionPreference = "Stop"
$due = (Resolve-Path (Join-Path $PSScriptRoot "..\scripts\restore-due.ps1")).ProviderPath
$utf8 = New-Object System.Text.UTF8Encoding($false)
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

$failures = 0
$total = 0
function Report([string]$name, [bool]$ok, [string]$detail) {
    $script:total++
    if ($ok) { Write-Output ("PASS  {0}" -f $name) }
    else { $script:failures++; Write-Output ("FAIL  {0}" -f $name); if ($detail) { Write-Output ("      {0}" -f $detail) } }
}
function Check([string]$name, [string]$expected, [string]$actual) {
    Report $name ($expected -ceq $actual) ("expected: <$expected>`n      got:      <$actual>")
}

# --- Fixtures. Three Warp instances, an hour or two apart; t <HH:mm:ss.fff> is a time on
# the fixture day.
function t([string]$Clock) { return "2026-11-20T$($Clock)Z" }
$W1 = @{ Pid = 1000; Start = (t '08:00:00.250') }
$W2 = @{ Pid = 2000; Start = (t '10:00:00.500') }
$W3 = @{ Pid = 3000; Start = (t '12:00:00.750') }
$keys = 'version', 'session_id', 'harness', 'folder', 'entry', 'mode', 'first_start', 'last_start', 'last_start_source',
    'chat_pid', 'chat_start', 'warp_pid', 'warp_start', 'end', 'end_reason'
function ConvertTo-JsonValue($v) {
    if ($null -eq $v) { return 'null' }
    if ($v -is [int] -or $v -is [long]) { return [string]$v }
    return '"' + (([string]$v).Replace('\', '\\').Replace('"', '\"')) + '"'
}
$script:chatPid = 5000
# A record in the format restore-record writes. Every chat gets its own chat process unless
# ChatPid and ChatStart are given.
function Write-Rec([string]$Case, [string]$Id, [string]$First, $Warp, [hashtable]$Set = @{}) {
    $script:chatPid++
    $r = [ordered]@{
        version = 1; session_id = $Id; harness = 'claude'; folder = "C:\work\$Id"; entry = 'claude'; mode = $null
        first_start = $First; last_start = $First; last_start_source = 'startup'
        chat_pid = $script:chatPid; chat_start = $First; warp_pid = $Warp.Pid; warp_start = $Warp.Start
        end = $null; end_reason = $null
    }
    foreach ($k in $Set.Keys) { $r[$k] = $Set[$k] }
    if ($null -ne $r['end'] -and -not $Set.ContainsKey('end_reason')) { $r['end_reason'] = 'other' }
    $lines = for ($i = 0; $i -lt $keys.Count; $i++) {
        '  "{0}": {1}{2}' -f $keys[$i], (ConvertTo-JsonValue $r[$keys[$i]]), $(if ($i -lt $keys.Count - 1) { ',' } else { '' })
    }
    Write-Raw $Case "$Id.json" ("{`n" + ($lines -join "`n") + "`n}`n")
}
function Write-Raw([string]$Case, [string]$Name, [string]$Text) {
    $dir = Join-Path $WorkDir "$Case\open-chats"
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllText((Join-Path $dir $Name), $Text, $utf8)
}
function Get-RecText([string]$Case, [string]$Id) {
    $p = Join-Path $WorkDir "$Case\open-chats\$Id.json"
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    return [System.IO.File]::ReadAllText($p, $utf8)
}
function Get-Folder([string]$Case) {
    $dir = Join-Path $WorkDir "$Case\open-chats"
    return ((Get-ChildItem -LiteralPath $dir -Force | ForEach-Object { $_.Name } | Sort-Object) -join ',')
}

# Run the script like the restore: a new powershell.exe, AGENT_MENU_DIR at the case folder.
function Invoke-Due([string]$Case, $Warp, [string[]]$Extra = @(), $PidText = $null, $StartText = $null) {
    if ($null -eq $PidText) { $PidText = [string]$Warp.Pid }
    if ($null -eq $StartText) { $StartText = $Warp.Start }
    $argList = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$due`""
    if ($PidText -ne '') { $argList += " -WarpPid $PidText" }
    if ($StartText -ne '') { $argList += " -WarpStart $StartText" }
    foreach ($e in $Extra) { $argList += " $e" }
    $psi = New-Object System.Diagnostics.ProcessStartInfo 'powershell.exe', $argList
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $utf8
    $psi.EnvironmentVariables['AGENT_MENU_DIR'] = (Join-Path $WorkDir $Case)
    $p = [System.Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEnd()
    $err = $p.StandardError.ReadToEnd()
    $p.WaitForExit()
    return @{ Exit = $p.ExitCode; Out = $out; Err = $err }
}
# The due session ids, in output order, comma-joined.
function Get-DueIds([string]$Case, $Warp) {
    $r = Invoke-Due $Case $Warp
    if ($r.Exit -ne 0 -or $r.Err) { return "exit $($r.Exit) err [$($r.Err)]" }
    return ((@($r.Out -split "`n") | Where-Object { $_ } | ForEach-Object { ($_ -split "`t")[0] }) -join ',')
}
# Each record's verdict, comma-joined as id=verdict in output order.
function Get-Verdicts([string]$Case, $Warp, [string[]]$Extra = @()) {
    $r = Invoke-Due $Case $Warp (@('-Explain') + $Extra)
    if ($r.Exit -ne 0 -or $r.Err) { return "exit $($r.Exit) err [$($r.Err)]" }
    return ((@($r.Out -split "`n") | Where-Object { $_ } | ForEach-Object { $f = $_ -split "`t"; "$($f[1])=$($f[0])" }) -join ',')
}
function Get-Reason([string]$Case, $Warp, [string]$Id) {
    $r = Invoke-Due $Case $Warp @('-Explain')
    foreach ($l in @($r.Out -split "`n")) { $f = $l -split "`t"; if ($f.Count -ge 3 -and $f[1] -ceq $Id) { return $f[2] } }
    return ''
}

# --- 1. Each kind of close.
# A single X while Warp runs on: the chats are under the current Warp, so nothing is due.
Write-Rec 'single-x' 'a' (t '08:10:00.000') $W1
Write-Rec 'single-x' 'b' (t '08:11:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'single-x' 'c' (t '08:12:00.000') $W1
Check "single-x-nothing-due" 'a=current,b=current,c=current' (Get-Verdicts 'single-x' $W1)
# A quit: every chat ends within 0.3 s.
Write-Rec 'quit' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'quit' 'b' (t '08:11:00.000') $W1 @{ end = (t '09:00:00.150') }
Write-Rec 'quit' 'c' (t '08:12:00.000') $W1 @{ end = (t '09:00:00.300') }
Check "quit-all-due" 'a,b,c' (Get-DueIds 'quit' $W2)
# Closing the only window: every chat ends within 25 ms.
Write-Rec 'window-close' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.010') }
Write-Rec 'window-close' 'b' (t '08:11:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'window-close' 'c' (t '08:12:00.000') $W1 @{ end = (t '09:00:00.025') }
Check "window-close-all-due" 'a,b,c' (Get-DueIds 'window-close' $W2)
# One of two windows closed, then a quit: the closed window's chats stay closed.
Write-Rec 'two-windows' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'two-windows' 'b' (t '08:11:00.000') $W1 @{ end = (t '09:00:00.020') }
Write-Rec 'two-windows' 'c' (t '08:12:00.000') $W1 @{ end = (t '09:01:00.000') }
Write-Rec 'two-windows' 'd' (t '08:13:00.000') $W1 @{ end = (t '09:01:00.200') }
Check "one-of-two-windows" 'a=closed,b=closed,c=due,d=due' (Get-Verdicts 'two-windows' $W2)
# The only tab closed: Warp quits with it, so the chat comes back.
Write-Rec 'only-tab' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Check "only-tab-due" 'a' (Get-DueIds 'only-tab' $W2)
# Two tabs closed one by one: the first was an X, the last one quit Warp.
Write-Rec 'last-tab' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'last-tab' 'b' (t '08:11:00.000') $W1 @{ end = (t '09:00:30.000') }
Check "last-tab-due-first-closed" 'a=closed,b=due' (Get-Verdicts 'last-tab' $W2)
# A force-kill: no chat has an end.
Write-Rec 'force-kill' 'a' (t '08:10:00.000') $W1
Write-Rec 'force-kill' 'b' (t '08:11:00.000') $W1
Write-Rec 'force-kill' 'c' (t '08:12:00.000') $W1
Check "force-kill-all-due" 'a,b,c' (Get-DueIds 'force-kill' $W2)
# A Windows restart: no ends, and the new Warp may get the old one's process id back.
Write-Rec 'restart' 'a' (t '08:10:00.000') $W1
Write-Rec 'restart' 'b' (t '08:11:00.000') $W1
Check "restart-all-due-same-pid" 'a,b' (Get-DueIds 'restart' @{ Pid = 1000; Start = (t '09:30:00.000') })

# --- 2. Mixed closes.
# An X close, then a quit 22 s later (as measured live).
Write-Rec 'x-then-quit' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'x-then-quit' 'b' (t '08:11:00.000') $W1 @{ end = (t '09:00:22.000') }
Write-Rec 'x-then-quit' 'c' (t '08:12:00.000') $W1 @{ end = (t '09:00:22.300') }
Check "x-then-quit" 'a=closed,b=due,c=due' (Get-Verdicts 'x-then-quit' $W2)
Check "x-then-quit-reason" "ended 22.0 s before the last burst: closed with its tab's X or its window" (Get-Reason 'x-then-quit' $W2 'a')
# An X close, then a force-kill: the X-closed chat has the only end, and stays closed.
Write-Rec 'x-then-kill' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'x-then-kill' 'b' (t '08:11:00.000') $W1
Write-Rec 'x-then-kill' 'c' (t '08:12:00.000') $W1
Check "x-during-force-kill" 'a=closed,b=due,c=due' (Get-Verdicts 'x-then-kill' $W2)
# A quit where one chat's end hook failed: the burst and the chat with no end all come back.
Write-Rec 'failed-hook' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'failed-hook' 'b' (t '08:11:00.000') $W1 @{ end = (t '09:00:00.200') }
Write-Rec 'failed-hook' 'c' (t '08:12:00.000') $W1
Check "quit-with-failed-hook" 'a=due,b=due,c=due' (Get-Verdicts 'failed-hook' $W2)
# A window closed, a new chat started afterwards, then a force-kill: the window stays closed.
Write-Rec 'window-then-kill' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'window-then-kill' 'b' (t '08:11:00.000') $W1 @{ end = (t '09:00:00.020') }
Write-Rec 'window-then-kill' 'c' (t '08:12:00.000') $W1
Write-Rec 'window-then-kill' 'd' (t '09:05:00.000') $W1
Check "window-then-new-chat-then-kill" 'a=closed,b=closed,c=due,d=due' (Get-Verdicts 'window-then-kill' $W2)

# --- 3. A /clear in one tab: two records, one chat process. The old id (no end, as an
# in-chat /resume leaves it) is superseded and does not make the quit look like a cut-off.
$tab = @{ chat_pid = 4242; chat_start = (t '08:09:58.000') }
Write-Rec 'clear' 's1' (t '08:10:00.000') $W1 $tab
Write-Rec 'clear' 's2' (t '08:10:00.000') $W1 ($tab + @{ last_start = (t '08:40:00.000'); last_start_source = 'clear'; end = (t '09:00:00.100') })
Write-Rec 'clear' 'b' (t '08:11:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'clear' 'x' (t '08:12:00.000') $W1 @{ end = (t '08:30:00.000') }
Check "clear-one-tab" 's1=superseded,s2=due,b=due,x=closed' (Get-Verdicts 'clear' $W2)
# The old id ended at the /clear: still superseded, not a closed chat of its own.
$tab = @{ chat_pid = 4343; chat_start = (t '08:09:58.000') }
Write-Rec 'clear-ended' 's1' (t '08:10:00.000') $W1 ($tab + @{ end = (t '08:40:00.000'); end_reason = 'clear' })
Write-Rec 'clear-ended' 's2' (t '08:10:00.000') $W1 ($tab + @{ last_start = (t '08:40:00.500'); last_start_source = 'clear'; end = (t '09:00:00.000') })
Check "clear-old-id-ended" 's1=superseded,s2=due' (Get-Verdicts 'clear-ended' $W2)
# Two chat processes that share a pid but started apart are two tabs.
Write-Rec 'pid-reuse' 'a' (t '08:10:00.000') $W1 @{ chat_pid = 4444; chat_start = (t '08:10:00.000'); end = (t '09:00:00.000') }
Write-Rec 'pid-reuse' 'b' (t '08:20:00.000') $W1 @{ chat_pid = 4444; chat_start = (t '08:20:00.000'); last_start = (t '08:30:00.000'); end = (t '09:00:00.100') }
Check "chat-pid-reuse-two-tabs" 'a=due,b=due' (Get-Verdicts 'pid-reuse' $W2)

# --- 3b. Codex chats. Codex sends a SessionEnd only when the chat is ended inside Codex; a
# quit or a tab's X kills it without one. So a Codex chat with no end comes back, one with an
# end stays closed, and neither changes how the Claude Code chats' ends are read.
$cx = @{ harness = 'codex'; entry = 'codex' }
# A quit with one Claude Code chat and two Codex chats: the lone Claude end is the quit, not
# an X before a cut-off, and both Codex chats come back.
Write-Rec 'cx-quit' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'cx-quit' 'b' (t '08:11:00.000') $W1 $cx
Write-Rec 'cx-quit' 'c' (t '08:12:00.000') $W1 $cx
Check "codex-quit-beside-one-claude" 'a=due,b=due,c=due' (Get-Verdicts 'cx-quit' $W2)
Check "codex-no-end-reason" "no SessionEnd: Codex sends none when Warp or its tab closes, so it was open at the close, or closed with its tab's X" (Get-Reason 'cx-quit' $W2 'b')
# A Codex chat ended inside Codex (/exit) stays closed, even inside the quit's burst.
Write-Rec 'cx-exit' 'a' (t '08:10:00.000') $W1 ($cx + @{ end = (t '08:30:00.000') })
Write-Rec 'cx-exit' 'b' (t '08:11:00.000') $W1 $cx
Write-Rec 'cx-exit' 'c' (t '08:12:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'cx-exit' 'd' (t '08:13:00.000') $W1 @{ end = (t '09:00:00.200') }
Write-Rec 'cx-exit' 'e' (t '08:14:00.000') $W1 ($cx + @{ end = (t '09:00:00.100') })
Check "codex-exit-stays-closed" 'a=closed,b=due,c=due,d=due,e=closed' (Get-Verdicts 'cx-exit' $W2)
Check "codex-end-reason" 'ended inside Codex (/exit, /quit, Ctrl+C or Ctrl+D): Codex sends a SessionEnd only then' (Get-Reason 'cx-exit' $W2 'e')
# Only Codex chats: every one with no end comes back.
Write-Rec 'cx-only' 'a' (t '08:10:00.000') $W1 $cx
Write-Rec 'cx-only' 'b' (t '08:11:00.000') $W1 $cx
Write-Rec 'cx-only' 'c' (t '08:12:00.000') $W1 ($cx + @{ end = (t '08:59:59.000') })
Check "codex-only" 'a=due,b=due,c=closed' (Get-Verdicts 'cx-only' $W2)
# A force-kill: the Claude Code chats' own ends still tell an X close from the cut-off.
Write-Rec 'cx-kill' 'a' (t '08:10:00.000') $W1 @{ end = (t '08:30:00.000') }
Write-Rec 'cx-kill' 'b' (t '08:11:00.000') $W1
Write-Rec 'cx-kill' 'c' (t '08:12:00.000') $W1 $cx
Check "codex-force-kill" 'a=closed,b=due,c=due' (Get-Verdicts 'cx-kill' $W2)
# A /clear or fork in a Codex tab: the newer session id is the tab's chat.
$tab = $cx + @{ chat_pid = 4646; chat_start = (t '08:09:58.000') }
Write-Rec 'cx-clear' 's1' (t '08:10:00.000') $W1 ($tab + @{ end = (t '08:40:00.000') })
Write-Rec 'cx-clear' 's2' (t '08:10:00.000') $W1 ($tab + @{ last_start = (t '08:40:01.000'); last_start_source = 'clear' })
Check "codex-clear-one-tab" 's1=superseded,s2=due' (Get-Verdicts 'cx-clear' $W2)
# The prune deletes the closed Codex chat and keeps the due one as it is.
$keep = Get-RecText 'cx-exit' 'b'
Check "codex-prune-due-ids" 'b,c,d' ((@((Invoke-Due 'cx-exit' $W2 @('-Prune')).Out -split "`n") | Where-Object { $_ } | ForEach-Object { ($_ -split "`t")[0] }) -join ',')
Check "codex-prune-deleted" 'b.json,c.json,d.json' (Get-Folder 'cx-exit')
Check "codex-prune-due-untouched" $keep (Get-RecText 'cx-exit' 'b')

# --- 4. A chat resumed into the current Warp already (by hand, or by an earlier restore).
Write-Rec 'resumed' 'a' (t '08:10:00.000') $W2 @{ last_start = (t '10:00:40.000'); last_start_source = 'resume' }
Write-Rec 'resumed' 'b' (t '08:11:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'resumed' 'c' (t '10:05:00.000') $W2 @{ end = (t '10:30:00.000') }
Check "resumed-into-current-excluded" 'a=current,b=due,c=current' (Get-Verdicts 'resumed' $W2)
# Start times recorded in whole seconds (restore-record.sh) still match the current Warp.
Write-Rec 'whole-seconds' 'a' (t '08:10:00.000') @{ Pid = 1000; Start = (t '08:00:00.000') }
Write-Rec 'whole-seconds' 'b' (t '08:11:00.000') @{ Pid = 1000; Start = (t '08:00:03.000') }
Check "start-time-tolerance" 'a=current,b=due' (Get-Verdicts 'whole-seconds' $W1)

# --- 5. Carry-over. The first fresh start (W2) prunes W1: the X-closed chat goes, the due
# ones lose their end. One comes back into W2; the other two do not. At the next fresh
# start (W3) those two are still due, beside W2's own quit, all in first-start order.
Write-Rec 'carry' 'x' (t '08:05:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'carry' 'p' (t '08:10:00.000') $W1 @{ end = (t '09:00:30.000') }
Write-Rec 'carry' 'q' (t '08:20:00.000') $W1 @{ end = (t '09:00:30.200') }
Write-Rec 'carry' 'r' (t '08:30:00.000') $W1
$r = Invoke-Due 'carry' $W2 @('-Prune')
$qText = Get-RecText 'carry' 'q'
Check "carry-first-start-due" 'p,q,r' ((@($r.Out -split "`n") | Where-Object { $_ } | ForEach-Object { ($_ -split "`t")[0] }) -join ',')
Check "carry-first-start-pruned" 'p.json,q.json,r.json' (Get-Folder 'carry')
Report "carry-end-cleared-reason-kept" ($qText -match '"end": null,' -and $qText -match '"end_reason": "other"' -and $qText -match '"first_start": "2026-11-20T08:20:00.000Z"') $qText
Write-Rec 'carry' 'p' (t '08:10:00.000') $W2 @{ last_start = (t '10:01:00.000'); last_start_source = 'resume'; end = (t '11:00:00.000') }
Write-Rec 'carry' 's' (t '10:30:00.000') $W2 @{ end = (t '11:00:00.300') }
Check "carry-over-next-start" 'p,q,r,s' (Get-DueIds 'carry' $W3)
Check "carry-over-reason" 'carried over: due at an earlier Warp start and not reopened yet' (Get-Reason 'carry' $W3 'q')
# Without the first prune, the same leftovers would read as a lone X close before a cut-off.
Write-Rec 'no-prune' 'q' (t '08:20:00.000') $W1 @{ end = (t '09:00:30.200') }
Write-Rec 'no-prune' 'r' (t '08:30:00.000') $W1
Check "carry-needs-prune" 'q=closed,r=due' (Get-Verdicts 'no-prune' $W3)

# --- 6. First-start order across instances, whatever the file names.
Write-Rec 'order' 'zz-first' (t '07:00:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'order' 'aa-third' (t '09:30:00.000') $W2
Write-Rec 'order' 'mm-second' (t '08:00:00.000') $W1 @{ end = (t '09:00:00.100') }
Write-Rec 'order' 'bb-tie' (t '09:30:00.000') $W2
Check "first-start-order" 'zz-first,mm-second,aa-third,bb-tie' (Get-DueIds 'order' $W3)

# --- 7. The burst window's edge: 4.9 s apart is one burst, 5.1 s is two.
Write-Rec 'edge-in' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'edge-in' 'b' (t '08:11:00.000') $W1 @{ end = (t '09:00:04.900') }
Check "burst-window-4.9s-one-burst" 'a=due,b=due' (Get-Verdicts 'edge-in' $W2)
Write-Rec 'edge-out' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'edge-out' 'b' (t '08:11:00.000') $W1 @{ end = (t '09:00:05.100') }
Check "burst-window-5.1s-two-bursts" 'a=closed,b=due' (Get-Verdicts 'edge-out' $W2)

# --- 8. Files that are not records are skipped, and the rest still works.
Write-Rec 'garbage' 'good' (t '08:10:00.000') $W1
Write-Raw 'garbage' 'empty.json' ''
Write-Raw 'garbage' 'words.json' 'this is not json {{{'
Write-Raw 'garbage' 'partial.json' "{`n  `"version`": 1,`n  `"session_id`": `"partial`",`n  `"harness`": `"claude`",`n  `"folder`": `"C:\\wo"
Write-Raw 'garbage' 'array.json' '[1, 2, 3]'
Write-Raw 'garbage' 'no-id.json' '{"harness": "claude", "folder": "C:\\x", "first_start": "2026-11-20T08:00:00.000Z", "last_start": "2026-11-20T08:00:00.000Z", "warp_pid": 1000}'
Write-Raw 'garbage' 'bad-id.json' '{"session_id": "..\\evil", "harness": "claude", "folder": "C:\\x", "first_start": "2026-11-20T08:00:00.000Z", "last_start": "2026-11-20T08:00:00.000Z", "warp_pid": 1000}'
Write-Raw 'garbage' 'no-warp.json' '{"session_id": "no-warp", "harness": "claude", "folder": "C:\\x", "first_start": "2026-11-20T08:00:00.000Z", "last_start": "2026-11-20T08:00:00.000Z"}'
Write-Raw 'garbage' 'bad-time.json' '{"session_id": "bad-time", "harness": "claude", "folder": "C:\\x", "first_start": "yesterday", "last_start": "2026-11-20T08:00:00.000Z", "warp_pid": 1000}'
Write-Raw 'garbage' 'tab.json' '{"session_id": "tab", "harness": "claude", "folder": "C:\\a\tb", "first_start": "2026-11-20T08:00:00.000Z", "last_start": "2026-11-20T08:00:00.000Z", "warp_pid": 1000}'
Write-Raw 'garbage' '.good.123.tmp' '{"session_id": "tmp"'
$before = Get-Folder 'garbage'
$r = Invoke-Due 'garbage' $W2 @('-Explain', '-Prune')
$expected = @('due', 'good', 'skipped`tarray.json`tnot a whole JSON object', 'skipped`tbad-id.json`tno usable session_id', 'skipped`tbad-time.json`tunreadable first_start or last_start',
    'skipped`tempty.json`tnot a whole JSON object', 'skipped`tno-id.json`tno usable session_id', 'skipped`tno-warp.json`tno warp_pid',
    'skipped`tpartial.json`tnot a whole JSON object', 'skipped`ttab.json`ta field holds a tab or line break', 'skipped`twords.json`tnot a whole JSON object')
$got = @($r.Out -split "`n" | Where-Object { $_ })
$gotShort = @($got | ForEach-Object { $f = $_ -split "`t"; if ($f[0] -eq 'skipped') { $_ } else { $f[0]; $f[1] } })
Check "garbage-skipped" ((($expected -join '|') -replace '`t', "`t")) ($gotShort -join '|')
Check "garbage-not-pruned" $before (Get-Folder 'garbage')
Check "garbage-exit-quiet" '0|' ("$($r.Exit)|$($r.Err)")

# --- 9. Pruning: only with -Prune, only earlier instances, only what cannot be due.
$tab = @{ chat_pid = 4545; chat_start = (t '08:09:58.000') }
Write-Rec 'prune' 'closed' (t '08:05:00.000') $W1 @{ end = (t '08:30:00.000') }
Write-Rec 'prune' 'old-id' (t '08:10:00.000') $W1 $tab
Write-Rec 'prune' 'new-id' (t '08:10:00.000') $W1 ($tab + @{ last_start = (t '08:20:00.000'); end = (t '09:00:00.000'); end_reason = 'prompt_input_exit' })
Write-Rec 'prune' 'quit' (t '08:15:00.000') $W1 @{ end = (t '09:00:00.200') }
Write-Rec 'prune' 'expired' '2026-10-11T09:00:00.000Z' @{ Pid = 900; Start = '2026-10-11T08:00:00.000Z' }
Write-Rec 'prune' 'recent' '2026-10-25T09:00:00.000Z' @{ Pid = 901; Start = '2026-10-25T08:00:00.000Z' }
Write-Rec 'prune' 'running' (t '10:10:00.000') $W2
Write-Rec 'prune' 'x-now' (t '10:11:00.000') $W2 @{ end = (t '10:20:00.000') }
Write-Raw 'prune' 'garbage.json' 'not a record'
$texts = @{}; foreach ($id in 'closed', 'old-id', 'new-id', 'quit', 'expired', 'recent', 'running', 'x-now') { $texts[$id] = Get-RecText 'prune' $id }
Check "prune-verdicts" 'expired=expired,recent=due,closed=closed,new-id=due,old-id=superseded,quit=due,running=current,x-now=current,garbage.json=skipped' (Get-Verdicts 'prune' $W2)
$same = $true; foreach ($id in $texts.Keys) { if ((Get-RecText 'prune' $id) -cne $texts[$id]) { $same = $false } }
Report "no-prune-flag-changes-nothing" $same ""
Check "prune-due-ids" 'recent,new-id,quit' ((@((Invoke-Due 'prune' $W2 @('-Prune')).Out -split "`n") | Where-Object { $_ } | ForEach-Object { ($_ -split "`t")[0] }) -join ',')
Check "prune-deleted" 'garbage.json,new-id.json,quit.json,recent.json,running.json,x-now.json' (Get-Folder 'prune')
Check "prune-cleared-end" ($texts['new-id'].Replace('"end": "2026-11-20T09:00:00.000Z",', '"end": null,')) (Get-RecText 'prune' 'new-id')
Report "prune-kept-reason" ((Get-RecText 'prune' 'new-id') -match '"end_reason": "prompt_input_exit"') ""
Report "prune-current-untouched" (((Get-RecText 'prune' 'running') -ceq $texts['running']) -and ((Get-RecText 'prune' 'x-now') -ceq $texts['x-now']) -and ((Get-RecText 'prune' 'recent') -ceq $texts['recent'])) ""
Check "prune-again-stable" 'recent,new-id,quit' (Get-DueIds 'prune' $W2)

# --- 9b. -LatestOnly, the menu's first restore: only the earlier Warp active last keeps its
# due chats. The due chats of older Warps are `older`, and -Prune deletes them.
Write-Rec 'latest' 'x' (t '08:05:00.000') $W1 @{ end = (t '08:30:00.000') }
Write-Rec 'latest' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'latest' 'b' (t '08:20:00.000') $W1 @{ end = (t '09:00:00.200') }
Write-Rec 'latest' 'c' (t '10:10:00.000') $W2 @{ end = (t '11:00:00.000') }
Write-Rec 'latest' 'd' (t '10:20:00.000') $W2 @{ end = (t '11:00:00.300') }
Check "latest-only-off" 'x=closed,a=due,b=due,c=due,d=due' (Get-Verdicts 'latest' $W3)
Check "latest-only-on" 'x=closed,a=older,b=older,c=due,d=due' (Get-Verdicts 'latest' $W3 @('-LatestOnly'))
$r = Invoke-Due 'latest' $W3 @('-Explain', '-LatestOnly')
Report "latest-only-reason" ((@($r.Out -split "`n") | Where-Object { $_ -like "older`ta`t*" }) -like '*older Warp than the one that closed last*') $r.Out
$r = Invoke-Due 'latest' $W3 @('-LatestOnly', '-Prune')
Check "latest-only-prune-due" 'c,d' ((@($r.Out -split "`n") | Where-Object { $_ } | ForEach-Object { ($_ -split "`t")[0] }) -join ',')
Check "latest-only-prune-deleted" 'c.json,d.json' (Get-Folder 'latest')
# One earlier Warp only: -LatestOnly changes nothing.
Write-Rec 'latest-one' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'latest-one' 'b' (t '08:20:00.000') $W1
Check "latest-only-one-warp" 'a=closed,b=due' (Get-Verdicts 'latest-one' $W3 @('-LatestOnly'))
# Active last, not started last: W1's cut-off chat ran on past W2's quit.
Write-Rec 'latest-active' 'a' (t '08:10:00.000') $W1 @{ last_start = (t '11:30:00.000') }
Write-Rec 'latest-active' 'c' (t '10:10:00.000') $W2 @{ end = (t '11:00:00.000') }
Write-Rec 'latest-active' 'd' (t '10:20:00.000') $W2 @{ end = (t '11:00:00.300') }
Check "latest-only-by-activity" 'a=due,c=older,d=older' (Get-Verdicts 'latest-active' $W3 @('-LatestOnly'))

# --- 10. The output format: TSV, UTF-8, the mode empty when there is none.
Write-Rec 'format' 'f-1' (t '08:10:00.000') $W1 @{ folder = ("C:\work\caf" + [char]0xE9 + " `"q`" it's"); entry = 'claude-personal'; mode = 'alt.example/v1'; end = (t '09:00:00.000') }
Write-Raw 'format' 'f-2.json' (((Get-Content -Raw -LiteralPath (Join-Path $WorkDir 'quit\open-chats\a.json')) -replace '"a"', '"f-2"' -replace '"C:\\\\work\\\\a"', '"C:\\work\\caf\u00e9"' -replace '"harness": "claude"', '"harness": "codex"' -replace '"end": "[^"]*"', '"end": null' -replace '"end_reason": "other"', '"end_reason": null'))
$r = Invoke-Due 'format' $W2
$want = "f-1`tclaude`tC:\work\caf" + [char]0xE9 + " `"q`" it's`tclaude-personal`talt.example/v1`n" + "f-2`tcodex`tC:\work\caf" + [char]0xE9 + "`tclaude`t`n"
Check "output-format" $want $r.Out
Check "output-quiet" '0|' ("$($r.Exit)|$($r.Err)")

# --- 11. Arguments and an empty or missing folder.
$r = Invoke-Due 'none' $W2 @() '' ''
Report "usage-no-args" ($r.Exit -eq 2 -and $r.Out -eq '' -and $r.Err -like '*usage*') "exit $($r.Exit) [$($r.Err)]"
$r = Invoke-Due 'none' $W2 @() '1000' 'yesterday'
Report "usage-bad-start" ($r.Exit -eq 2 -and $r.Out -eq '') "exit $($r.Exit)"
$r = Invoke-Due 'none' $W2 @() 'x1' $null
Report "usage-bad-pid" ($r.Exit -eq 2 -and $r.Out -eq '') "exit $($r.Exit)"
$r = Invoke-Due 'missing-folder' $W2 @('-Prune')
Report "missing-folder-nothing-due" ($r.Exit -eq 0 -and $r.Out -eq '' -and $r.Err -eq '' -and -not (Test-Path (Join-Path $WorkDir 'missing-folder'))) "exit $($r.Exit) [$($r.Out)] [$($r.Err)]"

# --- 12. The functions the menu can reuse, dot-sourced.
. $due
$recs = @(Read-OpenChats (Join-Path $WorkDir 'clear\open-chats'))
Check "fn-read-open-chats" 'b,s1,s2,x' (($recs | ForEach-Object { $_.session_id }) -join ',')
$tabs = @(Get-ChatTabs $recs)
Check "fn-chat-tabs" 'b,s2,x|s1>s2' ((($tabs | ForEach-Object { $_.session_id }) -join ',') + '|' + (($recs | Where-Object { $_.superseded_by } | ForEach-Object { "$($_.session_id)>$($_.superseded_by)" }) -join ','))
$w1ms = ConvertTo-EpochMs $W1.Start
Check "fn-same-process" 'True|True|False|False|True' ((@(
    (Test-SameProcess 1000 $w1ms 1000 ($w1ms + 2000)), (Test-SameProcess 1000 $w1ms 1000 ($w1ms - 1500)),
    (Test-SameProcess 1000 $w1ms 1000 ($w1ms + 2001)), (Test-SameProcess 1000 $w1ms 1001 $w1ms), (Test-SameProcess 1000 $null 1000 $w1ms)) | ForEach-Object { "$_" }) -join '|')
Check "fn-epoch-ms" '1795980109679|1795980109000|' ("$(ConvertTo-EpochMs '2026-11-29T19:21:49.679Z')|$(ConvertTo-EpochMs '2026-11-29T19:21:49Z')|$(ConvertTo-EpochMs '2026-02-30T00:00:00.000Z')")
$dueRecs = @(Get-DueChats @(Read-OpenChats (Join-Path $WorkDir 'x-then-quit\open-chats')) $W2.Pid (ConvertTo-EpochMs $W2.Start))
Check "fn-due-chats" 'b:C:\work\b:claude:,c:C:\work\c:claude:' (($dueRecs | ForEach-Object { "$($_.session_id):$($_.folder):$($_.entry):$($_.mode)" }) -join ',')
$latestRecs = @(Read-OpenChats (Join-Path $WorkDir 'latest-active\open-chats'))
Check "fn-due-chats-latest-only" 'a|a,c,d' ((@(Get-DueChats $latestRecs $W3.Pid (ConvertTo-EpochMs $W3.Start) -LatestOnly | ForEach-Object { $_.session_id }) -join ',') + '|' +
    (@(Get-DueChats $latestRecs $W3.Pid (ConvertTo-EpochMs $W3.Start) | ForEach-Object { $_.session_id }) -join ','))

# --- 13. The gone sweep, as the menu runs it, against a stand-in process table (the
# AGENT_MENU_RECORD_PROCESSES file: pid, parent pid, name, start, command line; the first line
# is the caller). The caller runs under W2's Warp (pid 2000), so W2's chats are swept at 11:00.
function Write-Table([string]$Name, [string[]]$Lines) {
    $p = Join-Path $WorkDir $Name
    [System.IO.File]::WriteAllText($p, (($Lines -join "`n") + "`n"), $utf8)
    return $p
}
$caller = @("9000`t8000`tpwsh.exe`t$(t '10:30:00.000')`tpwsh -File agent-menu.ps1", "8000`t2000`tpwsh.exe`t$(t '10:29:00.000')`tpwsh")
$warpRow = "2000`t1`twarp.exe`t$(t '10:00:00.500')`twarp.exe"
$sweepTable = Write-Table 'sweep-table.txt' ($caller + $warpRow + @(
    "6002`t2000`tclaude.exe`t$(t '10:11:00.000')`tclaude",
    "6003`t2000`tnotepad.exe`t$(t '10:50:00.000')`tnotepad",
    "7100`t2000`tcodex.exe`t$(t '10:20:00.000')`tcodex resume --no-daemon s-cx-cmd",
    "7200`t2000`tnode.exe`t$(t '10:21:00.000')`tnode claude.js --resume `"s-cl-cmd`"",
    "7300`t2000`tclaude.exe`t$(t '10:22:00.000')`tclaude --resume s-near-x"))
$sweepNow = ConvertTo-EpochMs (t '11:00:00.000')
$cx = @{ harness = 'codex'; entry = 'codex' }
Write-Rec 'sweep' 's-dead' (t '10:10:00.000') $W2 @{ chat_pid = 6001 }
Write-Rec 'sweep' 's-live' (t '10:11:00.000') $W2 @{ chat_pid = 6002 }
Write-Rec 'sweep' 's-reused' (t '10:12:00.000') $W2 @{ chat_pid = 6003 }
Write-Rec 'sweep' 's-cx-cmd' (t '10:13:00.000') $W2 ($cx + @{ chat_pid = 6004; last_start = (t '10:20:00.000'); last_start_source = 'reopen' })
Write-Rec 'sweep' 's-cl-cmd' (t '10:14:00.000') $W2 @{ chat_pid = 6005 }
Write-Rec 'sweep' 's-near' (t '10:15:00.000') $W2 @{ chat_pid = 6006 }
Write-Rec 'sweep' 's-grace' (t '10:16:00.000') $W2 @{ chat_pid = 6007; last_start = (t '10:59:30.000') }
Write-Rec 'sweep' 's-reopen' (t '10:16:30.000') $W2 ($cx + @{ chat_pid = 6008; last_start = (t '10:59:10.000'); last_start_source = 'reopen' })
Write-Rec 'sweep' 's-ended' (t '10:17:00.000') $W2 @{ chat_pid = 6009; end = (t '10:40:00.000') }
Write-Rec 'sweep' 's-old' (t '08:10:00.000') $W1 @{ chat_pid = 6010 }
$sweepIds = 's-dead', 's-live', 's-reused', 's-cx-cmd', 's-cl-cmd', 's-near', 's-grace', 's-reopen', 's-ended', 's-old'
$before = @{}
foreach ($id in $sweepIds) { $before[$id] = Get-RecText 'sweep' $id }
# Invoke-MenuSweep with AGENT_MENU_DIR at a case folder and the stand-in table: the ids marked.
function Invoke-SweepCase([string]$Case, $Table) {
    $env:AGENT_MENU_DIR = Join-Path $WorkDir $Case
    if ($null -eq $Table) { Remove-Item Env:\AGENT_MENU_RECORD_PROCESSES -ErrorAction SilentlyContinue } else { $env:AGENT_MENU_RECORD_PROCESSES = $Table }
    try { return ((@(Invoke-MenuSweep $sweepNow | ForEach-Object { $_.session_id }) | Sort-Object) -join ',') }
    finally { Remove-Item Env:\AGENT_MENU_DIR, Env:\AGENT_MENU_RECORD_PROCESSES -ErrorAction SilentlyContinue }
}
Check "sweep-marks-dead" 's-dead,s-near,s-reused' (Invoke-SweepCase 'sweep' $sweepTable)
$goneText = $before['s-dead'].Replace('"end": null', ('"end": "' + (t '11:00:00.000') + '"')).Replace('"end_reason": null', '"end_reason": "gone"')
Report "sweep-gone-fields" ((Get-RecText 'sweep' 's-dead') -ceq $goneText) (Get-RecText 'sweep' 's-dead')
$kept = @(foreach ($id in 's-live', 's-cx-cmd', 's-cl-cmd') { if ((Get-RecText 'sweep' $id) -cne $before[$id]) { $id } })
Check "sweep-leaves-live" '' ($kept -join ',')
$kept = @(foreach ($id in 's-grace', 's-reopen') { if ((Get-RecText 'sweep' $id) -cne $before[$id]) { $id } })
Check "sweep-leaves-grace" '' ($kept -join ',')
$kept = @(foreach ($id in 's-ended', 's-old') { if ((Get-RecText 'sweep' $id) -cne $before[$id]) { $id } })
Check "sweep-leaves-ended-and-earlier-warp" '' ($kept -join ',')
Check "sweep-again-nothing" '' (Invoke-SweepCase 'sweep' $sweepTable)
# The marked chats are closed at the next fresh start, the rest judged as before.
Check "sweep-then-restore" 's-cl-cmd,s-cx-cmd,s-grace,s-live,s-old,s-reopen' (((Get-DueIds 'sweep' $W3) -split ',' | Sort-Object) -join ',')

# When in doubt, nothing is marked: the process query fails or gives nothing, the table does
# not reach a Warp above the caller, the Warp above it is another one (or a reused pid), or the
# ancestry is injected without a table (so no real process query runs in a test).
Write-Rec 'sweep-fail' 'f-dead' (t '10:10:00.000') $W2 @{ chat_pid = 6001 }
$failBefore = Get-RecText 'sweep-fail' 'f-dead'
$noWarp = Write-Table 'table-no-warp.txt' @("9000`t8000`tpwsh.exe`t$(t '10:30:00.000')`tpwsh", "8000`t1`texplorer.exe`t$(t '07:00:00.000')`texplorer.exe")
$otherWarp = Write-Table 'table-other-warp.txt' ($caller[0], "8000`t2500`tpwsh.exe`t$(t '10:29:00.000')`tpwsh", "2500`t1`twarp.exe`t$(t '10:05:00.000')`twarp.exe")
$reusedWarp = Write-Table 'table-reused-warp.txt' ($caller + "2000`t1`twarp.exe`t$(t '10:20:00.000')`twarp.exe")
$empty = Write-Table 'table-empty.txt' @('')
$fails = foreach ($tbl in @((Join-Path $WorkDir 'no-such-table.txt'), $empty, $noWarp, $otherWarp, $reusedWarp)) { "[$(Invoke-SweepCase 'sweep-fail' $tbl)]" }
$env:AGENT_MENU_ANCESTRY = '9000,8000,2000'
try { $fails += "[$(Invoke-SweepCase 'sweep-fail' $null)]" } finally { Remove-Item Env:\AGENT_MENU_ANCESTRY -ErrorAction SilentlyContinue }
Check "sweep-query-fails-marks-nothing" '[]|[]|[]|[]|[]|[]|same' (($fails -join '|') + '|' + $(if ((Get-RecText 'sweep-fail' 'f-dead') -ceq $failBefore) { 'same' } else { 'changed' }))
Check "sweep-fail-control" 'f-dead' (Invoke-SweepCase 'sweep-fail' $sweepTable)
# A command line that cannot be read could be the one resuming a chat: while a live process of
# a chat's harness (claude; codex, or the node hosting it, for Codex) has an empty command
# line, a chat of that harness whose own process is gone is not marked. The other harness's
# chats still are.
foreach ($c in 'sweep-unread-node', 'sweep-unread-claude') {
    Write-Rec $c 'u-cx' (t '10:10:00.000') $W2 ($cx + @{ chat_pid = 6101 })
    Write-Rec $c 'u-cl' (t '10:11:00.000') $W2 @{ chat_pid = 6102 }
}
$unreadNode = Write-Table 'table-unread-node.txt' ($caller + $warpRow + "7400`t2000`tnode.exe`t$(t '10:20:00.000')`t")
$unreadClaude = Write-Table 'table-unread-claude.txt' ($caller + $warpRow + "7500`t2000`tclaude.exe`t$(t '10:20:00.000')`t ")
Check "sweep-unreadable-command-line" 'u-cl|u-cx' ((Invoke-SweepCase 'sweep-unread-node' $unreadNode) + '|' + (Invoke-SweepCase 'sweep-unread-claude' $unreadClaude))

# --- 14. A gone record is closed outright, outside the burst rule: a sweep 3 s before a quit
# would otherwise read as part of the quit's burst and come back.
Write-Rec 'gone-burst' 'a' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'gone-burst' 'b' (t '08:11:00.000') $W1 @{ end = (t '09:00:00.200') }
Write-Rec 'gone-burst' 'c' (t '08:12:00.000') $W1 @{ end = (t '08:59:57.000'); end_reason = 'gone' }
Write-Rec 'gone-burst' 'd' (t '08:13:00.000') $W1 ($cx + @{ end = (t '08:59:58.000'); end_reason = 'gone' })
Check "gone-closed-in-burst" 'a=due,b=due,c=closed,d=closed' (Get-Verdicts 'gone-burst' $W2)
Report "gone-reason" ((Get-Reason 'gone-burst' $W2 'c') -like 'marked gone by the sweep*') (Get-Reason 'gone-burst' $W2 'c')
# Beside a cut-off chat, the gone record is not taken for an X close or a burst either.
Write-Rec 'gone-cut' 'x' (t '08:10:00.000') $W1
Write-Rec 'gone-cut' 'y' (t '08:11:00.000') $W1 @{ end = (t '08:59:00.000'); end_reason = 'gone' }
Check "gone-beside-cut-off" 'x=due,y=closed' (Get-Verdicts 'gone-cut' $W2)

# --- 15. The reopen stamp: the record moves to the running Warp, last started now by `reopen`,
# its end cleared.
Write-Rec 'stamp' 'st-1' (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
$stampBefore = Get-RecText 'stamp' 'st-1'
$stamped = Set-ReopenStamp 'st-1' @{ Pid = 3000; StartMs = (ConvertTo-EpochMs $W3.Start) } (ConvertTo-EpochMs (t '12:00:05.000')) (Join-Path $WorkDir 'stamp\open-chats')
$want = $stampBefore.Replace(('"last_start": "' + (t '08:10:00.000') + '"'), ('"last_start": "' + (t '12:00:05.000') + '"')).Replace('"last_start_source": "startup"', '"last_start_source": "reopen"').Replace('"warp_pid": 1000', '"warp_pid": 3000').Replace(('"warp_start": "' + $W1.Start + '"'), ('"warp_start": "' + $W3.Start + '"')).Replace(('"end": "' + (t '09:00:00.000') + '"'), '"end": null').Replace('"end_reason": "other"', '"end_reason": null')
Report "stamp-reopen" ($stamped -and (Get-RecText 'stamp' 'st-1') -ceq $want) (Get-RecText 'stamp' 'st-1')
Check "stamp-then-current" 'st-1=current' (Get-Verdicts 'stamp' $W3)
Report "stamp-missing-record" (-not (Set-ReopenStamp 'st-none' @{ Pid = 3000; StartMs = 1 } 1 (Join-Path $WorkDir 'stamp\open-chats'))) ""

# --- 16. The restore log (-Log, written before the prune): one block per restore, a line per
# record, the last 10 restores kept, no folder or other chat content; a log that cannot be
# written changes nothing else.
function Get-LogText([string]$Case) {
    $p = Join-Path $WorkDir "$Case\restore-log.txt"
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
    return [System.IO.File]::ReadAllText($p, $utf8)
}
Write-Rec 'log' 'l-due' (t '08:10:00.000') $W1
Write-Rec 'log' 'l-x' (t '08:11:00.000') $W1 @{ end = (t '08:30:00.000') }
Write-Rec 'log' 'l-gone' (t '08:12:00.000') $W1 @{ end = (t '08:40:00.000'); end_reason = 'gone' }
$r = Invoke-Due 'log' $W2 @('-Prune')
Report "log-only-with-flag" ($r.Exit -eq 0 -and $null -eq (Get-LogText 'log')) ""
Write-Rec 'log' 'l-x' (t '08:11:00.000') $W1 @{ end = (t '08:30:00.000') }
Write-Rec 'log' 'l-gone' (t '08:12:00.000') $W1 @{ end = (t '08:40:00.000'); end_reason = 'gone' }
$r = Invoke-Due 'log' $W2 @('-Prune', '-Log')
$logLines = @((Get-LogText 'log') -split "`n" | Where-Object { $_ })
$lines = @($logLines | Select-Object -Skip 1 | ForEach-Object { $f = $_ -split "`t"; "$($f[1]):$($f[2]):$($f[3]):$($f[4]):$($f[5])" })
Report "log-written" ($r.Exit -eq 0 -and $logLines.Count -eq 4 -and $logLines[0] -match '^restore \d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z warp 2000$' -and
    ($lines -join '|') -ceq "l-due:claude:due:end=-:end_reason=-|l-x:claude:closed:end=$(t '08:30:00.000'):end_reason=other|l-gone:claude:closed:end=$(t '08:40:00.000'):end_reason=gone") ($logLines -join ' | ')
Report "log-no-chat-content" (-not ((Get-LogText 'log') -like '*C:\work*')) ""
Check "log-before-prune" 'l-due.json' (Get-Folder 'log')
$old = foreach ($n in 1..12) { "restore 2026-11-0$([math]::Min($n, 9))T00:00:00.000Z warp $n"; "`told-$n`tclaude`tdue`tend=-`tend_reason=-`twhy" }
[System.IO.File]::WriteAllText((Join-Path $WorkDir 'log\restore-log.txt'), (($old -join "`n") + "`n"), $utf8)
$r = Invoke-Due 'log' $W2 @('-Log')
$heads = @((Get-LogText 'log') -split "`n" | Where-Object { $_.StartsWith('restore ') })
Report "log-keeps-ten" ($heads.Count -eq 10 -and $heads[0] -ceq 'restore 2026-11-04T00:00:00.000Z warp 4' -and $heads[8] -ceq 'restore 2026-11-09T00:00:00.000Z warp 12' -and $heads[9] -like '* warp 2000') ($heads -join ' | ')
Write-Rec 'log-fail' 'l-due' (t '08:10:00.000') $W1
Write-Rec 'log-fail' 'l-x' (t '08:11:00.000') $W1 @{ end = (t '08:30:00.000') }
New-Item -ItemType Directory -Force -Path (Join-Path $WorkDir 'log-fail\restore-log.txt') | Out-Null
$r = Invoke-Due 'log-fail' $W2 @('-Prune', '-Log')
Report "log-failure-harmless" ($r.Exit -eq 0 -and $r.Err -eq '' -and ($r.Out -split "`t")[0] -ceq 'l-due' -and (Get-Folder 'log-fail') -ceq 'l-due.json' -and
    @(Get-ChildItem -LiteralPath (Join-Path $WorkDir 'log-fail') -Filter '*.tmp').Count -eq 0) "exit $($r.Exit) [$($r.Out)] [$($r.Err)] $(Get-Folder 'log-fail')"

Remove-Item -Recurse -Force $WorkDir -ErrorAction SilentlyContinue
if ($failures -gt 0) { Write-Output "$failures FAILURE(S)"; exit 1 }
Write-Output "All $total cases passed."
