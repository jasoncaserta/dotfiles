"""Check the live installation read-only, or exercise install.sh in a new scratch home."""
import json
import os
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
COMMON = {
    ".notify.sh": "scripts/notify.sh",
    ".p10k.zsh": "zsh/p10k.zsh",
    ".claude/CLAUDE.md": "agents/AGENTS.md",
    ".codex/AGENTS.md": "agents/AGENTS.md",
    ".gemini/GEMINI.md": "agents/AGENTS.md",
    "AGENTS.md": "agents/AGENTS.md",
}
LEADER = {
    ".zshrc": "zsh/zshrc",
    ".zprofile": "zsh/zprofile",
    ".tmux.conf": "tmux/tmux.conf",
    ".config/ghostty/config": "ghostty/config",
    ".hammerspoon/init.lua": "hammerspoon/init.lua",
    ".config/git/ignore": "git/gitignore_global",
    ".claude/settings.json": "claude/settings.json",
    ".claude/skills": "claude/skills",
    ".codex/hooks.json": "codex/hooks.json",
    ".codex/config.toml": "codex/config.toml",
    ".codex/rules": "codex/rules",
    ".gemini/settings.json": "gemini/settings.json",
}


def includes(repo):
    return {
        ".zshrc": f'source "{repo}/zsh/zshrc"',
        ".zprofile": 'export PATH="/opt/homebrew/bin:$PATH"',
        ".tmux.conf": f'source-file "{repo}/tmux/tmux.conf"',
        ".config/ghostty/config": f"config-file = {repo}/ghostty/config",
        ".hammerspoon/init.lua": f'dofile("{repo}/hammerspoon/init.lua")',
    }


def check_install(home, repo, leader):
    links = dict(COMMON)
    if leader:
        links.update(LEADER)
    else:
        for dst, line in includes(repo).items():
            assert (home / dst).read_text().splitlines().count(line) == 1, dst
        for line in (repo / "git/gitignore_global").read_text().splitlines():
            assert not line or line in (home / ".config/git/ignore").read_text().splitlines(), line
    for dst, src in links.items():
        path = home / dst
        assert path.is_symlink() and path.exists() and path.samefile(repo / src), f"{path} -> {repo / src}"
    recorded = Path((home / ".config/dotfiles/path").read_text().strip())
    assert recorded.is_absolute() and recorded.samefile(repo), "stale dotfiles path"
    assert (home / "Library/Fonts/DotfilesAgentTabs.ttf").read_bytes() == (repo / "ghostty/AgentTabs.ttf").read_bytes(), "stale tab font"
    assert os.access(home / ".notify.sh", os.X_OK), "notify.sh is not executable"

    # These files may contain unrelated local settings. Check only the managed hooks.
    for dst, src, group in [
        (".claude/settings.json", "claude/settings.json", "hooks"),
        (".codex/hooks.json", "codex/hooks.json", "hooks"),
        (".gemini/config/hooks.json", "gemini/antigravity-hooks.json", "dotfiles-tabs"),
    ]:
        actual = json.loads((home / dst).read_text())[group]
        for event, entries in json.loads((repo / src).read_text())[group].items():
            for entry in entries:
                assert actual[event].count(entry) == 1, f"{dst}: missing or duplicate {event} hook"

    name = "com.local.bigfoot-thru.plist"
    template = (repo / "macos/bigfoot-thru" / name).read_bytes()
    plist = plistlib.loads((home / "Library/LaunchAgents" / name).read_bytes())
    assert plist == plistlib.loads(template.replace(b"__HOME__", os.fsencode(home))), "stale LaunchAgent"
    assert plist["Label"] == name[:-6] and plist["KeepAlive"] and plist["RunAtLoad"], name
    binary = home / ".local/bin/bigfoot-thru"
    assert plist["ProgramArguments"] == [str(binary)] and os.access(binary, os.X_OK), binary

    name = "com.local.agent-update.plist"
    template = (repo / "macos/agent-update" / name).read_bytes()
    plist = plistlib.loads((home / "Library/LaunchAgents" / name).read_bytes())
    expected = template.replace(b"__HOME__", os.fsencode(home)).replace(b"__DOTFILES__", os.fsencode(repo))
    assert plist == plistlib.loads(expected), "stale agent-update LaunchAgent"
    assert plist["ProgramArguments"][-1] == str(repo / "scripts/agent-update.sh"), name
    print(f"{'Leader' if leader else 'Follower'} links, hooks, font and LaunchAgent OK")


def test_install(home, leader):
    # Copy the checkout because the installer also chmods files in the repo.
    home.mkdir()
    repo = home / "test dotfiles"
    files = subprocess.check_output(["git", "ls-files", "-z"], cwd=REPO)
    for name in os.fsdecode(files).split("\0"):
        if name:
            (repo / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(REPO / name, repo / name)

    # Keep the real jq, Swift compiler and filesystem operations. Stub system changes.
    tools = home / "bin"
    tools.mkdir()
    for tool, command in {"brew": 'echo "brew $*" >> "$HOME/actions"', "tmux": "exit 1",
                          "launchctl": "exit 0", "open": "exit 0"}.items():
        stub = tools / tool
        stub.write_text("#!/bin/bash\n" + command + "\n")
        stub.chmod(0o755)
    env = dict(HOME=str(home), PATH=f"{tools}:{os.environ['PATH']}", TMPDIR=str(home),
               CLANG_MODULE_CACHE_PATH=str(home.parent / "modules"),
               TMUX_TMPDIR=str(home), XDG_STATE_HOME=str(home / ".local/state"))
    (home / ".zshrc").write_text("# local shell\n")
    if leader:
        (home / ".zshrc.bak").write_text("older backup")
    else:
        (home / ".claude").mkdir()
        (home / ".claude/settings.json").write_text('{"env":{"LOCAL":"keep"}}')
        (home / ".codex").mkdir()
        (home / ".codex/config.toml").write_text("# local model\n")
        (home / ".codex/hooks.json").write_text(
            '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"local-hook"}]}]}}')
        (home / ".gemini/config").mkdir(parents=True)
        (home / ".gemini/config/hooks.json").write_text('{"local-group":{}}')
        (home / ".gemini/settings.json").write_text('{"model":{"name":"local"}}')

    # The real suite is already running. Record nested checks instead of recursing.
    actions = home / "actions"
    (repo / "scripts/test-all.sh").write_text(
        'echo "check${DOTFILES_SKIP_INSTALLED:+ without installed copies}" >> "$HOME/actions"\n'
        'test "${FAIL_CHECK:-}" != "$(grep -c ^check "$HOME/actions")"\n')
    role = ["--leader"] if leader else []
    for flags in (role, role + ["--upgrade"]):
        actions.write_text("")
        result = subprocess.run(["bash", "install.sh", *flags], cwd=repo, env=env,
                                stdout=subprocess.PIPE, text=True)
        if result.returncode:
            print(result.stdout)
            result.check_returncode()
        calls = actions.read_text().splitlines()
        if "--upgrade" not in flags:
            assert calls and all(line.startswith("brew list ") for line in calls), calls
            # Only packages checked by a normal install should be upgraded.
            formulae = [line.split()[-1] for line in calls if "--cask" not in line]
            casks = [line.split()[-1] for line in calls if "--cask" in line]
            assert formulae and casks
            expected = ["check without installed copies", "brew update", *calls, "brew upgrade --formula " + " ".join(formulae),
                        "brew upgrade --cask " + " ".join(casks), "check",
                        "brew cleanup " + " ".join(formulae + casks)]
        else:
            assert calls == expected, calls
        check_install(home, repo, leader)
        if leader:
            assert (home / ".zshrc.bak").read_text() == "older backup"
            backup, = home.glob(".zshrc.bak.*")
            assert backup.read_text() == "# local shell\n", "lost leader backup"
        else:
            settings = home / ".claude/settings.json"
            config = json.loads(settings.read_text())
            assert config["env"]["LOCAL"] == "keep"
            assert config["env"]["DISABLE_AUTOUPDATER"] == ("0" if flags else "1")
            config["env"]["DISABLE_AUTOUPDATER"] = "0"
            settings.write_text(json.dumps(config))
            assert (home / ".zshrc").read_text().startswith("# local shell\n"), "lost local shell"
            assert (home / ".codex/config.toml").read_text() == "# local model\n", "replaced local config"
            assert (home / ".codex/hooks.json").read_text().count('"local-hook"') == 1, "lost local hook"
            assert "local-group" in json.loads((home / ".gemini/config/hooks.json").read_text())
            assert json.loads((home / ".gemini/settings.json").read_text())["model"]["name"] == "local"

    for fail in ("1", "2"):
        actions.write_text("")
        result = subprocess.run(["bash", "install.sh", "--upgrade", *role], cwd=repo,
                                env=dict(env, FAIL_CHECK=fail), stdout=subprocess.DEVNULL)
        assert result.returncode != 0, f"ignored failure of check {fail}"
        if fail == "1":
            assert actions.read_text() == "check without installed copies\n", "Homebrew ran after failed preflight"
        else:
            checks = [line for line in actions.read_text().splitlines() if line.startswith("check")]
            assert checks == ["check without installed copies", "check"], checks


if __name__ == "__main__":
    if sys.argv[1:] == ["installed"]:
        home = Path.home()
        check_install(home, REPO, (home / ".zshrc").resolve() == REPO / "zsh/zshrc")
    elif len(sys.argv) == 3 and sys.argv[1] in ("leader", "follower"):
        test_install(Path(sys.argv[2]).resolve(), sys.argv[1] == "leader")
    else:
        sys.exit("usage: test-install.py installed | {leader|follower} NEW_HOME")
