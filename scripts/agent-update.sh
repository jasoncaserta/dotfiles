#!/bin/bash
# Keep the installed LaunchAgent and the manual --now command working.
exec python3 -B "$(dirname "$0")/agent-update.py" "$@"
