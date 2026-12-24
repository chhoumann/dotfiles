#!/usr/bin/env bash
# Tests for the Codex check in agent-auth-doctor. Every other service is a stub.
set -euo pipefail

doctor="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent-auth-doctor"
root="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/agent-auth-doctor-test.XXXXXX")" && pwd -P)"
bin="$root/bin"
failures=0
unset CODEX_HOME OP_SERVICE_ACCOUNT_TOKEN_FILE AGENT_AUTH_CONFIG AGENT_AUTH_PROBE_REPO
umask 022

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

mkdir "$bin"
stub() {
  {
    echo '#!/usr/bin/env bash'
    cat
  } >"$bin/$1"
  chmod +x "$bin/$1"
}
stub op <<<'echo "[{\"name\":\"Agents\"}]"'
stub github-app-token <<<'echo ghs_fake'
stub gh <<<'echo 1'
stub git <<<'exit 0'
stub claude <<<'echo "{\"loggedIn\":true}"'
# Like codex-cli 0.180.0, which looks only for a native login.
stub codex <<'EOF'
[[ "$*" == "login status" ]] || exit 2
if [[ -e "${CODEX_HOME:-$HOME/.codex}/auth.json" ]]; then
  echo "Logged in using ChatGPT"
else
  echo "Not logged in"
  exit 1
fi
EOF

# Reads config.toml from stdin.
new_home() {
  home="$root/$1"
  mkdir -p "$home/.codex" "$home/.config/agent-auth" "$home/.config/cliproxy"
  echo '{"onePasswordVault":"Agents","privateProbeRepository":"example/probe"}' >"$home/.config/agent-auth/config.json"
  echo fake >"$home/.config/agent-auth/op-service-account-token"
  echo not-a-real-key >"$home/.config/cliproxy/key"
  chmod 600 "$home/.config/agent-auth/op-service-account-token" "$home/.config/cliproxy/key"
  cat >"$home/.codex/config.toml"
}

proxy_home() {
  new_home "$1" <<EOF
model_provider = "cliproxy"

[model_providers.cliproxy.auth]
command = "cat"
args = ["$root/$1/.config/cliproxy/key"]
EOF
}

run() { HOME="$home" PATH="$bin:$PATH" "$doctor" >"$home/out" 2>&1; }
says() { grep -qxF "$1" "$home/out"; }
healthy() { run && says "$1" && says "claude_auth=ok"; }
fails_with() { ! run && says "$1" && ! grep -q '^claude_auth=' "$home/out"; }

proxy_home proxy
check "cliproxy without auth.json passes and reaches Claude" healthy "codex_auth=ok (cliproxy)"
check "the proxy key is not in the output" bash -c "! grep -q not-a-real-key '$home/out'"
mv "$home/.codex" "$home/elsewhere"
export CODEX_HOME="$home/elsewhere"
check "CODEX_HOME selects the profile" healthy "codex_auth=ok (cliproxy)"
unset CODEX_HOME

proxy_home broken
key="$home/.config/cliproxy/key"
echo '{}' >"$home/.codex/auth.json" # A native login must not hide a broken key.
chmod 644 "$key"
check "a key others can read fails" fails_with "codex_auth=cliproxy_key_bad_mode:644"
chmod 200 "$key"
check "an unreadable key fails" fails_with "codex_auth=cliproxy_key_unreadable"
chmod 600 "$key"
: >"$key"
check "an empty key fails" fails_with "codex_auth=cliproxy_key_empty"
rm "$key"
check "a missing key fails" fails_with "codex_auth=cliproxy_key_missing"
mkdir "$key"
check "a key directory fails" fails_with "codex_auth=cliproxy_key_not_a_file"
echo 'model_provider = "cliproxy"' >"$home/.codex/config.toml"
check "a profile without a key command fails" fails_with "codex_auth=cliproxy_key_not_configured"
echo 'token = "placeholder' >"$home/.codex/config.toml"
check "an invalid profile fails" fails_with "codex_auth=bad_config"
check "an invalid profile is not echoed" bash -c "! grep -q placeholder '$home/out'"

new_home direct <<<'model = "gpt-6.3-astra"'
check "a direct profile without a login fails" bash -c "! HOME='$home' PATH='$bin:$PATH' '$doctor'"
echo '{}' >"$home/.codex/auth.json"
check "a direct login passes" healthy "codex_auth=ok"
rm "$home/.codex/config.toml"
check "a direct login without a profile passes" healthy "codex_auth=ok"
stub python3 <<<'exit 1'
stub uv <<<'exit 1'
check "a direct login does not need Python 3.11" healthy "codex_auth=ok"

printf 'test files: %s\n' "$root"
((failures == 0))
