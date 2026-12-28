#!/usr/bin/env bash
# Tests for the gh watch guard: in every client and shell, an agent's fast watch stops before gh
# starts, and everything else reaches gh unchanged. gh is a stub that logs its calls, so nothing
# here calls GitHub.
# shellcheck disable=SC2016  # Child shells expand these.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
root="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/gh-watch-guard-test.XXXXXX")" && pwd -P)"
echo "test files: $root"

is() {
  if [[ "$2" == "$3" ]]; then
    printf 'PASS %s\n' "$1"
  else
    printf 'FAIL %s\n  expected: %s\n  got:      %s\n' "$1" "$2" "$3"
  fi
}

# A home as ./install leaves it. In every shell, the startup files put ~/.vite-plus/bin right
# after ~/.local/bin, so the stub there comes before a gh from Homebrew.
home="$root/home"
bin="$home/.local/bin"
stub="$home/.vite-plus/bin"
mkdir -p "$bin" "$stub" "$root/outside"
for file in zshenv zprofile zshrc bashrc bash_profile; do ln -s "$repo/$file" "$home/.$file"; done
ln -s "$repo/scripts/gh" "$bin/gh"
cat >"$stub/gh" <<STUB
#!/bin/sh
{ [ \$# -eq 0 ] || printf '<%s>' "\$@"; echo "\${GH_TOKEN:+ token=\$GH_TOKEN}"; } >>"\$GH_TEST_LOG"
case "\${1-}" in
  cat) cat; echo error >&2 ;;
  wait) trap 'exit 42' TERM; : >"$root/waiting"; while :; do sleep 0.02; done ;;
esac
exit 7
STUB
chmod +x "$stub/gh"
ln -s gh "$stub/rouse"

bash_bin="$(command -v bash)"
zsh_bin="$(command -v zsh)"

# Every variable that marks an agent's shell.
clients=(CLAUDECODE CODEX_THREAD_ID ANTIGRAVITY_CONVERSATION_ID GEMINI_CLI CURSOR_AGENT COPILOT_CLI
  OPENCODE AI_AGENT ORCA_AGENT_SESSION_ID)

# Runs a group of tests with its own call log, so that groups can run at the same time.
group() {
  log="$root/$1.calls"
  person=(env -i HOME="$home" TERM=dumb PATH="$bin:$stub:$PATH" GH_TEST_LOG="$log" __NIXOS_SET_ENVIRONMENT_DONE=1)
  claude=("${person[@]}" CLAUDECODE=1)
  shift
  "$@"
}

# This script's shebang, and the other shells that can be /bin/sh.
interpreters=(/bin/sh "$bash_bin")
! command -v dash >/dev/null || interpreters+=("$(command -v dash)")
echo "interpreters: ${interpreters[*]}"

run() {
  : >"$log"
  status=0
  # The CPU limit ends a wrapper that runs itself forever.
  output="$(cd "$root/outside" && ulimit -t 10 && "$@" </dev/null 2>&1)" || status=$?
  calls="no call"
  [[ ! -s "$log" ]] || calls="$(cat "$log")"
}

# Prints each different "status calls" that the interpreters give, so normally one.
in_each_interpreter() {
  local interpreter
  for interpreter in "${interpreters[@]}"; do
    run "${claude[@]}" "$interpreter" "$bin/gh" "$@"
    echo "$status $calls"
  done | sort -u
}
refused() { is "refused: gh $*" "64 no call" "$(in_each_interpreter "$@")"; }
passes() { is "passes: gh $*" "7 $([[ $# -eq 0 ]] || printf '<%s>' "$@")" "$(in_each_interpreter "$@")"; }

test_refused() {
  local interval
  refused pr checks 12 --watch
  refused pr checks --watch
  refused pr checks 12 --watch=true --fail-fast
  refused run watch 34
  refused run watch 34 --exit-status --compact
  refused run watch -- 34
  for interval in "-i 5" -i5 -i=5 "--interval 10" --interval=59 "--interval 0" "-i -5" "-i 60 -i 5" \
    "-i 005" "-i 060" "-i 073" "-i +5" "-i 0x5" "-i 0X3B" "-i -100" "-i 0b101" "-i 0o7" "-i 1_0"; do
    # shellcheck disable=SC2086  # A flag and its value are two words.
    refused pr checks 12 --watch $interval
    # shellcheck disable=SC2086
    refused run watch $interval 34
  done
  refused -R o/r pr checks 12 --watch
  refused pr --repo=o/r checks --watch 12
  refused run -Ro/r watch 34
  refused pr checks 12 -R "" --watch
  refused pr checks 12 --repo "" --watch
  refused --repo o/r run watch 34 --interval 59
}

test_passes() {
  local interval
  for interval in "--interval 60" "-i 60" -i60 --interval=120 "-i 5 -i 60" "-i soon" --interval= -i \
    "-i +60" "-i 074" "-i 0x3c" "-i 08" "-i 0x" "-i 5x"; do
    # shellcheck disable=SC2086
    passes pr checks 12 --watch $interval
    # shellcheck disable=SC2086
    passes run watch 34 $interval
  done
  passes
  passes pr checks 12
  passes pr checks 12 --watch=false
  passes pr checks 12 -w # --web
  passes pr checks 12 --watch --web
  passes pr checks --watch --help
  passes run watch -h
  passes help run watch
  passes pr view 12 -R o/r --json statusCheckRollup
  passes run view 34 --log
  passes run list
  passes api repos/o/r/actions/runs --jq '.workflow_runs[] | "\(.id) run watch"'
  passes event listen --resource https://github.com/o/r/pull/12 --event a,b
  passes pr comment 12 --body 'gh pr checks --watch'
  passes issue create --title run --body watch
  passes co 12
  passes pr create --title "it's  \$HOME * \"x\"" --body $'two\nlines' ''
}

test_client() {
  local mode shell
  for mode in -c -lc -ic -lic; do
    for shell in "$zsh_bin" "$bash_bin"; do
      run "${person[@]}" "$1=1" "$shell" "$mode" '
        gh pr checks 12 --watch; echo status=$?
        gh run watch 34; echo status=$?
        gh run watch 34 -i 60; echo status=$?'
      is "$1, ${shell##*/} $mode: only the slow watch reaches gh" "64 64 7 <run><watch><34><-i><60>" "$(statuses) $calls"
    done
  done
}

test_person() {
  local mode shell
  for mode in -c -lc -ic -lic; do
    for shell in "$zsh_bin" "$bash_bin"; do
      run "${person[@]}" "$shell" "$mode" 'gh pr checks 12 --watch; echo status=$?; gh run watch 34 -i 5; echo status=$?'
      is "a person's ${shell##*/} $mode: every watch reaches gh" "7 7 <pr><checks><12><--watch> <run><watch><34><-i><5>" "$(statuses) $(paste -sd' ' - <<<"$calls")"
    done
  done
}
statuses() { sed -n 's/^status=//p' <<<"$output" | paste -sd' ' -; }

test_streams() {
  local agent status tries
  for agent in "" CLAUDECODE=1; do
    : >"$log"
    status=0
    printf 'in \0 put' | "${person[@]}" ${agent:+"$agent"} "$bin/gh" cat >"$root/out" 2>"$root/err" || status=$?
    is "${agent:-person}: stdin, stdout, stderr and the exit status are those of gh" "same, error, 7" \
      "$(printf 'in \0 put' | cmp - "$root/out" && echo same), $(cat "$root/err"), $status"
    rm -f "$root/waiting"
    "${person[@]}" ${agent:+"$agent"} "$bin/gh" wait &
    tries=0
    while [[ ! -e "$root/waiting" ]] && kill -0 $! 2>/dev/null && ((tries++ < 500)); do sleep 0.02; done
    kill -TERM $! 2>/dev/null || true
    status=0
    wait $! || status=$?
    is "${agent:-person}: gh gets the signal" 42 "$status"
  done
}

test_message() {
  local lines expected
  run "${claude[@]}" ORCA_AGENT_SESSION_ID=abc "$bin/gh" pr checks 12 -R o/r --watch --fail-fast -i 5
  is "the pull request message" "gh: refused before calling GitHub: this watch polls more than once a minute.
Wait for the next check suite without polling:
  gh event listen --resource https://github.com/o/r/pull/12 --event com.github.pull_request.check_suite.status.changed.v1
Past events are not replayed. So start it in the background, and read the checks once it is listening and after each event:
  gh pr checks https://github.com/o/r/pull/12
To poll once a minute instead:
  gh pr checks 12 -R o/r --watch --fail-fast --interval 60" "$output"
  run "${claude[@]}" bash -c '"$0" run watch 34 --repo o/r --exit-status 2>/dev/null' "$bin/gh"
  is "the message goes to stderr" "" "$output"
  run "${claude[@]}" ORCA_AGENT_SESSION_ID=abc "$bin/gh" run watch 34 --repo o/r --exit-status
  is "the run message" "gh: refused before calling GitHub: this watch polls more than once a minute.
Let rouse wake you when the run ends (\`rouse status\` lists the targets):
  rouse watch run o/r#34 --target <target> --arg session=orca_session_id:abc --once-done
To poll once a minute instead:
  gh run watch 34 --repo o/r --exit-status --interval 60" "$output"
  run "${claude[@]}" "$bin/gh" run watch 34
  is "outside a repository and Orca" "  rouse watch run <owner>/<repo>#34 --target <target> --once-done" "$(grep 'rouse watch' <<<"$output")"
  run "${claude[@]}" "$bin/gh" pr checks --watch
  is "without a pull request" "Find <number> with: gh pr view --json number" "$(grep Find <<<"$output")"
  run "${claude[@]}" "$bin/gh" pr checks "it's" -R o/r --watch
  is "with a branch" "Find <number> with: gh pr view 'it'\\''s' -R o/r --json number" "$(grep Find <<<"$output")"
  is "a branch is no number" "https://github.com/o/r/pull/<number>" "$(resource)"
  run "${claude[@]}" "$bin/gh" pr checks -R ghe.example.com/o/r 12 --watch
  is "another host has no events" "To poll once a minute instead:
  gh pr checks -R ghe.example.com/o/r 12 --watch --interval 60" "$(tail -n +2 <<<"$output")"

  # What the message suggests is not refused, and gh gets the arguments that the agent typed.
  run "${claude[@]}" "$bin/gh" pr checks 'a b;$(id)' -R o/r --watch --required
  lines="$(sed -n 's/^  \(gh .*\)<number>/\112/p; $s/^  //p' <<<"$output")"
  expected='<event><listen><--resource><https://github.com/o/r/pull/12><--event><com.github.pull_request.check_suite.status.changed.v1>
<pr><checks><https://github.com/o/r/pull/12>
<pr><checks><a b;$(id)><-R><o/r><--watch><--required><--interval><60>'
  run "${claude[@]}" "$bash_bin" -c "$lines"
  is "the suggested commands reach gh" "$expected" "$calls"
}
resource() { sed -n 's/.*--resource \([^ ]*\) .*/\1/p' <<<"$output"; }

# hostile <name> <expected> <GH_REPO> <arguments>: prints what the message repeats outside the
# last line, which quotes the agent's own command, and whether running the suggestions runs more.
hostile() {
  local name="$1" expected="$2" gh_repo="$3" interpreter got
  shift 3
  got="$(for interpreter in "${interpreters[@]}"; do
    run "${claude[@]}" GH_REPO="$gh_repo" "$interpreter" "$bin/gh" "$@"
    sed '$d' <<<"$output" | sed -n 's/.*--resource \([^ ]*\) .*/\1/p; s/.*watch run \(.*\) --target.*/\1/p; s/^Find //p'
    run "${claude[@]}" "$bash_bin" -c "$(sed -n 's/^  //p; s/^Find <number> with: //p' <<<"$output")"
    [[ ! -e "$root/outside/PWNED" ]] || echo "ran touch"
    rm -f "$root/outside/PWNED"
  done | LC_ALL=C sort -u)"
  is "hostile $name" "$expected" "$got"
}

test_hostile() {
  local evil='o/r;touch PWNED;' unknown='https://github.com/<owner>/<repo>/pull'
  hostile "pull request URL" "$unknown/12" "" pr checks "https://github.com/$evil/pull/12" --watch
  hostile "number in a URL" "https://github.com/o/r/pull/12" "" pr checks 'https://github.com/o/r/pull/12;touch PWNED;' --watch
  hostile "-R" "$unknown/12" "" pr checks 12 -R "$evil" --watch
  hostile "-R of a run" "<owner>/<repo>#34" "" run watch 34 -R 'o/$(touch PWNED)'
  hostile "run ID" "o/r#<run-id>" "" run watch '34;touch PWNED;' -R o/r
  hostile "GH_REPO" "$unknown/12" "$evil" pr checks 12 --watch
  hostile "newline" "$unknown/12" "" pr checks 12 -R $'o/r\n  touch PWNED' --watch
  hostile "branch" "<number> with: gh pr view 'a\\047;touch PWNED;\\047' -R o/r --json number
https://github.com/o/r/pull/<number>" "" pr checks 'a\047;touch PWNED;\047' -R o/r --watch
}

test_repository() {
  local url clone="$root/clone"
  git init -q "$clone"
  in_clone() { run "$@" "$bash_bin" -c 'cd "$0" && gh pr checks "${1:-12}" --watch' "$clone" "${selector-}"; }
  git -C "$clone" remote add origin x
  for url in https://github.com/o/r.git https://github.com/o/r git@github.com:o/r.git \
    ssh://git@github.com/o/r.git https://user:secret@github.com/o/r.git; do
    git -C "$clone" remote set-url origin "$url"
    in_clone "${claude[@]}"
    is "origin $url" "https://github.com/o/r/pull/12, no secret" "$(resource), $(grep secret <<<"$output" || echo no secret)"
  done
  for url in 'https://github.com/o/r.git?token=secret' 'https://github.com/o/r?token=a@secret/x' \
    'https://github.com/o/r#secret' 'https://github.com/o/r;touch PWNED;'; do
    git -C "$clone" remote set-url origin "$url"
    in_clone "${claude[@]}"
    is "hostile origin $url" "https://github.com/<owner>/<repo>/pull/12, clean" \
      "$(resource), $(grep -E 'secret|PWNED' <<<"$output" || echo clean)"
  done
  git -C "$clone" remote set-url origin https://github.com/o/r
  git -C "$clone" remote add upstream https://github.com/base/r
  in_clone "${claude[@]}"
  is "a fork's upstream" https://github.com/base/r/pull/12 "$(resource)"
  git -C "$clone" config remote.origin.gh-resolved base
  in_clone "${claude[@]}"
  is "the default that gh repo set-default stores" https://github.com/o/r/pull/12 "$(resource)"
  in_clone "${claude[@]}" GH_REPO=env/r
  is "GH_REPO" https://github.com/env/r/pull/12 "$(resource)"
  selector='#13' in_clone "${claude[@]}"
  is "a number with #" https://github.com/o/r/pull/13 "$(resource)"
  selector=https://github.com/url/r/pull/14/checks in_clone "${claude[@]}"
  is "a pull request URL" https://github.com/url/r/pull/14 "$(resource)"
  run "${claude[@]}" "$bin/gh" pr checks 12 --watch --repo=https://github.com/flag/r
  is "a URL as --repo" https://github.com/flag/r/pull/12 "$(resource)"
}

test_real_gh() {
  local client copy="$root/copy"
  mkdir "$copy"
  cp "$repo/scripts/gh" "$copy/gh"
  run "${claude[@]}" PATH="$bin:$repo/scripts:$copy:$bin:$copy:$stub:$PATH" gh pr view
  is "finds gh behind itself, its link and a copy" "7 <pr><view>" "$status $calls"
  run "${claude[@]}" PATH=/nonexistent "$bin/gh" --version
  is "finds an installed gh that is not in PATH" "0 gh version" "$status ${output:0:10}"

  mkdir -p "$home/.config/agent-auth"
  touch "$home/.config/agent-auth/op-service-account-token"
  printf '#!/bin/sh\necho "minted" >>"%s"\necho app\n' "$log" >"$bin/github-app-token"
  chmod +x "$bin/github-app-token"
  run "${claude[@]}" "$bin/gh" pr view
  is "a headless box logs in as the GitHub App" "7 minted <pr><view> token=app" "$status $(paste -sd' ' - <<<"$calls")"
  for client in "${clients[@]}"; do
    run "${person[@]}" "$client=1" "$bin/gh" run watch 34
    is "$client: a refused watch gets no token" "64 no call" "$status $calls"
  done
  printf '#!/bin/sh\nexit 3\n' >"$bin/github-app-token"
  run "${claude[@]}" "$bin/gh" pr view
  is "gh does not start without the token" "3 no call" "$status $calls"
  rm -r "$home/.config/agent-auth"
}

measure_overhead() {
  local TIMEFORMAT=%R command
  for command in "$stub/gh" "$bin/gh"; do
    printf '200 calls of %s: ' "${command#"$home/"}"
    { time for _ in {1..200}; do "${claude[@]}" "$command" pr view 12 >/dev/null || true; done; } 2>&1
  done
}

group 1 test_refused >"$root/1" 2>&1 &
group 2 test_passes >"$root/2" 2>&1 &
group 3 test_person >"$root/3" 2>&1 &
{ group 4 test_streams; group 4 test_message; group 4 test_repository; group 4 test_hostile; } >"$root/4" 2>&1 &
for client in "${clients[@]}"; do group "$client" test_client "$client" >"$root/client-$client" 2>&1 & done
wait
cat "$root"/client-* >"$root/5"
group 6 test_real_gh >"$root/6" 2>&1 # Changes the home, so it runs alone.
cat "$root"/[1-6]
group 7 measure_overhead
is "every test ran" 222 "$(cat "$root"/[1-6] | grep -cE '^(PASS|FAIL) ')" | tee "$root/7"
echo "$(cat "$root"/[1-7] | grep -c '^PASS ') passed, $(cat "$root"/[1-7] | grep -c '^FAIL ') failed"
! grep -q '^FAIL ' "$root"/[1-7]
