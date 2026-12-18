# dotfiles rules

## Installing

`install.sh` manages every symlink. To add a dotfile, add its link to `install.sh` and run it; don't also `ln -sf` by hand. This Mac is the leader: run `./install.sh --leader`. Without the flag it runs follower mode, which appends includes instead of linking.

`Cmd+Shift+,` reloads Ghostty's config, but font changes (such as `ghostty/AgentTabs.ttf`) only load after quitting Ghostty with `Cmd+Q`.

## Checking changes

- Run `bash scripts/tmux-check.sh` first when debugging tmux or zsh. It checks the server, hooks, saved tabs and shell syntax in one pass.
- Use `bash scripts/test-all.sh` for a repo-wide check before and after updates. It compares versions with the last passing run and includes the tab suite.
- Syntax-check zsh files with `zsh -n <file>`. Don't source them to test.
- `zsh/p10k.zsh` is 95 KB. Search for the segment (`POWERLEVEL9K_<SEGMENT>_*`) and read only that range.

## Agent tabs

- Keep Claude, Codex and Antigravity at parity. A tab feature, alert or fix for one CLI should work the same for the others. When one can't do it, say why in the code or PR, and say what it would take.
- To see what a CLI's hooks send, log them from a throwaway session in a scratch folder: `claude --setting-sources local --settings <file>`, or a project `.codex/hooks.json` or `.agents/hooks.json` there. Set `DOTFILES_NO_TAB=1` so your real hooks stay out of it. Codex runs hooks from a shared server that keeps the environment of the tab that started it (your real tmux server and pane), so they never see that variable or a test tmux server; they ignore a conversation no real tab has. To test Codex, replay its logged payloads with `TMUX` pointing at the test server and no `TMUX_PANE`.
- `scripts/agent-tab.py` turns each CLI's hooks into tab state; `scripts/tabs.py` saves and restores tabs by conversation ID.
- While tabs spin, the spinner keeps a tmux control-mode client attached. Anything that picks a client (focus checks, `list-clients`, Hammerspoon) must skip it with `-f '#{!=:#{client_control_mode},1}'`.
- `scripts/agent-update.sh` (LaunchAgent `com.local.agent-update`, every 10 minutes) upgrades the CLIs hourly; `tabs.py refresh` then quits idle tabs still on an old binary and resumes them in place. Log: `~/Library/Logs/agent-update.log`.
- Run `bash scripts/test-tabs.sh` after changing save, restore, reopen or refresh. It uses fake CLIs on isolated tmux servers, so it costs no usage.
- For anything else, test on a separate server (`tmux -L test -f tmux/tmux.conf`) with `XDG_STATE_HOME` pointed at a scratch folder, so the real saved tabs and sessions aren't touched.
- Test resumes with throwaway conversations, never ones open in real tabs: two CLIs writing to one conversation's history can corrupt it.

## BIGFOOT mic helper (macos/bigfoot-thru/)

A LaunchAgent (`com.local.bigfoot-thru`) keeps play-through ("Thru" in Audio MIDI Setup) off on the Behringer BIGFOOT USB mic. macOS turns it back on each time the mic reconnects through the USB KVM.

- Source: `macos/bigfoot-thru/bigfoot-thru.swift`. It listens for CoreAudio device changes and sets `kAudioDevicePropertyPlayThru` to 0 on input/output/play-through scopes of any device named "BIGFOOT".
- `install.sh` compiles it to `~/.local/bin/bigfoot-thru` (only when the source is newer), writes the plist from the `__HOME__` template to `~/Library/LaunchAgents/`, then runs `launchctl bootout` + `bootstrap`. Edit the template in the repo, never the installed plist.
- Build with `DEVELOPER_DIR=/Library/Developer/CommandLineTools swiftc`: the Xcode license is not accepted on this Mac. Do not run `sudo xcodebuild -license` without asking.
- Status: `launchctl print gui/$(id -u)/com.local.bigfoot-thru`. Log: `~/Library/Logs/bigfoot-thru.log`; a fix shows as `thru 1 -> 0 (status 0)`.
- If Thru still comes back, the setting may need to be set per channel (elements 1-2), or Audio MIDI Setup may change a different property. Compare PlayThru/Mute values across scopes and elements 0-2 with Thru on and with Thru off.
- Uninstall steps are in README.md under "macOS helpers".
