#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
root="$(mktemp -d)"
echo "test files: $root"
unset GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
export HOME="$root" XDG_CONFIG_HOME="$root/.config" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME/.claude" "$HOME/bin"
# Avoid dependencies on a running user service manager or installed runtimes.
printf '#!/bin/sh\nexit 0\n' >"$HOME/bin/stub"
chmod +x "$HOME/bin/stub"
for name in systemctl claude codex atuin node zsh; do ln -s stub "$HOME/bin/$name"; done
export PATH="$HOME/bin:$PATH"
settings="$HOME/.claude/settings.json"
git init -q "$root/repo"
cd "$root/repo"
git config core.hooksPath "$repo/config/git/hooks"

check() {
  local status=0
  "$repo/scripts/agent-host-doctor" --json >"$root/report" || status=$?
  if ((status > 1)) || ! jq -e --arg claude "$1" --arg hook "$2" '
    (.checks | map({key:.id, value:.status}) | from_entries)
    | .claude_attribution == $claude and .git_commit_msg_hook == $hook
  ' "$root/report" >/dev/null; then
    echo "FAIL $3 (expected claude_attribution=$1 git_commit_msg_hook=$2)"
    cat "$root/report"
    exit 1
  fi
  echo "PASS $3"
}

check fail fail "missing settings and global hook despite repo override"
echo '{' >"$settings"
check fail fail "invalid JSON"
echo '{}' >"$settings"
check fail fail "missing attribution"
echo '{"attribution":false}' >"$settings"
check fail fail "boolean attribution"
jq '.attribution.pr = "stale"' "$repo/claude/settings.json" >"$settings"
check fail fail "non-empty PR attribution"
jq '.attribution.sessionUrl = true' "$repo/claude/settings.json" >"$settings"
check fail fail "session link enabled"
jq '.includeCoAuthoredBy = true' "$repo/claude/settings.json" >"$settings"
check fail fail "legacy attribution enabled"
cp "$repo/claude/settings.json" "$settings"
hooks="$HOME/.config/git/hooks"
mkdir -p "$hooks"
cp "$repo/gitconfig" "$HOME/.gitconfig"
git config core.hooksPath .husky/_
check pass fail "missing hook"
printf '#!/bin/sh\nexit 0\n' >"$hooks/commit-msg"
check pass fail "non-executable hook"
chmod +x "$hooks/commit-msg"
check pass fail "ineffective hook"
cp "$repo/config/git/hooks/"{commit-msg,_chain} "$hooks/"
check pass pass "global hook despite repo override"
mv "$HOME/.gitconfig" "$HOME/system"
unset GIT_CONFIG_NOSYSTEM
export GIT_CONFIG_SYSTEM="$HOME/system"
check pass pass "system hook"

# Reports the status of the process-argument check when $1 is the only process.
check_argv() {
  printf '#!/bin/sh\ncat <<"ARGS"\n%s\nARGS\n' "$1" >"$HOME/bin/ps"
  chmod +x "$HOME/bin/ps"
  local status=0 actual
  "$repo/scripts/agent-host-doctor" --json >"$root/report" || status=$?
  actual="$(jq -r '.checks[] | select(.id == "secret_argv") | .status' "$root/report")"
  if ((status > 1)) || [[ "$actual" != "$2" ]]; then
    echo "FAIL $3 (expected secret_argv=$2, got $actual)"
    exit 1
  fi
  echo "PASS $3"
}

check_argv 'server --token abc123' fail "token value in arguments"
check_argv 'server --api-key=abc123' fail "API key value in arguments"
check_argv 'server --token /run/server.token --port 1' pass "token file path in arguments"
check_argv 'server --token /run/server.token --password abc123' fail "password next to a token file path"
