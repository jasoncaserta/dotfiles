"""Restart idle zsh shells in tmux so they load the current zshrc.

  reload-shells.py [--dry-run] [--quiet SECONDS]

A pane is restarted only when zsh is in front with no jobs, its prompt line
is empty, it isn't in copy mode and it printed nothing in the last QUIET
seconds (default 10). It gets ` exec -l zsh`: the same process, folder and
exported environment, and the leading space keeps it out of history.
Unexported variables, functions and aliases set by hand are lost. Every
other pane is listed with the reason it was left alone.
"""
import re
import subprocess
import sys
import time

ANSI = re.compile(r"\x1b\[[\d;:?]*[A-Za-z]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")
# p10k's prompt character, in insert or vi command mode.
PROMPT = {"❯", "❮"}


def tmux(*args):
    return subprocess.run(["tmux", *args], capture_output=True, text=True, check=True).stdout.rstrip("\n")


def children(pid):
    out = subprocess.run(["pgrep", "-P", pid], capture_output=True, text=True).stdout
    return out.split()


def prompt_empty(pane, cursor_y):
    lines = [ANSI.sub("", l) for l in tmux("capture-pane", "-p", "-e", "-t", pane).splitlines()]
    row = int(cursor_y)
    if row >= len(lines) or lines[row].strip() not in PROMPT:
        return False
    # A multiline draft continues below the cursor.
    return not any(l.strip() for l in lines[row + 1:])


def why_not(pane, command, pane_pid, in_mode, activity, cursor_y, quiet):
    if command not in ("zsh", "-zsh"):
        return f"running {command}"
    tpgid = subprocess.run(["ps", "-o", "tpgid=", "-p", pane_pid],
                           capture_output=True, text=True).stdout.strip()
    if tpgid != pane_pid:
        return "a job is in front"
    if children(pane_pid):
        return "has background or suspended jobs"
    if in_mode == "1":
        return "in copy mode"
    if time.time() - int(activity or 0) < quiet:
        return f"printed in the last {quiet} s"
    if not prompt_empty(pane, cursor_y):
        return "the prompt has typed text, or no prompt is on screen"
    return ""


def main():
    args = sys.argv[1:]
    dry = "--dry-run" in args
    quiet = 10
    if "--quiet" in args:
        quiet = int(args[args.index("--quiet") + 1])
    fields = "#{pane_id}|#{pane_current_command}|#{pane_pid}|#{pane_in_mode}|#{window_activity}|#{cursor_y}"
    reloaded = 0
    for row in tmux("list-panes", "-a", "-F", fields).splitlines():
        pane, command, pane_pid, in_mode, activity, cursor_y = row.split("|")
        reason = why_not(pane, command, pane_pid, in_mode, activity, cursor_y, quiet)
        if reason:
            print(f"{pane}: left alone: {reason}")
            continue
        if not dry:
            tmux("send-keys", "-t", pane, "-l", " exec -l zsh")
            tmux("send-keys", "-t", pane, "Enter")
        reloaded += 1
        print(f"{pane}: {'would reload' if dry else 'reloaded'}")
    print(f"{reloaded} shell(s) {'to reload' if dry else 'reloaded'}.")


if __name__ == "__main__":
    main()
