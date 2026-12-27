#!/usr/bin/env bash
# Check that zsh and bash report a command killed by a signal as failed when Safe Chain is installed.
#
# Tests this host's Safe Chain, or the install in SAFE_CHAIN_DIR.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
installed="${SAFE_CHAIN_DIR:-$HOME/.safe-chain}"
root="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/safe-chain-test.XXXXXX")" && pwd -P)"
echo "test files: $root"
export PATH="$PATH:$installed/bin"
if [[ ! -r "$installed/scripts/init-posix.sh" ]] || ! command -v safe-chain >/dev/null; then
  echo "Safe Chain is not installed in $installed; set SAFE_CHAIN_DIR to an install" >&2
  exit 1
fi
echo "safe-chain: $(command -v safe-chain), $(safe-chain --version)"
failures=0

result() {
  if (($1 == 0)); then
    printf 'PASS %s\n' "$2"
  else
    printf 'FAIL %s\n  %s\n' "$2" "$3"
    failures=$((failures + 1))
  fi
}

home="$root/home"
mkdir -p "$home/.local/bin" "$home/.safe-chain"
for file in zshenv zshrc bashrc; do ln -s "$repo/$file" "$home/.$file"; done
for part in bin scripts; do
  [[ ! -d "$installed/$part" ]] || ln -s "$installed/$part" "$home/.safe-chain/$part"
done
# Each stand-in package manager dies from the signal it is given, and succeeds with 0.
for tool in npm npx pnpm uv; do
  # shellcheck disable=SC2016  # The stand-in expands these.
  printf '#!/bin/sh\nkill -"$1" $$\n' >"$home/.local/bin/$tool"
  chmod +x "$home/.local/bin/$tool"
done

# A background job starts with SIGINT ignored, so make the signal fatal first.
die='import os, signal, sys
number = signal.Signals["SIG" + sys.argv[1]]
if number != signal.SIGKILL:
    signal.signal(number, signal.SIG_DFL)
os.kill(os.getpid(), number)'

in_shell() {
  env -i HOME="$home" TERM=dumb PATH="$PATH" __NIXOS_SET_ENVIRONMENT_DONE=1 "$1" -ic "$2" </dev/null
}

for shell in zsh bash; do
  for tool in npm npx pnpm uv; do
    status=0
    in_shell "$shell" "typeset -f $tool && $tool 0" >"$root/$shell-$tool" 2>&1 || status=$?
    result "$status" "$shell runs $tool through Safe Chain" "got exit code $status"
  done
  for signal in INT:130 TERM:143 KILL:137; do
    name="${signal%:*}"
    status=0
    in_shell "$shell" "python3 -c '$die' $name" \
      >"$root/$shell-python3-$name" 2>&1 || status=$?
    result "$((status != ${signal#*:}))" "$shell: python3 killed by SIG$name exits ${signal#*:}" "got exit code $status"
    for tool in npm npx pnpm uv; do
      status=0
      in_shell "$shell" "$tool $name" >"$root/$shell-$tool-$name" 2>&1 || status=$?
      result "$((status == 0))" "$shell: $tool killed by SIG$name does not exit 0" "got exit code $status"
    done
  done
done

((failures == 0))
