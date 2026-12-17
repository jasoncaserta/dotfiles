#!/bin/bash
# Move a tab to where it was dropped on the tab bar (tmux.conf MouseDragEnd1Status).
# Swapping it past each tab in between shifts them over, like a browser.
# Usage: tmux-move-tab.sh SESSION FROM_INDEX TO_INDEX|end
set -euo pipefail
session="$1" from="$2" to="$3"
[[ "$to" == end ]] && to=$(tmux list-windows -t "=$session" -F '#{window_index}' | tail -1)
[[ "$from" =~ ^[0-9]+$ && "$to" =~ ^[0-9]+$ && "$from" != "$to" ]] || exit 0  # Not dropped on another tab.
indexes=($(tmux list-windows -t "=$session" -F '#{window_index}'))
[[ "$from" -gt "$to" ]] && indexes=($(printf '%s\n' "${indexes[@]}" | sort -rn))
moving=0
for i in "${indexes[@]}"; do
  if (( moving )); then
    tmux swap-window -d -s "=$session:$prev" -t "=$session:$i"
    [[ "$i" == "$to" ]] && break
  fi
  [[ "$i" == "$from" ]] && moving=1
  prev=$i
done
tmux select-window -t "=$session:$to"
python3 "$(dirname "$0")/tabs.py" save
