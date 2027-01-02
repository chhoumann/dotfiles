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
not() { ! "$@"; }
not_newer() { [[ ! "$1" -nt "$2" ]]; }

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
fresh_run() (umask 022 && run)
check "fresh home syncs" fresh_run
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
check "only the managed Codex keys are added" codex 'c == {"model": "local-model", "features": {"goals": False, "omit_skill_descriptions": False}, "history": {"persistence": "save-all"}, "analytics": {"enabled": False}}'
check "private files stay private" private "${files[@]}"
touch -t 202001010000 "${files[@]}" "$home/old"
check "second sync succeeds" run
for file in "${files[@]}"; do
  check "second sync does not write ${file#"$home/"}" not_newer "$file" "$home/old"
done

# An in-place write would also change the hard link. A replaced file leaves it alone.
new_home atomic
echo '{"cleanupPeriodDays":30}' >"$home/.claude/settings.json"
echo '{}' >"$home/.gemini/settings.json"
echo 'model = "m"' >"$home/.codex/config.toml"
files=(.claude/settings.json .gemini/settings.json .codex/config.toml)
for file in "${files[@]}"; do
  ln "$home/$file" "$home/$(dirname "$file").before"
  cp "$home/$file" "$home/$(dirname "$file").copy"
done
check "old files sync" run
for file in "${files[@]}"; do
  dir="$home/$(dirname "$file")"
  check "$file is replaced whole" cmp "$dir.before" "$dir.copy"
  check "$file changed" not cmp "$dir.copy" "$home/$file"
  check "$file leaves no temporary file" test "$(ls -A "$dir")" = "$(basename "$file")"
done

new_home linked
printf '{ "cleanupPeriodDays":365,\n\t"model": "m" }' >"$home/repo.json"
cp "$home/repo.json" "$home/repo.before"
ln -s ../repo.json "$home/.claude/settings.json"
check "linked settings sync" run
check "link survives" test -L "$home/.claude/settings.json"
check "right linked target is not reformatted" cmp "$home/repo.before" "$home/repo.json"
echo '{"cleanupPeriodDays":30}' >"$home/repo.json"
rm "$home/repo.before"
ln "$home/repo.json" "$home/repo.before"
check "linked settings with a low value sync" run
check "link survives the update" test -L "$home/.claude/settings.json"
check "linked target is raised" jq -e '. == {cleanupPeriodDays: 365}' "$home/repo.json"
check "linked target is replaced whole" grep -qx '{"cleanupPeriodDays":30}' "$home/repo.before"

new_home dangling
ln -s "$home/moved-checkout/settings.json" "$home/.claude/settings.json"
check "dangling Claude link does not fail the install" run
check "dangling link is reported" grep -q 'WARN.*dangling' "$home/out"
check "dangling link is left for the apps profile" test -L "$home/.claude/settings.json"
check "Gemini still syncs after a dangling link" gemini '.general.sessionRetention.maxAge == "365d"'

new_home longer
echo '{"cleanupPeriodDays":3650}' >"$home/.claude/settings.json"
check "home with longer retention syncs" run
check "longer Claude retention survives" claude '.cleanupPeriodDays == 3650'
echo '{"cleanupPeriodDays":null}' >"$home/.claude/settings.json"
check "home with null retention syncs" run
check "null Claude retention is set" claude '.cleanupPeriodDays == 365'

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

new_home analytics
cat >"$home/.codex/config.toml" <<'TOML'
# keep this comment
[analytics]
enabled = true
other = "kept"

[plugins."local"]
enabled = true
TOML
check "home with Codex analytics syncs" run
check "only Codex analytics are turned off" codex 'c["analytics"] == {"enabled": False, "other": "kept"} and c["plugins"] == {"local": {"enabled": True}}'
check "comments survive next to analytics" grep -qx '# keep this comment' "$home/.codex/config.toml"

new_home features
cat >"$home/.codex/config.toml" <<'TOML'
# keep this comment
[features]
goals = true
# keep this feature comment
omit_skill_descriptions = true
memories = false # keep this trailing comment

[features.local]
omit_skill_descriptions = true

[history]
persistence = "save-all"

[analytics]
enabled = false
TOML
cat >"$home/expected.toml" <<'TOML'
# keep this comment
[features]
omit_skill_descriptions = false
goals = true
# keep this feature comment
memories = false # keep this trailing comment

[features.local]
omit_skill_descriptions = true

[history]
persistence = "save-all"

[analytics]
enabled = false
TOML
check "home without Codex skill descriptions syncs" run
check "only the Codex skill descriptions change" cmp "$home/expected.toml" "$home/.codex/config.toml"
check "second sync with Codex features succeeds" run
check "second sync keeps Codex features" cmp "$home/expected.toml" "$home/.codex/config.toml"

new_home no-features
echo 'model = "m"' >"$home/.codex/config.toml"
check "home without Codex features syncs" run
check "missing Codex features are added" codex 'c["model"] == "m" and c["features"] == {"omit_skill_descriptions": False}'

new_home layouts
unchanged() { cmp "$home/before.toml" "$home/.codex/config.toml"; }
layout() { # label, then the Codex config on stdin
  cat >"$home/.codex/config.toml"
  cp "$home/.codex/config.toml" "$home/before.toml"
  label="$1"
}
analytics_off=$'\n[analytics]\nenabled = false'
descriptions_on=$'\n[features]\nomit_skill_descriptions = false'
while IFS= read -r config; do
  layout "$config" <<<"${config//|/$'\n'}$analytics_off$descriptions_on"
  check "accepted as is: $label" run
  check "not touched: $label" unchanged
done <<'TOML'
history = { persistence = "save-all" }
history.persistence = "save-all"
["history"]|persistence = "save-all"
[history]|"persistence" = 'save-all'
TOML
while IFS= read -r config; do
  layout "$config" <<<"${config//|/$'\n'}$analytics_off$descriptions_on"
  check "refused: $label" refuses
  check "not touched: $label" unchanged
  check "refusal names the file: $label" grep -q 'config.toml: .*not touching it' "$home/out"
done <<'TOML'
history = { persistence = "none" }
history = { persistence = "save-all", max_bytes = 5 }
["history"]|persistence = "none"
[history]|"persistence" = "none"
history = 5
[history|token = "secret-value"
TOML
check "refusal does not quote the config" not grep -q secret-value "$home/out"
layout "inline analytics" <<'TOML'
analytics = { enabled = true }
history = { persistence = "save-all" }
features = { omit_skill_descriptions = false }
TOML
check "refused: $label" refuses
check "not touched: $label" unchanged
check "refusal names the setting: $label" grep -q '^agent analytics: .*not touching it' "$home/out"
while IFS= read -r config; do
  layout "$config" <<<"$config"$'\n[history]\npersistence = "save-all"'"$analytics_off"
  check "refused: $label" refuses
  check "not touched: $label" unchanged
  check "refusal names the setting: $label" grep -q '^agent skill descriptions: .*not touching it' "$home/out"
  check "refusal does not quote the config: $label" not grep -q secret-value "$home/out"
done <<'TOML'
features = { goals = true, note = "secret-value" }
features = { omit_skill_descriptions = true, note = "secret-value" }
features = "secret-value"
TOML
layout "header in a string" <<'TOML'
notes = """
[history]
persistence = "none"
"""

[history]
persistence = "none"
TOML
check "$label syncs" run
check "$label survives" codex 'c == {"notes": "[history]\npersistence = \"none\"\n", "history": {"persistence": "save-all"}, "analytics": {"enabled": False}, "features": {"omit_skill_descriptions": False}}'

# Every candidate interpreter loads this module instead of the real tomllib.
new_home old-python
mkdir "$home/lib"
echo 'raise ImportError' >"$home/lib/tomllib.py"
echo 'model = "m"' >"$home/.codex/config.toml"
cp "$home/.codex/config.toml" "$home/before.toml"
old_python_run() (export PYTHONPATH="$home/lib" && run)
check "Python without tomllib does not fail the install" old_python_run
check "skipped Codex config is reported" grep -q 'WARN.*Python 3.11+' "$home/out"
check "skipped Codex config is not touched" unchanged
check "Claude still syncs without tomllib" claude '.cleanupPeriodDays == 365'

new_home blank
printf ' \n\n' >"$home/.gemini/settings.json"
check "blank settings sync" run
check "blank settings keep sessions for a year" gemini '.general.sessionRetention.maxAge == "365d"'

new_home invalid
echo '{"general":' >"$home/.gemini/settings.json"
cp "$home/.gemini/settings.json" "$home/before.json"
check "invalid settings are refused" refuses
check "refusal keeps the file" cmp "$home/before.json" "$home/.gemini/settings.json"
check "Claude still syncs next to invalid settings" claude '.cleanupPeriodDays == 365'

((failures == 0))
