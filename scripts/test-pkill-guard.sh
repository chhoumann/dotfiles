#!/usr/bin/env bash
# Tests for the pkill and killall guard: an agent's commands signal only what that agent session
# started, in every client and shell, and a person's commands stay the system's. Every target is
# a sleeping process that this test starts, with a name and path that only this run uses.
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
for file in pkill killall; do ln -s "$repo/scripts/pkill" "$home/.local/bin/$file"; done

bash_bin="$(command -v bash)"
zsh_bin="$(command -v zsh)"
person=(env -i HOME="$home" TERM=dumb PATH="$home/.local/bin:$PATH" __NIXOS_SET_ENVIRONMENT_DONE=1)
claude=("${person[@]}" CLAUDECODE=1 CLAUDE_CODE_SESSION_ID="claude-$$")

# `start <marker>` starts a sleeper in the background. The marker is a link to bash, so that
# pkill -f finds its path and killall finds its name. The sleeper reports its PID in <marker>.pid
# and ends by itself after two minutes.
mkfifo "$root/never"
printf 'echo $$ | tee -a "%s" >"$1.new"; mv "$1.new" "$1.pid"\nread -r -t 120 _ <>"%s"\n' \
  "$root/pids" "$root/never" >"$root/sleeper"
new_marker() { marker="$(mktemp -u "$root/pg.XXXXXXXXXX")"; }
start='start() { ln -s "'"$bash_bin"'" "$1"; "$1" "'"$root"'/sleeper" "$1" >/dev/null 2>&1 & while [ ! -s "$1.pid" ]; do sleep 0.02; done; }'

signals=(-9 -KILL -SIGKILL)
unsupported=(-I -s) # macOS: ask first, and only show the matches.
regexp=-m
[[ "$(uname -s)" != Linux ]] || {
  signals+=("--signal KILL" --signal=KILL)
  unsupported=(-i -w)
  regexp=-r
}

# Starts a sleeper from a shell that then exits, so that it is no child of a later command.
target() {
  new_marker
  "$@" "$bash_bin" -c "$start; start $marker" </dev/null
  pid="$(cat "$marker.pid")"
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
  run "$@" "pkill -9 -f $marker; echo pkill=\$?; killall -9 ${marker##*/}; echo killall=\$?"
  is "$name: refuses a process it did not start" "alive, pkill=1 killall=1, 2 exact PID hints" \
    "$(state "$pid" alive), $(results), $(grep -c 'exact PID: kill <pid>' <<<"$output" || true) exact PID hints"
}

results() { grep -oE '(pkill|killall)=[0-9]+' <<<"$output" | paste -sd' ' -; }

kills() {
  local name="$1" first
  shift
  new_marker
  first="$marker"
  new_marker
  run "$@" "$start; start $first; pkill -f $first; echo pkill=\$?; start $marker; killall ${marker##*/}; echo killall=\$?"
  is "$name: kills its own children" "killed killed, pkill=0 killall=0" \
    "$(state "$(cat "$first.pid")" killed) $(state "$(cat "$marker.pid")" killed), $(results)"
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
  local option
  refuses "Claude without a session ID" "${person[@]}" CLAUDECODE=1 "$bash_bin" -c
  kills "Claude without a session ID" "${person[@]}" CLAUDECODE=1 "$bash_bin" -c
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
    "$(state "$pid" alive) $(state "$(cat "$marker-own.pid")" alive)"
  run "${claude[@]}" "$bash_bin" -c "pkill -9 --no-such-option -f $marker"
  is "options that pgrep rejects kill nothing" "alive, status 1" "$(state "$pid" alive), status $status"
  for option in -c --count -fc; do
    new_marker
    run "${claude[@]}" "$bash_bin" -c "$start; start $marker; pkill $option -f $marker; echo pkill=\$?"
    is "pkill $option does not take the count for a PID" "alive, pkill=1, no PID named" \
      "$(state "$(cat "$marker.pid")" alive), $(results), $([[ "$output" == *"matches PID"* ]] && echo "$output" || echo "no PID named")"
  done
  new_marker
  ln -s "$bash_bin" "$marker"
  run "${claude[@]}" "$bash_bin" -c "$marker $root/sleeper $marker \$'two\n1 lines' >/dev/null 2>&1 &
    while [ ! -s $marker.pid ]; do sleep 0.02; done; pkill -f $marker; echo pkill=\$?"
  is "pkill kills a command of several lines" "killed, pkill=0" "$(state "$(cat "$marker.pid")" killed), $(results)"
  run "${claude[@]}" "$bash_bin" -c "pkill -f $marker-none"
  is "pkill without a match gives status 1 and no message" "1:" "$status:$output"
  run "${claude[@]}" "$bash_bin" -c "killall ${marker##*/}-none"
  is "killall without a match gives status 1 and its own message" "1: yes" \
    "$status: $([[ "$output" == *"no process found"* || "$output" == "No matching processes"* ]] && echo yes || echo "$output")"
}

test_killall() {
  local foreign other option
  target "${person[@]}"
  foreign="$pid"
  other="${marker##*/}"
  new_marker
  run "${claude[@]}" "$bash_bin" -c "$start; start $marker; killall -9 ${marker##*/} $other; echo killall=\$?"
  is "killall with another process among its names kills nothing" "alive alive, killall=1" \
    "$(state "$foreign" alive) $(state "$(cat "$marker.pid")" alive), $(results)"

  new_marker
  other="$marker"
  new_marker
  run "${claude[@]}" "$bash_bin" -c "$start; start $other; start $marker; killall -9 -- ${other##*/} ${marker##*/}; echo killall=\$?"
  is "killall takes several names" "killed killed, killall=0" \
    "$(state "$(cat "$other.pid")" killed) $(state "$(cat "$marker.pid")" killed), $(results)"

  for option in "-u $(id -un)" "$regexp"; do
    new_marker
    run "${claude[@]}" "$bash_bin" -c "$start; start $marker; killall $option ${marker##*/}; echo killall=\$?"
    is "killall ${option%% *} works" "killed, killall=0" "$(state "$(cat "$marker.pid")" killed), $(results)"
    target "${person[@]}"
    run "${claude[@]}" "$bash_bin" -c "killall $option ${marker##*/}; echo killall=\$?"
    is "killall ${option%% *} refuses a process it did not start" "alive, killall=1" "$(state "$pid" alive), $(results)"
  done

  for option in "${unsupported[@]}"; do
    new_marker
    run "${claude[@]}" "$bash_bin" -c "$start; start $marker; killall $option ${marker##*/}; echo killall=\$?"
    is "killall $option kills nothing" "alive, killall=1" "$(state "$(cat "$marker.pid")" alive), $(results)"
  done
}

test_signals() {
  local signal
  for signal in "${signals[@]}"; do
    new_marker
    run "${claude[@]}" "$bash_bin" -c "$start; start $marker; pkill $signal -f -- $marker || kill \$!; wait \$!; echo status=\$?
      rm $marker*; start $marker; killall $signal -- ${marker##*/} || kill \$!; wait \$!; echo status=\$?"
    is "$signal sends that signal" "status=137 status=137" "$(grep -o 'status=.*' <<<"$output" | paste -sd' ' -)"
  done
  # Linux killall takes the signal after -s. pkill -s is a session.
  [[ "$regexp" == -r ]] || return 0
  new_marker
  run "${claude[@]}" "$bash_bin" -c "$start; start $marker; killall -s KILL ${marker##*/} || kill \$!; wait \$!; echo status=\$?"
  is "killall -s KILL sends that signal" "status=137" "$(grep -o 'status=.*' <<<"$output")"
}

test_person() {
  local shell command
  for shell in "$zsh_bin -c" "$zsh_bin -lic" "$bash_bin -c" "$bash_bin -lic"; do
    for command in pkill killall; do
      target "${person[@]}"
      # shellcheck disable=SC2086  # The shell and its option are two words.
      run in_terminal "${person[@]}" $shell "case $command in pkill) pkill -9 -f $marker;; *) killall -9 ${marker##*/};; esac"
      is "$command in a person's ${shell##*/} kills any process" "killed, status 0" "$(state "$pid" killed), status $status"
    done
  done
}

test_client Claude "${claude[@]}" >"$root/1" 2>&1 &
test_client Codex "${person[@]}" CODEX_THREAD_ID="codex-$$" >"$root/2" 2>&1 &
test_client Antigravity "${person[@]}" ANTIGRAVITY_CONVERSATION_ID="antigravity-$$" >"$root/3" 2>&1 &
{ test_sessions; test_killall; } >"$root/4" 2>&1 &
{ test_signals; test_person; } >"$root/5" 2>&1 &
wait
cat "$root"/[1-5]
expected=$((42 + 13 + 6 + ${#unsupported[@]} + ${#signals[@]} + 8))
[[ "$regexp" != -r ]] || expected=$((expected + 1))
is "every test ran" "$expected" "$(cat "$root"/[1-5] | grep -cE '^(PASS|FAIL) ')"
[[ ! -s "$root/failures" ]]
