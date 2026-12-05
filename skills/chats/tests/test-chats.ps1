<#
.SYNOPSIS
  Tests for the chats skill's script on Windows (chats.ps1): list (open and due chats, titles,
  this chat, outside Warp, the first-restore limit, no record), restore (the due chats in
  new tabs, one chat by id, refusals, --dry-run, the CLAUDE* and ANTHROPIC* strip, the link
  check) and open (project names and paths, a missing folder, the caller's harness, entry and
  mode, the prompt, a chat already open there and --anyway, the Warp guard), against fixture
  records, a fake process table and a stub link opener.

.DESCRIPTION
  Everything runs in a temp folder: AGENT_MENU_DIR, WARP_TAB_CONFIGS_DIR and CLAUDE_CONFIG_DIR
  point into it, AGENT_MENU_ANCESTRY and AGENT_MENU_PROCESS_SNAPSHOT stand in for the process
  table, and AGENT_MENU_OPEN_LINK records each link instead of opening Warp. No real record,
  config, tab config or Warp tab is touched. The script runs as its own process, the way an
  agent runs it. Run under Windows PowerShell 5.1:
      powershell -NoProfile -File test-chats.ps1
#>
[CmdletBinding()]
param(
    [string]$WorkDir = (Join-Path $env:TEMP ("chats-tests-" + [guid]::NewGuid().ToString("N").Substring(0, 8)))
)
$ErrorActionPreference = 'Stop'
$chats = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\scripts\chats.ps1'))
$utf8 = New-Object System.Text.UTF8Encoding($false)
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$envKeys = 'AGENT_MENU_DIR', 'WARP_TAB_CONFIGS_DIR', 'CLAUDE_CONFIG_DIR', 'AGENT_MENU_ANCESTRY', 'AGENT_MENU_PROCESS_SNAPSHOT',
    'AGENT_MENU_OPEN_LINK', 'CHATS_WARP_LOCK', 'CHATS_WARP_PROCESSES', 'CHATS_TEST_LINK_LOG', 'CHATS_TEST_KEEP',
    'CLAUDE_CODE_CHILD_SESSION', 'ANTHROPIC_FIXTURE_VALUE', 'AGENT_MENU_ENTRY', 'AGENT_MENU_MODE', 'AI_AGENT', 'CLAUDECODE', 'CODEX_THREAD_ID'
$saved = @{}
foreach ($k in $envKeys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $null) }

$failures = 0
$total = 0
function Report([string]$name, [bool]$ok, [string]$detail) {
    $script:total++
    if ($ok) { Write-Output ("PASS  {0}" -f $name) }
    else { $script:failures++; Write-Output ("FAIL  {0}" -f $name); if ($detail) { Write-Output ("      {0}" -f $detail) } }
}
function Write-Text([string]$path, [string]$text) {
    $dir = Split-Path -Parent $path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($path, $text, $utf8)
}
function Get-Lines([string]$Path) { if (Test-Path -LiteralPath $Path) { return @([IO.File]::ReadAllLines($Path)) }; return @() }
function JEsc([string]$s) { return $s.Replace('\', '\\').Replace('"', '\"') }
function t([string]$Clock) { return "2026-11-20T$($Clock)Z" }

# Runs chats.ps1 as its own process: @{ Out = <stdout lines>; Err = <stderr lines>; Code; Ms }.
function Invoke-Chats([string[]]$ChatsArgs) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$chats`" " + ($ChatsArgs -join ' ')
    $psi.UseShellExecute = $false
    $psi.WorkingDirectory = (Get-Location).ProviderPath
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $utf8
    $psi.StandardErrorEncoding = $utf8
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = [Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    $out = $p.StandardOutput.ReadToEnd()
    $p.WaitForExit()
    $err = $errTask.Result
    $split = { param($s) if ($s -eq '') { return , @() }; return , @($s.TrimEnd("`n").Split("`n") | ForEach-Object { $_.TrimEnd("`r") }) }
    return @{ Out = (& $split $out); Err = (& $split $err); Code = $p.ExitCode; Ms = $sw.ElapsedMilliseconds }
}

# --- The fixture: an agent-menu folder with agents.yaml and records, a session store, three
# Warp instances (W0 older, W1 closed last, W2 running now), and this script's own ancestry.
$menuDir = Join-Path $WorkDir 'menu'
$openChats = Join-Path $menuDir 'open-chats'
$env:AGENT_MENU_DIR = $menuDir
$env:WARP_TAB_CONFIGS_DIR = Join-Path $WorkDir 'tab_configs'
$env:CLAUDE_CONFIG_DIR = Join-Path $WorkDir 'claude'
$store = Join-Path $env:CLAUDE_CONFIG_DIR 'projects'
$altStore = Join-Path $WorkDir 'alt-store'
$probe = Join-Path $WorkDir 'probe.ps1'; $probeLog = Join-Path $WorkDir 'probe.log'
$opener = Join-Path $WorkDir 'opener.ps1'; $linkLog = Join-Path $WorkDir 'links.log'
$anc = Join-Path $WorkDir 'ancestry.tsv'
$snapFile = Join-Path $WorkDir 'snapshot.tsv'
New-Item -ItemType Directory -Force -Path $openChats, $env:WARP_TAB_CONFIGS_DIR | Out-Null
# The probe stands in for the agent: it records its folder, the two markers and its arguments.
Write-Text $probe @'
$log = $args[0]
$rest = @(); if ($args.Count -gt 1) { $rest = $args[1..($args.Count - 1)] }
[IO.File]::AppendAllText($log, ((Get-Location).ProviderPath + '|' + [string]$env:AGENT_MENU_ENTRY + '|' + [string]$env:AGENT_MENU_MODE + '|' + ($rest -join ' ')) + "`n")
'@
# The stub link opener: the link, whether its config exists, any CLAUDE* or ANTHROPIC* variable
# it can see, and one other variable that must get through.
Write-Text $opener @'
$link = $args[0]
$cfg = Join-Path $env:WARP_TAB_CONFIGS_DIR (($link -replace '^warp://tab_config/', '') + '.toml')
$leak = @(Get-ChildItem Env: | Where-Object { $_.Name -match '^(CLAUDE|ANTHROPIC)' } | ForEach-Object { $_.Name }) -join ','
[IO.File]::AppendAllText($env:CHATS_TEST_LINK_LOG, ($link + '|' + [IO.File]::Exists($cfg) + '|' + $leak + '|' + [string]$env:CHATS_TEST_KEEP) + "`n")
'@
$env:AGENT_MENU_OPEN_LINK = $opener
$env:CHATS_TEST_LINK_LOG = $linkLog
$env:CHATS_TEST_KEEP = 'kept'
$env:AGENT_MENU_ANCESTRY = $anc
$env:AGENT_MENU_PROCESS_SNAPSHOT = $snapFile

$W0 = @{ Pid = 900; Start = (t '06:00:00.125') }
$W1 = @{ Pid = 1000; Start = (t '08:00:00.250') }
$W2 = @{ Pid = 2000; Start = (t '10:00:00.500') }
# This script's parents upward: the agent's shell, this chat's process (7105), the tab shell,
# Warp (or none), the desktop.
function Set-Ancestry($Warp) {
    $lines = @(("8100`tbash.exe`t" + (t '10:30:00.000')), ("7105`tclaude.exe`t" + (t '10:20:00.000')), ("8000`tpowershell.exe`t" + (t '10:19:00.000')))
    if ($null -ne $Warp) { $lines += "$($Warp.Pid)`twarp.exe`t$($Warp.Start)" }
    $lines += "8001`texplorer.exe`t" + (t '05:00:00.000')
    Write-Text $anc (($lines -join "`n") + "`n")
}
# The live processes besides the ancestry: c-open's chat (its record has whole seconds),
# d-alive's chat (in another Warp), s-new's chat (started as a resume of s-old, then /clear),
# and a later process that got d-gone's pid back. Then chats reopened after the restart whose
# records were not updated, found by their command lines (r-claude, r-codex, r-short), and two
# command lines that resume nothing listed: a longer id that starts with d-a, and k-codex's id
# before `resume`.
Write-Text $snapFile ((@(
    ("7101`t8002`t" + (t '10:05:00.400')),
    ("7102`t8003`t" + (t '08:30:00.000')),
    ("7106`t8004`t" + (t '10:12:00.000') + "`tclaude.exe --resume s-old"),
    ("7107`t8005`t" + (t '11:00:00.000')),
    ("7110`t8006`t" + (t '10:40:00.000') + "`t`"C:\Program Files\Claude\claude.exe`" --resume r-claude"),
    ("7111`t8007`t" + (t '10:40:01.500') + "`tcodex.exe resume --yolo `"r-codex`""),
    ("7112`t8008`t" + (t '10:40:03.000') + "`tclaude.exe -r r-short"),
    ("7113`t8009`t" + (t '10:41:00.000') + "`tclaude.exe --resume d-a-copy"),
    ("7114`t8010`t" + (t '10:42:00.000') + "`tcodex.exe k-codex resume --last")
) -join "`n") + "`n")

$recKeys = 'version', 'session_id', 'harness', 'folder', 'entry', 'mode', 'first_start', 'last_start', 'last_start_source',
    'chat_pid', 'chat_start', 'warp_pid', 'warp_start', 'end', 'end_reason'
$script:recPid = 6000
function Write-Rec([string]$Dir, [string]$Id, [string]$Folder, [string]$First, $Warp, [hashtable]$Set = @{}) {
    $script:recPid++
    $r = [ordered]@{ version = 1; session_id = $Id; harness = 'claude'; folder = $Folder; entry = 'claude'; mode = $null
        first_start = $First; last_start = $First; last_start_source = 'startup'; chat_pid = $script:recPid; chat_start = $First
        warp_pid = $Warp.Pid; warp_start = $Warp.Start; end = $null; end_reason = $null }
    foreach ($k in $Set.Keys) { $r[$k] = $Set[$k] }
    if ($null -ne $r['end'] -and $null -eq $r['end_reason']) { $r['end_reason'] = 'other' }
    $lines = for ($i = 0; $i -lt $recKeys.Count; $i++) {
        $v = $r[$recKeys[$i]]
        $j = if ($null -eq $v) { 'null' } elseif ($v -is [int] -or $v -is [long]) { [string]$v } else { '"' + (JEsc ([string]$v)) + '"' }
        '  "{0}": {1}{2}' -f $recKeys[$i], $j, $(if ($i -lt $recKeys.Count - 1) { ',' } else { '' })
    }
    Write-Text (Join-Path $Dir "$Id.json") ("{`n" + ($lines -join "`n") + "`n}`n")
}
# One transcript in a session store: the first user message, then an optional tail line.
function Write-Transcript([string]$Store, [string]$Folder, [string]$Id, [string]$FirstMessage, [string]$Tail = '') {
    $enc = $Folder -replace '[^A-Za-z0-9]', '-'
    $lines = @('{"parentUuid":null,"type":"user","message":{"role":"user","content":"' + (JEsc $FirstMessage) + '"},"cwd":"' + (JEsc $Folder) + '","sessionId":"' + $Id + '"}',
        '{"parentUuid":"u1","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"ok"}]},"cwd":"' + (JEsc $Folder) + '","sessionId":"' + $Id + '"}')
    if ($Tail) { $lines += $Tail }
    Write-Text (Join-Path (Join-Path $Store $enc) "$Id.jsonl") (($lines -join "`n") + "`n")
}
function Get-RecordTexts([string]$Dir) {
    return ((Get-ChildItem -LiteralPath $Dir -Filter '*.json' | Sort-Object Name | ForEach-Object { $_.Name + '=' + [IO.File]::ReadAllText($_.FullName) }) -join '|')
}
function Get-TomlValue([string]$Text, [string]$Key) {
    $m = [regex]::Match($Text, '(?m)^' + $Key + ' = \[?"((?:[^"\\]|\\.)*)"')
    return ([regex]::Replace($m.Groups[1].Value, '\\(["\\])', '$1'))
}
function Clear-Run {
    Remove-Item -LiteralPath $probeLog, $linkLog -ErrorAction SilentlyContinue
    Get-ChildItem -LiteralPath $env:WARP_TAB_CONFIGS_DIR -Filter 'agent-menu-reopen-*' | Remove-Item -Force
    Get-ChildItem -LiteralPath $env:WARP_TAB_CONFIGS_DIR -Filter 'chats-open*' | Remove-Item -Force
}

$work = Join-Path $WorkDir 'work'
$fa = Join-Path $work 'a folder'; $fb = Join-Path $work "it's b"; $fc = Join-Path $work 'c'; $fo = Join-Path $work 'open'
$fg = Join-Path $work 'gone'
# Folders with no chat in them, for open: a project by name, and one by its path.
$fn = Join-Path $work 'fresh'; $fq = Join-Path $work "it's new"
New-Item -ItemType Directory -Force -Path $fa, $fb, $fc, $fo, $fn, $fq | Out-Null
Write-Text (Join-Path $menuDir 'agents.yaml') (@(
    "projects_root: $work",
    "claude:", "  args: --fixture-flag", "  new: claude {args}", "  resume: & '$probe' '$probeLog' claude {args} --resume",
    "claude-alt:", "  new: alt-launcher", "  resume: & '$probe' '$probeLog' alt-launcher --resume",
    "  mode: default", "  mode: alt.example/v1", "  alt.example/v1.resume: & '$probe' '$probeLog' alt-mode-launcher {args} --resume",
    "  alt.example/v1.new: alt-mode-launcher {args}",
    "  alt.example/v1.sessions: $altStore",
    "codex:", "  resume: & '$probe' '$probeLog' codex resume {args}"
) -join "`n")
Write-Text (Join-Path $menuDir 'restore-state.txt') "1000`t$($W1.Start)`n"

# The Warp that closed last (W1): a quit ended d-a and d-b together; x-closed was closed with its
# X before; d-alive and d-gone have no end (their end hooks failed). d-alive's process still runs
# (in another Warp); d-gone's pid belongs to a later process, and its folder is gone. Codex
# records are judged apart from the quit: k-codex has no end, so it is due; k-exited ended inside
# Codex (for example with /exit), so it stays closed.
Write-Rec $openChats 'd-a' $fa (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec $openChats 'd-b' $fb (t '08:20:00.000') $W1 @{ entry = 'claude-alt'; mode = 'alt.example/v1'; end = (t '09:00:00.100') }
Write-Rec $openChats 'k-codex' $fc (t '08:25:00.000') $W1 @{ harness = 'codex'; entry = 'codex' }
Write-Rec $openChats 'k-exited' $fc (t '08:15:00.000') $W1 @{ harness = 'codex'; entry = 'codex'; end = (t '08:50:00.000') }
Write-Rec $openChats 'x-closed' $fc (t '08:05:00.000') $W1 @{ end = (t '08:40:00.000') }
Write-Rec $openChats 'd-alive' $fa (t '08:30:00.000') $W1 @{ chat_pid = 7102 }
Write-Rec $openChats 'd-gone' $fg (t '08:35:00.000') $W1 @{ chat_pid = 7107 }
# Chats the quit cut that are running again: reopened, but their records still show the old
# process (r-claude and r-short ended with the quit; r-codex has no end).
Write-Rec $openChats 'r-claude' $fa (t '08:40:00.000') $W1 @{ end = (t '09:00:00.080') }
Write-Rec $openChats 'r-short' $fb (t '08:42:00.000') $W1 @{ end = (t '09:00:00.090') }
Write-Rec $openChats 'r-codex' $fc (t '08:45:00.000') $W1 @{ harness = 'codex'; entry = 'codex' }
# The running Warp (W2): c-open in another tab (whole-second start), c-self is the chat this
# script runs under (in the ancestry, not in the snapshot), c-ended closed in this Warp, and one
# tab that ran s-old then s-new after a /clear.
Write-Rec $openChats 'c-open' $fo (t '10:05:00.000') $W2 @{ chat_pid = 7101 }
Write-Rec $openChats 'c-self' $fo (t '10:20:00.000') $W2 @{ chat_pid = 7105 }
Write-Rec $openChats 'c-ended' $fo (t '10:10:00.000') $W2 @{ end = (t '10:15:00.000') }
Write-Rec $openChats 's-old' $fa (t '10:12:00.000') $W2 @{ chat_pid = 7106 }
Write-Rec $openChats 's-new' $fa (t '10:12:00.000') $W2 @{ chat_pid = 7106; chat_start = (t '10:12:00.000'); last_start = (t '10:25:00.000') }
Write-Transcript $store $fo 'c-open' 'first message of c-open' '{"type":"ai-title","aiTitle":"Fix the login redirect"}'
Write-Transcript $store $fo 'c-self' 'first message of c-self' '{"type":"last-prompt","lastPrompt":"Build the chats skill","sessionId":"c-self"}'
Write-Transcript $store $fa 's-new' 'first message of s-new' '{"type":"ai-title","aiTitle":"Second session in one tab"}'
Write-Transcript $store $fa 'd-a' "Draft the release notes"
Write-Transcript $altStore $fb 'd-b' 'On the other account'
Write-Transcript $store $fc 'x-closed' 'A chat closed with its X'
Write-Transcript $store $fa 'r-claude' 'Resumed after the restart'
Write-Transcript $store $fb 'r-short' 'Resumed with the short flag'

# --- 1. list
Set-Ancestry $W2
$r = Invoke-Chats @('list')
$want = @(
    "open`tclaude`td-alive`t$fa`t(no transcript)",
    "open`tclaude`tr-claude`t$fa`t(record not updated) Resumed after the restart",
    "open`tclaude`tr-short`t$fb`t(record not updated) Resumed with the short flag",
    "open`tcodex`tr-codex`t$fc`t(record not updated) (no title)",
    "open`tclaude`tc-open`t$fo`tFix the login redirect",
    "open`tclaude`ts-new`t$fa`tSecond session in one tab",
    "open`tclaude`tc-self`t$fo`t(this chat) Build the chats skill",
    "due`tclaude`td-a`t$fa`tDraft the release notes",
    "due`tclaude`td-b`t$fb`tOn the other account",
    "due`tcodex`tk-codex`t$fc`t(no title)",
    "due`tclaude`td-gone`t$fg`t(no transcript)"
)
# d-b's title comes from its entry's mode's own session store.
Report "list-open-and-due" ((($r.Out -join "`n") -ceq ($want -join "`n")) -and $r.Code -eq 0 -and $r.Err.Count -eq 0) (($r.Out + $r.Err) -join ' | ')
Report "list-skips-closed-superseded-ended" (-not (($r.Out -join "`n") -match 'x-closed|k-exited|s-old|c-ended')) ""
# The chats found by their command lines are open, not due; s-old (its tab moved on to s-new)
# and the longer id stay out.
Report "list-resumed-by-command-line" ((@($r.Out | Where-Object { $_ -match '^open\t\S+\tr-' }).Count -eq 3) -and (@($r.Out | Where-Object { $_ -match '^due\t\S+\tr-|\ts-old\t|d-a-copy' }).Count -eq 0)) ""
$before = Get-RecordTexts $openChats
Report "list-changes-nothing" (($before -ceq (Get-RecordTexts $openChats)) -and (@(Get-ChildItem -LiteralPath $env:WARP_TAB_CONFIGS_DIR).Count -eq 0)) ""

# Outside a Warp tab nothing is due; open chats are still listed.
Set-Ancestry $null
$r = Invoke-Chats @('list')
Report "list-outside-warp" ((($r.Out -join "`n") -ceq ($want[0..6] -join "`n")) -and $r.Code -eq 0 -and (($r.Err -join ' ') -match 'not running in a Warp tab')) (($r.Out + $r.Err) -join ' | ')
Set-Ancestry $W2

# Run from inside a reopened chat whose record was not updated: it is this chat.
Write-Text $anc ((@(("8100`tbash.exe`t" + (t '10:45:00.000')), ("7110`tclaude.exe`t" + (t '10:40:00.000')),
    ("8006`tpowershell.exe`t" + (t '10:39:00.000')), "$($W2.Pid)`twarp.exe`t$($W2.Start)", ("8001`texplorer.exe`t" + (t '05:00:00.000'))) -join "`n") + "`n")
$r = Invoke-Chats @('list')
Report "list-resumed-this-chat" (@($r.Out | Where-Object { $_ -ceq "open`tclaude`tr-claude`t$fa`t(this chat) (record not updated) Resumed after the restart" }).Count -eq 1) ($r.Out -join ' | ')
Set-Ancestry $W2

# The first restore's limit: with no restore-state.txt only the Warp that closed last has due
# chats; once a restore has run, older ones count too.
$lw = Join-Path $WorkDir 'latest'
$env:AGENT_MENU_DIR = $lw
Write-Rec (Join-Path $lw 'open-chats') 'o-1' $fa (t '06:10:00.000') $W0 @{ end = (t '07:00:00.000') }
Write-Rec (Join-Path $lw 'open-chats') 'p-1' $fb (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
$r = Invoke-Chats @('list')
Report "list-first-restore-latest-only" (($r.Out -join '|') -ceq "due`tclaude`tp-1`t$fb`t(no transcript)") ($r.Out -join ' | ')
Write-Text (Join-Path $lw 'restore-state.txt') "1000`t$($W1.Start)`n"
$r = Invoke-Chats @('list')
Report "list-after-a-restore-all-due" (($r.Out -join '|') -ceq "due`tclaude`to-1`t$fa`t(no transcript)|due`tclaude`tp-1`t$fb`t(no transcript)") ($r.Out -join ' | ')
# No record at all: nothing listed, a note, exit 0.
$env:AGENT_MENU_DIR = Join-Path $WorkDir 'empty'
$r = Invoke-Chats @('list')
Report "list-no-record" (($r.Out.Count -eq 0) -and $r.Code -eq 0 -and (($r.Err -join ' ') -match 'no open-chat record yet') -and (($r.Err -join ' ') -match 'no open or due chats')) (($r.Out + $r.Err) -join ' | ')
$env:AGENT_MENU_DIR = $menuDir

# --- 2. restore --dry-run: the plan, and nothing changes.
$q = { param($s) "'" + $s.Replace("'", "''") + "'" }
$lineA = "& '$probe' '$probeLog' claude --fixture-flag --resume d-a"
$lineB = "& '$probe' '$probeLog' alt-mode-launcher --resume d-b"
$lineK = "& '$probe' '$probeLog' codex resume k-codex"
Clear-Run
$before = Get-RecordTexts $openChats
$r = Invoke-Chats @('restore', '--dry-run')
$want = @("chats: not reopening chat d-alive: it is open now",
    "chats: not reopening chat r-claude: it is open now",
    "chats: not reopening chat r-short: it is open now",
    "chats: not reopening chat r-codex: it is open now",
    "chats: not reopening chat d-gone: its folder $fg no longer exists",
    "chats: would reopen chat d-a in a new tab, in ${fa}: $lineA",
    "chats: would reopen chat d-b in a new tab, in ${fb}: $lineB",
    "chats: would reopen chat k-codex in a new tab, in ${fc}: $lineK")
Report "restore-dry-run-plan" ((($r.Out -join "`n") -ceq ($want -join "`n")) -and $r.Code -eq 0) (($r.Out + $r.Err) -join ' | ')
Report "restore-dry-run-changes-nothing" (($before -ceq (Get-RecordTexts $openChats)) -and ((Get-Lines $linkLog).Count -eq 0) -and (@(Get-ChildItem -LiteralPath $env:WARP_TAB_CONFIGS_DIR).Count -eq 0)) ""

# --- 3. restore: every due chat that is not open, in new tabs, in the order first opened.
Clear-Run
$savedRecs = @{}
foreach ($f in Get-ChildItem -LiteralPath $openChats -Filter '*.json') { $savedRecs[$f.Name] = [IO.File]::ReadAllText($f.FullName) }
$env:CLAUDE_CODE_CHILD_SESSION = '1'; $env:ANTHROPIC_FIXTURE_VALUE = 'x'
$r = Invoke-Chats @('restore')
Remove-Item Env:\CLAUDE_CODE_CHILD_SESSION, Env:\ANTHROPIC_FIXTURE_VALUE
$want = @("chats: not reopening chat d-alive: it is open now",
    "chats: not reopening chat r-claude: it is open now",
    "chats: not reopening chat r-short: it is open now",
    "chats: not reopening chat r-codex: it is open now",
    "chats: not reopening chat d-gone: its folder $fg no longer exists",
    "chats: reopened chat d-a in a new tab, in $fa",
    "chats: reopened chat d-b in a new tab, in $fb",
    "chats: reopened chat k-codex in a new tab, in $fc")
Report "restore-report" ((($r.Out -join "`n") -ceq ($want -join "`n")) -and $r.Code -eq 0 -and $r.Err.Count -eq 0) (($r.Out + $r.Err) -join ' | ')
$links = Get-Lines $linkLog
Report "restore-links-in-order-stripped" (($links -join "`n") -ceq (@('d-a', 'd-b', 'k-codex' | ForEach-Object { "warp://tab_config/agent-menu-reopen-$_|True||kept" }) -join "`n")) ($links -join ' | ')
Report "restore-links-1.5s-apart" ($r.Ms -ge 2900) "$($r.Ms) ms"
# Each chat reopened is stamped with this Warp (W2), last started now by `reopen`, its end
# cleared, as the menu's restore does; nothing is pruned and no other record changes.
$stamps = @(foreach ($n in 'd-a', 'd-b', 'k-codex') {
    $j = [IO.File]::ReadAllText((Join-Path $openChats "$n.json")) | ConvertFrom-Json
    "$($n):$($j.warp_pid):$($j.warp_start):$($j.last_start_source):$($null -eq $j.end):$($null -eq $j.end_reason):$($j.last_start -gt $j.first_start)" })
Report "restore-stamps-reopened" (($stamps -join '|') -ceq ((@('d-a', 'd-b', 'k-codex') | ForEach-Object { "$($_):2000:$($W2.Start):reopen:True:True:True" }) -join '|')) ($stamps -join ' | ')
$others = @(foreach ($k in $savedRecs.Keys) { if ($k -in 'd-a.json', 'd-b.json', 'k-codex.json') { continue }; if ([IO.File]::ReadAllText((Join-Path $openChats $k)) -cne $savedRecs[$k]) { $k } })
Report "restore-no-prune-others-unchanged" (($others.Count -eq 0) -and (@(Get-ChildItem -LiteralPath $openChats -Filter '*.json').Count -eq $savedRecs.Count)) ($others -join ',')
# The fixtures as they were, for the cases below.
foreach ($k in $savedRecs.Keys) { Write-Text (Join-Path $openChats $k) $savedRecs[$k] }
Report "restore-no-state-or-lock" (((Get-Lines (Join-Path $menuDir 'restore-state.txt')) -join '') -ceq "1000`t$($W1.Start)" -and (@(Get-ChildItem -LiteralPath $menuDir -Filter 'restore-*.lock').Count -eq 0)) ""
$names = (Get-ChildItem -LiteralPath $env:WARP_TAB_CONFIGS_DIR | ForEach-Object { $_.Name } | Sort-Object) -join ','
Report "restore-tab-configs-written" ($names -ceq 'agent-menu-reopen-d-a.toml,agent-menu-reopen-d-b.toml,agent-menu-reopen-k-codex.toml') $names
$bPath = Join-Path $env:WARP_TAB_CONFIGS_DIR 'agent-menu-reopen-d-b.toml'
$bText = [IO.File]::ReadAllText($bPath)
$bCmd = Get-TomlValue $bText 'commands'
$wantB = "Remove-Item -LiteralPath $(& $q $bPath) -ErrorAction SilentlyContinue; Set-Location -LiteralPath $(& $q $fb) -ErrorAction Stop; " +
    "`$env:AGENT_MENU_ENTRY = 'claude-alt'; `$env:AGENT_MENU_MODE = 'alt.example/v1'; $lineB; " +
    "Remove-Item Env:\AGENT_MENU_ENTRY, Env:\AGENT_MENU_MODE -ErrorAction SilentlyContinue"
Report "restore-config-command" ($bCmd -ceq $wantB) $bCmd
Report "restore-config-fields" (((Get-TomlValue $bText 'name') -ceq "it's b") -and ((Get-TomlValue $bText 'directory') -ceq $fb) -and $bText.StartsWith("# Warp tab config written by the chats skill: it reopens one chat and deletes itself.`n")) $bText
$bytes = [IO.File]::ReadAllBytes($bPath)
Report "restore-config-no-bom" (-not ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB)) ""
# Each config's command, run as a Warp tab runs it, against the probe.
foreach ($n in 'd-a', 'd-b', 'k-codex') {
    $cmd = Get-TomlValue ([IO.File]::ReadAllText((Join-Path $env:WARP_TAB_CONFIGS_DIR "agent-menu-reopen-$n.toml"))) 'commands'
    Push-Location; try { Invoke-Expression $cmd } finally { Pop-Location }
}
$ran = Get-Lines $probeLog
Report "restore-configs-run" (($ran -join "`n") -ceq "$fa|claude||claude --fixture-flag --resume d-a`n$fb|claude-alt|alt.example/v1|alt-mode-launcher --resume d-b`n$fc|codex||codex resume k-codex") ($ran -join ' | ')
Report "restore-configs-gone-after-run" (@(Get-ChildItem -LiteralPath $env:WARP_TAB_CONFIGS_DIR).Count -eq 0) ""

# --- 4. restore <id>: any record, a closed one too; refusals for an open chat, this chat, an
# unknown id, a gone folder.
Clear-Run
$r = Invoke-Chats @('restore', 'x-closed')
Report "restore-id-closed-chat" (($r.Code -eq 0) -and (((Get-Lines $linkLog) -join '|') -ceq 'warp://tab_config/agent-menu-reopen-x-closed|True||kept') -and (($r.Out -join '|') -ceq "chats: reopened chat x-closed in a new tab, in $fc")) (($r.Out + $r.Err + (Get-Lines $linkLog)) -join ' | ')
Clear-Run
$r = Invoke-Chats @('restore', 'c-ended')
Report "restore-id-ended-in-this-warp" (($r.Code -eq 0) -and ((Get-Lines $linkLog).Count -eq 1)) (($r.Out + $r.Err) -join ' | ')
Clear-Run
$r = Invoke-Chats @('restore', 'c-open')
Report "restore-id-refuses-open" (($r.Code -eq 1) -and (($r.Err -join ' ') -match 'not reopening chat c-open: it is open now in another tab') -and ((Get-Lines $linkLog).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')
$r = Invoke-Chats @('restore', 'c-self')
Report "restore-id-refuses-this-chat" (($r.Code -eq 1) -and (($r.Err -join ' ') -match 'it is this chat') -and ((Get-Lines $linkLog).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')
$r = Invoke-Chats @('restore', 'd-alive')
Report "restore-id-refuses-open-elsewhere" (($r.Code -eq 1) -and ((Get-Lines $linkLog).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')
$r = Invoke-Chats @('restore', 'r-codex')
Report "restore-id-refuses-resumed" (($r.Code -eq 1) -and (($r.Err -join ' ') -match 'not reopening chat r-codex: it is open now in another tab') -and ((Get-Lines $linkLog).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')
$r = Invoke-Chats @('restore', 'no-such-chat')
Report "restore-id-unknown" (($r.Code -eq 1) -and (($r.Err -join ' ') -match 'has no chat no-such-chat')) (($r.Out + $r.Err) -join ' | ')
$r = Invoke-Chats @('restore', 'd-gone')
Report "restore-id-folder-gone" (($r.Code -eq 1) -and (($r.Err -join ' ') -match 'no longer exists') -and ((Get-Lines $linkLog).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')
Set-Ancestry $null
$r = Invoke-Chats @('restore')
Report "restore-outside-warp" (($r.Code -eq 1) -and (($r.Err -join ' ') -match 'not running in a Warp tab') -and ((Get-Lines $linkLog).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')
Set-Ancestry $W2

# --- 5. The link check: no Warp holds the single-instance lock, or another Warp runs beside
# this one: restore stops before the first link unless --allow-new-window.
$lock = "Local\chats-test-" + [guid]::NewGuid().ToString('N')
$env:CHATS_WARP_LOCK = $lock
Clear-Run
$r = Invoke-Chats @('restore', 'x-closed')
Report "link-check-no-lock-refuses" (($r.Code -eq 1) -and (($r.Err -join ' ') -match 'single-instance lock') -and (($r.Err -join ' ') -match 'allow-new-window') -and ((Get-Lines $linkLog).Count -eq 0) -and (@(Get-ChildItem -LiteralPath $env:WARP_TAB_CONFIGS_DIR).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')
$r = Invoke-Chats @('restore', 'x-closed', '--dry-run')
Report "link-check-dry-run-says-so" (($r.Code -eq 0) -and (($r.Out -join ' ') -match 'would stop before opening any: no running Warp holds') -and ((Get-Lines $linkLog).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')
$r = Invoke-Chats @('restore', 'x-closed', '--allow-new-window')
Report "link-check-allow-new-window" (($r.Code -eq 0) -and ((Get-Lines $linkLog).Count -eq 1)) (($r.Out + $r.Err) -join ' | ')
Clear-Run
$mx = New-Object Threading.Mutex($false, $lock)
try { $r = Invoke-Chats @('restore', 'x-closed') } finally { $mx.Dispose() }
Report "link-check-lock-held-opens" (($r.Code -eq 0) -and ((Get-Lines $linkLog).Count -eq 1)) (($r.Out + $r.Err) -join ' | ')
Remove-Item Env:\CHATS_WARP_LOCK
$procs = Join-Path $WorkDir 'warps.tsv'
$env:CHATS_WARP_PROCESSES = $procs
# This Warp, its crash-recovery child, and another channel's program: no other Warp.
Write-Text $procs "2000`twarp.exe`t8001`n2001`twarp.exe`t2000`n3001`tWarpPreview.exe`t8001`n"
Clear-Run
$r = Invoke-Chats @('restore', 'x-closed')
Report "link-check-own-helpers-fine" (($r.Code -eq 0) -and ((Get-Lines $linkLog).Count -eq 1)) (($r.Out + $r.Err) -join ' | ')
# A second warp.exe that is not a child of this one: a link may reach its window instead.
Write-Text $procs "2000`twarp.exe`t8001`n2001`twarp.exe`t2000`n3000`tWARP.EXE`t8100`n3002`twarp.exe`t3000`n"
Clear-Run
$r = Invoke-Chats @('restore', 'x-closed')
Report "link-check-second-warp-refuses" (($r.Code -eq 1) -and (($r.Err -join ' ') -match 'another Warp \(process 3000\) runs beside this one \(process 2000\)') -and ((Get-Lines $linkLog).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')
Remove-Item Env:\CHATS_WARP_PROCESSES

# --- 6. Nothing due, and the command line.
$nd = Join-Path $WorkDir 'nothing-due'
$env:AGENT_MENU_DIR = $nd
Write-Text (Join-Path $nd 'restore-state.txt') "1000`t$($W1.Start)`n"
Write-Rec (Join-Path $nd 'open-chats') 'n-running' $fa (t '10:05:00.000') $W2
Clear-Run
$r = Invoke-Chats @('restore')
Report "restore-nothing-due" (($r.Code -eq 0) -and (($r.Out -join '|') -ceq 'chats: no chats are due back') -and ((Get-Lines $linkLog).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')
$env:AGENT_MENU_DIR = $menuDir
$r = Invoke-Chats @('help')
Report "cli-help" (($r.Code -eq 0) -and ($r.Out.Count -eq 4) -and ($r.Out[0] -ceq 'usage: chats.ps1 list')) ($r.Out -join ' | ')
$r = Invoke-Chats @()
Report "cli-no-command" (($r.Code -eq 2) -and ($r.Err[0] -ceq 'usage: chats.ps1 list')) ($r.Err -join ' | ')
$r = Invoke-Chats @('frobnicate')
Report "cli-unknown-command" (($r.Code -eq 2) -and ($r.Err[0] -ceq "chats: unknown command 'frobnicate'")) ($r.Err -join ' | ')
$r = Invoke-Chats @('list', 'extra')
Report "cli-list-no-arguments" ($r.Code -eq 2) ($r.Err -join ' | ')
$r = Invoke-Chats @('restore', 'a-1', 'b-2')
Report "cli-restore-one-id" ($r.Code -eq 2) ($r.Err -join ' | ')
$r = Invoke-Chats @('restore', '--bogus')
Report "cli-restore-unknown-option" (($r.Code -eq 2) -and ($r.Err[0] -ceq 'chats: unknown option --bogus')) ($r.Err -join ' | ')
$r = Invoke-Chats @('restore', '..\x')
Report "cli-restore-bad-id" (($r.Code -eq 2) -and ((Get-Lines $linkLog).Count -eq 0)) ($r.Err -join ' | ')
$r = Invoke-Chats @('restore', '-DryRun')
Report "cli-restore-powershell-switch" (($r.Code -eq 0) -and (($r.Out -join ' ') -match 'would reopen chat d-a') -and ((Get-Lines $linkLog).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')
# Called in process from PowerShell, the lines come back as strings.
$inproc = @(& $chats list)
Report "cli-in-process" (($inproc.Count -eq 11) -and ($inproc[4] -ceq "open`tclaude`tc-open`t$fo`tFix the login redirect")) ($inproc -join ' | ')

# --- 7. open: a new chat of the caller's harness, with its entry and mode, in a folder named
# by a path or a project name, through the new-warp-chat launcher. Each tab config written is
# run as a Warp tab runs it, with functions standing in for the CLIs.
function Write-OpenProbe([string]$Name, $Rest) {
    $line = ((Get-Location).ProviderPath + '|' + [string]$env:AGENT_MENU_ENTRY + '|' + [string]$env:AGENT_MENU_MODE + '|' + (@($Name) + @($Rest) -join ' '))
    [IO.File]::AppendAllText($probeLog, $line + "`n")
}
function claude { Write-OpenProbe 'claude' $args }
function codex { Write-OpenProbe 'codex' $args }
function alt-launcher { Write-OpenProbe 'alt-launcher' $args }
function alt-mode-launcher { Write-OpenProbe 'alt-mode-launcher' $args }
function Q([string]$s) { return '"' + $s.Replace('"', '\"') + '"' }
$openCfg = Join-Path $env:WARP_TAB_CONFIGS_DIR 'chats-open.toml'
# Runs the open tab's command (when its config was written) and returns what the probe saw.
function Invoke-OpenTab {
    if (-not (Test-Path -LiteralPath $openCfg)) { return '<no config>' }
    $cmd = Get-TomlValue ([IO.File]::ReadAllText($openCfg)) 'commands'
    Push-Location
    try { Invoke-Expression $cmd } finally { Pop-Location; Remove-Item Env:\AGENT_MENU_ENTRY, Env:\AGENT_MENU_MODE -ErrorAction SilentlyContinue }
    return ((Get-Lines $probeLog) -join ' | ')
}
$openOk = "warp://tab_config/chats-open|True||kept"
Set-Ancestry $W2

# By project name, with a prompt; the caller is c-self, a Claude Code chat with no entry in its
# environment, so the claude block's `new` line runs. Its CLAUDE* variables stay out of the link.
Clear-Run
$env:CLAUDE_CODE_CHILD_SESSION = '1'; $env:ANTHROPIC_FIXTURE_VALUE = 'x'
$r = Invoke-Chats @('open', 'fresh', (Q "it's `$5 & more"))
Remove-Item Env:\CLAUDE_CODE_CHILD_SESSION, Env:\ANTHROPIC_FIXTURE_VALUE
$links = (Get-Lines $linkLog) -join ' | '
Report "open-project-name" (($r.Code -eq 0) -and ($r.Out[-1] -ceq "chats: opened a new claude chat in a new tab, in $fn") -and ($links -ceq $openOk)) (($r.Out + $r.Err + $links) -join ' | ')
Report "open-prompt-and-default-entry" ((Invoke-OpenTab) -ceq "$fn|claude||claude --fixture-flag it's `$5 & more") ((Get-Lines $probeLog) -join ' | ')
Report "open-config-gone-after-run" (-not (Test-Path -LiteralPath $openCfg)) ""
# A project name in another case, and no prompt.
Clear-Run
$r = Invoke-Chats @('open', 'FRESH')
Report "open-project-name-any-case" (($r.Code -eq 0) -and ((Invoke-OpenTab) -ceq "$fn|claude||claude --fixture-flag")) (($r.Out + $r.Err + (Get-Lines $probeLog)) -join ' | ')
# By path: spaces and an apostrophe; and a relative one from the current folder.
Clear-Run
$r = Invoke-Chats @('open', (Q $fq), (Q 'say "hi"'))
$cfgText = if (Test-Path -LiteralPath $openCfg) { Get-TomlValue ([IO.File]::ReadAllText($openCfg)) 'commands' } else { '' }
Report "open-path" (($r.Code -eq 0) -and ($r.Out[-1] -ceq "chats: opened a new claude chat in a new tab, in $fq") -and ($cfgText -clike "*; claude --fixture-flag 'say \`"hi\`"'")) (($r.Out + $r.Err + $cfgText) -join ' | ')
Report "open-path-runs-there" ((Invoke-OpenTab) -like "$fq|claude||claude --fixture-flag say *hi*") ((Get-Lines $probeLog) -join ' | ')
Clear-Run
Push-Location $work
try { $r = Invoke-Chats @('open', (Q ".\it's new")) } finally { Pop-Location }
Report "open-relative-path" (($r.Code -eq 0) -and ($r.Out[-1] -ceq "chats: opened a new claude chat in a new tab, in $fq")) (($r.Out + $r.Err) -join ' | ')
# A folder that does not exist, and a name that is no project.
Clear-Run
$r = Invoke-Chats @('open', (Q (Join-Path $work 'no such folder')))
Report "open-missing-folder" (($r.Code -eq 1) -and (($r.Err -join ' ') -match 'there is no folder') -and ((Get-Lines $linkLog).Count -eq 0) -and -not (Test-Path -LiteralPath $openCfg)) (($r.Out + $r.Err) -join ' | ')
$r = Invoke-Chats @('open', 'fres')
Report "open-unknown-project" (($r.Code -eq 1) -and (($r.Err -join ' ') -match "no project is named 'fres' under the projects root") -and (($r.Err -join ' ') -match 'projects with that in their name: fresh') -and ((Get-Lines $linkLog).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')

# The caller's entry and mode: the entry's `new` line (the mode's own), and the tab records both.
Clear-Run
$env:AGENT_MENU_ENTRY = 'claude-alt'; $env:AGENT_MENU_MODE = 'alt.example/v1'
$r = Invoke-Chats @('open', 'fresh', 'go')
Remove-Item Env:\AGENT_MENU_ENTRY, Env:\AGENT_MENU_MODE
Report "open-entry-and-mode" (($r.Code -eq 0) -and ((Invoke-OpenTab) -ceq "$fn|claude-alt|alt.example/v1|alt-mode-launcher go")) (($r.Out + $r.Err + (Get-Lines $probeLog)) -join ' | ')
Clear-Run
$env:AGENT_MENU_ENTRY = 'claude-alt'
$r = Invoke-Chats @('open', 'fresh')
Remove-Item Env:\AGENT_MENU_ENTRY
Report "open-entry-without-mode" (($r.Code -eq 0) -and ((Invoke-OpenTab) -ceq "$fn|claude-alt||alt-launcher")) (($r.Out + $r.Err + (Get-Lines $probeLog)) -join ' | ')
Clear-Run
$env:AGENT_MENU_ENTRY = 'gone-entry'
$r = Invoke-Chats @('open', 'fresh')
Remove-Item Env:\AGENT_MENU_ENTRY
Report "open-entry-gone-falls-back" (($r.Code -eq 0) -and (($r.Err -join ' ') -match "no 'gone-entry' block") -and ((Invoke-OpenTab) -ceq "$fn|claude||claude --fixture-flag")) (($r.Out + $r.Err + (Get-Lines $probeLog)) -join ' | ')

# The harness of a caller the record does not have: Warp's AI_AGENT, else refused.
$codexAnc = (@(("8100`tbash.exe`t" + (t '10:45:00.000')), ("7990`tcodex.exe`t" + (t '10:44:00.000')),
    ("8020`tpowershell.exe`t" + (t '10:43:00.000')), "$($W2.Pid)`twarp.exe`t$($W2.Start)", ("8001`texplorer.exe`t" + (t '05:00:00.000'))) -join "`n") + "`n"
Write-Text $anc $codexAnc
Clear-Run
$env:AI_AGENT = 'codex'
$r = Invoke-Chats @('open', 'fresh')
Remove-Item Env:\AI_AGENT
Report "open-codex-harness" (($r.Code -eq 0) -and ($r.Out[-1] -ceq "chats: opened a new codex chat in a new tab, in $fn") -and ((Invoke-OpenTab) -ceq "$fn|codex||codex")) (($r.Out + $r.Err + (Get-Lines $probeLog)) -join ' | ')
Clear-Run
$r = Invoke-Chats @('open', 'fresh')
Report "open-harness-unknown" (($r.Code -eq 1) -and (($r.Err -join ' ') -match 'cannot tell whether this runs in Claude Code or Codex') -and ((Get-Lines $linkLog).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')
Set-Ancestry $W2

# A chat already open in the folder: its list line, the --anyway hint, exit 3, nothing opened.
Clear-Run
$r = Invoke-Chats @('open', 'c', 'go')
Report "open-already-open" (($r.Code -eq 3) -and (($r.Out -join '|') -ceq "open`tcodex`tr-codex`t$fc`t(record not updated) (no title)") -and
    (($r.Err -join ' ') -match '--anyway') -and ((Get-Lines $linkLog).Count -eq 0) -and -not (Test-Path -LiteralPath $openCfg)) (($r.Out + $r.Err) -join ' | ')
$r = Invoke-Chats @('open', (Q "$fo/"))
Report "open-already-open-this-chat" (($r.Code -eq 3) -and (($r.Out -join '|') -ceq "open`tclaude`tc-open`t$fo`tFix the login redirect|open`tclaude`tc-self`t$fo`t(this chat) Build the chats skill") -and
    (($r.Err -join ' ') -match '2 chats are open') -and ((Get-Lines $linkLog).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')
$r = Invoke-Chats @('open', 'c', 'go', '--anyway')
Report "open-anyway" (($r.Code -eq 0) -and (((Get-Lines $linkLog) -join '|') -ceq $openOk) -and ((Invoke-OpenTab) -ceq "$fc|claude||claude --fixture-flag go")) (($r.Out + $r.Err + (Get-Lines $probeLog)) -join ' | ')

# The Warp guard: outside a Warp tab, and a link that would not reach this Warp.
Clear-Run
Set-Ancestry $null
$r = Invoke-Chats @('open', 'fresh')
Report "open-outside-warp" (($r.Code -eq 1) -and (($r.Err -join ' ') -match 'not running in a Warp tab') -and ((Get-Lines $linkLog).Count -eq 0)) (($r.Out + $r.Err) -join ' | ')
Set-Ancestry $W2
$env:CHATS_WARP_LOCK = "Local\chats-test-" + [guid]::NewGuid().ToString('N')
$r = Invoke-Chats @('open', 'fresh')
Report "open-link-check-refuses" (($r.Code -eq 1) -and (($r.Err -join ' ') -match 'single-instance lock') -and (($r.Err -join ' ') -match 'allow-new-window') -and
    ((Get-Lines $linkLog).Count -eq 0) -and -not (Test-Path -LiteralPath $openCfg)) (($r.Out + $r.Err) -join ' | ')
$r = Invoke-Chats @('open', 'fresh', '--allow-new-window')
Report "open-link-check-allow-new-window" (($r.Code -eq 0) -and (((Get-Lines $linkLog) -join '|') -ceq $openOk)) (($r.Out + $r.Err) -join ' | ')
Remove-Item Env:\CHATS_WARP_LOCK

# The command line.
Clear-Run
$r = Invoke-Chats @('open')
Report "cli-open-needs-folder" ($r.Code -eq 2) ($r.Err -join ' | ')
$r = Invoke-Chats @('open', 'fresh', 'one', 'two')
Report "cli-open-one-prompt" (($r.Code -eq 2) -and ((Get-Lines $linkLog).Count -eq 0)) ($r.Err -join ' | ')
$r = Invoke-Chats @('open', '--bogus', 'fresh')
Report "cli-open-unknown-option" (($r.Code -eq 2) -and ($r.Err[0] -ceq 'chats: unknown option --bogus')) ($r.Err -join ' | ')
$r = Invoke-Chats @('open', 'fresh', (Q '-v fails'))
Report "cli-open-prompt-with-dash" (($r.Code -eq 0) -and ((Invoke-OpenTab) -ceq "$fn|claude||claude --fixture-flag -v fails")) (($r.Out + $r.Err + (Get-Lines $probeLog)) -join ' | ')
Clear-Run

foreach ($k in $envKeys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
Remove-Item -Recurse -Force -LiteralPath $WorkDir -ErrorAction SilentlyContinue
if ($failures -gt 0) { Write-Output "$failures FAILURE(S)"; exit 1 }
Write-Output "All $total cases passed."
