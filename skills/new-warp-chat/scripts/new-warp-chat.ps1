<#
.SYNOPSIS
  new-warp-chat - open a new, self-deleting Warp tab on Windows that auto-runs a
  given command, optionally seeded with a prompt/argument baked in. Owns the
  PowerShell seed-escaping that the model-driven inline path keeps getting wrong.

.DESCRIPTION
  The shared seeded-tab launcher: any skill that needs a fresh Warp tab running a
  command (a breakout chat, an onboarding getting-started tab) calls this on the
  Windows / PowerShell path. It bakes the seed into the new tab's launch command
  as a single-quoted PowerShell literal with embedded double quotes escaped per
  CommandLineToArgvW - because PowerShell 5.1 does NOT escape interior " when
  invoking a native exe, so a bare seed splits at the first " and the prompt
  silently truncates. That truncation is the exact bug this script exists to
  kill; keeping the escaping in code (not inline prose) is why it cannot regress.

  LAUNCH ARGS - THE USER'S OWN CONFIG. When the caller omits -LaunchArgs, the
  arguments are INHERITED, first match wins:
    1. the agent menu's per-user config (<AGENT_MENU_DIR>\agents.yaml, default
       %LOCALAPPDATA%\agent-menu): the <LaunchCmd> block's `new` line (its
       `resume` line with -Resume), {args} substituted;
    2. the user's standing Warp tab config <tab_configs>\<LaunchCmd>.toml (or
       <LaunchCmd>-resume.toml with -Resume), for a machine without the menu;
    3. the documented defaults below (no extra flags; a resume keeps only what
       resume needs), and the launcher says so.
  From 1 or 2 it takes the command line, strips the leading command name, and
  uses the rest VERBATIM - so whatever flags the user set on this machine
  (permission mode, a model or reasoning pin, anything) reach the new tab
  unchanged, and nothing about them lives in this script. A source whose
  command is not <LaunchCmd> is skipped with a warning. -ExtraArgs appends
  caller additions (e.g. `-C <dir>`, a session id) without replacing the
  inherited set. An explicit -LaunchArgs replaces the whole set. It always
  prints which args it used and where they came from.

  The seed reaches this script through a FILE, never a command line - pass
  -SeedFile, not the text - so quotes / newlines / $ / backticks in the prompt
  survive regardless of the caller's shell. The script reads it, bakes the
  escaped literal into the tab config, then deletes the seed file (the launched
  tab runs the baked literal and never re-reads the file).

  -StartIn <dir> makes the new tab change to that folder (Set-Location) before
  it runs the command, for any CLI; without it the tab opens where Warp puts
  it (the current tab's folder).

  -Entry <block> [-Mode <mode>] launches from that agents.yaml block instead of
  the <LaunchCmd> block, as the agent menu would: its `new` line (`resume` with
  -Resume), the mode's own line when the mode sets one, used WHOLE - its command
  included, since a block need not be named after the command it runs (an
  entry for a second account may run a wrapper). A mode the block does not list
  is dropped with a warning; with no config, no such block or no such line the
  launcher warns and resolves <LaunchCmd> as without -Entry. Explicit
  -LaunchArgs still wins over it. The chats skill's `open` passes the calling
  chat's entry and mode this way.

  The tab sets AGENT_MENU_ENTRY and AGENT_MENU_MODE for the open-chat record's
  SessionStart hook: the -Entry block and mode when that block's line was used;
  otherwise the <LaunchCmd> block (when the config has one; cleared otherwise)
  and no mode.

  The link goes out with every CLAUDE* and ANTHROPIC* variable removed from this
  process and put back afterwards (Invoke-WithoutAgentEnv from the agent menu's
  restore-open.ps1, shared with the menu's restore and the chats skill). The
  strip is defensive: a running Warp builds the new tab from its own
  environment, so the tab inherits none of the caller's variables (observed).
  It matters only when the link starts a NEW Warp instead (no Warp holds Warp's
  single-instance lock, the stray-window case): that Warp would carry the
  calling chat's variables, CLAUDE_CODE_CHILD_SESSION among them, into every tab
  it opens. AGENT_MENU_OPEN_LINK (tests only) names a script run as
  `& <script> <link>` instead of Start-Process.

  Each caller names its tab via -TabName; the config self-deletes as the tab's
  first command (Warp has already read it - race-free), so no entry lingers in
  Warp's + menu. The tab name may not collide with a standing config name.

  The tab_configs dir defaults to Warp's; set WARP_TAB_CONFIGS_DIR (or pass
  -TabConfigsDir) to point it elsewhere. The agent menu's dir likewise follows
  AGENT_MENU_DIR (or -AgentMenuDir). Tests point both at a temp dir.

.EXAMPLE
  new-warp-chat.ps1 -TabName breakout -LaunchCmd claude -SeedFile C:\tmp\seed.txt
  # args from the claude block's `new` line in agents.yaml, else <tab_configs>\claude.toml
.EXAMPLE
  new-warp-chat.ps1 -TabName breakout -LaunchCmd codex -ExtraArgs '-C C:\work\proj' -SeedFile C:\tmp\seed.txt
  # args inherited (agents.yaml, else codex.toml), then `-C C:\work\proj` appended
.EXAMPLE
  new-warp-chat.ps1 -TabName breakout -LaunchCmd claude -StartIn 'C:\work\my project' -SeedFile C:\tmp\seed.txt
  # the new tab changes to 'C:\work\my project', then runs claude with the inherited args
.EXAMPLE
  new-warp-chat.ps1 -TabName codex-chat -LaunchCmd codex -Resume -ExtraArgs '<session-id>'
  # args from the codex block's `resume` line (e.g. `codex resume {args}`: the
  # `resume` subcommand and its flags kept verbatim), else codex-resume.toml;
  # the session id appended
.EXAMPLE
  new-warp-chat.ps1 -TabName chats-open -LaunchCmd claude -Entry claude-work -Mode plan -StartIn 'C:\work\proj'
  # the claude-work block's `new` line in agents.yaml (the plan mode's own line when
  # it sets one), whole; the tab records entry claude-work and mode plan
.EXAMPLE
  new-warp-chat.ps1 -TabName codex-chat -LaunchCmd codex -LaunchArgs ''
  # explicit override: nothing inherited, plain `codex`, empty fresh chat, no seed
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$LaunchCmd,                                          # e.g. claude | codex
    [string]$LaunchArgs,                                                               # explicit override; OMIT to inherit from the user's config
    [string]$ExtraArgs = "",                                                           # appended after the inherited/explicit/default args, verbatim
    [switch]$Resume,                                                                   # inherit the resume form (`resume` line, or <LaunchCmd>-resume.toml)
    [string]$SeedFile = "",                                                            # path to a file holding the seed (robust; never transits a command line)
    [string]$TabName = "new-warp-chat",                                                # names the tab, its config file, and the warp:// URI
    [string]$StartIn = "",                                                             # folder the new tab changes to before running the command
    [string]$Entry = "",                                                               # an agents.yaml block to launch from instead of the <LaunchCmd> block
    [string]$Mode = "",                                                                # that block's mode
    [string]$TabConfigsDir = $(if ($env:WARP_TAB_CONFIGS_DIR) { $env:WARP_TAB_CONFIGS_DIR } else { Join-Path $env:APPDATA "warp\Warp\data\tab_configs" }),
    [string]$AgentMenuDir = $(if ($env:AGENT_MENU_DIR) { $env:AGENT_MENU_DIR } else { Join-Path $env:LOCALAPPDATA "agent-menu" }),
    [switch]$NoLaunch                                                                  # write the config but skip the warp:// launch (tests / batch prep)
)
$ErrorActionPreference = "Stop"

# --- Documented fallback defaults, used ONLY when neither the agent menu's config
# nor a standing tab config gives args for the command on this machine. They add
# nothing beyond what a resume itself needs: no permission mode, model, tenant, or
# machine pin belongs here - those live in the user's own config, or are passed
# explicitly.
$documentedDefaults = @{
    'claude'        = ''
    'claude-resume' = '--resume'
    'codex'         = ''
    'codex-resume'  = 'resume'
}

# --- The tab name lands in a filename, a TOML basic string, and a warp:// URI;
# constrain it so it needs no escaping in any of the three.
if ($TabName -notmatch '^[A-Za-z0-9._-]+$') {
    throw "new-warp-chat: -TabName may only contain letters, digits, '.', '_', '-' (got: $TabName)"
}
# The throwaway config self-deletes; it must never be written over a standing one.
if (($TabName -ieq $LaunchCmd) -or ($TabName -ieq "$LaunchCmd-resume")) {
    throw "new-warp-chat: -TabName '$TabName' collides with the standing tab config for '$LaunchCmd'; pick another name"
}

# --- The agent menu's restore-open.ps1, which defines functions only: ConvertTo-PsLiteral
# for the record's markers, Invoke-WithoutAgentEnv and Open-WarpLink for the launch.
. (Join-Path $PSScriptRoot "..\..\agent-menu\scripts\restore-open.ps1")

# --- Read the launch args out of a standing tab config: decode the first
# `commands` string (inverting the TOML basic-string escapes \\ and \"), drop the
# leading command name, return the rest verbatim. $null when the file is not a
# usable source (no commands line, or a command that is not $cmd).
function Get-StandingLaunchArgs([string]$path, [string]$cmd) {
    $text = [System.IO.File]::ReadAllText($path)
    $m = [regex]::Match($text, '(?m)^\s*commands\s*=\s*\[\s*"((?:[^"\\]|\\.)*)"')
    if (-not $m.Success) {
        Write-Warning "new-warp-chat: $path has no `"commands`" entry; not inheriting from it"
        return $null
    }
    $command = ($m.Groups[1].Value -replace '\\(["\\])', '$1').Trim()
    $parts = $command -split '\s+', 2
    if ($parts[0] -ine $cmd) {
        Write-Warning "new-warp-chat: $path runs '$($parts[0])', not '$cmd'; not inheriting from it"
        return $null
    }
    if ($parts.Count -gt 1) { return $parts[1].Trim() }
    return ""
}

# --- Read the launch args out of the agent menu's config: the <cmd> block's `new`
# (or `resume`) line, composed by the shared reader (agent-menu/scripts/
# agent-config.ps1 - one parser for the menu and this launcher), minus the leading
# command name. $null when the config, the block, or the line is absent.
function Get-AgentConfigLaunchArgs([string]$path, [string]$cmd, [string]$mode) {
    . (Join-Path $PSScriptRoot "..\..\agent-menu\scripts\agent-config.ps1")
    $line = Get-AgentCommand (Read-AgentConfig $path) $cmd $mode
    if ($null -eq $line) { return $null }
    $parts = $line -split '\s+', 2
    if ($parts[0] -ine $cmd) {
        Write-Warning "new-warp-chat: the '$cmd' block in $path runs '$($parts[0])', not '$cmd'; not inheriting from it"
        return $null
    }
    if ($parts.Count -gt 1) { return $parts[1].Trim() }
    return ""
}

# --- Resolve the launch args: explicit > the agent menu's config > the standing
# tab config > documented default. -ExtraArgs is appended to whichever won.
$standingName    = if ($Resume) { "$LaunchCmd-resume" } else { $LaunchCmd }
$standingPath    = Join-Path $TabConfigsDir "$standingName.toml"
$agentConfigPath = Join-Path $AgentMenuDir "agents.yaml"
$agentMode       = if ($Resume) { "resume" } else { "new" }
$launchHead      = $LaunchCmd    # the command the tab runs; the -Entry line's own command when that is used
$entryUsed       = $null         # the -Entry block, once its line is used
$modeUsed        = ''
if ($Entry -and -not $PSBoundParameters.ContainsKey('LaunchArgs')) {
    # -Entry: that block's line under -Mode, whole (see the header).
    $entryLine = $null
    $entryMode = ''
    if (Test-Path -LiteralPath $agentConfigPath) {
        . (Join-Path $PSScriptRoot "..\..\agent-menu\scripts\agent-config.ps1")
        $entryConfig = Read-AgentConfig $agentConfigPath
        if ($null -ne $entryConfig -and $entryConfig.Blocks.ContainsKey($Entry)) {
            if ($Mode) {
                $entryMode = Resolve-AgentMode $entryConfig $Entry $Mode
                if ($null -eq $entryMode) {
                    Write-Warning "new-warp-chat: the '$Entry' block in $agentConfigPath lists no mode '$Mode'; using the block's own lines"
                    $entryMode = ''
                }
            }
            $entryLine = Get-AgentCommand $entryConfig $Entry $agentMode $entryMode
        }
    }
    if ($null -ne $entryLine) {
        $parts        = $entryLine -split '\s+', 2
        $launchHead   = $parts[0]
        $resolvedArgs = if ($parts.Count -gt 1) { $parts[1].Trim() } else { "" }
        $entryUsed    = $Entry
        $modeUsed     = $entryMode
        $modeNote     = if ($entryMode) { ", mode '$entryMode'" } else { "" }
        $argsSource   = "inherited from $agentConfigPath ('$Entry' block$modeNote, '$agentMode' line, which runs '$launchHead')"
    } else {
        Write-Warning "new-warp-chat: no '$Entry' block with a '$agentMode' line in $agentConfigPath; launching '$LaunchCmd' as without -Entry"
    }
}
if ($null -ne $entryUsed) {
    # resolved above
} elseif ($PSBoundParameters.ContainsKey('LaunchArgs')) {
    $resolvedArgs = $LaunchArgs
    $argsSource   = "explicit -LaunchArgs (nothing inherited)"
} else {
    $inherited = $null
    if (Test-Path -LiteralPath $agentConfigPath) { $inherited = Get-AgentConfigLaunchArgs $agentConfigPath $LaunchCmd $agentMode }
    if ($null -ne $inherited) {
        $resolvedArgs = $inherited
        $argsSource   = "inherited from $agentConfigPath ('$LaunchCmd' block, '$agentMode' line)"
    } else {
        if (Test-Path -LiteralPath $standingPath) { $inherited = Get-StandingLaunchArgs $standingPath $LaunchCmd }
        if ($null -ne $inherited) {
            $resolvedArgs = $inherited
            $argsSource   = "inherited from $standingPath"
        } else {
            $resolvedArgs = if ($documentedDefaults.ContainsKey($standingName)) { $documentedDefaults[$standingName] } else { "" }
            $argsSource   = "no '$LaunchCmd' entry in $agentConfigPath and no standing tab config at $standingPath - using the documented default for '$standingName'"
        }
    }
}
if ($ExtraArgs) {
    $resolvedArgs = (@($resolvedArgs, $ExtraArgs) | Where-Object { $_ }) -join ' '
    $argsSource  += "; -ExtraArgs appended"
}
Write-Output "new-warp-chat: launch args [$resolvedArgs] - $argsSource"

# --- Build the launch command, baking in the seed (if any). The seed becomes a
# single-quoted PowerShell literal so $, backticks, and backslashes survive
# verbatim (interior ' are doubled). Interior " are escaped per CommandLineToArgvW
# (double any run of \ before a ", add one more) so the whole prompt reaches the
# native exe as ONE argument under PowerShell 5.1 instead of splitting at the ".
if ($null -ne $entryUsed) {
    # The -Entry line verbatim (it was split above only to report it).
    $launch = $entryLine
    if ($ExtraArgs) { $launch += " $ExtraArgs" }
} else {
    $launch = $launchHead
    if ($resolvedArgs) { $launch += " $resolvedArgs" }
}
if ($SeedFile) {
    if (-not (Test-Path -LiteralPath $SeedFile)) { throw "new-warp-chat: -SeedFile not found: $SeedFile" }
    $seed = [System.IO.File]::ReadAllText($SeedFile)
    $seed = ($seed -replace "[\r\n]+", " ").Trim()
    $seed = $seed -replace '(\\*)"', '$1$1\"'
    # Second half of the CommandLineToArgvW rule: when the argument contains
    # whitespace, PowerShell wraps it in double quotes at spawn time, so a
    # trailing run of backslashes would escape that closing quote and corrupt
    # the last characters ('C:\' arrives as 'C:"'). Double the trailing run -
    # but ONLY when PowerShell will quote (whitespace present); an unquoted
    # argument keeps its trailing backslashes literal and must not be touched.
    if ($seed -match '\s' -and $seed -match '\\$') {
        $seed = $seed -replace '(\\+)$', '$1$1'
    }
    # PowerShell 5.1 silently DROPS an empty '' argument to a native exe, so an
    # empty seed cannot reach the CLI anyway - skip it explicitly.
    if ($seed -ne '') {
        $launch += " '" + ($seed -replace "'", "''") + "'"
    }
}

# --- -StartIn: the tab changes to that folder before the command runs. The folder must
# exist now; it becomes a single-quoted literal (every quote character PowerShell
# treats as a single quote doubled, curly ones included), and -ErrorAction Stop means
# a folder that vanished before the tab opened stops the line instead of launching
# the CLI somewhere else.
$cdPart = ""
if ($StartIn) {
    if (-not (Test-Path -LiteralPath $StartIn -PathType Container)) { throw "new-warp-chat: -StartIn folder not found: $StartIn" }
    $startDir = (Resolve-Path -LiteralPath $StartIn).ProviderPath
    $quoteClass = "['" + [char]0x2018 + [char]0x2019 + [char]0x201A + [char]0x201B + "]"
    $cdPart = "Set-Location -LiteralPath '" + ($startDir -replace $quoteClass, '$0$0') + "' -ErrorAction Stop; "
}

# --- The open-chat record's marker: the agent menu entry and mode this tab launches from,
# so the chat's SessionStart hook can record them. It is the -Entry block and mode when that
# block's line was used; otherwise the <LaunchCmd> block of agents.yaml when there is one,
# with no mode; otherwise both are cleared, so a marker inherited from the chat that opened
# the tab never leaks in.
$entryMarker = ""
$modeMarker  = ""
if ($null -ne $entryUsed) {
    $entryMarker = $entryUsed
    $modeMarker  = $modeUsed
} elseif (Test-Path -LiteralPath $agentConfigPath) {
    . (Join-Path $PSScriptRoot "..\..\agent-menu\scripts\agent-config.ps1")
    $menuConfig = Read-AgentConfig $agentConfigPath
    if ($null -ne $menuConfig -and $menuConfig.Blocks.ContainsKey($LaunchCmd)) { $entryMarker = $LaunchCmd }
}
$markerPart = "`$env:AGENT_MENU_ENTRY = " + (ConvertTo-PsLiteral $entryMarker) + "; `$env:AGENT_MENU_MODE = " + (ConvertTo-PsLiteral $modeMarker) + "; "

# --- Compose the tab command: set the marker, delete this config (Warp has already
# read it, so it is race-free and leaves no lingering entry in the + menu), change to
# the -StartIn folder if one was given, then run the command with the baked seed.
if (-not (Test-Path $TabConfigsDir)) { New-Item -ItemType Directory -Path $TabConfigsDir -Force | Out-Null }
$cfgPath = Join-Path $TabConfigsDir "$TabName.toml"
$qCfg    = "'" + ($cfgPath -replace "'", "''") + "'"
$tabCmd  = "${markerPart}Remove-Item -LiteralPath $qCfg -ErrorAction SilentlyContinue; $cdPart$launch"

# --- Embed in a TOML basic string: escape backslashes first, then double quotes.
$tabCmdToml = ($tabCmd -replace '\\', '\\') -replace '"', '\"'
$toml = @"
# Warp tab config - generated by the new-warp-chat launcher (self-deleting; overwritten each run).
name = "$TabName"

[[panes]]
id = "main"
type = "terminal"
commands = ["$tabCmdToml"]
"@
# Write UTF-8 without BOM - Warp's TOML parser chokes on a BOM.
[System.IO.File]::WriteAllText($cfgPath, $toml, (New-Object System.Text.UTF8Encoding($false)))

# --- The seed is now baked into the config; the temp file is no longer needed.
if ($SeedFile -and (Test-Path -LiteralPath $SeedFile)) { Remove-Item -LiteralPath $SeedFile -ErrorAction SilentlyContinue }

if ($NoLaunch) {
    Write-Output "new-warp-chat: wrote $cfgPath (launch skipped) -> $cdPart$launch"
    return
}

# Open the tab in the RUNNING Warp via the URI handler - never relaunch warp.exe
# directly (that path trips Warp's session restore). The link goes out with the CLAUDE*
# and ANTHROPIC* variables removed and put back after; a defensive strip, for the case
# where the link starts a new Warp that would carry them into its tabs (see the header).
Invoke-WithoutAgentEnv { Open-WarpLink "warp://tab_config/$TabName" }
Write-Output "new-warp-chat: opened a new Warp tab '$TabName' -> $cdPart$launch"
