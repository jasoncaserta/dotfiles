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
# Homebrew installs of the CLIs, and the CLI each holds. Only the installed
# ones are upgraded.
CASKS=(claude-code@latest claude-code codex)
cli_of() { case "$1" in claude-code*) echo claude ;; *) echo "$1" ;; esac; }

log() { echo "$(date '+%F %T') $*"; }

# A CLI with a working tab is held back: an upgrade deletes or replaces files
# its running version still loads. It's tried again on the next run.
working() {
  command -v tmux >/dev/null 2>&1 && tmux has-session 2>/dev/null &&
    python3 "$DOTFILES/scripts/tabs.py" busy "$1"
}

mkdir -p "$STATE"
# One run at a time: a manual --now and the LaunchAgent can overlap.
LOCK="$STATE/agent-update.lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  pid=$(cat "$LOCK/pid" 2>/dev/null)
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then exit 0; fi
  rm -rf "$LOCK" && mkdir "$LOCK" || exit 1  # Left by a run that was killed.
fi
echo $$ > "$LOCK/pid"
trap 'rm -rf "$LOCK"' EXIT
now=$(date +%s)
last=$(cat "$STAMP" 2>/dev/null || echo 0)
[[ "$last" =~ ^[0-9]+$ ]] || last=0

if [[ "${1:-}" == --now ]] || (( now - last >= EVERY )); then
  held=0
  casks=()
  for c in "${CASKS[@]}"; do
    brew list --cask "$c" >/dev/null 2>&1 && casks+=("$c")
  done
  if (( ${#casks[@]} )); then
    # Upgrade only these, and skip Homebrew's own cleanup, which can remove
    # old versions of unrelated packages. A cask upgrade removes its old version.
    export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1
    brew update --quiet >/dev/null 2>&1 || log "brew update failed"
    upgrade=()
    for c in $(brew outdated --cask --quiet "${casks[@]}" 2>/dev/null); do
      if working "$(cli_of "$c")"; then
        held=1
      else
        upgrade+=("$c")
      fi
    done
    if (( ${#upgrade[@]} )); then
      log "upgrading: ${upgrade[*]}"
      brew upgrade --cask "${upgrade[@]}" || log "brew upgrade failed"
    fi
  fi
  # Antigravity's CLI updates itself in place.
  if command -v agy >/dev/null 2>&1; then
    if working agy; then
      held=1
    else
      before=$(agy --version 2>/dev/null)
      agy update >/dev/null 2>&1 || log "agy update failed"
      after=$(agy --version 2>/dev/null)
      [[ "$before" == "$after" ]] || log "agy: $before -> $after"
    fi
  fi
  # Check again next run while an upgrade waits on a working tab.
  (( held )) || echo "$now" > "$STAMP"
fi

# macOS keys privacy permissions for a command-line program to its file path,
# and Homebrew puts each claude version in its own folder: every update showed
# up as a new app under Privacy & Security and asked again. Run a copy at a
# fixed path (first on PATH, zsh/zshrc) so its permissions carry over.
STABLE="$HOME/.local/share/dotfiles/bin"
src=$(brew --prefix 2>/dev/null)/bin/claude
if [[ -L "$src" ]]; then
  src=$(readlink -f "$src")
  if [[ "$(cat "$STABLE/.claude-source" 2>/dev/null)" != "$src" || ! -x "$STABLE/claude" ]]; then
    mkdir -p "$STABLE"
    # A new file, renamed into place: running tabs keep the old one, and
    # tabs.py refresh sees the change.
    if cp "$src" "$STABLE/.claude.new" && mv -f "$STABLE/.claude.new" "$STABLE/claude"; then
      echo "$src" > "$STABLE/.claude-source"
      log "claude: now runs from $STABLE/claude (${src%/claude})"
    fi
  fi
fi

if command -v tmux >/dev/null 2>&1 && tmux has-session 2>/dev/null; then
  python3 "$DOTFILES/scripts/tabs.py" refresh | while IFS= read -r line; do log "$line"; done
fi
