#!/usr/bin/env python3
"""Tests for the shell that Claude Code gives to agents (shell/claude-env.sh).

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


def run_session(shell, commands):
    """Return the (failed, output) of each command, run as Bash calls in one session."""
    root = Path(tempfile.mkdtemp(prefix="claude-shell-test.")).resolve()
    home, work = root / "home", root / "work"
    (work / "apps/x").mkdir(parents=True)
    home.mkdir()
    for name in ("zshenv", "zprofile", "zshrc", "bashrc"):
        (home / f".{name}").symlink_to(REPO / name)
    (work / "scripts").mkdir()
    (work / "scripts/x").write_text("from git\n")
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
            if step < len(commands) and any(t.get("name") == "Bash" for t in request.get("tools", [])):
                block = {"type": "tool_use", "id": f"toolu_{step}", "name": "Bash", "input": {}}
                call = json.dumps({"command": commands[step], "description": "test"})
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
        [shutil.which(shell), "-c", f'{load}exec "$0" -p go --dangerously-skip-permissions', CLAUDE],
        cwd=work,
        env={"HOME": str(home), "SHELL": shutil.which(shell), "PATH": os.environ["PATH"], "TERM": "dumb",
             "ANTHROPIC_BASE_URL": f"http://127.0.0.1:{server.server_port}", "ANTHROPIC_API_KEY": "none",
             "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1",
             "__NIXOS_SET_ENVIRONMENT_DONE": "1"},
        stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=90, check=False,
    )
    server.shutdown()
    if len(results) != len(commands):
        sys.exit(f"{shell}: {len(results)} of {len(commands)} calls ran\n{session.stdout}{session.stderr}")
    shutil.rmtree(root)
    return [(failed, text.replace(str(work), "WORK")) for failed, text in results.values()]


HINT = "grep -r skips files that .gitignore lists"
# (name, command, whether the call fails, text it must print, text it must not print)
CASES = [
    ("a colon after a variable is text", 'v=1; echo "$v:scripts/x $v:tests $v:r $v:a $v:c $v:h"; git show HEAD:kept',
     False, "1:scripts/x 1:tests 1:r 1:a 1:c 1:h\nneedle", None),
    ("git show $SHA:path", "SHA=HEAD; git show $SHA:scripts/x", False, "from git", None),
    ("arrays start at 0", 'a=(x y z); echo "${a[0]} ${a[2]} ${#a[@]}"', False, "x z 3", None),
    ("cd works and lasts", "cd apps/x && pwd", False, "WORK/apps/x", "the shell is"),
    ("cd to the current folder says so", "cd apps/x/", True, "the shell is already in WORK/apps/x", None),
    ("cd to a missing folder says where it is", "cd nowhere", True, "the shell is in WORK/apps/x", None),
    ("cd back", "cd ../.. && pwd", False, "WORK", "the shell is"),
    ("a command that starts with set -e is refused", "set -e; false; echo reached", True, "bash -euo pipefail -c", "reached"),
    ("set -euo pipefail is refused", "set -euo pipefail\nfalse\necho 'it' reached", True, "bash -euo pipefail -c", "reached"),
    ("the command that the refusal names works", "bash -euo pipefail -c 'false; echo reached'", True, "", "reached"),
    ("other uses of set run", "set -u; set -- a b; echo $2", False, "b", None),
    ("a script that contains set -e runs", "cat <<'E'\nset -e\nE\necho \"&& eval 'set -e\"", False, "set -e", "Not run"),
    ("grep takes a complex pattern", "echo needle | grep -oE '.{0,160}needle.{0,160}'", False, "needle", "limits"),
    ("grep without a match prints no hint", "grep -c absent kept", False, "0", HINT),
    ("grep -rn skips ignored files", "grep -rn needle .", False, "kept:1:needle", "ignored.log"),
    ("grep -r without a match says what it skips", "grep -r --include='*.log' needle .", False, HINT, None),
]
LINUX_ONLY = {"grep takes a complex pattern", "grep -r without a match says what it skips"}
cases = [case for case in CASES if not (MACOS and case[0] in LINUX_ONLY)]

failures = 0
with ThreadPoolExecutor() as pool:
    sessions = pool.map(lambda shell: (shell, run_session(shell, [case[1] for case in cases])), ("zsh", "bash"))
    for shell, results in sessions:
        for (name, _, fails, wanted, unwanted), (failed, text) in zip(cases, results, strict=True):
            ok = failed == fails and wanted in text and (unwanted is None or unwanted not in text)
            failures += not ok
            print(f"{'PASS' if ok else 'FAIL'} {shell}: {name}" + ("" if ok else f"\n  got: {text}"))
sys.exit(failures > 0)
