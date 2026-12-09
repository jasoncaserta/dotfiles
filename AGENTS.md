# dotfiles Codex Rules

## p10k.zsh Edits

`zsh/p10k.zsh` is large. Do not read the full file unless the task requires understanding the whole file.

1. Find the relevant section first with `rg -n "<segment_name|POWERLEVEL9K_>" zsh/p10k.zsh | head -20`.
2. Read only the relevant range with `sed -n`.
3. Make all planned changes in one edit pass.
4. Verify by re-reading only the changed lines.

## tmux / zsh Debugging

Use the diagnostic script before manually repeating tmux and shell checks:

```bash
bash /Users/jasoncaserta/Projects/dotfiles/scripts/tmux-check.sh
```

This replaces repeated ad hoc runs of `tmux source-file`, `tmux show-hooks`, `zsh -n`, and resurrection-file inspections. Only dig deeper into individual files when the diagnostic output points to a specific issue.

For shell syntax checks, `zsh -n <file>` is sufficient; do not source the file just to check syntax.

## Search Hygiene

Use `rg -l` before dumping matches, cap broad searches with `-m 20` or `head`, and avoid searching dependency folders, generated files, session histories, or home-directory trees unless the task explicitly requires it.

## Install / Symlink Changes

`install.sh` manages symlinks. When adding a new dotfile:

1. Add the symlink entry to `install.sh`.
2. Run `./install.sh` once to apply it.
3. Do not both manually `ln -sf` and edit `install.sh`; use one path.

## BIGFOOT mic helper (macos/bigfoot-thru/)

A LaunchAgent (`com.local.bigfoot-thru`) keeps play-through ("Thru" in Audio MIDI Setup) off on the Behringer BIGFOOT USB mic. macOS turns it back on each time the mic reconnects through the USB KVM.

- Source: `macos/bigfoot-thru/bigfoot-thru.swift`. It listens for CoreAudio device changes and sets `kAudioDevicePropertyPlayThru` to 0 on input/output/play-through scopes of any device named "BIGFOOT".
- `install.sh` compiles it to `~/.local/bin/bigfoot-thru` (only when the source is newer), writes the plist from the `__HOME__` template to `~/Library/LaunchAgents/`, then runs `launchctl bootout` + `bootstrap`. Edit the template in the repo, never the installed plist.
- Build with `DEVELOPER_DIR=/Library/Developer/CommandLineTools swiftc`: the Xcode license is not accepted on this Mac. Do not run `sudo xcodebuild -license` without asking.
- Status: `launchctl print gui/$(id -u)/com.local.bigfoot-thru`. Log: `~/Library/Logs/bigfoot-thru.log`; a fix shows as `thru 1 -> 0 (status 0)`.
- If Thru still comes back, the setting may need to be set per channel (elements 1-2), or Audio MIDI Setup may change a different property. Compare PlayThru/Mute values across scopes and elements 0-2 with Thru on and with Thru off.
- Uninstall steps are in README.md under "macOS helpers".
