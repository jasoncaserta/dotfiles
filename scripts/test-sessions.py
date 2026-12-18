"""Exercise persistence failures with disposable state and no tmux client."""
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

import tabs


with TemporaryDirectory() as tmp:
    state = Path(tmp) / "tabs"
    state.mkdir()
    closed = state / "closed.json"
    closed.write_text('[{"shell":"1:@1"}]')
    closed.chmod(0o644)
    with patch.multiple(tabs, STATE_DIR=state, CLOSED=closed):
        with tabs.state_lock("closed"):
            assert state.stat().st_mode & 0o777 == 0o700
            assert closed.stat().st_mode & 0o777 == 0o600
            try:
                tabs.write_json(closed, [object()])
            except TypeError:
                pass
            assert tabs.load_closed() == [{"shell": "1:@1"}]
            assert not list(state.glob("*.tmp"))
        with patch.object(tabs, "tmux", return_value=""), patch.object(tabs, "write_state"), \
                patch.object(tabs, "open_tab", side_effect=OSError):
            try:
                tabs.reopen()
            except OSError:
                pass
            assert tabs.load_closed() == [{"shell": "1:@1"}]
        with patch.object(tabs, "tmux", side_effect=["", OSError()]):
            try:
                tabs.open_tab({"screen": "private"})
            except OSError:
                pass
            assert not list((state / "screens").iterdir())
        closed.write_text("truncated")
        assert tabs.load_closed() == []
        old = state / "tabs-1.json"
        tabs.write_json(old, {"tabs": [{"name": "shell"}]})
        assert tabs.load(old) == [{"name": "shell"}]
        for data in ([], {"tabs": [{"position": -2}]}, {"schema_version": 2}, {"tabs": [{"cli": "agy", "session": "invalid"}]}):
            tabs.write_json(old, data)
            try:
                tabs.load(old)
            except ValueError:
                continue
            raise AssertionError(data)
        tabs.prune(state / "tabs-2.json")
        assert old.exists()
