#!/bin/bash
# Drag and drop tabs (tmux.conf MouseDrag1Status and MouseDragEnd1*).
#   mark: while dragging, @tab_drop is the index of the tab the dragged tab will
#         follow, so the gap after that tab shows a bar (0: before the first).
#   drop: on release, move the tab there.
# Since tmux 3.8 a drag reports the dragged tab, not the one under the pointer,
# so find that tab from the pointer's column and each tab's drawn width. When
# the tabs don't fit, tmux scrolls them and the columns can't be mapped: show
# no bar, and a drop on a tab goes where tmux says (FALLBACK, its index).
# Usage: tmux-drag-tab.sh mark|drop SESSION CLIENT MOUSE_X [FALLBACK]
set -euo pipefail
mode="$1" session="$2" client="$3" x="$4" fallback="${5:-}"
[[ "$x" =~ ^[0-9]+$ ]] || x=''

# Prints the gap the dragged tab lands in, "" if it stays put, or "overflow".
landing() {
  local target='' last='' active='' start=0 index width sep is_active avail
  while read -r index width sep is_active; do
    (( is_active )) && active=$index
    if [[ -z "$target" ]] && (( x < start + width + sep )); then target=$index; fi
    start=$(( start + width + sep ))
    last=$index
  done < <(tmux list-windows -t "=$session" -F \
    '#{window_index} #{w:#{?window_active,#{E:window-status-current-format},#{E:window-status-format}}} #{w:#{window-status-separator}} #{window_active}')
  # The bar's width less status-left and status-right, each capped at its length.
  local cw lw ll rw rl
  read -r cw lw ll rw rl < <(tmux display -p -c "$client" \
    '#{client_width} #{w:#{E:status-left}} #{status-left-length} #{w:#{E:status-right}} #{status-right-length}')
  avail=$(( cw - (lw < ll ? lw : ll) - (rw < rl ? rw : rl) ))
  (( start <= avail )) || { echo overflow; return; }
  [[ -n "$target" ]] || target=$last  # Past the last tab: move it to the end.
  # Dropped on a tab left of it, it goes before that tab; right of it, after.
  if (( target < active )); then echo $(( target - 1 ))
  elif (( target > active )); then echo "$target"
  fi  # On itself: it stays put.
}

gap=''
[[ -n "$x" ]] && gap=$(landing)
if [[ "$mode" == mark ]]; then
  [[ "$gap" == overflow ]] && gap=''
  # A drag event can finish after the drop. Mark only while the drag lasts.
  tmux if -F '#{@tab_dragging}' "set -g @tab_drop '$gap' ; refresh-client -S -t '$client'"
  exit 0
fi

# drop: end the drag first, so a mark still running can't redraw the bar.
tmux set -gu @tab_dragging \; set -gu @tab_drop \; refresh-client -S -t "$client"
active=$(tmux display -p -t "=$session:" '#{active_window_index}')
if [[ "$gap" == overflow ]]; then to=$fallback
elif [[ -n "$gap" ]]; then
  if (( gap < active )); then to=$(( gap + 1 )); else to=$gap; fi
else exit 0
fi
# Nowhere to go (tabs that don't fit, dropped below the bar): end quietly, as
# tmux prints a failing run-shell into the pane.
[[ -n "$to" ]] || exit 0
exec "$(dirname "$0")/tmux-move-tab.sh" "$session" "$active" "$to"
