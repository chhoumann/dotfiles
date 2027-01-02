#!/usr/bin/env python3
"""Tests for the shell that Claude Code gives to agents (shell/claude-shell.sh).

Runs scripted Bash calls in fresh sessions of the installed Claude Code, because it builds that
shell itself. A local server plays the model, so no request leaves this machine.
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
MACOS = sys.platform == "darwin"
CLAUDE = shutil.which("claude") or sys.exit("claude is not on PATH")
# Managed settings can name the installed claude-env.sh, which would replace the one under test.
MANAGED = "/etc/claude-code"
HIDE_MANAGED = ["bwrap", "--dev-bind", "/", "/", "--tmpfs", MANAGED] if os.path.exists(MANAGED) else []


def run_session(shell, calls, repo=REPO):
    """Return the (failed, output) of each Bash call, run in one session with repo's dotfiles."""
    root = Path(tempfile.mkdtemp(prefix="claude-shell-test.")).resolve()
    home, work = root / "home", root / "work"
    (work / "apps/x").mkdir(parents=True)
    home.mkdir()
    for name in ("zshenv", "zprofile", "zshrc", "bashrc"):
        (home / f".{name}").symlink_to(repo / name)
    (work / "kept").write_text("needle\n")
    (work / "ignored.log").write_text("needle\n")
    (work / ".gitignore").write_text("*.log\n")
    git = ["git", "-c", "user.name=t", "-c", "user.email=t@t", "-c", "core.hooksPath=/dev/null"]
    for args in (["init", "-q"], ["add", "."], ["commit", "-qm", "x"]):
        subprocess.run([*git, *args], cwd=work, check=True)

    results = {}

    class Model(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            request = json.loads(self.rfile.read(int(self.headers["content-length"])))
            for message in request["messages"]:
                for part in message["content"] if isinstance(message["content"], list) else []:
                    if part["type"] == "tool_result":
                        text = part["content"]
                        if not isinstance(text, str):
                            text = "".join(item.get("text", "") for item in text)
                        text = text.split("\n\n<system-reminder>")[0]
                        results[part["tool_use_id"]] = (part.get("is_error", False), text)
            step = len(results)
            if step < len(calls) and any(t.get("name") == "Bash" for t in request.get("tools", [])):
                block = {"type": "tool_use", "id": f"toolu_{step}", "name": "Bash", "input": {}}
                call = json.dumps({"description": "test"} | calls[step])
                delta, stop = {"type": "input_json_delta", "partial_json": call}, "tool_use"
            else:
                block = {"type": "text", "text": ""}
                delta, stop = {"type": "text_delta", "text": "done"}, "end_turn"
            usage = {"input_tokens": 1, "output_tokens": 1}
            message = {"id": "m", "type": "message", "role": "assistant", "model": request["model"],
                       "content": [], "stop_reason": None, "usage": usage}
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.end_headers()
            for event in (
                {"type": "message_start", "message": message},
                {"type": "content_block_start", "index": 0, "content_block": block},
                {"type": "content_block_delta", "index": 0, "delta": delta},
                {"type": "content_block_stop", "index": 0},
                {"type": "message_delta", "delta": {"stop_reason": stop}, "usage": usage},
                {"type": "message_stop"},
            ):
                self.wfile.write(f"event: {event['type']}\ndata: {json.dumps(event)}\n\n".encode())

    server = ThreadingHTTPServer(("127.0.0.1", 0), Model)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    # Start Claude Code from the shell, as a terminal does, so that it gets the shell's variables.
    load = ". ~/.bashrc; " if shell == "bash" else ""
    session = subprocess.run(
        [*HIDE_MANAGED, shutil.which(shell), "-c", f'{load}exec "$0" -p go --dangerously-skip-permissions', CLAUDE],
        cwd=work,
        env={"HOME": str(home), "SHELL": shutil.which(shell), "PATH": os.environ["PATH"], "TERM": "dumb",
             "ANTHROPIC_BASE_URL": f"http://127.0.0.1:{server.server_port}", "ANTHROPIC_API_KEY": "none",
             "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1",
             "__NIXOS_SET_ENVIRONMENT_DONE": "1"},
        stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=90, check=False,
    )
    server.shutdown()
    if len(results) != len(calls):
        sys.exit(f"{shell}: {len(results)} of {len(calls)} calls ran\n{session.stdout}{session.stderr}")
    shutil.rmtree(root)
    return [(failed, text.replace(str(work), "WORK")) for failed, text in results.values()]


# zsh cannot export a function, so pass its text.
EXPORTED = """f() { cd apps; grep -c needle "../$1"; }
if [ -n "${BASH-}" ]; then export -f f; echo kept | xargs -I{} bash -c 'f {}'
else echo kept | xargs -I{} zsh -c "$(typeset -f f); f {}"; fi"""

# (name, command, whether the call fails, text it must print, text it must not print)
CASES = [
    ("a pipe reports the failed command", 'false | tail -1; echo "exit ${pipestatus[1]-}${PIPESTATUS[0]-}"', False, "exit 1", None),
    ("cd works and lasts", "cd apps/x && pwd", False, "WORK/apps/x", "the shell is"),
    ("cd to the current folder says so", "cd apps/x/", True, "the shell is already in WORK/apps/x", None),
    ("cd to a missing folder says where it is", "cd nowhere", True, "the shell is in WORK/apps/x", None),
    ("cd back", "cd ../.. && pwd", False, "WORK", "the shell is"),
    ("set -e stops at a failure", "set -e; echo before; sh -c 'exit 7'; echo reached", True, "Exit code 7\nbefore", "reached"),
    ("set -euo pipefail stops at a failed pipe", "set -euo pipefail\nfalse | cat\necho reached", True, "", "reached"),
    ("set -e after another command works", "cd apps && set -e; false; echo reached", True, "", "reached"),
    ("a failure after set +e is reported", "set -e; set +e; sh -c 'exit 5'", True, "Exit code 5", None),
    ("cd after set -e", "set -e; cd apps", False, "", None),
    ("cd after set -e lasts", "pwd; cd ..", False, "WORK/apps", None),
    ("set -e with quotes and a heredoc", "set -e\ncat <<'E'\nit's \"$x\" && eval 'set -e' && pwd -P >| /no\nE\nprintf '%s\\n' \"a 'b'\"",
     False, "it's \"$x\" && eval 'set -e' && pwd -P >| /no\na 'b'", None),
    ("set -e in the background", {"command": "trap 'echo > end' EXIT; set -e; false; echo > reached", "run_in_background": True}, False, "", None),
    ("set -e in the background stops at a failure", "until [ -e end ]; do sleep 0.1; done; ls", False, "end", "reached"),
    ("a command cannot write to the dotfiles", 'echo "[${CLAUDE_ENV_FILE-unset}]"', False, "[unset]", None),
    ("grep takes a complex pattern", "echo needle | grep -oE '.{0,160}needle.{0,160}'", False, "needle", "limits"),
    ("an exported function works in a child shell", EXPORTED, False, "1", "not found"),
    ("grep -rn skips ignored files", "grep -rn needle .", False, "kept:1:needle", "ignored.log"),
    ("grep -d recurse skips ignored files", "grep -d recurse needle .; grep --directories=recurse needle .", False, "kept:needle", "ignored.log"),
    ("grep -r without a match prints nothing", "grep -rn absent . 2>&1 | wc -l", False, "0", None),
]
if MACOS:  # Claude Code's grep stays there.
    CASES = [case for case in CASES if case[0] != "grep takes a complex pattern"]
CALLS = [case[1] if isinstance(case[1], dict) else {"command": case[1]} for case in CASES]

# A checkout with a merge conflict in the file that changes the shell.
broken = Path(tempfile.mkdtemp(prefix="claude-shell-test.")).resolve()
for name in ("shell", "config/environment.d"):
    shutil.copytree(REPO / name, broken / name)
for name in ("zshenv", "zprofile", "zshrc", "bashrc"):
    shutil.copy(REPO / name, broken / name)
with (broken / "shell/claude-shell.sh").open("a") as file:
    file.write("<<<<<<< HEAD\n")
# The line before "ran" is the syntax error, so this also proves that the sessions load repo's file.
BROKEN = ("a syntax error does not stop commands", "echo ran", False, "\nran", None)

failures = 0
with ThreadPoolExecutor() as pool:
    sessions = [
        (shell, cases, pool.submit(run_session, shell, calls, repo))
        for shell in ("zsh", "bash")
        for cases, calls, repo in ((CASES, CALLS, REPO), ([BROKEN], [{"command": BROKEN[1]}], broken))
    ]
    for shell, cases, session in sessions:
        for (name, _, fails, wanted, unwanted), (failed, text) in zip(cases, session.result(), strict=True):
            ok = failed == fails and wanted in text and (unwanted is None or unwanted not in text)
            failures += not ok
            print(f"{'PASS' if ok else 'FAIL'} {shell}: {name}" + ("" if ok else f"\n  got: {text}"))
shutil.rmtree(broken)
sys.exit(failures > 0)
