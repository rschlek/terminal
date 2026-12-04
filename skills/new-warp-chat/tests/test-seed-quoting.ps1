<#
.SYNOPSIS
  Seed-quoting regression tests for new-warp-chat.ps1 - the CommandLineToArgvW
  escaping is the fiddly part that has regressed before, so it gets a test.
  The second block covers launch-arg inheritance from the standing tab configs
  (inherit, inherit + -ExtraArgs, explicit override, -Resume, quoted-flag
  round-trip, missing-config fallback, WARP_TAB_CONFIGS_DIR, name collision).
  The third covers the agent menu's config (agents.yaml) and the resolution
  order explicit > agents.yaml > standing tab config > documented default,
  including -Resume for claude and codex with no -resume.toml present. The
  fourth covers -StartIn: the tab changes to the folder (spaces, quotes, $,
  backtick, brackets, a curly apostrophe) before the command runs. The fifth
  covers the open-chat record's marker (AGENT_MENU_ENTRY, AGENT_MENU_MODE).
  The sixth covers -Entry and -Mode (the block's line used whole, the mode's own
  line, an unlisted mode dropped, a missing block falling back). The last
  launches once against a stub opener (AGENT_MENU_OPEN_LINK): no CLAUDE* or
  ANTHROPIC* variable reaches the link, and the caller's are back afterwards.

.DESCRIPTION
  For each edge-case seed, the harness runs the launcher with -NoLaunch, decodes
  the tab command out of the generated TOML, and EXECUTES it in this PowerShell
  5.1 session - exactly what a Warp pane does with commands[0] - with the CLI
  swapped for a probe script that records the argv it actually received. A case
  passes when the probe got the seed back as ONE argument, byte-identical to the
  original (after the launcher's documented newline-collapse + trim). The
  Remove-Item prefix runs too, so the config self-delete is exercised each case.

  MUST run under Windows PowerShell 5.1 - the quoting bug under test is 5.1's
  native-exe argument passing. Run: powershell -File test-seed-quoting.ps1
#>
[CmdletBinding()]
param(
    [string]$WorkDir = (Join-Path $env:TEMP ("nwc-tests-" + [guid]::NewGuid().ToString("N").Substring(0, 8)))
)
$ErrorActionPreference = "Stop"
if ($PSVersionTable.PSVersion.Major -ne 5) {
    throw "These tests must run under Windows PowerShell 5.1 (the quoting behavior under test); got $($PSVersionTable.PSVersion)"
}

$launcher = Join-Path $PSScriptRoot "..\scripts\new-warp-chat.ps1"
if ($WorkDir -match '\s') { throw "WorkDir must not contain spaces (keeps the probe invocation quote-free): $WorkDir" }
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$cfgDir = Join-Path $WorkDir "tab_configs"
# Never read the user's real agent menu config: point AGENT_MENU_DIR at a temp
# folder that holds no agents.yaml until the third block writes one.
$savedAgentMenuDir = $env:AGENT_MENU_DIR
$agentMenuDir = Join-Path $WorkDir "agent-menu"
$env:AGENT_MENU_DIR = $agentMenuDir
# The tab commands run in this process and set the open-chat record's markers; put them back at the end.
$savedMarkers = @{ AGENT_MENU_ENTRY = $env:AGENT_MENU_ENTRY; AGENT_MENU_MODE = $env:AGENT_MENU_MODE }

# The probe stands in for the launched CLI: it records how many args it received
# and each arg verbatim, one per line (seeds are single-line by the time they are
# passed - the launcher collapses newlines - so lines are a safe delimiter).
$probe = Join-Path $WorkDir "probe.ps1"
@'
$out = $args[0]
$rest = @()
if ($args.Count -gt 1) { $rest = $args[1..($args.Count - 1)] }
$lines = @("COUNT=$($rest.Count)") + $rest
[System.IO.File]::WriteAllLines($out, $lines)
'@ | Set-Content -Path $probe -Encoding Ascii

$cases = @(
    @{ Name = "plain";              Seed = 'echo hello test tab, then you may exit' }
    @{ Name = "interior-dquotes";   Seed = 'say "hello world" twice' }
    @{ Name = "trailing-dquote";    Seed = 'end with a quote "' }
    @{ Name = "backslash-quote";    Seed = 'literal \" backslash-quote and \\" a doubled run' }
    @{ Name = "plain-backslashes";  Seed = 'path C:\temp\dir and a trailing one C:\' }
    @{ Name = "bare-trailing-bslash"; Seed = 'C:\temp\' }  # no whitespace -> PS passes it unquoted; must NOT be doubled
    @{ Name = "dollar-subexpr";     Seed = 'cost is $5, $HOME must survive, and so must $(Get-Date)' }
    @{ Name = "backticks";          Seed = 'back`tick, a `n escape, and `"' }
    @{ Name = "single-quotes";      Seed = "it's got 'single quotes' inside" }
    @{ Name = "kitchen-sink";       Seed = @'
mix "dq" 'sq' $var `bt` \" and a backslash tail\
'@ }
    @{ Name = "multiline-collapse"; Seed = "line one`r`nline two`nline three" }
    # PS 5.1 drops an empty '' native-exe argument, so the launcher treats an
    # empty seed as no seed at all - the probe must see zero arguments.
    @{ Name = "empty-seed";         Seed = ''; ExpectNoArg = $true }
)

function Decode-TomlCommand([string]$cfgPath) {
    $line = (Get-Content -LiteralPath $cfgPath -Encoding UTF8) | Where-Object { $_ -match '^commands = \["(.*)"\]$' } | Select-Object -First 1
    if (-not $line) { throw "no commands line in $cfgPath" }
    # Invert the launcher's TOML escaping in one left-to-right pass:
    # encoded \\ -> \ and \" -> "
    ([regex]::Match($line, '^commands = \["(.*)"\]$').Groups[1].Value) -replace '\\(\\|")', '$1'
}

$failures = 0
$i = 0
foreach ($case in $cases) {
    $i++
    $seedFile = Join-Path $WorkDir "seed$i.txt"
    $outFile  = Join-Path $WorkDir "out$i.txt"
    [System.IO.File]::WriteAllText($seedFile, $case.Seed, (New-Object System.Text.UTF8Encoding($false)))

    & $launcher -TabName "nwc-test" -LaunchCmd powershell `
        -LaunchArgs "-NoProfile -ExecutionPolicy Bypass -File $probe $outFile" `
        -SeedFile $seedFile -TabConfigsDir $cfgDir -NoLaunch | Out-Null

    $cfgPath = Join-Path $cfgDir "nwc-test.toml"
    $tabCmd = Decode-TomlCommand $cfgPath

    # Execute the tab command exactly as the Warp pane would (PS 5.1 input line).
    Invoke-Expression $tabCmd

    $expected = ($case.Seed -replace "[\r\n]+", " ").Trim()
    $lines = [System.IO.File]::ReadAllLines($outFile)
    $got = if ($lines.Count -gt 1) { $lines[1] } else { $null }
    if ($case.ExpectNoArg) {
        $ok = ($lines[0] -eq "COUNT=0") -and (-not (Test-Path $cfgPath)) -and (-not (Test-Path $seedFile))
        $expected = "<no argument>"
    } else {
        $ok = ($lines[0] -eq "COUNT=1") -and ($got -ceq $expected) -and (-not (Test-Path $cfgPath)) -and (-not (Test-Path $seedFile))
    }

    if ($ok) {
        Write-Output ("PASS  {0}" -f $case.Name)
    } else {
        $failures++
        Write-Output ("FAIL  {0}" -f $case.Name)
        Write-Output ("      argv:     {0}" -f $lines[0])
        Write-Output ("      expected: <{0}>" -f $expected)
        Write-Output ("      got:      <{0}>" -f $got)
        if (Test-Path $cfgPath)  { Write-Output "      config was NOT self-deleted" }
        if (Test-Path $seedFile) { Write-Output "      seed file was NOT cleaned up" }
    }
}

# No-seed case: the tab command must carry no trailing argument at all.
$i++
$outFile = Join-Path $WorkDir "out$i.txt"
& $launcher -TabName "nwc-test" -LaunchCmd powershell `
    -LaunchArgs "-NoProfile -ExecutionPolicy Bypass -File $probe $outFile" `
    -TabConfigsDir $cfgDir -NoLaunch | Out-Null
$tabCmd = Decode-TomlCommand (Join-Path $cfgDir "nwc-test.toml")
Invoke-Expression $tabCmd
$lines = [System.IO.File]::ReadAllLines($outFile)
if ($lines[0] -eq "COUNT=0") { Write-Output "PASS  no-seed" } else { $failures++; Write-Output "FAIL  no-seed ($($lines[0]))" }


# ---------------------------------------------------------------------------
# Launch-arg inheritance: with -LaunchArgs omitted the launcher must take the
# args from the standing <tab_configs>\<cmd>.toml (or <cmd>-resume.toml under
# -Resume), strip the leading command name, and pass the rest through VERBATIM -
# the same TOML round-trip and PS 5.1 argv guarantees as the seed. The standing
# config stands in for the user's own Warp tab config on a real machine; the launch
# command is `powershell` so the probe can record what actually arrived.
# ---------------------------------------------------------------------------
$total = $cases.Count + 1
$probeBase = "-NoProfile -ExecutionPolicy Bypass -File $probe"

function Write-StandingConfig([string]$name, [string]$command) {
    $enc  = ($command -replace '\\', '\\') -replace '"', '\"'
    $toml = "# standing tab config (test fixture)`nname = `"$name`"`n`n[[panes]]`nid = `"main`"`ntype = `"terminal`"`ncommands = [`"$enc`"]`n"
    $path = Join-Path $cfgDir "$name.toml"
    [System.IO.File]::WriteAllText($path, $toml, (New-Object System.Text.UTF8Encoding($false)))
    return $path
}
function Report([string]$name, [bool]$ok, [string]$detail) {
    $script:total++
    if ($ok) { Write-Output ("PASS  {0}" -f $name) }
    else     { $script:failures++; Write-Output ("FAIL  {0}" -f $name); if ($detail) { Write-Output ("      {0}" -f $detail) } }
}
function Run-Inherit([hashtable]$launcherArgs, [string]$outFile) {
    $cfg = Join-Path $cfgDir "nwc-test.toml"
    $msg = & $launcher -TabName "nwc-test" -LaunchCmd powershell -TabConfigsDir $cfgDir -NoLaunch @launcherArgs
    $cmd = Decode-TomlCommand $cfg
    Invoke-Expression $cmd
    return @{ Msg = ($msg -join "`n"); Cmd = $cmd; Lines = [System.IO.File]::ReadAllLines($outFile); CfgGone = -not (Test-Path $cfg) }
}

# 1. inherited args: standing powershell.toml carries flags after the probe;
#    the launcher must strip only the command name and pass the flags + seed.
$i++; $outFile = Join-Path $WorkDir "out$i.txt"; $seedFile = Join-Path $WorkDir "seed$i.txt"
[System.IO.File]::WriteAllText($seedFile, 'say "hi" $there', (New-Object System.Text.UTF8Encoding($false)))
$flags = "--fixture-flag --profile 'work profile' --trailing"
$standing = Write-StandingConfig "powershell" "powershell $probeBase $outFile $flags"
$r = Run-Inherit @{ SeedFile = $seedFile } $outFile
$ok = ($r.Lines[0] -eq "COUNT=5") -and ($r.Lines[1] -ceq '--fixture-flag') -and ($r.Lines[3] -ceq 'work profile') -and
      ($r.Lines[2] -ceq '--profile') -and ($r.Lines[4] -ceq '--trailing') -and ($r.Lines[5] -ceq 'say "hi" $there') -and
      ($r.Cmd -like "*$flags 'say*") -and ($r.Msg -like "*inherited from $standing*") -and
      $r.CfgGone -and (Test-Path $standing)
Report "inherited-args" $ok ("argv: " + ($r.Lines -join ' | ') + "`n      msg: " + $r.Msg)

# 2. inherited + -ExtraArgs: the caller's additions land AFTER the inherited set,
#    before the seed, and the inherited set is untouched.
$i++; $outFile = Join-Path $WorkDir "out$i.txt"; $seedFile = Join-Path $WorkDir "seed$i.txt"
[System.IO.File]::WriteAllText($seedFile, 'go', (New-Object System.Text.UTF8Encoding($false)))
Write-StandingConfig "powershell" "powershell $probeBase $outFile --fixture-flag" | Out-Null
$r = Run-Inherit @{ SeedFile = $seedFile; ExtraArgs = "-C C:\work\proj" } $outFile
$ok = ($r.Lines[0] -eq "COUNT=4") -and ($r.Lines[1] -ceq '--fixture-flag') -and ($r.Lines[2] -ceq '-C') -and
      ($r.Lines[3] -ceq 'C:\work\proj') -and ($r.Lines[4] -ceq 'go') -and ($r.Msg -like "*ExtraArgs appended*") -and $r.CfgGone
Report "inherited-plus-extra" $ok ("argv: " + ($r.Lines -join ' | '))

# 3. explicit -LaunchArgs wins: the standing config exists but must be ignored.
$i++; $outFile = Join-Path $WorkDir "out$i.txt"
Write-StandingConfig "powershell" "powershell $probeBase $outFile --must-not-appear" | Out-Null
$r = Run-Inherit @{ LaunchArgs = "$probeBase $outFile --explicit" } $outFile
$ok = ($r.Lines[0] -eq "COUNT=1") -and ($r.Lines[1] -ceq '--explicit') -and ($r.Msg -like "*nothing inherited*") -and $r.CfgGone
Report "explicit-launchargs-wins" $ok ("argv: " + ($r.Lines -join ' | '))

# 4. resume variant: -Resume reads <cmd>-resume.toml; its subcommand + flags are
#    kept verbatim and the caller's session id rides in via -ExtraArgs.
$i++; $outFile = Join-Path $WorkDir "out$i.txt"
$standingResume = Write-StandingConfig "powershell-resume" "powershell $probeBase $outFile resume --fixture-flag"
$r = Run-Inherit @{ Resume = $true; ExtraArgs = "sess-123" } $outFile
$ok = ($r.Lines[0] -eq "COUNT=3") -and ($r.Lines[1] -ceq 'resume') -and ($r.Lines[2] -ceq '--fixture-flag') -and
      ($r.Lines[3] -ceq 'sess-123') -and ($r.Msg -like "*inherited from $standingResume*") -and $r.CfgGone -and (Test-Path $standingResume)
Report "inherited-resume" $ok ("argv: " + ($r.Lines -join ' | ') + "`n      msg: " + $r.Msg)

# 5. TOML round-trip of a standing config that carries escaped double quotes
#    (the `--config 'key="value"'` shape): the generated tab command must hold
#    the flag text verbatim. Static check - not executed.
$i++
$quoted = "--fixture-flag --config 'effort=`"high`"'"
Write-StandingConfig "powershell" "powershell $quoted" | Out-Null
& $launcher -TabName "nwc-test" -LaunchCmd powershell -TabConfigsDir $cfgDir -NoLaunch | Out-Null
$cmd = Decode-TomlCommand (Join-Path $cfgDir "nwc-test.toml")
Report "inherited-quoted-roundtrip" ($cmd -clike "*; powershell $quoted") ("cmd: $cmd")
Remove-Item -LiteralPath (Join-Path $cfgDir "nwc-test.toml") -ErrorAction SilentlyContinue

# 6. missing standing config -> documented defaults (no extra flags; a resume
#    keeps only what resume needs), and the launcher says so.
#    Static: decode the config rather than launch a real CLI.
$i++; $seedFile = Join-Path $WorkDir "seed$i.txt"
[System.IO.File]::WriteAllText($seedFile, 'hi', (New-Object System.Text.UTF8Encoding($false)))
$msg = (& $launcher -TabName "nwc-test" -LaunchCmd claude -TabConfigsDir $cfgDir -SeedFile $seedFile -NoLaunch) -join "`n"
$cmd = Decode-TomlCommand (Join-Path $cfgDir "nwc-test.toml")
$ok = ($cmd -clike "*; claude 'hi'") -and ($msg -like "*no standing tab config*") -and ($msg -like "*documented default*")
Report "missing-config-fallback" $ok ("cmd: $cmd`n      msg: $msg")
$msg = (& $launcher -TabName "nwc-test" -LaunchCmd codex -Resume -ExtraArgs "sess-9" -TabConfigsDir $cfgDir -NoLaunch) -join "`n"
$cmd = Decode-TomlCommand (Join-Path $cfgDir "nwc-test.toml")
Report "missing-config-fallback-resume" (($cmd -clike "*; codex resume sess-9") -and ($msg -like "*documented default*")) ("cmd: $cmd")
Remove-Item -LiteralPath (Join-Path $cfgDir "nwc-test.toml") -ErrorAction SilentlyContinue

# 7. WARP_TAB_CONFIGS_DIR overrides the default dir when -TabConfigsDir is omitted
#    (both where the throwaway config is written and where the standing one is read).
$i++
$envDir = Join-Path $WorkDir "envcfg"
New-Item -ItemType Directory -Force -Path $envDir | Out-Null
$envStanding = Join-Path $envDir "claude.toml"
[System.IO.File]::WriteAllText($envStanding, "name = `"claude`"`n[[panes]]`nid = `"main`"`ntype = `"terminal`"`ncommands = [`"claude --from-env`"]`n", (New-Object System.Text.UTF8Encoding($false)))
$env:WARP_TAB_CONFIGS_DIR = $envDir
try {
    $msg = (& $launcher -TabName "nwc-test" -LaunchCmd claude -NoLaunch) -join "`n"
} finally {
    Remove-Item Env:\WARP_TAB_CONFIGS_DIR -ErrorAction SilentlyContinue
}
$envCfg = Join-Path $envDir "nwc-test.toml"
$ok = (Test-Path $envCfg) -and ((Decode-TomlCommand $envCfg) -clike "*; claude --from-env") -and ($msg -like "*inherited from $envStanding*")
Report "env-var-tab-configs-dir" $ok ("msg: $msg")

# 8. The throwaway tab may never be named after a standing config (it self-deletes).
$threw = $false
try { & $launcher -TabName "powershell" -LaunchCmd powershell -TabConfigsDir $cfgDir -NoLaunch | Out-Null } catch { $threw = $true }
Report "tabname-collision-guard" ($threw -and (Test-Path $standing)) ""


# ---------------------------------------------------------------------------
# The agent menu's config: with -LaunchArgs omitted, the <cmd> block's `new`
# line (`resume` under -Resume) in <AGENT_MENU_DIR>\agents.yaml wins over the
# standing tab config; a missing block falls through to the standing config,
# then to the documented defaults. Values are taken verbatim to end of line.
# ---------------------------------------------------------------------------
New-Item -ItemType Directory -Force -Path $agentMenuDir | Out-Null
$agentsYaml = Join-Path $agentMenuDir "agents.yaml"
function Write-AgentsYaml([string]$text) {
    [System.IO.File]::WriteAllText($agentsYaml, $text, (New-Object System.Text.UTF8Encoding($false)))
}
function Get-TabCommand([hashtable]$launcherArgs) {
    $msg = & $launcher -TabName "nwc-test" -TabConfigsDir $cfgDir -NoLaunch @launcherArgs
    $cfg = Join-Path $cfgDir "nwc-test.toml"
    $cmd = Decode-TomlCommand $cfg
    Remove-Item -LiteralPath $cfg -ErrorAction SilentlyContinue
    return @{ Msg = ($msg -join "`n"); Cmd = $cmd }
}
$quotedArgs = "--fixture-flag --model fixture-model --config 'effort=`"high`"'"

# 9. agents.yaml beats the standing config (executed: the probe records argv).
$i++; $outFile = Join-Path $WorkDir "out$i.txt"; $seedFile = Join-Path $WorkDir "seed$i.txt"
[System.IO.File]::WriteAllText($seedFile, 'say "hi"', (New-Object System.Text.UTF8Encoding($false)))
Write-StandingConfig "powershell" "powershell $probeBase $outFile --must-not-appear" | Out-Null
Write-AgentsYaml "powershell:`n  args: --from-config 'two words'`n  new: powershell $probeBase $outFile {args}`n"
$r = Run-Inherit @{ SeedFile = $seedFile } $outFile
$ok = ($r.Lines[0] -eq "COUNT=3") -and ($r.Lines[1] -ceq '--from-config') -and ($r.Lines[2] -ceq 'two words') -and
      ($r.Lines[3] -ceq 'say "hi"') -and ($r.Msg -like "*inherited from $agentsYaml ('powershell' block, 'new' line)*") -and $r.CfgGone
Report "config-beats-standing" $ok ("argv: " + ($r.Lines -join ' | ') + "`n      msg: " + $r.Msg)

# 10. -Resume uses the block's `resume` line, subcommand first, the session id
#     appended after the flags (executed), with no powershell-resume.toml present.
$i++; $outFile = Join-Path $WorkDir "out$i.txt"
Remove-Item -LiteralPath (Join-Path $cfgDir "powershell-resume.toml") -ErrorAction SilentlyContinue
Write-AgentsYaml "powershell:`n  args: --from-config`n  new: powershell {args}`n  resume: powershell $probeBase $outFile resume {args}`n"
$r = Run-Inherit @{ Resume = $true; ExtraArgs = "sess-123" } $outFile
$ok = ($r.Lines[0] -eq "COUNT=3") -and ($r.Lines[1] -ceq 'resume') -and ($r.Lines[2] -ceq '--from-config') -and
      ($r.Lines[3] -ceq 'sess-123') -and ($r.Msg -like "*'resume' line*") -and $r.CfgGone
Report "config-resume-executed" $ok ("argv: " + ($r.Lines -join ' | ') + "`n      msg: " + $r.Msg)

# 11. The shipped shape for both agents, -resume.toml files absent: codex keeps
#     `resume` before the flags, claude puts --resume after them; the quoted
#     --config value round-trips verbatim. Static checks of the tab command.
Write-AgentsYaml (@(
    "projects_root: C:\fixture\root", "",
    "claude:", "  args: --fixture-flag", "  new: claude {args}", "  resume: claude {args} --resume", "",
    "codex:", "  args: $quotedArgs", "  new: codex {args}", "  resume: codex resume {args}", "  resume_all: codex resume --all {args}"
) -join "`n")
Remove-Item -LiteralPath (Join-Path $cfgDir "claude-resume.toml"), (Join-Path $cfgDir "codex-resume.toml") -ErrorAction SilentlyContinue
$r = Get-TabCommand @{ LaunchCmd = "codex" }
Report "config-codex-new-quoted" ($r.Cmd -clike "*; codex $quotedArgs") ("cmd: " + $r.Cmd)
$r = Get-TabCommand @{ LaunchCmd = "codex"; Resume = $true; ExtraArgs = "sess-9" }
Report "config-codex-resume" (($r.Cmd -clike "*; codex resume $quotedArgs sess-9") -and ($r.Msg -like "*'codex' block, 'resume' line*")) ("cmd: " + $r.Cmd)
$r = Get-TabCommand @{ LaunchCmd = "claude" }
Report "config-claude-new" ($r.Cmd -clike "*; claude --fixture-flag") ("cmd: " + $r.Cmd)
$r = Get-TabCommand @{ LaunchCmd = "claude"; Resume = $true; ExtraArgs = "sess-8" }
Report "config-claude-resume" ($r.Cmd -clike "*; claude --fixture-flag --resume sess-8") ("cmd: " + $r.Cmd)

# 12. Explicit -LaunchArgs still wins over agents.yaml.
$r = Get-TabCommand @{ LaunchCmd = "codex"; LaunchArgs = "--explicit" }
Report "explicit-beats-config" (($r.Cmd -clike "*; codex --explicit") -and ($r.Msg -like "*nothing inherited*")) ("cmd: " + $r.Cmd)

# 13. Empty args: {args} and the space before it disappear.
Write-AgentsYaml "claude:`n  args:`n  new: claude {args}`n  resume: claude {args} --resume`n"
$r = Get-TabCommand @{ LaunchCmd = "claude"; Resume = $true }
Report "config-empty-args" ($r.Cmd -clike "*; claude --resume") ("cmd: " + $r.Cmd)

# 14. No block for the command: fall through to the standing tab config.
Write-StandingConfig "claude" "claude --from-standing" | Out-Null
Write-AgentsYaml "codex:`n  new: codex {args}`n"
$r = Get-TabCommand @{ LaunchCmd = "claude" }
Report "config-no-block-falls-to-standing" (($r.Cmd -clike "*; claude --from-standing") -and ($r.Msg -like "*inherited from*claude.toml*")) ("cmd: " + $r.Cmd)
Remove-Item -LiteralPath (Join-Path $cfgDir "claude.toml") -ErrorAction SilentlyContinue

# 15. A block whose line runs another command is skipped (warning), then the
#     documented default applies when no standing config exists either.
Write-AgentsYaml "claude:`n  new: wrapper claude {args}`n"
$r = Get-TabCommand @{ LaunchCmd = "claude"; WarningAction = "SilentlyContinue" }
Report "config-wrong-command-skipped" (($r.Cmd -clike "*; claude") -and ($r.Msg -like "*documented default*")) ("cmd: " + $r.Cmd + "`n      msg: " + $r.Msg)

# 16. The menu-only new_project line is ignored: the launcher still uses `new`.
Write-AgentsYaml "claude:`n  args: --fixture-flag`n  new_project: claude {args} `"Create a new project in this folder.`"`n  new: claude {args}`n"
$r = Get-TabCommand @{ LaunchCmd = "claude" }
Report "config-new-project-ignored" (($r.Cmd -clike "*; claude --fixture-flag") -and ($r.Msg -like "*'claude' block, 'new' line*")) ("cmd: " + $r.Cmd + "`n      msg: " + $r.Msg)

# ---------------------------------------------------------------------------
# -StartIn: the tab changes to the folder before it runs the command. Executed:
# a probe records its working folder (PowerShell starts a native exe in the
# current location) and its argv; folder names carry spaces, quotes, $, a
# backtick and brackets.
# ---------------------------------------------------------------------------
$probeCwd = Join-Path $WorkDir "probe-cwd.ps1"
@'
$lines = @("CWD=$((Get-Location).ProviderPath)", "COUNT=$($args.Count - 1)")
if ($args.Count -gt 1) { $lines += $args[1..($args.Count - 1)] }
[System.IO.File]::WriteAllLines($args[0], $lines)
'@ | Set-Content -Path $probeCwd -Encoding Ascii
$curly = [string][char]0x2019
$startCases = @(
    @{ Name = "startin-spaces-apostrophe"; Dir = "it's a `$dir with ``tick" }
    @{ Name = "startin-curly-apostrophe";  Dir = "it${curly}s here" }
    @{ Name = "startin-plain";             Dir = "plain" }
)
foreach ($sc in $startCases) {
    $i++; $outFile = Join-Path $WorkDir "out$i.txt"; $seedFile = Join-Path $WorkDir "seed$i.txt"
    $dir = Join-Path $WorkDir $sc.Dir
    [void][System.IO.Directory]::CreateDirectory($dir)
    [System.IO.File]::WriteAllText($seedFile, 'say "hi" there', (New-Object System.Text.UTF8Encoding($false)))
    $msg = & $launcher -TabName "nwc-test" -LaunchCmd powershell -LaunchArgs "-NoProfile -ExecutionPolicy Bypass -File $probeCwd $outFile" `
        -StartIn $dir -SeedFile $seedFile -TabConfigsDir $cfgDir -NoLaunch
    $cfg = Join-Path $cfgDir "nwc-test.toml"
    $cmd = Decode-TomlCommand $cfg
    Push-Location $WorkDir
    try { Invoke-Expression $cmd } finally { Pop-Location }
    $lines = [System.IO.File]::ReadAllLines($outFile, [System.Text.Encoding]::UTF8)
    $ok = ($lines[0] -ceq "CWD=$dir") -and ($lines[1] -eq "COUNT=1") -and ($lines[2] -ceq 'say "hi" there') -and
          (-not (Test-Path $cfg)) -and (-not (Test-Path $seedFile)) -and ($cmd -like "*; Set-Location -LiteralPath '*' -ErrorAction Stop; powershell *")
    Report $sc.Name $ok ("cwd: " + ($lines -join ' | ') + "`n      cmd: $cmd")
}

# Brackets: PowerShell 5.1 cannot start a native exe in a folder whose name has [ ],
# so this case records the location in-process, with a function as the command.
$i++; $outFile = Join-Path $WorkDir "out$i.txt"
$dir = Join-Path $WorkDir "brackets [x] it's"
[void][System.IO.Directory]::CreateDirectory($dir)
function probe-here { [System.IO.File]::WriteAllText($outFile, (Get-Location).ProviderPath) }
& $launcher -TabName "nwc-test" -LaunchCmd probe-here -LaunchArgs "" -StartIn $dir -TabConfigsDir $cfgDir -NoLaunch | Out-Null
$cmd = Decode-TomlCommand (Join-Path $cfgDir "nwc-test.toml")
Push-Location $WorkDir
try { Invoke-Expression $cmd } finally { Pop-Location }
$got = [System.IO.File]::ReadAllText($outFile)
Report "startin-brackets" ($got -ceq $dir) ("got: $got`n      cmd: $cmd")

# Without -StartIn the tab command is unchanged: no Set-Location.
$r = Get-TabCommand @{ LaunchCmd = "claude"; LaunchArgs = "" }
Report "startin-absent-unchanged" (($r.Cmd -notlike "*Set-Location*") -and ($r.Cmd -clike "*-ErrorAction SilentlyContinue; claude")) ("cmd: " + $r.Cmd)

# -StartIn with an inherited resume line: the folder change comes before the resume.
Write-AgentsYaml "codex:`n  args: --fixture-flag`n  new: codex {args}`n  resume: codex resume {args}`n"
$r = Get-TabCommand @{ LaunchCmd = "codex"; Resume = $true; ExtraArgs = "sess-7"; StartIn = (Join-Path $WorkDir "plain") }
Report "startin-codex-resume" ($r.Cmd -clike ("*; Set-Location -LiteralPath '" + (Join-Path $WorkDir "plain") + "' -ErrorAction Stop; codex resume --fixture-flag sess-7")) ("cmd: " + $r.Cmd)

# A folder that does not exist is refused before anything is written.
Remove-Item -LiteralPath (Join-Path $cfgDir "nwc-test.toml") -ErrorAction SilentlyContinue
$threw = $false
try { & $launcher -TabName "nwc-test" -LaunchCmd claude -LaunchArgs "" -StartIn (Join-Path $WorkDir "no-such-dir") -TabConfigsDir $cfgDir -NoLaunch | Out-Null } catch { $threw = $true }
Report "startin-missing-folder-refused" ($threw -and -not (Test-Path (Join-Path $cfgDir "nwc-test.toml"))) ""

# ---------------------------------------------------------------------------
# The open-chat record's marker: the tab sets AGENT_MENU_ENTRY to the <cmd> block it
# launches from and clears AGENT_MENU_MODE; with no block both are cleared, so a marker
# inherited from the opening chat never reaches the new one. Executed: a probe records
# what the launched process sees.
# ---------------------------------------------------------------------------
$probeEnv = Join-Path $WorkDir "probe-env.ps1"
@'
[System.IO.File]::WriteAllText($args[0], "ENTRY=$env:AGENT_MENU_ENTRY|MODE=$env:AGENT_MENU_MODE")
'@ | Set-Content -Path $probeEnv -Encoding Ascii
function Invoke-MarkerTab([hashtable]$launcherArgs, [string]$outFile) {
    & $launcher -TabName "nwc-test" -LaunchCmd powershell -TabConfigsDir $cfgDir -NoLaunch @launcherArgs | Out-Null
    $cmd = Decode-TomlCommand (Join-Path $cfgDir "nwc-test.toml")
    $env:AGENT_MENU_ENTRY = "leaked"; $env:AGENT_MENU_MODE = "leaked-mode"
    Invoke-Expression $cmd
    return @{ Cmd = $cmd; Got = [System.IO.File]::ReadAllText($outFile) }
}
$i++; $outFile = Join-Path $WorkDir "out$i.txt"
Write-AgentsYaml "powershell:`n  args:`n  new: powershell -NoProfile -ExecutionPolicy Bypass -File $probeEnv $outFile`n"
$r = Invoke-MarkerTab @{} $outFile
Report "marker-entry-from-block" (($r.Got -ceq "ENTRY=powershell|MODE=") -and
    ($r.Cmd -clike "`$env:AGENT_MENU_ENTRY = 'powershell'; `$env:AGENT_MENU_MODE = ''; Remove-Item *")) ("got: " + $r.Got + "`n      cmd: " + $r.Cmd)
$i++; $outFile = Join-Path $WorkDir "out$i.txt"
Write-AgentsYaml "codex:`n  new: codex {args}`n"
$r = Invoke-MarkerTab @{ LaunchArgs = "-NoProfile -ExecutionPolicy Bypass -File $probeEnv $outFile" } $outFile
Report "marker-cleared-without-block" ($r.Got -ceq "ENTRY=|MODE=") ("got: " + $r.Got + "`n      cmd: " + $r.Cmd)
$i++; $outFile = Join-Path $WorkDir "out$i.txt"
Remove-Item -LiteralPath $agentsYaml -ErrorAction SilentlyContinue
$r = Invoke-MarkerTab @{ LaunchArgs = "-NoProfile -ExecutionPolicy Bypass -File $probeEnv $outFile" } $outFile
Report "marker-cleared-without-config" ($r.Got -ceq "ENTRY=|MODE=") ("got: " + $r.Got + "`n      cmd: " + $r.Cmd)

# ---------------------------------------------------------------------------
# -Entry and -Mode: the named block's line (the mode's own line when it sets one) is used
# whole, its command included, and the tab records that entry and mode. A mode the block
# does not list is dropped; a missing block falls back to <LaunchCmd>. Executed: the block's
# lines run the env probe in-process (`& '<probe>' '<out>'`), so the command is not the
# -LaunchCmd at all.
# ---------------------------------------------------------------------------
$outDefault = Join-Path $WorkDir "entry-default.txt"; $outPlan = Join-Path $WorkDir "entry-plan.txt"
Write-AgentsYaml (@(
    "work-acct:", "  new: & '$probeEnv' '$outDefault'", "  mode: default", "  mode: plan mode", "  plan mode.new: & '$probeEnv' '$outPlan'",
    "powershell:", "  new: powershell -NoProfile -ExecutionPolicy Bypass -File $probeEnv $outDefault"
) -join "`n")
function Invoke-EntryTab([hashtable]$launcherArgs) {
    Remove-Item -LiteralPath $outDefault, $outPlan -ErrorAction SilentlyContinue
    $p = @{ TabName = "nwc-test"; LaunchCmd = "claude"; TabConfigsDir = $cfgDir; NoLaunch = $true }
    foreach ($k in $launcherArgs.Keys) { $p[$k] = $launcherArgs[$k] }
    $msg = & $launcher @p 3>&1
    $cmd = Decode-TomlCommand (Join-Path $cfgDir "nwc-test.toml")
    $env:AGENT_MENU_ENTRY = "leaked"; $env:AGENT_MENU_MODE = "leaked-mode"
    Invoke-Expression $cmd
    $read = { param($p) if (Test-Path -LiteralPath $p) { [System.IO.File]::ReadAllText($p) } else { '<none>' } }
    return @{ Cmd = $cmd; Msg = (@($msg | ForEach-Object { "$_" }) -join "`n"); Default = (& $read $outDefault); Plan = (& $read $outPlan) }
}
$r = Invoke-EntryTab @{ Entry = "work-acct"; Mode = "plan mode" }
Report "entry-mode-line-whole" (($r.Plan -ceq "ENTRY=work-acct|MODE=plan mode") -and ($r.Default -ceq '<none>') -and
    ($r.Cmd -clike "`$env:AGENT_MENU_ENTRY = 'work-acct'; `$env:AGENT_MENU_MODE = 'plan mode'; Remove-Item *; & '$probeEnv' '$outPlan'") -and
    ($r.Msg -like "*('work-acct' block, mode 'plan mode', 'new' line, which runs '&')*")) ("plan: " + $r.Plan + "`n      cmd: " + $r.Cmd + "`n      msg: " + $r.Msg)
$r = Invoke-EntryTab @{ Entry = "work-acct" }
Report "entry-without-mode" (($r.Default -ceq "ENTRY=work-acct|MODE=") -and ($r.Plan -ceq '<none>')) ("default: " + $r.Default + "`n      cmd: " + $r.Cmd)
# The line is used verbatim: a run of spaces inside a quoted argument survives.
Write-AgentsYaml "spaced:`n  new: & '$probeEnv' '$outDefault'  --two  spaces"
& $launcher -TabName "nwc-test" -LaunchCmd claude -Entry "spaced" -ExtraArgs "--extra" -TabConfigsDir $cfgDir -NoLaunch | Out-Null
$cmd = Decode-TomlCommand (Join-Path $cfgDir "nwc-test.toml")
Report "entry-line-verbatim" ($cmd -clike "*; & '$probeEnv' '$outDefault'  --two  spaces --extra") ("cmd: $cmd")
Write-AgentsYaml (@(
    "work-acct:", "  new: & '$probeEnv' '$outDefault'", "  mode: default", "  mode: plan mode", "  plan mode.new: & '$probeEnv' '$outPlan'",
    "powershell:", "  new: powershell -NoProfile -ExecutionPolicy Bypass -File $probeEnv $outDefault"
) -join "`n")
$r = Invoke-EntryTab @{ Entry = "work-acct"; Mode = "PLAN MODE" }
Report "entry-mode-any-case" ($r.Plan -ceq "ENTRY=work-acct|MODE=plan mode") ("plan: " + $r.Plan)
$r = Invoke-EntryTab @{ Entry = "work-acct"; Mode = "no-such-mode" }
Report "entry-unknown-mode-dropped" (($r.Default -ceq "ENTRY=work-acct|MODE=") -and ($r.Msg -like "*lists no mode 'no-such-mode'*")) ("default: " + $r.Default + "`n      msg: " + $r.Msg)
$r = Invoke-EntryTab @{ Entry = "gone-entry"; LaunchCmd = "powershell" }
Report "entry-missing-falls-back" (($r.Default -ceq "ENTRY=powershell|MODE=") -and ($r.Msg -like "*no 'gone-entry' block*") -and
    ($r.Msg -like "*('powershell' block, 'new' line)*")) ("default: " + $r.Default + "`n      msg: " + $r.Msg)
$seedFile = Join-Path $WorkDir "seed-entry.txt"
[System.IO.File]::WriteAllText($seedFile, "it's `$5", (New-Object System.Text.UTF8Encoding($false)))
& $launcher -TabName "nwc-test" -LaunchCmd claude -Entry "work-acct" -SeedFile $seedFile -TabConfigsDir $cfgDir -NoLaunch | Out-Null
$cmd = Decode-TomlCommand (Join-Path $cfgDir "nwc-test.toml")
Report "entry-seed-appended" ($cmd -clike "*; & '$probeEnv' '$outDefault' 'it''s `$5'") ("cmd: $cmd")
$r = Invoke-EntryTab @{ Entry = "work-acct"; LaunchCmd = "powershell"; LaunchArgs = "-NoProfile -ExecutionPolicy Bypass -File $probeEnv $outDefault" }
Report "entry-explicit-args-win" ($r.Default -ceq "ENTRY=powershell|MODE=") ("default: " + $r.Default + "`n      cmd: " + $r.Cmd)
Remove-Item -LiteralPath (Join-Path $cfgDir "nwc-test.toml") -ErrorAction SilentlyContinue

# ---------------------------------------------------------------------------
# The launch: the link goes out with no CLAUDE* or ANTHROPIC* variable in the process, other
# variables untouched, and every caller variable (this test's own included, when it runs
# under a chat) is back afterwards. A stub opener (AGENT_MENU_OPEN_LINK) stands in for
# Start-Process, so no Warp tab opens.
# ---------------------------------------------------------------------------
$opener = Join-Path $WorkDir "opener.ps1"
$linkLog = Join-Path $WorkDir "links.log"
@'
$cfg = Join-Path $env:WARP_TAB_CONFIGS_DIR (($args[0] -replace '^warp://tab_config/', '') + '.toml')
$leak = @(Get-ChildItem Env: | Where-Object { $_.Name -match '^(CLAUDE|ANTHROPIC)' } | ForEach-Object { $_.Name }) -join ','
[System.IO.File]::AppendAllText($env:NWC_TEST_LINK_LOG, ($args[0] + '|' + [System.IO.File]::Exists($cfg) + '|' + $leak + '|' + [string]$env:NWC_TEST_KEEP) + "`n")
'@ | Set-Content -Path $opener -Encoding Ascii
$agentEnv = { (@(Get-ChildItem Env: | Where-Object { $_.Name -match '^(CLAUDE|ANTHROPIC)' } | Sort-Object Name | ForEach-Object { $_.Name + '=' + $_.Value })) -join "`n" }
$env:CLAUDE_NWC_FIXTURE = 'claude value'; $env:ANTHROPIC_NWC_FIXTURE = 'anthropic value'
$env:NWC_TEST_KEEP = 'kept'; $env:NWC_TEST_LINK_LOG = $linkLog
$env:AGENT_MENU_OPEN_LINK = $opener; $env:WARP_TAB_CONFIGS_DIR = $cfgDir
$before = & $agentEnv
try {
    $msg = (& $launcher -TabName "nwc-test" -LaunchCmd claude -LaunchArgs "") -join "`n"
} finally {
    $after = & $agentEnv
    Remove-Item Env:\AGENT_MENU_OPEN_LINK, Env:\WARP_TAB_CONFIGS_DIR, Env:\CLAUDE_NWC_FIXTURE, Env:\ANTHROPIC_NWC_FIXTURE, Env:\NWC_TEST_KEEP, Env:\NWC_TEST_LINK_LOG -ErrorAction SilentlyContinue
}
$links = if (Test-Path -LiteralPath $linkLog) { [System.IO.File]::ReadAllText($linkLog).TrimEnd("`n") } else { '<no link>' }
Report "launch-strips-agent-env" ($links -ceq "warp://tab_config/nwc-test|True||kept") ("link: $links")
Report "launch-restores-agent-env" (($after -ceq $before) -and ($before -like "*CLAUDE_NWC_FIXTURE=claude value*") -and ($before -like "*ANTHROPIC_NWC_FIXTURE=anthropic value*")) ("before: $before`n      after: $after")
Report "launch-reports-tab" ($msg -like "*opened a new Warp tab 'nwc-test'*") ("msg: $msg")
Remove-Item -LiteralPath (Join-Path $cfgDir "nwc-test.toml") -ErrorAction SilentlyContinue

foreach ($name in 'AGENT_MENU_ENTRY', 'AGENT_MENU_MODE') {
    if ($null -ne $savedMarkers[$name]) { [Environment]::SetEnvironmentVariable($name, $savedMarkers[$name]) }
    else { Remove-Item "Env:\$name" -ErrorAction SilentlyContinue }
}
if ($null -ne $savedAgentMenuDir) { $env:AGENT_MENU_DIR = $savedAgentMenuDir } else { Remove-Item Env:\AGENT_MENU_DIR -ErrorAction SilentlyContinue }
Remove-Item -Recurse -Force $WorkDir -ErrorAction SilentlyContinue
if ($failures -gt 0) { Write-Output "$failures FAILURE(S)"; exit 1 }
Write-Output "All $total cases passed."
