#!/bin/bash
set -euo pipefail

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ── helpers ──────────────────────────────────────────────────────────────────

green()  { printf '\033[0;32m%s\033[0m\n' "$*"; }
yellow() { printf '\033[0;33m%s\033[0m\n' "$*"; }
red()    { printf '\033[0;31m%s\033[0m\n' "$*"; }

# Symlink $src → $dst. Backs up real files; replaces stale symlinks.
link() {
  local src="$1" dst="$2"
  mkdir -p "$(dirname "$dst")"
  if [[ -e "$dst" && ! -L "$dst" ]]; then
    local backup="$dst.bak"
    if [[ -e "$backup" || -L "$backup" ]]; then
      backup="$dst.bak.$(date +%Y%m%d-%H%M%S).$$"
    fi
    yellow "  backing up $dst → $backup"
    mv "$dst" "$backup"
  fi
  if [[ -L "$dst" ]]; then
    rm "$dst"
  fi
  ln -s "$src" "$dst"
  green "  linked $dst"
}

# Append $line to $file only if $line is not already present.
# Skips files that are already symlinks into this repo (already "included").
append_if_missing() {
  local file="$1" line="$2"
  mkdir -p "$(dirname "$file")"
  if [[ -L "$file" && "$(readlink "$file")" == "$DOTFILES"* ]]; then
    green "  already symlinked to repo (skipped): $file"
    return
  fi
  if [[ ! -f "$file" ]]; then
    printf '%s\n' "$line" > "$file"
    green "  created $file"
  elif grep -qF "$line" "$file"; then
    green "  already present in $file (skipped)"
  else
    printf '\n%s\n' "$line" >> "$file"
    green "  appended to $file"
  fi
}

# Keep machine-local settings and migrate the old dotfiles hooks on upgrades.
merge_settings_json() {
  local src="$1" dst="$2"
  mkdir -p "$(dirname "$dst")"
  if [[ -L "$dst" && "$(readlink "$dst")" == "$DOTFILES"* ]]; then
    green "  already symlinked to repo (skipped): $dst"
    return
  fi
  if [[ ! -f "$dst" ]]; then
    cp "$src" "$dst"
    green "  created $dst"
    return
  fi
  local tmp skipped_keys skipped_mcp
  tmp=$(mktemp)

  skipped_keys=$(jq -rn --slurpfile d "$dst" --slurpfile s "$src" '
    [($s[0] | keys[]) |
      select(. != "mcpServers" and . != "hooks" and . != "permissions" and . != "dotfiles-tabs") |
      select(. != "env" or any($s[0].env | keys[]; . as $k |
        $d[0].env[$k] != null and $d[0].env[$k] != $s[0].env[$k])) |
      select($d[0][.] != null and $d[0][.] != $s[0][.])
    ] | join(", ")
  ')

  skipped_mcp=$(jq -rn --slurpfile d "$dst" --slurpfile s "$src" '
    [($s[0].mcpServers // {}) | keys[] |
      select(. as $k | ($d[0].mcpServers // {})[$k] != null and ($d[0].mcpServers // {})[$k] != ($s[0].mcpServers // {})[$k])
    ] | join(", ")
  ')

  # Deep-merge: for every top-level key in src, copy it into dst only if dst
  # doesn't already have it. Shared structured keys are merged below.
  jq -L "$DOTFILES/scripts" --arg provider "$(basename "$(dirname "$src")")" -s '
    include "agent-hooks";
    .[0] as $dst | .[1] as $src |
    reduce ($src | keys[]) as $k (
      $dst;
      if ($k == "dotfiles-tabs") then
        .[$k] = ((.[$k] // {}) | merge_agent_hooks("antigravity"; $src[$k]))
      elif $k == "env" then .env = ($src.env + ($dst.env // {}))
      elif ($k == "mcpServers" or $k == "hooks" or $k == "permissions") then . else
        if .[$k] == null then .[$k] = $src[$k] else . end
      end
    ) |
    if $src.hooks != null or ($provider == "gemini" and .hooks != null) then
      .hooks = ((.hooks // {}) | merge_agent_hooks($provider; $src.hooks // {}))
    else . end |
    if ($src.mcpServers // null) != null then
      .mcpServers = (($dst.mcpServers // {}) + (($src.mcpServers // {}) | with_entries(select(.key as $k | ($dst.mcpServers // {})[$k] == null))))
    else . end |
    if (($src.permissions.allow // null) != null or ($dst.permissions.allow // null) != null) then
      .permissions.allow = ((($dst.permissions.allow // []) + ($src.permissions.allow // [])) | unique)
    else . end
  ' "$dst" "$src" > "$tmp" || { rm -f "$tmp"; return 1; }
  mv "$tmp" "$dst"

  green "  merged $dst"
  if [[ -n "$skipped_keys" || -n "$skipped_mcp" ]]; then
    yellow "  WARNING: $dst has local conflicts — full dotfile install not applied"
    [[ -n "$skipped_keys" ]] && yellow "    skipped keys (local differs): $skipped_keys"
    [[ -n "$skipped_mcp" ]] && yellow "    skipped MCP servers (already defined): $skipped_mcp"
    yellow "    To apply dotfile values, remove conflicting keys from $dst and re-run install"
  fi
}

# ── guard ────────────────────────────────────────────────────────────────────

if [[ "$(uname)" != "Darwin" ]]; then
  red "This dotfiles setup is macOS-only."
  exit 1
fi

# Antigravity uses named hook groups, separate from the legacy Gemini settings.
install_antigravity_hooks() {
  local src="$DOTFILES/gemini/antigravity-hooks.json" dst="$HOME/.gemini/config/hooks.json"
  if [[ ! -e "$dst" ]]; then
    link "$src" "$dst"
  elif [[ ! "$src" -ef "$dst" ]]; then
    merge_settings_json "$src" "$dst"
  fi
}

install_tab_font() {
  local dst="$HOME/Library/Fonts/DotfilesAgentTabs.ttf"
  mkdir -p "$HOME/Library/Fonts"
  if ! cmp -s "$DOTFILES/ghostty/AgentTabs.ttf" "$dst"; then
    install -m 644 "$DOTFILES/ghostty/AgentTabs.ttf" "$dst"
    green "  installed $dst"
  fi
}

case "$#:${1:-}" in
  1:--agent-hooks) install_antigravity_hooks; exit 0 ;;
  1:--tab-font) install_tab_font; exit 0 ;;
esac

role=follower
upgrade=false
for arg in "$@"; do
  case "$arg" in
    --leader) role=leader ;;
    --upgrade) upgrade=true ;;
    *)
      red "Usage: ./install.sh [--leader] [--upgrade] | --agent-hooks | --tab-font"
      exit 1
      ;;
  esac
done

# ── dependencies ──────────────────────────────────────────────────────────────

formulae=()
casks=()

brew_install() {
  local pkg="$1"
  formulae+=("$pkg")
  if brew list "$pkg" >/dev/null 2>&1; then
    green "  already installed: $pkg"
  else
    echo "  installing $pkg..."
    brew install "$pkg"
    green "  installed $pkg"
  fi
}

brew_install_cask() {
  local pkg="$1"
  casks+=("$pkg")
  if brew list --cask "$pkg" >/dev/null 2>&1; then
    green "  already installed: $pkg"
  else
    echo "  installing $pkg..."
    brew install --cask "$pkg"
    green "  installed $pkg"
  fi
}

if ! command -v brew >/dev/null 2>&1; then
  yellow "Homebrew not found — install it from https://brew.sh then re-run."
  exit 1
fi

if [[ "$upgrade" == true ]]; then
  echo "Checking the current installation before upgrading..."
  # Installed copies (tab font, LaunchAgent, merged hooks) lag a git pull until
  # this run reapplies them, so compare them only in the check afterwards.
  DOTFILES_SKIP_INSTALLED=1 bash "$DOTFILES/scripts/test-all.sh"
  # Upgrade only the packages below and what they need. Homebrew still checks
  # other packages that depend on an upgraded library, so none is left broken.
  export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
  brew update
fi

echo "Installing dependencies..."
brew_install tmux
brew_install powerlevel10k
brew_install eza
brew_install zoxide
brew_install fzf
brew_install jq
brew_install zsh-autosuggestions
brew_install_cask ghostty
brew_install_cask hammerspoon
brew_install_cask font-jetbrains-mono-nerd-font
echo

if [[ "$upgrade" == true ]]; then
  # An unscoped brew upgrade would update every installed package.
  [[ -n "${formulae[0]:-}" && -n "${casks[0]:-}" ]] || exit 1
  brew upgrade --formula "${formulae[@]}"
  # No --greedy: Ghostty and Hammerspoon update themselves, and Homebrew,
  # going by its older install record, would put the cask's version back.
  brew upgrade --cask "${casks[@]}"
fi

echo
echo "Setting up as $role from $DOTFILES"
echo

# ── leader: full symlinks ─────────────────────────────────────────────────────

if [[ "$role" == leader ]]; then
  link "$DOTFILES/zsh/zshrc"              "$HOME/.zshrc"
  link "$DOTFILES/zsh/zprofile"           "$HOME/.zprofile"
  link "$DOTFILES/tmux/tmux.conf"         "$HOME/.tmux.conf"
  link "$DOTFILES/ghostty/config"         "$HOME/.config/ghostty/config"
  link "$DOTFILES/hammerspoon/init.lua"   "$HOME/.hammerspoon/init.lua"
  link "$DOTFILES/scripts/notify.sh"      "$HOME/.notify.sh"
  link "$DOTFILES/git/gitignore_global"   "$HOME/.config/git/ignore"
  link "$DOTFILES/claude/settings.json"   "$HOME/.claude/settings.json"
  link "$DOTFILES/agents/AGENTS.md"       "$HOME/.claude/CLAUDE.md"
  link "$DOTFILES/claude/skills"          "$HOME/.claude/skills"
  link "$DOTFILES/codex/hooks.json"       "$HOME/.codex/hooks.json"
  link "$DOTFILES/codex/config.toml"      "$HOME/.codex/config.toml"
  link "$DOTFILES/agents/AGENTS.md"       "$HOME/.codex/AGENTS.md"
  link "$DOTFILES/codex/rules"            "$HOME/.codex/rules"
  link "$DOTFILES/agents/AGENTS.md"       "$HOME/AGENTS.md"
  link "$DOTFILES/gemini/settings.json"   "$HOME/.gemini/settings.json"
  link "$DOTFILES/agents/AGENTS.md"       "$HOME/.gemini/GEMINI.md"
  link "$DOTFILES/zsh/p10k.zsh"           "$HOME/.p10k.zsh"
  chmod +x "$DOTFILES/scripts/notify.sh"

# ── follower: non-destructive includes + agent config links ───────────────────

else
  append_if_missing "$HOME/.zshrc"    "source \"$DOTFILES/zsh/zshrc\""
  append_if_missing "$HOME/.zprofile" "export PATH=\"/opt/homebrew/bin:\$PATH\""
  append_if_missing "$HOME/.tmux.conf" "source-file \"$DOTFILES/tmux/tmux.conf\""
  append_if_missing "$HOME/.config/ghostty/config" "config-file = $DOTFILES/ghostty/config"
  append_if_missing "$HOME/.hammerspoon/init.lua" "dofile(\"$DOTFILES/hammerspoon/init.lua\")"
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" ]] && continue
    append_if_missing "$HOME/.config/git/ignore" "$line"
  done < "$DOTFILES/git/gitignore_global"
  link "$DOTFILES/scripts/notify.sh"      "$HOME/.notify.sh"
  link "$DOTFILES/zsh/p10k.zsh"           "$HOME/.p10k.zsh"
  chmod +x "$DOTFILES/scripts/notify.sh"
  merge_settings_json "$DOTFILES/claude/settings.json"   "$HOME/.claude/settings.json"
  link "$DOTFILES/agents/AGENTS.md"       "$HOME/.claude/CLAUDE.md"
  merge_settings_json "$DOTFILES/codex/hooks.json"       "$HOME/.codex/hooks.json"
  link "$DOTFILES/agents/AGENTS.md"       "$HOME/.codex/AGENTS.md"
  link "$DOTFILES/agents/AGENTS.md"       "$HOME/AGENTS.md"
  merge_settings_json "$DOTFILES/gemini/settings.json"   "$HOME/.gemini/settings.json"
  link "$DOTFILES/agents/AGENTS.md"       "$HOME/.gemini/GEMINI.md"
  # config.toml has machine-specific paths (MCP servers, project trust levels) — skip on follower
fi

install_antigravity_hooks
install_tab_font
# Hide "Last login" above the restore picker.
[[ -e "$HOME/.hushlogin" ]] || { touch "$HOME/.hushlogin"; green "  created ~/.hushlogin"; }

# Write the resolved dotfiles path so tmux helpers can locate scripts at
# runtime regardless of where the repo was cloned.
mkdir -p "$HOME/.config/dotfiles"
printf '%s' "$DOTFILES" > "$HOME/.config/dotfiles/path"
green "  wrote dotfiles path → ~/.config/dotfiles/path"

# ── post-install ──────────────────────────────────────────────────────────────

echo
if [[ "$role" == leader ]]; then
  echo "Done. Symlinks are live — edits to your dotfiles go directly into the repo."
  echo
  echo "Workflow:"
  echo "  1. Edit any dotfile normally (e.g. ~/.zshrc, ~/.tmux.conf)"
  echo "  2. cd $DOTFILES && git add -p && git commit -m '...' && git push"
  echo "  3. On any other machine: git pull  (changes are live immediately)"
  echo
else
  echo "Done. To get future updates: git pull && ./install.sh"
  echo
fi
# ── tmux ──────────────────────────────────────────────────────────────────────

if tmux list-sessions >/dev/null 2>&1; then
  tmux source ~/.tmux.conf 2>&1 && green "  tmux config reloaded"
else
  yellow "  no active tmux session; reload manually: tmux source ~/.tmux.conf"
fi
echo

# ── BIGFOOT mic: keep play-through ("Thru") off ──────────────────────────────

echo "Installing bigfoot-thru LaunchAgent..."
bf_src="$DOTFILES/macos/bigfoot-thru/bigfoot-thru.swift"
bf_bin="$HOME/.local/bin/bigfoot-thru"
bf_plist="$HOME/Library/LaunchAgents/com.local.bigfoot-thru.plist"
bf_label="gui/$(id -u)/com.local.bigfoot-thru"
mkdir -p "$(dirname "$bf_bin")" "$(dirname "$bf_plist")" "$HOME/Library/Logs"
if [[ ! -x "$bf_bin" || "$bf_src" -nt "$bf_bin" ]]; then
  # CommandLineTools avoids the unaccepted Xcode license blocking swiftc.
  if DEVELOPER_DIR=/Library/Developer/CommandLineTools swiftc -O -o "$bf_bin" "$bf_src"; then
    green "  compiled $bf_bin"
  else
    yellow "  swiftc failed; skipped bigfoot-thru"
  fi
else
  green "  binary up to date: $bf_bin"
fi
if [[ -x "$bf_bin" ]]; then
  sed "s|__HOME__|$HOME|g" "$DOTFILES/macos/bigfoot-thru/com.local.bigfoot-thru.plist" > "$bf_plist"
  launchctl bootout "$bf_label" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$bf_plist"
  green "  loaded $bf_label (log: ~/Library/Logs/bigfoot-thru.log)"
fi
echo

echo "Installing agent-update LaunchAgent..."
au_plist="$HOME/Library/LaunchAgents/com.local.agent-update.plist"
au_label="gui/$(id -u)/com.local.agent-update"
au_new=$(sed -e "s|__HOME__|$HOME|g" -e "s|__DOTFILES__|$DOTFILES|g" \
  "$DOTFILES/macos/agent-update/com.local.agent-update.plist")
if [[ "$au_new" == "$(cat "$au_plist" 2>/dev/null)" ]] && launchctl print "$au_label" >/dev/null 2>&1; then
  green "  already loaded: $au_label"
else
  # Unloading stops a run in progress, maybe mid-upgrade or between quitting
  # a tab's CLI and resuming it. Wait for it to finish (up to 10 minutes).
  for _ in $(seq 120); do
    launchctl print "$au_label" 2>/dev/null | grep -q "state = running" || break
    sleep 5
  done
  printf '%s\n' "$au_new" > "$au_plist"
  launchctl bootout "$au_label" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$au_plist"
  green "  loaded $au_label (log: ~/Library/Logs/agent-update.log)"
fi
echo

# ── Hammerspoon permissions ───────────────────────────────────────────────────

# Hammerspoon writes its own Accessibility state when its config loads. The
# privacy database itself can't be read without Full Disk Access.
_hs_has_accessibility() {
  [[ "$(cat "$HOME/.local/state/dotfiles/hammerspoon-accessibility" 2>/dev/null)" == true ]]
}
if _hs_has_accessibility; then
  yellow "  Hammerspoon Accessibility already enabled — skipping System Settings."
else
  echo "Hammerspoon needs Accessibility + Notifications — opening System Settings..."
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
  yellow "  → Enable Hammerspoon under Accessibility, then Notifications."
  yellow "  → Then: Hammerspoon menu bar icon → Reload Config"
fi
echo

if [[ "$upgrade" == true ]]; then
  echo "Checking the upgraded installation..."
  bash "$DOTFILES/scripts/test-all.sh"
  # Automatic cleanup is off during the upgrade so it can't touch unrelated
  # packages. Once the check passes, remove the old versions of these.
  brew cleanup "${formulae[@]}" "${casks[@]}"
fi

# ── remaining manual steps ────────────────────────────────────────────────────

echo "One last step:"
echo "  • Start a new shell (or open Ghostty) to apply zsh changes."
echo
echo "After reboot, reopening Ghostty will auto-attach tmux and offer to reopen your last saved tabs."
