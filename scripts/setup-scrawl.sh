#!/usr/bin/env bash

set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_SCRIPT="${DOTFILES_DIR}/config/scrawl/transcribe-scribe.py"
SCRAWL_DIR="${HOME}/.config/scrawl"
DEST_SCRIPT="${SCRAWL_DIR}/transcribe-scribe.py"
SECRETS_FILE="${SCRAWL_DIR}/secrets.env"
CONFIG_FILE="${SCRAWL_DIR}/config.json"

non_interactive=false

usage() {
  cat <<'EOF'
Usage: ./scripts/setup-scrawl.sh [--non-interactive]

Sets up the Scrawl custom transcriber (ElevenLabs Scribe v3 + optional
OpenRouter Claude Haiku 5.5 cleanup):
  1. Symlinks config/scrawl/transcribe-scribe.py -> ~/.config/scrawl/transcribe-scribe.py
  2. Creates ~/.config/scrawl/secrets.env (mode 0600) if it does not already exist
  3. Patches ~/.config/scrawl/config.json (mode 0600) while preserving existing keys

Environment variables (optional; prompted interactively if unset):
  ELEVENLABS_API_KEY   Required when creating secrets.env
  OPENROUTER_API_KEY   Optional; enables Haiku 5.5 transcript cleanup

Options:
  --non-interactive    Never prompt; require ELEVENLABS_API_KEY in env if secrets.env is missing
  -h, --help           Show this help
EOF
}

while (($#)); do
  case "$1" in
    --non-interactive)
      non_interactive=true
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'Unknown option: %s\n' "$1" >&2
      usage >&2
      exit 1
      ;;
  esac
  shift
done

if [[ ! -f "$SRC_SCRIPT" ]]; then
  printf 'Error: transcriber script not found at %s\n' "$SRC_SCRIPT" >&2
  exit 1
fi

if [[ ! -x "$SRC_SCRIPT" ]]; then
  chmod 755 "$SRC_SCRIPT"
fi

mkdir -p "$SCRAWL_DIR"
ln -sfn "$SRC_SCRIPT" "$DEST_SCRIPT"
printf 'Linked %s -> %s\n' "$DEST_SCRIPT" "$SRC_SCRIPT"

if [[ -e "$SECRETS_FILE" ]]; then
  chmod 600 "$SECRETS_FILE"
  printf 'Kept existing %s (mode 0600)\n' "$SECRETS_FILE"
else
  el_key="${ELEVENLABS_API_KEY:-}"
  or_key="${OPENROUTER_API_KEY:-}"

  if [[ -z "$el_key" ]]; then
    if $non_interactive || [[ ! -t 0 ]]; then
      printf 'Error: ELEVENLABS_API_KEY must be set in the environment to create %s non-interactively\n' "$SECRETS_FILE" >&2
      exit 1
    fi
    read -rs -p "ElevenLabs API key (required): " el_key
    printf '\n'
    el_key="${el_key%$'\r'}"
    if [[ -z "$el_key" ]]; then
      printf 'Error: ElevenLabs API key cannot be empty\n' >&2
      exit 1
    fi
  fi

  if [[ -z "$or_key" ]] && ! $non_interactive && [[ -t 0 ]] && [[ -z "${OPENROUTER_API_KEY+x}" ]]; then
    read -rs -p "OpenRouter API key (optional, Enter to skip): " or_key
    printf '\n'
    or_key="${or_key%$'\r'}"
  fi

  if [[ "$el_key" == *$'\n'* ]] || [[ "$or_key" == *$'\n'* ]]; then
    printf 'Error: API keys must be single-line values\n' >&2
    exit 1
  fi

  (
    umask 077
    tmp_secrets="$(mktemp "${SCRAWL_DIR}/.secrets.env.XXXXXX")"
    trap 'rm -f "$tmp_secrets"' EXIT
    chmod 600 "$tmp_secrets"
    {
      printf 'ELEVENLABS_API_KEY=%s\n' "$el_key"
      if [[ -n "$or_key" ]]; then
        printf 'OPENROUTER_API_KEY=%s\n' "$or_key"
      fi
    } >"$tmp_secrets"
    mv "$tmp_secrets" "$SECRETS_FILE"
    trap - EXIT
  )
  chmod 600 "$SECRETS_FILE"
  printf 'Created %s (mode 0600)\n' "$SECRETS_FILE"
fi

/usr/bin/python3 - "$CONFIG_FILE" "$DEST_SCRIPT" <<'PY'
import json
import os
import sys
import tempfile

config_path = sys.argv[1]
script_path = sys.argv[2]

data = {}
if os.path.exists(config_path):
    with open(config_path, "r", encoding="utf-8") as f:
        loaded = json.load(f)
    if not isinstance(loaded, dict):
        raise SystemExit(
            "Error: {0} must contain a JSON object".format(config_path)
        )
    data = loaded

data["transcriber"] = "command"
data["transcribeCommand"] = [script_path, "{audio}"]

parent_dir = os.path.dirname(config_path)
fd, tmp_path = tempfile.mkstemp(prefix=".config.json.", dir=parent_dir)
try:
    os.chmod(tmp_path, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp_path, config_path)
    os.chmod(config_path, 0o600)
except Exception:
    if os.path.exists(tmp_path):
        os.unlink(tmp_path)
    raise
PY

printf 'Updated %s (mode 0600)\n' "$CONFIG_FILE"
