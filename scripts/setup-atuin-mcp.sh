#!/usr/bin/env bash
# Register Atuin's built-in stdio MCP server (`atuin mcp`) across installed
# coding-agent clients (Claude Code, Codex, OpenCode).
#
# Idempotent and secret-safe:
# - Only edits the `atuin` MCP entry; preserves all other MCP servers, tokens,
#   and machine-local settings.
# - Never touches ~/.claude/settings.json or ~/.local/share/atuin/.
# - Uses atomic temp-file + rename writes and preserves file permissions.
set -euo pipefail

dry_run=false
while (($#)); do
  case "$1" in
    -n|--dry-run)
      dry_run=true
      ;;
    -h|--help)
      cat <<'EOF'
Usage: setup-atuin-mcp.sh [--dry-run]

Idempotently register `atuin mcp` (stdio) for installed coding agents:
  - Claude Code: ~/.claude.json (mcpServers.atuin)
  - Codex:       ~/.codex/config.toml ([mcp_servers.atuin])
  - OpenCode:    ~/.config/opencode/opencode.json (mcp.atuin)
EOF
      exit 0
      ;;
    *)
      printf 'unknown option: %s\n' "$1" >&2
      exit 1
      ;;
  esac
  shift
done

if ! command -v python3 >/dev/null 2>&1; then
  echo "WARN: python3 not found; skipping Atuin MCP registration" >&2
  exit 0
fi

# Resolve the host's atuin binary so GUI-launched agents and user services with
# minimal PATH still find it. Fall back to "atuin" if not yet installed.
atuin_cmd=""
for candidate in \
  "$(command -v atuin 2>/dev/null || true)" \
  "$HOME/.local/bin/atuin" \
  "/opt/homebrew/bin/atuin" \
  "/usr/local/bin/atuin"; do
  if [[ -n "$candidate" && -x "$candidate" ]]; then
    atuin_cmd="$candidate"
    break
  fi
done
atuin_cmd="${atuin_cmd:-atuin}"

python3 - "$atuin_cmd" "$dry_run" <<'PY'
import json
import os
import re
import shutil
import stat
import sys
import tempfile
from pathlib import Path

try:
    import tomllib
except ImportError:
    tomllib = None

atuin_cmd = sys.argv[1]
dry_run = sys.argv[2] == "true"
home = Path.home()
# The server gets an empty in-memory history, so agents cannot search personal commands. The
# thread tools use the personal daemon: the blank values undo the agent profile of shell/env.sh,
# which an agent started from another agent's shell inherits.
atuin_env = {"ATUIN_DB_PATH": ":memory:", "ATUIN_HOME": "", "ATUIN_DAEMON__SOCKET_PATH": ""}


def atomic_write(path: Path, content: str, default_mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else default_mode
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(content)
        os.chmod(tmp_name, mode)
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def update_claude() -> None:
    config_dir = os.environ.get("CLAUDE_CONFIG_DIR", "").strip()
    path = (Path(config_dir) / ".claude.json") if config_dir else (home / ".claude.json")
    if not path.is_file() and not shutil.which("claude"):
        print("claude: skipped (not installed)")
        return

    if path.is_file():
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except Exception as exc:
            print(f"WARN: claude: could not parse {path}: {exc}", file=sys.stderr)
            return
        if not isinstance(data, dict):
            print(f"WARN: claude: {path} root is not a JSON object; skipping", file=sys.stderr)
            return
    else:
        data = {}

    servers = data.get("mcpServers")
    if servers is None:
        servers = {}
        data["mcpServers"] = servers
    elif not isinstance(servers, dict):
        print(f"WARN: claude: {path} mcpServers is not an object; skipping", file=sys.stderr)
        return

    target = {"type": "stdio", "command": atuin_cmd, "args": ["mcp"], "env": atuin_env}
    if servers.get("atuin") == target:
        print(f"claude: ok ({path})")
        return

    action = "would update" if dry_run else "updated"
    if not dry_run:
        servers["atuin"] = target
        atomic_write(path, json.dumps(data, indent=2) + "\n")
    print(f"claude: {action} {path} -> {atuin_cmd} mcp")


def update_codex() -> None:
    codex_home = os.environ.get("CODEX_HOME", "").strip()
    path = (Path(codex_home) / "config.toml") if codex_home else (home / ".codex" / "config.toml")
    # Do not create a partial ~/.codex/config.toml from scratch; Linux bootstrap
    # installs codex/config.linux.toml when the file does not exist yet.
    if not path.is_file():
        print(f"codex: skipped ({path} not present)")
        return

    original = path.read_text(encoding="utf-8")
    inline_env = ", ".join(f"{key} = {json.dumps(value)}" for key, value in atuin_env.items())
    desired_section = (
        "[mcp_servers.atuin]\n"
        f"command = {json.dumps(atuin_cmd)}\n"
        'args = ["mcp"]\n'
        f"env = {{ {inline_env} }}\n"
    )

    # `codex mcp add atuin --env` writes env as a table of its own, which would clash with ours.
    source = re.sub(r"(?m)^\[mcp_servers\.atuin\.env\][^\n]*\n(?:(?!\[).*\n?)*", "", original)
    header_re = re.compile(r"(?m)^\[mcp_servers\.atuin\][ \t]*(?:#.*)?\r?$")
    match = header_re.search(source)
    if match:
        next_table = re.search(r"(?m)^\[", source[match.end():])
        section_end = match.end() + next_table.start() if next_table else len(source)
        replacement = desired_section + ("\n" if next_table else "")
        updated = source[:match.start()] + replacement + source[section_end:]
    else:
        prefix = source.rstrip("\n")
        updated = (prefix + "\n\n" if prefix else "") + desired_section

    if updated == original:
        print(f"codex: ok ({path})")
        return

    if tomllib is not None:
        try:
            parsed = tomllib.loads(updated)
        except Exception as exc:
            print(f"WARN: codex: refusing to write invalid TOML to {path}: {exc}", file=sys.stderr)
            return
        # Codex keeps its own keys here too, such as [mcp_servers.atuin.tools.*] approvals.
        desired = {"command": atuin_cmd, "args": ["mcp"], "env": atuin_env}
        if not desired.items() <= parsed.get("mcp_servers", {}).get("atuin", {}).items():
            print(f"WARN: codex: unexpected parsed [mcp_servers.atuin] in {path}; skipping", file=sys.stderr)
            return

    action = "would update" if dry_run else "updated"
    if not dry_run:
        atomic_write(path, updated)
    print(f"codex: {action} {path} -> {atuin_cmd} mcp")


def update_opencode() -> None:
    xdg_config = os.environ.get("XDG_CONFIG_HOME", "").strip()
    config_root = Path(xdg_config) if xdg_config else (home / ".config")
    path = config_root / "opencode" / "opencode.json"
    if not path.is_file() and not shutil.which("opencode"):
        print("opencode: skipped (not installed)")
        return

    if path.is_file():
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except Exception as exc:
            print(f"WARN: opencode: could not parse {path}: {exc}", file=sys.stderr)
            return
        if not isinstance(data, dict):
            print(f"WARN: opencode: {path} root is not a JSON object; skipping", file=sys.stderr)
            return
    else:
        data = {"$schema": "https://opencode.ai/config.json"}

    mcp = data.get("mcp")
    if mcp is None:
        mcp = {}
        data["mcp"] = mcp
    elif not isinstance(mcp, dict):
        print(f"WARN: opencode: {path} mcp is not an object; skipping", file=sys.stderr)
        return

    target = {"type": "local", "command": [atuin_cmd, "mcp"], "environment": atuin_env, "enabled": True}
    if mcp.get("atuin") == target:
        print(f"opencode: ok ({path})")
        return

    action = "would update" if dry_run else "updated"
    if not dry_run:
        mcp["atuin"] = target
        atomic_write(path, json.dumps(data, indent=2) + "\n")
    print(f"opencode: {action} {path} -> {atuin_cmd} mcp")


update_claude()
update_codex()
update_opencode()
PY
