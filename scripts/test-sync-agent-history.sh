#!/usr/bin/env bash
# Tests for bootstrap/sync-agent-history.sh. Uses throwaway homes only.
set -euo pipefail

scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(mktemp -d "${TMPDIR:-/tmp}/agent-history-test.XXXXXX")"
trap 'rm -rf "$root"' EXIT
failures=0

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
  mkdir -p "$home/.claude" "$home/.codex" "$home/.gemini"
}
run() { HOME="$home" "$scripts/bootstrap/sync-agent-history.sh" >"$home/out" 2>&1; }
refuses() { ! run; }

claude() { jq -e "$1" "$home/.claude/settings.json"; }
gemini() { jq -e "$1" "$home/.gemini/settings.json"; }
py=python3
"$py" -c 'import tomllib' 2>/dev/null || py="$(uv python find '>=3.11')"
# Evaluates a Python expression with the live Codex config as `c`.
codex() {
  "$py" - "$home/.codex/config.toml" "$1" <<'PY'
import sys, tomllib
c = tomllib.loads(open(sys.argv[1]).read())
sys.exit(not eval(sys.argv[2]))
PY
}
keeps_codex_history() { codex 'c["history"] == {"persistence": "save-all"}'; }
private() {
  "$py" -c 'import os, sys; sys.exit(any(os.stat(p).st_mode & 0o777 != 0o600 for p in sys.argv[1:]))' "$@"
}

home="$root/fresh"
mkdir -p "$home"
check "fresh home syncs" run
check "fresh home keeps Claude transcripts for a year" claude '. == {cleanupPeriodDays: 365}'
check "fresh home keeps Gemini sessions for a year" gemini '. == {general: {sessionRetention: {enabled: true, maxAge: "365d"}}}'
check "new files are private" private "$home/.claude/settings.json" "$home/.gemini/settings.json"
check "no partial Codex config is created" test ! -e "$home/.codex/config.toml"

new_home existing
echo '{"cleanupPeriodDays":30,"hooks":{"Stop":[]}}' >"$home/.claude/settings.json"
echo '{"security":{"auth":"x"},"general":{"vimMode":true,"sessionRetention":{"enabled":true,"maxAge":"30d","warningAcknowledged":true}}}' >"$home/.gemini/settings.json"
cat >"$home/.codex/config.toml" <<'TOML'
model = "local-model"

[features]
goals = false
TOML
files=("$home/.claude/settings.json" "$home/.gemini/settings.json" "$home/.codex/config.toml")
chmod 600 "${files[@]}"
check "existing home syncs" run
check "only the Claude retention changes" claude '. == {cleanupPeriodDays: 365, hooks: {Stop: []}}'
check "only the Gemini retention changes" gemini '. == {security: {auth: "x"}, general: {vimMode: true, sessionRetention: {enabled: true, maxAge: "365d", warningAcknowledged: true}}}'
check "only the Codex history is added" codex 'c == {"model": "local-model", "features": {"goals": False}, "history": {"persistence": "save-all"}}'
check "private files stay private" private "${files[@]}"
cat "${files[@]}" >"$home/first"
check "second sync succeeds" run
cat "${files[@]}" >"$home/second"
check "second sync changes nothing" cmp "$home/first" "$home/second"

new_home linked
cp "$scripts/../claude/settings.json" "$home/repo.json"
ln -s "$home/repo.json" "$home/.claude/settings.json"
check "linked Claude settings sync" run
check "link survives" test -L "$home/.claude/settings.json"
check "linked repo file is not reformatted" cmp "$scripts/../claude/settings.json" "$home/repo.json"

new_home capped
cat >"$home/.codex/config.toml" <<'TOML'
[history]
max_bytes = 1048576
persistence = "none"

# keep this comment
[mcp_servers.other]
command = "other"
max_bytes = 5
TOML
check "capped home syncs" run
check "Codex history cap is removed" keeps_codex_history
check "other tables survive" codex 'c["mcp_servers"]["other"] == {"command": "other", "max_bytes": 5}'
check "comments survive" grep -qx '# keep this comment' "$home/.codex/config.toml"

new_home inline
echo 'history = { persistence = "none" }' >"$home/.codex/config.toml"
cp "$home/.codex/config.toml" "$home/before.toml"
check "inline Codex history is refused" refuses
check "refusal names the fix" grep -q 'into a \[history\] table' "$home/out"
check "refusal keeps the Codex config" cmp "$home/before.toml" "$home/.codex/config.toml"

new_home blank
printf ' \n\n' >"$home/.gemini/settings.json"
check "blank settings sync" run
check "blank settings keep sessions for a year" gemini '.general.sessionRetention.maxAge == "365d"'

new_home invalid
echo '{"general":' >"$home/.gemini/settings.json"
cp "$home/.gemini/settings.json" "$home/before.json"
check "invalid settings are refused" refuses
check "refusal keeps the file" cmp "$home/before.json" "$home/.gemini/settings.json"

((failures == 0))
