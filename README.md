# dotfiles

Ghostty + tmux + zsh + Powerlevel10k + eza + zoxide setup for macOS with smart terminal notifications.

> **Tab terminology:** "tab" means a tmux window throughout — Ghostty native tabs aren't available in the quick terminal.

## What you get

**Persistent tmux session**
Ghostty always attaches to (or creates) a session named `main`. Works in the quick terminal. Set `NO_AUTO_TMUX=1` to skip.

**Tab saving**
Tabs save as they change: when a tab opens, closes, is renamed or selected, when a shell changes folder, and when an agent starts, exits or switches conversation. Each tmux server writes its own file in `~/.local/state/dotfiles/tabs/`, and the last 5 are kept. A save waits 1.5 seconds so bursts of changes become one write, and a server that is shutting down never writes a half-closed state.

**Restore picker**
On a fresh Ghostty launch when tmux is not running, an fzf picker offers the saved tabs, with a preview panel listing each tab's icon, name and folder; `▸` marks the tab that was selected. Enter restores and Esc starts a new session:

```
Restore these tabs? >                  │   Retailer timestamps    ~/Projects/pickGPU
  enter yes · esc no, new session      │ ▸ Agent tab restore      ~/Projects/dotfiles
▌ just now · 5 tabs · 4 agents         │   zsh                    ~/Projects
```

Usually there's one save. An older one is listed too ("Restore which tabs?") when it holds conversations the newer one doesn't, for example after you started a new session and other chats. A save whose conversations all appear in a newer one is hidden.

If the quick terminal and a regular Ghostty window open simultaneously, both show the picker; whichever you answer first wins and the other dismisses automatically.

**Long-running command notifications**
Any command taking longer than 3 seconds triggers a macOS notification via Hammerspoon when it finishes. The notification title shows the command name; clicking it opens Ghostty quick terminal and jumps to the tmux tab where it ran. Threshold is configurable via `TERMINAL_ALERT_MIN_SECONDS`.

**Agent tabs**

Launch `claude`, `codex`, or `agy` in its own tmux tab. On this Mac `gemini` also launches Antigravity. The first usable prompt supplies up to three keywords for the tab name. This runs locally without another model call. Use `Ctrl+A`, then `,` to override it. Titles appear in the status bar, saved tab state, and desktop alerts, so keep sensitive details out of the first prompt.

| Tab | Meaning |
|-----|---------|
| Rotating blue arc | Working, or a shell command running over a second |
| Rotating grey arc | A subagent is still working after the turn ended (Claude, Codex and Antigravity) |
| Amber ? | A question needs an answer, including a queued Codex question |
| Amber ! | A permission request needs a decision |
| Green ✓ | Finished and unread, including a shell command over 3 seconds |
| Red × | Turn failed |
| Logo and title only | Idle |

Hammerspoon alerts you when an agent finishes, needs input, or fails, even on the tab you're viewing, since a drawer left open isn't watching. Click an alert to return to its tab. A key or click in Ghostty clears the alert and unread marker for the tab you're on, and so does switching to the tab or reopening the drawer on it. A question or approval stays marked until work resumes. Toggle quiet mode for agent alerts with `Ctrl+A`, then `Shift+M`. Ordinary shell notifications are separate.

The orange asterisk identifies Claude, the blue cloud identifies Codex, and the purple star identifies Antigravity. Other tabs show a grey terminal icon. The installer copies `ghostty/AgentTabs.ttf` to the user Fonts folder. Ghostty maps only U+F5000 (the [Codex outline](https://lobehub.com/icons/codex), [MIT license](ghostty/AgentTabs-LICENSE.txt)), U+F5001–U+F5010 (the rotating arc), U+F5011 (the Claude asterisk), U+F5012 (the Antigravity star) and U+F5013 (the terminal, the [Octicons](https://github.com/primer/octicons) outline from the Nerd Font, MIT license) to that font. The asterisk, star and terminal are drawn larger than the Nerd Font versions. To install just the font, run `./install.sh --tab-font` and reload Ghostty with `Cmd+Shift+,`.

The shared handler in `scripts/agent-tab.py` uses Python 3 and the CLI hooks. Status and background work are shared by all panes in a tmux window. Run one agent per window using the zsh wrappers so hooks can identify the owner. A missing Codex transcript keeps a child marked active until its stop hook, a later parent Stop confirming completion, a session reset or CLI exit. During a turn, it checks the visible footer of Codex and Antigravity for prompts and failures and discards the text immediately. Codex keeps spinning during automatic review and shows `!` when its approval menu appears. Wording changes can cause missed or incorrect indicators.

- Codex requires review of new or changed commands in `/hooks`. Review the entries that invoke `~/.notify.sh --agent Codex`. The unrelated Bash rewrite hook can stay disabled.
- Inside tmux, local `codex` launches use `--no-daemon` to keep hooks tied to the launching pane. Shared-server hooks update a tab only if the conversation ID matches exactly one previously identified Codex pane. Remote and cloud launches skip the local wrapper. Use a new shell when relaunching an older Codex tab. A completed message ending in a question mark counts as a completed turn.
- On an existing installation, `./install.sh --agent-hooks` installs just the Antigravity hook group. Check it with `agy -p /hooks`. Full installs include it automatically.
- After updating, open fresh CLI sessions for the new hooks and new shells for the wrapper changes. Existing chats can keep running.

The installer manages the following files.

| File | Symlink target | Notes |
|------|---------------|-------|
| `~/.claude/settings.json` | `claude/settings.json` | Hooks config |
| `~/.claude/CLAUDE.md`, `~/.codex/AGENTS.md`, `~/.gemini/GEMINI.md`, `~/AGENTS.md` | `agents/AGENTS.md` | Shared global instructions for Claude, Codex and Antigravity |
| `~/.codex/hooks.json` | `codex/hooks.json` | Hooks config |
| `~/.codex/config.toml` | `codex/config.toml` | Model, features, trust levels, MCP servers |
| `~/.codex/rules/` | `codex/rules/` | Auto-allow rules for Codex |
| `~/.gemini/config/hooks.json` | `gemini/antigravity-hooks.json` | Antigravity CLI tab hooks |
| `~/.gemini/settings.json` | `gemini/settings.json` | Legacy Gemini CLI settings |
| `~/.gemini/hooks/` | `gemini/hooks/` | Gemini shell-command rewrite hook |

**Conversation restore**

A saved tab is its name, folder, provider and conversation ID. The conversation itself stays in each CLI's local history, so restore recreates the windows and runs `claude --resume ID`, `codex resume ID` or `agy --conversation ID` in each agent tab. Shell tabs reopen in their folder and print their last 2,000 lines of output again: text only, so a server or `tail -f` isn't running. That output is saved to disk with the tab and can include anything a command printed. The previously selected tab is selected again. Two chats in the same folder resume independently. A running turn or shell process cannot continue across a reboot, and split panes reopen as a single pane.

Shell output may contain secrets. To skip capture for the current window, run `tmux setw @save_screen off` before running a sensitive command. Use `tmux setw -g @save_screen off` to disable capture by default and skip replay of saved screens. Unset the option with `tmux setw -u @save_screen` or `tmux setw -gu @save_screen`. These options last for the tmux server lifetime. They do not erase earlier saves. The private state directory (`${XDG_STATE_HOME:-~/.local/state}/dotfiles/tabs`) holds the current snapshot, up to five earlier restorable snapshots, and up to five closed shells and twenty closed conversations.

The hooks record each CLI's conversation ID in a pane option. Codex and Antigravity fire no hook until the first prompt, so the zsh wrapper also records the ID from a resume command. A tab without an ID opens a fresh chat with a notice. If a saved ID no longer exists, the CLI reports the failure. Restore never guesses the most recent conversation in a folder.

`prefix Ctrl-r` reopens tabs from the newest saved set into the running session, skipping conversations that are already open.

**tmux diagnostics**
Run `bash scripts/tmux-check.sh` to diagnose common issues in one pass — checks the tmux server, saved tab sets, global hooks, shell script syntax, and the p10k symlink. Use this instead of manually running `tmux show-hooks`, `zsh -n`, and saved-state inspections separately.

**Powerlevel10k prompt**
A powerline-style prompt with colored segments on the left and right:

- **Left**: directory (blue) → git branch (orange) → git status (green, only when dirty)
- **Right**: command duration (orange, only when ≥2s) → current time (purple)

Git segments only appear inside a git repo. The status segment only appears when there are uncommitted changes or the branch is ahead/behind its remote.

Command duration only appears when the last command took 2 seconds or more.

```
 ~/Projects/dotfiles   main   +1 !3 ?1      3s   02:34 PM
❯
```

Prompt config lives in `zsh/p10k.zsh`. Run `p10k configure` to regenerate from the interactive wizard. Requires the [JetBrainsMono Nerd Font](https://www.nerdfonts.com) for icons — install with `brew install --cask font-jetbrains-mono-nerd-font`.

**Directory listing**
`ls` is aliased to `eza --icons`, showing folder and file icons using Nerd Font glyphs.

**Shell autosuggestions**
As you type, a faded suggestion appears based on your command history. Press Tab, Right arrow, or `Ctrl+E` to accept the full suggestion, `Ctrl+F` to accept one word at a time.

**fzf key bindings**
- `Ctrl+R` — fuzzy search command history; type to filter, Enter to run
- `Ctrl+T` — fuzzy search files in the current directory tree; Enter to insert the path
- `Alt+C` — fuzzy search subdirectories and cd into the selection

**Smart cd**
`cd` is replaced by zoxide — frecency-based directory jumping. `cd foo` works as normal; `cd foo` with a partial name jumps to the most frequent match.

Pressing Tab after `cd ` or `z ` opens an fzf picker showing subdirectories with the same icons as `ls`. Typing filters the list; Enter inserts the selection. Works with partial paths too — `cd Pro` + Tab filters to directories matching "Pro".

## Requirements

- macOS
- [Homebrew](https://brew.sh) — install manually
- zsh (macOS default)

The following are installed automatically by `install.sh`:

- [Ghostty](https://ghostty.org)
- [Hammerspoon](https://www.hammerspoon.org)
- [tmux](https://github.com/tmux/tmux)
- [Powerlevel10k](https://github.com/romkatv/powerlevel10k)
- [eza](https://github.com/eza-community/eza)
- [zoxide](https://github.com/ajeetdsouza/zoxide)
- [fzf](https://github.com/junegunn/fzf)
- [zsh-autosuggestions](https://github.com/zsh-users/zsh-autosuggestions)
- [JetBrainsMono Nerd Font](https://www.nerdfonts.com)

## Install

```bash
git clone https://github.com/jasoncaserta/dotfiles.git
cd dotfiles
./install.sh
```

The repo can be cloned to any path — `install.sh` resolves its own location and writes it to `~/.config/dotfiles/path` so tmux helpers find the scripts at runtime regardless of where you cloned.

`./install.sh` installs the **follower** setup by default.

On the leader, applications can write machine-specific paths and trust decisions directly into linked settings such as `codex/config.toml`. Review `git diff`, stage intentional hunks with `git add -p`, and add new files by name. Installation keeps an existing `.bak` and gives subsequent backups a timestamp and process ID. Followers keep local Claude environment values and receive missing defaults.

Use leader mode explicitly:

```bash
./install.sh --leader
```

**Leader** — sets up full symlinks so edits to your dotfiles (e.g. `~/.zshrc`) write directly into the repo. Just commit and push. `git pull` on any other machine picks up changes immediately.

**Follower** — appends include directives alongside your existing settings. Upgrades remove the old dotfiles notification and RTK hooks and add missing Claude and Codex handlers while preserving custom hooks for the same events.

To get updates as a follower: `git pull && ./install.sh`. Behavior changes are picked up by `git pull` alone; new features require re-running `install.sh`.

## Checking updates

On an existing installation, use `--upgrade` to run the suite, refresh Homebrew, upgrade the packages listed in `install.sh` and their required dependencies, then reapply the dotfiles and rerun the suite. The first run skips comparing installed copies such as the tab font with the repo, since a `git pull` leaves them stale until the dotfiles are reapplied. Ghostty and Hammerspoon are left to update themselves, since Homebrew could replace a newer version with its own. Homebrew still repairs other packages that depend on an upgraded library, and once the final check passes, the old versions of the upgraded packages are removed.

```bash
./install.sh --leader --upgrade  # leader Mac
./install.sh --upgrade           # follower Mac
```

A failed first check stops the upgrade before Homebrew makes changes. If the final check fails, the command exits with an error and the updates stay installed. For a fresh install or to repair missing dependencies, omit `--upgrade`. The installer leaves separately managed agent CLIs alone.

To check the installed checkout independently, for example after updating an agent CLI, run:

```bash
bash scripts/test-all.sh
```

The suite checks dependencies, config syntax, installed links and hooks, all 20 tab glyphs, and the BIGFOOT helper and LaunchAgent. It runs the installer twice in each of two temporary homes to check leader backups and follower upgrades. Those installs compile the Swift helper but stub out package installs, service changes, tmux reloads and opening System Settings. The tab tests use isolated tmux servers, saved screen samples and fake CLIs.

Each group reports a result. A failed run exits nonzero and keeps the previous passing version list in `${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/test-versions.txt`. The next run shows what changed.

Open shells keep the zshrc they started with. To move idle ones onto the current zshrc, run `python3 scripts/reload-shells.py` (`--dry-run` to preview). It restarts a tmux shell with `exec -l zsh` only when zsh is in front with no jobs, its prompt is empty, it isn't in copy mode and it printed nothing in the last 10 seconds. It lists every other pane with the reason it was left alone. Variables, functions and aliases set by hand in a reloaded shell are lost; exported variables and the folder stay.

After relevant updates, spot-check live CLI prompts in throwaway conversations, clicking a macOS notification, glyph rendering in Ghostty and the mic after a KVM reconnect. The automated tests can't verify those interactions.

## Post-install

`install.sh` handles tmux plugin installation and config reload automatically. Two steps remain manual:

**1. Hammerspoon permissions**

`install.sh` opens System Settings → Accessibility automatically if permission hasn't been granted. Grant Hammerspoon:
- Accessibility
- Notifications

Then reload: Hammerspoon menu bar icon → Reload Config.

**2. Hammerspoon notification style**

Open System Settings → Notifications → Hammerspoon and set Alert Style to **Persistent**. This keeps notifications on screen until you switch to the relevant tab (or dismiss them manually).

This setup intentionally does not fall back to Script Editor notifications. If Hammerspoon is not running, notifications will fail instead of switching to `osascript`.

![Hammerspoon notification settings](docs/hammerspoon-notification-settings.png)

**3. Restart your shell** or open a new Ghostty window for zsh changes to take effect.

After a reboot, open Ghostty and use the restore picker to reopen a saved tab set or start a new session.

## Customization

| Variable | Default | Description |
|----------|---------|-------------|
| `TERMINAL_ALERT_MIN_SECONDS` | `3` | Minimum runtime before a done notification fires |
| `NO_AUTO_TMUX` | unset | Set to any value to skip auto-attach to tmux on Ghostty launch |
| `HISTFILE` | `~/.zsh_history` | Path to the zsh history file |
| `HISTSIZE` / `SAVEHIST` | `100000` | Number of history entries kept in memory and on disk |

Export these in `~/.zprofile` to change the defaults.

## Key bindings

Run `jason help` in a shell to print these key bindings in the terminal.

### Ghostty

| Binding | Action |
|---------|--------|
| <code>Cmd+`</code> | Toggle quick terminal (global) |
| `Ctrl+Tab` | Next tmux tab |
| `Ctrl+Shift+Tab` | Previous tmux tab |
| `Cmd+T` | New tmux tab |
| `Cmd+W` | Close tmux tab |
| `Cmd+Shift+T` | Reopen the last closed tab where it was |
| `Cmd+Enter` | Toggle fullscreen |
| `Cmd+Shift+Enter` | Zoom current split |
| `Cmd+D` | New split right |
| `Cmd+Shift+D` | New split down |
| `Cmd+[` | Previous split |
| `Cmd+]` | Next split |
| `Cmd+F` | Search scrollback |
| `Cmd+K` | Clear screen |

### tmux

tmux prefix is `Ctrl-A`.

| Binding | Action |
|---------|--------|
| `prefix \|` | Split horizontal |
| `prefix -` | Split vertical |
| `prefix h/j/k/l` | Navigate panes (vim-style) |
| `prefix r` | Reload tmux config |
| `prefix Ctrl-r` | Reopen tabs from the last save that aren't open |
| `M-Left / M-Right` | Previous / next tab |
| `Ctrl+A` then `Shift+M` | Toggle quiet mode for agent alerts |
| `Middle-click status bar` | Kill clicked tab |
| `Drag a tab` | Drop it on another tab to move it there, or past the last tab to move it to the end; a blue bar shows where it will land |

Mouse text selection is overridden so that releasing the mouse copies to clipboard without scrolling to the bottom of the pane. Press `Escape` or `q` to exit copy mode and return to the bottom.

## macOS helpers

### agent-update

Keeps Claude Code, Codex and the Antigravity CLI current without `brew upgrade`. The `com.local.agent-update` LaunchAgent runs `scripts/agent-update.sh` every 10 minutes. Once an hour it upgrades whichever of the `claude-code@latest`, `claude-code` and `codex` casks are installed and runs `agy update`.

Choose a mode by writing `refresh` (default), `upgrade` (install updates without restarting tabs), or `off` to `~/.config/dotfiles/agent-update-mode`. This also applies to manual `--now` runs. Each CLI has its own hourly check. Busy tabs, active subagents, background shell commands and inspection errors defer that CLI’s upgrade. Deferred and failed checks retry at the next ten-minute run.

In `refresh` mode each run then calls `tabs.py refresh`, which moves agent tabs still on an old binary onto the new one: it quits the CLI and resumes the same conversation in the same tab. A tab is left alone while it works or waits on you, while it printed anything in the last minute (a working CLI redraws its timer every second), and while it's on a screen used in the last 30 minutes, so busy tabs move over once they go quiet.

A CLI's upgrade waits while one of its tabs is working, since an upgrade deletes or replaces files the running version still loads. Tabs with an unsent draft, background commands or subagents, or launch flags a resume would drop are left alone too, and the log says why once.

`claude` runs from a copy at `~/.local/share/dotfiles/bin/claude`, first on PATH. macOS keys a command-line program's privacy permissions (Privacy & Security) to its file path, and Homebrew puts each version in its own folder, so each update used to appear as a new app and ask again. Claude Code's own auto-updater is off (`DISABLE_AUTOUPDATER` in `claude/settings.json`).

```bash
bash scripts/agent-update.sh --now          # check for new versions right away
tail -f ~/Library/Logs/agent-update.log
launchctl bootout gui/$(id -u)/com.local.agent-update && rm -r ~/Library/LaunchAgents/com.local.agent-update.plist ~/.local/share/dotfiles/bin   # uninstall
```

Only tabs started from a shell with the new refresh wrapper are eligible. The wrapper resumes the same conversation itself after a graceful exit. Refresh skips splits and unrecognized input layouts, never force-quits a CLI, and checks the foreground program, conversation ID and updated binary before logging a launch. The CLI can still reject a resume ID after launching.

### bigfoot-thru

The Behringer BIGFOOT mic is shared with a PC through a USB KVM. Each time it reconnects to the Mac, macOS turns its play-through ("Thru" in Audio MIDI Setup) back on, so you hear yourself in the headphones. `macos/bigfoot-thru/bigfoot-thru.swift` is a small LaunchAgent that watches for audio device changes and sets `kAudioDevicePropertyPlayThru` back to 0 on any device named "BIGFOOT".

`install.sh` compiles it to `~/.local/bin/bigfoot-thru`, writes `~/Library/LaunchAgents/com.local.bigfoot-thru.plist`, and (re)loads the agent.

Check it:

```bash
launchctl print gui/$(id -u)/com.local.bigfoot-thru | head
tail -f ~/Library/Logs/bigfoot-thru.log   # "thru 1 -> 0 (status 0)" after each reconnect
```

Uninstall:

```bash
launchctl bootout gui/$(id -u)/com.local.bigfoot-thru
rm ~/Library/LaunchAgents/com.local.bigfoot-thru.plist ~/.local/bin/bigfoot-thru
```
