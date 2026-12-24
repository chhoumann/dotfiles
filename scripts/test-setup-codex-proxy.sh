#!/usr/bin/env bash
# Tests for setup-codex-proxy.sh. Uses throwaway homes and a fake key only.
set -euo pipefail

script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/setup-codex-proxy.sh"
# The script prints resolved paths, and TMPDIR is behind a symlink on macOS.
root="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/codex-proxy-test.XXXXXX")" && pwd -P)"
url="https://proxy.example.test/v1"
fake_key="not-a-real-key"
fake_login='{"native":"login"}'
failures=0
unset CODEX_HOME XDG_STATE_HOME
umask 022 # A strict caller umask would hide a wrong file mode.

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
  printf '%s\n' "$fake_login" >"$home/.codex/auth.json"
  cat >"$home/.codex/config.toml"
  chmod 600 "$home/.codex/config.toml"
  cp "$home/.codex/config.toml" "$home/before.toml"
}

run() { HOME="$home" "$script" "$@" >"$home/out" 2>&1; }
refuses() { ! run "$@"; }
unchanged() { cmp "$home/before.toml" "$home/.codex/config.toml"; }
backups() { find "$home/.codex" -name 'config.toml.bak-*' | wc -l | tr -d ' '; }

archive_dir() { printf '%s\n' "${XDG_STATE_HOME:-$home/.local/state}/codex-proxy/archived-auth"; }
archived() { find "$(archive_dir)" -mindepth 1 "$@" 2>/dev/null | wc -l | tr -d ' '; }
login_untouched() { grep -qxF "$fake_login" "$home/.codex/auth.json" && test "$(archived)" = 0; }
no_login() { ! test -e "$home/.codex/auth.json" && ! test -L "$home/.codex/auth.json"; }
# Exactly one private file with the login, in a private directory, and nothing else.
login_archived() {
  no_login && test "$(archived)" = 1 &&
    test "$(archived -type f -name 'auth.json.*' -perm 600)" = 1 &&
    test -n "$(find "$(archive_dir)" -prune -perm 700)" &&
    grep -rqxF "$fake_login" "$(archive_dir)"
}
silent_about_login() { ! grep -q native "$home/out"; }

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
check "skipped profile keeps its native login" login_untouched
check "dry run succeeds" run --base-url "$url" --dry-run
check "dry run writes nothing" unchanged
check "dry run reports the pending archive" grep -qF "would archive $home/.codex/auth.json in $(archive_dir)" "$home/out"
check "dry run keeps the native login" login_untouched
check "dry run creates no archive directory" test ! -e "$(archive_dir)"
check "enable succeeds" run --base-url "$url"
check "only managed keys change" only_managed_keys_changed
check "comments survive" grep -qx '# keep this comment' "$home/.codex/config.toml"
check "native login is archived" login_archived
check "native login is not in the output" silent_about_login
check "key is not in the profile" bash -c "! grep -q '$fake_key' '$home/.codex/config.toml'"
check "key is not in the output" bash -c "! grep -q '$fake_key' '$home/out'"
check "one backup" test "$(backups)" = 1
cp "$home/.codex/config.toml" "$home/before.toml"
check "second run succeeds" run --base-url "$url"
check "install mode succeeds" run
check "repeat runs change nothing" unchanged
check "repeat runs add no backup" test "$(backups)" = 1
check "repeat runs keep the archive" login_archived

# The profile is now up to date, so only the leftover login needs work.
printf '%s\n' "$fake_login" >"$home/.codex/auth.json"
check "up-to-date dry run succeeds" run --dry-run
check "up-to-date dry run reports the pending archive" grep -qF "would archive $home/.codex/auth.json" "$home/out"
check "up-to-date dry run keeps the login" test -f "$home/.codex/auth.json"
check "up-to-date dry run adds no archive" test "$(archived)" = 1
chmod 755 "$(archive_dir)"
check "up-to-date repair succeeds" run
check "up-to-date repair changes no config" unchanged
check "up-to-date repair removes the login" no_login
check "each archive is a separate private file" test "$(archived -type f -perm 600)" = 2
check "a loose archive directory is tightened" test -n "$(find "$(archive_dir)" -prune -perm 700)"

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
check "repair archives the native login" login_archived

new_home symlink <<'EOF'
model = "gpt-6.3-astra"
EOF
mv "$home/.codex/config.toml" "$home/real.toml"
ln -s "$home/real.toml" "$home/.codex/config.toml"
printf '%s\n' "$fake_login" >"$home/auth.json"
check "symlinked profile is edited" run --base-url "$url"
check "symlink survives" test -L "$home/.codex/config.toml"
check "symlinked profile is correct" only_managed_keys_changed
check "login in the Codex home is archived" no_login
check "login beside the real profile is archived" test ! -e "$home/auth.json"
check "both logins are kept" test "$(archived -type f -perm 600)" = 2

new_home linkedhome <<'EOF'
model = "gpt-6.3-astra"
EOF
mv "$home/.codex" "$home/real-codex"
ln -s real-codex "$home/.codex"
check "symlinked Codex home is edited" run --base-url "$url"
check "symlinked Codex home archives one login" login_archived

new_home linkedauth <<'EOF'
model = "gpt-6.3-astra"
EOF
mv "$home/.codex/auth.json" "$home/shared.json"
ln -s ../shared.json "$home/.codex/auth.json"
check "symlinked login is accepted" run --base-url "$url"
check "symlinked login leaves the Codex home" no_login
check "symlinked login keeps its target" grep -qxF "$fake_login" "$home/shared.json"
check "symlinked login is archived as a link" test "$(archived -type l)" = 1
check "archived link still resolves" test "$(find "$(archive_dir)" -type l)" -ef "$home/shared.json"
ln -s missing.json "$home/.codex/auth.json"
check "dangling login link is accepted" run
check "dangling login link is archived" no_login

# auth.json links to the login beside the real profile, so there is only one login.
new_home extralink <<'EOF'
model = "gpt-6.3-astra"
EOF
mkdir "$home/shared"
mv "$home/.codex/config.toml" "$home/.codex/auth.json" "$home/shared/"
ln -s ../shared/config.toml "$home/.codex/config.toml"
ln -s ../shared/auth.json "$home/.codex/auth.json"
check "extra link dry run succeeds" run --base-url "$url" --dry-run
check "extra link dry run reports the link" grep -qF "would remove extra link $home/.codex/auth.json" "$home/out"
check "extra link dry run reports the login" grep -qF "would archive $home/shared/auth.json in" "$home/out"
check "extra link dry run keeps both" test "$home/.codex/auth.json" -ef "$home/shared/auth.json"
check "extra link is accepted" run --base-url "$url"
check "the login behind an extra link is archived once" login_archived
check "the login behind an extra link is moved" test ! -e "$home/shared/auth.json"

new_home directory <<'EOF'
model = "gpt-6.3-astra"
EOF
mkdir "$home/auth-dir"
mv "$home/.codex/auth.json" "$home/auth-dir/keep"
mv "$home/auth-dir" "$home/.codex/auth.json"
check "refuses an auth.json directory" refuses --base-url "$url"
check "refused directory says why" grep -q 'is not a regular file or a symlink' "$home/out"
check "refused directory is kept" grep -qxF "$fake_login" "$home/.codex/auth.json/keep"
check "refused directory keeps the profile" unchanged

# The real profile is writable, but auth.json cannot be removed from the Codex home.
new_home stuck <<'EOF'
model = "gpt-6.3-astra"
EOF
mv "$home/.codex/config.toml" "$home/real.toml"
ln -s "$home/real.toml" "$home/.codex/config.toml"
chmod 500 "$home/.codex"
check "fails when the login cannot be removed" refuses --base-url "$url"
check "failed removal says why" grep -qF "could not archive $home/.codex/auth.json: Permission denied" "$home/out"
check "failed removal comes after the profile update" only_managed_keys_changed
check "failed removal keeps the login and no copy" login_untouched
check "failed retry" refuses
check "failed retry keeps the login and no copy" login_untouched
chmod 700 "$home/.codex"
check "retry succeeds once the login can be removed" run
check "retry archives the login once" login_archived

shm=""
if [[ -d /dev/shm && -w /dev/shm && "$(stat -c %d /dev/shm)" != "$(stat -c %d "$root")" ]]; then
  shm="$(mktemp -d /dev/shm/codex-proxy-test.XXXXXX)"
  trap 'rm -r -- "$shm"' EXIT
  new_home crossfs <<'EOF'
model = "gpt-6.3-astra"
EOF
  export XDG_STATE_HOME="$shm"
  check "archives to another filesystem" run --base-url "$url"
  check "login on another filesystem is private and complete" login_archived
  unset XDG_STATE_HOME
else
  echo "SKIP archives to another filesystem (no separate /dev/shm)"
fi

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
check "refusals keep the native login" login_untouched

new_home unwritable <<'EOF'
model = "gpt-6.3-astra"
EOF
chmod 500 "$home/.codex"
check "fails when the profile cannot be written" refuses --base-url "$url"
chmod 700 "$home/.codex"
check "failed write keeps the profile" unchanged
check "failed write keeps the native login" login_untouched
export XDG_STATE_HOME="$home/.codex/state"
check "refuses an archive inside the Codex home" refuses --base-url "$url"
export XDG_STATE_HOME=/run/agenix
check "refuses an archive inside /run" refuses --base-url "$url"
check "refused archive says why" grep -q 'cannot archive auth.json in' "$home/out"
export XDG_STATE_HOME="$home/before.toml"
check "refuses an archive it cannot create" refuses --base-url "$url"
unset XDG_STATE_HOME
check "archive refusals keep the profile" unchanged
check "archive refusals keep the native login" login_untouched

new_home invalid <<'EOF'
token = "placeholder
EOF
check "refuses invalid TOML" refuses --base-url "$url"
check "invalid TOML is not echoed" bash -c "! grep -q placeholder '$home/out'"
check "invalid TOML keeps the native login" login_untouched

printf 'test files: %s\n' "$root"
((failures == 0))
