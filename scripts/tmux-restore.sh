#!/bin/bash
set -euo pipefail

restore_file="${1:-$HOME/.tmux/resurrect/last}"
restore_dir="$HOME/.tmux/resurrect"
plugin_restore="$HOME/.tmux/plugins/tmux-resurrect/scripts/restore.sh"
tmp_restore_dir=''
tmp_file=''
snapshot_name=''
pane_archive=''
original_resurrect_dir=''
bootstrapped_session=''
_was_running=0
queued_agent_enter_targets=''

# shellcheck source=_tmux-save-common.sh
source "$(dirname "$0")/_tmux-save-common.sh"

_restore_agent_command() {
  local agent="$1" id="${2:-}" flag
  case "$agent" in
    codex) flag=resume ;;
    claude) flag=--resume ;;
    agy|gemini) flag=--conversation ;;
    *) return 1 ;;
  esac
  # Construct only known commands, never execute raw snapshot text.
  if [[ "$id" =~ ^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$ ]]; then
    printf 'DOTFILES_RESTORE=resume %s %s %s\n' "$agent" "$flag" "$id"
  else
    printf 'DOTFILES_RESTORE=1 %s\n' "$agent"
  fi
}

_pane_size() {
  local pane_target="$1"
  tmux display-message -p -t "$pane_target" '#{pane_width}x#{pane_height}' 2>/dev/null || printf ''
}

_wait_for_shell_and_stable_size() {
  local pane_target="$1"
  local max_wait_ticks="${2:-120}"
  local waited=0 pane_cmd='' size='' stable_size='' stable_count=0

  # Poll every 100 ms and require 4 consecutive identical size samples before
  # launching the agent. This effectively waits for ~400 ms of stable geometry so
  # we don't start the TUI while tmux is still resizing the restored pane.
  while (( waited < max_wait_ticks )); do
    pane_cmd="$(tmux display-message -p -t "$pane_target" '#{pane_current_command}' 2>/dev/null || printf '')"
    case "$pane_cmd" in
      zsh|bash|sh|'')
        size="$(_pane_size "$pane_target")"
        if [[ -n "$size" && "$size" == "$stable_size" ]]; then
          stable_count=$(( stable_count + 1 ))
        else
          stable_size="$size"
          stable_count=1
        fi
        if (( stable_count >= 4 )); then
          return 0
        fi
        ;;
      codex*|claude*|gemini*|agy*|python*|Python)
        return 1
        ;;
      *)
        stable_size=''
        stable_count=0
        ;;
    esac
    sleep 0.1
    waited=$(( waited + 1 ))
  done
  return 1
}

_queue_agent_enter_target() {
  local pane_target="$1"
  [[ -n "$pane_target" ]] || return 0
  if [[ -z "$queued_agent_enter_targets" ]]; then
    queued_agent_enter_targets="$pane_target"
  else
    queued_agent_enter_targets+=$'\n'"$pane_target"
  fi
}

_run_queued_agent_enters() {
  local queued_targets="$queued_agent_enter_targets"

  [[ -n "$queued_targets" ]] || return 0
  queued_agent_enter_targets=''

  (
    local original_pane='' pane_target='' has_clients=0 target_client='' waited=0

    while (( waited < 150 )); do
      target_client="$(tmux list-clients -F '#{client_tty}' 2>/dev/null | head -1 || true)"
      [[ -n "$target_client" ]] && break
      sleep 0.1
      waited=$(( waited + 1 ))
    done

    if [[ -n "$target_client" ]]; then
      has_clients=1
      original_pane="$(tmux display-message -c "$target_client" -p '#{session_name}:#{window_index}.#{pane_index}' 2>/dev/null || printf '')"
    fi

    while IFS= read -r pane_target; do
      [[ -n "$pane_target" ]] || continue
      if (( has_clients )); then
        tmux switch-client -c "$target_client" -t "${pane_target%.*}" 2>/dev/null || true
        tmux select-window -t "${pane_target%.*}" 2>/dev/null || true
        tmux select-pane -t "$pane_target" 2>/dev/null || true
        tmux refresh-client -S 2>/dev/null || true
        sleep 0.2
      fi
      tmux send-keys -t "$pane_target" Enter 2>/dev/null || true
      sleep 0.1
    done <<< "$queued_targets"

    if (( has_clients )) && [[ -n "$original_pane" ]]; then
      tmux switch-client -c "$target_client" -t "${original_pane%.*}" 2>/dev/null || true
      tmux select-window -t "${original_pane%.*}" 2>/dev/null || true
      tmux select-pane -t "$original_pane" 2>/dev/null || true
      tmux refresh-client -S 2>/dev/null || true
    fi
  ) & disown
}

if [[ -z "${TMUX:-}" ]]; then
  # Build a valid TMUX env using any available session so tmux set-option works.
  _any_sess="$(tmux list-sessions -F '#{session_name}' 2>/dev/null | head -1 || true)"
  if [[ -z "$_any_sess" ]]; then
    bootstrapped_session="_restore_bootstrap_$$"
    tmux new-session -d -s "$bootstrapped_session"
    _any_sess="$bootstrapped_session"
  fi
  if [[ -n "$_any_sess" ]]; then
    _sock="$(tmux display-message -t "$_any_sess" -p -F "#{socket_path}" 2>/dev/null || printf '')"
    _sid="$(tmux display-message -t "$_any_sess" -p -F "#{session_id}" 2>/dev/null | tr -d '$')"
    [[ -n "$_sock" ]] && export TMUX="${_sock},0,${_sid:-0}"
  fi
fi

cleanup() {
  local status=$?

  if [[ -n "$original_resurrect_dir" ]]; then
    tmux set-option -gq @resurrect-dir "$original_resurrect_dir" >/dev/null 2>&1 || true
  else
    tmux set-option -guq @resurrect-dir >/dev/null 2>&1 || true
  fi

  if [[ -n "$tmp_restore_dir" && -d "$tmp_restore_dir" ]]; then
    rm -rf "$tmp_restore_dir"
  fi

  if [[ -n "$bootstrapped_session" ]]; then
    tmux kill-session -t "$bootstrapped_session" >/dev/null 2>&1 || true
  fi

  exit "$status"
}
trap cleanup EXIT

if [[ -f "$restore_file" ]]; then
  if [[ -L "$restore_file" ]]; then
    snapshot_name="$(readlink "$restore_file" 2>/dev/null || printf '')"
  else
    snapshot_name="${restore_file##*/}"
  fi
  [[ -n "$snapshot_name" ]] || snapshot_name="${restore_file##*/}"

  tmp_restore_dir="$(mktemp -d)"
  tmp_file="$tmp_restore_dir/last"
  # Give resurrect only the layout for agent panes. The launch plan below
  # handles both fresh and existing panes, once their shells are ready.
  : > "$tmp_restore_dir/agents"
  awk -v plan="$tmp_restore_dir/agents" '
    BEGIN { FS = "\t"; OFS = "\t" }
    /^pane\t/ && seen[$1,$2,$3,$6]++ { next }
    /^window\t/ && seen[$1,$2,$3]++ { next }
    /^pane\t/ {
      split(substr($11, 2), cmd, " ")
      cli = $10
      if (cli == "codex-aarch64-a") cli = "codex"
      if (cli !~ /^(claude|codex|gemini|agy)$/) cli = cmd[1]
      if ($7 == "✳ Claude Code" || $11 ~ /claude-preserve-scrollback\.py/) cli = "claude"
      if (cli ~ /^(claude|codex|gemini|agy)$/) {
        if (cli == "gemini" && cmd[1] == "agy") cli = "agy"
        id = ""
        if (cmd[1] == cli && ((cli == "claude" && cmd[2] == "--resume") ||
            (cli == "codex" && cmd[2] == "resume") ||
            (cli == "agy" && cmd[2] == "--conversation"))) id = cmd[3]
        print $2 ":" $3 "." $6, cli, id > plan
        $11 = ":"
      }
      print
      next
    }
    /^state\t/ {
      if ($2 != "" && $2 != ":" && $3 != "" && $3 != ":") {
        print
      }
      next
    }
    { print }
  ' "$restore_file" > "$tmp_file"

  pane_archive="$(_snapshot_pane_archive_path "$restore_dir/$snapshot_name")"
  if [[ -f "$pane_archive" ]]; then
    ln -sf "$pane_archive" "$tmp_restore_dir/pane_contents.tar.gz"
  elif [[ -f "$restore_dir/pane_contents.tar.gz" ]]; then
    ln -sf "$restore_dir/pane_contents.tar.gz" "$tmp_restore_dir/pane_contents.tar.gz"
  fi

  original_resurrect_dir="$(tmux show-option -gqv @resurrect-dir 2>/dev/null || printf '')"
  tmux set-option -gq @resurrect-dir "$tmp_restore_dir" 2>/dev/null || true
fi

# Track whether the session was already running before restore.
tmux has-session -t main 2>/dev/null && _was_running=1 || true

if [[ "$_was_running" -eq 1 && -n "$snapshot_name" ]]; then
  _last_restored="$(tmux show-option -gqv @dotfiles-last-restored-snapshot 2>/dev/null || printf '')"
  if [[ "$_last_restored" == "$snapshot_name" ]]; then
    tmux set -g @save-flash "✓ tmux snapshot already active" 2>/dev/null || true
    ( sleep 5; tmux set -g @save-flash "" 2>/dev/null ) & disown
    exit 0
  fi
fi

# If the session is already up, kill any agent child processes so their pane
# shells become free to receive the restore command we'll send after resurrect.
# We intentionally leave the window/pane alive so resurrect sees >1 pane and
# doesn't enter "restore from scratch" mode (which would also overwrite the
# zsh window).
if [[ "$_was_running" -eq 1 && -n "$tmp_file" && -f "$tmp_file" ]]; then
  while IFS=$'\t' read -r _pane_target _agent _id; do
    _current="$(tmux display-message -p -t "$_pane_target" '#{pane_current_command}:#{@agent_session}' 2>/dev/null || true)"
    [[ -n "$_id" && "${_current#*:}" == "$_id" ]] && continue
    case "${_current%%:*}" in
      claude|codex|codex-aarch64-a|agy|gemini) ;;
      *) continue ;;
    esac
    _pane_pid="$(tmux display-message -p -t "$_pane_target" '#{pane_pid}' 2>/dev/null || true)"
    [[ -n "$_pane_pid" ]] && pkill -P "$_pane_pid" 2>/dev/null || true
  done < "$tmp_restore_dir/agents"
fi

_run_tmux_script_quiet "$plugin_restore" "$@" \
  2> >(
    while IFS= read -r line; do
      if [[ "$line" == "no current client" || "$line" == "can't find session: 0" || "$line" == *"open terminal failed"* ]]; then
        continue
      fi
      printf '%s\n' "$line" >&2
    done
  )

tmux set -g @save-flash "✓ tmux snapshot restored" 2>/dev/null || true
( sleep 5; tmux set -g @save-flash "" 2>/dev/null ) & disown
[[ -n "$snapshot_name" ]] && tmux set-option -gq @dotfiles-last-restored-snapshot "$snapshot_name" 2>/dev/null || true

# Mark restored windows so zsh rename hooks preserve their restored custom
# names before DOTFILES_RESTORE-prefixed agent commands are sent.
if [[ -n "$tmp_file" && -f "$tmp_file" ]]; then
  while IFS=$'\t' read -r _lt _sess _win _wname _rest; do
    tmux set-window-option -q -t "${_sess}:${_win}" @dotfiles_restore_keep_name 1 2>/dev/null || true
  done < <(awk 'BEGIN { FS="\t" } /^window\t/ { print $1 "\t" $2 "\t" $3 "\t" $4 }' "$tmp_file")
  unset _lt _sess _win _wname _rest

  # The drawer can restore before a client attaches. In that case resurrect's
  # switch-client cannot select the saved window, so select it on main directly.
  saved_window=$(awk -F '\t' '$1 == "window" && $2 == "main" && $5 == 1 { print $3; exit }' "$tmp_file")
  if [[ "$saved_window" =~ ^[0-9]+$ ]]; then
    tmux select-window -t "main:$saved_window" 2>/dev/null || true
  fi
fi

if [[ -n "$tmp_restore_dir" ]]; then
  while IFS=$'\t' read -r _pane_target _agent _id; do
    _restore_cmd="$(_restore_agent_command "$_agent" "$_id")"
    tmux set-option -pt "$_pane_target" scroll-on-clear on 2>/dev/null || true
    if [[ "$_agent" != codex ]]; then
      tmux set-option -pt "$_pane_target" alternate-screen off 2>/dev/null || true
    fi
    _wait_for_shell_and_stable_size "$_pane_target" 160 || continue
    tmux send-keys -t "$_pane_target" C-c 2>/dev/null || continue
    tmux send-keys -t "$_pane_target" -l "$_restore_cmd" 2>/dev/null || continue
    if [[ "$_agent" == codex ]]; then
      tmux send-keys -t "$_pane_target" Enter
    else
      _queue_agent_enter_target "$_pane_target"
    fi
  done < "$tmp_restore_dir/agents"
  _run_queued_agent_enters
fi
