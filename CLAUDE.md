# dotfiles — Claude Code Rules

## p10k.zsh Edits (95KB — read sections, not the whole file)

Never read the full `~/.p10k.zsh` / `zsh/p10k.zsh` unless the task requires understanding the entire file. Instead:

1. Find the relevant section first: `rg -n "<segment_name|POWERLEVEL9K_>" zsh/p10k.zsh | head -20`
2. Read only that line range using `Read` with `offset` + `limit`
3. Make all planned changes in one `Edit` pass
4. Verify by re-reading only the changed lines — not the full file

For prompt color/icon/segment tweaks, the relevant block is almost always under the named segment (e.g. `POWERLEVEL9K_VCS_*`, `POWERLEVEL9K_DIR_*`). One targeted read + one edit is the whole workflow.

## tmux / zsh Debugging

Instead of manually repeating `tmux source-file`, `tmux show-hooks`, `zsh -n`, and resurrection file inspections, run the diagnostic script first:

```bash
bash /Users/jasoncaserta/Projects/dotfiles/scripts/tmux-check.sh
```

This script runs the common check sequence in one pass and prints a summary. Only dig deeper into individual files if the script output points to a specific issue.

## Install / Symlink Changes

`install.sh` manages all symlinks. When adding a new dotfile:
1. Add the symlink entry to `install.sh`
2. Run `./install.sh` once to apply
3. Do not manually `ln -sf` and also edit `install.sh` — pick one path.

## BIGFOOT mic helper (macos/bigfoot-thru/)

A LaunchAgent (`com.local.bigfoot-thru`) keeps play-through ("Thru" in Audio MIDI Setup) off on the Behringer BIGFOOT USB mic. macOS turns it back on each time the mic reconnects through the USB KVM.

- Source: `macos/bigfoot-thru/bigfoot-thru.swift`. It listens for CoreAudio device changes and sets `kAudioDevicePropertyPlayThru` to 0 on input/output/play-through scopes of any device named "BIGFOOT".
- `install.sh` compiles it to `~/.local/bin/bigfoot-thru` (only when the source is newer), writes the plist from the `__HOME__` template to `~/Library/LaunchAgents/`, then runs `launchctl bootout` + `bootstrap`. Edit the template in the repo, never the installed plist.
- Build with `DEVELOPER_DIR=/Library/Developer/CommandLineTools swiftc`: the Xcode license is not accepted on this Mac. Do not run `sudo xcodebuild -license` without asking.
- Status: `launchctl print gui/$(id -u)/com.local.bigfoot-thru`. Log: `~/Library/Logs/bigfoot-thru.log`; a fix shows as `thru 1 -> 0 (status 0)`.
- If Thru still comes back, the setting may need to be set per channel (elements 1-2), or Audio MIDI Setup may change a different property. Compare PlayThru/Mute values across scopes and elements 0-2 with Thru on and with Thru off.
- Uninstall steps are in README.md under "macOS helpers".
