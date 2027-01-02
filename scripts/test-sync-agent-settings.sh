#!/usr/bin/env bash
# Tests for bootstrap/sync-agent-settings.sh. Uses throwaway homes only.
set -euo pipefail

scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(mktemp -d "${TMPDIR:-/tmp}/agent-settings-test.XXXXXX")"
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
  mkdir -p "$home/.claude" "$home/.codex"
}
run() { HOME="$home" "$scripts/bootstrap/sync-agent-settings.sh" >"$home/out" 2>&1; }

claude() { jq -e "$1" "$home/.claude/settings.json"; }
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
# Matches when the hooks are exactly $1 plus the session-env guard, added last.
hooks_are() {
  claude ".hooks == ($1 | .UserPromptSubmit += [{hooks: [{type: \"command\", command: \"\\\"\$HOME/.claude/hooks/dedupe-session-env.sh\\\"\"}]}])"
}
keeps_history() { codex 'c["history"] == {"persistence": "save-all"}'; }

no_attribution() {
  claude '.attribution == {"commit":"","pr":"","sessionUrl":false} and .includeCoAuthoredBy == false'
}

new_home fresh
check "fresh home syncs" run
check "fresh home keeps Claude transcripts for a year" claude '.cleanupPeriodDays == 365'
check "fresh home keeps all Codex history" keeps_history
check "fresh home turns off Codex analytics" codex 'c["analytics"] == {"enabled": False}'
check "fresh home shows Codex the skill descriptions" codex 'c["features"]["omit_skill_descriptions"] is False'
check "fresh home disables attribution" no_attribution
check "fresh home gets the session-env guard" hooks_are '{}'

for stale in false '{"commit":"foo","extra":1}'; do
  new_home "stale-$(jq -r type <<<"$stale")"
  settings="$home/.claude/settings.json"
  jq -n --argjson old "$stale" '{attribution:$old, includeCoAuthoredBy:true}' >"$settings"
  chmod 600 "$settings"
  check "sync with attribution $stale" run
  check "replace attribution $stale" no_attribution
  check "keep private settings mode" "$py" -c 'import os, sys; assert os.stat(sys.argv[1]).st_mode & 0o777 == 0o600' "$settings"
done

new_home existing
other_hooks='{"Stop": [], "UserPromptSubmit": [{"hooks": [{"type": "command", "command": "other"}]}]}'
host_plugins='{"rust-analyzer-lsp@claude-plugins-official": false}'
echo "{\"cleanupPeriodDays\": 30, \"hooks\": $other_hooks, \"enabledPlugins\": $host_plugins}" >"$home/.claude/settings.json"
cat >"$home/.codex/config.toml" <<'TOML'
model = "local-model"

[features]
goals = false
TOML
check "existing home syncs" run
check "short Claude retention is raised" claude '.cleanupPeriodDays == 365'
check "local Claude hooks survive next to the guard" hooks_are "$other_hooks"
check "a plugin this host disabled stays disabled" claude ".enabledPlugins | contains($host_plugins)"
check "local Codex keys survive" codex 'c["model"] == "local-model" and c["features"] == {"goals": False}'
cp "$home/.claude/settings.json" "$home/claude.first"
cp "$home/.codex/config.toml" "$home/codex.first"
check "second sync succeeds" run
check "second sync keeps Claude settings" cmp "$home/claude.first" "$home/.claude/settings.json"
check "second sync keeps Codex config" cmp "$home/codex.first" "$home/.codex/config.toml"

new_home longer
echo '{"cleanupPeriodDays": 3650}' >"$home/.claude/settings.json"
check "home with longer retention syncs" run
check "longer Claude retention survives" claude '.cleanupPeriodDays == 3650'

printf 'test files: %s\n' "$root"
((failures == 0))
