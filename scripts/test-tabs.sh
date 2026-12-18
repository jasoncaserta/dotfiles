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
U4=44444444-4444-4444-8444-444444444444

export XDG_STATE_HOME="$TMP/state" FAKE_BIN="$TMP/bin" FAKE_AGENT_LOG="$TMP/agents.log" FAKE_OPEN_LOG="$TMP/open.log"
export ZDOTDIR="$TMP/zdot"
# Own socket folder, and forget the real server: any tmux call that loses track
# of the test server must find nothing, never your real tabs.
TMUX_TMPDIR="$(mktemp -d /tmp/tabs-test.XXXX)"
export TMUX_TMPDIR
# A test launched from a restored agent inherits that agent's restore flag.
unset TMUX TMUX_PANE DOTFILES_AGENT_PANE DOTFILES_RESTORE CLAUDE_JOB_DIR
mkdir -p "$FAKE_BIN" "$ZDOTDIR" "$TMP/shell"

# Fake CLIs: log the call, then stay running like a TUI.
mkdir -p "$FAKE_BIN/jobs"
# Give the foreground job its CLI's name. For the refresh test it prompts
# on the first Ctrl+C and exits only on the second, like the real programs.
DEVELOPER_DIR=/Library/Developer/CommandLineTools cc -x c -o "$FAKE_BIN/jobs/sleep" - <<'C' || exit 1
#include <unistd.h>
#include <signal.h>
#include <stdlib.h>
void arm(int sig) {
    signal(SIGINT, SIG_DFL);
    const char msg[] = "Press Ctrl+C again to exit\n";
    write(1, msg, sizeof msg - 1);
}
int main(void) {
    if (getenv("FAKE_PROMPT")) signal(SIGINT, arm);
    for (;;) pause();
}
C
for cli in claude codex agy; do
  cp "$FAKE_BIN/jobs/sleep" "$FAKE_BIN/jobs/$cli"
  # FAKE_PROMPT, if set, is drawn as the CLI's input box.
  printf '#!/bin/bash\nprintf "%%s %%s\\n" "$(basename "$0")" "$*" >> "$FAKE_AGENT_LOG"\nprintf "%%s restore=%%s\\n" "$*" "${DOTFILES_RESTORE:-}" >> "$FAKE_AGENT_LOG.env"\n[[ -n "${FAKE_PROMPT:-}" ]] && printf "─────────\\n%%s\\n─────────\\n" "$FAKE_PROMPT"\nexec "$FAKE_BIN/jobs/$(basename "$0")" 600\n' \
    > "$FAKE_BIN/$cli"
  chmod +x "$FAKE_BIN/$cli"
done
# No desktop notifications: notify.sh reaches Hammerspoon through `open`.
printf '#!/bin/sh\necho "$*" >> "$FAKE_OPEN_LOG"\n' > "$FAKE_BIN/open"
chmod +x "$FAKE_BIN/open"
# Also cover commands launched directly by the test server, outside interactive zsh.
export PATH="$FAKE_BIN:$PATH"
# Load the real shell config, then put the fakes first on PATH.
for f in .zshenv .zprofile; do
  printf '[[ -f "$HOME/%s" ]] && source "$HOME/%s"\n' "$f" "$f" > "$ZDOTDIR/$f"
done
# This checkout's zshrc, not the installed one: test the code under review.
printf 'source "%s/zsh/zshrc"\npath=("$FAKE_BIN" $path)\n' "$REPO" > "$ZDOTDIR/.zshrc"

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
all_tabs() { t list-windows -t main -F '#{window_id}' | while read -r w; do
  t display -p -t "$w" '#{?#{@agent_session},#{@agent_session},shell}'; done | tr '\n' ' '; }
tab_order() { t list-panes -s -t main -F '#{@agent_session}' | grep -v '^$' | tr '\n' ' '; }
sessions() { t list-panes -s -t main -F '#{@agent_session}' | grep -v '^$' | sort | tr '\n' ' '; }
window_of() { t list-panes -s -t main -F '#{window_id} #{@agent_session}' | awk -v s="$1" '$2 == s { print $1 }'; }
state_file() { ls "$XDG_STATE_HOME"/dotfiles/tabs/tabs-*.json 2>/dev/null | head -1; }
server_file() { echo "$XDG_STATE_HOME/dotfiles/tabs/tabs-$(t display -p '#{start_time}').json"; }
closed_order() {
  python3 -c 'import json,sys; print(" ".join(t.get("session") or t["shell"] for t in json.load(open(sys.argv[1]))))' \
    "$XDG_STATE_HOME/dotfiles/tabs/closed.json" 2>/dev/null
}
saved_sessions() {
  python3 -c 'import json,sys; print(" ".join(sorted(t["session"] for t in json.load(open(sys.argv[1]))["tabs"] if t.get("session"))))' "$1"
}
cleanup() { t kill-server 2>/dev/null; rm -rf "$TMP" "$TMUX_TMPDIR"; }
trap cleanup EXIT
ALL="$U1 $U2 $U3"

echo "=== follower hook upgrades ==="
check_hook_upgrade() {
  jq -e -L "$REPO/scripts" --arg provider "${1%/*}" '
    include "agent-hooks";
    .hooks as $new |
    [{hooks: [{type: "command", command: "local-hook"}]}] as $custom |
    legacy_commands[$provider] | with_entries(.value |= map({hooks: [{type: "command", command: .}]})) |
    .Stop += $custom |
    merge_agent_hooks($provider; $new) | merge_agent_hooks($provider; $new) |
    . == ($new | .Stop = ($custom + .Stop))
  ' "$REPO/$1" >/dev/null
}
for config in claude/settings.json codex/hooks.json; do
  check "$config keeps custom hooks on repeat upgrades" 'check_hook_upgrade "$config"'
done

check "private snapshots and recovery after failed writes or window creation" 'python3 -B "$REPO/scripts/test-sessions.py"'
echo "=== save ==="
start_server
# Type once zsh has run its first prompt; instant prompt draws ❯ earlier.
wait_for 10 '[[ -n "$(t display -p -t main "#{@prompt_row}")" ]]'
sleep 0.5
t send-keys -t main 'echo screen-marker-$((6*7))' Enter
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
t setw -g @save_screen off
tabs closed
check "capture opt-out skips shell output" 'jq -e "all(.tabs[]; .screen == null)" "$XDG_STATE_HOME/dotfiles/tabs/seen-${FILE##*/tabs-}" >/dev/null'
t setw -gu @save_screen

echo "=== shutdown ==="
t kill-server
sleep 2
check "killing the server keeps the saved state complete" '[[ "$(saved_sessions "$FILE")" == "$ALL" ]]'

echo "=== fresh restore ==="
: > "$FAKE_AGENT_LOG"
shells_closed() {
  python3 -c 'import json,sys; print(sum("shell" in t for t in json.load(open(sys.argv[1]))))' \
    "$XDG_STATE_HOME/dotfiles/tabs/closed.json" 2>/dev/null || echo 0
}
before=$(shells_closed)
start_server
tabs closed  # Note the startup shell as seen, as a save before the restore would.
tabs restore --fresh "$TMP/saved.json"
wait_for 15 '[[ "$(sessions)" == "$ALL " && "$(wc -l < "$FAKE_AGENT_LOG")" -ge 3 ]]'
check "all conversations reopen" '[[ "$(sessions)" == "$ALL " ]]'
check "each CLI gets its resume command" \
  'grep -q -- "--resume $U1" "$FAKE_AGENT_LOG" && grep -q -- "resume $U2" "$FAKE_AGENT_LOG" && grep -q -- "--conversation $U3" "$FAKE_AGENT_LOG"'
check "empty startup shell is replaced, shell tab restored" '[[ "$(t list-windows -t main | wc -l | tr -d " ")" == 4 ]]'
sleep 2
check "the replaced startup shell isn't offered to reopen" '[[ "$(shells_closed)" == "$before" ]]'
shell_win=$(t list-panes -s -t main -F '#{window_id} #{@agent_session}' | awk 'NF == 1 { print $1 }')
wait_for 5 't capture-pane -p -t "$shell_win" | grep -q "^screen-marker-42"'
check "a shell tab's output comes back" 't capture-pane -p -t "$shell_win" | grep -q "^screen-marker-42"'
# The new prompt comes after the rest of zshrc loads, so wait for it to be the
# last line before counting prompts. A busy machine draws it late.
wait_for 10 '[[ "$(t capture-pane -p -t "$shell_win" | grep -v "^[[:space:]]*$" | tail -1)" == *❯* ]]'
check "with the old trailing prompt dropped" \
  '[[ "$(t capture-pane -p -t "$shell_win" | grep -c "^screen-marker-42")" == 1 &&
     "$(t capture-pane -p -t "$shell_win" | sed -n "/^screen-marker-42/,\$p" | grep -c "❯")" == 1 ]]'
check "the saved output file is deleted after printing" '! ls "$XDG_STATE_HOME"/dotfiles/tabs/screens/*.ansi >/dev/null 2>&1'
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
# U1 sat after the shell tab, and U2 after U1.
check "and both return to where they were" '[[ "$(tab_order)" == "$U1 $U2 $U3 " ]]'
# A shell tab has no conversation, but closing it can be undone too.
TMUX="$(t display -p '#{socket_path}'),0,0" bash "$REPO/scripts/tmux-move-tab.sh" main 1 end
sleep 2  # Let the move's save land.
t kill-window -t "$shell_win"
sleep 0.7
tabs reopen
wait_for 10 '[[ "$(all_tabs)" == "$U1 $U2 $U3 shell " ]]'
check "Cmd+Shift+T reopens a closed shell tab where it was moved" '[[ "$(all_tabs)" == "$U1 $U2 $U3 shell " ]]'
# Closed before the save lands, the second tab's left neighbour is already gone.
sleep 2
t kill-window -t "$(window_of "$U1")"
sleep 0.3
t kill-window -t "$(window_of "$U2")"
sleep 0.7
tabs reopen
wait_for 10 '[[ -n "$(window_of "$U2")" ]]'
tabs reopen
wait_for 10 '[[ -n "$(window_of "$U1")" ]]'
check "neighbours closed in quick succession come back in order" '[[ "$(all_tabs)" == "$U1 $U2 $U3 shell " ]]'
before=$(shells_closed)
sh_tab=$(t list-windows -t main -F '#{window_id}' | tail -1)
t send-keys -t "$sh_tab" 'claude' Enter
wait_for 5 '[[ "$(t display -p -t "$sh_tab" "#{@agent_cli}")" == claude ]]'
sleep 2  # Let the save for the agent's start land.
t kill-window -t "$sh_tab"
sleep 2
check "a shell tab that started an agent isn't also recorded as closed" '[[ "$(shells_closed)" == "$before" ]]'
split_tab=$(t new-window -d -P -F '#{window_id}' -t main: -c "$TMP/shell")
split_pane=$(t split-window -P -F '#{pane_id}' -t "$split_tab" -c "$TMP/shell")
tabs closed  # Note the tabs as seen with the split active, as a save would.
t kill-pane -t "$split_pane"
sleep 2
check "closing a split, not its tab, isn't recorded as a closed tab" '[[ "$(shells_closed)" == "$before" ]]'
t kill-window -t "$split_tab"
sleep 2
before=$(shells_closed)
# More quick closes than the shell limit: the last one closed still comes back first.
for i in 1 2 3 4 5 6; do mkdir -p "$TMP/burst$i"; t new-window -d -t main: -c "$TMP/burst$i"; done
sleep 2
for i in 1 2 3 4 5 6; do
  t kill-window -t "$(t list-panes -s -t main -F '#{window_id} #{pane_current_path}' | awk -v d="/burst$i" 'substr($2, length($2) - length(d) + 1) == d { print $1 }')"
  sleep 0.1
done
sleep 0.5
tabs reopen
wait_for 10 '[[ -n "$(t list-panes -s -t main -F "#{pane_current_path}" | grep burst)" ]]'
check "a burst of shell closes reopens the last one first" \
  '[[ "$(t list-panes -s -t main -F "#{pane_current_path}" | grep burst)" == */burst6 ]]'

echo "=== merge restore keeps your last shell ==="
t kill-server
sleep 1
start_server
t send-keys -t main 'echo unfinished'
sleep 0.5
first=$(t display -p -t main '#{window_id}')
jq '.tabs += [.tabs[] | select(.cli == "claude")]' "$TMP/saved.json" > "$TMP/duplicates.json"
tabs restore "$TMP/duplicates.json" &
restore_pid=$!
tabs restore "$TMP/duplicates.json"
wait "$restore_pid"
wait_for 15 '[[ "$(sessions)" == "$ALL " ]]'
check "concurrent restores and duplicate rows open each conversation once" '[[ "$(sessions)" == "$ALL " ]]'
check "the existing shell and its unfinished input survive" \
  't capture-pane -p -t "$first" 2>/dev/null | grep -q "echo unfinished"'

echo "=== prefix Ctrl-r restores the previous server's tabs ==="
t kill-server
sleep 1
start_server
t send-keys -t main "claude --resume $U4" Enter
wait_for 10 '[[ -f "$(server_file)" && "$(saved_sessions "$(server_file)")" == "$U4" ]]'
tabs restore
wait_for 15 '[[ "$(sessions)" == "$ALL $U4 " ]]'
check "restore with no file skips this server's own save" '[[ "$(sessions)" == "$ALL $U4 " ]]'

echo "=== a CLI exit and a tab close keep their order ==="
sleep 2
exited=$(window_of "$U1")
t send-keys -t "$exited" C-c   # The CLI in U1 exits; its tab stays.
sleep 0.3
t kill-window -t "$(window_of "$U2")"
sleep 0.5
check "closed list is in close order" '[[ "$(closed_order)" == *"$U1 $U2" ]]'
tabs reopen
wait_for 10 '[[ -n "$(window_of "$U2")" ]]'
check "Cmd+Shift+T reopens the tab closed last" '[[ -n "$(window_of "$U2")" && -z "$(window_of "$U1")" ]]'

# The tab can already say zsh before echo runs and temporarily renames it.
t send-keys -t "$exited" 'echo title-test-$((6*7))' Enter
shell_title_restored() {
  t capture-pane -p -t "$exited" | grep -q "^title-test-42" &&
    [[ "$(t display -p -t "$exited" "#{window_name}#{@dotfiles_restore_keep_name}")" == zsh ]]
}
check "restored tab returns to normal shell naming after exit" 'wait_for 5 shell_title_restored'

echo "=== a tab closed right after restore can be reopened ==="
t kill-server
sleep 1
rm -f "$XDG_STATE_HOME/dotfiles/tabs/closed.json"
start_server
tabs restore --fresh "$TMP/saved.json"
wait_for 5 '[[ -n "$(window_of "$U3")" ]]'
t kill-window -t "$(window_of "$U3")"
sleep 0.3
tabs reopen
wait_for 10 '[[ -n "$(window_of "$U3")" ]]'
check "closing within the first save delay is recorded" '[[ -n "$(window_of "$U3")" ]]'

echo "=== concurrent saves ==="
sleep 2
errors=0
for i in $(seq 12); do
  TMUX="$(t display -p '#{socket_path}'),0,0" python3 -c \
    'import sys; sys.path.insert(0, sys.argv[1]); import tabs; tabs.write_state()' "$REPO/scripts" \
    2>>"$TMP/concurrent.err" &
done
wait
check "parallel writers leave a valid file and no errors" \
  '[[ ! -s "$TMP/concurrent.err" && "$(saved_sessions "$(server_file)")" == "$ALL" ]]'
check "no temp files are left behind" '! ls "$XDG_STATE_HOME"/dotfiles/tabs/*.tmp >/dev/null 2>&1'

echo "=== shell-only saves don't push out conversations ==="
dir="$XDG_STATE_HOME/dotfiles/tabs"
for i in $(seq 7); do
  echo '{"tabs": [{"name": "zsh", "cwd": "/"}]}' > "$dir/tabs-9$i.json"
done
tabs save
sleep 2.5
agent_saves=$(grep -l '"cli"' "$dir"/tabs-*.json | wc -l | tr -d ' ')
check "saves with conversations are kept" '(( agent_saves >= 3 ))'
check "shell-only saves are pruned" '! ls "$dir"/tabs-9?.json >/dev/null 2>&1'

echo "=== agent hooks ==="
t set -g @agent_quiet 1  # Keep test alerts off the desktop.
w=$(window_of "$U3")
pane=$(t display -p -t "$w" '#{pane_id}')
hook() {  # hook AGENT EVENT JSON
  echo "$3" | TMUX="$(t display -p '#{socket_path}'),0,0" TMUX_PANE="$pane" \
    python3 "$REPO/scripts/agent-tab.py" "$1" "$2"
}
hook Antigravity running "{\"conversationId\": \"$U3\"}"
hook Antigravity approval "{\"conversationId\": \"$U3\", \"rootConversationId\": \"$U1\"}"
check "a subagent's approval shows on the tab" '[[ "$(t display -p -t "$w" "#{@agent_state}")" == approval ]]'
check "quiet mode still tells Hammerspoon, silently, so a key press can clear the mark" \
  'grep showNotify "$FAKE_OPEN_LOG" | tail -1 | grep -q "sticky=1&silent=1"'
hook Claude session "{\"session_id\": \"$U4\", \"source\": \"startup\"}"
hook Claude stop "{\"session_id\": \"$U4\"}"
check "a CLI started by the tab's agent doesn't take over the tab" \
  '[[ "$(t display -p -t "$pane" "#{@agent_session} #{@agent_cli} #{@agent_state}")" == "$U3 agy approval" ]]'

no_pane_hook() {  # no_pane_hook AGENT EVENT JSON [ENV...]: as from a CLI hosted outside its pane
  echo "$3" | env -u TMUX_PANE TMUX="$(t display -p '#{socket_path}'),0,0" "${@:4}" \
    bash "$REPO/scripts/notify.sh" --agent "$1" "$2"
}
no_pane_hook Antigravity running "{\"conversationId\": \"$U3\"}"
check "a CLI outside its pane finds its tab by conversation ID" \
  '[[ "$(t display -p -t "$w" "#{@agent_state}")" == running ]]'
no_pane_hook Antigravity stop "{\"conversationId\": \"$U3\"}" DOTFILES_NO_TAB=1
check "a CLI run by another agent stays out of the tab" \
  '[[ "$(t display -p -t "$w" "#{@agent_state}")" == running ]]'

claude_pane=$(t display -p -t "$(window_of "$U1")" '#{pane_id}')
no_pane_hook Claude running "{\"session_id\": \"$U4\", \"cwd\": \"$TMP/shell\"}"
check "only a background session may match a tab with another ID" \
  '[[ "$(t display -p -t "$claude_pane" "#{@agent_session}")" == "$U1" ]]'
no_pane_hook Claude running "{\"session_id\": \"$U4\", \"cwd\": \"$TMP/shell\"}" CLAUDE_JOB_DIR=/tmp/job
check "a background Claude whose ID changed finds its tab by folder" \
  '[[ "$(t display -p -t "$claude_pane" "#{@agent_session} #{@agent_state}")" == "$U4 running" ]]'

no_pane_hook Claude approval "{\"session_id\": \"$U4\", \"tool_name\": \"AskUserQuestion\"}"
check "Claude's permission request for a question shows ?" \
  '[[ "$(t display -p -t "$claude_pane" "#{@agent_state}")" == question ]]'

echo "=== tab indicators ==="
for agent in Claude Codex Antigravity; do
  case "$agent" in
    Claude) pane=$claude_pane ;;
    Codex) pane=$(t display -p -t "$(window_of "$U2")" '#{pane_id}') ;;
    Antigravity) pane=$(t display -p -t "$(window_of "$U3")" '#{pane_id}') ;;
  esac
  DOTFILES_CODEX_PANE="$pane" hook "$agent" question '{}'
  check "$agent question shows ?" '[[ "$(t display -p -t "$pane" "#{E:@agent_mark}")" == *"?"* ]]'
  if [[ "$agent" == Codex ]]; then
    DOTFILES_CODEX_PANE="$pane" hook Codex approval '{}'
    check "Codex automatic review preserves an open question" '[[ "$(t display -p -t "$pane" "#{@agent_state}")" == question ]]'
  fi
  DOTFILES_CODEX_PANE="$pane" hook "$agent" resume '{}'
  check "$agent resumes after an answer" '[[ "$(t display -p -t "$pane" "#{@agent_state}")" == running ]]'
  DOTFILES_CODEX_PANE="$pane" hook "$agent" approval '{}'
  if [[ "$agent" == Codex ]]; then
    check "Codex permission hook alone keeps spinning" '[[ "$(t display -p -t "$pane" "#{@agent_state}")" == running ]]'
    # No attached client on this server. Replay the spinner's approval observation.
    TMUX="$(t display -p '#{socket_path}'),0,0" python3 -B - "$REPO/scripts" "$pane" <<'PY'
import runpy, sys
from pathlib import Path
scripts = Path(sys.argv[1])
tab = runpy.run_path(str(scripts / "agent-tab.py"))
screen = (scripts / "fixtures/screens/codex-approval.txt").read_text().split("\n", 1)[1]
event = tab["screen_event"](tab["prepare_footer"](screen), "Codex")
tab["handle"](sys.argv[2], "Codex", event, {}, probe="running")
PY
  fi
  check "$agent approval shows !" '[[ "$(t display -p -t "$pane" "#{E:@agent_mark}")" == *"!"* ]]'
  DOTFILES_CODEX_PANE="$pane" hook "$agent" stop '{}'
  check "$agent unread completion shows ✓" '[[ "$(t display -p -t "$pane" "#{E:@agent_mark}")" == *"✓"* ]]'
done

echo "=== background subagents ==="
# The tab spins, dimmed, while a subagent works after its turn ended. Every turn
# still ends in ✓ and an alert. Payloads from Claude 2.1.352, Codex 0.179.0
# and Antigravity 1.6.0.
alerts() { grep -c showNotify "$FAKE_OPEN_LOG"; }
subs() { t display -p -t "$pane" '#{@agent_subs}'; }
dimmed() { [[ "$(t display -p -t "$pane" "#{E:@agent_mark}")" == *colour244* ]]; }
running_sub='{"background_tasks": [{"id": "a1", "type": "subagent", "status": "running"}]}'

pane=$claude_pane
hook Claude running '{}'
hook Claude substart '{"agent_id": "a1", "agent_type": "general-purpose"}'
n=$(alerts)
hook Claude stop "$running_sub"
wait_for 3 '[[ "$(alerts)" == $((n + 1)) ]]'  # notify.sh alerts in the background.
check "Claude: the turn that started a subagent still ends in ✓ and alerts" \
  '[[ "$(t display -p -t "$pane" "#{@agent_state}")" == done && "$(alerts)" == $((n + 1)) && "$(subs)" == a1 ]]'
t set -wq -t "$pane" @agent_state idle  # The ✓ was seen (tmux-attention.sh).
check "and once it's seen, the tab spins dimmed" dimmed
hook Claude running '{}'
hook Claude stop "$running_sub"
wait_for 3 '[[ "$(alerts)" == $((n + 2)) ]]'
check "an answer while it works still alerts" '[[ "$(alerts)" == $((n + 2)) ]]'
hook Claude approval '{"agent_id": "a1", "tool_name": "Bash"}'
hook Claude resume '{"agent_id": "a1", "tool_name": "Bash"}'
t set -wq -t "$pane" @agent_state idle  # The spinner saw Claude idle at its prompt.
check "a subagent's approval doesn't end the dimmed spinner" dimmed
hook Claude substop '{"agent_id": "zz", "agent_type": ""}'
check "Claude's internal helpers don't touch the list" '[[ "$(subs)" == a1 ]]'
hook Claude substop '{"agent_id": "a1", "agent_type": "general-purpose"}'
check "Claude's subagent stop clears it" '[[ -z "$(subs)" ]] && ! dimmed'
hook Claude substart '{"agent_id": "a2"}'
hook Claude running '{}'
hook Claude stop '{"background_tasks": [{"id": "b1", "type": "shell", "status": "running"}]}'
check "Stop drops a subagent Claude no longer lists, and ignores a shell" '[[ -z "$(subs)" ]]'
hook Claude substart '{"agent_id": "a3"}'
hook Claude session "{\"session_id\": \"$U4\", \"source\": \"clear\"}"
hook Claude substart "{\"session_id\": \"$U1\", \"agent_id\": \"old\"}"
check "/clear forgets its subagents and ignores late starts from the previous session" '[[ -z "$(subs)" ]]'

pane=$(t display -p -t "$(window_of "$U3")" '#{pane_id}')
child="{\"conversationId\": \"$U1\", \"rootConversationId\": \"$U3\""
hook Antigravity running "{\"conversationId\": \"$U3\"}"
hook Antigravity running "{\"conversationId\": \"$U2\", \"rootConversationId\": \"$U4\"}"
check "a late Antigravity child from another root is ignored" '[[ -z "$(subs)" ]]'
hook Antigravity running "$child}"
hook Antigravity stop "{\"conversationId\": \"$U3\", \"fullyIdle\": false}"
t set -wq -t "$pane" @agent_state idle
check "Antigravity: a subagent's turn spins the tab dimmed" '[[ "$(subs)" == "$U1" ]] && dimmed'
hook Antigravity stop "$child, \"fullyIdle\": false}"
check "a subagent waiting on its own background work still counts" '[[ "$(subs)" == "$U1" ]]'
hook Antigravity stop "$child, \"fullyIdle\": true}"
check "its fully idle Stop clears it" '[[ -z "$(subs)" ]]'
hook Antigravity running "$child}"
hook Antigravity stop "{\"conversationId\": \"$U3\", \"fullyIdle\": true}"
check "the main agent's fully idle Stop clears them all" '[[ -z "$(subs)" ]]'

pane=$(t display -p -t "$(window_of "$U2")" '#{pane_id}')
codex_home=$TMP/codex-home
mkdir -p "$codex_home/sessions/2026/12/18"
rollout() { printf '{"type":"event_msg","payload":{"type":"%s"}}\n' "$2" > "$codex_home/sessions/2026/12/18/rollout-x-$1.jsonl"; }
codex_hook() { CODEX_HOME="$codex_home" DOTFILES_CODEX_PANE="$pane" hook Codex "$@"; }
rollout c1 task_started
codex_hook running '{}'
codex_hook substart "{\"session_id\": \"$U4\", \"agent_id\": \"old\"}"
check "a late Codex child from another parent is ignored" '[[ -z "$(subs)" ]]'
codex_hook substart '{"agent_id": "c1", "agent_type": "default"}'
codex_hook stop '{}'
t set -wq -t "$pane" @agent_state idle
check "Codex: a running subagent spins the tab dimmed" '[[ "$(subs)" == c1 ]] && dimmed'
n=$(alerts)
codex_hook substop '{"agent_id": "c1", "agent_type": "default"}'
wait_for 3 '[[ "$(alerts)" == $((n + 1)) ]]'
check "Codex starts no turn after its last subagent, so that alerts" \
  '[[ "$(t display -p -t "$pane" "#{@agent_state}")" == done && "$(alerts)" == $((n + 1)) && -z "$(subs)" ]]'
rollout c3 task_started
codex_hook substart '{"agent_id": "c3"}'
n=$(alerts)
codex_hook substop '{"agent_id": "c3"}'
wait_for 3 '[[ "$(alerts)" == $((n + 1)) ]]'
check "it alerts even while the last ✓ is unread" '[[ "$(alerts)" == $((n + 1)) ]]'
rollout c2 task_complete
codex_hook substart '{"agent_id": "c2"}'
codex_hook running '{}'
codex_hook stop '{}'
check "Stop drops a Codex subagent whose transcript finished" '[[ -z "$(subs)" ]]'

codex_hook substart '{"agent_id":"late"}'
codex_hook stop '{}'
check "a missing transcript cannot confirm a Codex subagent has stopped" '[[ "$(subs)" == late ]]'
rollout late task_complete
codex_hook stop '{}'
check "a later Stop reconciles a delayed transcript" '[[ -z "$(subs)" ]]'

# Simulate abrupt CLI exits without any final hook, then a late child hook.
for agent in Claude Codex Antigravity; do
  case "$agent" in
    Claude) pane=$claude_pane ;;
    Codex) pane=$(t display -p -t "$(window_of "$U2")" '#{pane_id}') ;;
    Antigravity) pane=$(t display -p -t "$(window_of "$U3")" '#{pane_id}') ;;
  esac
  t set -w -t "$pane" @agent_subs unfinished
  t send-keys -t "$pane" C-c
  wait_for 5 '[[ -z "$(t display -p -t "$pane" "#{@agent_cli}")" ]]'
  DOTFILES_CODEX_PANE="$pane" hook "$agent" substart '{"agent_id":"late"}'
  check "$agent exit clears subagents and ignores late starts" \
    '[[ "$(t display -p -t "$pane" "#{pane_id}|#{@agent_cli}|#{@agent_subs}")" == "$pane||" ]]'
done

check_footers() {
  python3 -B - "$REPO/scripts/agent-tab.py" <<'PY'
import runpy, sys
from pathlib import Path
agent_tab = runpy.run_path(sys.argv[1])
prepare = agent_tab["prepare_footer"]
def detect(text, agent):
    return agent_tab["screen_event"](prepare(text), agent)

assert prepare("old\n" + "Busy\n\n" * 14) == "\n".join(["busy"] * 14)
for count in ("1 question", "1 question · 10s", "2 questions"):
    footer = f"• working (esc to interrupt)\n• queued follow-up inputs\n  ? {count}\n    ⇧← to answer"
    assert detect(footer, "Codex") == "question"
assert detect("what is your favorite color?\n? for shortcuts", "Codex") == ""
assert detect("• queued follow-up inputs\n  1 message", "Codex") == ""
assert detect("Reviewing command (3s • esc to interrupt)\n› Ask Codex to do anything", "Codex") == ""
assert detect("› 1. Select model\n  Press enter to confirm or esc to cancel", "Codex") == ""
assert detect("› 1. Yes, proceed (y)\n  Press enter to confirm or esc to cancel\n› Ask Codex", "Codex") == ""
assert detect("  1. Yes, proceed (y)\n› 2. No, continue without running it (d)\n"
              "  Press enter to confirm or esc to cancel or o to open thread", "Codex") == "approval"
assert detect("allow for this task", "Antigravity") == "approval"
assert detect("You've hit your usage limit\n─────\n>", "Codex") == "error"
assert detect("You've hit your usage limit\nWorking (Esc to interrupt)", "Codex") == ""

# Replay one spinner poll with a throwaway Codex transcript.
import tempfile
from unittest.mock import patch
session = "00000000-0000-0000-0000-000000000001"
def poll(footer):
    rows = iter(["$1 %1 Codex running 0 100 0", ""])
    def tmux(command, *args):
        if command == "list-windows":
            return next(rows)
        return {"list-clients": "$1", "display-message": session, "capture-pane": footer}[command]
    events = []
    def handle(pane, agent, event, data, probe):
        events.append(event)
    spin = agent_tab["spin_tabs"]
    with patch.dict(spin.__globals__, tmux=tmux, handle=handle):
        spin()
    return events

with tempfile.TemporaryDirectory() as home, patch.dict("os.environ", CODEX_HOME=home):
    path = Path(home) / "sessions/2026/12/17" / f"rollout-test-{session}.jsonl"
    path.parent.mkdir(parents=True)
    footer = "1 background terminal running · /ps to view · /stop to close\n› Ask Codex to do anything"
    complete = '{"type":"event_msg","payload":{"type":"task_complete","completed_at":155}}\n'
    path.write_text(complete.replace("155", "99"))
    assert poll(footer) == []
    path.write_text("x" * 9000 + "\n" + complete)
    assert poll(footer) == ["done"]
    big = complete.replace('"completed_at"', '"last_agent_message":"' + "y" * 20000 + '","completed_at"')
    path.write_text("x" * 9000 + "\n" + big)
    assert poll(footer) == ["done"]  # A final record longer than one read.
    assert poll("Worked for 55s • 8:03 PM\n› Ask Codex to do anything") == ["done"]
    assert poll("Working (esc to interrupt)\n" + footer) == []
    path.write_text(complete + '{"type":"event_msg","payload":{"type":"task_started"}}\n')
    assert poll(footer) == []
    # A queued prompt can start a turn in the second the last one completed.
    same = complete.replace("155", "100")
    path.write_text(same)
    assert poll(footer) == []  # The last turn's record isn't this one's.
    finished, paths = agent_tab["codex_finished"], {}
    with patch.dict(finished.__globals__, tmux=lambda *a: session):
        assert not finished("%1", "100", paths)
        path.write_text(same + '{"type":"event_msg","payload":{"type":"task_started"}}\n' + same)
        assert finished("%1", "100", paths)  # One written since it was first polled.

# With no Ghostty attached, a watcher finds Codex's approval dialog itself.
dialog = "1. Yes, proceed\n2. No, and tell Codex what to do\nPress enter to confirm or esc to cancel"
def watch(screens, clients=""):
    screens = iter(screens)
    events = []
    def tmux(command, *args):
        if command == "display-message":
            return "%s|running|$1" % token[0]
        if command == "set":
            token[0] = args[-1]
            return ""
        return clients if command == "list-clients" else next(screens)
    def handle(pane, agent, event, data, probe=None):
        events.append((event, probe))
    token = [""]
    with patch.dict(agent_tab["watch_approval"].__globals__, tmux=tmux, handle=handle):
        agent_tab["watch_approval"]("%1", wait=0, limit=5)
    return events
assert watch(["Working (esc to interrupt)", "Working (esc to interrupt)", dialog]) == [("approval", "running")]
assert watch(["Working (esc to interrupt)"] * 5) == []
assert watch([dialog], clients="$1") == []  # Attached: the spinner watches instead.

quiet = {}
def stopped(text, activity="0"):
    detect_stop = agent_tab["stopped"]
    with patch.dict(detect_stop.__globals__, tmux=lambda *args: activity):
        return detect_stop("%1", "Claude", quiet, prepare(text))

import time
assert not stopped("Ready")
assert not stopped("Ready", str(int(time.time())))
assert not stopped("Ready")
assert not stopped("Esc to\ninterrupt")
assert not stopped("Ready")
assert not stopped("Esc to interrupt")
assert not stopped("Ready")
assert not stopped("Esc to cancel")
assert not stopped("Ready")
assert stopped("Ready")

stop_state = agent_tab["stop_state"]
assert stop_state({"terminationReason": "USER_CANCELED", "error": True}) == "idle"
assert stop_state({"terminationReason": "MAX_TURNS"}) == "error"
assert stop_state({"error": True}) == "error"
assert stop_state({"last_assistant_message": "Anything else?"}) == "done"

# Throwaway sessions with Antigravity 1.5.32 and Codex 0.178.0.
screens = Path(sys.argv[1]).parent / "fixtures" / "screens"
failures = []
fixtures = sorted(screens.glob("*.txt"))
assert fixtures, "Missing agent screen fixtures"
for path in fixtures:
    header, text = path.read_text().split("\n", 1)
    agent = path.name.split("-", 1)[0].capitalize()
    actual = detect(text, agent) or "none"
    if header != f"# expect: {actual}":
        failures.append(f"{path.name}: {header}, got {actual}")
assert not failures, "\n".join(failures)
PY
}
check "agent screen prompts, errors and idle detection" check_footers

echo "=== drag and drop ==="
# A client in a pseudo-terminal: the drag script measures the tab bar against it.
check_drag() {
  python3 -B - "$REPO" "$SOCK-drag" <<'PY'
import os, pty, subprocess, sys, time
repo, base = sys.argv[1:]
sock = base + "-1"
def T(*a):
    return subprocess.run(["tmux", "-L", sock, *a], capture_output=True, text=True).stdout.strip()
def drag(*a):  # Fails on a nonzero exit: tmux would print it into the pane.
    env = dict(os.environ, TMUX=T("display", "-p", "#{socket_path}") + ",0,0")
    subprocess.run(["bash", repo + "/scripts/tmux-drag-tab.sh", *a], env=env, check=True)
def attach(width, names):
    T("-f", repo + "/tmux/tmux.conf", "new-session", "-d", "-s", "main", "-x", str(width), "-y", "10", "-n", names[0], "sh")
    T("set-environment", "-g", "DOTFILES_DIR", repo)
    for name in names[1:]:
        T("new-window", "-d", "-n", name, "sh")
    pid, fd = pty.fork()
    if pid == 0:
        os.execvp("tmux", ["tmux", "-L", sock, "attach", "-t", "main"])
    os.set_blocking(fd, False)
    import fcntl, struct, termios
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 10, width, 0, 0))
    for _ in range(50):
        if T("list-clients"): break
        time.sleep(0.1)
    T("select-window", "-t", ":" + str(len(names)))
    T("set", "-g", "@tab_dragging", "1")
    return T("list-clients", "-F", "#{client_name}")
def column(name):  # A column inside that tab.
    x = 0
    for row in T("list-windows", "-F", "#{window_name} #{w:#{?window_active,#{E:window-status-current-format},#{E:window-status-format}}}").splitlines():
        n, width = row.split()
        if n == name: return str(x + 2)
        x += int(width)
def order(): return T("list-windows", "-F", "#{window_name}").split()
def settle(): time.sleep(0.5)
failures = []
def check(name, ok):
    if not ok: failures.append(name)
client = attach(100, ["a", "b", "c", "d"])
drag("mark", "main", client, column("b"))
check("over a tab to its left, the gap before it is marked", T("show", "-gv", "@tab_drop") == "1")
drag("mark", "main", client, column("d"))
check("over itself, nothing is marked", T("show", "-gv", "@tab_drop") == "")
drag("drop", "main", client, column("b"), "")
settle()
check("a drop moves it into the gap", order() == ["a", "d", "b", "c"])
drag("mark", "main", client, column("a"))
check("a mark after the drop changes nothing", T("show", "-gv", "@tab_drop") == "")
T("kill-server")
sock = base + "-2"  # A fresh server: the last one may still be shutting down.
client = attach(60, ["tab%d-with-a-really-long-name" % i for i in range(1, 7)])
drag("mark", "main", client, "5")
check("tabs that don't fit show no mark", T("show", "-gv", "@tab_drop") == "")
drag("drop", "main", client, "5", "3")
settle()
check("and a drop goes where tmux says", [n[3] for n in order()] == ["1", "2", "6", "3", "4", "5"])
drag("drop", "main", client, "5", "")  # Below the bar, with nothing to go on.
check("a drop below the bar then moves nothing", [n[3] for n in order()] == ["1", "2", "6", "3", "4", "5"])
T("kill-server")
assert not failures, failures
PY
}
check "drag marks, drops, and tabs that don't fit" check_drag

echo "=== shell commands ==="
sh_win=$(t new-window -d -P -F '#{window_id}' -t main: -c "$TMP/shell")
wait_for 10 '[[ -n "$(t display -p -t "$sh_win" "#{@prompt_row}")" ]]'
sleep 0.5
t send-keys -t "$sh_win" 'sleep 3.5' Enter
sleep 1.8
check "a command running over a second spins the tab" '[[ "$(t display -p -t "$sh_win" "#{@agent_state}")" == running ]]'
wait_for 5 '[[ "$(t display -p -t "$sh_win" "#{@agent_state}")" != running ]]'
check "finishing on another tab leaves ✓, not !" \
  '[[ "$(t display -p -t "$sh_win" "#{@agent_state}#{@needs_attention}")" == done ]]'
wait_for 3 'grep -q showNotify "$FAKE_OPEN_LOG" 2>/dev/null'
check "and sends an alert" 'grep -q showNotify "$FAKE_OPEN_LOG" 2>/dev/null'
t send-keys -t "$sh_win" 'sleep 3.5; false' Enter
wait_for 7 '[[ "$(t display -p -t "$sh_win" "#{@agent_state}")" == error ]]'
check "a failed command leaves ×, not ✓" '[[ "$(t display -p -t "$sh_win" "#{@agent_state}")" == error ]]'
last_alert() { grep showNotify "$FAKE_OPEN_LOG" | tail -1 | sed 's/.*message=\([^&]*\).*/\1/; s/%2B/+/g; s/%2F/\//g; s/%3D/=/g' | base64 -d; }
wait_for 3 'last_alert | grep -q "^failed (exit 1) after [0-9]s$"'
check "and its alert says it failed" 'last_alert | grep -q "^failed (exit 1) after [0-9]s$"'
t send-keys -t "$sh_win" 'true' Enter
sleep 1.5
check "a quick command doesn't spin" '[[ -z "$(t display -p -t "$sh_win" "#{@agent_state}")" ]]'
notified() { grep -c showNotify "$FAKE_OPEN_LOG" 2>/dev/null || echo 0; }
before=$(notified)
t send-keys -t "$sh_win" 'less /etc/hosts' Enter
sleep 3.5
check "a full-screen program doesn't spin" '[[ -z "$(t display -p -t "$sh_win" "#{@agent_state}")" ]]'
t send-keys -t "$sh_win" q
sleep 1.5
check "quitting it sends no alert" '[[ "$(notified)" == "$before" ]]'
t send-keys -t "$sh_win" 'sleep 10' Enter
sleep 3.5
t send-keys -t "$sh_win" C-c
sleep 1.5
check "a command stopped with Ctrl+C sends no alert or ✓" \
  '[[ "$(notified)" == "$before" && -z "$(t display -p -t "$sh_win" "#{@agent_state}")" ]]'

echo "=== refresh moves idle tabs onto an upgraded CLI ==="
check "refresh refuses ambiguous input, changed jobs and unverified launches" 'python3 -B "$REPO/scripts/test-refresh.py"'
t kill-server
sleep 1
start_server
t set-environment -g FAKE_PROMPT '❯ '
: > "$FAKE_AGENT_LOG"
U5=55555555-5555-4555-8555-555555555555
U6=66666666-6666-4666-8666-666666666666
shell_tab() {  # shell_tab: a new tab at its prompt; prints the window ID
  local w
  w=$(t new-window -d -P -F '#{window_id}' -t main: -c "$TMP/shell")
  wait_for 10 "[[ \"\$(t display -p -t $w '#{pane_current_command}')\" == zsh ]]"
  echo "$w"
}
agent_tab() {  # agent_tab COMMAND: a new tab running it; prints the window ID
  local w
  w=$(shell_tab)
  t send-keys -t "$w" "$1" Enter
  echo "$w"
}
upgrade_claude() { cp "$FAKE_BIN/claude" "$TMP/claude.new" && mv "$TMP/claude.new" "$FAKE_BIN/claude"; }
idle_win=$(shell_tab)
t send-keys -t "$idle_win" 'echo history-marker-$((6*7))' Enter
t send-keys -t "$idle_win" "claude --resume $U1" Enter
other_win=$(agent_tab "codex resume $U2")
busy_win=$(agent_tab "claude --resume $U3")
draft_win=$(agent_tab "FAKE_PROMPT='❯ half-written prompt' claude --resume $U4")
flags_win=$(agent_tab "claude --model opus --resume $U5")
wait_for 10 '[[ "$(wc -l < "$FAKE_AGENT_LOG")" -ge 5 ]]'
check "each agent tab records its CLI binary" \
  '[[ -n "$(t display -p -t "$idle_win" "#{@agent_bin}")" && -n "$(t display -p -t "$other_win" "#{@agent_bin}")" ]]'
t rename-window -t "$idle_win" -- -my-task
t set -w -t "$idle_win" @agent_state done
t set -w -t "$busy_win" @agent_state running
old_bin=$(t display -p -t "$idle_win" '#{@agent_bin}')
check "a working tab holds back its CLI's upgrade" 'tabs busy claude'
closed_before=$(closed_order)
upgrade_claude
DOTFILES_REFRESH_QUIET=0 DOTFILES_REFRESH_SEEN=0 tabs refresh > "$TMP/refresh.log"
wait_for 10 '[[ "$(grep -c -- "--resume $U1" "$FAKE_AGENT_LOG")" == 2 ]]'
check "an idle tab on the old CLI resumes its conversation" '[[ "$(grep -c -- "--resume $U1" "$FAKE_AGENT_LOG")" == 2 ]]'
check "refresh confirms the replacement CLI started" 'grep -q "launched updated claude" "$TMP/refresh.log"'
# Its hooks read DOTFILES_RESTORE to keep the tab's name, so the CLI must see it.
check "the resumed CLI sees DOTFILES_RESTORE=refresh" 'grep -q -- "--resume $U1 restore=refresh" "$FAKE_AGENT_LOG.env"'
wait_for 5 '[[ "$(t display -p -t "$idle_win" "#{@agent_bin}")" != "$old_bin" && -n "$(t display -p -t "$idle_win" "#{@agent_bin}")" ]]'
check "it stays in its tab, with its name, on the new binary" \
  '[[ "$(window_of "$U1")" == "$idle_win" && "$(t display -p -t "$idle_win" "#{window_name}")" == -my-task && "$(t display -p -t "$idle_win" "#{@agent_bin}")" != "$old_bin" ]]'
check "its ✓ survives" '[[ "$(t display -p -t "$idle_win" "#{@agent_state}")" == done ]]'
check "its scrollback survives" 't capture-pane -p -S - -t "$idle_win" | grep -q history-marker-42'
sleep 2  # The exit cleanup records closes in the background.
check "it isn't recorded as closed" '[[ "$(closed_order)" == "$closed_before" ]]'
check "a busy tab and a tab whose CLI didn't change keep running" \
  '[[ "$(grep -c -- "--resume $U3" "$FAKE_AGENT_LOG")" == 1 && "$(grep -c -- "resume $U2" "$FAKE_AGENT_LOG")" == 1 ]]'
check "a tab with an unsent draft keeps running" \
  '[[ "$(grep -c -- "--resume $U4" "$FAKE_AGENT_LOG")" == 1 ]] && grep -q "unsent draft" "$TMP/refresh.log"'
check "a tab started with other flags keeps running" \
  '[[ "$(grep -c -- "--resume $U5" "$FAKE_AGENT_LOG")" == 1 ]] && grep -q "arguments" "$TMP/refresh.log"'
DOTFILES_REFRESH_QUIET=0 DOTFILES_REFRESH_SEEN=0 tabs refresh > "$TMP/refresh.log"
check "a waiting tab's reason is logged once" '! grep -q "unsent draft" "$TMP/refresh.log"'
quiet_win=$(agent_tab "claude --resume $U6")
wait_for 10 'grep -q -- "--resume $U6" "$FAKE_AGENT_LOG"'
upgrade_claude
: > "$FAKE_AGENT_LOG"
DOTFILES_REFRESH_SEEN=0 tabs refresh >/dev/null
sleep 1
check "a tab that printed recently is left alone" '[[ ! -s "$FAKE_AGENT_LOG" ]]'
t set-environment -gu FAKE_PROMPT

echo "=== reload-shells restarts only idle shells ==="
reload_shells() { TMUX="$(t display -p '#{socket_path}'),0,0" python3 "$REPO/scripts/reload-shells.py" --quiet 0; }
marked_tab() {  # marked_tab: a shell tab with an alias only this shell process has
  local w
  w=$(shell_tab)
  t send-keys -t "$w" 'alias zzold=true; clear' Enter
  wait_for 5 "[[ \"\$(t capture-pane -p -t $w | grep -c .)\" == 1 ]]"
  echo "$w"
}
has_alias() {  # has_alias WINDOW: exit 0 if the shell still has the alias
  rm -f "$TMP/alias.out"
  t send-keys -t "$1" "alias zzold > $TMP/alias.out; echo \$? >> $TMP/alias.out" Enter
  wait_for 5 "[[ -s $TMP/alias.out ]] && grep -q '^[01]\$' $TMP/alias.out"
  ! grep -q '^1$' "$TMP/alias.out"
}
idle_shell=$(marked_tab)
draft_shell=$(marked_tab)
t send-keys -t "$draft_shell" -l 'echo half-typed'
busy_shell=$(marked_tab)
t send-keys -t "$busy_shell" 'sleep 600' Enter
job_shell=$(marked_tab)
t send-keys -t "$job_shell" 'sleep 600 &; clear' Enter
sleep 1
reload_shells > "$TMP/reload.log"
sleep 2
check "an idle shell is restarted" '! has_alias "$idle_shell"'
check "a shell with a typed command keeps it" \
  't capture-pane -p -t "$draft_shell" | grep -q half-typed && grep -q "typed text" "$TMP/reload.log"'
check "a shell running a command is left alone" 'grep -q "running sleep" "$TMP/reload.log"'
check "a shell with a background job is left alone" 'grep -q "background or suspended" "$TMP/reload.log" && has_alias "$job_shell"'

echo
if (( FAILED )); then echo "FAILED"; exit 1; fi
echo "All tab tests passed."
