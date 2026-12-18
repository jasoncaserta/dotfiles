"""Synthetic captures and foreground changes, no real agent or server."""
import contextlib
import io
from unittest.mock import patch

import tabs


def empty(cli, text):
    with patch.object(tabs, "tmux", return_value=text):
        result = tabs.screen("%1", cli)
    return result is not None and not result[0]


assert empty("claude", "────\n❯ \x1b[2mplaceholder\x1b[0m\n────")
assert empty("agy", "────\n> \n────")
assert empty("codex", "› \n\n  ? for shortcuts")
for cli, marker in (("claude", "❯"), ("agy", ">"), ("codex", "›")):
    for draft in ("\x1b[38;2;124;125;126mhello", "\x1b[38;5;2mhello", "\n  more work", "work\n" + marker):
        line = marker + " " + draft
        assert not empty(cli, line if cli == "codex" else "────\n" + line + "\n────")
assert not empty("codex", "› \n\n  review gpt-5 changes")
assert not empty("claude", "❯ ")

job = ("%1", "@1", "123", "claude", "session", "/cli old", 456)
expected = "@1 1 123 claude claude session 1 /cli old"
with patch.object(tabs, "tmux", return_value=expected) as tmux, patch.object(tabs, "foreground", return_value=456):
    assert tabs.same_job(*job)
    for field in ("session", "claude", "/cli old", "123"):
        tmux.return_value = expected.replace(field, "changed")
        assert not tabs.same_job(*job)
with patch.object(tabs, "tmux", return_value=expected), patch.object(tabs, "foreground", return_value=789):
    assert not tabs.same_job(*job)

with patch.object(tabs, "tmux") as tmux, patch.object(tabs, "installed", return_value="new"), \
        patch.object(tabs.os, "access", return_value=True), patch.object(tabs, "same_job", side_effect=[True, False]), \
        patch.object(tabs, "why_not", return_value=""), patch.object(tabs, "wait", side_effect=[False, True, False]), \
        contextlib.redirect_stdout(io.StringIO()) as log:
    tabs.restart(*job, "/cli new")
    assert [call.args[-1] for call in tmux.call_args_list if call.args[0] == "send-keys"] == ["C-c"]
    assert "couldn't verify" in log.getvalue() and "launched updated" not in log.getvalue()

# A new turn or approval after the first Ctrl+C must suppress the second.
for state in ("running", "approval", "question", "", "unknown"):
    with patch.object(tabs, "option", return_value=state):
        assert tabs.why_not("%1", "@1", 456, "claude", exiting=True) == "busy"
