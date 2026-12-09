# dotfiles

Ghostty + tmux + zsh + Powerlevel10k + eza + zoxide setup for macOS with smart terminal notifications.

> **Tab terminology:** "tab" means a tmux window throughout — Ghostty native tabs aren't available in the quick terminal.

## What you get

**Persistent tmux session**
Ghostty always attaches to (or creates) a session named `main`. Works in the quick terminal. Set `NO_AUTO_TMUX=1` to skip.

**Smart auto-save**
Snapshots save automatically every 30 seconds via a background loop that starts with Ghostty and runs as long as tmux is alive. Only one loop runs at a time. Green text appears in the status bar for 5 seconds after each save instead of the default resurrect banner.

**Restore picker**
On a fresh Ghostty launch when tmux is not running, an fzf picker shows recent saves grouped by type:

```
Restore tmux? >
> auto    2m ago
  auto    35m ago
  manual  1h ago
  new session
```

If the quick terminal and a regular Ghostty window open simultaneously, both show the picker; whichever you answer first wins and the other dismisses automatically.

**Status bar save times**
The top-right of the status bar shows the age of the last auto and manual save:

```
auto: 3m ago  manual: 1h ago
```

**Long-running command notifications**
Any command taking longer than 3 seconds triggers a macOS notification via Hammerspoon when it finishes. The notification title shows the command name; clicking it opens Ghostty quick terminal and jumps to the tmux tab where it ran. Threshold is configurable via `TERMINAL_ALERT_MIN_SECONDS`.

**Claude, Codex, and Gemini notifications**
They send notifications when they need attention, finish a turn, or hit a rate/token limit. Codex notifications are limited to the hooks installed in this repo.

| Trigger | Claude | Codex | Gemini |
|---------|--------|-------|--------|
| Turn done | ✓ hook (`Stop`) | ✓ hook (`Stop`) | ✓ hook (`AfterAgent`) |
| Asks a question | ✓ hook (`PreToolUse`) | via `Stop`; no separate hook | ✓ hook (`BeforeTool`) |
| Permission prompt | ✓ hook (`PermissionRequest`) | ✓ hook (`PermissionRequest`) | ✓ hook (`Notification`) |
| Elicitation / MCP | ✓ hook (`Elicitation`) | ✗ | ✓ hook (`Notification`) |
| Rate / token limit | ✓ hook (`StopFailure`) | ✗ | ✓ (handled via `AfterAgent`) |

Claude's `StopFailure` hook fires on any API error (rate limit, token limit, billing, etc.) and sends **"hit an error :("**. Codex also uses `UserPromptSubmit` to clear tmux attention state when a new prompt is submitted; it does not send a notification.

The `codex` shell wrapper automatically passes `-c features.hooks=true`. The installer sets up all AI tooling config:

| File | Symlink target | Notes |
|------|---------------|-------|
| `~/.claude/settings.json` | `claude/settings.json` | Hooks config |
| `~/.claude/CLAUDE.md` | `claude/CLAUDE.md` | Global instructions |
| `~/.claude/RTK.md` | `claude/RTK.md` | RTK usage notes loaded by Claude |
| `~/.codex/hooks.json` | `codex/hooks.json` | Hooks config |
| `~/.codex/config.toml` | `codex/config.toml` | Model, features, trust levels, MCP servers |
| `~/.codex/AGENTS.md` | `codex/AGENTS.md` | Global Codex instructions |
| `~/.codex/RTK.md` | `codex/RTK.md` | RTK usage notes loaded by Codex |
| `~/.codex/rules/` | `codex/rules/` | Auto-allow rules for Codex |
| `~/.gemini/settings.json` | `gemini/settings.json` | Hooks config |
| `~/.gemini/GEMINI.md` | `gemini/GEMINI.md` | Global instructions |
| `~/.gemini/RTK.md` | `gemini/RTK.md` | RTK usage notes loaded by Gemini |
| `~/.gemini/hooks/` | `gemini/hooks/` | Gemini shell-command rewrite hook |
| `~/.gemini/policies/` | `gemini/policies/` | Auto-allow rules for Gemini |

RTK is installed by Homebrew and reduces shell-output token usage. Claude and Gemini rewrite supported shell commands automatically through hooks. Codex loads `~/.codex/RTK.md`, which instructs it to prefix verbose shell commands with `rtk`. Check savings with `rtk gain`.

tmux-resurrect directly relaunches `codex` panes after restore. `claude` and `gemini` panes are restored by `scripts/tmux-restore.sh`, which stages the command and then focuses each pane briefly before sending Enter so restored scrollback remains reachable.
Snapshots are trimmed to the `main` session after each save so old side sessions do not bloat restore time.
Pane contents are captured on save, so restore shows prior terminal output above a banner before starting a fresh `claude`, `codex`, or `gemini` process.
Resizing a restored Claude or Gemini pane can still make the preserved output above the banner unreachable; this appears to be part of the terminal redraw behavior rather than something tmux can reliably prevent.
Only the last 3 autosaves and last 3 manual saves are retained, along with their matching pane-content sidecars.

**tmux diagnostics**
Run `bash scripts/tmux-check.sh` to diagnose common issues in one pass — checks the tmux server, resurrect plugin, last save age, global hooks, shell script syntax, and the p10k symlink. Use this instead of manually running `tmux show-hooks`, `zsh -n`, and resurrection file inspections separately.

**tmux-only notifications**
All hooks check for `TMUX_PANE` before firing — notifications only trigger when Claude is running inside tmux (i.e. this setup). Claude launched outside tmux, such as in a [Conductor](https://conductor.build) workspace or any other context, is silently ignored since those environments have their own notification systems.

**Tab attention indicator**
When a notification fires, a 🔔 appears in the status bar for that tab and a persistent macOS notification is shown. Both clear together under the same conditions:

| Event | Bell clears | Notification clears |
|-------|-------------|---------------------|
| Switch to the tab (keyboard or clicking the tab in the status bar) | ✓ | ✓ |
| Switch away from the tab (notification fired while you were already on it) | ✓ | ✓ |
| Focus any pane in the tab | ✓ | ✓ |
| Start typing in the tab | ✓ | ✓ |
| Click into Ghostty from another app while already on the tab | ✓ | ✓ |
| Click the macOS notification | ✓ | ✓ (opens quick terminal and switches to the tab) |
| Close the tab | n/a | ✓ |
| Detach from tmux | ✓ all | ✓ all |

**Tab auto-rename**
The tab title updates to the currently running command and resets to `zsh` when it finishes.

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
- [rtk](https://github.com/rtk-ai/rtk)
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

Use leader mode explicitly:

```bash
./install.sh --leader
```

**Leader** — sets up full symlinks so edits to your dotfiles (e.g. `~/.zshrc`) write directly into the repo. Just commit and push. `git pull` on any other machine picks up changes immediately.

**Follower** — never touches your existing config files. Appends include directives alongside your existing settings. For Claude and Codex hooks it merges only events not already defined. Re-running is safe — all steps are idempotent.

To get updates as a follower: `git pull && ./install.sh`. Behavior changes are picked up by `git pull` alone; new features require re-running `install.sh`.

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

After a reboot, open Ghostty and use the restore picker to choose a snapshot or start a new session.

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
| `prefix Ctrl-s` | Save tmux snapshot manually |
| `prefix Ctrl-r` | Restore tmux snapshot manually |
| `M-Left / M-Right` | Previous / next tab |
| `Middle-click status bar` | Kill clicked tab |

Mouse text selection is overridden so that releasing the mouse copies to clipboard without scrolling to the bottom of the pane. Press `Escape` or `q` to exit copy mode and return to the bottom.

## macOS helpers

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
