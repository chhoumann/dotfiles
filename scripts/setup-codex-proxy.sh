#!/usr/bin/env bash
# Point the default Codex profile at a CLIProxyAPI endpoint (macOS and Linux).
#
# Codex owns ~/.codex/config.toml, so this edits only the managed keys in place.
# The proxy key stays in its own file. Codex reads it through the provider's
# `auth` command, so the key is never in the config or in a shell environment.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: setup-codex-proxy.sh [--base-url URL] [--key-file PATH] [--dry-run]

Without --base-url, only repairs a profile that already selects the cliproxy
provider, and leaves every other profile alone.

Options:
  --base-url URL   Proxy endpoint ending in /v1. Selects the cliproxy provider.
  --key-file PATH  Absolute path of the proxy key. Defaults to the path already
                   in the profile, then ~/.config/cliproxy/key.
  --dry-run        Report what would change without writing.

Edits $CODEX_HOME/config.toml, or ~/.codex/config.toml when CODEX_HOME is unset:
  - model_provider = "cliproxy"
  - [model_providers.cliproxy] and its auth command
  - api_key_model_discovery = true in [features]
Never reads or writes auth.json.
EOF
}

base_url=""
key_file=""
dry_run=false
while (($#)); do
  case "$1" in
    --base-url | --key-file)
      (($# >= 2)) || { printf 'Option %s requires a value\n' "$1" >&2; exit 2; }
      if [[ "$1" == --base-url ]]; then base_url="$2"; else key_file="$2"; fi
      shift
      ;;
    --dry-run) dry_run=true ;;
    -h | --help) usage; exit 0 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

# The edit is checked with tomllib (Python 3.11+). macOS ships Python 3.9.
python_bin=""
for candidate in python3 /opt/homebrew/bin/python3 /usr/local/bin/python3 \
  "$(uv python find '>=3.11' 2>/dev/null || true)"; do
  if [[ -n "$candidate" ]] && "$candidate" -c 'import tomllib' >/dev/null 2>&1; then
    python_bin="$candidate"
    break
  fi
done
if [[ -z "$python_bin" ]]; then
  if [[ -z "$base_url" ]]; then
    echo "WARN: codex proxy: no Python 3.11+ found; skipping" >&2
    exit 0
  fi
  echo "codex proxy: Python 3.11+ is required (try: uv python install 3.13)" >&2
  exit 1
fi

"$python_bin" - "$base_url" "$key_file" "$dry_run" <<'PY'
import copy
import json
import os
import re
import stat
import sys
import tempfile
import time
import tomllib
from pathlib import Path

PROVIDER = "cliproxy"
base_url, key_arg = sys.argv[1].rstrip("/"), sys.argv[2]
dry_run = sys.argv[3] == "true"


def die(message: str) -> None:
    raise SystemExit(f"codex proxy: {message}")


codex_home = os.environ.get("CODEX_HOME", "").strip()
config = Path(codex_home or Path.home() / ".codex") / "config.toml"
if not config.is_file():
    if base_url:
        die(f"{config} does not exist; start Codex once first")
    print(f"codex proxy: skipped ({config} not present)")
    raise SystemExit(0)
config = config.resolve()  # Replace a symlink's target, not the link.

original = config.read_bytes()
try:
    text = original.decode("utf-8")
    before = tomllib.loads(text)
except ValueError:
    # The parser message can quote file content, so do not repeat it.
    die(f"{config} is not valid TOML; not touching it")

if not base_url and before.get("model_provider") != PROVIDER:
    print("codex proxy: skipped (profile does not select cliproxy; pass --base-url to enable)")
    raise SystemExit(0)

live = before.get("model_providers", {}).get(PROVIDER, {})
base_url = base_url or live.get("base_url", "")
if not re.fullmatch(r"https://[A-Za-z0-9.-]+(:\d+)?/v1", base_url):
    die("base URL must look like https://host/v1")

live_auth = live.get("auth", {})
live_args = live_auth.get("args", [])
if not key_arg and live_auth.get("command") == "cat" and len(live_args) == 1:
    key_arg = live_args[0]
key_file = Path(key_arg or Path.home() / ".config" / "cliproxy" / "key")
if not key_file.is_absolute():
    die("the key file path must be absolute")
try:
    info = key_file.stat()
except OSError:
    die(f"cannot read key file {key_file}; create it with mode 0600 first")
if not stat.S_ISREG(info.st_mode) or not os.access(key_file, os.R_OK):
    die(f"{key_file} is not a readable file")
if stat.S_IMODE(info.st_mode) & 0o077:
    die(f"{key_file} is open to other users; run chmod 600 on it")
if not key_file.read_bytes().strip():
    die(f"{key_file} is empty")

provider = {
    "name": "CLIProxyAPI",
    "base_url": base_url,
    "model_catalog_url": f"{base_url}/models",
    "wire_api": "responses",
    "supports_websockets": True,
}
auth = {"command": "cat", "args": [str(key_file)]}

expected = copy.deepcopy(before)
expected["model_provider"] = PROVIDER
expected.setdefault("model_providers", {})[PROVIDER] = {**provider, "auth": auth}
expected.setdefault("features", {})["api_key_model_discovery"] = True
if expected == before:
    print(f"codex proxy: ok ({config})")
    raise SystemExit(0)


def table(name: str, values: dict) -> str:
    # JSON strings, booleans and string arrays are also valid TOML.
    rows = "".join(f"{key} = {json.dumps(value)}\n" for key, value in values.items())
    return f"[{name}]\n{rows}"


def set_key(block: str, key: str, value: str) -> str:
    line = f"{key} = {value}"
    updated, count = re.subn(rf"(?m)^[ \t]*{key}[ \t]*=.*$", lambda _: line, block, count=1)
    return updated if count else f"{block.rstrip()}\n{line}\n\n".lstrip("\n")


# Split into the top-level keys followed by one block per table header.
blocks = re.split(r"(?m)^(?=[ \t]*\[)", text)
owned = re.compile(rf"[ \t]*\[model_providers\.{PROVIDER}(\.[^\]]+)?\]")
features = re.compile(r"[ \t]*\[features\]")
blocks = [blocks[0]] + [block for block in blocks[1:] if not owned.match(block)]
blocks[0] = set_key(blocks[0], "model_provider", json.dumps(PROVIDER))
for index, block in enumerate(blocks):
    if features.match(block):
        blocks[index] = set_key(block, "api_key_model_discovery", "true")
        break
else:
    blocks.append("\n" + table("features", {"api_key_model_discovery": True}))
updated = "".join(blocks).rstrip() + "\n\n"
updated += table(f"model_providers.{PROVIDER}", provider) + "\n"
updated += table(f"model_providers.{PROVIDER}.auth", auth)

# The edit is textual, so prove that it changed the managed keys and nothing else.
try:
    matches = tomllib.loads(updated) == expected
except ValueError:
    matches = False
if not matches:
    die(f"cannot edit {config} safely because of its layout; not touching it")

if dry_run:
    print(f"codex proxy: would update {config}")
    raise SystemExit(0)


def write_beside(name_prefix: str, content: bytes, mode: int) -> str:
    fd, name = tempfile.mkstemp(prefix=name_prefix, dir=config.parent)
    with os.fdopen(fd, "wb") as handle:
        handle.write(content)
    os.chmod(name, mode)
    return name


backup = write_beside(f"config.toml.bak-{time.strftime('%Y%m%d%H%M%S')}-", original, 0o600)
staged = write_beside(".config.toml.", updated.encode(), stat.S_IMODE(config.stat().st_mode))
if config.read_bytes() != original:  # Codex also writes this file.
    os.unlink(staged)
    os.unlink(backup)
    die(f"{config} changed during the edit; run this again")
os.replace(staged, config)
print(f"codex proxy: updated {config} (backup: {backup})")
PY
