#!/usr/bin/env bash
# Keep Claude Code, Codex and Gemini CLI history, turn off Codex usage
# analytics, and show Codex the skill descriptions, on every platform. The live
# files also hold machine-local settings, so change only these keys.
set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# The Codex edit needs tomllib (Python 3.11+). macOS ships Python 3.9, which is
# enough for the JSON files.
python_bin=python3
for candidate in python3 /opt/homebrew/bin/python3 /usr/local/bin/python3 \
  "$(uv python find '>=3.11' 2>/dev/null || true)"; do
  if [[ -n "$candidate" ]] && "$candidate" -c 'import tomllib' >/dev/null 2>&1; then
    python_bin="$candidate"
    break
  fi
done

"$python_bin" - "$DOTFILES_DIR" <<'PY'
import copy
import json
import os
import re
import stat
import sys
import tempfile
from pathlib import Path

try:
    import tomllib
except ImportError:
    tomllib = None

repo = Path(sys.argv[1])
days = json.loads((repo / "claude/settings.json").read_text())["cleanupPeriodDays"]


def parse_json(text):
    return json.loads(text) if text.strip() else {}


def json_edits(text, expected):
    yield json.dumps(expected, indent=2, ensure_ascii=False) + "\n"


def keep_claude(settings):
    current = settings.get("cleanupPeriodDays")
    if type(current) not in (int, float) or current < days:
        settings["cleanupPeriodDays"] = days


def keep_gemini(settings):
    retention = settings.setdefault("general", {}).setdefault("sessionRetention", {})
    retention.update(enabled=True, maxAge=f"{days}d")


def codex_table(table, key, drop=()):
    """Return keep and edits functions that copy one key from the Codex baseline."""
    value = tomllib.loads((repo / "codex/config.linux.toml").read_text())[table][key]

    def keep(settings):
        current = settings.setdefault(table, {})
        current[key] = value
        for name in drop:
            current.pop(name, None)

    def edits(text, expected):
        # One candidate per line that looks like the table header, because such
        # a line can also be inside a multi-line string. Then a new table.
        line = f"{key} = {json.dumps(value)}\n"
        old_lines = rf"(?m)^[ \t]*({'|'.join((key, *drop))})[ \t]*=.*\n?"
        blocks = re.split(r"(?m)^(?=[ \t]*\[)", text)
        for index, block in enumerate(blocks):
            if re.match(rf"[ \t]*\[[ \t]*{table}[ \t]*\]", block):
                header, _, rest = block.partition("\n")
                rest = re.sub(old_lines, "", rest)
                yield "".join([*blocks[:index], f"{header}\n{line}{rest}", *blocks[index + 1 :]])
        yield f"{text.rstrip()}\n\n[{table}]\n{line}".lstrip()

    return keep, edits


def parses_to(parse, text, expected):
    try:
        return parse(text) == expected
    except ValueError:
        return False


def replace(path, original, updated):
    """Swap in the new file whole, so that a running agent never reads half of it."""
    path.parent.mkdir(mode=0o700, exist_ok=True)
    fd, staged = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)  # mode 0600
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(updated.encode())
            handle.flush()
            os.fsync(handle.fileno())
        if original is not None:
            os.chmod(staged, stat.S_IMODE(path.stat().st_mode))
        if (path.read_bytes() if path.exists() else None) != original:
            raise ValueError("changed during the edit; run this again")
        os.replace(staged, path)
    except BaseException:
        os.unlink(staged)
        raise


def sync(label, path, parse, keep, edits):
    if path.is_symlink() and not path.exists():
        print(f"WARN: agent {label}: skipped {path}, a dangling symlink", file=sys.stderr)
        return
    path = path.resolve()  # Replace a symlink's target, not the link.
    original = path.read_bytes() if path.exists() else None
    text = (original or b"").decode()
    try:
        before = parse(text)
    except ValueError:
        # The parser message can quote file content, so do not repeat it.
        raise ValueError("not valid; not touching it") from None
    expected = copy.deepcopy(before)
    try:
        keep(expected)
    except (AttributeError, TypeError):
        raise ValueError("unexpected layout; not touching it") from None
    if expected != before:
        # The Codex edit is textual, so prove that it changed only the managed keys.
        for updated in edits(text, expected):
            if parses_to(parse, updated, expected):
                replace(path, original, updated)
                break
        else:
            raise ValueError("cannot edit the settings safely because of their layout; not touching it")
    print(f"agent {label}: ok ({path})")


targets = [
    ("history", Path.home() / ".claude/settings.json", parse_json, keep_claude, json_edits),
    ("history", Path.home() / ".gemini/settings.json", parse_json, keep_gemini, json_edits),
]
# Do not create a missing file: sync-agent-settings.sh installs the whole
# baseline only when there is no file yet.
codex = Path.home() / ".codex/config.toml"
if os.path.lexists(codex):
    if tomllib:
        targets += [
            ("history", codex, tomllib.loads, *codex_table("history", "persistence", drop=["max_bytes"])),
            ("analytics", codex, tomllib.loads, *codex_table("analytics", "enabled")),
            ("skill descriptions", codex, tomllib.loads, *codex_table("features", "omit_skill_descriptions")),
        ]
    else:
        print(f"WARN: agent history, analytics and skill descriptions: no Python 3.11+ found; skipped {codex}", file=sys.stderr)

failed = False
for target in targets:
    try:
        sync(*target)
    except (OSError, ValueError) as error:
        failed = True
        reason = error.strerror if isinstance(error, OSError) else error
        print(f"agent {target[0]}: {target[1]}: {reason}", file=sys.stderr)
sys.exit(failed)
PY
