#!/bin/bash
if [[ "${1:-}" == --agent ]]; then
    if [[ "$2" == Codex && "$3" == stop ]]; then printf '{}'; fi
    [[ -n "${TMUX_PANE:-}" ]] || exit 0
    dir=$(cat "$HOME/.config/dotfiles/path" 2>/dev/null) || exit 0
    # Most tool completions need no state change.
    if [[ "$3" == resume && ( "$2" != Codex || "${DOTFILES_CODEX_PANE:-}" == "$TMUX_PANE" ) ]]; then
        case "$(tmux display-message -pt "$TMUX_PANE" '#{@agent_state}' 2>/dev/null)" in
            approval|question) ;;
            *) exit 0 ;;
        esac
    fi
    python3 "$dir/scripts/agent-tab.py" "$2" "$3" >/dev/null 2>&1
    exit 0
fi

# notify.sh TITLE MESSAGE [TMUX_TARGET]
# Sends a macOS notification via Hammerspoon (through the hammerspoon:// URL
# scheme — hs.ipc crashes HS 1.1.1 on macOS 26) and optionally sets
# @needs_attention for ordinary commands.
TITLE="${1:-Notification}"
MESSAGE="${2:-needs attention}"
TARGET="${3:-}"
STICKY_NOTIFY="${AGENT_TAB_ALERT:-0}"

# Normalize TARGET to session:window format for tmux switch-client
if [[ -n "$TARGET" ]] && command -v tmux >/dev/null 2>&1; then
    if [[ "$TARGET" == @* ]]; then
        _session=$(tmux list-windows -a -F '#{session_name}:#{window_id}' 2>/dev/null | grep ":${TARGET}$" | cut -d: -f1)
        [[ -n "$_session" ]] && TARGET="${_session}:${TARGET}"
    elif [[ "$TARGET" == %* ]]; then
        TARGET=$(tmux display-message -p -t "$TARGET" '#{session_name}:#{window_id}' 2>/dev/null || printf '%s' "$TARGET")
    fi
    _win_name=$(tmux display-message -p -t "$TARGET" '#{window_name}' 2>/dev/null || printf '')
    [[ -n "$_win_name" ]] && TITLE="$_win_name"
fi

# Agent hooks maintain their own state. TUI output is not user input.
if [[ -z "${AGENT_TAB_ALERT:-}" && -n "$TARGET" ]] && command -v tmux >/dev/null 2>&1; then
    tmux set-option -wq -t "$TARGET" @needs_attention 1 2>/dev/null
fi

# Base64-url-encode values so arbitrary title/message text round-trips safely
# through the URL query string. Hammerspoon URL-decodes params, then we
# base64-decode in Lua.
_b64() {
    printf '%s' "$1" | base64 | tr -d '\n' | sed 's|+|%2B|g; s|/|%2F|g; s|=|%3D|g'
}

url="hammerspoon://showNotify?title=$(_b64 "$TITLE")&message=$(_b64 "$MESSAGE")&target=$(_b64 "$TARGET")&sticky=$STICKY_NOTIFY"
# Fire-and-forget; -g keeps Hammerspoon from stealing focus.
( open -g "$url" >/dev/null 2>&1 & ) >/dev/null 2>&1
exit 0
