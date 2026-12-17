#!/bin/bash
# tmux-check.sh — single-pass diagnostic for common tmux/zsh debugging
# Run this before manually inspecting individual files.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/tabs"

ok()   { printf '  [ok]  %s\n' "$*"; }
warn() { printf '  [!!]  %s\n' "$*"; }
info() { printf '  [--]  %s\n' "$*"; }

echo "=== tmux-check ==="

# 1. tmux server running?
if tmux info &>/dev/null; then
  ok "tmux server running ($(tmux -V))"
else
  warn "tmux server NOT running"
fi

# 2. Saved tab state: newest file per tmux server, with agent tabs listed.
echo ""
echo "=== saved tabs ==="
if compgen -G "$STATE_DIR/tabs-*.json" >/dev/null; then
  python3 "$SCRIPT_DIR/tabs.py" list | cut -f1 | sed 's/^/  /'
  newest=$(ls -t "$STATE_DIR"/tabs-*.json | head -1)
  info "Newest file: $newest"
else
  warn "No saved tab state in $STATE_DIR"
fi

# 3. tmux session hooks (after-new-session, etc.)
echo ""
echo "=== tmux hooks ==="
tmux show-hooks -g 2>/dev/null | grep -v '^$' || info "No global hooks set"

# 4. Syntax-check all dotfiles shell scripts
echo ""
echo "=== shell syntax ==="
for f in "$SCRIPT_DIR"/*.sh "$HOME"/.zshrc "$HOME"/.zprofile; do
  [[ -f "$f" ]] || continue
  case "$f" in
    *.zshrc|*.zprofile|*/.zshrc|*/.zprofile)
      if zsh -n "$f" 2>/dev/null; then
        ok "$(basename "$f")"
      else
        warn "$(basename "$f") — syntax error:"
        zsh -n "$f" 2>&1 | sed 's/^/    /'
      fi
      ;;
    *)
      if bash -n "$f" 2>/dev/null && zsh -n "$f" 2>/dev/null; then
        ok "$(basename "$f")"
      else
        warn "$(basename "$f") — syntax error:"
        bash -n "$f" 2>&1 | sed 's/^/    /'
      fi
      ;;
  esac
done

# 5. p10k.zsh symlink
echo ""
echo "=== p10k symlink ==="
p10k_target=$(readlink "$HOME/.p10k.zsh" 2>/dev/null || echo "not a symlink")
if [[ "$p10k_target" == *dotfiles* ]]; then
  ok "~/.p10k.zsh -> $p10k_target"
else
  warn "~/.p10k.zsh not linked to dotfiles: $p10k_target"
fi

echo ""
echo "Done."
