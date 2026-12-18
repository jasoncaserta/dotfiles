#!/bin/bash
# macOS update checks. Run with bash scripts/test-all.sh.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
tmp=$(mktemp -d /tmp/dotfiles-check.XXXXXX) || exit 1
trap 'rm -rf "$tmp"' EXIT
unset PYTHONOPTIMIZE
export HOMEBREW_NO_AUTO_UPDATE=1 DEVELOPER_DIR=/Library/Developer/CommandLineTools
baseline="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/test-versions.txt"
passed=0 failed=0

check() {
  local label="$1"
  shift
  printf '\n=== %s ===\n' "$label"
  # Fail fast inside each group, but run the remaining groups after a failure.
  (set -e; "$@")
  if [[ $? -eq 0 ]]; then
    echo "[ok] $label"
    ((passed+=1))
  else
    echo "[FAIL] $label"
    ((failed+=1))
  fi
}

dependencies() {
  printf 'macOS '
  sw_vers -productVersion
  printf 'dotfiles '
  git rev-parse --short HEAD
  bash --version | head -1
  zsh --version
  python3 --version
  swiftc --version
  brew --version
  local packages casks tool
  packages=$(awk '/^brew_install / {print $2}' install.sh)
  casks=$(awk '/^brew_install_cask / {print $2}' install.sh)
  [[ -n "$packages" && -n "$casks" ]] || { echo "Missing package lists in install.sh"; return 1; }
  brew list --formula --versions $packages
  brew list --cask --versions $casks
  # Self-updating apps can be newer than their Homebrew receipts.
  for tool in Ghostty Hammerspoon; do
    printf '%s.app ' "$tool"
    plutil -extract CFBundleShortVersionString raw -o - "/Applications/$tool.app/Contents/Info.plist"
  done
  for tool in tmux eza fzf zoxide jq; do
    command -v "$tool" >/dev/null || { echo "Missing $tool on PATH"; return 1; }
  done
  for tool in claude codex agy; do
    if command -v "$tool" >/dev/null; then
      printf '%s ' "$tool"
      "$tool" --version
    else
      echo "$tool (optional) unavailable"
    fi
  done
}

syntax() {
  local f
  for f in install.sh scripts/*.sh; do bash -n "$f"; done
  for f in zsh/zshrc zsh/zprofile zsh/p10k.zsh; do zsh -n "$f"; done
  python3 -B - <<'PY'
from pathlib import Path
for path in Path("scripts").glob("*.py"):
    compile(path.read_bytes(), str(path), "exec")
PY
  git config --file git/gitconfig.template --list >/dev/null
  plutil -lint macos/bigfoot-thru/*.plist macos/agent-update/*.plist
}

agent_configs() {
  local f
  for f in claude/*.json codex/*.json gemini/*.json; do
    jq -se 'length == 1 and (.[0] | type == "object")' "$f" >/dev/null || { echo "Invalid $f"; return 1; }
  done
  python3 -B - <<'PY'
from pathlib import Path
try:
    import tomllib
except ImportError:
    from pip._vendor import tomli as tomllib  # Apple's Python 3.9
tomllib.loads(Path("codex/config.toml").read_text())
PY
  if command -v codex >/dev/null; then
    codex execpolicy check --rules codex/rules/default.rules -- true >/dev/null
  else
    echo "Skipping Codex rule validation (CLI unavailable)"
  fi
}

lua_syntax() {
  # Compile without executing the config or requiring a running Hammerspoon.
  python3 -B - <<'PY'
import ctypes as c
lua = c.CDLL("/Applications/Hammerspoon.app/Contents/Frameworks/LuaSkin.framework/LuaSkin")
lua.luaL_newstate.restype = c.c_void_p
state = c.c_void_p(lua.luaL_newstate())
if not state:
    raise SystemExit("Could not create Lua state")
try:
    if lua.luaL_loadfilex(state, b"hammerspoon/init.lua", b"t"):
        lua.lua_tolstring.restype = c.c_char_p
        raise SystemExit(lua.lua_tolstring(state, -1, None).decode())
finally:
    lua.lua_close(state)
PY
}

tab_font() {
  grep -Fx 'font-codepoint-map = U+F5000-U+F5013=Dotfiles Agent Tabs' ghostty/config
  swift - <<'SWIFT'
import CoreText
import Foundation
let url = URL(fileURLWithPath: "ghostty/AgentTabs.ttf")
guard let data = CGDataProvider(url: url as CFURL), let face = CGFont(data) else {
    print("Cannot read AgentTabs.ttf")
    exit(1)
}
let font = CTFontCreateWithGraphicsFont(face, 12, nil, nil)
let chars = CTFontCopyCharacterSet(font)
guard CTFontCopyFamilyName(font) as String == "Dotfiles Agent Tabs" else {
    print("Unexpected tab font family")
    exit(1)
}
for n: UInt32 in 0xF5000...0xF5013 where !CFCharacterSetIsLongCharacterMember(chars, n) {
    print(String(format: "Missing U+%X", n))
    exit(1)
}
SWIFT
}

# Use the disposable leader home for tmux and zsh, even on a follower Mac.
test_home() {
  export HOME="$tmp/leader" XDG_STATE_HOME="$tmp/state" TMUX_TMPDIR="$tmp"
  export XDG_CACHE_HOME="$HOME/.cache" XDG_CONFIG_HOME="$HOME/.config" NO_AUTO_TMUX=1
  unset TMUX TMUX_PANE DOTFILES_SCREEN DOTFILES_NO_TAB DOTFILES_CODEX_PANE HISTFILE
  [[ -f "$HOME/.zshrc" ]] || { echo "Missing scratch leader install"; return 1; }
}

tmux_config() {
  test_home
  tmux -L config -f /dev/null new-session -d -s config 'sleep 60'
  trap 'tmux -L config kill-server 2>/dev/null || true' EXIT
  tmux -L config source-file "$PWD/tmux/tmux.conf"
  [[ "$(tmux -L config show-window-options -gv window-status-current-style)" == default ]] ||
    { echo "Active tab should use the configured colors without tmux's underline"; return 1; }
  [[ "$(tmux -L config show-window-options -gv window-status-bell-style)" == default ]] ||
    { echo "A bell should leave the gap between tabs unchanged"; return 1; }
}

tabs() {
  test_home
  bash scripts/test-tabs.sh
}

check "Dependencies and versions" dependencies > "$tmp/versions"
cat "$tmp/versions"
if [[ -f "$baseline" ]] && ! cmp -s "$baseline" "$tmp/versions"; then
  echo "Version changes since the last passing run (- previous, + current)"
  diff -U0 "$baseline" "$tmp/versions" || true
fi
check "Shell, Python, Git and plist syntax" syntax
check "Agent configs" agent_configs
check "Automatic CLI updates" python3 -B scripts/test-updates.py
check "Hammerspoon Lua" lua_syntax
check "Ghostty config" /Applications/Ghostty.app/Contents/MacOS/ghostty +validate-config --config-file="$PWD/ghostty/config"
check "Tab font and glyphs" tab_font
# install.sh --upgrade skips this before upgrading: a pull leaves the copies
# stale until it reapplies them.
[[ -n "${DOTFILES_SKIP_INSTALLED:-}" ]] || check "Current installation" python3 -B scripts/test-install.py installed
check "Leader install and upgrade" python3 -B scripts/test-install.py leader "$tmp/leader"
check "Follower install and upgrade" python3 -B scripts/test-install.py follower "$tmp/follower"
check "tmux configuration" tmux_config
check "Tab regression suite" tabs

printf '\n%d passed, %d failed\n' "$passed" "$failed"
(( failed == 0 )) || exit 1
mkdir -p "$(dirname "$baseline")" && mv "$tmp/versions" "$baseline" || exit 1
echo "Saved versions to $baseline"
