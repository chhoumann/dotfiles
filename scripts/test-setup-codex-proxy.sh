#!/usr/bin/env bash
# Tests for setup-codex-proxy.sh. Uses throwaway homes and a fake key only.
set -euo pipefail

script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/setup-codex-proxy.sh"
root="$(mktemp -d "${TMPDIR:-/tmp}/codex-proxy-test.XXXXXX")"
url="https://proxy.example.test/v1"
fake_key="not-a-real-key"
failures=0
unset CODEX_HOME

check() {
  local label="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    printf 'PASS %s\n' "$label"
  else
    printf 'FAIL %s\n' "$label"
    failures=$((failures + 1))
  fi
}

new_home() {
  home="$root/$1"
  mkdir -p "$home/.codex" "$home/.config/cliproxy"
  printf '%s\n' "$fake_key" >"$home/.config/cliproxy/key"
  chmod 600 "$home/.config/cliproxy/key"
  printf '{"native":"login"}\n' >"$home/.codex/auth.json"
  cat >"$home/.codex/config.toml"
  chmod 600 "$home/.codex/config.toml"
  cp "$home/.codex/config.toml" "$home/before.toml"
}

run() { HOME="$home" "$script" "$@" >"$home/out" 2>&1; }
refuses() { ! run "$@"; }
unchanged() { cmp "$home/before.toml" "$home/.codex/config.toml"; }
backups() { find "$home/.codex" -name 'config.toml.bak-*' | wc -l | tr -d ' '; }

# Check the result with whichever Python the script itself would accept.
py=python3
"$py" -c 'import tomllib' 2>/dev/null || py="$(uv python find '>=3.11')"
only_managed_keys_changed() {
  "$py" - "$home" "$url" <<'PY'
import sys, tomllib
from pathlib import Path
home, url = Path(sys.argv[1]), sys.argv[2]
old = tomllib.loads((home / "before.toml").read_text())
new = tomllib.loads((home / ".codex/config.toml").read_text())
assert new.pop("model_provider") == "cliproxy"
assert new["model_providers"].pop("cliproxy") == {
    "name": "CLIProxyAPI", "base_url": url, "model_catalog_url": url + "/models",
    "wire_api": "responses", "supports_websockets": True,
    "auth": {"command": "cat", "args": [str(home / ".config/cliproxy/key")]},
}
assert new["features"].pop("api_key_model_discovery") is True
old.pop("model_provider", None)
old.get("model_providers", {}).pop("cliproxy", None)
old.get("features", {}).pop("api_key_model_discovery", None)
for data in (old, new):
    for name in ("model_providers", "features"):
        if not data.get(name):
            data.pop(name, None)
assert old == new
PY
}

new_home mac <<'EOF'
# keep this comment
model = "gpt-6.3-astra"
model_reasoning_effort = "high"
notify = [
  "/Applications/Example.app/notify",
  "turn-ended",
]

[features]
goals = true

[mcp_servers.example]
command = "example"
args = ["mcp"]

[projects."/Users/me/Developer/app"]
trust_level = "trusted"
EOF
check "install mode leaves a native profile alone" run
check "native profile is byte-identical" unchanged
check "dry run succeeds" run --base-url "$url" --dry-run
check "dry run writes nothing" unchanged
check "enable succeeds" run --base-url "$url"
check "only managed keys change" only_managed_keys_changed
check "comments survive" grep -qx '# keep this comment' "$home/.codex/config.toml"
check "native login survives" grep -qx '{"native":"login"}' "$home/.codex/auth.json"
check "key is not in the profile" bash -c "! grep -q '$fake_key' '$home/.codex/config.toml'"
check "key is not in the output" bash -c "! grep -q '$fake_key' '$home/out'"
check "one backup" test "$(backups)" = 1
cp "$home/.codex/config.toml" "$home/before.toml"
check "second run succeeds" run --base-url "$url"
check "install mode succeeds" run
check "repeat runs change nothing" unchanged
check "repeat runs add no backup" test "$(backups)" = 1

new_home inline <<'EOF'
model_provider = "cliproxy"

[model_providers.cliproxy]
base_url = "https://proxy.example.test/v1"
experimental_bearer_token = "placeholder"

[model_providers.other]
name = "Other"
base_url = "https://other.example.test/v1"
EOF
check "install mode repairs an inline credential" run
check "repair keeps other providers" only_managed_keys_changed

new_home symlink <<'EOF'
model = "gpt-6.3-astra"
EOF
mv "$home/.codex/config.toml" "$home/real.toml"
ln -s "$home/real.toml" "$home/.codex/config.toml"
check "symlinked profile is edited" run --base-url "$url"
check "symlink survives" test -L "$home/.codex/config.toml"
check "symlinked profile is correct" only_managed_keys_changed

new_home refuse <<'EOF'
model = "gpt-6.3-astra"
features = { goals = true }
EOF
check "refuses a layout it cannot edit" refuses --base-url "$url"
check "refuses a plain http endpoint" refuses --base-url "http://proxy.example.test/v1"
check "refuses a relative key path" refuses --base-url "$url" --key-file key
chmod 644 "$home/.config/cliproxy/key"
check "refuses a key others can read" refuses --base-url "$url"
: >"$home/.config/cliproxy/key"
chmod 600 "$home/.config/cliproxy/key"
check "refuses an empty key" refuses --base-url "$url"
check "refuses a missing key" refuses --base-url "$url" --key-file "$home/missing"
check "refusals write nothing" unchanged

new_home invalid <<'EOF'
token = "placeholder
EOF
check "refuses invalid TOML" refuses --base-url "$url"
check "invalid TOML is not echoed" bash -c "! grep -q placeholder '$home/out'"

printf 'test files: %s\n' "$root"
((failures == 0))
