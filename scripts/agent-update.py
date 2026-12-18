"""Check each CLI hourly. launchd retries held and failed checks every ten minutes."""
import fcntl
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

import tabs

STATE = tabs.STATE_DIR.parent
CASKS = {"claude": ["claude-code@latest", "claude-code"], "codex": ["codex"]}


def log(message):
    print(time.strftime("%F %T"), message, flush=True)


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def server_running():
    try:
        tabs.tmux("has-session")
        return True
    except subprocess.CalledProcessError as e:
        # Only an absent server means there's no work to interrupt.
        if e.stderr.startswith("no server running on ") or (
                e.stderr.startswith("error connecting to ") and "(No such file or directory)" in e.stderr):
            return False
        raise


def update(cli, installed):
    if cli == "agy":
        if not shutil.which("agy"):
            return True
        before = run("agy", "--version")
    else:
        casks = [c for c in CASKS[cli] if c in installed]
        if not casks:
            return True
        # With named casks Homebrew exits 1 when updates exist. Accept
        # that only with a clean list of names from this exact query.
        result = subprocess.run(["brew", "outdated", "--cask", "--quiet", *casks],
                                text=True, capture_output=True)
        outdated = result.stdout.splitlines()
        if not set(outdated).issubset(casks):
            raise ValueError(f"unexpected brew outdated output: {result.stdout!r}")
        if not (result.returncode == 1 and outdated and not result.stderr.strip()):
            result.check_returncode()
        if not outdated:
            return True

    # Check immediately before replacing files. An inspection error must
    # propagate to the caller so it doesn't record a successful check.
    if server_running() and tabs.any_busy(cli):
        return False
    if cli == "agy":
        run("agy", "update")
        after = run("agy", "--version")
        if before != after:
            log(f"agy: {before} -> {after}")
    else:
        log(f"upgrading: {' '.join(outdated)}")
        subprocess.run(["brew", "upgrade", "--cask", *outdated], check=True)
    return True


def stable_claude():
    # macOS keys privacy permissions to the file path. Replace by rename
    # so an existing Claude process can keep using the old file.
    stable = Path.home() / ".local/share/dotfiles/bin"
    source = Path(run("brew", "--prefix")) / "bin/claude"
    if not source.is_symlink():
        return
    source = source.resolve(strict=True)
    marker = stable / ".claude-source"
    if os.access(stable / "claude", os.X_OK) and marker.exists() and marker.read_text().strip() == str(source):
        return
    stable.mkdir(parents=True, exist_ok=True)
    tmp = stable / ".claude.new"
    subprocess.run(["cp", str(source), str(tmp)], check=True)
    tmp.replace(stable / "claude")
    marker.write_text(str(source) + "\n")
    log(f"claude: now runs from {stable}/claude ({source.parent})")


def check(mode):
    os.environ.update(HOMEBREW_NO_AUTO_UPDATE="1", HOMEBREW_NO_INSTALL_CLEANUP="1", HOMEBREW_NO_ENV_HINTS="1")
    due = {}
    for cli in [*CASKS, "agy"]:
        stamp = STATE / f"agent-update.{cli}.last"
        if "--now" in sys.argv or not stamp.exists() or time.time() - stamp.stat().st_mtime >= 3600:
            stamp.unlink(missing_ok=True)  # A failed --now should retry even after a recent success.
            due[cli] = stamp

    failed = False
    installed = set()
    if due.keys() & CASKS.keys():
        try:
            installed = set(run("brew", "list", "--cask", "-1").splitlines())
            if any(installed.intersection(CASKS[c]) for c in due if c in CASKS):
                run("brew", "update", "--quiet")
        except (OSError, subprocess.CalledProcessError) as e:
            log(f"brew check failed: {e}")
            failed = True
            for cli in CASKS:
                due.pop(cli, None)

    for cli, stamp in due.items():
        try:
            if update(cli, installed):
                stamp.touch()
        except (OSError, ValueError, subprocess.CalledProcessError) as e:
            log(f"{cli} upgrade deferred: {e}")
            failed = True

    try:
        stable_claude()
    except (OSError, subprocess.CalledProcessError) as e:
        log(f"Claude copy failed: {e}")
        failed = True
    if mode == "refresh" and server_running():
        with tabs.state_lock("open"):
            tabs.refresh()
    return int(failed)


def main():
    config = Path.home() / ".config/dotfiles/agent-update-mode"
    mode = config.read_text().strip() if config.exists() else "refresh"
    if mode == "off":
        return 0
    if mode not in ("upgrade", "refresh"):
        sys.exit(f"Unknown agent-update-mode: {mode}")
    STATE.mkdir(parents=True, exist_ok=True)
    # Keep the file in place. The kernel releases the lock even on a crash.
    with (STATE / "agent-update.flock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return 0
        return check(mode)


if __name__ == "__main__":
    sys.exit(main())
