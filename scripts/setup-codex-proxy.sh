#!/usr/bin/env bash
# Point the default Codex profile at a CLIProxyAPI endpoint (macOS and Linux).
#
# Codex owns ~/.codex/config.toml, so this edits only the managed keys in place.
# The proxy key stays in its own file. Codex reads it through the provider's
# `auth` command, so the key is never in the config or in a shell environment.
#
# Threads started before the switch stay stamped with the openai provider. A
# leftover native auth.json would let them keep calling OpenAI directly, so it is
# archived outside the Codex home and those threads fail fast instead.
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

Then, on a cliproxy profile only, moves a leftover auth.json out of the Codex home
so that older openai threads cannot bypass the proxy. It goes to
${XDG_STATE_HOME:-~/.local/state}/codex-proxy/archived-auth/ and is never deleted
or printed. A symlinked auth.json is archived as a link and its target is not
touched, unless the target is itself archived; then the extra link is just removed.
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
import secrets
import shutil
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
home = Path(codex_home or Path.home() / ".codex")
config = home / "config.toml"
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

# The home as Codex sees it, and the directory of a symlinked config.toml.
auth_homes = list(dict.fromkeys([home.resolve(), config.parent]))
state_home = Path(os.environ.get("XDG_STATE_HOME", ""))
if not state_home.is_absolute():  # The XDG spec says to ignore relative paths.
    state_home = Path.home() / ".local" / "state"
archive_dir = (state_home / "codex-proxy" / "archived-auth").resolve()


def find_leftover_auth() -> list[Path]:
    found = [path / "auth.json" for path in auth_homes if os.path.lexists(path / "auth.json")]
    for path in found:
        if not path.is_symlink() and not path.is_file():
            die(f"{path} is not a regular file or a symlink; move it away first")
    # /run holds agenix secrets and does not survive a reboot.
    if found and any(archive_dir.is_relative_to(d.resolve()) for d in (home, Path("/run"))):
        die(f"cannot archive auth.json in {archive_dir}; set XDG_STATE_HOME to another directory")
    return found


def prepare_archive_dir() -> None:
    try:
        archive_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        archive_dir.chmod(0o700)
    except OSError as error:
        die(f"cannot prepare {archive_dir}: {error.strerror}")


def fsync_dir(path: Path) -> None:
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def fingerprint(info: os.stat_result) -> tuple:
    return info.st_dev, info.st_ino, info.st_mode, info.st_size, info.st_mtime_ns


def is_extra_link(source: Path) -> bool:
    """Whether source links to another leftover, so archiving both would leave a dangling link."""
    if not source.is_symlink():
        return False
    target = source.parent / os.readlink(source)
    next_hop = os.path.join(os.path.realpath(target.parent), target.name)
    others = [str(path) for path in leftover_auth if path != source]
    return next_hop in others or os.path.realpath(target) in others


def archive(source: Path) -> Path:
    """Copy to the archive, then unlink. This also works across filesystems."""
    name = f"auth.json.{time.strftime('%Y%m%d%H%M%S')}-{secrets.token_hex(4)}"
    target, staged = archive_dir / name, archive_dir / f".{name}.partial"
    seen = fingerprint(source.lstat())
    if source.is_symlink():
        # Keep the link, made absolute, so its target is neither read nor moved.
        os.symlink(source.parent / os.readlink(source), target)
    else:
        try:
            with open(os.open(source, os.O_RDONLY | os.O_NOFOLLOW), "rb") as reader:
                seen = fingerprint(os.fstat(reader.fileno()))
                flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
                with open(os.open(staged, flags, 0o600), "wb") as writer:
                    shutil.copyfileobj(reader, writer)
                    writer.flush()
                    os.fsync(writer.fileno())
            os.replace(staged, target)
        except BaseException:
            staged.unlink(missing_ok=True)
            raise
    try:
        fsync_dir(archive_dir)
        if fingerprint(source.lstat()) != seen:  # Codex rewrites this file on a token refresh.
            die(f"{source} changed while it was archived; run this again")
        source.unlink()
    except BaseException:
        # Retries must not pile up copies, but never remove the only one.
        if os.path.lexists(source):
            target.unlink()
        raise
    fsync_dir(source.parent)
    return target


def archive_leftover_auth() -> None:
    if leftover_auth and not dry_run:
        prepare_archive_dir()
    # Extra links go first: a retry could not tell that a dangling one was extra.
    extra_links = [path for path in leftover_auth if is_extra_link(path)]
    for source in extra_links + [path for path in leftover_auth if path not in extra_links]:
        extra = source in extra_links
        if dry_run:
            action = "remove extra link" if extra else "archive"
            print(f"codex proxy: would {action} {source}" + ("" if extra else f" in {archive_dir}"))
            continue
        try:
            if extra:
                source.unlink()
                print(f"codex proxy: removed extra link {source}")
            else:
                print(f"codex proxy: archived {source} to {archive(source)}")
        except OSError as error:
            die(f"could not archive {source}: {error.strerror}; run this again")


leftover_auth = find_leftover_auth()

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
    archive_leftover_auth()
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
    archive_leftover_auth()
    raise SystemExit(0)


def write_beside(name_prefix: str, content: bytes, mode: int) -> str:
    fd, name = tempfile.mkstemp(prefix=name_prefix, dir=config.parent)
    with os.fdopen(fd, "wb") as handle:
        handle.write(content)
    os.chmod(name, mode)
    return name


if leftover_auth:
    prepare_archive_dir()  # Fail before the profile changes, not after.
backup = write_beside(f"config.toml.bak-{time.strftime('%Y%m%d%H%M%S')}-", original, 0o600)
staged = write_beside(".config.toml.", updated.encode(), stat.S_IMODE(config.stat().st_mode))
if config.read_bytes() != original:  # Codex also writes this file.
    os.unlink(staged)
    os.unlink(backup)
    die(f"{config} changed during the edit; run this again")
os.replace(staged, config)
print(f"codex proxy: updated {config} (backup: {backup})")
archive_leftover_auth()
PY
