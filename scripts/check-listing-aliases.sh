#!/usr/bin/env bash
# Usage: check-listing-aliases.sh [zshrc]
# Loads zshrc as each coding agent does. Fails if ls or one of its aliases hangs or
# prints nothing when stdin is an open pipe or /dev/null, as it often is there.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
zshrc="${1:-$REPO_ROOT/zshrc}"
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

agents=(CLAUDECODE CODEX_MANAGED_BY_NPM CODEX_MANAGED_BY_BUN)

check_agent_shell() {
  # shellcheck disable=SC2016
  env "${agents[@]/#/-u}" "$1=1" zsh -fc '
    tmp=$2 agent=$4
    source "$1" >/dev/null 2>&1
    cd "$3/scripts" || exit 1
    exec {pipe}<>"$tmp/pipe" # holding the write end keeps the pipe open

    check() {
      local failure="$tmp/failures/$agent $1 ${2:t}"
      print "FAIL $1 hangs when stdin is $2 ($agent)" >"$failure"
      {
        if [[ "$(eval "$1" 2>/dev/null)" == *doctor.sh* ]]; then
          command rm "$failure"
        else
          print "FAIL $1 does not list the folder when stdin is $2 ($agent)" >"$failure"
        fi
      } &
    }

    for listing in ls "ls -la" l ll lt llt lr; do
      whence "${listing%% *}" >/dev/null || continue
      check $listing "an open pipe" <&$pipe
      check $listing /dev/null </dev/null
    done
    : >"$tmp/$agent.started"
    wait
  ' zsh "$zshrc" "$tmp" "$REPO_ROOT" "$1"
}

# Job control gives the agent shells their own process group, so cleanup can kill
# everything the config and the listings start.
set -m
{
  for agent in "${agents[@]}"; do check_agent_shell "$agent" & done
  wait
  : >"$tmp/finished"
} </dev/null >/dev/null 2>&1 &
group=$!
set +m

for agent in "${agents[@]}"; do
  if ! wait_for "$tmp/$agent.started" 10; then
    echo "FAIL zshrc does not load within 10 s ($agent)" >&2
    exit 1
  fi
done
wait_for "$tmp/finished" 3 || true

if [[ -n "$(ls "$tmp/failures")" ]]; then
  cat "$tmp/failures"/* >&2
  exit 1
fi
