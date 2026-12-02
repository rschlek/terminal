<#
.SYNOPSIS
  Tests for restore-record.ps1, the open-chat record's hook script: a SessionStart
  writes the record, a resume keeps its first start, a SessionEnd writes the end time
  and reason, the agent-menu entry comes from AGENT_MENU_ENTRY (the harness name
  without it), chats with no Warp process above them, chats started inside another
  chat and print sessions are skipped, a Codex chat is recorded from its own codex.exe
  and one in Codex's shared background server is skipped, two SessionEnds at once never
  share a file, bad input exits 0 with no file, and the walk over the process table stops
  at the first Warp process, at a reused process id, at a missing parent and after 64 steps,
  and the gone sweep after a SessionStart marks a dead chat of the same Warp and nothing else.

.DESCRIPTION
  Everything runs in a temp folder: AGENT_MENU_DIR points into it, and the process
  ancestry comes from a fixture file (AGENT_MENU_RECORD_ANCESTRY), or the process table
  the walk runs on does (AGENT_MENU_RECORD_PROCESSES), so no real chat, Warp process or
  record is touched. Each case runs the script the way a harness
  does, in a new powershell.exe with the hook JSON on stdin.
  Run under Windows PowerShell 5.1: powershell -NoProfile -File test-restore-record.ps1
#>
[CmdletBinding()]
param(
    [string]$WorkDir = (Join-Path $env:TEMP ("restore-record-tests-" + [guid]::NewGuid().ToString("N").Substring(0, 8)))
)
$ErrorActionPreference = "Stop"
$record = (Resolve-Path (Join-Path $PSScriptRoot "..\scripts\restore-record.ps1")).ProviderPath
$utf8 = New-Object System.Text.UTF8Encoding($false)
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$menuDir = Join-Path $WorkDir "menu"
$chats = Join-Path $menuDir "open-chats"

$failures = 0
$total = 0
function Report([string]$name, [bool]$ok, [string]$detail) {
    $script:total++
    if ($ok) { Write-Output ("PASS  {0}" -f $name) }
    else { $script:failures++; Write-Output ("FAIL  {0}" -f $name); if ($detail) { Write-Output ("      {0}" -f $detail) } }
}
function Write-Text([string]$path, [string]$text) { [System.IO.File]::WriteAllText($path, $text, $utf8) }

# An ancestry fixture: one `<pid> TAB <name> TAB <start> TAB <args>` line per process,
# from the hook's parent upward.
function New-Ancestry([string]$Name, [string[]]$Lines) {
    $path = Join-Path $WorkDir "$Name.txt"
    Write-Text $path (($Lines -join "`n") + "`n")
    return $path
}
$warpChain = New-Ancestry 'warp-chain' @(
    "100`tbash.exe`t2026-11-28T10:00:02.000Z`t",
    "200`tclaude.exe`t2026-11-28T10:00:01.500Z`t",
    "300`tpowershell.exe`t2026-11-28T10:00:01.000Z`t",
    "400`twarp.exe`t2026-11-28T09:00:00.250Z`t"
)

# Run the script like a harness: a new powershell.exe, the hook JSON on stdin, a clean set
# of markers. Start-Record returns the process; Wait-Record its exit code and output.
$clearVars = 'CLAUDE_PID', 'CLAUDE_CODE_ENTRYPOINT', 'CLAUDE_CODE_SESSION_ATTENDED', 'AGENT_MENU_ENTRY', 'AGENT_MENU_MODE', 'AGENT_MENU_RECORD_LOG', 'AGENT_MENU_RECORD_PROCESSES'
function Start-Record([string]$Payload, [string]$Harness = 'claude', [hashtable]$Vars = @{}, [string]$Ancestry = $warpChain) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo 'powershell.exe', ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$record`" $Harness")
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    foreach ($v in $clearVars) { $psi.EnvironmentVariables.Remove($v) }
    $psi.EnvironmentVariables['AGENT_MENU_DIR'] = $menuDir
    if ($Ancestry) { $psi.EnvironmentVariables['AGENT_MENU_RECORD_ANCESTRY'] = $Ancestry } else { $psi.EnvironmentVariables.Remove('AGENT_MENU_RECORD_ANCESTRY') }
    foreach ($k in $Vars.Keys) { $psi.EnvironmentVariables[$k] = $Vars[$k] }
    $p = [System.Diagnostics.Process]::Start($psi)
    $bytes = $utf8.GetBytes($Payload)
    $p.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $p.StandardInput.Close()
    return $p
}
function Wait-Record($Proc) {
    $out = $Proc.StandardOutput.ReadToEnd()
    $err = $Proc.StandardError.ReadToEnd()
    $Proc.WaitForExit()
    return @{ Exit = $Proc.ExitCode; Out = $out + $err }
}
function Invoke-Record([string]$Payload, [string]$Harness = 'claude', [hashtable]$Vars = @{}, [string]$Ancestry = $warpChain) {
    return Wait-Record (Start-Record $Payload $Harness $Vars $Ancestry)
}
function Get-Record([string]$Id) {
    $path = Join-Path $chats "$Id.json"
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    return ([System.IO.File]::ReadAllText($path, $utf8) | ConvertFrom-Json)
}
function Start-Payload([string]$Id, [string]$Source = 'startup', [string]$CwdJson = '"C:\\work\\proj"') {
    return "{`"session_id`":`"$Id`",`"transcript_path`":`"C:\\t\\$Id.jsonl`",`"cwd`":$CwdJson,`"hook_event_name`":`"SessionStart`",`"source`":`"$Source`",`"model`":{`"id`":`"m`"}}"
}
function End-Payload([string]$Id, [string]$Reason = 'other') {
    return "{`"session_id`":`"$Id`",`"cwd`":`"C:\\work\\proj`",`"prompt_id`":`"p`",`"hook_event_name`":`"SessionEnd`",`"reason`":`"$Reason`"}"
}
$iso = '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$'
function Test-Quiet($r) { return ($r.Exit -eq 0 -and $r.Out -eq '') }

# --- 1. SessionStart writes the record.
$r = Invoke-Record (Start-Payload 's-start' 'startup' '"C:\\work\\it''s \"q\" caf\u00e9"')
$rec = Get-Record 's-start'
$ok = (Test-Quiet $r) -and $null -ne $rec -and $rec.version -eq 1 -and $rec.session_id -ceq 's-start' -and $rec.harness -ceq 'claude' -and
      $rec.folder -ceq ("C:\work\it's `"q`" caf" + [char]0xE9) -and $rec.last_start_source -ceq 'startup' -and
      $rec.first_start -match $iso -and $rec.last_start -ceq $rec.first_start -and
      $rec.chat_pid -eq 200 -and $rec.chat_start -ceq '2026-11-28T10:00:01.500Z' -and
      $rec.warp_pid -eq 400 -and $rec.warp_start -ceq '2026-11-28T09:00:00.250Z' -and
      $null -eq $rec.end -and $null -eq $rec.end_reason -and $null -eq $rec.mode
Report "start-writes-record" $ok ("exit $($r.Exit) out [$($r.Out)] " + ([System.IO.File]::ReadAllText((Join-Path $chats 's-start.json'))))
$text = [System.IO.File]::ReadAllText((Join-Path $chats 's-start.json'), $utf8)
Report "start-file-format" (($text.StartsWith("{`n  `"version`": 1,`n  `"session_id`": `"s-start`",")) -and $text.EndsWith("`"end_reason`": null`n}`n") -and -not $text.Contains("`r")) $text
Report "start-no-temp-files" (@(Get-ChildItem -LiteralPath $chats -Force -Filter '*.tmp').Count -eq 0) ""

# --- 2. The entry: no marker gives the harness's default entry; a marker gives its entry and mode.
Report "no-marker-default-entry" ($rec.entry -ceq 'claude') "$($rec.entry)"
$r = Invoke-Record (Start-Payload 's-codex') 'codex' @{} (New-Ancestry 'codex-chain' @("110`tcodex.exe`t2026-11-28T10:00:01.000Z`t", "120`tpwsh.exe`t2026-11-28T10:00:00.000Z`t", "130`tWarp.exe`t2026-11-28T09:00:00.000Z`t"))
$rec = Get-Record 's-codex'
Report "no-marker-default-entry-codex" ((Test-Quiet $r) -and $rec.entry -ceq 'codex' -and $rec.harness -ceq 'codex' -and $rec.chat_pid -eq 110 -and $rec.warp_pid -eq 130) "$($rec.entry) $($rec.chat_pid)"
$r = Invoke-Record (Start-Payload 's-marker') 'claude' @{ AGENT_MENU_ENTRY = 'claude-personal'; AGENT_MENU_MODE = 'alt.example/v1' }
$rec = Get-Record 's-marker'
Report "marker-gives-entry" ((Test-Quiet $r) -and $rec.entry -ceq 'claude-personal' -and $rec.mode -ceq 'alt.example/v1') "$($rec.entry) $($rec.mode)"

# --- 3. A resume (same session id) keeps the first start and clears the earlier end.
$before = Get-Record 's-start'
$r = Invoke-Record (End-Payload 's-start' 'other')
Start-Sleep -Milliseconds 20
$r = Invoke-Record (Start-Payload 's-start' 'resume' '"C:\\work\\moved"') 'claude' @{ AGENT_MENU_ENTRY = 'claude-personal' }
$rec = Get-Record 's-start'
$ok = (Test-Quiet $r) -and $rec.first_start -ceq $before.first_start -and $rec.last_start -match $iso -and
      [string]::CompareOrdinal($rec.last_start, $before.last_start) -gt 0 -and $rec.last_start_source -ceq 'resume' -and
      $null -eq $rec.end -and $null -eq $rec.end_reason -and $rec.folder -ceq 'C:\work\moved' -and $rec.entry -ceq 'claude-personal'
Report "resume-keeps-first-start" $ok ([System.IO.File]::ReadAllText((Join-Path $chats 's-start.json')))
$r = Invoke-Record (Start-Payload 's-start' 'compact')
$rec = Get-Record 's-start'
Report "compact-keeps-first-start" ((Test-Quiet $r) -and $rec.first_start -ceq $before.first_start -and $rec.last_start_source -ceq 'compact') ""

# --- 4. SessionEnd writes the end time and reason, and nothing else changes.
$before = Get-Record 's-marker'
$r = Invoke-Record (End-Payload 's-marker' 'prompt_input_exit')
$rec = Get-Record 's-marker'
$ok = (Test-Quiet $r) -and $rec.end -match $iso -and $rec.end_reason -ceq 'prompt_input_exit' -and
      $rec.first_start -ceq $before.first_start -and $rec.entry -ceq 'claude-personal' -and $rec.chat_pid -eq 200
Report "end-writes-time-and-reason" $ok ([System.IO.File]::ReadAllText((Join-Path $chats 's-marker.json')))
$r = Invoke-Record (End-Payload 's-never-started')
Report "end-without-record-writes-nothing" ((Test-Quiet $r) -and -not (Test-Path (Join-Path $chats 's-never-started.json'))) ""

# --- 5. A new session id in the same chat process (after /clear) takes that chat's first start.
$old = Get-Record 's-start'
$r = Invoke-Record (End-Payload 's-start' 'clear')
$r = Invoke-Record (Start-Payload 's-cleared' 'clear')
$rec = Get-Record 's-cleared'
Report "clear-new-id-keeps-tab-place" ((Test-Quiet $r) -and $rec.first_start -ceq $old.first_start -and $rec.last_start_source -ceq 'clear' -and (Get-Record 's-start').end_reason -ceq 'clear') "$($rec.first_start) vs $($old.first_start)"
$otherChat = New-Ancestry 'other-chat' @("101`tbash.exe`t2026-11-28T11:00:02.000Z`t", "201`tclaude.exe`t2026-11-28T11:00:01.000Z`t", "300`tpowershell.exe`t2026-11-28T10:00:01.000Z`t", "400`twarp.exe`t2026-11-28T09:00:00.250Z`t")
$r = Invoke-Record (Start-Payload 's-other' 'startup') 'claude' @{} $otherChat
$rec = Get-Record 's-other'
Report "other-chat-gets-own-first-start" ((Test-Quiet $r) -and $rec.first_start -cne $old.first_start -and $rec.first_start -ceq $rec.last_start) ""

# --- 6. Skipped: no Warp above the chat, a chat inside another chat, print sessions.
$r = Invoke-Record (Start-Payload 's-nowarp') 'claude' @{} (New-Ancestry 'no-warp' @("100`tbash.exe`t2026-11-28T10:00:02.000Z`t", "200`tclaude.exe`t2026-11-28T10:00:01.500Z`t", "300`tpowershell.exe`t2026-11-28T10:00:01.000Z`t", "350`texplorer.exe`t2026-11-28T08:00:00.000Z`t"))
Report "no-warp-ancestor-skipped" ((Test-Quiet $r) -and -not (Test-Path (Join-Path $chats 's-nowarp.json'))) ""
$nested = New-Ancestry 'nested' @(
    "100`tbash.exe`t2026-11-28T10:00:05.000Z`t", "150`tclaude.exe`t2026-11-28T10:00:04.000Z`t",
    "160`tbash.exe`t2026-11-28T10:00:03.000Z`t", "200`tclaude.exe`t2026-11-28T10:00:01.500Z`t",
    "300`tpowershell.exe`t2026-11-28T10:00:01.000Z`t", "400`twarp.exe`t2026-11-28T09:00:00.250Z`t")
$r = Invoke-Record (Start-Payload 's-nested') 'claude' @{} $nested
Report "nested-agent-ancestor-skipped" ((Test-Quiet $r) -and -not (Test-Path (Join-Path $chats 's-nested.json'))) ""
$r = Invoke-Record (Start-Payload 's-nested-pid') 'claude' @{ CLAUDE_PID = '150' } $nested
Report "nested-agent-ancestor-skipped-claude-pid" ((Test-Quiet $r) -and -not (Test-Path (Join-Path $chats 's-nested-pid.json'))) ""
$r = Invoke-Record (Start-Payload 's-nested-codex') 'codex' @{} (New-Ancestry 'nested-codex' @("100`tbash.exe`t2026-11-28T10:00:05.000Z`t", "110`tcodex.exe`t2026-11-28T10:00:04.000Z`t", "160`tbash.exe`t2026-11-28T10:00:03.000Z`t", "200`tclaude.exe`t2026-11-28T10:00:01.500Z`t", "400`twarp.exe`t2026-11-28T09:00:00.250Z`t"))
Report "nested-codex-under-claude-skipped" ((Test-Quiet $r) -and -not (Test-Path (Join-Path $chats 's-nested-codex.json'))) ""
$r = Invoke-Record (Start-Payload 's-print') 'claude' @{ CLAUDE_CODE_ENTRYPOINT = 'sdk-cli' }
$r2 = Invoke-Record (Start-Payload 's-print2') 'claude' @{ CLAUDE_CODE_SESSION_ATTENDED = '0' }
Report "print-session-skipped" ((Test-Quiet $r) -and (Test-Quiet $r2) -and -not (Test-Path (Join-Path $chats 's-print.json')) -and -not (Test-Path (Join-Path $chats 's-print2.json'))) ""
$r = Invoke-Record (Start-Payload 's-interactive') 'claude' @{ CLAUDE_CODE_ENTRYPOINT = 'cli'; CLAUDE_CODE_SESSION_ATTENDED = '1'; CLAUDE_PID = '200' }
Report "interactive-chat-recorded" ((Test-Quiet $r) -and (Get-Record 's-interactive').chat_pid -eq 200) ""
# An npm-installed agent: a node wrapper right above the chat is part of it, not a nested agent.
$r = Invoke-Record (Start-Payload 's-wrapped') 'codex' @{} (New-Ancestry 'wrapped' @("100`tcmd.exe`t2026-11-28T10:00:05.000Z`t", "110`tcodex.exe`t2026-11-28T10:00:04.000Z`t", "120`tnode.exe`t2026-11-28T10:00:03.000Z`tnode C:\npm\node_modules\@openai\codex\bin\codex.js", "130`tpwsh.exe`t2026-11-28T10:00:00.000Z`t", "140`twarp.exe`t2026-11-28T09:00:00.000Z`t"))
Report "node-wrapper-is-part-of-chat" ((Test-Quiet $r) -and (Get-Record 's-wrapped').chat_pid -eq 110) ""

# --- 6b. Codex as it runs on Windows: the hook through cmd.exe /C, the chat's codex.exe (its
# session in the chat's own process, run with --no-daemon), the npm node.exe with no arguments
# (a live snapshot has none), the tab's shell, Warp. Codex's payload has a string model.
function Codex-Start([string]$Id, [string]$Source = 'startup') {
    return "{`"session_id`":`"$Id`",`"transcript_path`":`"C:\\Users\\u\\.codex\\sessions\\2026\\11\\30\\rollout-$Id.jsonl`",`"cwd`":`"C:\\work\\cx`",`"hook_event_name`":`"SessionStart`",`"model`":`"gpt-x`",`"permission_mode`":`"default`",`"source`":`"$Source`"}"
}
function Codex-End([string]$Id) {
    return "{`"session_id`":`"$Id`",`"transcript_path`":null,`"cwd`":`"C:\\work\\cx`",`"hook_event_name`":`"SessionEnd`",`"model`":`"gpt-x`",`"permission_mode`":`"default`",`"reason`":`"other`"}"
}
$codexLive = New-Ancestry 'codex-live' @(
    "500`tcmd.exe`t2026-11-30T10:00:05.000Z`t", "510`tcodex.exe`t2026-11-30T10:00:01.000Z`t",
    "520`tnode.exe`t2026-11-30T10:00:00.500Z`t", "530`tpowershell.exe`t2026-11-30T09:59:00.000Z`t",
    "540`twarp.exe`t2026-11-30T09:00:00.125Z`t")
$cid = '019ad0f2-1c3e-7a51-9d0e-2b6c8f4a1e77'
$r = Invoke-Record (Codex-Start $cid) 'codex' @{ AGENT_MENU_ENTRY = 'codex-alt' } $codexLive
$rec = Get-Record $cid
$ok = (Test-Quiet $r) -and $rec.harness -ceq 'codex' -and $rec.entry -ceq 'codex-alt' -and $rec.folder -ceq 'C:\work\cx' -and
      $rec.chat_pid -eq 510 -and $rec.chat_start -ceq '2026-11-30T10:00:01.000Z' -and $rec.warp_pid -eq 540 -and
      $rec.warp_start -ceq '2026-11-30T09:00:00.125Z' -and $rec.last_start_source -ceq 'startup' -and $null -eq $rec.end
Report "codex-windows-chain-recorded" $ok $(if (Test-Path (Join-Path $chats "$cid.json")) { [System.IO.File]::ReadAllText((Join-Path $chats "$cid.json")) } else { "exit $($r.Exit) out [$($r.Out)]" })
$first = $rec.first_start
Start-Sleep -Milliseconds 20
$r = Invoke-Record (Codex-Start $cid 'resume') 'codex' @{ AGENT_MENU_ENTRY = 'codex-alt' } $codexLive
$rec = Get-Record $cid
Report "codex-resume-keeps-first-start" ((Test-Quiet $r) -and $rec.first_start -ceq $first -and $rec.last_start_source -ceq 'resume' -and [string]::CompareOrdinal($rec.last_start, $first) -gt 0) ""
$r = Invoke-Record (Codex-End $cid) 'codex'
$rec = Get-Record $cid
Report "codex-end-writes-other" ((Test-Quiet $r) -and $rec.end -match $iso -and $rec.end_reason -ceq 'other' -and $rec.first_start -ceq $first -and $rec.entry -ceq 'codex-alt') ""
# A session in Codex's shared background server: its hooks run under `codex app-server`, not
# under the chat's tab. Skipped by its arguments; with none (a live snapshot), because the
# server's parent is the chat that started it (a nested codex), or is gone (no Warp above).
$log = Join-Path $WorkDir 'codex.log'
$r = Invoke-Record (Codex-Start 's-cx-server') 'codex' @{ AGENT_MENU_RECORD_LOG = $log } (New-Ancestry 'codex-server' @(
    "600`tcmd.exe`t2026-11-30T10:10:00.000Z`t", "610`tcodex.exe`t2026-11-30T10:05:00.000Z`tC:\x\codex.exe app-server --managed-daemon",
    "510`tcodex.exe`t2026-11-30T10:00:01.000Z`t", "520`tnode.exe`t2026-11-30T10:00:00.500Z`t",
    "530`tpowershell.exe`t2026-11-30T09:59:00.000Z`t", "540`twarp.exe`t2026-11-30T09:00:00.125Z`t"))
Report "codex-background-server-skipped" ((Test-Quiet $r) -and -not (Test-Path (Join-Path $chats 's-cx-server.json')) -and (Test-Path $log) -and ([System.IO.File]::ReadAllText($log) -like "*s-cx-server skipped: the chat runs in Codex's shared background server*")) $(if (Test-Path $log) { [System.IO.File]::ReadAllText($log) })
$r = Invoke-Record (Codex-Start 's-cx-server2') 'codex' @{} (New-Ancestry 'codex-server-quoted' @(
    "600`tcmd.exe`t2026-11-30T10:10:00.000Z`t", "610`tcodex.exe`t2026-11-30T10:05:00.000Z`t`"C:\Program Files\x\codex.exe`" app-server --listen unix://",
    "530`tpowershell.exe`t2026-11-30T09:59:00.000Z`t", "540`twarp.exe`t2026-11-30T09:00:00.125Z`t"))
Report "codex-background-server-skipped-app-server-arg" ((Test-Quiet $r) -and -not (Test-Path (Join-Path $chats 's-cx-server2.json'))) ""
$r = Invoke-Record (Codex-Start 's-cx-server3') 'codex' @{} (New-Ancestry 'codex-server-live' @(
    "600`tcmd.exe`t2026-11-30T10:10:00.000Z`t", "610`tcodex.exe`t2026-11-30T10:05:00.000Z`t",
    "510`tcodex.exe`t2026-11-30T10:00:01.000Z`t", "520`tnode.exe`t2026-11-30T10:00:00.500Z`t",
    "530`tpowershell.exe`t2026-11-30T09:59:00.000Z`t", "540`twarp.exe`t2026-11-30T09:00:00.125Z`t"))
$r2 = Invoke-Record (Codex-Start 's-cx-server4') 'codex' @{} (New-Ancestry 'codex-server-orphan' @(
    "600`tcmd.exe`t2026-11-30T10:10:00.000Z`t", "610`tcodex.exe`t2026-11-30T10:05:00.000Z`t"))
Report "codex-background-server-skipped-live" ((Test-Quiet $r) -and (Test-Quiet $r2) -and -not (Test-Path (Join-Path $chats 's-cx-server3.json')) -and -not (Test-Path (Join-Path $chats 's-cx-server4.json'))) ""
# A prompt that only mentions the server is not the server.
$r = Invoke-Record (Codex-Start 's-cx-prompt') 'codex' @{} (New-Ancestry 'codex-prompt' @(
    "600`tcmd.exe`t2026-11-30T10:10:00.000Z`t", "610`tcodex.exe`t2026-11-30T10:05:00.000Z`tcodex --no-daemon fix the app-server tests",
    "530`tpowershell.exe`t2026-11-30T09:59:00.000Z`t", "540`twarp.exe`t2026-11-30T09:00:00.125Z`t"))
Report "codex-prompt-naming-server-recorded" ((Test-Quiet $r) -and (Get-Record 's-cx-prompt').chat_pid -eq 610) ""

# --- 7. Two SessionEnds at once (a Warp quit ends every chat within a second) never share a file.
$burst = 'b-one', 'b-two', 'b-three', 'b-four', 'b-five'
foreach ($id in $burst) { [void](Invoke-Record (Start-Payload $id)) }
$procs = @(foreach ($id in $burst) { Start-Record (End-Payload $id "other") })
$results = @(foreach ($p in $procs) { Wait-Record $p })
$ok = $true
foreach ($id in $burst) { $rec = Get-Record $id; if ($null -eq $rec -or $rec.end -notmatch $iso -or $rec.end_reason -cne 'other' -or $rec.session_id -cne $id) { $ok = $false } }
foreach ($res in $results) { if (-not (Test-Quiet $res)) { $ok = $false } }
Report "concurrent-ends-do-not-clobber" ($ok -and @(Get-ChildItem -LiteralPath $chats -Force -Filter '*.tmp').Count -eq 0) (($burst | ForEach-Object { "$_=" + (Get-Record $_).end_reason }) -join ' ')

# --- 8. Bad input exits 0 and writes nothing.
$countBefore = @(Get-ChildItem -LiteralPath $chats -Force).Count
$bad = @(
    @{ Name = 'garbage-stdin'; Payload = 'this is not json {{{' },
    @{ Name = 'empty-stdin'; Payload = '' },
    @{ Name = 'no-session-id'; Payload = '{"hook_event_name":"SessionStart","source":"startup","cwd":"C:\\x"}' },
    @{ Name = 'path-session-id'; Payload = (Start-Payload '..\\evil') },
    @{ Name = 'truncated-json'; Payload = '{"session_id":"s-trunc","hook_event_name":"SessionStart","cwd":"C:\\' }
)
foreach ($b in $bad) {
    $r = Invoke-Record $b.Payload
    Report "bad-input-$($b.Name)" ((Test-Quiet $r) -and @(Get-ChildItem -LiteralPath $chats -Force).Count -eq $countBefore) "exit $($r.Exit) out [$($r.Out)]"
}
$r = Invoke-Record (Start-Payload 's-harness') 'gemini'
Report "unknown-harness-ignored" ((Test-Quiet $r) -and -not (Test-Path (Join-Path $chats 's-harness.json'))) ""
# A debug log, when asked for, says why a session was skipped.
$log = Join-Path $WorkDir 'record.log'
[void](Invoke-Record (Start-Payload 's-logged') 'claude' @{ AGENT_MENU_RECORD_LOG = $log } $nested)
Report "debug-log-says-why" ((Test-Path $log) -and ([System.IO.File]::ReadAllText($log) -like '*SessionStart s-logged skipped: nested under claude.exe 200*')) $(if (Test-Path $log) { [System.IO.File]::ReadAllText($log) })

# --- 9. The walk over the process table (AGENT_MENU_RECORD_PROCESSES: one
# `<pid> TAB <parent pid> TAB <name> TAB <start> TAB <args>` line per process, the first being
# the hook's own), the same walk the live table gets.
function Invoke-Walk([string]$Payload, [string]$Table, [string]$Harness = 'claude', [hashtable]$Vars = @{}) {
    $v = @{ AGENT_MENU_RECORD_PROCESSES = $Table }
    foreach ($k in $Vars.Keys) { $v[$k] = $Vars[$k] }
    return Invoke-Record $Payload $Harness $v ''
}
# Above the first Warp sit another claude and another Warp: CLAUDE_PID names that claude, and
# the walk never reaches it, so the chat is the nearest claude under the first Warp.
$table = New-Ancestry 'table-warp' @(
    "90`t100`tpowershell.exe`t2026-12-01T10:00:03.000Z`t",
    "100`t200`tbash.exe`t2026-12-01T10:00:02.000Z`t",
    "200`t300`tclaude.exe`t2026-12-01T10:00:01.500Z`t",
    "300`t400`tpowershell.exe`t2026-12-01T10:00:01.000Z`t",
    "400`t450`twarp.exe`t2026-12-01T09:00:00.250Z`t",
    "450`t500`tclaude.exe`t2026-12-01T08:00:00.000Z`t",
    "500`t4`twarp.exe`t2026-12-01T07:00:00.000Z`t",
    "4`t0`tSystem`t`t")
$r = Invoke-Walk (Start-Payload 'w-chain') $table
$rec = Get-Record 'w-chain'
$ok = (Test-Quiet $r) -and $null -ne $rec -and $rec.chat_pid -eq 200 -and $rec.chat_start -ceq '2026-12-01T10:00:01.500Z' -and
      $rec.warp_pid -eq 400 -and $rec.warp_start -ceq '2026-12-01T09:00:00.250Z'
Report "walk-records-chain" $ok "exit $($r.Exit) out [$($r.Out)] $($rec.chat_pid) $($rec.warp_pid)"
$r = Invoke-Walk (Start-Payload 'w-stop') $table 'claude' @{ CLAUDE_PID = '450' }
$rec = Get-Record 'w-stop'
Report "walk-stops-at-first-warp" ((Test-Quiet $r) -and $rec.chat_pid -eq 200 -and $rec.warp_pid -eq 400) "$($rec.chat_pid) $($rec.warp_pid)"
# A parent that started after its child is a reused process id: the walk stops, no Warp is found.
$r = Invoke-Walk (Start-Payload 'w-reused') (New-Ancestry 'table-reused' @(
    "90`t100`tpowershell.exe`t2026-12-01T10:00:03.000Z`t",
    "100`t200`tbash.exe`t2026-12-01T10:00:02.000Z`t",
    "200`t300`tclaude.exe`t2026-12-01T10:00:01.500Z`t",
    "300`t400`tpowershell.exe`t2026-12-01T10:30:00.000Z`t",
    "400`t4`twarp.exe`t2026-12-01T09:00:00.250Z`t"))
Report "walk-stops-at-reused-pid" ((Test-Quiet $r) -and -not (Test-Path (Join-Path $chats 'w-reused.json'))) ""
# A parent that is not running (not in the table) ends the walk, as does a process that is its own parent.
$r = Invoke-Walk (Start-Payload 'w-orphan') (New-Ancestry 'table-orphan' @(
    "90`t100`tpowershell.exe`t2026-12-01T10:00:03.000Z`t", "100`t200`tbash.exe`t2026-12-01T10:00:02.000Z`t",
    "200`t999`tclaude.exe`t2026-12-01T10:00:01.500Z`t", "400`t4`twarp.exe`t2026-12-01T09:00:00.250Z`t"))
$r2 = Invoke-Walk (Start-Payload 'w-self') (New-Ancestry 'table-self' @(
    "90`t100`tpowershell.exe`t2026-12-01T10:00:03.000Z`t", "100`t200`tbash.exe`t2026-12-01T10:00:02.000Z`t",
    "200`t200`tclaude.exe`t2026-12-01T10:00:01.500Z`t"))
Report "walk-stops-at-missing-parent" ((Test-Quiet $r) -and (Test-Quiet $r2) -and -not (Test-Path (Join-Path $chats 'w-orphan.json')) -and -not (Test-Path (Join-Path $chats 'w-self.json'))) ""
# At most 64 processes above the hook: a Warp 64th is found, a Warp 65th is not.
function New-LongTable([string]$Name, [int]$Between) {
    $lines = @("90`t100`tpowershell.exe`t`t", "100`t1000`tclaude.exe`t`t")
    for ($i = 0; $i -lt $Between; $i++) { $lines += "$(1000 + $i)`t$(1001 + $i)`tcmd.exe`t`t" }
    $lines += "$(1000 + $Between)`t4`twarp.exe`t`t"
    return (New-Ancestry $Name $lines)
}
$r = Invoke-Walk (Start-Payload 'w-64') (New-LongTable 'table-64' 62)
$r2 = Invoke-Walk (Start-Payload 'w-65') (New-LongTable 'table-65' 63)
Report "walk-stops-after-64" ((Test-Quiet $r) -and (Test-Quiet $r2) -and (Get-Record 'w-64').warp_pid -eq 1062 -and -not (Test-Path (Join-Path $chats 'w-65.json'))) "$((Get-Record 'w-64').warp_pid)"
# The table's arguments reach the Codex server check, as an injected ancestry's do.
$r = Invoke-Walk (Codex-Start 'w-cx-server') (New-Ancestry 'table-cx-server' @(
    "590`t600`tpowershell.exe`t2026-11-30T10:10:01.000Z`t", "600`t610`tcmd.exe`t2026-11-30T10:10:00.000Z`t",
    "610`t510`tcodex.exe`t2026-11-30T10:05:00.000Z`tC:\x\codex.exe app-server --managed-daemon",
    "510`t530`tcodex.exe`t2026-11-30T10:00:01.000Z`t", "530`t540`tpowershell.exe`t2026-11-30T09:59:00.000Z`t",
    "540`t4`twarp.exe`t2026-11-30T09:00:00.125Z`t")) 'codex'
Report "walk-codex-server-skipped" ((Test-Quiet $r) -and -not (Test-Path (Join-Path $chats 'w-cx-server.json'))) ""

# --- 10. The gone sweep after a SessionStart: on the process table the walk just read, the
# records of the same Warp whose chat is gone are marked (end now, end_reason gone). A chat
# alive by its command line, one inside the 60 s grace and one from an earlier Warp are left
# alone; with no table (an injected ancestry) nothing is swept; and the sweep is skipped
# outright while every record was written in the last 60 s. Its own folder, so the records
# above stay out of it.
$sweepDir = Join-Path $WorkDir 'sweep-menu'
$sweepChats = Join-Path $sweepDir 'open-chats'
New-Item -ItemType Directory -Force -Path $sweepChats | Out-Null
function Write-Fixture([string]$Id, [string]$Harness, [int]$ChatPid, [string]$Start, [string]$Last, [int]$WarpPid, [string]$WarpStart) {
    $text = "{`n  `"version`": 1,`n  `"session_id`": `"$Id`",`n  `"harness`": `"$Harness`",`n  `"folder`": `"C:\\work\\$Id`",`n  `"entry`": `"$Harness`",`n" +
        "  `"mode`": null,`n  `"first_start`": `"$Start`",`n  `"last_start`": `"$Last`",`n  `"last_start_source`": `"startup`",`n  `"chat_pid`": $ChatPid,`n" +
        "  `"chat_start`": `"$Start`",`n  `"warp_pid`": $WarpPid,`n  `"warp_start`": `"$WarpStart`",`n  `"end`": null,`n  `"end_reason`": null`n}`n"
    Write-Text (Join-Path $sweepChats "$Id.json") $text
}
function Get-FixtureText([string]$Id) { return [System.IO.File]::ReadAllText((Join-Path $sweepChats "$Id.json"), $utf8) }
function Set-FixturesOld { foreach ($f in Get-ChildItem -LiteralPath $sweepChats -Filter '*.json') { $f.LastWriteTimeUtc = [datetime]::UtcNow.AddHours(-2) } }
$sweepWarp = '2026-11-30T09:00:00.250Z'
$fresh = [datetime]::UtcNow.AddSeconds(-10).ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
Write-Fixture 'h-dead' 'claude' 700 '2026-11-30T09:10:00.000Z' '2026-11-30T09:10:00.000Z' 410 $sweepWarp
Write-Fixture 'h-cx' 'codex' 701 '2026-11-30T09:11:00.000Z' '2026-11-30T09:11:00.000Z' 410 $sweepWarp
Write-Fixture 'h-grace' 'claude' 702 '2026-11-30T09:12:00.000Z' $fresh 410 $sweepWarp
Write-Fixture 'h-old' 'claude' 703 '2026-11-29T09:10:00.000Z' '2026-11-29T09:10:00.000Z' 1000 '2026-11-29T09:00:00.000Z'
$hookIds = 'h-dead', 'h-cx', 'h-grace', 'h-old'
$hookBefore = @{}
foreach ($id in $hookIds) { $hookBefore[$id] = Get-FixtureText $id }
function Get-HookChanged { return ((@(foreach ($id in $hookIds) { if ((Get-FixtureText $id) -cne $hookBefore[$id]) { $id } })) -join ',') }
$hookTable = New-Ancestry 'table-sweep' @(
    "90`t100`tpowershell.exe`t2026-11-30T10:00:03.000Z`t", "100`t200`tbash.exe`t2026-11-30T10:00:02.000Z`t",
    "200`t300`tclaude.exe`t2026-11-30T10:00:01.500Z`tclaude", "300`t410`tpowershell.exe`t2026-11-30T10:00:01.000Z`t",
    "410`t4`twarp.exe`t$sweepWarp`t", "7100`t410`tcodex.exe`t2026-11-30T09:30:00.000Z`tcodex resume --no-daemon h-cx", "4`t0`tSystem`t`t")
$hookAncestry = New-Ancestry 'ancestry-sweep' @("100`tbash.exe`t2026-11-30T10:00:02.000Z`t", "200`tclaude.exe`t2026-11-30T10:00:01.500Z`t",
    "300`tpowershell.exe`t2026-11-30T10:00:01.000Z`t", "410`twarp.exe`t$sweepWarp`t")
$r = Invoke-Walk (Start-Payload 'h-new1') $hookTable 'claude' @{ AGENT_MENU_DIR = $sweepDir }
Report "hook-sweep-skipped-while-all-records-new" ((Test-Quiet $r) -and (Test-Path (Join-Path $sweepChats 'h-new1.json')) -and (Get-HookChanged) -eq '') "$(Get-HookChanged) [$($r.Out)]"
Set-FixturesOld
$r = Invoke-Record (Start-Payload 'h-new2') 'claude' @{ AGENT_MENU_DIR = $sweepDir } $hookAncestry
Report "hook-sweep-needs-the-table" ((Test-Quiet $r) -and (Test-Path (Join-Path $sweepChats 'h-new2.json')) -and (Get-HookChanged) -eq '') "$(Get-HookChanged) [$($r.Out)]"
Set-FixturesOld
$hookLog = Join-Path $WorkDir 'sweep-record.log'
$r = Invoke-Walk (Start-Payload 'h-new3') $hookTable 'claude' @{ AGENT_MENU_DIR = $sweepDir; AGENT_MENU_RECORD_LOG = $hookLog }
$dead = Get-FixtureText 'h-dead'
$deadOk = $dead -match '"end": "\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z",' -and $dead.Contains('"end_reason": "gone"') -and
    ($dead -replace '"end": "[^"]*"', '"end": null' -replace '"end_reason": "gone"', '"end_reason": null') -ceq $hookBefore['h-dead']
Report "hook-sweep-marks-dead" ((Test-Quiet $r) -and $deadOk -and (Get-HookChanged) -eq 'h-dead' -and (Get-Content -Raw $hookLog) -like '*SessionStart h-new3 recorded*; marked gone: h-dead*') "$(Get-HookChanged) [$($r.Out)] $(if (Test-Path $hookLog) { Get-Content -Raw $hookLog })"
$new3 = Get-Content -Raw (Join-Path $sweepChats 'h-new3.json') | ConvertFrom-Json
Report "hook-sweep-own-record-written" ($new3.chat_pid -eq 200 -and $new3.warp_pid -eq 410 -and $null -eq $new3.end) ""

Remove-Item -Recurse -Force $WorkDir -ErrorAction SilentlyContinue
if ($failures -gt 0) { Write-Output "$failures FAILURE(S)"; exit 1 }
Write-Output "All $total cases passed."
