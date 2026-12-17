#!/bin/bash
RESURRECT_DIR="$HOME/.tmux/resurrect"

# shellcheck source=_tmux-save-common.sh
source "$(dirname "$0")/_tmux-save-common.sh"

# Use the mtime of the list file as the age — it's updated after every save run,
# even when resurrect deduplicates and deletes the new file.
if [[ -s "$RESURRECT_DIR/last-auto-list" ]]; then
  auto_age="$(_file_age_str "$RESURRECT_DIR/last-auto-list")"
  printf ' %s' "${auto_age% ago}"
fi
if [[ -s "$RESURRECT_DIR/last-manual-list" ]]; then
  manual_age="$(_file_age_str "$RESURRECT_DIR/last-manual-list")"
  printf '   %s' "${manual_age% ago}"
fi
