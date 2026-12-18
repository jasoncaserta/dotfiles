"""Translate agent lifecycle hooks into tmux window state. Never print hook output."""
import contextlib
import fcntl
import itertools
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
GENERIC = {"claude", "codex", "agy", "gemini", "antigravity", "zsh", "bash", ""}
ALERTS = {"approval": "needs approval", "question": "has a question",
          "error": "turn failed", "done": "finished"}
CLI = {"Claude": "claude", "Codex": "codex", "Antigravity": "agy"}
# Seconds without output before a Claude tab without its busy hint counts as stopped.
QUIET_SECONDS = 3
SESSION_ID = re.compile(r"[\da-fA-F]{8}(?:-[\da-fA-F]{4}){3}-[\da-fA-F]{12}", re.ASCII)
FILLER = set("a an the it to in on for of and with my our this that is are can could "
             "would you please help me i want need like lets let us how do we why "
             "there something what about just investigate check look into issue "
             "so not isnt doesnt from when thing think still really".split())


# The spinner's control-mode connection, while it runs. Other tools that look
# for a client must skip it: #{client_control_mode} is 1.
control = None
NOT_CONTROL = "#{!=:#{client_control_mode},1}"
SPIN = 'python3 "$DOTFILES_DIR/scripts/agent-tab.py" spin'


class Control:
    """One tmux connection that takes many commands. Starting a tmux client for
    each spinner frame cost about 20% of a CPU core; this costs almost none."""

    def __init__(self):
        self.proc = subprocess.Popen(
            ["tmux", "-C", "attach", "-f", "no-output,ignore-size"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, errors="replace", bufsize=1)
        self.reply(["attach"])  # tmux answers the attach first, with an empty block.

    def run(self, args):
        words = []
        for a in args:
            if a == ";":
                words.append(";")  # Command separator, as on the command line.
            elif "'" not in a:
                words.append("'" + a + "'")
            else:
                words.append('"' + re.sub(r'([\\"$~])', r"\\\1", a) + '"')
        self.proc.stdin.write(" ".join(words) + "\n")
        # Each command on the line gets its own reply.
        return "\n".join(filter(None, [self.reply(args) for _ in range(args.count(";") + 1)]))

    def reply(self, args):
        out, end = [], None
        for line in self.proc.stdout:
            line = line.rstrip("\n")
            if end is None:
                if line.startswith("%begin "):
                    end = line.split(" ", 1)[1]  # Matches its %end or %error line.
            elif line in ("%end " + end, "%error " + end):
                if line.startswith("%error"):
                    raise subprocess.CalledProcessError(1, ["tmux", *args], "\n".join(out))
                return "\n".join(out)
            else:
                out.append(line)
        raise OSError("tmux control connection closed")

    def close(self):
        try:
            self.proc.stdin.close()
            self.proc.wait(timeout=2)
        except (OSError, subprocess.TimeoutExpired):
            self.proc.kill()


def tmux(*args):
    if control:
        return control.run(args).rstrip("\n")
    return subprocess.check_output(["tmux", *args], text=True).rstrip("\n")


def title(prompt):
    # Extract a few local keywords. Don't copy pasted commands, URLs or credentials.
    for line in prompt.splitlines():
        line = line.strip()
        if not line or line.startswith(("/", "<", "`", "$", "@", "#", "{", ">", "http")):
            continue
        if re.search(r"(?i)\b(password|token|secret|api[ _-]?key|bearer|credential)\b|=", line):
            return ""
        line = re.sub(r"\S*(?:[:/@\\]|\d{6}|\w{22})\S*|`[^`]*`", "", line[:512])
        line = re.sub("[’']", "", line)
        pr = re.search(r"(?i)\b(?:pr|pull request)\s*#?(\d+)\b", line)
        if pr:
            return ("Review " if "review" in line.lower() else "") + "PR " + pr[1]
        words = [w for w in re.findall(r"[^\W_][\w-]*", line) if w.lower() not in FILLER]
        if len(words) >= 3 and words[0].lower() in {"fix", "add", "update", "change", "make",
                                                    "review", "modernize"}:
            words.pop(0)
        words = words[:3]
        while len(words) > 1 and len(" ".join(words)) > 21:
            words.pop()
        result = " ".join(words)[:21]
        if len(result) >= 3 and result.lower() not in GENERIC | {"hello", "hey", "yes", "sure", "continue", "thanks"}:
            return result if any(c.isupper() for c in words[0]) else result[0].upper() + result[1:]
    return ""


def first_prompt(agent, session, data):
    # Read the conversation's first user prompt from the CLI's local history.
    home = Path.home()
    if agent == "Claude":
        path = data.get("transcript_path")
        paths = [Path(path)] if isinstance(path, str) else list(home.glob(f".claude/projects/*/{session}.jsonl"))
        for path in paths[:1]:
            with open(path) as f:
                for line in f:
                    d = json.loads(line)
                    if d.get("type") != "user" or d.get("isMeta"):
                        continue
                    content = d.get("message", {}).get("content")
                    if isinstance(content, list):
                        content = next((c.get("text") for c in content if c.get("type") == "text"), None)
                    if isinstance(content, str) and not content.lstrip().startswith("<"):
                        return content
    elif agent == "Codex":
        path = data.get("transcript_path")
        paths = [Path(path)] if isinstance(path, str) else list(home.glob(f".codex/sessions/*/*/*/rollout-*-{session}.jsonl"))
        for path in paths[:1]:
            with open(path) as f:
                for line in f:
                    p = json.loads(line).get("payload") or {}
                    if p.get("type") != "message" or p.get("role") != "user":
                        continue
                    for c in p.get("content") or []:
                        text = c.get("text") or ""
                        # Skip the AGENTS.md and environment blocks Codex injects.
                        if c.get("type") == "input_text" and not text.lstrip().startswith(("#", "<")):
                            return text
    elif agent == "Antigravity":
        with open(home / ".gemini/antigravity-cli/history.jsonl") as f:
            for line in f:
                d = json.loads(line)
                if d.get("conversationId") == session and isinstance(d.get("display"), str):
                    return d["display"]
    return ""


def name_resumed(pane, agent, session, data):
    # Name tabs for conversations resumed by hand. Keep snapshot-restored names.
    if os.environ.get("DOTFILES_RESTORE"):
        return
    win, name = tmux("display-message", "-p", "-t", pane, "#{window_id}|#{window_name}").split("|", 1)
    if name.lower() not in GENERIC and data.get("source") != "resume":
        return
    label = title(first_prompt(agent, session, data))
    if label and label != name:
        tmux("rename-window", "-t", win, label)


def prepare_footer(text):
    # Codex pads the space above its input box with blank rows. Count text lines only.
    lines = [line for line in text.splitlines() if line.strip()]
    return "\n".join(lines[-14:]).lower()


def screen_footer(pane):
    return prepare_footer(tmux("capture-pane", "-p", "-t", pane))


def screen_event(footer, agent):
    # Codex 0.178 approval_overlay.rs: a decision list and its confirmation hint.
    # https://github.com/openai/codex/blob/rust-v0.178.0/codex-rs/tui/src/bottom_pane/approval_overlay.rs
    if (agent == "Codex"
            and re.search(r"(?m)^[ \t›]*\d+\. (?:yes, |no, |decline and continue\b)", footer)
            and re.search(r"(?m)^[ \t]*press \S+ to confirm or \S+ to cancel\b[^\n]*\Z", footer)):
        return "approval"
    # Codex can keep working after the async question tool has returned.
    # Match the queue UI, never a question mark in the conversation.
    if agent == "Codex" and re.search(
            r"(?m)^[ \t•·]*queued follow-up inputs[ \t]*\n"
            r"[ \t]*\?[ \t]+[1-9]\d* questions?\b[^\n]*\n"
            r"[ \t]*\S+ to answer\b", footer):
        return "question"
    if agent == "Antigravity":
        # The last divider separates the live controls from conversation text.
        # Short panes may show only the key hints, without a divider.
        dialog = re.split(r"(?m)^[ \t]*─{3,}[ \t]*$", footer)[-1]
        # Key hints from Herdr: https://github.com/herdrdev/herdr/blob/fc0f99a5c54e40e60270c4f91c20ebaef03bb924/distribution/agent-detection/antigravity.toml
        hints = "\n".join(dialog.splitlines()[-2:])
        if "navigate · tab amend" in hints:
            return "approval"
        if "navigate · enter select · esc skip" in hints:
            return "question"
        if re.search(r"would you like to (?:run|allow|apply)|approval required|"
                     r"allow (?:once|this time|for this task)|always (?:allow|proceed)|permission required", dialog):
            return "approval"
        if re.search(r"(?:enter to (?:submit|select)|esc to cancel).*(?:tab to|arrow keys|skip question)", dialog):
            return "question"
    # An earlier failure can stay on screen while a new turn shows its busy hint.
    if not re.search(r"esc to (?:interrupt|cancel)", footer) and re.search(r"(?m)^\s*[■⚠✗×! ]* *(?:you.ve hit your usage limit|quota exhausted|"
                 r"rate limit exceeded|error generating response|conversation failed|"
                 r"unexpected status (?:401|403|429|5\d\d))", footer):
        return "error"
    return ""


def codex_finished(pane, since, paths):
    # /review can skip Stop. A background terminal can also replace the
    # "Worked for" line, so check the current conversation's last event.
    session = tmux("display-message", "-p", "-t", pane, "#{@agent_session}")
    if not SESSION_ID.fullmatch(session):
        return False
    if session not in paths:
        home = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")
        path = next(home.glob(f"sessions/*/*/*/rollout-*-{session}.jsonl"), None)
        if not path:
            return False
        paths[session] = path
    try:
        with paths[session].open("rb") as f:
            size = f.seek(0, 2)
            # Its size when this turn was first polled. completed_at counts whole
            # seconds, so a turn that began in the second the last one ended
            # can't tell that record from its own by time; only by what's new.
            start = paths.setdefault((pane, since), size)
            last = json.loads(last_line(f))
        event = last.get("payload") or {}
        return (last.get("type") == "event_msg" and event.get("type") == "task_complete"
                and (event.get("completed_at", 0) > float(since) or size > start))
    except (OSError, ValueError):
        return False  # Missing, or its final record is still being written.


def last_line(f):
    # The file's last line, however long: a final record holds the turn's
    # last message. Read back from the end in growing chunks until it starts.
    pos = f.seek(0, 2)
    data, size = b"", 8192
    while pos:
        step = min(size, pos)
        pos -= step
        f.seek(pos)
        data = f.read(step) + data
        if b"\n" in data.rstrip():
            break
        size *= 2
    return data.rstrip().rsplit(b"\n", 1)[-1]


def stopped(pane, agent, quiet, footer):
    # Claude shows "esc to interrupt" while it works and "esc to cancel" on its
    # prompts. Neither, twice in a row, means it stopped without a hook:
    # Esc, a declined question or a denied permission. A narrow pane can wrap
    # or crowd out the hint, so a pane that printed in the last few seconds
    # (a working Claude redraws its spinner every second) hasn't stopped.
    if re.search(r"esc\s+to\s+(?:interrupt|cancel)", footer):
        quiet.pop(pane, None)
        return False
    if agent != "Claude":
        return re.search(r"interrupted · what should .+ do instead|conversation interrupted", footer) is not None
    if time.time() - int(tmux("display-message", "-p", "-t", pane, "#{window_activity}") or 0) < QUIET_SECONDS:
        quiet.pop(pane, None)
        return False
    quiet[pane] = quiet.get(pane, 0) + 1
    return quiet[pane] >= 2


def spin():
    # One clock across all running tabs. No permanent daemon or per-tab timer.
    global control
    socket = tmux("display-message", "-p", "#{socket_path}")
    with open(socket + ".agent-spin.lock", "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        # Connect only when something spins: attaching a client costs a little.
        if not tmux("list-windows", "-a", "-F", "x", "-f", "#{||:#{m/r:^(running|approval|question)$,#{@agent_state}},#{@agent_subs}}"):
            return
        control = Control()
        try:
            spin_tabs()
        finally:
            control.close()
            control = None


def spin_tabs():
    # Dotfiles Agent Tabs, 16 rotations of the same round-ended arc.
    frames = itertools.cycle(map(chr, range(0xF5001, 0xF5011)))
    poll = 0
    codex_paths = {}
    quiet = {}  # Claude panes seen without a busy or prompt hint, by poll count.
    while True:
        # Waiting tabs are watched too: a denied prompt fires no hook.
        # Only sessions you have open: the spinner's own connection doesn't count.
        seen = set(tmux("list-clients", "-F", "#{session_id}", "-f", NOT_CONTROL).split())
        tabs = tmux("list-windows", "-a", "-F",
                    "#{session_id} #{@agent_pane} #{@agent_name} #{@agent_state} #{?@agent_probe,1,0} "
                    "#{?@agent_since,#{@agent_since},0} #{?@agent_subs,1,0}",
                    "-f", "#{||:#{m/r:^(running|approval|question)$,#{@agent_state}},#{@agent_subs}}",
                    ";", "set", "-gq", "@agent_frame", next(frames))
        tabs = "\n".join(row.split(" ", 1)[1] for row in tabs.splitlines() if row.split(" ", 1)[0] in seen)
        if not tabs:
            return
        if time.monotonic() >= poll:
            for row in tabs.splitlines():
                if len(row.split()) != 6:
                    continue
                pane, agent, state, probed, since, _ = row.split()
                try:
                    if agent == "Shell" or state not in ("running", "approval", "question"):
                        # zsh sets and clears a shell command's state. A tab
                        # spinning only for its subagents has no turn to watch.
                        continue
                    footer = screen_footer(pane)
                    # A new turn starts before its busy hint is drawn, while the
                    # last turn's "Interrupted" notice is still on screen.
                    if time.time() - float(since) > 3 and stopped(pane, agent, quiet, footer):
                        handle(pane, agent, "idle", {}, probe=state)
                        quiet.pop(pane, None)
                        continue
                    # Read the screen only for waits it set itself, never a hook's.
                    if agent == "Claude" or (state != "running" and probed != "1"):
                        continue
                    detected = screen_event(footer, agent)
                    if (agent == "Codex" and state == "running" and not detected
                            and not re.search(r"esc to (?:interrupt|cancel)", footer)
                            and codex_finished(pane, since, codex_paths)):
                        detected = "done"
                    if detected != state and (detected or state != "running"):
                        handle(pane, agent, detected or "running", {}, probe=state)
                except subprocess.CalledProcessError:
                    continue  # Tab closed between list and capture.
            poll = time.monotonic() + 1
        busy = any(row.split()[2:3] == ["running"] or row.endswith(" 1") for row in tabs.splitlines())
        time.sleep(0.065 if busy else 1)


def find_pane(agent, data):
    # The CLI runs outside its pane, so it can't say which tab it is. Match the
    # conversation ID the tab recorded. Otherwise take the one tab of that CLI
    # in the same folder that has no ID yet (a new chat), or, for a Claude
    # background session, any ID: its ID can change while it runs, and the
    # hook that would record the new one can't find the tab either.
    session = data.get("session_id") or data.get("conversationId") or ""
    cli = "#{==:#{@agent_cli}," + CLI[agent] + "}"
    if isinstance(session, str) and SESSION_ID.fullmatch(session):
        panes = tmux("list-panes", "-a", "-F", "#{pane_id}",
                     "-f", "#{&&:" + cli + ",#{==:#{@agent_session}," + session + "}}").splitlines()
        if len(panes) == 1:
            return panes[0]
    cwd = data.get("cwd")
    if isinstance(cwd, str) and cwd:
        panes = [row.split(" ", 1)[0] for row in
                 tmux("list-panes", "-a", "-F", "#{pane_id} #{pane_current_path}",
                      "-f", cli if os.environ.get("CLAUDE_JOB_DIR")
                      else "#{&&:" + cli + ",#{==:#{@agent_session},}}").splitlines()
                 if row.split(" ", 1)[1:] == [os.path.realpath(cwd)] or row.split(" ", 1)[1:] == [cwd]]
        if len(panes) == 1:
            return panes[0]
    return ""


@contextlib.contextmanager
def subagents(pane, agent):
    """The IDs of a tab's running subagents, saved when the block ends.
    Several subagents' hooks can run at once, so only one may edit it."""
    socket = tmux("display-message", "-p", "#{socket_path}")
    with open(socket + ".agent-subs.lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        running = set(tmux("display-message", "-p", "-t", pane, "#{@agent_subs}").split())
        yield running
        if running:
            # The CLI can exit while we reconcile its last Stop. Check ownership
            # in the same tmux queue as the write and undo a late update.
            owner = tmux("set", "-wq", "-t", pane, "@agent_subs", " ".join(sorted(running)),
                         ";", "display-message", "-p", "-t", pane, "#{@agent_cli}")
            if owner != CLI[agent]:
                running.clear()
        if not running:
            tmux("set", "-wuq", "-t", pane, "@agent_subs")


def codex_subagent_done(agent_id):
    # A subagent killed without SubagentStop would hold its tab forever. Its
    # transcript can confirm completion, but may not exist yet when Stop
    # arrives. Keep tracking it until SubagentStop, a later Stop, or exit.
    home = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")
    path = next(home.glob(f"sessions/*/*/*/rollout-*-{agent_id}.jsonl"), None)
    if not path:
        return False
    try:
        with path.open("rb") as f:
            last = json.loads(last_line(f))
    except (OSError, ValueError):
        return False
    return last.get("type") == "event_msg" and (last.get("payload") or {}).get("type") == "task_complete"


def check_subagents(pane, agent, data):
    """At the end of a turn, drop subagents the CLI says are no longer running.
    A subagent killed without its stop hook would otherwise spin forever."""
    with subagents(pane, agent) as running:
        if agent == "Claude":
            # Claude 2.1.352 lists unfinished work in Stop. A background shell
            # isn't a subagent, and a dev server can run for hours.
            listed = {task.get("id") for task in data.get("background_tasks") or []
                      if isinstance(task, dict) and task.get("type") == "subagent"
                      and task.get("status") == "running" and isinstance(task.get("id"), str)}
            running.clear()
            running.update(listed)
        elif agent == "Antigravity":
            if data.get("fullyIdle") is True:  # 1.6.0: nothing of its own runs.
                running.clear()
        else:
            running.difference_update([a for a in running if codex_subagent_done(a)])
    return running


def stop_state(data):
    reason = data.get("terminationReason") or ""
    if reason == "USER_CANCELED":
        return "idle"
    if data.get("error") or reason.startswith(("ERROR", "MAX_")):
        return "error"
    # A completed reply can end in '?' without blocking on user input.
    return "done"


def handle(pane, agent, event, data, probe=None):
    # A subagent's hooks carry the parent's tab. Only its waits, starts and
    # stops matter there: a blocked subagent blocks the whole turn.
    if event == "approval" and data.get("tool_name") == "AskUserQuestion":
        event = "question"  # Claude asks permission to show its own questions.
    sub = data.get("agent_id") or data.get("rootConversationId") not in (None, "", data.get("conversationId"))
    if sub and agent == "Antigravity" and event in ("running", "stop"):
        # Antigravity 1.6.0 has no subagent hooks; a subagent's own turns stand
        # in. A Stop that isn't fullyIdle still waits on its background work.
        if (event == "stop" and data.get("fullyIdle") is False and not data.get("error")
                and data.get("terminationReason") != "USER_CANCELED"):
            return
        event = "substart" if event == "running" else "substop"
        data = dict(data, agent_id=data.get("conversationId"))
    if sub and event not in ("approval", "question", "resume", "substart", "substop"):
        return
    session = data.get("session_id") or data.get("conversationId") or ""
    if not isinstance(session, str) or not SESSION_ID.fullmatch(session):
        session = ""
    if agent == "Codex" and not probe and os.environ.get("DOTFILES_CODEX_PANE") != pane:
        # Older/shared servers inherit an arbitrary pane. Only accept a unique
        # session match, even when the user has switched to a different tab.
        if not session:
            return
        matches = tmux("list-panes", "-a", "-F", "#{pane_id}",
                       "-f", "#{&&:#{==:#{@agent_cli},codex},#{==:#{@agent_session}," + session + "}}").splitlines()
        if len(matches) != 1:
            return
        pane = matches[0]
    owner = tmux("display-message", "-p", "-t", pane, "#{@agent_cli}")
    if not probe and owner != CLI[agent]:
        return  # An exited CLI or one run by the tab's agent.
    if session and not probe and not sub:
        known = tmux("display-message", "-p", "-t", pane, "#{@agent_session}")
        if known != session:
            tmux("set", "-pq", "-t", pane, "@agent_session", session)
            # A new or switched conversation changes what restore should reopen.
            subprocess.Popen([sys.executable, str(HERE / "tabs.py"), "save"],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if event == "session":
        if session and not probe:
            with subagents(pane, agent) as running:
                running.clear()
            name_resumed(pane, agent, session, data)
        return
    info = tmux("display-message", "-p", "-t", pane,
                "#{window_id}|#{@agent_state}|#{@agent_quiet}|#{@agent_probe}|"
                "#{?@agent_since,#{@agent_since},0}|#{window_name}")
    if not info:
        return
    win, previous, quiet, probed, since, name = info.split("|", 5)
    if probe and previous != probe:
        return
    state = event
    if agent == "Codex" and event == "approval" and not probe:
        # PermissionRequest runs before Codex chooses automatic or human review.
        # Keep watching the pane. Only a visible approval dialog warrants an alert.
        # The spinner watches only sessions with Ghostty attached; otherwise
        # a watcher of its own looks for the dialog.
        session_id = tmux("display-message", "-p", "-t", pane, "#{session_id}")
        if session_id not in tmux("list-clients", "-F", "#{session_id}", "-f", NOT_CONTROL).split():
            subprocess.Popen([sys.executable, __file__, "watch", pane], start_new_session=True,
                             stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if previous in ("running", "approval", "question"):
            return
        state = "running"
    elif event == "resume":
        # An unrelated tool can finish while the queued question is still open.
        # Only the footer watcher clears a wait that it detected.
        if previous not in ("approval", "question") or probed == "1":
            return
        state = "running"
    elif event in ("substart", "substop"):
        # The tab spins, dimmed, while any subagent works, even after the turn
        # that started it has ended (tmux.conf: @agent_background).
        agent_id = data.get("agent_id")
        if not isinstance(agent_id, str) or not agent_id:
            return
        # An old child can report after /clear or a switch of conversation.
        # Antigravity sends the child's own conversationId, with its parent
        # in rootConversationId. Never treat the child ID as the parent.
        parent = data.get("rootConversationId") if agent == "Antigravity" else session
        if parent and parent != agent_id:
            current = tmux("display-message", "-p", "-t", pane, "#{@agent_session}")
            if current and parent != current:
                return
        with subagents(pane, agent) as running:
            known = agent_id in running
            (running.add if event == "substart" else running.discard)(agent_id)
        if running:
            tmux("run-shell", "-b", SPIN)
        # Claude and Antigravity start a turn when a subagent finishes, and its
        # Stop alerts. Codex 0.179 doesn't, so its last subagent ends the work.
        if (event == "substart" or not known or running or agent != "Codex"
                or previous in ("running", "approval", "question")):
            return
        state = "done"
        if previous == "done":
            previous = "running"  # Still unread: alert again, as a new turn would.
    elif event == "stop":
        if check_subagents(pane, agent, data):
            tmux("run-shell", "-b", SPIN)
        state = stop_state(data)

    if event == "running" and name.lower() in GENERIC:
        prompt = data.get("prompt") or data.get("lastUserInput")
        label = title(prompt) if isinstance(prompt, str) else ""
        if label:
            tmux("rename-window", "-t", win, label)
    if state == previous:
        return
    # Alert even on the tab you're viewing: a drawer left open isn't watching.
    # The mark and alert clear at your next key or click there (hammerspoon/init.lua).
    tmux("set", "-wq", "-t", win, "@agent_state", state,
         ";", "set", "-wq", "-t", win, "@agent_pane", pane,
         ";", "set", "-wq", "-t", win, "@agent_name", agent,
         ";", "set", "-wq", "-t", win, "@agent_since", str(int(time.time())),
         ";", "set", "-wq", "-t", win, "@agent_probe",
         "1" if probe and state in ("question", "approval") else "0",
         ";", "set", "-wuq", "-t", win, "@needs_attention")
    if state == "running" and not probe:
        tmux("run-shell", "-b", SPIN)
    if previous in ALERTS:
        subprocess.run(["open", "-g", "hammerspoon://dismissNotify?winKey=" + win + "&force=1"])
    if state in ALERTS:
        # Quiet mode still tells Hammerspoon, silently, so your next key or
        # click in the tab clears its mark.
        subprocess.run([str(HERE / "notify.sh"), agent, agent + " " + ALERTS[state], pane],
                       env=dict(os.environ, AGENT_TAB_ALERT="1", AGENT_TAB_SILENT="1" if quiet == "1" else "0"))


def watch_approval(pane, wait=1.0, limit=120):
    # A Codex approval while no Ghostty window is attached: check the screen
    # each second, through Codex's automatic review, for its decision dialog.
    # Stop once the turn moves on or a window attaches (the spinner takes over).
    token = str(time.monotonic_ns())
    tmux("set", "-pq", "-t", pane, "@approval_watch", token)
    for _ in range(limit):
        time.sleep(wait)
        info = tmux("display-message", "-p", "-t", pane, "#{@approval_watch}|#{@agent_state}|#{session_id}")
        current, state, session_id = info.split("|")
        if current != token or state != "running":
            return  # A newer watcher took over, or the turn moved on.
        if session_id in tmux("list-clients", "-F", "#{session_id}", "-f", NOT_CONTROL).split():
            return
        detected = screen_event(screen_footer(pane), "Codex")
        if detected:
            handle(pane, "Codex", detected, {}, probe="running")
            return


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["spin"]:
            spin()
        elif sys.argv[1:2] == ["watch"] and len(sys.argv) == 3 and re.fullmatch(r"%\d+", sys.argv[2]):
            watch_approval(sys.argv[2])
        elif sys.argv[1:2] == ["name"] and len(sys.argv) == 4 and sys.argv[2] in CLI \
                and SESSION_ID.fullmatch(sys.argv[3]) and re.fullmatch(r"%\d+", os.environ.get("TMUX_PANE", "")):
            # Called by the zsh wrapper when a conversation is resumed by hand.
            name_resumed(os.environ["TMUX_PANE"], sys.argv[2], sys.argv[3], {})
        elif len(sys.argv) == 3 and sys.argv[1] in CLI:
            payload = json.load(sys.stdin)
            pane = os.environ.get("TMUX_PANE", "")
            if isinstance(payload, dict) and not re.fullmatch(r"%\d+", pane):
                pane = find_pane(sys.argv[1], payload)
            if isinstance(payload, dict) and pane:
                handle(pane, sys.argv[1], sys.argv[2], payload)
    except (OSError, ValueError, subprocess.CalledProcessError):
        pass  # A closed pane or missing desktop helper must never block the agent.
