#!/usr/bin/env bash
# Tests for bootstrap/sync-gemini-settings.sh. Uses throwaway homes only.
set -euo pipefail

scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(mktemp -d "${TMPDIR:-/tmp}/gemini-settings-test.XXXXXX")"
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
run() { HOME="$home" "$scripts/bootstrap/sync-gemini-settings.sh"; }
refuses() { ! run; }
gemini() { jq -e "$1" "$home/.gemini/settings.json"; }

home="$root/fresh"
mkdir -p "$home"
check "fresh home syncs" run
check "fresh home keeps sessions for a year" gemini '. == {general: {sessionRetention: {enabled: true, maxAge: "365d"}}}'

home="$root/existing"
mkdir -p "$home/.gemini"
echo '{"security":{"auth":"x"},"general":{"vimMode":true,"sessionRetention":{"enabled":true,"maxAge":"30d","warningAcknowledged":true}}}' >"$home/.gemini/settings.json"
check "existing home syncs" run
check "only the retention changes" gemini '. == {security: {auth: "x"}, general: {vimMode: true, sessionRetention: {enabled: true, maxAge: "365d", warningAcknowledged: true}}}'
cp "$home/.gemini/settings.json" "$home/first.json"
check "second sync succeeds" run
check "second sync changes nothing" cmp "$home/first.json" "$home/.gemini/settings.json"

home="$root/blank"
mkdir -p "$home/.gemini"
printf ' \n\n' >"$home/.gemini/settings.json"
check "blank settings sync" run
check "blank settings keep sessions for a year" gemini '.general.sessionRetention.maxAge == "365d"'

home="$root/invalid"
mkdir -p "$home/.gemini"
echo '{"general":' >"$home/.gemini/settings.json"
cp "$home/.gemini/settings.json" "$home/before.json"
check "invalid settings are refused" refuses
check "refusal keeps the file" cmp "$home/before.json" "$home/.gemini/settings.json"

((failures == 0))
