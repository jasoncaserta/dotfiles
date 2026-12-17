"""Save and restore the drawer's tabs by conversation ID.

Each tmux server writes its own state file whenever a tab changes. A tab is its
name, folder, provider and conversation ID. The CLIs keep the conversations, so
restore only recreates windows and runs each provider's resume command.

  tabs.py save              Debounced save, called from hooks. Never blocks.
  tabs.py flush TOKEN       Internal: the delayed write behind `save`.
  tabs.py list              Restorable states, newest first, for the picker.
  tabs.py restore [FILE]    Recreate tabs in session main. Skips open conversations.
"""
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

STATE_DIR = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "dotfiles/tabs"
SESSION = "main"
KEEP = 5
DELAY = 1.5
SESSION_ID = re.compile(r"[\da-fA-F]{8}(?:-[\da-fA-F]{4}){3}-[\da-fA-F]{12}", re.ASCII)
RESUME = {"claude": "--resume", "codex": "resume", "agy": "--conversation"}
SEP = "\x1f"


def tmux(*args):
    return subprocess.run(["tmux", *args], capture_output=True, text=True, check=True).stdout.rstrip("\n")


def server_file():
    start = tmux("display-message", "-p", "#{start_time}")
    return STATE_DIR / f"tabs-{int(start)}.json"


def snapshot():
    fields = ["#{window_index}", "#{window_active}", "#{window_name}", "#{pane_active}",
              "#{pane_current_path}", "#{@agent_cli}", "#{@agent_session}"]
    rows = tmux("list-panes", "-s", "-t", "=" + SESSION, "-F", SEP.join(fields)).splitlines()
    windows = {}
    for row in rows:
        index, active, name, pane_active, cwd, cli, session = row.split(SEP)
        tab = windows.setdefault(index, {"name": name, "active": active == "1"})
        # One tab per window: an agent pane wins, otherwise the active pane.
        if "cli" in tab or (pane_active != "1" and not cli):
            continue
        tab["cwd"] = cwd
        if cli in RESUME:
            tab["cli"] = cli
            if SESSION_ID.fullmatch(session):
                tab["session"] = session
    return [windows[k] for k in sorted(windows, key=int)]


def save():
    # Coalesce bursts of hooks into one write. During a shutdown the server is
    # gone before the delay ends, so a half-closed state is never written.
    token = str(time.monotonic_ns())
    try:
        tmux("set", "-g", "@tabs_save_token", token)
    except (OSError, subprocess.CalledProcessError):
        return
    subprocess.Popen([sys.executable, __file__, "flush", token], start_new_session=True,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def flush(token):
    time.sleep(DELAY)
    if tmux("show", "-gv", "@tabs_save_token") != token:
        return
    tabs = snapshot()
    path = server_file()
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps({"saved": int(time.time()), "tabs": tabs}, indent=1))
    tmp.replace(path)
    for old in states()[KEEP:]:
        old.unlink(missing_ok=True)


def states():
    return sorted(STATE_DIR.glob("tabs-*.json"), key=lambda p: p.stat().st_mtime, reverse=True)


def load(path):
    return json.loads(Path(path).read_text()).get("tabs", [])


def age(seconds):
    for unit, size in (("d", 86400), ("h", 3600), ("m", 60)):
        if seconds >= size:
            return f"{seconds // size}{unit} ago"
    return "just now"


def list_states():
    # Only states with an agent tab are worth offering.
    now = time.time()
    for path in states():
        try:
            tabs = load(path)
        except (OSError, ValueError):
            continue
        agents = [t for t in tabs if t.get("cli")]
        if not agents:
            continue
        names = ", ".join(t["name"] for t in agents[:4]) + (" …" if len(agents) > 4 else "")
        print(f"{age(int(now - path.stat().st_mtime))} · {len(tabs)} tabs · {names}\t{path}")


def resume_command(tab):
    cli = tab["cli"]
    if tab.get("session"):
        return f"DOTFILES_RESTORE=resume {cli} {RESUME[cli]} {tab['session']}"
    return f"DOTFILES_RESTORE=1 {cli}"


def restore(path=None):
    if path is None:
        candidates = [p for p in states() if any(t.get("cli") for t in load(p))]
        if not candidates:
            return
        path = candidates[0]
    tabs = load(path)
    target = "=" + SESSION + ":"
    rows = tmux("list-panes", "-s", "-t", "=" + SESSION, "-F",
                SEP.join(["#{window_id}", "#{@agent_session}", "#{pane_current_command}", "#{session_windows}"])).splitlines()
    open_sessions = {r.split(SEP)[1] for r in rows} - {""}
    # A brand-new session holds one idle shell. Replace it with the restored tabs.
    bootstrap = None
    if len(rows) == 1:
        wid, sess, cmd, _ = rows[0].split(SEP)
        if not sess and cmd in ("zsh", "bash", "sh", "-zsh"):
            bootstrap = wid
    active = None
    created = 0
    for tab in tabs:
        if tab.get("session") in open_sessions:
            continue
        # Into a running session, only reopen conversations. Shell tabs and
        # unsaved chats can't be matched, so they would only duplicate.
        if not bootstrap and not tab.get("session"):
            continue
        cwd = tab.get("cwd") if os.path.isdir(tab.get("cwd") or "") else str(Path.home())
        wid = tmux("new-window", "-d", "-P", "-F", "#{window_id}", "-t", target,
                   "-n", tab.get("name") or "zsh", "-c", cwd)
        created += 1
        if tab.get("cli") in RESUME:
            # Keep the saved name through the shell's first prompt.
            tmux("set", "-wq", "-t", wid, "@dotfiles_restore_keep_name", "1")
            # zsh reads typed input once it starts, so no readiness wait is needed.
            tmux("send-keys", "-t", wid, "-l", resume_command(tab))
            tmux("send-keys", "-t", wid, "Enter")
        if tab.get("active"):
            active = wid
    if bootstrap and created:
        tmux("kill-window", "-t", bootstrap)
    if active:
        tmux("select-window", "-t", active)


if __name__ == "__main__":
    command, args = (sys.argv[1], sys.argv[2:]) if len(sys.argv) > 1 else ("", [])
    try:
        if command == "save":
            save()
        elif command == "flush" and len(args) == 1:
            flush(args[0])
        elif command == "list":
            list_states()
        elif command == "restore" and len(args) <= 1:
            restore(*args)
        else:
            sys.exit(__doc__)
    except subprocess.CalledProcessError:
        sys.exit(1)  # No server or no main session: nothing to save or restore into.
