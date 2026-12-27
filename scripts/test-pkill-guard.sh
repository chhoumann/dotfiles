#!/usr/bin/env bash
# Tests for the pkill guard: an agent's pkill signals only what that agent session started, in
# every client and shell, and a person's pkill stays the system's. Every target is a sleeping
# process that this test starts, and every pattern is a path that only this run uses.
# shellcheck disable=SC2016  # Child shells expand these.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
root="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/pkill-guard-test.XXXXXX")" && pwd -P)"
echo "test files: $root"
touch "$root/pids" "$root/failures"
trap 'xargs kill -9 <"$root/pids" 2>/dev/null || true' EXIT

is() {
  if [[ "$2" == "$3" ]]; then
    printf 'PASS %s\n' "$1"
  else
    printf 'FAIL %s\n  expected: %s\n  got:      %s\n' "$1" "$2" "$3"
    echo "$1" >>"$root/failures"
  fi
}

# A home as ./install leaves it.
home="$root/home"
mkdir -p "$home/.local/bin"
for file in zshenv zprofile zshrc bashrc bash_profile; do
  [[ ! -e "$repo/$file" ]] || ln -s "$repo/$file" "$home/.$file"
done
ln -s "$repo/scripts/pkill" "$home/.local/bin/pkill"

bash_bin="$(command -v bash)"
zsh_bin="$(command -v zsh)"
person=(env -i HOME="$home" TERM=dumb PATH="$home/.local/bin:$PATH" __NIXOS_SET_ENVIRONMENT_DONE=1)
claude=("${person[@]}" CLAUDECODE=1 CLAUDE_CODE_SESSION_ID="claude-$$")

# `sleeper <marker>` sleeps in one process, reports its PID in the marker file, and ends by
# itself after two minutes.
mkfifo "$root/never"
printf '#!%s\necho $$ | tee -a "%s" >"$1.new"; mv "$1.new" "$1"\nread -r -t 120 _ <>"%s"\n' \
  "$bash_bin" "$root/pids" "$root/never" >"$root/sleeper"
chmod +x "$root/sleeper"
new_marker() { marker="$(mktemp -u "$root/target.XXXXXX")"; }
signals=(-9 -KILL -SIGKILL)
[[ "$(uname -s)" != Linux ]] || signals+=("--signal KILL" --signal=KILL "-e -9")
start='start() { "'"$root"'/sleeper" "$1" >/dev/null 2>&1 & while [ ! -s "$1" ]; do sleep 0.02; done; }'

# Starts a sleeper from a shell that then exits, so that it is no child of a later pkill.
target() {
  new_marker
  "$@" "$bash_bin" -c "$start; start $marker" </dev/null
  pid="$(cat "$marker")"
}

# state <pid> <expected>: waits up to a second for a kill to take effect.
state() {
  local tries=0
  while [[ "$(ps -o stat= -p "$1" 2>/dev/null)" == [!Z]* ]]; do
    if [[ "$2" == alive ]] || ((tries++ == 20)); then
      echo alive
      return
    fi
    sleep 0.05
  done
  echo killed
}

# script(1) differs between macOS and Linux, so give a shell its terminal with Python.
in_terminal() {
  python3 -c '
import os, pty, sys
sys.exit(os.waitstatus_to_exitcode(pty.spawn(sys.argv[1:], lambda fd: os.read(fd, 4096))))' "$@"
}

run() {
  status=0
  output="$("$@" </dev/null 2>&1)" || status=$?
}

refuses() {
  local name="$1"
  shift
  target "${person[@]}"
  run "$@" "pkill -9 -f $marker"
  is "$name: refuses a process it did not start" "alive, status 1, exact PID hint" \
    "$(state "$pid" alive), status $status, $([[ "$output" == *"exact PID: kill <pid>"* ]] && echo "exact PID hint" || echo "output: $output")"
}

kills() {
  local name="$1"
  shift
  new_marker
  run "$@" "$start; start $marker; pkill -f $marker; echo status=\$?"
  is "$name: kills its own child" "killed, status=0" \
    "$(state "$(cat "$marker")" killed), $(grep -o 'status=[0-9]*' <<<"$output")"
}

test_client() {
  local client="$1" mode
  shift
  for mode in -c -lc -ic -lic; do
    refuses "$client, zsh $mode" "$@" "$zsh_bin" "$mode"
    refuses "$client, bash $mode" "$@" "$bash_bin" "$mode"
  done
  refuses "$client, zsh in a terminal" in_terminal "$@" "$zsh_bin" -ic
  refuses "$client, bash in a terminal" in_terminal "$@" "$bash_bin" -ic
  kills "$client, zsh -c" "$@" "$zsh_bin" -c
  kills "$client, bash -c" "$@" "$bash_bin" -c
  kills "$client, zsh in a terminal" in_terminal "$@" "$zsh_bin" -ic
  kills "$client, bash in a terminal" in_terminal "$@" "$bash_bin" -ic
}

test_sessions() {
  # Python stands in for a dev server, because macOS hides the environment of its own programs.
  new_marker
  "${claude[@]}" "$bash_bin" -c 'python3 -c "import time; time.sleep(120)" "$0" >/dev/null 2>&1 & echo $! >"$0"' "$marker"
  pid="$(tee -a "$root/pids" <"$marker")"
  run "${claude[@]}" CLAUDE_CODE_SESSION_ID=another "$bash_bin" -c "pkill -9 -f $marker"
  is "another session of the same client cannot kill it" "alive, status 1" "$(state "$pid" alive), status $status"
  run "${claude[@]}" CODEX_THREAD_ID=nested "$bash_bin" -c "pkill -9 -f $marker"
  is "an agent inside the session cannot kill it" "alive, status 1" "$(state "$pid" alive), status $status"
  run "${claude[@]}" "$bash_bin" -c "pkill -f $marker"
  is "the session kills what an earlier command started" "killed, status 0" "$(state "$pid" killed), status $status"

  target "${person[@]}"
  run "${claude[@]}" "$bash_bin" -c "$start; start $marker-own; pkill -9 -f $marker; :"
  is "a pattern that also matches another process kills nothing" "alive alive" \
    "$(state "$pid" alive) $(state "$(cat "$marker-own")" alive)"
  run "${claude[@]}" "$bash_bin" -c "pkill -9 --no-such-option -f $marker"
  is "options that pgrep rejects kill nothing" "alive, status 1" "$(state "$pid" alive), status $status"
  run "${claude[@]}" "$bash_bin" -c "pkill -f $marker-none"
  is "no match gives status 1 and no message" "1:" "$status:$output"
}

test_signals() {
  local signal
  for signal in "${signals[@]}"; do
    new_marker
    run "${claude[@]}" "$bash_bin" -c "$start; start $marker; pkill $signal -f -- $marker; wait \$!; echo status=\$?"
    is "pkill $signal sends that signal" "status=137" "$(grep -o 'status=.*' <<<"$output")"
  done
}

test_person() {
  local shell
  for shell in "$zsh_bin -c" "$zsh_bin -lic" "$bash_bin -c" "$bash_bin -lic"; do
    target "${person[@]}"
    # shellcheck disable=SC2086  # The shell and its option are two words.
    run in_terminal "${person[@]}" $shell "pkill -9 -f $marker"
    is "a person's ${shell##*/} kills any process" "killed, status 0" "$(state "$pid" killed), status $status"
  done
}

test_client Claude "${claude[@]}" >"$root/1" 2>&1 &
test_client Codex "${person[@]}" CODEX_THREAD_ID="codex-$$" >"$root/2" 2>&1 &
test_client Antigravity "${person[@]}" ANTIGRAVITY_CONVERSATION_ID="antigravity-$$" >"$root/3" 2>&1 &
{ test_sessions; test_signals; test_person; } >"$root/4" 2>&1 &
wait
cat "$root"/[1-4]
is "every test ran" $((52 + ${#signals[@]})) "$(cat "$root"/[1-4] | grep -cE '^(PASS|FAIL) ')"
[[ ! -s "$root/failures" ]]
