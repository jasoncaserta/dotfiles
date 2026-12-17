#!/bin/bash
# Regression tests for tab save/restore (scripts/tabs.py).
#
# Runs isolated tmux servers with fake claude/codex/agy commands that only log
# what they were asked to resume. Saved state lives in a temp folder, so real
# tabs, conversations and usage are never touched. Run: bash scripts/test-tabs.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
SOCK="tabs-test-$$"
FAILED=0
U1=11111111-1111-4111-8111-111111111111
U2=22222222-2222-4222-8222-222222222222
U3=33333333-3333-4333-8333-333333333333

export XDG_STATE_HOME="$TMP/state" FAKE_BIN="$TMP/bin" FAKE_AGENT_LOG="$TMP/agents.log"
export ZDOTDIR="$TMP/zdot"
mkdir -p "$FAKE_BIN" "$ZDOTDIR" "$TMP/shell"

# Fake CLIs: log the call, then stay running like a TUI.
for cli in claude codex agy; do
  printf '#!/bin/bash\nprintf "%%s %%s\\n" "$(basename "$0")" "$*" >> "$FAKE_AGENT_LOG"\nexec sleep 600\n' \
    > "$FAKE_BIN/$cli"
  chmod +x "$FAKE_BIN/$cli"
done
# Load the real shell config, then put the fakes first on PATH.
for f in .zshenv .zprofile; do
  printf '[[ -f "$HOME/%s" ]] && source "$HOME/%s"\n' "$f" "$f" > "$ZDOTDIR/$f"
done
printf 'source "$HOME/.zshrc"\npath=("$FAKE_BIN" $path)\n' > "$ZDOTDIR/.zshrc"

t() { tmux -L "$SOCK" "$@"; }
tabs() { TMUX="$(t display -p '#{socket_path}'),0,0" python3 "$REPO/scripts/tabs.py" "$@"; }
check() {
  if eval "$2"; then printf '  [ok]  %s\n' "$1"; else printf '  [!!]  %s\n' "$1"; FAILED=1; fi
}
wait_for() {  # wait_for SECONDS CONDITION
  local i
  for (( i = 0; i < $1 * 10; i++ )); do eval "$2" && return 0; sleep 0.1; done
  return 1
}
start_server() {
  t -f "$REPO/tmux/tmux.conf" new-session -d -s main -x 200 -y 50 -c "$TMP/shell"
  t set-environment -g DOTFILES_DIR "$REPO"
  wait_for 10 '[[ "$(t display -p -t main "#{pane_current_command}")" == zsh ]]'
}
sessions() { t list-panes -s -t main -F '#{@agent_session}' | grep -v '^$' | sort | tr '\n' ' '; }
window_of() { t list-panes -s -t main -F '#{window_id} #{@agent_session}' | awk -v s="$1" '$2 == s { print $1 }'; }
state_file() { ls "$XDG_STATE_HOME"/dotfiles/tabs/tabs-*.json 2>/dev/null | head -1; }
saved_sessions() {
  python3 -c 'import json,sys; print(" ".join(sorted(t["session"] for t in json.load(open(sys.argv[1]))["tabs"] if t.get("session"))))' "$1"
}
cleanup() { t kill-server 2>/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT
ALL="$U1 $U2 $U3"

echo "=== save ==="
start_server
for spec in "claude --resume $U1" "codex resume $U2" "agy --conversation $U3"; do
  w=$(t new-window -d -P -F '#{window_id}' -t main: -c "$TMP/shell")
  t send-keys -t "$w" "$spec" Enter
done
wait_for 15 '[[ "$(sessions)" == "$ALL " ]]'
t select-window -t "$(window_of "$U2")"
check "each tab records its conversation ID" '[[ "$(sessions)" == "$ALL " ]]'
wait_for 10 '[[ -n "$(state_file)" && "$(saved_sessions "$(state_file)")" == "$ALL" ]]'
check "state file saves all three conversations" '[[ "$(saved_sessions "$(state_file)")" == "$ALL" ]]'
FILE="$(state_file)"
sleep 2  # Let the save for the select-window settle.
cp "$FILE" "$TMP/saved.json"

echo "=== shutdown ==="
t kill-server
sleep 2
check "killing the server keeps the saved state complete" '[[ "$(saved_sessions "$FILE")" == "$ALL" ]]'

echo "=== fresh restore ==="
: > "$FAKE_AGENT_LOG"
start_server
tabs restore --fresh "$TMP/saved.json"
wait_for 15 '[[ "$(sessions)" == "$ALL " ]]'
check "all conversations reopen" '[[ "$(sessions)" == "$ALL " ]]'
check "each CLI gets its resume command" \
  'grep -q -- "--resume $U1" "$FAKE_AGENT_LOG" && grep -q -- "resume $U2" "$FAKE_AGENT_LOG" && grep -q -- "--conversation $U3" "$FAKE_AGENT_LOG"'
check "empty startup shell is replaced, shell tab restored" '[[ "$(t list-windows -t main | wc -l | tr -d " ")" == 4 ]]'
check "previously selected tab is selected" '[[ "$(t display -p -t main "#{window_id}")" == "$(window_of "$U2")" ]]'

echo "=== merge restore ==="
tabs restore "$TMP/saved.json"
sleep 1
check "open conversations are not duplicated" '[[ "$(t list-windows -t main | wc -l | tr -d " ")" == 4 ]]'

echo "=== reopen order ==="
sleep 2  # Let the restore's own saves land first.
# Close against tab-bar order, so a save that lists tabs in bar order fails.
t kill-window -t "$(window_of "$U2")"
sleep 0.3
t kill-window -t "$(window_of "$U1")"
sleep 0.7
tabs reopen
wait_for 10 '[[ -n "$(window_of "$U1")" ]]'
check "Cmd+Shift+T reopens the last closed tab first" '[[ -n "$(window_of "$U1")" && -z "$(window_of "$U2")" ]]'
tabs reopen
wait_for 10 '[[ -n "$(window_of "$U2")" ]]'
check "then the one closed before it" '[[ -n "$(window_of "$U2")" ]]'

echo "=== merge restore keeps your last shell ==="
t kill-server
sleep 1
start_server
t send-keys -t main 'echo unfinished'
sleep 0.5
first=$(t display -p -t main '#{window_id}')
tabs restore "$TMP/saved.json"
wait_for 15 '[[ "$(sessions)" == "$ALL " ]]'
check "conversations are added" '[[ "$(sessions)" == "$ALL " ]]'
check "the existing shell and its unfinished input survive" \
  't capture-pane -p -t "$first" 2>/dev/null | grep -q "echo unfinished"'

echo
if (( FAILED )); then echo "FAILED"; exit 1; fi
echo "All tab tests passed."
