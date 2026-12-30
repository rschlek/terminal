# Terminal

Terminal skills for Claude Code and Codex: one WezTerm window the user and the
agent share for passwords, MFA, and interactive logins; fresh, optionally
seeded chats opened in new tabs of the running Warp terminal; a per-agent Warp
tab menu; and the setup skills that put Warp and WezTerm in shape for all of
it.

## Skills

| Skill | What it does | Requires |
| --- | --- | --- |
| `shared-pane` | Opens one WezTerm window the user and the agent both drive: the user types the secret or approves the MFA push, the agent keeps working in the same authenticated shell. | WezTerm installed (set `WEZTERM_BIN` if it is not on PATH); a desktop session. |
| `new-warp-chat` | Opens a new tab in the running Warp terminal that runs a given command, optionally with a seed prompt as its final argument. | Warp installed and running. |
| `breakout` | Opens a fresh chat of the same CLI (Claude Code or Codex) in a new Warp tab, optionally seeded and optionally started in another folder, through `new-warp-chat`. | Warp installed and running. |
| `warp-setup` | Applies the plugin's default Warp look (theme, font sizes, zoom, vertical tabs, Warp AI and Warp Drive off) by merging it into `settings.toml`, sets up the agent tabs through `agent-menu`, and makes the `claude` tab the default new tab; on Windows it also turns off Warp's own Git prompt probes. The look is a default the user can change. | Warp installed and onboarded. |
| `wezterm-setup` | Installs WezTerm if needed, reconciles a minimal managed block into the user's WezTerm config, and verifies `shared-pane` can drive a WezTerm window. | A desktop session; admin rights for the native package (Linux has a no-admin route). |
| `agent-menu` | Sets up one standing Warp tab per agent CLI that opens a menu: a fresh session in the home folder (or a folder the config names), a resume list (for Claude Code, past chats from every folder, reopened where they started or in another project), or a fresh or resumed session in a project; or, as a config choice on macOS and Linux, one list of the home folder and every project, each with its own past chats. Each agent's launch lines live in one per-user config file; the installed menu refreshes itself when the plugin is updated. On a server reached over SSH it can run each chat in its own tmux session instead of a Warp tab. | Warp installed (or, with `host: tmux`, tmux; macOS and Linux only); on Windows, an execution policy that allows local scripts. |
| `chats` | Lists the chats open in Warp tabs now and the ones due back since Warp last closed, reopens them in new tabs of the running Warp window, and starts a new chat in a project or folder, leaving the current chat as it is. | Warp installed and running; the agent menu and its open-chat record set up. |

## Launch flags

`new-warp-chat` and `breakout` read a CLI's launch flags from the user's own
config, so a permission mode or a model pin set there carries over to every new
tab: first the agent menu's `agents.yaml` (the CLI's `new` or `resume` line),
then the user's standing Warp tab configs (`<tab_configs>/<cmd>.toml`, and
`<cmd>-resume.toml` for a resume). With neither the CLI is launched plain, with
no extra flags (a resume keeps only what resume itself needs). Anything else is
set in that config, or asked for explicitly for one launch.

## Platform notes

- `shared-pane` needs a desktop session: on a headless or SSH-only machine
  there is no window to share, and the agent hands the user the command
  instead. `scripts/pane.sh` covers Linux and macOS, `scripts/pane.ps1`
  Windows; the `waitlast` and `sendf` subcommands are Windows only.
- `new-warp-chat` opens tabs in the running Warp and never starts Warp itself;
  if Warp is not running, the agent asks the user to open it. On Windows a
  bundled PowerShell helper does the launch; on macOS and Linux the agent
  composes it inline.
- `agent-menu` writes its menu and config to a per-user folder outside the
  plugin (`%LOCALAPPDATA%\agent-menu` on Windows,
  `${XDG_CONFIG_HOME:-~/.config}/agent-menu` on macOS and Linux). The macOS and
  Linux tab expects bash or zsh as the tab's shell. Its tmux mode (`setup.sh
  --host tmux`) is not supported on Windows.

## Install

From a catalog that lists this plugin, install `terminal` from it. To install
this repository directly:

```bash
# Claude Code
claude plugin marketplace add https://github.com/rschlek/terminal.git
claude plugin install terminal@terminal

# Codex
codex plugin marketplace add https://github.com/rschlek/terminal.git
codex plugin add terminal@terminal
```

A local checkout works the same way: pass its folder to `marketplace add`.
Start a new session afterwards.

## License

MIT; see [LICENSE](LICENSE).
