#!/bin/bash
set -euo pipefail

action="${1:-}"
window_id="${2:-}"

# Fire a Hammerspoon URL event. Fire-and-forget; never blocks.
hs_url() {
  ( open -g "hammerspoon://$1" >/dev/null 2>&1 & ) >/dev/null 2>&1
}

case "$action" in
  select|focus)
    [[ -n "$window_id" ]] || exit 0
    # A background Ghostty window can still have a selected tab.
    case "$(tmux list-clients -F '#{window_id} #{client_flags}' -f '#{&&:#{m:*focused*,#{client_flags}},#{!=:#{client_control_mode},1}}')" in
      *"$window_id "*) ;;
      *) exit 0 ;;
    esac
    case "$(tmux show-options -wqv -t "$window_id" @agent_state 2>/dev/null || true)" in
      done|error) tmux set -wq -t "$window_id" @agent_state idle 2>/dev/null || true ;;
    esac
    tmux set -wuq -t "$window_id" @needs_attention 2>/dev/null || true
    hs_url "dismissNotify?winKey=${window_id}&force=1"
    ;;
  bell)
    [[ -n "$window_id" ]] && tmux set -wq -t "$window_id" @needs_attention 1 2>/dev/null || true
    ;;
  close)
    [[ -n "$window_id" ]] && hs_url "dismissNotify?winKey=${window_id}&force=1"
    ;;
esac
