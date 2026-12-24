#!/usr/bin/env bash
# Usage: check-listing-aliases.sh [zshrc]
# Agents copy the aliases from zshrc into shells whose stdin is an open pipe or
# /dev/null. Fails if ls or one of its aliases hangs or prints nothing there.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
group=""

cleanup() {
  if [[ -n "$group" ]]; then
    kill -KILL -- "-$group" || true
    wait "$group" || true
  fi
  rm -rf "$tmp"
} 2>/dev/null
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

wait_for() {
  local file="$1" seconds="$2" i
  for ((i = 0; i < seconds * 10; i++)); do
    [[ ! -e "$file" ]] || return 0
    sleep 0.1
  done
  return 1
}

mkdir "$tmp/failures"
mkfifo "$tmp/pipe"

# Job control gives zsh its own process group, so cleanup can kill everything
# the config and the listings start.
set -m
# shellcheck disable=SC2016
zsh -fc '
  tmp=$2
  source "$1" >/dev/null 2>&1
  unfunction -m "_*" # agent snapshots drop these
  cd "$3/scripts" || exit 1
  exec {pipe}<>"$tmp/pipe" # holding the write end keeps the pipe open

  check() {
    local failure="$tmp/failures/$1 ${2:t}"
    print "FAIL $1 hangs when stdin is $2" >"$failure"
    {
      if [[ "$(eval "$1" 2>/dev/null)" == *doctor.sh* ]]; then
        command rm "$failure"
      else
        print "FAIL $1 does not list the folder when stdin is $2" >"$failure"
      fi
    } &
  }

  listings=(ls "ls -la" l ll lr)
  (( $+commands[eza] )) && listings+=(lt llt) # zshrc defines these only with eza
  for listing in $listings; do
    check $listing "an open pipe" <&$pipe
    check $listing /dev/null </dev/null
  done
  : >"$tmp/started"
  wait
  : >"$tmp/finished"
' zsh "${1:-$REPO_ROOT/zshrc}" "$tmp" "$REPO_ROOT" </dev/null >/dev/null 2>&1 &
group=$!
set +m

if ! wait_for "$tmp/started" 10; then
  echo "FAIL zshrc does not load within 10 s" >&2
  exit 1
fi
wait_for "$tmp/finished" 3 || true

if [[ -n "$(ls "$tmp/failures")" ]]; then
  cat "$tmp/failures"/* >&2
  exit 1
fi
