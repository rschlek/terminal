<#
.SYNOPSIS
  Tests for the agent menu's non-interactive parts on Windows: the agents.yaml
  reader ({args} substitution, quoted values verbatim), the project listing
  (project.yaml fields, sort order, the recent-projects file), the menu's -Print
  and -List modes, the restore at a fresh Warp start (restore-open.ps1, against an
  injected process table and a stub link opener), and the setup script against temp
  folders.

.DESCRIPTION
  Everything runs against a temp folder: AGENT_MENU_DIR, WARP_TAB_CONFIGS_DIR,
  WARP_SETTINGS_FILE, CLAUDE_CONFIG_DIR and CODEX_HOME point into it, so no real config, tab
  config, settings file or Warp tab is touched. The key
  loop itself is not exercised (it needs a console). Run under Windows
  PowerShell 5.1: powershell -NoProfile -File test-agent-menu.ps1
#>
[CmdletBinding()]
param(
    [string]$WorkDir = (Join-Path $env:TEMP ("agent-menu-tests-" + [guid]::NewGuid().ToString("N").Substring(0, 8)))
)
$ErrorActionPreference = "Stop"
$scripts = Join-Path $PSScriptRoot "..\scripts"
$utf8 = New-Object System.Text.UTF8Encoding($false)
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$saved = @{ AGENT_MENU_DIR = $env:AGENT_MENU_DIR; WARP_TAB_CONFIGS_DIR = $env:WARP_TAB_CONFIGS_DIR; WARP_SETTINGS_FILE = $env:WARP_SETTINGS_FILE; CODEX_HOME = $env:CODEX_HOME; CLAUDE_CONFIG_DIR = $env:CLAUDE_CONFIG_DIR; AGENT_MENU_TEMP_DIR = $env:AGENT_MENU_TEMP_DIR; AGENT_MENU_REFRESHED = $env:AGENT_MENU_REFRESHED; AGENT_MENU_PROCESS_SNAPSHOT = $env:AGENT_MENU_PROCESS_SNAPSHOT }
Remove-Item Env:\AGENT_MENU_REFRESHED, Env:\AGENT_MENU_PROCESS_SNAPSHOT -ErrorAction SilentlyContinue
# Never read the user's real session store: point Claude Code's config dir into the temp folder.
$env:CLAUDE_CONFIG_DIR = Join-Path $WorkDir "claude-none"
$env:AGENT_MENU_DIR = Join-Path $WorkDir "menu"
$env:WARP_TAB_CONFIGS_DIR = Join-Path $WorkDir "tab_configs"
# Setup also edits Warp's settings.toml and the harness settings: keep both in the temp folder.
$env:WARP_SETTINGS_FILE = Join-Path $WorkDir "warp\settings.toml"
$env:CODEX_HOME = Join-Path $WorkDir "codex-none"
New-Item -ItemType Directory -Force -Path $env:AGENT_MENU_DIR, $env:WARP_TAB_CONFIGS_DIR | Out-Null
# No Warp above the menu (an empty stand-in for the process table), so no menu run here
# restores, except in 4e, which sets its own. Both test-only variables are put back at the end.
foreach ($k in 'AGENT_MENU_ANCESTRY', 'AGENT_MENU_OPEN_LINK') { $saved[$k] = [Environment]::GetEnvironmentVariable($k) }
Remove-Item Env:\AGENT_MENU_OPEN_LINK -ErrorAction SilentlyContinue
$noWarp = Join-Path $WorkDir 'no-warp.tsv'
[System.IO.File]::WriteAllText($noWarp, '')
$env:AGENT_MENU_ANCESTRY = $noWarp
. (Join-Path $scripts "agent-config.ps1")

$failures = 0
$total = 0
function Report([string]$name, [bool]$ok, [string]$detail) {
    $script:total++
    if ($ok) { Write-Output ("PASS  {0}" -f $name) }
    else { $script:failures++; Write-Output ("FAIL  {0}" -f $name); if ($detail) { Write-Output ("      {0}" -f $detail) } }
}
function Write-Text([string]$path, [string]$text) { [System.IO.File]::WriteAllText($path, $text, $utf8) }

# --- 1. The config reader.
$root = Join-Path $WorkDir "projects"
$quoted = "--fixture-flag --model fixture-model --config 'model_reasoning_effort=`"high`"'"
$configPath = Join-Path $env:AGENT_MENU_DIR "agents.yaml"
Write-Text $configPath (@(
    "# a comment", "projects_root: `"$root`"", "",
    "claude:", "  args: --fixture-flag", "  new: claude {args}", "  resume: claude {args} --resume", "",
    "codex:", "  args: $quoted", "  new: codex {args}", "  resume: codex resume {args}", "  resume_all: codex resume --all {args}", "",
    "bare:", "    # an indented comment", "  args:", "  resume: bare {args} --resume", "  note: keeps # this and 'quotes'   ", "",
    "np:", "  args: --fixture-flag", "  new_project: np {args} `"Create a new project in this folder.`"",
    "npbare:", "  args:", "  new_project: npbare {args} `"Create a new project.`""
) -join "`r`n")
$c = Read-AgentConfig $configPath
Report "config-projects-root-unquoted" ((Get-ProjectsRoot $c) -ceq $root) (Get-ProjectsRoot $c)
Report "config-codex-new-verbatim" ((Get-AgentCommand $c 'codex' 'new') -ceq "codex $quoted") (Get-AgentCommand $c 'codex' 'new')
Report "config-codex-resume" ((Get-AgentCommand $c 'codex' 'resume') -ceq "codex resume $quoted") (Get-AgentCommand $c 'codex' 'resume')
Report "config-codex-resume-all" ((Get-AgentCommand $c 'codex' 'resume_all') -ceq "codex resume --all $quoted") (Get-AgentCommand $c 'codex' 'resume_all')
Report "config-claude-resume" ((Get-AgentCommand $c 'claude' 'resume') -ceq "claude --fixture-flag --resume") (Get-AgentCommand $c 'claude' 'resume')
Report "config-resume-all-falls-back" ((Get-AgentCommand $c 'claude' 'resume_all') -ceq "claude --fixture-flag --resume") (Get-AgentCommand $c 'claude' 'resume_all')
Report "config-empty-args-dropped" ((Get-AgentCommand $c 'bare' 'resume') -ceq "bare --resume") (Get-AgentCommand $c 'bare' 'resume')
Report "config-missing-new-defaults" ((Get-AgentCommand $c 'bare' 'new') -ceq "bare") (Get-AgentCommand $c 'bare' 'new')
Report "config-missing-block" ($null -eq (Get-AgentCommand $c 'nope' 'new')) ""
Report "config-hash-and-quotes-kept" ($c.Blocks['bare']['note'] -ceq "keeps # this and 'quotes'") $c.Blocks['bare']['note']
Report "config-new-project" ((Get-AgentCommand $c 'np' 'new_project') -ceq 'np --fixture-flag "Create a new project in this folder."') (Get-AgentCommand $c 'np' 'new_project')
Report "config-new-project-empty-args" ((Get-AgentCommand $c 'npbare' 'new_project') -ceq 'npbare "Create a new project."') (Get-AgentCommand $c 'npbare' 'new_project')
Report "config-new-project-absent" ($null -eq (Get-AgentCommand $c 'claude' 'new_project')) ""
$c2 = @{ Top = @{ projects_root = '~\src' }; Blocks = @{} }
Report "config-tilde-expands" ((Get-ProjectsRoot $c2) -ceq ($HOME + '\src')) (Get-ProjectsRoot $c2)

# --- 2. project.yaml fields.
$y = @(
    'project: demo', 'scope: personal   # trailing comment', 'summary: >', '  A folded summary', '  over two lines.',
    'title: "Quoted # not a comment"', "other: 'it''s single'", 'links:', '  repo: x'
)
Report "yaml-comment-stripped" ((Get-YamlField $y 'scope') -ceq 'personal') (Get-YamlField $y 'scope')
Report "yaml-folded-joined" ((Get-YamlField $y 'summary') -ceq 'A folded summary over two lines.') (Get-YamlField $y 'summary')
Report "yaml-double-quoted" ((Get-YamlField $y 'title') -ceq 'Quoted # not a comment') (Get-YamlField $y 'title')
Report "yaml-single-quoted" ((Get-YamlField $y 'other') -ceq "it's single") (Get-YamlField $y 'other')
Report "yaml-absent" ((Get-YamlField $y 'missing') -ceq '') ""

# --- 3. Listing and sort order.
foreach ($n in @('alpha', 'Beta', 'gamma', '.hidden', 'delta')) { New-Item -ItemType Directory -Force -Path (Join-Path $root $n) | Out-Null }
Write-Text (Join-Path $root 'loose-file.txt') 'x'
Write-Text (Join-Path $root 'gamma\project.yaml') "project: gamma`nscope: work # c`nsummary: `"The gamma project`"`n"
Write-Text (Join-Path $root 'alpha\project.yaml') "project: alpha`nsummary: >-`n  Folded`n  alpha.`n"
$names = (Get-ProjectList $root | ForEach-Object { $_.Name }) -join ','
Report "list-alphabetical-when-no-recent" ($names -ceq 'alpha,Beta,delta,gamma') $names
$g = Get-ProjectList $root | Where-Object { $_.Name -eq 'gamma' }
Report "list-reads-project-yaml" (($g.Scope -ceq 'work') -and ($g.Summary -ceq 'The gamma project')) "$($g.Scope) / $($g.Summary)"
$a = Get-ProjectList $root | Where-Object { $_.Name -eq 'alpha' }
Report "list-folded-summary" (($a.Scope -ceq '') -and ($a.Summary -ceq 'Folded alpha.')) "$($a.Scope) / $($a.Summary)"
Save-RecentProject (Join-Path $root 'gamma')
Save-RecentProject (Join-Path $root 'delta')
Save-RecentProject (Join-Path $WorkDir 'not-under-root')
Save-RecentProject (Join-Path $root 'gamma')
$names = (Get-ProjectList $root | ForEach-Object { $_.Name }) -join ','
Report "list-recent-first-then-alpha" ($names -ceq 'gamma,delta,alpha,Beta') $names
$state = [System.IO.File]::ReadAllLines((Get-RecentStatePath))
Report "recent-file-deduped" (($state.Count -eq 3) -and ($state[0] -match "^\d+`t.*\\gamma$")) ($state -join ' | ')
Report "list-missing-root" ((Get-ProjectList (Join-Path $WorkDir 'nope')).Count -eq 0) ""

# --- 4. The menu's non-interactive modes, run as the tab would run it.
$menu = Join-Path $scripts "agent-menu.ps1"
$out = & $menu codex -Print resume
Report "menu-print-resume" ($out -ceq "codex resume $quoted") "$out"
$rows = @(& $menu -List)
Report "menu-list" (($rows.Count -eq 4) -and ($rows[0] -ceq ("gamma`t" + (Join-Path $root 'gamma') + "`twork`tThe gamma project"))) ($rows -join ' | ')
$out = & $menu np -Print new_project
Report "menu-print-new-project" ($out -ceq 'np --fixture-flag "Create a new project in this folder."') "$out"
$info = @(& $menu claude -Print new_project 6>&1)
$printed = @($info | Where-Object { $_ -isnot [System.Management.Automation.InformationRecord] })
Report "menu-print-new-project-absent" (($printed.Count -eq 0) -and (($info -join ' ') -like "*has no 'new_project' line*")) ($info -join ' | ')
$pinned = @(& $menu np -List)
Report "menu-list-pinned-row" (($pinned.Count -eq 5) -and ($pinned[0] -ceq "+ new project`t$root`t`t") -and (($pinned[1..4] -join '|') -ceq ($rows -join '|'))) ($pinned -join ' | ')
$plain = @(& $menu claude -List)
Report "menu-list-key-absent-unchanged" (($plain -join '|') -ceq ($rows -join '|')) ($plain -join ' | ')

# The home screen's entries: home, resume, project with start_in absent; start_in:
# projects_root, only when the root exists, adds root last (home, resume, project, root)
# and opens Resume in the root. Home comes first, so it is selected when the menu opens.
$out = (@(& $menu claude -Entries) | ForEach-Object { ($_ -split "`t")[0] }) -join ','
Report "entries-default" ($out -ceq 'home,resume,project') $out
$r = @(& $menu claude -Entries)[1]
Report "entries-default-resume-home" ($r -ceq "resume`t$HOME") $r
$base = [System.IO.File]::ReadAllText($configPath)
Write-Text $configPath ("start_in: projects_root`r`n" + $base)
$e = @(& $menu claude -Entries)
Report "entries-start-in-root" ((($e | ForEach-Object { ($_ -split "`t")[0] }) -join ',') -ceq 'home,resume,project,root' -and ($e[0] -ceq "home`t$HOME") -and ($e[1] -ceq "resume`t$root") -and ($e[2] -ceq "project`t$root") -and ($e[3] -ceq "root`t$root")) ($e -join ' | ')
Write-Text $configPath ("start_in: projects_root`r`nprojects_root: $(Join-Path $WorkDir 'nope')`r`n" + ($base -replace '(?m)^projects_root:.*$', ''))
$out = (@(& $menu claude -Entries) | ForEach-Object { ($_ -split "`t")[0] }) -join ','
$r = @(& $menu claude -Entries)[1]
Report "entries-start-in-missing-root" (($out -ceq 'home,resume,project') -and ($r -ceq "resume`t$HOME")) "$out | $r"

# home_folder: the folder Home (and Resume with start_in home) starts in. Unset or empty it
# is the home folder. Set, its path is worked out from the text alone: -Entries never creates
# it, and only a launch there (Initialize-MenuHome) makes it. Only ~, ~\ or ~/, a drive-rooted
# or a UNC path are accepted; anything else is refused with one message and the home folder.
# It never moves Resume, Project or Projects root off the projects root under start_in:
# projects_root. Every folder made here is under the temp folder; ~ is pointed at one too.
# (Picking Home in the key loop is not exercised here: it needs a console. The bash test
# picks it; here Initialize-MenuHome, which that pick calls, is tested directly.)
$e = @(& $menu claude -Entries)
Report "home-folder-unset" (($e[0] -ceq "home`t$HOME") -and ($e[1] -ceq "resume`t$HOME")) ($e -join ' | ')
Write-Text $configPath ("home_folder:`r`n" + $base)
$e = @(& $menu claude -Entries)
Report "home-folder-empty" (($e[0] -ceq "home`t$HOME") -and ($e[1] -ceq "resume`t$HOME") -and ((Get-ProjectsRoot (Read-AgentConfig $configPath)) -ceq $root)) ($e -join ' | ')
$hub = Join-Path $WorkDir 'hub-existing'
New-Item -ItemType Directory -Force -Path $hub | Out-Null
Write-Text $configPath ("home_folder: $hub`r`n" + $base)
$e = @(& $menu claude -Entries)
Report "home-folder-existing" ((($e | ForEach-Object { ($_ -split "`t")[0] }) -join ',') -ceq 'home,resume,project' -and ($e[0] -ceq "home`t$hub") -and ($e[1] -ceq "resume`t$hub") -and ($e[2] -ceq "project`t$root")) ($e -join ' | ')
$hub = Join-Path $WorkDir 'hub-missing\inner'
Write-Text $configPath ("home_folder: `"$($hub -replace '\\', '/')/`"`r`n" + $base)
$e = @(& $menu claude -Entries)
Report "home-folder-missing-dry-not-created" ((-not (Test-Path -LiteralPath (Join-Path $WorkDir 'hub-missing'))) -and ($e[0] -ceq "home`t$hub") -and ($e[1] -ceq "resume`t$hub")) ($e -join ' | ')
$made = Initialize-MenuHome $hub
Report "home-folder-missing-created-at-launch" (($made -ceq $hub) -and (Test-Path -LiteralPath $hub -PathType Container)) $made
Report "home-folder-existing-kept-at-launch" ((Initialize-MenuHome $hub) -ceq $hub) ""
Write-Text $configPath ("start_in: projects_root`r`nhome_folder: $hub`r`n" + $base)
$e = @(& $menu claude -Entries)
Report "home-folder-start-in-root" ((($e | ForEach-Object { ($_ -split "`t")[0] }) -join ',') -ceq 'home,resume,project,root' -and ($e[0] -ceq "home`t$hub") -and ($e[1] -ceq "resume`t$root") -and ($e[2] -ceq "project`t$root") -and ($e[3] -ceq "root`t$root")) ($e -join ' | ')
Write-Text $configPath ("start_in: home`r`nhome_folder: $hub`r`n" + $base)
$e = @(& $menu claude -Entries)
Report "home-folder-start-in-home" ((($e | ForEach-Object { ($_ -split "`t")[0] }) -join ',') -ceq 'home,resume,project' -and ($e[0] -ceq "home`t$hub") -and ($e[1] -ceq "resume`t$hub")) ($e -join ' | ')
# A file where the folder should be, or in its way: the launch says so and uses the home folder.
$blocker = Join-Path $WorkDir 'hub-is-a-file'
Write-Text $blocker 'x'
foreach ($case in @(@('file', $blocker), @('file-in-path', (Join-Path $blocker 'sub')))) {
    $all = @(Initialize-MenuHome $case[1] 6>&1)
    $got = @($all | Where-Object { $_ -is [string] })
    $said = (@($all | Where-Object { $_ -isnot [string] }) -join ' ')
    Report "home-folder-$($case[0])-falls-back" (($got.Count -eq 1) -and ($got[0] -ceq $HOME) -and ($said -like "*could not use the home_folder*starting in $HOME instead*")) "$($got -join ' | ') / $said"
}
# Refused forms: no folder made, one message naming the value and the accepted forms, home used.
$refused = @(
    @('relative', 'chats'), @('relative-dotted', '.\chats'), @('percent-var', '%USERPROFILE%\chats'),
    @('dollar-var', '$HOME/chats'), @('tilde-user', '~bob/x'), @('root-relative', '\chats'),
    @('drive-relative', 'D:chats')
)
foreach ($case in $refused) {
    Write-Text $configPath ("home_folder: $($case[1])`r`n" + $base)
    $before = @(Get-ChildItem -LiteralPath $WorkDir -Force | ForEach-Object { $_.Name }) -join '|'
    $all = @(& $menu claude -Entries 6>&1)
    $e = @($all | Where-Object { $_ -is [string] })
    $said = @($all | Where-Object { $_ -isnot [string] } | ForEach-Object { "$_" })
    $after = @(Get-ChildItem -LiteralPath $WorkDir -Force | ForEach-Object { $_.Name }) -join '|'
    $ok = ($e[0] -ceq "home`t$HOME") -and ($e[1] -ceq "resume`t$HOME") -and ($said.Count -eq 1) -and
        ($said[0] -like "*home_folder '$($case[1])' is not a folder path the menu accepts (use ~, ~\<folder> or ~/<folder>, or a full path*starting in $HOME instead*") -and
        ($before -ceq $after) -and ($null -eq (ConvertTo-HomeFolderPath $case[1]))
    Report "home-folder-refused-$($case[0])" $ok "$($e -join ' | ') / $($said -join ' / ')"
}
# The accepted forms, on the reader alone (nothing created): ~, ~/ and ~\, drive-rooted with
# either separator (a trailing one dropped), and UNC.
Report "home-folder-path-tilde-slash" ((ConvertTo-HomeFolderPath '~/hub') -ceq (Join-Path $HOME 'hub')) (ConvertTo-HomeFolderPath '~/hub')
Report "home-folder-path-tilde-backslash" ((ConvertTo-HomeFolderPath "'~\hub\'") -ceq (Join-Path $HOME 'hub')) (ConvertTo-HomeFolderPath "'~\hub\'")
Report "home-folder-path-tilde-alone" ((ConvertTo-HomeFolderPath '~') -ceq $HOME) (ConvertTo-HomeFolderPath '~')
$fwd = ($WorkDir -replace '\\', '/') + '/x/'
Report "home-folder-path-forward-slashes" ((ConvertTo-HomeFolderPath $fwd) -ceq (Join-Path $WorkDir 'x')) (ConvertTo-HomeFolderPath $fwd)
Report "home-folder-path-unc" ((ConvertTo-HomeFolderPath '\\server\share\chats') -ceq '\\server\share\chats') (ConvertTo-HomeFolderPath '\\server\share\chats')
# An unreachable share is only text until a launch: -Entries shows it without touching it.
Write-Text $configPath ("home_folder: \\nonexistent-host.invalid\share\chats`r`n" + $base)
$sw = [Diagnostics.Stopwatch]::StartNew()
$e = @(& $menu claude -Entries)
$sw.Stop()
Report "home-folder-unc-not-touched" (($e[0] -ceq "home`t\\nonexistent-host.invalid\share\chats") -and ($sw.ElapsedMilliseconds -lt 5000)) "$($e -join ' | ') in $($sw.ElapsedMilliseconds) ms"
# ~ end to end, with the home folder pointed at a temp folder for the run.
$realHome = $HOME
$fakeHome = Join-Path $WorkDir 'fake-home'
New-Item -ItemType Directory -Force -Path $fakeHome | Out-Null
try {
    Set-Variable -Name HOME -Value $fakeHome -Force -Scope Global
    Write-Text $configPath ("home_folder: ~/hub`r`n" + $base)
    $e = @(& $menu claude -Entries)
    $want = Join-Path $fakeHome 'hub'
    $dry = -not (Test-Path -LiteralPath $want)
    $made = Initialize-MenuHome $e[0].Split("`t")[1]
    Report "home-folder-tilde" ($dry -and ($e[0] -ceq "home`t$want") -and ($e[1] -ceq "resume`t$want") -and ($made -ceq $want) -and (Test-Path -LiteralPath $want -PathType Container)) ($e -join ' | ')
    Write-Text $configPath ("home_folder: ~\hub2`r`n" + $base)
    $e = @(& $menu claude -Entries)
    $want = Join-Path $fakeHome 'hub2'
    Report "home-folder-tilde-backslash" (($e[0] -ceq "home`t$want") -and -not (Test-Path -LiteralPath $want)) ($e -join ' | ')
} finally {
    Set-Variable -Name HOME -Value $realHome -Force -Scope Global
}
Report "home-folder-home-restored" ($HOME -ceq $realHome) $HOME
Write-Text $configPath $base

# --- 4b. The session list: fake Claude Code session files in a temp config dir. The temp
# folder check is pointed at a fixture folder, since the whole test lives in a temp dir.
$env:CLAUDE_CONFIG_DIR = Join-Path $WorkDir "claude"
$env:AGENT_MENU_TEMP_DIR = Join-Path $WorkDir "fake-temp"
$P = Join-Path $env:CLAUDE_CONFIG_DIR "projects"
New-Item -ItemType Directory -Force -Path (Join-Path $env:AGENT_MENU_TEMP_DIR 'x') | Out-Null
function JEsc([string]$s) { return $s.Replace('\', '\\').Replace('"', '\"') }
function New-Session([string]$Folder, [string]$Id, [int]$Minute, [string[]]$Lines, [string]$Tail = '') {
    $d = Join-Path $P $Folder
    New-Item -ItemType Directory -Force -Path $d | Out-Null
    $f = Join-Path $d "$Id.jsonl"
    [System.IO.File]::WriteAllText($f, (($Lines -join "`n") + "`n" + $Tail), $utf8)
    (Get-Item -LiteralPath $f).LastWriteTimeUtc = (New-Object DateTime 2026, 1, 1, 0, $Minute, 0, ([DateTimeKind]::Utc))
}
function ULine([string]$cwd, [string]$content, [string]$branch = '') {
    return '{"parentUuid":null,"isSidechain":false,"type":"user","message":{"role":"user","content":' + $content + '},"uuid":"u1","cwd":"' + (JEsc $cwd) + '","sessionId":"x","version":"2.1.290","gitBranch":"' + $branch + '"}'
}
function ALine([string]$cwd) { return '{"parentUuid":"u1","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"ok"}]},"cwd":"' + (JEsc $cwd) + '","sessionId":"x"}' }
$mode = '{"type":"mode","mode":"normal","sessionId":"x"}'
$long = '01234567890123456789012345678901234567890123456789012345678901234567890123456789'
$ra = Join-Path $root 'alpha'; $rg = Join-Path $root 'gamma'; $rd = Join-Path $root 'delta'; $rb = Join-Path $root 'Beta'
New-Session 'f-alpha' 's-ai' 59 @($mode, (ULine $ra '"first prompt"' 'feature/x'), (ALine $ra),
    '{"type":"ai-title","aiTitle":"Old title","sessionId":"x"}', '{"type":"last-prompt","lastPrompt":"later prompt","sessionId":"x"}',
    '{"type":"ai-title","aiTitle":"Second title","sessionId":"x"}', '{"type":"ai-title","aiTitle":"Second title","sessionId":"x"}')
New-Session 'f-gamma' 's-noai' 58 @($mode, (ULine $rg '"first gamma prompt"' 'HEAD'),
    '{"type":"last-prompt","lastPrompt":"an earlier prompt","sessionId":"x"}', '{"type":"last-prompt","lastPrompt":"the last prompt","sessionId":"x"}')
New-Session 'f-root' 's-array' 57 @('{"type":"queue-operation","operation":"enqueue","sessionId":"x"}',
    (ULine $root '[{"type":"text","text":"array text  with\nnewline"},{"type":"text","text":"second block"}]'))
New-Session 'f-delta' 's-multi' 56 @($mode, (ULine $rd '"multi first"'), (ALine $rd), (ULine $ra '"resumed elsewhere"'), (ALine $ra))
New-Session 'f-beta' 's-partial' 55 @((ULine $rb '"partial"'), '{"type":"ai-title","aiTitle":"Complete title","sessionId":"x"}') '{"type":"ai-title","aiTitle":"cut of'
New-Session 'f-alpha' 's-long' 54 @((ULine $ra '"long"'), ('{"type":"ai-title","aiTitle":"' + $long + '","sessionId":"x"}'))
New-Session 'f-alpha' 's-escape' 53 @((ULine $ra '"esc"'), '{"type":"ai-title","aiTitle":"say \"hi\" \\ tab\u0009end","sessionId":"x"}')
New-Session 'f-temp' 's-temp' 59 @((ULine (Join-Path $env:AGENT_MENU_TEMP_DIR 'x') '"in temp"'))
New-Session 'f-alpha' 's-nouser' 59 @($mode, ('{"type":"attachment","cwd":"' + (JEsc $ra) + '","sessionId":"x"}'), '{"type":"ai-title","aiTitle":"No user","sessionId":"x"}')
New-Session 'f-gone' 's-gone' 59 @((ULine (Join-Path $WorkDir 'deleted-folder') '"gone"'))
New-Session 'f-sys' 's-system' 59 @((ULine (Join-Path $env:SystemRoot 'System32') '"system"'))
New-Session 'f-alpha\s-ai\subagents' 'agent-1' 59 @((ULine $ra '"subagent"'))
Write-Text (Join-Path $P 'f-alpha\notes.txt') 'not a session'
# Temp-folder ordering: s-temp etc. share minute 59 with s-ai, so give s-ai the newest time.
(Get-Item -LiteralPath (Join-Path $P 'f-alpha\s-ai.jsonl')).LastWriteTimeUtc = (New-Object DateTime 2026, 1, 1, 1, 0, 0, ([DateTimeKind]::Utc))
$expected = @(
    "s-ai`t$ra`tfeature/x`tSecond title", "s-noai`t$rg`t`tthe last prompt", "s-array`t$root`t`tarray text with newline",
    "s-multi`t$rd`t`tmulti first", "s-partial`t$rb`t`tComplete title", ("s-long`t$ra`t`t" + $long.Substring(0, 57) + '...'),
    "s-escape`t$ra`t`tsay `"hi`" \ tab end"
)
$got = @(& $menu claude -Sessions)
Report "sessions-list" (($got -join "`n") -ceq ($expected -join "`n")) ($got -join ' | ')
$ids = (Get-ClaudeSessions $P | ForEach-Object { $_.Id }) -join ','
Report "sessions-ids" ($ids -ceq 's-ai,s-noai,s-array,s-multi,s-partial,s-long,s-escape') $ids
Report "sessions-cap" ((Get-ClaudeSessions $P 2).Count -eq 2) ""
Report "sessions-off-for-codex" (@(& $menu codex -Sessions).Count -eq 0) ""
$fs = "$(Format-SessionFolder $ra $root)|$(Format-SessionFolder $root $root)|$(Format-SessionFolder (Join-Path $WorkDir 'elsewhere') $root)"
Report "sessions-folder-relative" ($fs -ceq "alpha|$root|$(Join-Path $WorkDir 'elsewhere')") $fs
$ages = "$(Format-Age 30)|$(Format-Age 300)|$(Format-Age 10800)|$(Format-Age 172800)|$(Format-Age 1900000)"
Report "sessions-age" ($ages -ceq 'now|5m|3h|2d|3w') $ages
$un = ConvertFrom-JsonStringBody 'a \"q\" \\ b\nc\uZZd'
Report "sessions-unescape" ($un -ceq 'a "q" \ b c?ZZd') $un
Report "sessions-resume-command" ((Get-SessionResumeCommand $c 'claude' 's-ai') -ceq 'claude --fixture-flag --resume s-ai') (Get-SessionResumeCommand $c 'claude' 's-ai')
Report "sessions-resume-command-codex" ((Get-SessionResumeCommand $c 'codex' 's-ai') -ceq "codex resume $quoted s-ai") (Get-SessionResumeCommand $c 'codex' 's-ai')
$kinds = "$(Get-SessionListKind $c 'claude')|$(Get-SessionListKind $c 'codex')"
$c3 = Read-AgentConfig $configPath
$c3.Blocks['claude']['session_list'] = 'off'; $c3.Blocks['codex']['session_list'] = 'claude'
$kinds += "|$(Get-SessionListKind $c3 'claude')|$(Get-SessionListKind $c3 'codex')"
Report "sessions-kind-default-and-keys" ($kinds -ceq 'claude|||claude') $kinds
$env:CLAUDE_CONFIG_DIR = Join-Path $WorkDir "claude-empty"
Report "sessions-missing-store" (@(& $menu claude -Sessions).Count -eq 0) ""

# --- 4b2. Chats open in another tab: fixture open-chat records beside a fake process snapshot
# (AGENT_MENU_PROCESS_SNAPSHOT). Each record is open only while it is its chat process's
# newest, has no end, and a live process has its chat_pid and chat_start.
$env:CLAUDE_CONFIG_DIR = Join-Path $WorkDir "claude"
$snapFile = Join-Path $WorkDir 'snapshot.tsv'
Write-Text $snapFile ((@(
    "7000`t1`t2026-11-29T09:00:00.000Z",          # Warp
    "9101`t8101`t2026-11-29T10:00:00.400Z",       # a chat; its record has whole seconds
    "9102`t8102`t2026-11-29T10:00:02.000Z",       # a chat
    "9104`t8104`t2026-11-29T11:00:00.000Z",       # a process that got a closed chat's pid back
    "9105`t8105`t2026-11-29T10:00:05.000Z",       # a chat above the menu (the current tab)
    "8101`t7000`t-", "8102`t7000`t-", "8104`t7000`t-", "8105`t7000`t-",
    "501`t9105`t2026-11-29T10:30:00.000Z", "500`t501`t2026-11-29T10:30:01.000Z"
) -join "`n") + "`n")
$env:AGENT_MENU_PROCESS_SNAPSHOT = $snapFile
function New-OpenChat([string]$Dir, [string]$Id, [int64]$ChatPid, [string]$ChatStart, [string]$LastStart, [string]$End = '') {
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    $endJson = 'null'; $reason = 'null'
    if ($End) { $endJson = "`"$End`""; $reason = '"prompt_input_exit"' }
    Write-Text (Join-Path $Dir "$Id.json") (@('{', "  `"version`": 1,", "  `"session_id`": `"$Id`",", '  "harness": "claude",',
        "  `"folder`": `"$(JEsc $root)`",", '  "entry": "claude",', '  "mode": null,', '  "first_start": "2026-11-29T10:00:01.000Z",',
        "  `"last_start`": `"$LastStart`",", '  "last_start_source": "startup",', "  `"chat_pid`": $ChatPid,", "  `"chat_start`": `"$ChatStart`",",
        '  "warp_pid": 7000,', '  "warp_start": "2026-11-29T09:00:00.000Z",', "  `"end`": $endJson,", "  `"end_reason`": $reason", '}') -join "`n")
}
function Get-OpenList([string]$Dir, [int64]$SelfPid = 12345) { $set = Get-OpenChatIds $Dir $SelfPid; return ((@($set) | Sort-Object) -join ',') }
# Two chats open, one just closed: the two are marked, the closed one is the top unmarked row
# and the row the list starts on, so Enter alone reopens it.
$oc = Join-Path $env:AGENT_MENU_DIR 'open-chats'
New-OpenChat $oc 's-ai' 9101 '2026-11-29T10:00:00.000Z' '2026-11-29T10:00:01.000Z'
New-OpenChat $oc 's-noai' 9102 '2026-11-29T10:00:02.000Z' '2026-11-29T10:00:03.000Z'
New-OpenChat $oc 's-array' 9103 '2026-11-29T10:00:04.000Z' '2026-11-29T10:00:05.000Z' '2026-11-29T10:20:00.000Z'
$got = @(& $menu claude -Sessions)
$want = @("s-ai`t$ra`tfeature/x`t(open) Second title", "s-noai`t$rg`t`t(open) the last prompt", "s-array`t$root`t`tarray text with newline") + $expected[3..6]
Report "open-two-open-one-closed" (($got -join "`n") -ceq ($want -join "`n")) ($got -join ' | ')
Report "open-ids" ((Get-OpenList $oc) -ceq 's-ai,s-noai') (Get-OpenList $oc)
# The menu reads them on a background runspace while it reads the store; same answer, and in
# line when there is no runspace.
$bg = Receive-OpenChatIds (Start-OpenChatIds); $inline = Receive-OpenChatIds $null
Report "open-ids-background" (((@($bg) | Sort-Object) -join ',') -ceq 's-ai,s-noai' -and ((@($inline) | Sort-Object) -join ',') -ceq 's-ai,s-noai') "$(@($bg) -join ',') / $(@($inline) -join ',')"
$rowsO = Get-ClaudeSessions $P
$startRow = Set-OpenChatMarks $rowsO (Get-OpenChatIds $oc 12345)
Report "open-starts-on-closed" (($startRow -eq 2) -and ($rowsO[2].Id -ceq 's-array') -and -not $rowsO[2].Open) "start $startRow"
Report "open-row-title" (((Format-SessionRowTitle $rowsO[0]) -ceq '(open) Second title') -and ((Format-SessionRowTitle $rowsO[2]) -ceq 'array text with newline')) (Format-SessionRowTitle $rowsO[0])
$allOpen = New-Object 'System.Collections.Generic.HashSet[string]'
foreach ($r in $rowsO) { [void]$allOpen.Add($r.Id) }
Report "open-all-open-starts-first" ((Set-OpenChatMarks $rowsO $allOpen) -eq 0) ""
# A /clear or in-chat /resume in one tab: the older session id of the same chat process is
# superseded, not open; the tab's newest id is.
$d = Join-Path $WorkDir 'oc-superseded'
New-OpenChat $d 's-old' 9102 '2026-11-29T10:00:02.000Z' '2026-11-29T10:01:00.000Z'
New-OpenChat $d 's-new' 9102 '2026-11-29T10:00:02.000Z' '2026-11-29T10:05:00.000Z'
Report "open-superseded" ((Get-OpenList $d) -ceq 's-new') (Get-OpenList $d)
# A dead process with no end (Warp cut off, or a failed end hook): not open.
$d = Join-Path $WorkDir 'oc-dead'
New-OpenChat $d 's-dead' 9103 '2026-11-29T10:00:04.000Z' '2026-11-29T10:00:05.000Z'
Report "open-dead-process" ((Get-OpenList $d) -ceq '') (Get-OpenList $d)
# The chat's pid reused by a later process (start time an hour off): not open.
$d = Join-Path $WorkDir 'oc-reused'
New-OpenChat $d 's-reused' 9104 '2026-11-29T10:00:00.000Z' '2026-11-29T10:00:01.000Z'
Report "open-pid-reused" ((Get-OpenList $d) -ceq '') (Get-OpenList $d)
# An end recorded while the process lingers: closed, not open.
$d = Join-Path $WorkDir 'oc-ended'
New-OpenChat $d 's-ended' 9102 '2026-11-29T10:00:02.000Z' '2026-11-29T10:00:03.000Z' '2026-11-29T10:10:00.000Z'
Report "open-ended-alive" ((Get-OpenList $d) -ceq '') (Get-OpenList $d)
# The chat in the current tab's own ancestry is never marked; seen from elsewhere it is.
$d = Join-Path $WorkDir 'oc-self'
New-OpenChat $d 's-self' 9105 '2026-11-29T10:00:05.000Z' '2026-11-29T10:00:06.000Z'
Report "open-own-ancestry" (((Get-OpenList $d 500) -ceq '') -and ((Get-OpenList $d 12345) -ceq 's-self')) "$(Get-OpenList $d 500) / $(Get-OpenList $d 12345)"
# No records folder: nothing is marked and the list is as before.
Remove-Item -Recurse -Force -LiteralPath $oc
Report "open-no-records-folder" (((Get-OpenList $oc) -ceq '') -and ((@(& $menu claude -Sessions) -join "`n") -ceq ($expected -join "`n"))) ""
Remove-Item Env:\AGENT_MENU_PROCESS_SNAPSHOT
# Picking an "(open)" chat asks first and only y goes on; the key loop needs a console, so the
# scripted bash sessions cover it, and here the menu is checked to route picks through it.
$menuText = [System.IO.File]::ReadAllText((Join-Path $scripts 'agent-menu.ps1'))
Report "open-pick-asks-first" ($menuText.Contains('if ($pick.Item.Open) { $asking = $pick }') -and $menuText.Contains('if ("$($key.KeyChar)" -ieq ''y'') { Close-Region; return $asking }')) ""

# --- 4c. Modes. No mode lines: no modes, -Modes prints nothing, the lines are unchanged.
$env:CLAUDE_CONFIG_DIR = Join-Path $WorkDir "claude"
Report "modes-none" (((Get-AgentModes $c 'claude').Count -eq 0) -and (@(& $menu claude -Modes).Count -eq 0) -and ((Get-SelectedMode $c 'claude') -ceq '')) ""
Report "modes-none-print-unchanged" ((& $menu claude -Print resume) -ceq 'claude --fixture-flag --resume') ""
# A block with modes: the first uses the block's lines; the second overrides new, resume,
# new_project and sessions; its lines get args only where they say {args}.
$alt = 'alt.example/v1'
$altStore = Join-Path $WorkDir 'claude-alt\projects'
$modeBase = [System.IO.File]::ReadAllText($configPath)
Write-Text $configPath ($modeBase + "`r`n" + (@(
    "mc:", "  args: --fixture-flag", "  new: mc {args}", "  resume: mc {args} --resume",
    "  new_project: mc {args} `"Create.`"", "  session_list: claude",
    "  mode: First", "  mode: $alt", "  mode: First",
    "  $alt.new: & 'C:\alt dir\launch.ps1'", "  $alt.resume: & 'C:\alt dir\launch.ps1' --resume",
    "  $alt.new_project: & 'C:\alt dir\launch.ps1' {args} `"Create.`"", "  $alt.sessions: `"$altStore`"",
    "  third: x"
) -join "`r`n") + "`r`n")
$cm = Read-AgentConfig $configPath
Report "modes-parsed-in-order" (((Get-AgentModes $cm 'mc') -join '|') -ceq "First|$alt") ((Get-AgentModes $cm 'mc') -join '|')
Report "modes-key-with-slash-and-dots" ($cm.Blocks['mc']["$alt.sessions"] -ceq "`"$altStore`"") $cm.Blocks['mc']["$alt.sessions"]
Report "modes-first-uses-block" (((Get-AgentCommand $cm 'mc' 'new' 'First') -ceq 'mc --fixture-flag') -and ((Get-AgentCommand $cm 'mc' 'resume' 'First') -ceq 'mc --fixture-flag --resume')) ""
Report "modes-override-new" ((Get-AgentCommand $cm 'mc' 'new' $alt) -ceq "& 'C:\alt dir\launch.ps1'") (Get-AgentCommand $cm 'mc' 'new' $alt)
Report "modes-override-resume" ((Get-AgentCommand $cm 'mc' 'resume' $alt) -ceq "& 'C:\alt dir\launch.ps1' --resume") (Get-AgentCommand $cm 'mc' 'resume' $alt)
Report "modes-resume-all-follows-mode" ((Get-AgentCommand $cm 'mc' 'resume_all' $alt) -ceq "& 'C:\alt dir\launch.ps1' --resume") (Get-AgentCommand $cm 'mc' 'resume_all' $alt)
Report "modes-override-new-project-args" ((Get-AgentCommand $cm 'mc' 'new_project' $alt) -ceq "& 'C:\alt dir\launch.ps1' --fixture-flag `"Create.`"") (Get-AgentCommand $cm 'mc' 'new_project' $alt)
Report "modes-no-mode-is-block" ((Get-AgentCommand $cm 'mc' 'new') -ceq 'mc --fixture-flag') ""
Report "modes-session-resume" ((Get-SessionResumeCommand $cm 'mc' 's-1' $alt) -ceq "& 'C:\alt dir\launch.ps1' --resume s-1") (Get-SessionResumeCommand $cm 'mc' 's-1' $alt)
Report "modes-sessions-dir" (((Get-SessionsDir $cm 'mc' $alt) -ceq $altStore) -and ((Get-SessionsDir $cm 'mc' 'First') -ceq (Get-ClaudeProjectsDir))) "$(Get-SessionsDir $cm 'mc' $alt)"
Report "modes-next-wraps" (((Get-NextMode @('a', 'b') 'a') -ceq 'b') -and ((Get-NextMode @('a', 'b') 'b') -ceq 'a') -and ((Get-NextMode @('a', 'b') 'gone') -ceq 'a')) ""
# Mode memory: the first by default, the saved one after, the first again when the saved
# mode is no longer listed; one line per agent.
Report "modes-memory-default-first" ((Get-SelectedMode $cm 'mc') -ceq 'First') ""
Save-SelectedMode 'mc' $alt
Save-SelectedMode 'other' 'x'
Report "modes-memory-saved" ((Get-SelectedMode $cm 'mc') -ceq $alt) (Get-SelectedMode $cm 'mc')
Save-SelectedMode 'mc' $alt
$stateLines = [System.IO.File]::ReadAllLines((Get-ModeStatePath))
Report "modes-memory-one-line-per-agent" (($stateLines.Count -eq 2) -and ($stateLines[0] -ceq "mc`t$alt")) ($stateLines -join ' | ')
$out = & $menu mc -Print new
Report "modes-menu-print-remembered" ($out -ceq "& 'C:\alt dir\launch.ps1'") "$out"
$out = & $menu mc -Mode first -Print new
Report "modes-menu-print-mode-param" ($out -ceq 'mc --fixture-flag') "$out"
Report "modes-menu-mode-param-not-saved" ((Get-SelectedMode $cm 'mc') -ceq $alt) ""
$info = @(& $menu mc -Mode nope -Print new 6>&1)
Report "modes-menu-unknown-mode" ((@($info | Where-Object { $_ -isnot [System.Management.Automation.InformationRecord] }).Count -eq 0) -and (($info -join ' ') -like "*no mode 'nope'*")) ($info -join ' | ')
$rowsM = @(& $menu mc -Modes)
Report "modes-menu-modes" (($rowsM.Count -eq 2) -and ($rowsM[0] -ceq "First`t`t$(Get-ClaudeProjectsDir)") -and ($rowsM[1] -ceq "$alt`t*`t$altStore")) ($rowsM -join ' | ')
# Per-mode session stores: the default store holds s-ai etc.; the mode's store its own chat.
New-Item -ItemType Directory -Force -Path (Join-Path $altStore 'f-alt') | Out-Null
Write-Text (Join-Path $altStore 'f-alt\s-alt.jsonl') ((ULine $rg '"alt prompt"') + "`n")
$env:AGENT_MENU_TEMP_DIR = Join-Path $WorkDir "fake-temp"
$got = @(& $menu mc -Sessions)
Report "modes-sessions-from-mode-store" (($got.Count -eq 1) -and ($got[0] -ceq "s-alt`t$rg`t`talt prompt")) ($got -join ' | ')
$got = @(& $menu mc -Mode First -Sessions)
Report "modes-sessions-default-store" (($got.Count -eq 7) -and ($got[0] -like 's-ai*')) ($got -join ' | ')
$rowsNp = @(& $menu mc -List)
Report "modes-list-pinned-row-follows-mode" ($rowsNp[0] -ceq "+ new project`t$root`t`t") ($rowsNp[0])
Write-Text $configPath $modeBase
Remove-Item -LiteralPath (Get-ModeStatePath) -Force

$env:CLAUDE_CONFIG_DIR = Join-Path $WorkDir "claude-none"
Remove-Item Env:\AGENT_MENU_TEMP_DIR

# --- 4d. The open-chat record's markers: the menu launches through Invoke-AgentLine, which
# sets AGENT_MENU_ENTRY and AGENT_MENU_MODE for the line and removes them afterwards. The
# line here is a launcher script run with & (the shape of an entry that signs in as another
# account), and the native process it starts must still see both.
$markerOut = Join-Path $WorkDir 'marker.txt'
$launcherScript = Join-Path $WorkDir 'fixture launcher.ps1'
Write-Text $launcherScript @'
param([string]$Out)
& powershell.exe -NoProfile -Command "[IO.File]::WriteAllText('$Out', [string]`$env:AGENT_MENU_ENTRY + '|' + [string]`$env:AGENT_MENU_MODE)"
'@
$launchLine = "& '$launcherScript' '$markerOut'"
$env:AGENT_MENU_ENTRY = 'leaked'
Invoke-AgentLine $launchLine 'claude-personal' 'alt.example/v1'
Report "marker-reaches-launcher-child" ([System.IO.File]::ReadAllText($markerOut) -ceq 'claude-personal|alt.example/v1') ([System.IO.File]::ReadAllText($markerOut))
Report "marker-removed-after-launch" ((-not $env:AGENT_MENU_ENTRY) -and (-not $env:AGENT_MENU_MODE)) "$env:AGENT_MENU_ENTRY|$env:AGENT_MENU_MODE"
Invoke-AgentLine $launchLine 'claude' ''
Report "marker-no-mode" ([System.IO.File]::ReadAllText($markerOut) -ceq 'claude|') ([System.IO.File]::ReadAllText($markerOut))
Report "menu-launches-through-marker" ([bool](Select-String -LiteralPath (Join-Path $scripts 'agent-menu.ps1') -SimpleMatch 'Invoke-AgentLine $line $Agent $agentMode' -Quiet)) ""

# --- 4e. The restore at a fresh Warp start (restore-open.ps1), in its own temp folders: the
# fresh-start check against an injected ancestry and stored state, the first-restore limit, the
# generated tab configs (then run against a probe), the order, nothing due, chats that cannot
# come back, the two-tab race, the CLAUDE* and ANTHROPIC* strip, the reopen stamp, the
# restore log, the gone sweep at menu start, and a stub launcher that records each link
# instead of opening Warp.
. (Join-Path $scripts 'restore-open.ps1')
$menuDirBefore = $env:AGENT_MENU_DIR; $tabsBefore = $env:WARP_TAB_CONFIGS_DIR
$rw = Join-Path $WorkDir 'restore'
$env:AGENT_MENU_DIR = Join-Path $rw 'menu'
$env:WARP_TAB_CONFIGS_DIR = Join-Path $rw 'tab_configs'
$openChats = Join-Path $env:AGENT_MENU_DIR 'open-chats'
$probe = Join-Path $rw 'probe.ps1'; $probeLog = Join-Path $rw 'probe.log'
$opener = Join-Path $rw 'opener.ps1'; $linkLog = Join-Path $rw 'links.log'
$anc = Join-Path $rw 'ancestry.tsv'
New-Item -ItemType Directory -Force -Path $openChats, $env:WARP_TAB_CONFIGS_DIR | Out-Null
# The probe stands in for the agent: it records its folder, the two markers and its arguments.
Write-Text $probe @'
$log = $args[0]
$rest = @(); if ($args.Count -gt 1) { $rest = $args[1..($args.Count - 1)] }
[IO.File]::AppendAllText($log, ((Get-Location).ProviderPath + '|' + [string]$env:AGENT_MENU_ENTRY + '|' + [string]$env:AGENT_MENU_MODE + '|' + ($rest -join ' ')) + "`n")
'@
# The stub launcher: the link, whether its config exists, any CLAUDE* or ANTHROPIC* variable it
# can see, and one other variable that must get through.
Write-Text $opener @'
$link = $args[0]
$cfg = Join-Path $env:WARP_TAB_CONFIGS_DIR (($link -replace '^warp://tab_config/', '') + '.toml')
$leak = @(Get-ChildItem Env: | Where-Object { $_.Name -match '^(CLAUDE|ANTHROPIC)' } | ForEach-Object { $_.Name }) -join ','
[IO.File]::AppendAllText($env:RESTORE_TEST_LINK_LOG, ($link + '|' + [IO.File]::Exists($cfg) + '|' + $leak + '|' + [string]$env:RESTORE_TEST_KEEP) + "`n")
'@
$env:AGENT_MENU_ANCESTRY = $anc
$env:AGENT_MENU_OPEN_LINK = $opener
$env:RESTORE_TEST_LINK_LOG = $linkLog
$env:RESTORE_TEST_KEEP = 'kept'
function t([string]$Clock) { return "2026-11-20T$($Clock)Z" }
$W0 = @{ Pid = 900; Start = (t '06:00:00.125') }
$W1 = @{ Pid = 1000; Start = (t '08:00:00.250') }
$W2 = @{ Pid = 2000; Start = (t '10:00:00.500') }
# The tab shell's parent upward: a cmd.exe, then Warp (or none), then the desktop.
function Set-Ancestry($Warp) {
    $lines = @("8000`tcmd.exe`t" + (t '07:00:00.000'))
    if ($null -ne $Warp) { $lines += "$($Warp.Pid)`twarp.exe`t$($Warp.Start)" }
    $lines += "8001`texplorer.exe`t" + (t '05:00:00.000')
    Write-Text $anc (($lines -join "`n") + "`n")
}
function ConvertTo-StateOf($Warp) { return @{ Pid = [int64]$Warp.Pid; Start = $Warp.Start; StartMs = (ConvertTo-RestoreMs $Warp.Start) } }
$recKeys = 'version', 'session_id', 'harness', 'folder', 'entry', 'mode', 'first_start', 'last_start', 'last_start_source',
    'chat_pid', 'chat_start', 'warp_pid', 'warp_start', 'end', 'end_reason'
$script:recPid = 6000
function Write-Rec([string]$Id, [string]$Folder, [string]$First, $Warp, [hashtable]$Set = @{}) {
    $script:recPid++
    $r = [ordered]@{ version = 1; session_id = $Id; harness = 'claude'; folder = $Folder; entry = 'claude'; mode = $null
        first_start = $First; last_start = $First; last_start_source = 'startup'; chat_pid = $script:recPid; chat_start = $First
        warp_pid = $Warp.Pid; warp_start = $Warp.Start; end = $null; end_reason = $null }
    foreach ($k in $Set.Keys) { $r[$k] = $Set[$k] }
    if ($null -ne $r['end'] -and $null -eq $r['end_reason']) { $r['end_reason'] = 'other' }
    $lines = for ($i = 0; $i -lt $recKeys.Count; $i++) {
        $v = $r[$recKeys[$i]]
        $j = if ($null -eq $v) { 'null' } elseif ($v -is [int] -or $v -is [long]) { [string]$v } else { '"' + ([string]$v).Replace('\', '\\').Replace('"', '\"') + '"' }
        '  "{0}": {1}{2}' -f $recKeys[$i], $j, $(if ($i -lt $recKeys.Count - 1) { ',' } else { '' })
    }
    Write-Text (Join-Path $openChats "$Id.json") ("{`n" + ($lines -join "`n") + "`n}`n")
}
# A clean slate: no records, tab configs, state, locks or logs.
function Clear-Restore {
    Remove-Item -Recurse -Force -LiteralPath $openChats, $env:WARP_TAB_CONFIGS_DIR -ErrorAction SilentlyContinue
    Get-ChildItem -LiteralPath $env:AGENT_MENU_DIR -File -Filter 'restore-*' | Remove-Item -Force
    Remove-Item -LiteralPath $probeLog, $linkLog -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $openChats, $env:WARP_TAB_CONFIGS_DIR | Out-Null
}
function Get-Lines([string]$Path) { if (Test-Path -LiteralPath $Path) { return @([IO.File]::ReadAllLines($Path)) }; return @() }
function Get-TomlValue([string]$Text, [string]$Key) {
    $m = [regex]::Match($Text, '(?m)^' + $Key + ' = \[?"((?:[^"\\]|\\.)*)"')
    return ([regex]::Replace($m.Groups[1].Value, '\\(["\\])', '$1'))
}
$fa = Join-Path $rw 'work\a folder'; $fb = Join-Path $rw "work\it's b"; $fc = Join-Path $rw 'work\c'
New-Item -ItemType Directory -Force -Path $fa, $fb, $fc | Out-Null
# Two entries: claude, and claude-alt, an entry that signs in as another account, with a mode.
Write-Text (Join-Path $env:AGENT_MENU_DIR 'agents.yaml') (@(
    "claude:", "  args: --fixture-flag", "  new: claude {args}", "  resume: & '$probe' '$probeLog' claude {args} --resume",
    "claude-alt:", "  new: alt-launcher", "  resume: & '$probe' '$probeLog' alt-launcher --resume",
    "  mode: default", "  mode: alt.example/v1", "  alt.example/v1.resume: & '$probe' '$probeLog' alt-mode-launcher {args} --resume",
    "codex:", "  args: --no-daemon --fixture-codex", "  resume: & '$probe' '$probeLog' codex resume {args}"
) -join "`n")
$cfgR = Read-AgentConfig (Join-Path $env:AGENT_MENU_DIR 'agents.yaml')

# Fresh start or not: the stored Warp against the one above the tab shell.
Set-Ancestry $null
Report "restore-not-in-warp" ($null -eq (Get-FreshWarp $null)) ""
Set-Ancestry $W2
$f = Get-FreshWarp $null
Report "restore-fresh-no-state" (($null -ne $f) -and ($f.Pid -eq 2000) -and ($f.Start -ceq $W2.Start) -and ($f.StartMs -eq (ConvertTo-RestoreMs $W2.Start))) "$($f.Pid) $($f.Start)"
$f = Get-FreshWarp (ConvertTo-StateOf $W1)
Report "restore-fresh-earlier-warp" (($null -ne $f) -and ($f.Pid -eq 2000)) ""
Report "restore-not-fresh-same-warp" ($null -eq (Get-FreshWarp (ConvertTo-StateOf $W2))) ""
Report "restore-fresh-pid-reused" ($null -ne (Get-FreshWarp (ConvertTo-StateOf @{ Pid = 2000; Start = (t '08:00:00.250') }))) ""
Report "restore-not-fresh-whole-seconds" ($null -eq (Get-FreshWarp (ConvertTo-StateOf @{ Pid = 2000; Start = (t '10:00:00.000') }))) ""
Report "restore-running-needs-warp" (-not (Test-WarpRunning 8000 (ConvertTo-RestoreMs (t '07:00:00.000')))) ""
Remove-Item Env:\AGENT_MENU_ANCESTRY
$me = [Diagnostics.Process]::GetCurrentProcess()
Report "restore-running-live-lookup" ((-not (Test-WarpRunning $PID ([int64](($me.StartTime.ToUniversalTime().Ticks - 621355968000000000) / 10000)))) -and (-not (Test-WarpRunning 4000000000 0))) ""
$env:AGENT_MENU_ANCESTRY = $anc
Write-RestoreState $W2
$st = Read-RestoreState
Report "restore-state-round-trip" (($st.Pid -eq 2000) -and ($st.Start -ceq $W2.Start) -and ([IO.File]::ReadAllText((Get-RestoreStatePath)) -ceq "2000`t$($W2.Start)`n")) ([IO.File]::ReadAllText((Get-RestoreStatePath)))
Write-Text (Get-RestoreStatePath) 'not a state'
Report "restore-state-garbage" ($null -eq (Read-RestoreState)) ""
$lw = @{ Pid = 4242; StartMs = 123 }
Report "restore-lock-once" ((Enter-RestoreLock $lw) -and -not (Enter-RestoreLock $lw)) ""

# Three chats due back from the last Warp, one closed with its X before the quit, one running
# in this Warp already. The files sort in another order than the chats were first opened.
Clear-Restore
Write-RestoreState $W1
Write-Text (Join-Path $env:AGENT_MENU_DIR ('restore-1000-{0}.lock' -f (ConvertTo-RestoreMs $W1.Start))) ''
Write-Rec 'zz-a' $fa (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'mm-b' $fb (t '08:20:00.000') $W1 @{ entry = 'claude-alt'; mode = 'alt.example/v1'; end = (t '09:00:00.100') }
Write-Rec 'aa-c' $fc (t '08:30:00.000') $W1 @{ end = (t '09:00:00.200') }
Write-Rec 'x-closed' $fc (t '08:05:00.000') $W1 @{ end = (t '08:40:00.000') }
Write-Rec 'r-running' $fa (t '10:05:00.000') $W2
$runningText = [IO.File]::ReadAllText((Join-Path $openChats 'r-running.json'))
Write-Text (Join-Path $env:WARP_TAB_CONFIGS_DIR 'agent-menu-reopen-old.toml') 'a leftover'
Write-Text (Join-Path $env:WARP_TAB_CONFIGS_DIR 'claude.toml') 'a standing config'
$env:CLAUDE_CODE_CHILD_SESSION = '1'; $env:ANTHROPIC_FIXTURE_VALUE = 'x'
$sw = [Diagnostics.Stopwatch]::StartNew()
$first = Invoke-StartRestore $cfgR 6>$null
$elapsed = $sw.ElapsedMilliseconds
Report "restore-first-chat-here" (($first.Id -ceq 'zz-a') -and ($first.Dir -ceq $fa) -and ($first.Entry -ceq 'claude') -and ($first.Mode -ceq '') -and ($first.Line -ceq "& '$probe' '$probeLog' claude --fixture-flag --resume zz-a")) "$($first.Id) $($first.Dir) $($first.Line)"
$links = Get-Lines $linkLog
Report "restore-links-in-order" (($links -join "`n") -ceq "warp://tab_config/agent-menu-reopen-mm-b|True||kept`nwarp://tab_config/agent-menu-reopen-aa-c|True||kept") ($links -join ' | ')
Report "restore-links-1.5s-apart" ($elapsed -ge 1450) "$elapsed ms"
Report "restore-strip-put-back" (($env:CLAUDE_CODE_CHILD_SESSION -ceq '1') -and ($env:ANTHROPIC_FIXTURE_VALUE -ceq 'x')) ""
Remove-Item Env:\CLAUDE_CODE_CHILD_SESSION, Env:\ANTHROPIC_FIXTURE_VALUE
$st = Read-RestoreState
Report "restore-state-stored" (($st.Pid -eq 2000) -and ($st.Start -ceq $W2.Start)) "$($st.Pid) $($st.Start)"
$locks = @(Get-ChildItem -LiteralPath $env:AGENT_MENU_DIR -Filter 'restore-*.lock' | ForEach-Object { $_.Name })
Report "restore-lock-kept-old-cleared" (($locks -join ',') -ceq ('restore-2000-{0}.lock' -f (ConvertTo-RestoreMs $W2.Start))) ($locks -join ',')
$recs = (Get-ChildItem -LiteralPath $openChats -Filter '*.json' | ForEach-Object { $_.BaseName } | Sort-Object) -join ','
$aText = [IO.File]::ReadAllText((Join-Path $openChats 'zz-a.json'))
Report "restore-pruned-once" (($recs -ceq 'aa-c,mm-b,r-running,zz-a') -and ($aText -match '"end": null,') -and ([IO.File]::ReadAllText((Join-Path $openChats 'r-running.json')) -ceq $runningText)) $recs
$tabNames = (Get-ChildItem -LiteralPath $env:WARP_TAB_CONFIGS_DIR | ForEach-Object { $_.Name } | Sort-Object) -join ','
Report "restore-tab-configs-written" ($tabNames -ceq 'agent-menu-reopen-aa-c.toml,agent-menu-reopen-mm-b.toml,claude.toml') $tabNames
$bPath = Join-Path $env:WARP_TAB_CONFIGS_DIR 'agent-menu-reopen-mm-b.toml'
$bText = [IO.File]::ReadAllText($bPath)
$bCmd = Get-TomlValue $bText 'commands'
$q = { param($s) "'" + $s.Replace("'", "''") + "'" }
$wantB = "Remove-Item -LiteralPath $(& $q $bPath) -ErrorAction SilentlyContinue; Set-Location -LiteralPath $(& $q $fb) -ErrorAction Stop; " +
    "`$env:AGENT_MENU_ENTRY = 'claude-alt'; `$env:AGENT_MENU_MODE = 'alt.example/v1'; & '$probe' '$probeLog' alt-mode-launcher --resume mm-b; " +
    "Remove-Item Env:\AGENT_MENU_ENTRY, Env:\AGENT_MENU_MODE -ErrorAction SilentlyContinue"
Report "restore-config-command" ($bCmd -ceq $wantB) $bCmd
Report "restore-config-deletes-itself-first" ($bCmd.StartsWith("Remove-Item -LiteralPath $(& $q $bPath) ")) ""
Report "restore-config-fields" (((Get-TomlValue $bText 'name') -ceq "it's b") -and ((Get-TomlValue $bText 'directory') -ceq $fb) -and ($bText -match '(?m)^\[\[panes\]\]$') -and ($bText -match '(?m)^type = "terminal"$')) $bText
$bytes = [IO.File]::ReadAllBytes($bPath)
Report "restore-config-no-bom" (-not ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB)) ""
# Each config's command, run as a Warp tab runs it, against the probe.
$cCmd = Get-TomlValue ([IO.File]::ReadAllText((Join-Path $env:WARP_TAB_CONFIGS_DIR 'agent-menu-reopen-aa-c.toml'))) 'commands'
foreach ($cmd in @($bCmd, $cCmd)) { Push-Location; try { Invoke-Expression $cmd } finally { Pop-Location } }
$ran = Get-Lines $probeLog
Report "restore-config-runs" (($ran -join "`n") -ceq "$fb|claude-alt|alt.example/v1|alt-mode-launcher --resume mm-b`n$fc|claude||claude --fixture-flag --resume aa-c") ($ran -join ' | ')
Report "restore-config-gone-after-run" (@(Get-ChildItem -LiteralPath $env:WARP_TAB_CONFIGS_DIR -Filter 'agent-menu-reopen-*').Count -eq 0) ""
Report "restore-config-markers-cleared" ((-not $env:AGENT_MENU_ENTRY) -and (-not $env:AGENT_MENU_MODE)) ""
# A further tab: the stored Warp is this one, so the normal menu, and nothing else opens.
Report "restore-further-tab-normal-menu" (($null -eq (Invoke-StartRestore $cfgR 6>$null)) -and ((Get-Lines $linkLog).Count -eq 2)) ""

# The menu itself: -NoLaunch prints the plan and changes nothing; a real start reopens the
# others and runs the first chat's resume line in its own tab, with the markers.
$menu = Join-Path $scripts 'agent-menu.ps1'
function New-ThreeDue {
    Clear-Restore
    Write-RestoreState $W1
    Write-Rec 'zz-a' $fa (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
    Write-Rec 'mm-b' $fb (t '08:20:00.000') $W1 @{ entry = 'claude-alt'; mode = 'alt.example/v1'; end = (t '09:00:00.100') }
    Write-Rec 'aa-c' $fc (t '08:30:00.000') $W1 @{ end = (t '09:00:00.200') }
}
New-ThreeDue
$before = (Get-ChildItem -LiteralPath $openChats | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join '|'
$out = @(& $menu claude -NoLaunch 6>&1 | ForEach-Object { "$_" })
$want = @("agent-menu: would reopen in a new tab, in ${fb}: & '$probe' '$probeLog' alt-mode-launcher --resume mm-b",
    "agent-menu: would reopen in a new tab, in ${fc}: & '$probe' '$probeLog' claude --fixture-flag --resume aa-c",
    "agent-menu: would run, in ${fa}:", "  & '$probe' '$probeLog' claude --fixture-flag --resume zz-a")
Report "restore-menu-nolaunch-plan" (($out -join "`n") -ceq ($want -join "`n")) ($out -join ' | ')
$after = (Get-ChildItem -LiteralPath $openChats | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join '|'
Report "restore-menu-nolaunch-changes-nothing" (($before -ceq $after) -and ((Read-RestoreState).Pid -eq 1000) -and ((Get-Lines $linkLog).Count -eq 0) -and (@(Get-ChildItem -LiteralPath $env:AGENT_MENU_DIR -Filter 'restore-*.lock').Count -eq 0) -and -not (Test-Path (Join-Path $env:AGENT_MENU_DIR 'restore-log.txt'))) ""
Push-Location
try { & $menu claude 6>$null } finally { Pop-Location }
$ran = Get-Lines $probeLog
Report "restore-menu-runs-first-chat" ((($ran -join "`n") -ceq "$fa|claude||claude --fixture-flag --resume zz-a") -and ((Get-Lines $linkLog).Count -eq 2) -and ((Read-RestoreState).Pid -eq 2000)) (($ran + (Get-Lines $linkLog)) -join ' | ')
Report "restore-menu-markers-cleared" ((-not $env:AGENT_MENU_ENTRY) -and (-not $env:AGENT_MENU_MODE)) ""
# Each chat reopened moves to the new Warp at once (the reopen stamp), before its own
# SessionStart, and the restore is logged: one block, a line per record, no folder.
$stamps = @(foreach ($n in 'zz-a', 'mm-b', 'aa-c') {
    $j = [IO.File]::ReadAllText((Join-Path $openChats "$n.json")) | ConvertFrom-Json
    "$($n):$($j.warp_pid):$($j.warp_start):$($j.last_start_source):$($null -eq $j.end):$($null -eq $j.end_reason):$($j.last_start -gt $j.first_start)" })
$wantStamps = @(foreach ($n in 'zz-a', 'mm-b', 'aa-c') { "$($n):2000:$($W2.Start):reopen:True:True:True" })
Report "restore-stamps-reopened" (($stamps -join '|') -ceq ($wantStamps -join '|')) ($stamps -join ' | ')
$logLines = Get-Lines (Join-Path $env:AGENT_MENU_DIR 'restore-log.txt')
$logIds = @($logLines | Where-Object { $_.StartsWith("`t") } | ForEach-Object { $f = $_ -split "`t"; "$($f[1]):$($f[3])" })
Report "restore-log-written" (($logLines.Count -eq 10) -and ($logLines[0] -match '^restore \d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z warp 2000$') -and (($logIds -join ',') -ceq 'zz-a:due,mm-b:due,aa-c:due') -and -not (($logLines -join "`n").Contains($rw))) ($logLines -join ' | ')
# The restore's own steps in the last block, each `<step> <time> <what>`, the time dropped here.
function Get-LogSteps {
    $lines = Get-Lines (Join-Path $env:AGENT_MENU_DIR 'restore-log.txt')
    $from = 0
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i].StartsWith('restore ')) { $from = $i } }
    $out = @()
    for ($i = $from + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i].StartsWith("`t")) { continue }
        $m = [regex]::Match($lines[$i], '^(\S+) \d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z (.*)$')
        if ($m.Success) { $out += "$($m.Groups[1].Value) $($m.Groups[2].Value)" } else { $out += "BAD $($lines[$i])" }
    }
    return , $out
}
$steps = Get-LogSteps
Report "restore-log-normal-path" (($steps -join '|') -ceq 'probe Local\WarpStable_SingleInstance not-probed|path normal|link mm-b|link aa-c|here zz-a|done stamped=zz-a,mm-b,aa-c warp=2000 recorded=2000') ($steps -join ' | ')

# The first restore (no state stored yet) brings back only the Warp that closed last; the due
# chats of older Warps are pruned.
Clear-Restore
Write-Rec 'o-1' $fa (t '06:10:00.000') $W0 @{ end = (t '07:00:00.000') }
Write-Rec 'o-2' $fb (t '06:20:00.000') $W0 @{ end = (t '07:00:00.100') }
Write-Rec 'p-1' $fc (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'p-2' $fa (t '08:20:00.000') $W1 @{ end = (t '09:00:00.050') }
$first = Invoke-StartRestore $cfgR 6>$null
$recs = (Get-ChildItem -LiteralPath $openChats -Filter '*.json' | ForEach-Object { $_.BaseName } | Sort-Object) -join ','
Report "restore-first-run-latest-only" (($first.Id -ceq 'p-1') -and ((Get-Lines $linkLog) -join '|') -ceq 'warp://tab_config/agent-menu-reopen-p-2|True||kept') "$($first.Id) | $((Get-Lines $linkLog) -join '|')"
Report "restore-first-run-older-pruned" (($recs -ceq 'p-1,p-2') -and ((Read-RestoreState).Pid -eq 2000)) $recs

# Nothing due: no tab opens and the menu shows; the start is still stored.
Clear-Restore
Write-RestoreState $W1
Write-Rec 'r-now' $fa (t '10:05:00.000') $W2
Report "restore-nothing-due" (($null -eq (Invoke-StartRestore $cfgR 6>$null)) -and ((Get-Lines $linkLog).Count -eq 0) -and ((Read-RestoreState).Pid -eq 2000)) ""
Clear-Restore
Write-RestoreState $W1
Report "restore-no-records" (($null -eq (Invoke-StartRestore $cfgR 6>$null)) -and ((Get-Lines $linkLog).Count -eq 0)) ""

# Codex chats beside a Claude Code chat: Codex sends no SessionEnd when Warp closes, so its open
# chats have none; one ended inside Codex earlier stays closed; the lone Claude end is the quit.
# Each Codex chat comes back through the codex entry's resume line with its id, in its folder.
Clear-Restore
Write-RestoreState $W1
$cx = @{ harness = 'codex'; entry = 'codex' }
Write-Rec 'cx-1' $fb (t '08:10:00.000') $W1 $cx
Write-Rec 'cl-2' $fa (t '08:20:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'cx-3' $fc (t '08:30:00.000') $W1 $cx
Write-Rec 'cx-exited' $fc (t '08:05:00.000') $W1 ($cx + @{ end = (t '08:40:00.000') })
$first = Invoke-StartRestore $cfgR 6>$null
Report "restore-codex-first-chat-here" (($first.Id -ceq 'cx-1') -and ($first.Dir -ceq $fb) -and ($first.Entry -ceq 'codex') -and ($first.Line -ceq "& '$probe' '$probeLog' codex resume --no-daemon --fixture-codex cx-1")) "$($first.Id) $($first.Dir) $($first.Line)"
Report "restore-codex-links" (((Get-Lines $linkLog) -join "`n") -ceq "warp://tab_config/agent-menu-reopen-cl-2|True||kept`nwarp://tab_config/agent-menu-reopen-cx-3|True||kept") ((Get-Lines $linkLog) -join ' | ')
$cmds = foreach ($n in 'cl-2', 'cx-3') { Get-TomlValue ([IO.File]::ReadAllText((Join-Path $env:WARP_TAB_CONFIGS_DIR "agent-menu-reopen-$n.toml"))) 'commands' }
foreach ($cmd in $cmds) { Push-Location; try { Invoke-Expression $cmd } finally { Pop-Location } }
Report "restore-codex-config-runs" (((Get-Lines $probeLog) -join "`n") -ceq "$fa|claude||claude --fixture-flag --resume cl-2`n$fc|codex||codex resume --no-daemon --fixture-codex cx-3") ((Get-Lines $probeLog) -join ' | ')
$recs = (Get-ChildItem -LiteralPath $openChats -Filter '*.json' | ForEach-Object { $_.BaseName } | Sort-Object) -join ','
Report "restore-codex-exited-pruned" ($recs -ceq 'cl-2,cx-1,cx-3') $recs

# A chat whose folder is gone, or whose entry is gone from agents.yaml, is left out with a
# message and stays due for the next fresh start.
Clear-Restore
Write-RestoreState $W1
Write-Rec 'g-gone' (Join-Path $rw 'work\deleted') (t '08:10:00.000') $W1 @{ end = (t '09:00:00.000') }
Write-Rec 'h-noentry' $fa (t '08:20:00.000') $W1 @{ entry = 'gone-entry'; end = (t '09:00:00.100') }
Write-Rec 'i-ok' $fc (t '08:30:00.000') $W1 @{ end = (t '09:00:00.200') }
$msgs = @()
$first = Invoke-StartRestore $cfgR 6>&1 | ForEach-Object { if ($_ -is [System.Management.Automation.InformationRecord]) { $script:msgs += "$_" } else { $_ } }
Report "restore-skips-what-cannot-come-back" (($first.Id -ceq 'i-ok') -and ((Get-Lines $linkLog).Count -eq 0) -and (($msgs -join '|') -like '*not reopening chat g-gone: its folder*no longer exists*') -and (($msgs -join '|') -like "*not reopening chat h-noentry: agents.yaml has no 'gone-entry' entry*")) ($msgs -join ' | ')
$dueNext = & { param($d) . $d; @(Get-DueChats @(Read-OpenChats) 3000 (ConvertTo-EpochMs '2026-11-20T12:00:00.750Z')) | ForEach-Object { $_.session_id } } (Join-Path $scripts 'restore-due.ps1')
Report "restore-left-out-stays-due" ((@($dueNext) -join ',') -ceq 'g-gone,h-noentry,i-ok') (@($dueNext) -join ',')

# Two menu tabs starting at the same moment: exactly one restores.
New-ThreeDue
$race = Join-Path $rw 'race.ps1'
Write-Text $race @'
param([string]$Scripts, [string]$Ready, [string]$Go, [string]$Out)
. (Join-Path $Scripts 'agent-config.ps1')
. (Join-Path $Scripts 'restore-open.ps1')
$cfg = Read-AgentConfig (Join-Path $env:AGENT_MENU_DIR 'agents.yaml')
[IO.File]::WriteAllText($Ready, 'ready')
while (-not [IO.File]::Exists($Go)) { Start-Sleep -Milliseconds 2 }
$r = Invoke-StartRestore $cfg 6>$null
[IO.File]::WriteAllText($Out, $(if ($null -ne $r) { $r.Id } else { 'menu' }))
'@
$go = Join-Path $rw 'go'
$procs = foreach ($n in 1, 2) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo 'powershell.exe', ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$race`" `"$scripts`" `"$rw\ready$n`" `"$go`" `"$rw\out$n`"")
    $psi.UseShellExecute = $false
    [System.Diagnostics.Process]::Start($psi)
}
$deadline = [DateTime]::UtcNow.AddSeconds(60)
while (-not ((Test-Path "$rw\ready1") -and (Test-Path "$rw\ready2")) -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 20 }
Write-Text $go 'go'
foreach ($p in $procs) { [void]$p.WaitForExit(60000) }
$outs = (@("$rw\out1", "$rw\out2") | ForEach-Object { if (Test-Path $_) { [IO.File]::ReadAllText($_) } else { 'none' } } | Sort-Object) -join ','
Report "restore-two-tabs-one-restores" (($outs -ceq 'menu,zz-a') -and ((Get-Lines $linkLog).Count -eq 2)) "$outs | $((Get-Lines $linkLog) -join ' | ')"

# One window: a simulated split. CHATS_WARP_LOCK names a test mutex in place of Warp's lock and
# CHATS_WARP_PROCESSES stands in for the Warp processes (this tab's Warp 2000 and its
# crash-recovery child). The split opener records each link as the stub does, and on the first
# one plays the Warp that link started: it takes the test mutex (unless RESTORE_TEST_SPLIT is
# no-lock) and, for new-warp and dies, adds Warp 3000 (started now) and its own child to the
# processes; for dies, that Warp lets the lock go again at the second link. CHATS_WARP_LOCK has
# a {channel} in it, so each channel has its own test mutex; the restore probes only Stable's.
$splitOpener = Join-Path $rw 'split-opener.ps1'
Write-Text $splitOpener @'
& $env:RESTORE_TEST_STUB $args[0]
$global:RestoreTestCalls++
if ($null -eq $global:RestoreTestB) {
    $global:RestoreTestB = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture)
    if ($env:RESTORE_TEST_SPLIT -ne 'no-lock') { $global:RestoreTestMutex = New-Object System.Threading.Mutex($false, $env:CHATS_WARP_LOCK.Replace('{channel}', 'Stable')) }
    if ($env:RESTORE_TEST_SPLIT -eq 'new-warp' -or $env:RESTORE_TEST_SPLIT -eq 'dies') {
        [IO.File]::AppendAllText($env:CHATS_WARP_PROCESSES, "3000`twarp.exe`t8001`t$($global:RestoreTestB)`n3001`twarp.exe`t3000`t$($global:RestoreTestB)`n")
    }
} elseif ($env:RESTORE_TEST_SPLIT -eq 'dies' -and $global:RestoreTestCalls -eq 2 -and $null -ne $global:RestoreTestMutex) {
    $global:RestoreTestMutex.Dispose(); $global:RestoreTestMutex = $null
}
'@
$warpProcs = Join-Path $rw 'warp-processes.tsv'
function Reset-Split([string]$Mode) {
    if ($null -ne $global:RestoreTestMutex) { $global:RestoreTestMutex.Dispose(); $global:RestoreTestMutex = $null }
    if ($null -ne $global:RestoreTestOther) { $global:RestoreTestOther.Dispose(); $global:RestoreTestOther = $null }
    $global:RestoreTestB = $null; $global:RestoreTestCalls = 0
    $env:RESTORE_TEST_SPLIT = $Mode
    Write-Text $warpProcs ("2000`twarp.exe`t8001`t$($W2.Start)`n2001`twarp.exe`t2000`t$($W2.Start)`n")
    New-ThreeDue
}
$env:RESTORE_TEST_STUB = $opener
$env:AGENT_MENU_OPEN_LINK = $splitOpener
$env:CHATS_WARP_LOCK = "Local\agent-menu-test-lock-{channel}-$PID-$([guid]::NewGuid().ToString('N'))"
$stableLock = $env:CHATS_WARP_LOCK.Replace('{channel}', 'Stable')
$env:CHATS_WARP_PROCESSES = $warpProcs
Set-Ancestry $W2
function Get-Stamp([string]$Id) { $j = [IO.File]::ReadAllText((Join-Path $openChats "$Id.json")) | ConvertFrom-Json; return "$($Id):$($j.warp_pid):$($j.warp_start):$($j.last_start_source)" }
function Invoke-Captured([scriptblock]$Block) {
    $script:capMsgs = @()
    $r = & $Block 6>&1 | ForEach-Object { if ($_ -is [System.Management.Automation.InformationRecord]) { $script:capMsgs += "$_" } else { $_ } }
    return $r
}

# Some Warp holds the lock (the test mutex is held before the restore): today's restore.
Reset-Split 'new-warp'
$global:RestoreTestMutex = New-Object System.Threading.Mutex($false, $stableLock)
$global:RestoreTestB = 'held before'     # the opener plays no new Warp
Report "restore-split-probe" (-not (Test-LinkStartsNewWarp)) ""
$first = Invoke-StartRestore $cfgR 6>$null
Report "restore-lock-held-first-chat-here" (($first.Id -ceq 'zz-a') -and (((Get-Lines $linkLog) -join '|') -ceq 'warp://tab_config/agent-menu-reopen-mm-b|True||kept|warp://tab_config/agent-menu-reopen-aa-c|True||kept') -and ((Read-RestoreState).Pid -eq 2000)) "$($first.Id) | $((Get-Lines $linkLog) -join ' | ')"
$steps = Get-LogSteps
Report "restore-log-lock-held" (($steps -join '|') -ceq "probe $stableLock held|path normal|link mm-b|link aa-c|here zz-a|done stamped=zz-a,mm-b,aa-c warp=2000 recorded=2000") ($steps -join ' | ')

# No Warp holds the lock: every chat goes by link, the first one first, into the Warp the first
# link started; that Warp is stored and every chat stamped into it; this tab runs none of them.
Reset-Split 'new-warp'
Report "restore-split-probe-no-holder" (Test-LinkStartsNewWarp) ""
$env:CLAUDE_CODE_CHILD_SESSION = '1'
$first = Invoke-Captured { Invoke-StartRestore $cfgR }
Remove-Item Env:\CLAUDE_CODE_CHILD_SESSION
$bStart = ConvertTo-RestoreIso (ConvertTo-RestoreMs $global:RestoreTestB)
Report "restore-split-this-tab-runs-none" (($null -eq $first) -and (($capMsgs -join '|') -match 'this tab runs none of them') -and (($capMsgs -join '|') -match 'Warp process 3000')) ($capMsgs -join ' | ')
Report "restore-split-all-by-link-in-order" (((Get-Lines $linkLog) -join "`n") -ceq "warp://tab_config/agent-menu-reopen-zz-a|True||kept`nwarp://tab_config/agent-menu-reopen-mm-b|True||kept`nwarp://tab_config/agent-menu-reopen-aa-c|True||kept") ((Get-Lines $linkLog) -join ' | ')
$st = Read-RestoreState
Report "restore-split-new-warp-stored" (($st.Pid -eq 3000) -and ($st.Start -ceq $bStart)) "$($st.Pid) $($st.Start) want $bStart"
$stamps = @(foreach ($n in 'zz-a', 'mm-b', 'aa-c') { Get-Stamp $n })
Report "restore-split-stamped-into-new-warp" (($stamps -join '|') -ceq ((@('zz-a', 'mm-b', 'aa-c') | ForEach-Object { "$($_):3000:$($bStart):reopen" }) -join '|')) ($stamps -join ' | ')
$steps = Get-LogSteps
Report "restore-log-split-path" (($steps -join '|') -ceq "probe $stableLock not-held|path split|link zz-a|wait held warp=3000|reprobe held|link mm-b|reprobe held|link aa-c|done stamped=zz-a,mm-b,aa-c warp=3000 recorded=3000") ($steps -join ' | ')
$aCmd = Get-TomlValue ([IO.File]::ReadAllText((Join-Path $env:WARP_TAB_CONFIGS_DIR 'agent-menu-reopen-zz-a.toml'))) 'commands'
Push-Location; try { Invoke-Expression $aCmd } finally { Pop-Location }
Report "restore-split-first-config-runs" (((Get-Lines $probeLog) -join '|') -ceq "$fa|claude||claude --fixture-flag --resume zz-a") ((Get-Lines $probeLog) -join ' | ')
# A menu tab opened in the new Warp does not restore again.
Set-Ancestry @{ Pid = 3000; Start = $bStart }
Report "restore-split-new-warp-tab-normal-menu" (($null -eq (Get-FreshWarp (Read-RestoreState))) -and ($null -eq (Invoke-StartRestore $cfgR 6>$null)) -and ((Get-Lines $linkLog).Count -eq 3)) ""
Set-Ancestry $W2

# The new Warp takes the lock but cannot be told apart (it is not in the process table): all go
# by link still, and the state and the stamps stay with this tab's Warp.
Reset-Split 'lock-only'
$script:NewWarpWaitMs = 300
$first = Invoke-Captured { Invoke-StartRestore $cfgR }
$stamps = @(foreach ($n in 'zz-a', 'mm-b', 'aa-c') { Get-Stamp $n })
Report "restore-split-unknown-warp" (($null -eq $first) -and ((Get-Lines $linkLog).Count -eq 3) -and ((Read-RestoreState).Pid -eq 2000) -and (($stamps -join '|') -ceq ((@('zz-a', 'mm-b', 'aa-c') | ForEach-Object { "$($_):2000:$($W2.Start):reopen" }) -join '|')) -and (($capMsgs -join '|') -match 'another Warp window')) (($stamps + $capMsgs) -join ' | ')

# No Warp takes the lock after the first link: the first chat is not stamped (its link may have
# opened nothing), the others are not sent (each would start yet another Warp), and all stay due.
Reset-Split 'no-lock'
$first = Invoke-Captured { Invoke-StartRestore $cfgR }
$script:NewWarpWaitMs = 15000
$stamps = @(foreach ($n in 'zz-a', 'mm-b', 'aa-c') { Get-Stamp $n })
$wantStamps = "zz-a:1000:$($W1.Start):startup|mm-b:1000:$($W1.Start):startup|aa-c:1000:$($W1.Start):startup"
Report "restore-split-no-lock-stops" (($null -eq $first) -and (((Get-Lines $linkLog) -join '|') -ceq 'warp://tab_config/agent-menu-reopen-zz-a|True||kept') -and (($stamps -join '|') -ceq $wantStamps) -and ((Read-RestoreState).Pid -eq 2000) -and (($capMsgs -join '|') -match 'chat zz-a was sent, but no Warp took') -and (($capMsgs -join '|') -match 'may not have opened') -and (($capMsgs -join '|') -match 'all 3 chat\(s\) stay due') -and -not (($capMsgs -join '|') -match 'this tab runs none')) (($stamps + $capMsgs + (Get-Lines $linkLog)) -join ' | ')
$steps = Get-LogSteps
Report "restore-log-no-lock-stop" (($steps -join '|') -match ('^' + [regex]::Escape("probe $stableLock not-held|path split|link zz-a|wait not-held after ") + '[0-9.]+' + [regex]::Escape(' s|done stamped=- warp=- recorded=2000') + '$')) ($steps -join ' | ')

# The new Warp lets the lock go partway (it died): the probe before the next link finds no
# holder, so the unsent chat is not sent and stays due; the ones sent are stamped.
Reset-Split 'dies'
$first = Invoke-Captured { Invoke-StartRestore $cfgR }
$bStart = ConvertTo-RestoreIso (ConvertTo-RestoreMs $global:RestoreTestB)
$stamps = @(foreach ($n in 'zz-a', 'mm-b', 'aa-c') { Get-Stamp $n })
$wantStamps = "zz-a:3000:$($bStart):reopen|mm-b:3000:$($bStart):reopen|aa-c:1000:$($W1.Start):startup"
Report "restore-split-lock-lost-stops" (($null -eq $first) -and (((Get-Lines $linkLog) -join '|') -ceq 'warp://tab_config/agent-menu-reopen-zz-a|True||kept|warp://tab_config/agent-menu-reopen-mm-b|True||kept') -and (($stamps -join '|') -ceq $wantStamps) -and (($capMsgs -join '|') -match 'no longer holds the single-instance lock, so the other 1 chat\(s\) are not reopened now')) (($stamps + $capMsgs + (Get-Lines $linkLog)) -join ' | ')
$steps = Get-LogSteps
Report "restore-log-lock-lost-stop" (($steps -join '|') -ceq "probe $stableLock not-held|path split|link zz-a|wait held warp=3000|reprobe held|link mm-b|reprobe not-held|done stamped=zz-a,mm-b warp=3000 recorded=3000") ($steps -join ' | ')

# Another channel's Warp (Preview) holds its own lock and Stable's is free: a warp:// link
# still starts a new Stable Warp, so the restore takes the split path.
Reset-Split 'new-warp'
$global:RestoreTestOther = New-Object System.Threading.Mutex($false, $env:CHATS_WARP_LOCK.Replace('{channel}', 'Preview'))
$probeAll = Test-WarpLinkLock
$first = Invoke-Captured { Invoke-StartRestore $cfgR }
Report "restore-split-other-channel-held" ($probeAll -and ($null -eq $first) -and ((Get-Lines $linkLog).Count -eq 3) -and ((Get-Lines $linkLog)[0] -like 'warp://tab_config/agent-menu-reopen-zz-a|*') -and ((Read-RestoreState).Pid -eq 3000)) (($capMsgs + (Get-Lines $linkLog)) -join ' | ')

# -DryRun (the menu's -NoLaunch) says every chat would go by link and changes nothing.
Reset-Split 'new-warp'
$before = (Get-ChildItem -LiteralPath $openChats | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join '|'
$first = Invoke-Captured { Invoke-StartRestore $cfgR -DryRun }
$after = (Get-ChildItem -LiteralPath $openChats | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join '|'
Report "restore-split-dry-run" (($null -eq $first) -and ($before -ceq $after) -and ((Get-Lines $linkLog).Count -eq 0) -and ((Read-RestoreState).Pid -eq 1000) -and (($capMsgs -join '|') -match 'every chat would open there by link') -and (@($capMsgs | Where-Object { $_ -like 'agent-menu: would reopen in a new tab*' }).Count -eq 3)) ($capMsgs -join ' | ')
Reset-Split ''
Remove-Item Env:\CHATS_WARP_LOCK, Env:\CHATS_WARP_PROCESSES, Env:\RESTORE_TEST_SPLIT, Env:\RESTORE_TEST_STUB -ErrorAction SilentlyContinue
$env:AGENT_MENU_OPEN_LINK = $opener

# The strip on its own: removed inside, put back after, even when the block throws.
$env:CLAUDE_FIXTURE_X = '1'; $env:ANTHROPIC_FIXTURE_Y = '2'
$inside = Invoke-WithoutAgentEnv { "$(Test-Path Env:\CLAUDE_FIXTURE_X)|$(Test-Path Env:\ANTHROPIC_FIXTURE_Y)|$(Test-Path Env:\RESTORE_TEST_KEEP)" }
try { Invoke-WithoutAgentEnv { throw 'fixture failure' } } catch { }
Report "restore-strip-env" (($inside -ceq 'False|False|True') -and ($env:CLAUDE_FIXTURE_X -ceq '1') -and ($env:ANTHROPIC_FIXTURE_Y -ceq '2')) $inside
# The menu's quick check before it loads restore-open.ps1 (taken from agent-menu.ps1): the
# stored process id with its start time, to 2 s, against the live process table.
$menuAst = [System.Management.Automation.Language.Parser]::ParseFile($menu, [ref]$null, [ref]$null)
$quick = $menuAst.Find({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq 'Test-RestoredWarpRunning' }, $true)
Invoke-Expression $quick.Extent.Text
Remove-Item Env:\AGENT_MENU_ANCESTRY
$meStart = [Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime()
function Set-StateText([string]$Text) { Write-Text (Get-RestoreStatePath) $Text }
Set-StateText ("$PID`t" + $meStart.AddMilliseconds(1500).ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture) + "`n"); $q1 = Test-RestoredWarpRunning
Set-StateText ("$PID`t" + $meStart.AddSeconds(5).ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture) + "`n"); $q2 = Test-RestoredWarpRunning
Set-StateText ("4000000000`t" + $meStart.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture) + "`n"); $q3 = Test-RestoredWarpRunning
Set-StateText 'not a state'; $q4 = Test-RestoredWarpRunning
Remove-Item -LiteralPath (Get-RestoreStatePath); $q5 = Test-RestoredWarpRunning
$env:AGENT_MENU_ANCESTRY = $anc
Set-StateText ("$PID`t" + $meStart.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture) + "`n"); $q6 = Test-RestoredWarpRunning
Report "restore-menu-quick-check" ("$q1|$q2|$q3|$q4|$q5|$q6" -ceq 'True|False|False|False|False|False') "$q1|$q2|$q3|$q4|$q5|$q6"

# The gone sweep at menu start (Start-GoneSweep, on a background runspace; Receive-GoneSweep
# waits for it before the menu exits), against a stand-in process table: the caller under
# Warp 2000, whose chat s-dead is gone and s-live runs. With the ancestry injected and no table,
# it marks nothing and asks for no live process table.
$env:AGENT_MENU_DIR = Join-Path $rw 'sweep-menu'
$openChats = Join-Path $env:AGENT_MENU_DIR 'open-chats'
New-Item -ItemType Directory -Force -Path $openChats | Out-Null
Write-Rec 's-dead' $fa (t '10:10:00.000') $W2
Write-Rec 's-live' $fb (t '10:11:00.000') $W2 @{ chat_pid = 7002 }
$sweepTable = Join-Path $rw 'sweep-table.txt'
Write-Text $sweepTable ((@("9000`t8000`tpowershell.exe`t$(t '10:30:00.000')`tpowershell -File agent-menu.ps1", "8000`t2000`tcmd.exe`t$(t '10:29:00.000')`tcmd",
    "2000`t1`twarp.exe`t$($W2.Start)`twarp.exe", "7002`t2000`tclaude.exe`t$(t '10:11:00.000')`tclaude") -join "`n") + "`n")
$sweepBefore = [IO.File]::ReadAllText((Join-Path $openChats 's-dead.json'))
Receive-GoneSweep (Start-GoneSweep)
$noTable = ([IO.File]::ReadAllText((Join-Path $openChats 's-dead.json'))) -ceq $sweepBefore
$env:AGENT_MENU_RECORD_PROCESSES = $sweepTable
$started = Start-GoneSweep
Receive-GoneSweep $started
Remove-Item Env:\AGENT_MENU_RECORD_PROCESSES
$dead = [IO.File]::ReadAllText((Join-Path $openChats 's-dead.json')) | ConvertFrom-Json
$live = [IO.File]::ReadAllText((Join-Path $openChats 's-live.json')) | ConvertFrom-Json
Report "menu-sweep-needs-the-table" $noTable ""
Report "menu-sweep-marks-gone" (($dead.end_reason -ceq 'gone') -and ($null -ne $dead.end) -and ($null -eq $live.end) -and ($null -eq $started.Shell)) "$($dead.end_reason) $($dead.end) $($live.end)"
Remove-Item Env:\CLAUDE_FIXTURE_X, Env:\ANTHROPIC_FIXTURE_Y, Env:\AGENT_MENU_OPEN_LINK, Env:\RESTORE_TEST_LINK_LOG, Env:\RESTORE_TEST_KEEP
$env:AGENT_MENU_DIR = $menuDirBefore; $env:WARP_TAB_CONFIGS_DIR = $tabsBefore; $env:AGENT_MENU_ANCESTRY = $noWarp

# --- 5. Setup, against temp folders only.
$tabs = $env:WARP_TAB_CONFIGS_DIR
$env:AGENT_MENU_DIR = Join-Path $WorkDir "menu2"
$installedMenu = Join-Path $env:AGENT_MENU_DIR "agent-menu.ps1"
$newConfig = Join-Path $env:AGENT_MENU_DIR "agents.yaml"
function Write-Standing([string]$name, [string]$command) {
    $enc = ($command -replace '\\', '\\') -replace '"', '\"'
    Write-Text (Join-Path $tabs "$name.toml") "name = `"$name`"`n`n[[panes]]`nid = `"main`"`ntype = `"terminal`"`ncommands = [`"$enc`"]`n"
}
Write-Standing 'claude' 'claude --fixture-flag'
Write-Standing 'codex' "codex $quoted"
Write-Standing 'claude-resume' 'claude --fixture-flag --resume'
$before = [System.IO.File]::ReadAllText((Join-Path $tabs 'claude.toml'))
$setup = Join-Path $scripts "setup.ps1"

$msg = (& $setup -Check) -join "`n"
$unchanged = (-not (Test-Path $newConfig)) -and (-not (Test-Path $installedMenu)) -and ([System.IO.File]::ReadAllText((Join-Path $tabs 'claude.toml')) -ceq $before)
Report "setup-check-changes-nothing" ($unchanged -and ($msg -like "*check only*")) $msg
Report "setup-check-reports-flags" (($msg -like "*launches 'codex' with flags: $quoted*") -and ($msg -like "*claude-resume.toml is redundant*")) $msg

$msg = (& $setup -CarryArgs -ProjectsRoot 'D:\fixture root') -join "`n"
$cfg = Read-AgentConfig $newConfig
Report "setup-created-config" ((Test-Path $newConfig) -and ((Get-ProjectsRoot $cfg) -ceq 'D:\fixture root')) $msg
Report "setup-template-starts-home" (((Get-HomeEntries $cfg) | ForEach-Object { $_.Key }) -join ',' -ceq 'home,resume,project') ""
Report "setup-carried-args" (((Get-AgentCommand $cfg 'codex' 'resume') -ceq "codex resume $quoted") -and ((Get-AgentCommand $cfg 'claude' 'new') -ceq 'claude --fixture-flag')) (Get-AgentCommand $cfg 'codex' 'resume')
Report "setup-installed-scripts" ((Test-Path $installedMenu) -and (Test-Path (Join-Path $env:AGENT_MENU_DIR 'agent-config.ps1')) -and (Test-Path (Join-Path $env:AGENT_MENU_DIR 'restore-record.ps1')) -and (Test-Path (Join-Path $env:AGENT_MENU_DIR 'restore-due.ps1')) -and (Test-Path (Join-Path $env:AGENT_MENU_DIR 'restore-open.ps1'))) ""
$bytes = [System.IO.File]::ReadAllBytes((Join-Path $tabs 'claude.toml'))
Report "setup-tab-config-no-bom" (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) ""
$m = [regex]::Match([System.IO.File]::ReadAllText((Join-Path $tabs 'codex.toml')), '(?m)^commands = \["((?:[^"\\]|\\.)*)"\]')
$tabCmd = $m.Groups[1].Value -replace '\\(["\\])', '$1'
Report "setup-tab-command" ($tabCmd -ceq "& '$installedMenu' codex") $tabCmd
$printed = Invoke-Expression "$tabCmd -Print new"
Report "setup-tab-command-runs-menu" ($printed -ceq "codex $quoted") "$printed"
Report "setup-kept-resume-file" (Test-Path (Join-Path $tabs 'claude-resume.toml')) ""
$backups = @(Get-ChildItem -LiteralPath (Join-Path $env:AGENT_MENU_DIR 'backup') -Filter 'claude.*.toml')
Report "setup-backed-up-old-tab" (($backups.Count -eq 1) -and ([System.IO.File]::ReadAllText($backups[0].FullName) -ceq $before)) ""

Add-Content -LiteralPath $newConfig -Value "# user edit"
$edited = [System.IO.File]::ReadAllText($newConfig)
$msg = (& $setup) -join "`n"
Report "setup-rerun-keeps-config" ([System.IO.File]::ReadAllText($newConfig) -ceq $edited) $msg
Report "setup-rerun-tab-current" ($msg -like "*claude.toml is current*") $msg

# Explicit -AgentArgs wins over -CarryArgs for its agent, and may be empty.
$env:AGENT_MENU_DIR = Join-Path $WorkDir "menu3"
Write-Standing 'claude' 'claude --fixture-flag'
Write-Standing 'codex' "codex $quoted"
$msg = (& $setup -CarryArgs -AgentArgs 'claude=--explicit-flag', 'codex=' -TabConfigsDir $tabs) -join "`n"
$cfg = Read-AgentConfig (Join-Path $env:AGENT_MENU_DIR "agents.yaml")
Report "setup-explicit-args" (((Get-AgentCommand $cfg 'claude' 'resume') -ceq 'claude --explicit-flag --resume') -and ((Get-AgentCommand $cfg 'codex' 'new') -ceq 'codex')) $msg
$msg = (& $setup -AgentArgs 'claude=--other') -join "`n"
Report "setup-explicit-args-existing-config" (($msg -like "*not applied*") -and ((Get-AgentCommand (Read-AgentConfig (Join-Path $env:AGENT_MENU_DIR "agents.yaml")) 'claude' 'new') -ceq 'claude --explicit-flag')) $msg

# --- 6. Self-refresh: a fake plugin cache with one folder per version.
$cmp = @(
    (Compare-PluginVersion '1.10.0' '1.9.9'), (Compare-PluginVersion '1.4.0' '1.4.0'), (Compare-PluginVersion '1.4' '1.4.0'),
    (Compare-PluginVersion 'v2.0.0' '1.99.99'), (Compare-PluginVersion '1.4.0-beta' '1.4.0'), (Compare-PluginVersion 'garbage' '1.4.0'),
    (Compare-PluginVersion '1.3.1' '1.4.0'), (Compare-PluginVersion '1.4.1' '1.4.0')
) -join '|'
Report "version-compare" ($cmp -ceq '1|0|0|1|0|0|-1|1') $cmp
function New-FakePlugin([string]$Dir, [string]$Version, [string]$Marker = '', [string]$Name = 'terminal') {
    if (Test-Path -LiteralPath $Dir) { Remove-Item -Recurse -Force -LiteralPath $Dir }
    New-Item -ItemType Directory -Force -Path (Join-Path $Dir '.claude-plugin'), (Join-Path $Dir 'skills\agent-menu') | Out-Null
    Write-Text (Join-Path $Dir '.claude-plugin\plugin.json') "{`n  `"name`": `"$Name`",`n  `"version`": `"$Version`"`n}`n"
    Copy-Item -Recurse -LiteralPath $scripts -Destination (Join-Path $Dir 'skills\agent-menu\scripts')
    Copy-Item -Recurse -LiteralPath (Join-Path $PSScriptRoot '..\templates') -Destination (Join-Path $Dir 'skills\agent-menu\templates')
    if ($Marker) {
        Add-Content -LiteralPath (Join-Path $Dir 'skills\agent-menu\scripts\agent-menu.ps1') -Value "# $Marker"
        Add-Content -LiteralPath (Join-Path $Dir 'skills\agent-menu\scripts\restore-record.ps1') -Value "# $Marker"
        Add-Content -LiteralPath (Join-Path $Dir 'skills\agent-menu\scripts\restore-due.ps1') -Value "# $Marker"
        Add-Content -LiteralPath (Join-Path $Dir 'skills\agent-menu\scripts\restore-open.ps1') -Value "# $Marker"
    }
}
function Get-Record { return (Read-AgentConfig (Join-Path $env:AGENT_MENU_DIR 'plugin-source.txt')).Top }
function Test-Marker([string]$m) { return [bool](Select-String -LiteralPath (Join-Path $env:AGENT_MENU_DIR 'agent-menu.ps1') -SimpleMatch $m -Quiet) }
$env:AGENT_MENU_DIR = Join-Path $WorkDir "menu4"
$cache = Join-Path $WorkDir "cache\terminal"
New-FakePlugin (Join-Path $cache '1.4.0') '1.4.0'
& (Join-Path $cache '1.4.0\skills\agent-menu\scripts\setup.ps1') -ProjectsRoot $root | Out-Null
$rec = Get-Record
Report "refresh-record-written" (($rec['plugin'] -ceq (Join-Path $cache '1.4.0')) -and ($rec['name'] -ceq 'terminal') -and ($rec['version'] -ceq '1.4.0')) (($rec.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ' ')
$installed = Join-Path $env:AGENT_MENU_DIR 'agent-menu.ps1'
$out = (@(& $installed claude -Entries) | ForEach-Object { ($_ -split "`t")[0] }) -join ','
Report "refresh-same-version-untouched" (($out -ceq 'home,resume,project') -and -not (Test-Marker 'marker-1.5.0')) $out
$cfgBefore = [System.IO.File]::ReadAllText((Join-Path $env:AGENT_MENU_DIR 'agents.yaml'))
New-FakePlugin (Join-Path $cache '1.5.0') '1.5.0' 'marker-1.5.0'
New-FakePlugin (Join-Path $cache '1.3.1') '1.3.1' 'marker-1.3.1'
$all = @(& $installed claude -Entries 6>&1 3>&1 2>&1)
$out = ($all | Where-Object { $_ -is [string] } | ForEach-Object { ($_ -split "`t")[0] }) -join ','
$rec = Get-Record
Report "refresh-newer-sibling" (($out -ceq 'home,resume,project') -and (Test-Marker 'marker-1.5.0') -and ($rec['plugin'] -ceq (Join-Path $cache '1.5.0')) -and ($rec['version'] -ceq '1.5.0')) "$out | $($rec['plugin']) $($rec['version'])"
Report "refresh-record-script" ([bool](Select-String -LiteralPath (Join-Path $env:AGENT_MENU_DIR 'restore-record.ps1') -SimpleMatch 'marker-1.5.0' -Quiet)) ""
Report "refresh-due-script" ([bool](Select-String -LiteralPath (Join-Path $env:AGENT_MENU_DIR 'restore-due.ps1') -SimpleMatch 'marker-1.5.0' -Quiet)) ""
Report "refresh-open-script" ([bool](Select-String -LiteralPath (Join-Path $env:AGENT_MENU_DIR 'restore-open.ps1') -SimpleMatch 'marker-1.5.0' -Quiet)) ""
Report "refresh-quiet"(@($all | Where-Object { $_ -isnot [string] }).Count -eq 0) (($all | Where-Object { $_ -isnot [string] }) -join ' | ')
Report "refresh-keeps-config" ([System.IO.File]::ReadAllText((Join-Path $env:AGENT_MENU_DIR 'agents.yaml')) -ceq $cfgBefore) ""
Report "refresh-env-cleared" (-not $env:AGENT_MENU_REFRESHED) ""
& $installed claude -Entries | Out-Null
Report "refresh-not-again" (@(Select-String -LiteralPath $installed -SimpleMatch 'marker-1.5.0').Count -eq 1) ""
Write-PluginSourceRecord $env:AGENT_MENU_DIR (Join-Path $cache '1.5.0') 'terminal' 'garbage'
New-FakePlugin (Join-Path $cache '1.6.0') '1.6.0' 'marker-1.6.0'
& $installed claude -Entries | Out-Null
Report "refresh-garbage-version" (-not (Test-Marker 'marker-1.6.0')) ""
Remove-Item -Recurse -Force (Join-Path $WorkDir "cache")
Write-PluginSourceRecord $env:AGENT_MENU_DIR (Join-Path $cache '1.5.0') 'terminal' '1.5.0'
$all = @(& $installed claude -Entries 6>&1 3>&1 2>&1)
$out = ($all | Where-Object { $_ -is [string] } | ForEach-Object { ($_ -split "`t")[0] }) -join ','
Report "refresh-source-gone" (($out -ceq 'home,resume,project') -and @($all | Where-Object { $_ -isnot [string] }).Count -eq 0) $out
$checkout = Join-Path $WorkDir "checkout"
New-FakePlugin $checkout '1.5.0'
Write-PluginSourceRecord $env:AGENT_MENU_DIR $checkout 'terminal' '1.5.0'
& $installed claude -Entries | Out-Null
Report "refresh-in-place-same" (-not (Test-Marker 'marker-in-place')) ""
New-FakePlugin $checkout '1.5.1' 'marker-in-place'
& $installed claude -Entries | Out-Null
Report "refresh-in-place-newer" ((Test-Marker 'marker-in-place') -and ((Get-Record)['version'] -ceq '1.5.1')) ""
$cache2 = Join-Path $WorkDir "cache2\x"
New-FakePlugin (Join-Path $cache2 '2.0.0') '2.0.0' 'marker-other' 'other'
New-FakePlugin (Join-Path $cache2 '1.0.0') '1.0.0'
Write-PluginSourceRecord $env:AGENT_MENU_DIR (Join-Path $cache2 '1.0.0') 'terminal' '1.0.0'
& $installed claude -Entries | Out-Null
Report "refresh-other-plugin-ignored" (-not (Test-Marker 'marker-other')) ""

foreach ($k in $saved.Keys) {
    if ($null -ne $saved[$k]) { Set-Item -Path "Env:\$k" -Value $saved[$k] } else { Remove-Item -Path "Env:\$k" -ErrorAction SilentlyContinue }
}
Remove-Item -Recurse -Force $WorkDir -ErrorAction SilentlyContinue
if ($failures -gt 0) { Write-Output "$failures FAILURE(S)"; exit 1 }
Write-Output "All $total cases passed."
