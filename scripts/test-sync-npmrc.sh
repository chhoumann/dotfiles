#!/usr/bin/env bash
# Tests for bootstrap/sync-npmrc.sh. Uses throwaway homes only.
set -euo pipefail

scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
policy="$scripts/../npmrc"
root="$(mktemp -d "${TMPDIR:-/tmp}/npmrc-test.XXXXXX")"
trap 'rm -rf "$root"' EXIT
login='//registry.npmjs.org/:_authToken=local-token'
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
  mkdir -p "$home"
}
run() { HOME="$home" "$scripts/bootstrap/sync-npmrc.sh"; }
is_private_file() { [[ "$(ls -l "$home/.npmrc")" == -rw-------* ]]; }
is_policy_plus() { diff <(cat "$policy"; printf '%s' "$1") "$home/.npmrc"; }

check "repo policy holds no login" bash -c '! grep -q _auth "$1"' _ "$policy"

new_home fresh
check "fresh home syncs" run
check "fresh home gets the policy" is_policy_plus ''
check "fresh file is private" is_private_file

new_home linked
printf 'min-release-age=7\nfund=false\n' >"$home/tracked"
cp "$home/tracked" "$home/tracked.before"
ln -s "$home/tracked" "$home/.npmrc"
check "linked home syncs" run
check "link becomes a private file" is_private_file
check "link target is untouched" cmp "$home/tracked.before" "$home/tracked"
check "settings behind the link survive" is_policy_plus $'fund=false\n'

new_home existing
printf 'min-release-age=1\nmin-release-age-exclude[]=old\n%s\n%s\nfund=false\n' \
  '//registry.npmjs.org/:_authToken=${NPM_TOKEN}' "$login" >"$home/.npmrc"
check "existing home syncs" run
check "stale policy and NPM_TOKEN login go, own login and local settings stay" is_policy_plus "$login"$'\nfund=false\n'
cp "$home/.npmrc" "$home/first"
check "second sync succeeds" run
check "second sync changes nothing" cmp "$home/first" "$home/.npmrc"

((failures == 0))
