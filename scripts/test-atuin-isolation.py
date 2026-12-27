#!/usr/bin/env python3
"""Check that agents neither find nor record personal shell history, and that the personal
terminal and the thread tools keep working.

Runs the host's atuin and its daemon in a throwaway home with harmless markers.
"""
import json
import os
import pty
import shutil
import subprocess
import tempfile
import time
import tomllib
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
AGENT_MARKERS = ("CLAUDECODE", "CODEX_THREAD_ID", "ANTIGRAVITY_CONVERSATION_ID")
PERSONAL = "echo personal-marker"
THREAD = "thread-marker"
OLD_CLAUDE = {"type": "stdio", "command": "atuin", "args": ["mcp"]}
# As `codex mcp add atuin --env` and an approval in Codex leave it.
OLD_CODEX = """model = "keep"

[mcp_servers.atuin]
command = "atuin"
args = ["mcp"]

[mcp_servers.atuin.env]
OLD = "value"

[mcp_servers.atuin.tools.atuin_history]
approval_mode = "approve"

[mcp_servers.other]
command = "keep"
"""


def wait_for(condition, what):
    deadline = time.monotonic() + 20
    while not (result := condition()):
        if time.monotonic() > deadline:
            raise AssertionError(f"timed out waiting for {what}")
        time.sleep(0.05)
    return result


class AtuinIsolation(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # A Unix socket path holds about 100 bytes, which the default macOS TMPDIR nearly fills.
        root = Path(tempfile.mkdtemp(prefix="atuin-", dir="/tmp"))
        cls.addClassCleanup(shutil.rmtree, root)
        cls.home = root / "home"
        cls.agent_home = cls.home / ".local/state/atuin-agents"
        (cls.home / ".config/atuin").mkdir(parents=True)
        (cls.home / ".local/share/atuin").mkdir(parents=True)
        (cls.home / ".config/atuin/config.toml").symlink_to(REPO / "config/atuin/config.toml")
        for name in ("zshenv", "zshrc", "bashrc"):
            (cls.home / f".{name}").symlink_to(REPO / name)
        (root / "run").mkdir()
        cls.person = {
            "HOME": str(cls.home),
            "PATH": os.environ["PATH"],
            "TERM": "xterm",
            "TMPDIR": str(root / "run"),
            "__NIXOS_SET_ENVIRONMENT_DONE": "1",
            # The test runs the daemon itself, so that no client installs a launchd agent on macOS.
            "ATUIN_DAEMON__AUTOSTART": "false",
            # Agents inherit a session from the terminal that starts them. Reads fail without one.
            "ATUIN_SESSION": "0" * 32,
        }
        daemon = subprocess.Popen(["atuin", "daemon", "start"], env=cls.person,
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        cls.addClassCleanup(daemon.wait)
        cls.addClassCleanup(daemon.terminate)
        wait_for(cls.daemon_runs, "the daemon")

        cls.type_into("zsh", cls.person, PERSONAL)
        wait_for(lambda: PERSONAL in cls.history(), "the personal marker")
        message = {"v": 1, "id": "m1", "role": "user", "time": "2026-01-01T00:00:00Z",
                   "content": [{"type": "text", "text": THREAD}]}
        subprocess.run(["atuin", "threads", "push", "--harness", "claude-code", "--session", "s1"],
                       env=cls.person, input=json.dumps(message), text=True, check=True,
                       capture_output=True)

    @classmethod
    def daemon_runs(cls):
        return subprocess.run(["atuin", "daemon", "status"], env=cls.person,
                              capture_output=True, text=True).stdout.startswith("Daemon running")

    @staticmethod
    def type_into(shell, env, *commands):
        """Type commands into an interactive shell on a terminal and return what it shows."""
        pid, terminal = pty.fork()
        if pid == 0:
            os.execvpe(shell, [shell, "-i"], env)
        os.write(terminal, "".join(f"{line}\n" for line in (*commands, "exit")).encode())
        shown = b""
        while True:
            try:
                chunk = os.read(terminal, 4096)
            except OSError:  # Linux reports the closed terminal this way.
                break
            if not chunk:
                break
            shown += chunk
            if b"\x1b[6n" in chunk:  # Answer a question for the cursor position.
                os.write(terminal, b"\x1b[1;1R")
        os.waitpid(pid, 0)
        os.close(terminal)
        return shown.decode(errors="replace")

    @classmethod
    def history(cls, shell="zsh", **markers):
        """Every command that `atuin search` finds from a non-interactive shell."""
        rc = ". ~/.bashrc; " if shell == "bash" else ""
        result = subprocess.run([shell, "-c", f"{rc}atuin search --cmd-only"],
                                env=cls.person | markers, capture_output=True, text=True)
        if "Error:" in result.stderr:  # It exits 1 both on an error and when it finds nothing.
            raise AssertionError(result.stderr)
        return result.stdout.splitlines()

    def test_agent_shells_do_not_find_personal_history(self):
        for shell in ("zsh", "bash"):
            self.assertIn(PERSONAL, self.history(shell), f"a person's {shell}")
            for marker in AGENT_MARKERS:
                with self.subTest(shell=shell, marker=marker):
                    self.assertNotIn(PERSONAL, self.history(shell, **{marker: "1"}))

    def test_terminals_record_into_their_own_history(self):
        for shell in ("zsh", "bash"):
            for marker in AGENT_MARKERS:
                with self.subTest(shell=shell, marker=marker):
                    command = f"echo agent-{shell}-{marker}"
                    self.type_into(shell, self.person | {marker: "1"}, command)
                    wait_for(lambda: command in self.history(**{marker: "1"}), "the agent's command")
                    self.assertNotIn(command, self.history())
            with self.subTest(shell=shell, person=True):
                command = f"echo person-{shell}"
                self.type_into(shell, self.person, command)
                wait_for(lambda: command in self.history(), "the person's command")
                self.assertNotIn(command, self.history(CLAUDECODE="1"))

    def test_agents_do_not_reach_the_personal_daemon(self):
        def agent(command):
            return subprocess.run(["zsh", "-c", command], env=self.person | {"CLAUDECODE": "1"},
                                  capture_output=True, text=True)

        status = agent("atuin daemon status")
        self.assertEqual("Daemon is not running", status.stdout.strip(), status.stderr)
        agent("export ATUIN_DAEMON__ENABLED=true; id=$(atuin history start -- 'echo agent-daemon')"
              " && atuin history end --exit 0 -- $id")
        self.assertIn("echo agent-daemon", self.history(CLAUDECODE="1"))
        self.assertNotIn("echo agent-daemon", self.history())
        agent("atuin daemon stop")
        self.assertTrue(self.daemon_runs(), "an agent stopped the personal daemon")

    def test_an_agent_terminal_does_not_change_the_personal_keys(self):
        shutil.rmtree(self.home / ".cache/zsh", ignore_errors=True)
        self.type_into("zsh", self.person | {"CLAUDECODE": "1"})
        shown = self.type_into("zsh", self.person, "bindkey -M viins '^R'; bindkey -M viins '^T'")
        self.assertIn('"^R" atuin-search', shown)
        self.assertIn('"^T" atuin-ai-resume', shown)

    def mcp(self, env, tool, **arguments):
        """Call one tool of `atuin mcp` over stdio and return its text."""
        requests = (
            {"id": 1, "method": "initialize", "params": {
                "protocolVersion": "2025-06-18", "capabilities": {},
                "clientInfo": {"name": "test", "version": "1"}}},
            {"method": "notifications/initialized"},
            {"id": 2, "method": "tools/call", "params": {"name": tool, "arguments": arguments}},
        )
        with subprocess.Popen(["atuin", "mcp"], env=env, text=True, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as server:
            for request in requests:
                server.stdin.write(json.dumps({"jsonrpc": "2.0", **request}) + "\n")
            server.stdin.flush()
            for line in server.stdout:
                reply = json.loads(line)
                if reply.get("id") == 2:
                    server.stdin.close()
                    return reply["result"]["content"][0]["text"]
        raise AssertionError("atuin mcp gave no answer")

    def register(self):
        """Run setup-atuin-mcp.sh twice over existing entries. Return the configs and last output."""
        claude, codex, opencode = (self.home / path for path in (
            ".claude.json", ".codex/config.toml", ".config/opencode/opencode.json"))
        codex.parent.mkdir(exist_ok=True)
        opencode.parent.mkdir(exist_ok=True)
        claude.write_text(json.dumps({"keep": 1, "mcpServers": {"atuin": OLD_CLAUDE, "other": OLD_CLAUDE}}))
        codex.write_text(OLD_CODEX)
        opencode.write_text(json.dumps({"mcp": {"atuin": {
            "type": "local", "command": ["atuin", "mcp"], "enabled": True}, "other": {}}}))
        for _ in range(2):
            setup = subprocess.run([REPO / "scripts/setup-atuin-mcp.sh"], env=self.person, check=True,
                                   capture_output=True, text=True)
        return (json.loads(claude.read_text()), tomllib.loads(codex.read_text()),
                json.loads(opencode.read_text()), setup)

    def test_mcp_registration_updates_old_entries_and_nothing_else(self):
        claude, codex, opencode, setup = self.register()
        self.assertEqual(["claude: ok", "codex: ok", "opencode: ok"],
                         [line.split(" (")[0] for line in setup.stdout.splitlines()], setup.stderr)
        self.assertEqual((1, OLD_CLAUDE), (claude["keep"], claude["mcpServers"]["other"]))
        self.assertEqual({}, opencode["mcp"]["other"])
        self.assertEqual(("keep", {"command": "keep"}), (codex["model"], codex["mcp_servers"]["other"]))
        self.assertEqual({"atuin_history": {"approval_mode": "approve"}},
                         codex["mcp_servers"]["atuin"]["tools"])

    def test_mcp_hides_personal_history_and_keeps_threads(self):
        self.assertIn(PERSONAL, self.mcp(self.person, "atuin_history", query="personal-marker"))
        # An agent started from another agent's shell passes that shell's Atuin profile on.
        nested = json.loads(subprocess.run(
            ["zsh", "-c", "python3 -c 'import json, os; print(json.dumps(dict(os.environ)))'"],
            env=self.person | {"CLAUDECODE": "1"}, check=True, capture_output=True, text=True).stdout)
        claude, codex, opencode, _ = self.register()
        linux = tomllib.loads((REPO / "codex/config.linux.toml").read_text())
        clients = {
            "claude": claude["mcpServers"]["atuin"].get("env", {}),
            "codex": codex["mcp_servers"]["atuin"].get("env", {}),
            "opencode": opencode["mcp"]["atuin"].get("environment", {}),
            "codex/config.linux.toml": linux["mcp_servers"]["atuin"].get("env", {}),
        }
        for client, env in clients.items():
            for start, inherited in (("terminal", self.person), ("another agent", nested)):
                with self.subTest(client=client, started_from=start):
                    found = self.mcp(inherited | env, "atuin_history", query="personal-marker")
                    self.assertIn("No history entries matched", found)
                    self.assertIn(THREAD, self.mcp(inherited | env, "atuin_threads_search", query=THREAD))
                    self.assertIn(THREAD, self.mcp(inherited | env, "atuin_threads_list"))


if __name__ == "__main__":
    unittest.main()
