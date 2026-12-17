"""Save and restore the drawer's tabs by conversation ID.

Each tmux server writes its own state file whenever a tab changes. A tab is its
name, folder, provider and conversation ID. The CLIs keep the conversations, so
restore only recreates windows and runs each provider's resume command.

  tabs.py save              Debounced save, called from hooks. Never blocks.
  tabs.py flush TOKEN       Internal: the delayed write behind `save`.
  tabs.py list              Restorable states, newest first, for the picker.
  tabs.py preview FILE      The tabs in one state, for the picker's preview.
  tabs.py closed            A tab just closed: record its conversation now, then save.
  tabs.py restore [--fresh] [FILE]
                            Recreate tabs in session main. Skips open conversations.
                            --fresh (startup only) also reopens shell tabs and
                            replaces the session's empty first shell.
  tabs.py reopen            Reopen the most recently closed conversation (Cmd+Shift+T).
  tabs.py group             Keep each project's tabs together and label the groups.
"""
import fcntl
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

STATE_DIR = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "dotfiles/tabs"
SESSION = "main"
KEEP = 5
CLOSED = STATE_DIR / "closed.json"
CLOSED_KEEP = 20
DELAY = 1.5
SCREEN_LINES = 2000
SHELLS = ("zsh", "-zsh", "bash", "sh")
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
              "#{pane_current_path}", "#{@agent_cli}", "#{@agent_session}", "#{pane_id}",
              "#{pane_current_command}", "#{history_size}", "#{@prompt_row}"]
    rows = tmux("list-panes", "-s", "-t", "=" + SESSION, "-F", SEP.join(fields)).splitlines()
    windows = {}
    panes = {}
    for row in rows:
        index, active, name, pane_active, cwd, cli, session, pane, command, history, prompt = row.split(SEP)
        tab = windows.setdefault(index, {"name": name, "active": active == "1"})
        # One tab per window: an agent pane wins, otherwise the active pane.
        if "cli" in tab or (pane_active != "1" and not cli):
            continue
        tab["cwd"] = cwd
        panes[index] = (pane, command, history, prompt)
        if cli in RESUME:
            tab["cli"] = cli
            if SESSION_ID.fullmatch(session):
                tab["session"] = session
    for index, tab in windows.items():
        if "cli" not in tab and index in panes:
            screen = capture(*panes[index])
            if screen:
                tab["screen"] = screen
    return [windows[k] for k in sorted(windows, key=int)]


def capture(pane, command, history, prompt):
    # A shell tab's output, to print again when it's restored. At a prompt,
    # stop where the prompt starts (zsh records that row before drawing it),
    # so the restored tab shows one prompt, not two.
    end = []
    if command in SHELLS and prompt.isdigit() and history.isdigit():
        row = int(prompt) - int(history) - 1
        if row < -int(history):
            return ""  # Nothing printed above the prompt.
        end = ["-E", str(row)]
    try:
        text = tmux("capture-pane", "-p", "-e", "-J", "-S", str(-SCREEN_LINES), *end, "-t", pane)
    except subprocess.CalledProcessError:
        return ""
    lines = text.rstrip().splitlines()
    while lines and not lines[0].strip():
        lines.pop(0)
    return "\n".join(lines[-SCREEN_LINES:])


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
    write_state()


def write_state():
    path = server_file()
    tabs = remember_closed(path)
    # A temp file per writer: a flush and a reopen can save at the same moment.
    with tempfile.NamedTemporaryFile("w", dir=STATE_DIR, suffix=".tmp", delete=False) as tmp:
        json.dump({"saved": int(time.time()), "tabs": tabs}, tmp, indent=1)
    os.replace(tmp.name, path)
    prune(path)


def prune(current):
    # Keep the newest saves that can be restored. Shell-only saves never are,
    # so they must not push the last conversations out.
    kept = 0
    for old in states():
        if old == current:
            continue
        try:
            useful = any(t.get("cli") for t in load(old))
        except (OSError, ValueError):
            useful = False
        if useful and kept < KEEP:
            kept += 1
        else:
            old.unlink(missing_ok=True)


def remember_closed(path):
    # Conversations in the previous save but not this one were closed, either
    # with their tab or by exiting the CLI. Keep them, newest last, for reopen.
    # Only add ones not yet recorded: `closed` records tabs the moment they
    # close, and that order must survive the later, batched save. The snapshot
    # is taken under the lock, so closes a moment apart stay in order.
    with state_lock("closed"):
        tabs = snapshot()
        try:
            previous = load(path)
        except (OSError, ValueError):
            return tabs
        still_open = {t.get("session") for t in tabs}
        gone = [t for t in previous if t.get("session") and t["session"] not in still_open]
        before = load_closed()
        closed = [t for t in before if t["session"] not in still_open]
        known = {t["session"] for t in closed}
        closed = (closed + [dict(t, active=False) for t in gone if t["session"] not in known])[-CLOSED_KEEP:]
        if closed != before:
            CLOSED.write_text(json.dumps(closed, indent=1))
        return tabs


def state_lock(name):
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    lock = open(STATE_DIR / f"{name}.lock", "w")
    fcntl.flock(lock, fcntl.LOCK_EX)
    return lock


def closed_now():
    # Called as each tab closes or its CLI exits, so quick closes are stacked
    # in close order.
    remember_closed(server_file())
    save()


def load_closed():
    try:
        return json.loads(CLOSED.read_text())
    except (OSError, ValueError):
        return []


def reopen():
    # Save now: a tab closed a moment ago may still be waiting on the delayed save.
    write_state()
    open_sessions = set(tmux("list-panes", "-s", "-t", "=" + SESSION, "-F", "#{@agent_session}").split()) - {""}
    with state_lock("closed"):
        closed = load_closed()
        while closed:
            tab = closed.pop()
            if tab["session"] not in open_sessions:
                break
        else:
            tmux("display-message", "No closed conversations to reopen")
            return
        CLOSED.write_text(json.dumps(closed, indent=1))
    tmux("select-window", "-t", open_tab(tab))


def mtime(path):
    try:
        return path.stat().st_mtime
    except OSError:
        return 0  # Pruned by another save meanwhile.


def states():
    return sorted(STATE_DIR.glob("tabs-*.json"), key=mtime, reverse=True)


def load(path):
    return json.loads(Path(path).read_text()).get("tabs", [])


def age(seconds):
    for unit, size in (("d", 86400), ("h", 3600), ("m", 60)):
        if seconds >= size:
            return f"{seconds // size}{unit} ago"
    return "just now"


def list_states():
    # Only states with an agent tab are worth offering, and not an older one
    # whose conversations all appear in a newer one (a server that saved its
    # tabs again after a restore, say).
    now = time.time()
    shown = set()
    for path in states():
        try:
            tabs = load(path)
            saved = path.stat().st_mtime
        except (OSError, ValueError):
            continue
        agents = [t for t in tabs if t.get("cli")]
        sessions = {t["session"] for t in agents if t.get("session")}
        if not agents or (sessions and sessions <= shown):
            continue
        shown |= sessions
        count = f"{len(tabs)} tab" + ("s" if len(tabs) != 1 else "")
        agent_count = f"{len(agents)} agent" + ("s" if len(agents) != 1 else "")
        print(f"{age(int(now - saved))} · {count} · {agent_count}\t{path}")


# The tab bar's logos (ghostty/AgentTabs.ttf) and colors.
LOGOS = {"claude": "\033[38;5;209m\U000F5011", "codex": "\033[38;2;78;91;255m\U000F5000",
         "agy": "\033[38;5;183m\U000F5012"}


def preview(path):
    try:
        tabs = load(path)
    except (OSError, ValueError):
        print("This save can't be read.")
        return
    home = str(Path.home())
    for tab in tabs:
        logo = LOGOS.get(tab.get("cli"), "\033[38;5;246m\U000F5013")
        cwd = tab.get("cwd") or ""
        cwd = "~" + cwd[len(home):] if cwd == home or cwd.startswith(home + "/") else cwd
        name = f"\033[1m{tab.get('name')}\033[22m" if tab.get("active") else tab.get("name")
        mark = "\033[38;5;81m▸\033[0m" if tab.get("active") else " "
        print(f"{mark} {logo}\033[0m  {name}  \033[2m{cwd}\033[0m")


def resume_command(tab):
    # The leading space keeps it out of shell history (HIST_IGNORE_SPACE).
    cli = tab["cli"]
    if tab.get("session"):
        return f" DOTFILES_RESTORE=resume {cli} {RESUME[cli]} {tab['session']}"
    return f" DOTFILES_RESTORE=1 {cli}"


def open_tab(tab):
    cwd = tab.get("cwd") if os.path.isdir(tab.get("cwd") or "") else str(Path.home())
    env = []
    if tab.get("screen") and tab.get("cli") not in RESUME:
        # The new shell prints this before its first prompt, then deletes it.
        screens = STATE_DIR / "screens"
        screens.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile("w", dir=screens, suffix=".ansi", delete=False) as f:
            f.write(tab["screen"] + "\033[0m\n")
        env = ["-e", "DOTFILES_SCREEN=" + f.name]
    wid, pane = tmux("new-window", "-d", "-P", "-F", "#{window_id} #{pane_id}", "-t", "=" + SESSION + ":",
                     *env, "-n", tab.get("name") or "zsh", "-c", cwd).split()
    if tab.get("cli") in RESUME:
        if tab.get("session"):
            # Saved right away, before the CLI starts, so closing it can be undone.
            tmux("set", "-pq", "-t", pane, "@agent_cli", tab["cli"],
                 ";", "set", "-pq", "-t", pane, "@agent_session", tab["session"])
        # Keep the saved name through the shell's first prompt.
        tmux("set", "-wq", "-t", wid, "@dotfiles_restore_keep_name", "1")
        # zsh reads typed input once it starts, so no readiness wait is needed.
        tmux("send-keys", "-t", wid, "-l", resume_command(tab))
        tmux("send-keys", "-t", wid, "Enter")
    return wid


def restorable(path):
    try:
        return any(t.get("cli") for t in load(path))
    except (OSError, ValueError):
        return False


def restore(path=None, fresh=False):
    if path is None:
        # This server's own save only lists tabs that are already open.
        current = server_file()
        candidates = [p for p in states() if p != current and restorable(p)]
        if not candidates:
            tmux("display-message", "No saved tabs to restore")
            return
        path = candidates[0]
    try:
        tabs = load(path)
    except (OSError, ValueError):
        tmux("display-message", "Saved tabs could not be read")
        return
    rows = tmux("list-panes", "-s", "-t", "=" + SESSION, "-F",
                SEP.join(["#{window_id}", "#{@agent_session}", "#{pane_current_command}", "#{session_windows}"])).splitlines()
    open_sessions = {r.split(SEP)[1] for r in rows} - {""}
    # At startup the new session holds one idle shell; replace it. A running
    # session's last shell may hold your work, so never touch it.
    bootstrap = None
    if fresh and len(rows) == 1:
        # Whatever it runs right now: its prompt hooks call tmux and python.
        wid, sess, _, _ = rows[0].split(SEP)
        if not sess:
            bootstrap = wid
    active = None
    created = 0
    for tab in tabs:
        if tab.get("session") in open_sessions:
            continue
        # Into a running session, only reopen conversations. Shell tabs and
        # unsaved chats can't be matched, so they would only duplicate.
        if not fresh and not tab.get("session"):
            continue
        wid = open_tab(tab)
        if tab.get("session"):
            open_sessions.add(tab["session"])
        created += 1
        if tab.get("active"):
            active = wid
    if bootstrap and created:
        tmux("kill-window", "-t", bootstrap)
    if active:
        tmux("select-window", "-t", active)
    # Save now, so a tab closed in the next moment is still known to reopen.
    write_state()


def project(path, cache):
    # A tab's project: its git repository (worktrees count as their main
    # repository), otherwise its folder.
    if path not in cache:
        try:
            common = subprocess.run(["git", "-C", path, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                    capture_output=True, text=True, timeout=2).stdout.strip()
        except (OSError, subprocess.TimeoutExpired):
            common = ""
        root = str(Path(common).parent) if common.endswith("/.git") else path
        cache[path] = (root, "~" if root == str(Path.home()) else Path(root).name or root)
    return cache[path]


def group():
    # Groups keep the order of their first tab; tabs keep their order within a
    # group. move-window, unlike swap-window, leaves the selected tab selected.
    with state_lock("group"):
        rows = tmux("list-panes", "-s", "-t", "=" + SESSION, "-F",
                    SEP.join(["#{window_index}", "#{window_id}", "#{pane_active}",
                              "#{pane_current_path}", "#{@agent_cli}", "#{@tab_group}"])).splitlines()
        windows = {}
        for row in rows:
            index, wid, pane_active, path, cli, label = row.split(SEP)
            w = windows.setdefault(wid, {"index": int(index), "label": label})
            # The agent pane decides, otherwise the active pane.
            if cli or (pane_active == "1" and "agent" not in w):
                w["path"] = path
                if cli:
                    w["agent"] = True
        cache = {}
        order = sorted(windows, key=lambda wid: windows[wid]["index"])
        groups = {}
        for wid in order:
            groups.setdefault(project(windows[wid].get("path") or str(Path.home()), cache)[0], []).append(wid)
        wanted = [wid for members in groups.values() for wid in members]
        for previous, wid in zip(wanted, wanted[1:]):
            current = sorted(windows, key=lambda w: windows[w]["index"])
            if current.index(wid) != current.index(previous) + 1:
                tmux("move-window", "-a", "-s", wid, "-t", previous)
                for w, i in zip(*[iter(tmux("list-windows", "-t", "=" + SESSION, "-F",
                                            "#{window_id} #{window_index}").split())] * 2):
                    windows[w]["index"] = int(i)
        # Label each group's first tab, once there is more than one project.
        for root, members in groups.items():
            label = project(windows[members[0]].get("path") or str(Path.home()), cache)[1] if len(groups) > 1 else ""
            for wid in members:
                want = label if wid == members[0] else ""
                if windows[wid]["label"] != want:
                    if want:
                        tmux("set", "-wq", "-t", wid, "@tab_group", want)
                    else:
                        tmux("set", "-wuq", "-t", wid, "@tab_group")


if __name__ == "__main__":
    command, args = (sys.argv[1], sys.argv[2:]) if len(sys.argv) > 1 else ("", [])
    try:
        if command == "save":
            save()
        elif command == "flush" and len(args) == 1:
            flush(args[0])
        elif command == "list":
            list_states()
        elif command == "preview" and len(args) == 1:
            preview(*args)
        elif command == "closed" and not args:
            closed_now()
        elif command == "restore" and len([a for a in args if a != "--fresh"]) <= 1:
            # Serialize the open-session check through publishing the new pane IDs.
            with state_lock("open"):
                restore(*[a for a in args if a != "--fresh"], fresh="--fresh" in args)
        elif command == "group" and not args:
            group()
        elif command == "reopen" and not args:
            with state_lock("open"):
                reopen()
        else:
            sys.exit(__doc__)
    except subprocess.CalledProcessError:
        sys.exit(1)  # No server or no main session: nothing to save or restore into.
