#!/bin/bash
# Mark where a dragged tab will land (tmux.conf MouseDrag1Status): @tab_drop
# is the index of the tab it will follow, so the gap after that tab shows a
# bar (0: before the first tab). Since tmux 3.8 a drag reports the dragged tab,
# not the one under the pointer, so find that tab from the pointer's column
# and each tab's drawn width.
# Usage: tmux-drag-tab.sh SESSION CLIENT MOUSE_X
set -euo pipefail
session="$1" client="$2" x="$3"
[[ "$x" =~ ^[0-9]+$ ]] || exit 0
target='' last='' active='' start=0
while read -r index width sep is_active; do
  (( is_active )) && active=$index
  if [[ -z "$target" ]] && (( x < start + width + sep )); then target=$index; fi
  start=$(( start + width + sep ))
  last=$index
done < <(tmux list-windows -t "=$session" -F \
  '#{window_index} #{w:#{?window_active,#{E:window-status-current-format},#{E:window-status-format}}} #{w:#{window-status-separator}} #{window_active}')
[[ -n "$target" ]] || target=$last  # Past the last tab: move it to the end.
# Dropped on a tab left of it, it goes before that tab; right of it, after.
if (( target < active )); then gap=$(( target - 1 ))
elif (( target > active )); then gap=$target
else gap=''  # On itself: it stays put.
fi
# A drag event can finish after the drop. Mark only while the drag lasts.
tmux if -F '#{@tab_dragging}' "set -g @tab_drop '$gap' ; refresh-client -S -t '$client'"
