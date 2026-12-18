#!/bin/bash
# Keep the agent CLIs current, then move idle tabs onto the new versions.
#
# The com.local.agent-update LaunchAgent runs this every 10 minutes. It checks
# for new versions at most once an hour (--now checks right away), and on every
# run resumes idle tabs whose CLI was replaced (tabs.py refresh), so a tab that
# was busy at upgrade time moves over once it's idle.
#
# Log: ~/Library/Logs/agent-update.log
set -uo pipefail

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles"
STAMP="$STATE/agent-update.last"
EVERY=3600
# Homebrew installs of the CLIs. Only the installed ones are upgraded.
CASKS=(claude-code@latest claude-code codex)

log() { echo "$(date '+%F %T') $*"; }

mkdir -p "$STATE"
now=$(date +%s)
last=$(cat "$STAMP" 2>/dev/null || echo 0)
[[ "$last" =~ ^[0-9]+$ ]] || last=0

if [[ "${1:-}" == --now ]] || (( now - last >= EVERY )); then
  echo "$now" > "$STAMP"
  casks=()
  for c in "${CASKS[@]}"; do
    brew list --cask "$c" >/dev/null 2>&1 && casks+=("$c")
  done
  if (( ${#casks[@]} )); then
    # Upgrade only these. A cask upgrade removes the old version itself.
    export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1
    brew update --quiet >/dev/null 2>&1 || log "brew update failed"
    outdated=$(brew outdated --cask --quiet "${casks[@]}" 2>/dev/null)
    if [[ -n "$outdated" ]]; then
      log "upgrading: $(echo $outdated)"
      # shellcheck disable=SC2086
      brew upgrade --cask $outdated || log "brew upgrade failed"
    fi
  fi
  # Antigravity's CLI updates itself in place.
  if command -v agy >/dev/null 2>&1; then
    before=$(agy --version 2>/dev/null)
    agy update >/dev/null 2>&1 || log "agy update failed"
    after=$(agy --version 2>/dev/null)
    [[ "$before" == "$after" ]] || log "agy: $before -> $after"
  fi
fi

if command -v tmux >/dev/null 2>&1 && tmux has-session 2>/dev/null; then
  python3 "$DOTFILES/scripts/tabs.py" refresh | while IFS= read -r line; do log "$line"; done
fi
