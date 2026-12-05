<#
.SYNOPSIS
  Tests for what the agent-menu setup changes outside its own folder on Windows: the
  open-chat record's hooks in Claude Code's settings.json and in Codex's hooks.json or
  config.toml, and restore_session = false in Warp's settings.toml (setup.ps1 with
  user-settings.ps1).

.DESCRIPTION
  Every case runs setup, or the editing functions it uses, against a temp folder:
  AGENT_MENU_DIR, CLAUDE_CONFIG_DIR, CODEX_HOME, WARP_SETTINGS_FILE and
  WARP_TAB_CONFIGS_DIR point into it, so no real settings file, tab config or Warp tab is
  touched. Covered: a first run (hooks and the Warp key added, exact text), a second run
  changing nothing (same bytes, no duplicate, no new backup), -Check, the hooks already
  installed by hand
  (slash direction and case ignored), a settings file with other settings and hooks
  (kept byte for byte), one event missing, an earlier setup's SessionStart timeout of 10
  raised to 30 in place, a BOM with CRLF and tabs, a minified file,
  files that are not usable JSON, no Claude Code folder, each Warp case (true, false,
  missing key, no [general], a dotted key, CRLF, a comment, no file, an empty file), and
  Codex: no folder, no hooks.json, a hooks.json with other hooks, a config.toml with
  inline hooks (then the tables go there), each with a second run, hooks there by hand,
  one event there, the hooks in the other file, an event as a plain key, CRLF, the
  ACTION line asking the user to trust the hooks in /hooks, and an earlier setup's
  SessionStart timeout of 10 raised to 30 in hooks.json, in config.toml (CRLF, trust
  tables kept) and in the other file, with an ACTION line asking to trust it again, and
  a higher one (60) left alone.
  Run under Windows PowerShell 5.1: powershell -NoProfile -File test-setup.ps1
#>
[CmdletBinding()]
param(
    [string]$WorkDir = (Join-Path $env:TEMP ("agent-menu-setup-tests-" + [guid]::NewGuid().ToString("N").Substring(0, 8)))
)
$ErrorActionPreference = 'Stop'
$scripts = Join-Path $PSScriptRoot '..\scripts'
$setup = Join-Path $scripts 'setup.ps1'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$saved = @{}
foreach ($k in 'AGENT_MENU_DIR', 'CLAUDE_CONFIG_DIR', 'CODEX_HOME', 'WARP_SETTINGS_FILE', 'WARP_TAB_CONFIGS_DIR', 'AGENT_MENU_REFRESHED') { $saved[$k] = [Environment]::GetEnvironmentVariable($k) }
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
. (Join-Path $scripts 'user-settings.ps1')

$failures = 0
$total = 0
function Report([string]$name, [bool]$ok, [string]$detail) {
    $script:total++
    if ($ok) { Write-Output ("PASS  {0}" -f $name) }
    else { $script:failures++; Write-Output ("FAIL  {0}" -f $name); if ($detail) { Write-Output ("      {0}" -f $detail) } }
}
function Write-Text([string]$path, [string]$text) { [System.IO.File]::WriteAllText($path, $text, $utf8) }
function Read-Bytes([string]$path) { if (Test-Path -LiteralPath $path) { return [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($path)) } return '<none>' }
function Read-Text([string]$path) { return [System.IO.File]::ReadAllText($path, $utf8) }
# Here-strings take this file's line ends; the fixtures are LF.
function LF([string]$s) { return ($s -replace "`r`n", "`n") }

# Use-Case: a fresh temp folder for one case, with the four overrides pointing into it and
# Claude Code's folder and Warp's settings folder present (empty).
function Use-Case([string]$Name) {
    $d = Join-Path $WorkDir $Name
    $env:AGENT_MENU_DIR = Join-Path $d 'menu'
    $env:CLAUDE_CONFIG_DIR = Join-Path $d 'claude'
    $env:CODEX_HOME = Join-Path $d 'codex'
    $env:WARP_SETTINGS_FILE = Join-Path $d 'warp\settings.toml'
    $env:WARP_TAB_CONFIGS_DIR = Join-Path $d 'tab_configs'
    New-Item -ItemType Directory -Force -Path $env:CLAUDE_CONFIG_DIR, (Split-Path -Parent $env:WARP_SETTINGS_FILE) | Out-Null
    $script:json = Join-Path $env:CLAUDE_CONFIG_DIR 'settings.json'
    $script:toml = $env:WARP_SETTINGS_FILE
    $script:hookPath = (Join-Path $env:AGENT_MENU_DIR 'restore-record.ps1') -replace '\\', '/'
}
function Invoke-Setup { return ((& $setup 2>&1) -join "`n") }
function Invoke-SetupCheck { return ((& $setup -Check 2>&1) -join "`n") }
function Get-Leftovers { return @(Get-ChildItem -LiteralPath $env:CLAUDE_CONFIG_DIR, (Split-Path -Parent $toml) -Filter '*-agent-menu*' | Where-Object { $_.Name -notlike '*.bak-agent-menu' }) }

$warpBase = LF @'
[appearance]
theme = "fixture"

[general]
default_session_mode = "tab_config"
default_tab_config_path = 'C:\fixture\claude.toml'

[terminal.input]
honor_ps1 = true
'@
$warpAfter = LF @'
[appearance]
theme = "fixture"

[general]
default_session_mode = "tab_config"
default_tab_config_path = 'C:\fixture\claude.toml'
restore_session = false

[terminal.input]
honor_ps1 = true
'@

# The two groups setup writes into a file that has no hooks, at two spaces per level.
$freshJson = LF @'
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "powershell.exe",
            "args": [
              "-NoProfile",
              "-NonInteractive",
              "-ExecutionPolicy",
              "Bypass",
              "-File",
              "{path}",
              "claude"
            ],
            "timeout": 30
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "powershell.exe",
            "args": [
              "-NoProfile",
              "-NonInteractive",
              "-ExecutionPolicy",
              "Bypass",
              "-File",
              "{path}",
              "claude"
            ],
            "timeout": 5
          }
        ]
      }
    ]
  }
}

'@

# --- 1. A first run on a machine with neither, then a second run.
Use-Case 'fresh'
Write-Text $toml $warpBase
$msg = Invoke-SetupCheck
Report "check-changes-nothing" ((-not (Test-Path $json)) -and ((Read-Text $toml) -ceq $warpBase) -and ($msg -like '*check only*')) $msg
Report "check-reports" (($msg -like "*would add the open-chat record's Claude Code hooks (SessionStart, SessionEnd) to $json*") -and ($msg -like "*would turn off Warp's own session restore (restore_session under ``[general``]) in $toml*")) $msg

$msg = Invoke-Setup
$got = if (Test-Path $json) { Read-Text $json } else { '<none>' }
Report "first-run-hooks-exact" ($got -ceq $freshJson.Replace('{path}', $hookPath)) $got
$parsed = $got | ConvertFrom-Json
$start = @($parsed.hooks.SessionStart); $end = @($parsed.hooks.SessionEnd)
Report "first-run-hooks-parse" (($start.Count -eq 1) -and ($end.Count -eq 1) -and ($start[0].hooks[0].args[5] -ceq $hookPath) -and ($start[0].hooks[0].timeout -eq 30) -and ($end[0].hooks[0].timeout -eq 5) -and ($end[0].hooks[0].args[6] -ceq 'claude')) ""
Report "first-run-hook-script-installed" (Test-Path -LiteralPath ($hookPath -replace '/', '\')) $hookPath
Report "first-run-no-backup-of-new-file" (-not (Test-Path "$json.bak-agent-menu")) ""
Report "first-run-warp-off" ((Read-Text $toml) -ceq $warpAfter) (Read-Text $toml)
Report "first-run-warp-backup" ((Test-Path "$toml.bak-agent-menu") -and ((Read-Text "$toml.bak-agent-menu") -ceq $warpBase)) ""
Report "first-run-reports" (($msg -like "*added the open-chat record's Claude Code hooks (SessionStart, SessionEnd) to $json*") -and ($msg -like "*turned off Warp's own session restore*$toml*") -and ($msg -like "*saved the previous $toml as $toml.bak-agent-menu*")) $msg
Report "first-run-no-temp-files" ((Get-Leftovers).Count -eq 0) ((Get-Leftovers) -join ', ')

$jsonBytes = Read-Bytes $json; $tomlBytes = Read-Bytes $toml; $bakBytes = Read-Bytes "$toml.bak-agent-menu"
$jsonTime = (Get-Item $json).LastWriteTimeUtc; $tomlTime = (Get-Item $toml).LastWriteTimeUtc
$msg = Invoke-Setup
Report "rerun-same-bytes" (((Read-Bytes $json) -ceq $jsonBytes) -and ((Read-Bytes $toml) -ceq $tomlBytes)) $msg
Report "rerun-not-rewritten" (((Get-Item $json).LastWriteTimeUtc -eq $jsonTime) -and ((Get-Item $toml).LastWriteTimeUtc -eq $tomlTime)) ""
Report "rerun-backups-kept" (((Read-Bytes "$toml.bak-agent-menu") -ceq $bakBytes) -and (-not (Test-Path "$json.bak-agent-menu"))) ""
Report "rerun-reports" (($msg -like "*the open-chat record's Claude Code hooks (SessionStart, SessionEnd) are already in $json*") -and ($msg -like "*Warp's own session restore (restore_session under ``[general``]) is already off in $toml*") -and ($msg -notlike '*setup: added*') -and ($msg -notlike '*turned off*')) $msg
$count = ([regex]::Matches((Read-Text $json), [regex]::Escape($hookPath))).Count
Report "rerun-no-duplicate" ($count -eq 2) "$count"
$msg = Invoke-SetupCheck
Report "rerun-check-reports-current" (($msg -like '*are already in*') -and ($msg -like '*is already off*') -and ($msg -notlike '*would*')) $msg

# --- 2. The hooks as installed by hand on one machine: forward slashes, exec form, after
# other groups; the same path in another case and with backslashes counts as present.
Use-Case 'by-hand'
Write-Text $toml "[general]`nrestore_session = false`n"
$e = [char]0xE9; $smile = [char]::ConvertFromUtf32(0x1F600)
function Get-HandJson([string]$Path) {
    return (LF @'
{
  "env": {
    "GREETING": "h{e}llo {smile} \u00e9 \"q\" \\ x"
  },
  "permissions": {
    "allow": [
      "Bash(git status:*)"
    ]
  },
  "hooks": {
    "SessionStart": [
      {
        "matcher": "startup",
        "hooks": [
          {
            "type": "command",
            "command": "echo start"
          }
        ]
      },
      {"hooks":[{"type":"command","command":"powershell.exe","args":["-NoProfile","-NonInteractive","-ExecutionPolicy","Bypass","-File","{path}","claude"],"timeout":30}]}
    ],
    "SessionEnd": [
      {"hooks":[{"type":"command","command":"powershell.exe","args":["-NoProfile","-NonInteractive","-ExecutionPolicy","Bypass","-File","{path}","claude"],"timeout":5}]}
    ]
  },
  "nested": [[1, 2.50, -3e2], {"a": {"b": [true, false, null]}}]
}
'@).Replace('{e}', $e).Replace('{smile}', $smile).Replace('{path}', $Path)
}
Write-Text $json (Get-HandJson $hookPath)
$before = Read-Bytes $json; $tomlBefore = Read-Bytes $toml
$msg = Invoke-Setup
Report "by-hand-unchanged" (((Read-Bytes $json) -ceq $before) -and (-not (Test-Path "$json.bak-agent-menu"))) $msg
Report "by-hand-reports-present" ($msg -like "*hooks (SessionStart, SessionEnd) are already in*") $msg
Report "warp-already-false-unchanged" (((Read-Bytes $toml) -ceq $tomlBefore) -and (-not (Test-Path "$toml.bak-agent-menu")) -and ($msg -like '*is already off*')) $msg
$other = ($hookPath.ToUpperInvariant() -replace '/', '\\')
Write-Text $json (Get-HandJson $other)
$before = Read-Bytes $json
$msg = Invoke-Setup
Report "by-hand-case-and-slashes-ignored" (((Read-Bytes $json) -ceq $before) -and ($msg -like '*are already in*')) "$other | $msg"

# --- 3. A settings file with other settings and hooks: the groups are appended, the rest
# kept byte for byte, a backup of the original kept, and a second run changes nothing.
Use-Case 'existing'
Write-Text $toml $warpBase
$existing = (LF @'
{
  "$schema": "https://json.schemastore.org/claude-code-settings.json",
  "env": {
    "GREETING": "h{e}llo {smile} \u00e9 \"q\" \\ x"
  },
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "echo pre"
          }
        ]
      }
    ],
    "SessionStart": [
      {
        "matcher": "startup",
        "hooks": [
          {
            "type": "command",
            "command": "echo start",
            "timeout": 3
          }
        ]
      }
    ]
  },
  "nested": [[1, 2.50, -3e2], {"a": {"b": [true, false, null]}}],
  "alwaysThinkingEnabled": true
}
'@).Replace('{e}', $e).Replace('{smile}', $smile)
$expected = (LF @'
{
  "$schema": "https://json.schemastore.org/claude-code-settings.json",
  "env": {
    "GREETING": "h{e}llo {smile} \u00e9 \"q\" \\ x"
  },
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "echo pre"
          }
        ]
      }
    ],
    "SessionStart": [
      {
        "matcher": "startup",
        "hooks": [
          {
            "type": "command",
            "command": "echo start",
            "timeout": 3
          }
        ]
      },
      {
        "hooks": [
          {
            "type": "command",
            "command": "powershell.exe",
            "args": [
              "-NoProfile",
              "-NonInteractive",
              "-ExecutionPolicy",
              "Bypass",
              "-File",
              "{path}",
              "claude"
            ],
            "timeout": 30
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "powershell.exe",
            "args": [
              "-NoProfile",
              "-NonInteractive",
              "-ExecutionPolicy",
              "Bypass",
              "-File",
              "{path}",
              "claude"
            ],
            "timeout": 5
          }
        ]
      }
    ]
  },
  "nested": [[1, 2.50, -3e2], {"a": {"b": [true, false, null]}}],
  "alwaysThinkingEnabled": true
}
'@).Replace('{e}', $e).Replace('{smile}', $smile).Replace('{path}', $hookPath)
Write-Text $json $existing
$msg = Invoke-Setup
$got = Read-Text $json
Report "existing-exact" ($got -ceq $expected) $got
$p = $got | ConvertFrom-Json
Report "existing-parses-and-keeps-values" ((($p.PSObject.Properties | ForEach-Object { $_.Name }) -join ',' -ceq '$schema,env,hooks,nested,alwaysThinkingEnabled') -and ($p.env.GREETING -ceq "h${e}llo $smile $e `"q`" \ x") -and (@($p.hooks.SessionStart).Count -eq 2) -and ($p.hooks.SessionStart[0].matcher -ceq 'startup') -and (@($p.hooks.PreToolUse).Count -eq 1)) ""
Report "existing-backup-is-original" ((Test-Path "$json.bak-agent-menu") -and ((Read-Text "$json.bak-agent-menu") -ceq $existing)) ""
Report "existing-reports-backup" ($msg -like "*saved the previous $json as $json.bak-agent-menu*") $msg
$before = Read-Bytes $json
$msg = Invoke-Setup
Report "existing-rerun-unchanged" (((Read-Bytes $json) -ceq $before) -and ((Read-Text "$json.bak-agent-menu") -ceq $existing)) $msg

# --- 4. One event already there: only the other is added.
Use-Case 'one-missing'
$g10 = Get-RecordHookGroup 'claude' $hookPath 10
$half = (Add-JsonHookGroup '' 'SessionStart' $g10 $hookPath).Text
Write-Text $json $half
$msg = Invoke-Setup
$p = (Read-Text $json) | ConvertFrom-Json
Report "one-missing-adds-the-other" ((@($p.hooks.SessionStart).Count -eq 1) -and (@($p.hooks.SessionEnd).Count -eq 1) -and ($msg -like "*hooks (SessionEnd) to $json (SessionStart was there already)*")) $msg
Report "one-missing-raises-the-old-timeout" (($p.hooks.SessionStart[0].hooks[0].timeout -eq 30) -and ($msg -like "*raised the open-chat record's Claude Code SessionStart hook timeout from 10 to 30 s in $json*")) $msg

# --- 4b. Hooks from an earlier setup, SessionStart at 10 seconds (BOM, CRLF): setup raises
# just that number to 30 and keeps every other byte; another hook's timeout and SessionEnd's
# stay; a second run changes nothing.
Use-Case 'old-timeout'
Write-Text $toml "[general]`nrestore_session = false`n"
$oldText = (LF @'
{
  "hooks": {
    "SessionStart": [
      {
        "matcher": "startup",
        "hooks": [
          { "type": "command", "command": "echo start", "timeout": 10 }
        ]
      },
      {
        "hooks": [
          {
            "type": "command",
            "command": "powershell.exe",
            "args": ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", "{path}", "claude"],
            "timeout": 10
          }
        ]
      }
    ],
    "SessionEnd": [
      {"hooks":[{"type":"command","command":"powershell.exe","args":["-NoProfile","-NonInteractive","-ExecutionPolicy","Bypass","-File","{path}","claude"],"timeout":5}]}
    ]
  },
  "model": "x"
}
'@).Replace('{path}', $hookPath).Replace("`n", "`r`n")
$oldBytes = [byte[]](@(0xEF, 0xBB, 0xBF) + $utf8.GetBytes($oldText))
[System.IO.File]::WriteAllBytes($json, $oldBytes)
$cut = $oldText.LastIndexOf('"timeout": 10')
$newText = $oldText.Substring(0, $cut) + '"timeout": 30' + $oldText.Substring($cut + '"timeout": 10'.Length)
$newBytes = [Convert]::ToBase64String([byte[]](@(0xEF, 0xBB, 0xBF) + $utf8.GetBytes($newText)))
$msg = Invoke-SetupCheck
Report "old-timeout-check-changes-nothing" (((Read-Bytes $json) -ceq [Convert]::ToBase64String($oldBytes)) -and ($msg -like "*would raise the open-chat record's Claude Code SessionStart hook timeout from 10 to 30 s in $json*")) $msg
$msg = Invoke-Setup
Report "old-timeout-raised-in-place" ((Read-Bytes $json) -ceq $newBytes) (Read-Text $json)
Report "old-timeout-backup-is-original" ((Read-Bytes "$json.bak-agent-menu") -ceq [Convert]::ToBase64String($oldBytes)) ""
Report "old-timeout-reports" (($msg -like "*the open-chat record's Claude Code hooks (SessionStart, SessionEnd) are already in $json*") -and ($msg -like "*raised the open-chat record's Claude Code SessionStart hook timeout from 10 to 30 s in $json*") -and ($msg -notlike '*added the open-chat*')) $msg
$before = Read-Bytes $json; $t0 = (Get-Item $json).LastWriteTimeUtc
$msg = Invoke-Setup
Report "old-timeout-rerun-unchanged" (((Read-Bytes $json) -ceq $before) -and ((Get-Item $json).LastWriteTimeUtc -eq $t0) -and ($msg -notlike '*raise*') -and ($msg -like '*are already in*')) $msg
# A timeout at or above 30, or none (the harness's default), is kept; a fraction below is raised.
$hook = '{"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "powershell.exe", "args": ["-File", "' + $hookPath + '", "claude"]{t}}]}]}}'
$r1 = Set-JsonHookTimeout $hook.Replace('{t}', ', "timeout": 45') 'SessionStart' $hookPath '' 30
$r2 = Set-JsonHookTimeout $hook.Replace('{t}', '') 'SessionStart' $hookPath '' 30
$r3 = Set-JsonHookTimeout $hook.Replace('{t}', ', "timeout": 9.5') 'SessionStart' $hookPath '' 30
Report "timeout-high-or-missing-kept" (($r1.Status -eq 'kept') -and ($r1.Text -ceq $hook.Replace('{t}', ', "timeout": 45')) -and ($r2.Status -eq 'kept')) "$($r1.Status) $($r2.Status)"
Report "timeout-fraction-raised" (($r3.Status -eq 'raised') -and ($r3.Text -ceq $hook.Replace('{t}', ', "timeout": 30')) -and ($r3.From -ceq '9.5')) "$($r3.Status) $($r3.Text)"

# --- 5. Files the hooks cannot go into are left alone; the rest of setup still runs.
foreach ($bad in @(@('invalid', '{"a": 1,,}', 'is not valid JSON'), @('array', '[1, 2]', 'is not a JSON object'), @('hooks-array', '{"hooks": []}', 'is not a JSON object'), @('event-object', '{"hooks": {"SessionEnd": {}}}', 'has a hooks entry that is not a list'))) {
    Use-Case "bad-$($bad[0])"
    Write-Text $json $bad[1]
    Write-Text $toml $warpBase
    $msg = Invoke-Setup
    Report "bad-json-$($bad[0])-left-alone" (((Read-Text $json) -ceq $bad[1]) -and (-not (Test-Path "$json.bak-agent-menu")) -and ($msg -like "*WARNING: $json $($bad[2])*") -and ((Read-Text $toml) -ceq $warpAfter)) $msg
}
Use-Case 'not-utf8'
[System.IO.File]::WriteAllBytes($json, [byte[]](0x7B, 0x22, 0x61, 0x22, 0x3A, 0x22, 0xE9, 0x22, 0x7D))
$before = Read-Bytes $json
$msg = Invoke-Setup
Report "not-utf8-left-alone" (((Read-Bytes $json) -ceq $before) -and ($msg -like '*is not UTF-8 text*')) $msg

# --- 6. No Claude Code folder: nothing is created.
Use-Case 'no-claude'
Remove-Item -Recurse -Force $env:CLAUDE_CONFIG_DIR
Write-Text $toml $warpBase
$msg = Invoke-Setup
Report "no-claude-folder-skipped" ((-not (Test-Path $env:CLAUDE_CONFIG_DIR)) -and ($msg -like "*no Claude Code folder at $($env:CLAUDE_CONFIG_DIR)*")) $msg

# --- 7. Warp: no settings file, an empty one, and the line edits.
Use-Case 'no-warp'
$msg = Invoke-Setup
Report "warp-no-file-not-created" ((-not (Test-Path $toml)) -and ($msg -like "*no Warp settings at $toml yet*") -and (Test-Path $json)) $msg
Write-Text $toml ''
$msg = Invoke-Setup
Report "warp-empty-file-left-alone" (((Read-Text $toml) -ceq '') -and ($msg -like '*no Warp settings*')) $msg

$cases = @(
    @('true-to-false', "[general]`nfoo = 1`nrestore_session = true`n`n[x]`n", 'set', "[general]`nfoo = 1`nrestore_session = false`n`n[x]`n"),
    @('comment-kept', "[general]`n  restore_session=true   # mine`n", 'set', "[general]`n  restore_session=false   # mine`n"),
    @('already-false', "[general]`nrestore_session = false # mine`n", 'off', "[general]`nrestore_session = false # mine`n"),
    @('missing-key', "[general]`nfoo = 1`n`n# about x`n[x]`na = 1`n", 'added', "[general]`nfoo = 1`nrestore_session = false`n`n# about x`n[x]`na = 1`n"),
    @('empty-general-last', "[a]`nb = 1`n[general]", 'added', "[a]`nb = 1`n[general]`nrestore_session = false`n"),
    @('no-general', "[x]`na = 1", 'added-table', "[x]`na = 1`n`n[general]`nrestore_session = false`n"),
    @('subtable-only', "[general.sub]`na = 1`n", 'added-table', "[general.sub]`na = 1`n`n[general]`nrestore_session = false`n"),
    @('dotted-root', "general.restore_session = true`n[x]`n", 'set', "general.restore_session = false`n[x]`n"),
    @('other-table-key', "[x]`nrestore_session = true`n[general]`nfoo = 1`n", 'added', "[x]`nrestore_session = true`n[general]`nfoo = 1`nrestore_session = false`n"),
    @('case-sensitive', "[General]`nRestore_Session = true`n", 'added-table', "[General]`nRestore_Session = true`n`n[general]`nrestore_session = false`n"),
    @('array-line-not-a-table', "k = [`n  [1, 2],`n]`n[general]`nfoo = 1", 'added', "k = [`n  [1, 2],`n]`n[general]`nfoo = 1`nrestore_session = false`n"),
    @('crlf', "[general]`r`nfoo = 1`r`n`r`n[x]`r`n", 'added', "[general]`r`nfoo = 1`r`nrestore_session = false`r`n`r`n[x]`r`n")
)
foreach ($c in $cases) {
    $r = Set-WarpRestoreOff $c[1]
    Report "warp-$($c[0])" (($r.Status -ceq $c[2]) -and ($r.Text -ceq $c[3])) ("$($r.Status) | " + ($r.Text -replace "`r", '<CR>' -replace "`n", '<LF>'))
}

# --- 8. File formats: a BOM with CRLF and tab indents, a minified file, an empty object,
# an empty event list.
$g10 = Get-RecordHookGroup 'claude' $hookPath 10
$g5 = Get-RecordHookGroup 'claude' $hookPath 5
$bomFile = Join-Path $WorkDir 'bom.json'
[System.IO.File]::WriteAllBytes($bomFile, [byte[]](@(0xEF, 0xBB, 0xBF) + $utf8.GetBytes("{`r`n`t`"a`": 1`r`n}`r`n")))
$read = Read-SettingsText $bomFile
$r1 = Add-JsonHookGroup $read.Text 'SessionStart' $g10 $hookPath
$r2 = Add-JsonHookGroup $r1.Text 'SessionEnd' $g5 $hookPath
Write-SettingsText $bomFile $r2.Text $read.Bom '' | Out-Null
$bytes = [System.IO.File]::ReadAllBytes($bomFile)
$text = $utf8.GetString($bytes, 3, $bytes.Length - 3)
Report "bom-crlf-tabs-kept" (($bytes[0] -eq 0xEF) -and ($bytes[1] -eq 0xBB) -and ($bytes[2] -eq 0xBF) -and ($text -notmatch "[^`r]`n") -and ($text -notmatch "`r`r") -and ($text.StartsWith("{`r`n`t`"a`": 1,`r`n`t`"hooks`": {`r`n`t`t`"SessionStart`": [`r`n`t`t`t{`r`n`t`t`t`t`"hooks`""))) ($text -replace "`r", '<CR>')
$r3 = Add-JsonHookGroup $text 'SessionStart' $g10 $hookPath
Report "bom-crlf-tabs-parse-and-present" ((($text | ConvertFrom-Json).hooks.SessionEnd[0].hooks[0].timeout -eq 5) -and ($r3.Status -eq 'present')) ""
$r = Add-JsonHookGroup '{"a":1}' 'SessionStart' $g10 $hookPath
$expectMin = '{"a":1,"hooks": {"SessionStart": [{"hooks": [{"type": "command","command": "powershell.exe","args": ["-NoProfile","-NonInteractive","-ExecutionPolicy","Bypass","-File","' + $hookPath + '","claude"],"timeout": 10}]}]}}'
Report "minified-stays-on-one-line" (($r.Text -ceq $expectMin) -and ((($r.Text | ConvertFrom-Json).hooks.SessionStart[0].hooks[0].args[5]) -ceq $hookPath)) $r.Text
$g30 = Get-RecordHookGroup 'claude' $hookPath 30
$r = Add-JsonHookGroup "{}`n" 'SessionStart' $g30 $hookPath
Report "empty-object" ($r.Text -ceq ($freshJson.Replace('{path}', $hookPath) -split "`n    \],`n    `"SessionEnd`"")[0] + "`n    ]`n  }`n}`n") $r.Text
$r = Add-JsonHookGroup "{`n  `"hooks`": {`n    `"SessionStart`": []`n  }`n}`n" 'SessionStart' $g30 $hookPath
Report "empty-event-list" (($r.Status -eq 'added') -and ($r.Text -ceq ($freshJson.Replace('{path}', $hookPath) -split "`n    \],`n    `"SessionEnd`"")[0] + "`n    ]`n  }`n}`n")) $r.Text
$r = Add-JsonHookGroup "{`n  `"hooks`": {`n    `"SessionStart`": [`n      {`"hooks`": [{`"type`": `"command`", `"command`": `"bash '$hookPath' claude`"}]}`n    ]`n  }`n}`n" 'SessionStart' $g10 $hookPath
Report "present-in-a-command-string" ($r.Status -eq 'present') $r.Status

# --- 9. Codex: the hooks go in hooks.json, or in config.toml when that file already
# declares hooks inline; each event once, in either file.
function Use-Codex([string]$Name) {
    Use-Case $Name
    New-Item -ItemType Directory -Force -Path $env:CODEX_HOME | Out-Null
    $script:cjson = Join-Path $env:CODEX_HOME 'hooks.json'
    $script:ctoml = Join-Path $env:CODEX_HOME 'config.toml'
    $script:codexCmd = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (Join-Path $env:AGENT_MENU_DIR 'restore-record.ps1') + '" codex'
    $script:codexCmdJson = $codexCmd.Replace('\', '\\').Replace('"', '\"')
}
$codexAction = "ACTION: in Codex, run /hooks and trust the open-chat record's hooks (SessionStart, SessionEnd); Codex skips a new or changed hook until it is trusted"

Use-Case 'codex-none'
$msg = Invoke-Setup
Report "codex-no-folder-skipped" ((-not (Test-Path $env:CODEX_HOME)) -and ($msg -like "*no Codex folder at $($env:CODEX_HOME); the open-chat record's Codex hooks were not added - run setup again after Codex has started once*") -and ($msg -notlike '*ACTION*')) $msg

# No hooks.json, and a config.toml with trust state but no hook tables: hooks.json is made.
Use-Codex 'codex-fresh'
$stateOnly = LF @'
model = "gpt-fixture"

[hooks.state."hooks.json:session_start[0]:hooks[0]"]
trusted_hash = "sha256:aaaa"
'@
Write-Text $ctoml $stateOnly
$msg = Invoke-SetupCheck
Report "codex-check-changes-nothing" ((-not (Test-Path $cjson)) -and ((Read-Text $ctoml) -ceq $stateOnly)) $msg
Report "codex-check-reports" (($msg -like "*would add the open-chat record's Codex hooks (SessionStart, SessionEnd) to $cjson*") -and ($msg -like '*  Codex runs them only after the user trusts them in /hooks*') -and ($msg -notlike '*ACTION*')) $msg
$codexJsonFresh = LF @'
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "{cmd}",
            "timeout": 30
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "{cmd}",
            "timeout": 3
          }
        ]
      }
    ]
  }
}

'@
$msg = Invoke-Setup
$got = if (Test-Path $cjson) { Read-Text $cjson } else { '<none>' }
Report "codex-hooks-json-created-exact" ($got -ceq $codexJsonFresh.Replace('{cmd}', $codexCmdJson)) $got
$p = $got | ConvertFrom-Json
Report "codex-hooks-json-parses" ((@($p.PSObject.Properties).Count -eq 1) -and ($p.hooks.SessionStart[0].hooks[0].command -ceq $codexCmd) -and ($p.hooks.SessionStart[0].hooks[0].timeout -eq 30) -and ($p.hooks.SessionEnd[0].hooks[0].timeout -eq 3)) ""
Report "codex-config-without-inline-hooks-untouched" (((Read-Text $ctoml) -ceq $stateOnly) -and (-not (Test-Path "$ctoml.bak-agent-menu")) -and (-not (Test-Path "$cjson.bak-agent-menu"))) ""
Report "codex-first-run-reports" (($msg -like "*added the open-chat record's Codex hooks (SessionStart, SessionEnd) to $cjson*") -and ($msg -like "*$codexAction*")) $msg
$before = Read-Bytes $cjson; $t0 = (Get-Item $cjson).LastWriteTimeUtc
$msg = Invoke-Setup
Report "codex-rerun-unchanged" (((Read-Bytes $cjson) -ceq $before) -and ((Get-Item $cjson).LastWriteTimeUtc -eq $t0) -and ($msg -like "*the open-chat record's Codex hooks (SessionStart, SessionEnd) are already in $cjson*") -and ($msg -notlike '*ACTION*')) $msg

# A hooks.json with other hooks: the groups are appended and the rest kept byte for byte.
Use-Codex 'codex-json-others'
$codexOthers = (LF @'
{
  "description": "fixture hooks",
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "echo pre", "timeout": 5 }
        ]
      }
    ],
    "SessionStart": [
      {
        "matcher": "startup|resume",
        "hooks": [
          { "type": "command", "command": "echo start", "statusMessage": "h{e}llo" }
        ]
      }
    ]
  }
}

'@).Replace('{e}', $e)
$codexOthersAfter = (LF @'
{
  "description": "fixture hooks",
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "echo pre", "timeout": 5 }
        ]
      }
    ],
    "SessionStart": [
      {
        "matcher": "startup|resume",
        "hooks": [
          { "type": "command", "command": "echo start", "statusMessage": "h{e}llo" }
        ]
      },
      {
        "hooks": [
          {
            "type": "command",
            "command": "{cmd}",
            "timeout": 30
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "{cmd}",
            "timeout": 3
          }
        ]
      }
    ]
  }
}

'@).Replace('{e}', $e).Replace('{cmd}', $codexCmdJson)
Write-Text $cjson $codexOthers
$msg = Invoke-Setup
Report "codex-json-others-exact" ((Read-Text $cjson) -ceq $codexOthersAfter) (Read-Text $cjson)
Report "codex-json-others-backup" ((Read-Text "$cjson.bak-agent-menu") -ceq $codexOthers) ""
$before = Read-Bytes $cjson
$msg = Invoke-Setup
Report "codex-json-others-rerun-unchanged" (((Read-Bytes $cjson) -ceq $before) -and ($msg -like '*Codex hooks (SessionStart, SessionEnd) are already in*')) $msg

# A config.toml that declares hooks inline: the tables go there, after the hook tables, and
# no hooks.json is made. Trust-state tables (quoted keys with brackets) and other tables
# after the hooks are kept as they are.
$inlineToml = LF @'
model = "gpt-fixture"
approval_policy = "on-request"

[features]
codex_hooks = true

[hooks.state."config.toml:post_tool_use[0]:hooks[0]"]
trusted_hash = "sha256:aaaa"

[hooks.state."config.toml:session_end[0]:hooks[0]"]
trusted_hash = "sha256:bbbb"

[[hooks.PostToolUse]]
matcher = "Bash"

[[hooks.PostToolUse.hooks]]
type = "command"
command = "echo post"
timeout = 30

[[hooks.Stop]]

[[hooks.Stop.hooks]]
type = "command"
command = 'echo stop'

[[hooks.SessionEnd]]

[[hooks.SessionEnd.hooks]]
type = "command"
command = "echo end"
timeout = 2

[mcp_servers.fixture]
command = "fixture-server"
args = ["--x", "[not a table]"]
'@
$inlineTomlAfter = LF @'
model = "gpt-fixture"
approval_policy = "on-request"

[features]
codex_hooks = true

[hooks.state."config.toml:post_tool_use[0]:hooks[0]"]
trusted_hash = "sha256:aaaa"

[hooks.state."config.toml:session_end[0]:hooks[0]"]
trusted_hash = "sha256:bbbb"

[[hooks.PostToolUse]]
matcher = "Bash"

[[hooks.PostToolUse.hooks]]
type = "command"
command = "echo post"
timeout = 30

[[hooks.Stop]]

[[hooks.Stop.hooks]]
type = "command"
command = 'echo stop'

[[hooks.SessionEnd]]

[[hooks.SessionEnd.hooks]]
type = "command"
command = "echo end"
timeout = 2

[[hooks.SessionEnd]]

[[hooks.SessionEnd.hooks]]
type = "command"
command = '{cmd}'
timeout = 3

[[hooks.SessionStart]]

[[hooks.SessionStart.hooks]]
type = "command"
command = '{cmd}'
timeout = 30

[mcp_servers.fixture]
command = "fixture-server"
args = ["--x", "[not a table]"]
'@
Use-Codex 'codex-toml-inline'
Write-Text $ctoml $inlineToml
$msg = Invoke-SetupCheck
Report "codex-toml-check-reports" (($msg -like "*would add the open-chat record's Codex hooks (SessionStart, SessionEnd) to $ctoml*") -and ((Read-Text $ctoml) -ceq $inlineToml)) $msg
$msg = Invoke-Setup
Report "codex-toml-inline-exact" ((Read-Text $ctoml) -ceq $inlineTomlAfter.Replace('{cmd}', $codexCmd)) (Read-Text $ctoml)
Report "codex-toml-no-hooks-json" (-not (Test-Path $cjson)) ""
Report "codex-toml-backup" ((Read-Text "$ctoml.bak-agent-menu") -ceq $inlineToml) ""
Report "codex-toml-reports" (($msg -like "*added the open-chat record's Codex hooks (SessionStart, SessionEnd) to $ctoml*") -and ($msg -like "*saved the previous $ctoml as $ctoml.bak-agent-menu*") -and ($msg -like "*$codexAction*")) $msg
$before = Read-Bytes $ctoml; $t0 = (Get-Item $ctoml).LastWriteTimeUtc
$msg = Invoke-Setup
Report "codex-toml-rerun-unchanged" (((Read-Bytes $ctoml) -ceq $before) -and ((Get-Item $ctoml).LastWriteTimeUtc -eq $t0) -and (-not (Test-Path $cjson)) -and ($msg -like "*Codex hooks (SessionStart, SessionEnd) are already in $ctoml*") -and ($msg -notlike '*ACTION*')) $msg
Report "codex-toml-no-temp-files" (@(Get-ChildItem -LiteralPath $env:CODEX_HOME -Filter '*-agent-menu*' | Where-Object { $_.Name -notlike '*.bak-agent-menu' }).Count -eq 0) ""

# The hooks already there by hand, in other spellings: a basic string with escapes, other
# case, a command_windows key; one event only; in the other file; a form setup cannot extend.
$byHandToml = LF @'
[[hooks.SessionStart]]
[[hooks.SessionStart.hooks]]
type = "command"
command = "powershell.exe -File \"C:\\Fixture\\Agent-Menu\\Restore-Record.ps1\" codex"

[[hooks.SessionEnd]]
[[hooks.SessionEnd.hooks]]
type = "command"
command = "bash '/fixture/restore-record.sh' codex"
command_windows = "powershell.exe -File C:/fixture/restore-record.ps1 codex"
'@
Use-Codex 'codex-toml-by-hand'
Write-Text $ctoml $byHandToml
$msg = Invoke-Setup
Report "codex-toml-by-hand-unchanged" (((Read-Text $ctoml) -ceq $byHandToml) -and (-not (Test-Path $cjson)) -and (-not (Test-Path "$ctoml.bak-agent-menu")) -and ($msg -like "*Codex hooks (SessionStart, SessionEnd) are already in $ctoml*")) $msg

Use-Codex 'codex-toml-one'
$oneToml = LF @'
[[hooks.SessionEnd]]
[[hooks.SessionEnd.hooks]]
type = "command"
command = 'powershell.exe -File "C:\fixture\restore-record.ps1" codex'
'@
Write-Text $ctoml $oneToml
$msg = Invoke-Setup
Report "codex-toml-one-adds-the-other" (((Read-Text $ctoml) -ceq ($oneToml + "`n`n" + (@(Get-RecordHookTomlBlock 'codex' (Join-Path $env:AGENT_MENU_DIR 'restore-record.ps1') 'SessionStart' 30) -join "`n") + "`n")) -and ($msg -like "*Codex hooks (SessionStart) to $ctoml (SessionEnd was there already)*") -and ($msg -like '*trust the open-chat record''s hooks (SessionStart);*')) ((Read-Text $ctoml) + " | " + $msg)

Use-Codex 'codex-other-file'
$stopToml = LF @'
[[hooks.Stop]]
[[hooks.Stop.hooks]]
type = "command"
command = "echo stop"
'@
Write-Text $ctoml $stopToml
Write-Text $cjson $codexJsonFresh.Replace('{cmd}', $codexCmdJson)
$msg = Invoke-Setup
Report "codex-present-in-the-other-file" (((Read-Text $ctoml) -ceq $stopToml) -and ($msg -like "*Codex hooks (SessionStart, SessionEnd) are already in $cjson*")) $msg

Use-Codex 'codex-toml-static'
$staticToml = "[hooks]`nSessionStart = []`n"
Write-Text $ctoml $staticToml
$msg = Invoke-Setup
Report "codex-toml-static-left-alone" (((Read-Text $ctoml) -ceq $staticToml) -and (-not (Test-Path $cjson)) -and ($msg -like "*WARNING: $ctoml declares hooks.SessionStart in a form setup cannot add to; the open-chat record's Codex hooks were not added - fix the file and run setup again*")) $msg

# Line ends and indents: CRLF kept, the hook tables' key indent used, no final line end.
$crlf = "[[hooks.Stop]]`r`n  [[hooks.Stop.hooks]]`r`n  type = `"command`"`r`n  command = `"echo stop`""
$r = Add-TomlHookBlock $crlf 'SessionStart' @('[[hooks.SessionStart]]', '', '[[hooks.SessionStart.hooks]]', 'type = "command"', 'timeout = 10') '' 'restore-record\..* codex$'
Report "codex-toml-crlf-indent" (($r.Status -eq 'added') -and ($r.Text -ceq ($crlf + "`r`n`r`n[[hooks.SessionStart]]`r`n`r`n[[hooks.SessionStart.hooks]]`r`n  type = `"command`"`r`n  timeout = 10`r`n"))) ($r.Text -replace "`r", '<CR>' -replace "`n", '<LF>')

# --- 10. Codex hooks from an earlier setup, SessionStart at 10 seconds: setup writes 30 on a
# fresh install and raises just that number to 30 in whichever file holds the hook, keeping
# every other byte (SessionEnd's 3, another hook's 10, the trust tables); Codex's trust is
# tied to a hash that covers the timeout, so setup asks the user to trust the hook again.
$codexRaise = "ACTION: in Codex, run /hooks and trust the open-chat record's hooks (SessionStart) again; a raised timeout changes a hook's hash, and Codex skips a changed hook until it is trusted"
$codexBlock = "[[hooks.SessionStart.hooks]]`ntype = `"command`"`ncommand = '{cmd}'`ntimeout = 30`n"
Use-Codex 'codex-fresh-30'
$msg = Invoke-Setup
$p = if (Test-Path $cjson) { Read-Text $cjson | ConvertFrom-Json } else { $null }
Report "codex-fresh-json-start-30" (($null -ne $p) -and ($p.hooks.SessionStart[0].hooks[0].timeout -eq 30) -and ($p.hooks.SessionEnd[0].hooks[0].timeout -eq 3)) $msg
Use-Codex 'codex-fresh-toml-30'
Write-Text $ctoml $stopToml
$msg = Invoke-Setup
Report "codex-fresh-toml-start-30" ((Read-Text $ctoml).Contains($codexBlock.Replace('{cmd}', $codexCmd)) -and (Read-Text $ctoml).Contains("command = '$codexCmd'`ntimeout = 3`n")) (Read-Text $ctoml)

$codexJsonOld = LF @'
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          { "type": "command", "command": "echo start", "timeout": 10 }
        ]
      },
      {
        "hooks": [
          {
            "type": "command",
            "command": "{cmd}",
            "timeout": {t}
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "{cmd}",
            "timeout": 3
          }
        ]
      }
    ]
  }
}

'@
Use-Codex 'codex-json-old-timeout'
$oldText = $codexJsonOld.Replace('{cmd}', $codexCmdJson).Replace('{t}', '10')
$newText = $codexJsonOld.Replace('{cmd}', $codexCmdJson).Replace('{t}', '30')
Write-Text $cjson $oldText
$msg = Invoke-SetupCheck
Report "codex-json-old-timeout-check" (((Read-Text $cjson) -ceq $oldText) -and ($msg -like "*would raise the open-chat record's Codex SessionStart hook timeout from 10 to 30 s in $cjson*") -and ($msg -like '*  Codex runs a raised hook only after the user trusts it again in /hooks*') -and ($msg -notlike '*ACTION*')) $msg
$msg = Invoke-Setup
Report "codex-json-old-timeout-raised" ((Read-Text $cjson) -ceq $newText) (Read-Text $cjson)
Report "codex-json-old-timeout-backup" ((Read-Text "$cjson.bak-agent-menu") -ceq $oldText) ""
Report "codex-json-old-timeout-reports" (($msg -like "*the open-chat record's Codex hooks (SessionStart, SessionEnd) are already in $cjson*") -and ($msg -like "*raised the open-chat record's Codex SessionStart hook timeout from 10 to 30 s in $cjson*") -and ($msg -like "*$codexRaise*") -and ($msg -notlike "*added the open-chat record's Codex*")) $msg
$before = Read-Bytes $cjson; $t0 = (Get-Item $cjson).LastWriteTimeUtc
$msg = Invoke-Setup
Report "codex-json-old-timeout-rerun-unchanged" (((Read-Bytes $cjson) -ceq $before) -and ((Get-Item $cjson).LastWriteTimeUtc -eq $t0) -and ($msg -notlike '*raise*') -and ($msg -notlike '*ACTION*')) $msg

$codexTomlOld = LF @'
model = "gpt-fixture"

[hooks.state."config.toml:session_start[1]:hooks[0]"]
trusted_hash = "sha256:cccc"

[[hooks.SessionStart]]
matcher = "startup"

[[hooks.SessionStart.hooks]]
type = "command"
command = "echo start"
timeout = 10

[[hooks.SessionStart]]

[[hooks.SessionStart.hooks]]
type = "command"
command = '{cmd}'
timeout = {t}

[[hooks.SessionEnd]]

[[hooks.SessionEnd.hooks]]
type = "command"
command = '{cmd}'
timeout = 3
'@
Use-Codex 'codex-toml-old-timeout'
$oldText = $codexTomlOld.Replace('{cmd}', $codexCmd).Replace('{t}', '10').Replace("`n", "`r`n")
$newText = $codexTomlOld.Replace('{cmd}', $codexCmd).Replace('{t}', '30').Replace("`n", "`r`n")
Write-Text $ctoml $oldText
$msg = Invoke-SetupCheck
Report "codex-toml-old-timeout-check" (((Read-Text $ctoml) -ceq $oldText) -and ($msg -like "*would raise the open-chat record's Codex SessionStart hook timeout from 10 to 30 s in $ctoml*") -and ($msg -like '*  Codex runs a raised hook only after the user trusts it again in /hooks*') -and ($msg -notlike '*ACTION*')) $msg
$msg = Invoke-Setup
Report "codex-toml-old-timeout-raised" ((Read-Text $ctoml) -ceq $newText) ((Read-Text $ctoml) -replace "`r", '<CR>')
Report "codex-toml-old-timeout-backup" (((Read-Text "$ctoml.bak-agent-menu") -ceq $oldText) -and (-not (Test-Path $cjson))) ""
Report "codex-toml-old-timeout-reports" (($msg -like "*the open-chat record's Codex hooks (SessionStart, SessionEnd) are already in $ctoml*") -and ($msg -like "*raised the open-chat record's Codex SessionStart hook timeout from 10 to 30 s in $ctoml*") -and ($msg -like "*$codexRaise*") -and ($msg -notlike "*added the open-chat record's Codex*")) $msg
$before = Read-Bytes $ctoml; $t0 = (Get-Item $ctoml).LastWriteTimeUtc
$msg = Invoke-Setup
Report "codex-toml-old-timeout-rerun-unchanged" (((Read-Bytes $ctoml) -ceq $before) -and ((Get-Item $ctoml).LastWriteTimeUtc -eq $t0) -and ($msg -notlike '*raise*') -and ($msg -notlike '*ACTION*')) $msg

# A higher timeout (60, set by hand) is left alone in either file: -Check finds nothing to
# raise, and a run writes no byte, makes no backup and asks for no trust.
foreach ($hc in @(@{ Name = 'json'; File = 'hooks.json'; Text = $codexJsonOld.Replace('{cmd}', $codexCmdJson).Replace('{t}', '60') },
                 @{ Name = 'toml'; File = 'config.toml'; Text = $codexTomlOld.Replace('{cmd}', $codexCmd).Replace('{t}', '60') })) {
    Use-Codex "codex-$($hc.Name)-high-timeout"
    $f = Join-Path $env:CODEX_HOME $hc.File
    Write-Text $f $hc.Text
    $before = Read-Bytes $f; $t0 = (Get-Item $f).LastWriteTimeUtc
    $msg = Invoke-SetupCheck
    Report "codex-$($hc.Name)-high-timeout-check" (($msg -like "*the open-chat record's Codex hooks (SessionStart, SessionEnd) are already in $f*") -and ($msg -notlike '*would raise*') -and ($msg -notlike "*would add the open-chat record's Codex*") -and ($msg -notlike '*trusts it again*')) $msg
    $msg = Invoke-Setup
    Report "codex-$($hc.Name)-high-timeout-kept" (((Read-Bytes $f) -ceq $before) -and ((Get-Item $f).LastWriteTimeUtc -eq $t0) -and (-not (Test-Path "$f.bak-agent-menu")) -and ($msg -notlike '*raise*') -and ($msg -notlike "*ACTION: in Codex*")) $msg
}

# The hook in the other file: config.toml declares other hooks inline, hooks.json holds the
# record's at 10; hooks.json is raised and config.toml left as it is.
Use-Codex 'codex-other-file-old-timeout'
Write-Text $ctoml $stopToml
$oldText = $codexJsonFresh.Replace('{cmd}', $codexCmdJson).Replace('"timeout": 30', '"timeout": 10')
Write-Text $cjson $oldText
$msg = Invoke-Setup
Report "codex-other-file-old-timeout-raised" (((Read-Text $cjson) -ceq $codexJsonFresh.Replace('{cmd}', $codexCmdJson)) -and ((Read-Text $ctoml) -ceq $stopToml) -and (-not (Test-Path "$ctoml.bak-agent-menu")) -and ((Read-Text "$cjson.bak-agent-menu") -ceq $oldText)) (Read-Text $cjson)
Report "codex-other-file-old-timeout-reports" (($msg -like "*Codex hooks (SessionStart, SessionEnd) are already in $cjson*") -and ($msg -like "*saved the previous $cjson as $cjson.bak-agent-menu*") -and ($msg -like "*raised the open-chat record's Codex SessionStart hook timeout from 10 to 30 s in $cjson*") -and ($msg -like "*$codexRaise*")) $msg

# Set-TomlHookTimeout: a timeout at or above 30, or none, is kept; one before the command, a
# fraction, and a trailing comment are handled; another event's table is not touched.
$pat = 'restore-record\..* codex$'
$one = "[[hooks.SessionStart]]`n[[hooks.SessionStart.hooks]]`n{a}command = 'bash /fixture/restore-record.sh codex'`n{b}"
$r1 = Set-TomlHookTimeout $one.Replace('{a}', '').Replace('{b}', "timeout = 45`n") 'SessionStart' '' $pat 30
$r2 = Set-TomlHookTimeout $one.Replace('{a}', '').Replace('{b}', '') 'SessionStart' '' $pat 30
$r3 = Set-TomlHookTimeout $one.Replace('{a}', "  timeout =  9.5   # seconds`n").Replace('{b}', '') 'SessionStart' '' $pat 30
$r4 = Set-TomlHookTimeout $one.Replace('{a}', '').Replace('{b}', "timeout = 10`n") 'SessionEnd' '' $pat 30
Report "codex-toml-timeout-high-or-missing-kept" (($r1.Status -eq 'kept') -and ($r2.Status -eq 'kept') -and ($r4.Status -eq 'kept')) "$($r1.Status) $($r2.Status) $($r4.Status)"
Report "codex-toml-timeout-comment-kept" (($r3.Status -eq 'raised') -and ($r3.Text -ceq $one.Replace('{a}', "  timeout =  30   # seconds`n").Replace('{b}', '')) -and ($r3.From -ceq '9.5')) "$($r3.Status) $($r3.Text)"

foreach ($k in $saved.Keys) {
    if ($null -ne $saved[$k]) { Set-Item -Path "Env:\$k" -Value $saved[$k] } else { Remove-Item -Path "Env:\$k" -ErrorAction SilentlyContinue }
}
Remove-Item -Recurse -Force $WorkDir -ErrorAction SilentlyContinue
if ($failures -gt 0) { Write-Output "$failures FAILURE(S)"; exit 1 }
Write-Output "All $total cases passed."
