"""Test agent-update with stand-in commands, an empty home and no real server."""
import fcntl
from pathlib import Path
import subprocess
import tempfile

scripts = Path(__file__).resolve().parent
with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp)
    env = dict(HOME=tmp, PATH=f"{tmp}:/usr/bin:/bin", XDG_STATE_HOME=tmp, DOTFILES_REFRESH_QUIET="0")
    state = home / "dotfiles"
    config = home / ".config/dotfiles/agent-update-mode"
    config.parent.mkdir(parents=True)
    trace = home / "trace"

    def fake(name, script):
        exe = home / name
        exe.write_text('#!/bin/bash\necho "' + name + ' $*" >> "$HOME/trace"\n' + script)
        exe.chmod(0o700)

    fake("brew", """
case $1 in
  list) printf 'claude-code@latest\\ncodex\\n' ;;
  --prefix) echo "$HOME" ;;
  update) [[ $FAIL != update ]] ;;
  outdated)
    [[ $FAIL != outdated ]] || exit 1
    [[ $FAIL != other ]] || echo unrelated
    [[ $FAIL != error ]] || echo "failed" >&2
    echo "$4"; exit 1 ;;
  upgrade) [[ $FAIL != "$3" ]] ;;
esac
""")
    fake("agy", '[[ $1 != update || $FAIL != agy ]]')
    fake("ps", '[[ $FAIL != ps ]] || exit 1; if [[ $1 == -A ]]; then echo "22 $CHILD"; else echo 22; fi')
    fake("tmux", r"""
case $1 in
  has-session)
    if [[ $ABSENT ]]; then echo 'no server running on /tmp/test' >&2; exit 1; fi ;;
  list-panes)
    [[ $FAIL != inspect ]] || exit 1
    printf '%%1\037@1\03711\037codex\037\037\n' ;;
  display-message)
    case $* in
      *window_activity*) [[ $FAIL == activity ]] || echo 1 ;;
      *agent_state*) echo "${STATUS-done}" ;;
      *agent_subs*) echo "$SUBS" ;;
    esac ;;
esac
""")

    def run(*args, status=0, **flags):
        trace.write_text("")
        result = subprocess.run(["/bin/bash", scripts / "agent-update.sh", *args],
                                env=dict(env, **flags), capture_output=True, text=True)
        assert result.returncode == status, result
        return trace.read_text()

    config.write_text("off")
    assert run("--now") == ""
    config.write_text("upgrade")
    (home / "bin").mkdir()
    fake("claude-v1", "exit 0")
    (home / "bin/claude").symlink_to(home / "claude-v1")
    first = run(SUBS="child")
    stable = home / ".local/share/dotfiles/bin/claude"
    assert stable.read_bytes() == (home / "claude-v1").read_bytes() and not stable.is_symlink()
    assert "upgrade --cask claude-code@latest" in first and "agy update" in first
    assert "upgrade --cask codex" not in first and not (state / "tabs").exists()
    assert "upgrade" not in run(STATUS="")
    second = run(CHILD="/bin/zsh")
    assert "upgrade" not in second and "claude-code@latest" not in second and "agy update" not in second
    for failure in ["update", "outdated", "other", "error", "activity", "inspect", "ps"]:
        assert "upgrade" not in run(FAIL=failure, status=1)
    assert "upgrade --cask codex" in run(FAIL="codex", status=1)
    assert "upgrade --cask codex" in run(ABSENT="1")
    assert "brew update" not in run()
    run("--now", FAIL="agy", status=1)
    retry = run()
    assert "agy update" in retry and "brew update" not in retry
    with (state / "agent-update.flock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        assert run("--now") == ""
    config.unlink()
    run()
    assert (state / "tabs/open.lock").exists()
    for sub, failure, expected in [("child", "", 0), ("", "", 1), ("", "inspect", 2)]:
        result = subprocess.run(["python3", "-B", scripts / "tabs.py", "busy", "codex"],
                                env=dict(env, SUBS=sub, FAIL=failure))
        assert result.returncode == expected, result
