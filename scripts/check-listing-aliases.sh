#!/usr/bin/env bash
# Usage: check-listing-aliases.sh [zshrc]
# Agents copy the aliases from zshrc into shells whose stdin is an open pipe or
# /dev/null. Fails if ls or any eza alias hangs or prints nothing there.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck disable=SC2016
zsh -fic '
  source "$1" >/dev/null 2>&1
  unfunction -m "_*" # agent snapshots drop these
  setopt no_monitor
  cd "$2/scripts" || exit 1
  typeset -F SECONDS
  typeset -U listings=(ls "ls -la" ${(k)aliases[(R)*eza*]})
  pids=() failed=0

  check() {
    local start=$SECONDS out
    out=$(eval "$1" 2>&1)
    if (( SECONDS - start > 2 )); then
      print -u2 "FAIL $1 hangs when stdin is $2"
    elif [[ "$out" != *doctor.sh* ]]; then
      print -u2 "FAIL $1 does not list the folder when stdin is $2"
    else
      return 0
    fi
    return 1
  }

  for listing in $listings; do
    # Closing the pipe after 4 s ends a listing that hangs on it.
    exec {pipe}< <(sleep 4 2>/dev/null)
    check $listing "an open pipe" <&$pipe & pids+=($!)
    check $listing /dev/null </dev/null & pids+=($!)
  done
  for pid in $pids; do wait $pid || failed=1; done
  exit $failed
' zsh "${1:-$REPO_ROOT/zshrc}" "$REPO_ROOT" </dev/null
