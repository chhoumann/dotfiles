#!/usr/bin/env bash
# Tests for the guards in scripts/gh: in every client and shell, an agent's fast watch stops before
# gh starts, a merge of a large pull request without a recorded review stops after one question to
# GitHub, and everything else reaches gh unchanged. gh is a stub that logs its calls, so nothing here
# calls GitHub.
# shellcheck disable=SC2016  # Child shells expand these.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
root="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/gh-guards-test.XXXXXX")" && pwd -P)"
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
case "\$*" in
  *" --jq "*headRefOid*)
    printf '<%s>' "\$@" | sed '1!d; s/<--json>.*/ asked/' >>"\$GH_TEST_LOG"
    for filter do :; done
    while [ "\$1" != --json ]; do shift; done
    fields="\$(jq --arg fields "\$2" 'with_entries(select(.key | IN(\$fields | split(",")[])))' "\$GH_TEST_PR")" || exit
    printf '%s' "\$fields" | jq -r "\$filter"
    exit ;;
esac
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
  person=(env -i HOME="$home" TERM=dumb PATH="$bin:$stub:$PATH" GH_TEST_LOG="$log" GH_TEST_PR="$root/pull.json" __NIXOS_SET_ENVIRONMENT_DONE=1)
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

head=0123456789abcdef0123456789abcdef01234567
other=89abcdef0123456789abcdef0123456789abcdef
record="Independent review: no open blockers at $head, https://example.com/review"

# pull <additions> <deletions> [<jq change>]: what GitHub answers about the pull request. The owner
# writes it and its comments, unless the change says otherwise.
pull() {
  jq -n --arg head "$head" --arg other "$other" --arg record "$record" "{additions: $1, deletions: $2,
    url: \"https://github.com/chhoumann/r/pull/12\", state: \"OPEN\", headRefOid: \$head, body: \"Text\",
    author: {login: \"chhoumann\"}, comments: [], commits: [{messageHeadline: \"feat: x\", messageBody: \"\"}]}
    | ${3:-.} | .comments[] |= {authorAssociation: \"OWNER\"} + ." >"$root/pull.json"
}
# asks <refused or merged> <name> [<arguments>]: whether the merge reaches gh after one question.
asks() {
  local expected="$1" name="$2" question="<pr><view><12><--repo=o/r> asked"
  shift 2
  [[ $# -gt 0 ]] || set -- pr merge 12 -R o/r --squash
  if [[ "$expected" == refused ]]; then
    expected="64 $question"
  else
    expected="7 $question"$'\n'"$(printf '<%s>' "$@")"
  fi
  is "$name: $1 $2 ${*:3}" "$expected" "$(in_each_interpreter "$@")"
}
revert='{messageHeadline: "Revert \"feat: x\"", messageBody: "This reverts commit \($other)."}'

test_merge() {
  local lines name form expected suggested
  for lines in "499 0" "0 499" "250 249"; do
    # shellcheck disable=SC2086  # Two arguments.
    pull $lines
    asks merged "$lines lines"
  done
  for lines in "500 0" "0 500" "250 250" "501 0" "250 251"; do
    # shellcheck disable=SC2086
    pull $lines
    asks refused "$lines lines"
    # shellcheck disable=SC2086
    pull $lines '.comments = [{body: $record}]'
    asks merged "$lines lines with a record"
  done

  while IFS='|' read -r expected name form; do
    pull 500 0 "$form"
    asks "$expected" "$name"
  done <<CASES
merged|the record in the description|.body = "Text\n\n\(\$record)\nText"
merged|the record between CRLF|.body = "Text\r\n\(\$record)\r\nText"
merged|the record after other comments|.comments = [{body: "Text"}, {body: "Text\n\(\$record)"}]
merged|a short commit|.body = "Independent review: no open blockers at \(\$head[:7]), agent 3"
merged|a new record after one of another commit|.comments = [{body: (\$record | sub(\$head; \$other))}, {body: \$record}]
refused|a record of another commit|.body = (\$record | sub(\$head; \$other))
refused|a record without a commit|.body = "Independent review: no open blockers, agent 3"
refused|a record without a reviewer|.body = "Independent review: no open blockers at \(\$head)"
refused|a record with the placeholder|.body = "Independent review: no open blockers at \(\$head), <reviewer; no private link or session name>"
refused|a record with blockers|.body = "Independent review: 2 open blockers at \(\$head), agent 3"
refused|a newer record with a blocker|.comments = [{body: \$record}, {body: "Independent review: 1 open blocker at \(\$head)"}]
refused|a newer line with a blocker in the same comment|.body = "\(\$record)\nIndependent review: 1 open blocker at \(\$head[:7]), agent 3"
merged|a newer record without blockers|.comments = [{body: "Independent review: 1 open blocker at \(\$head)"}, {body: \$record}]
refused|a comment with a blocker against the description|.body = \$record | .comments = [{body: "Independent review: 1 open blocker at \(\$head)"}]
merged|a comment without blockers against the description|.body = "Independent review: 1 open blocker at \(\$head)" | .comments = [{body: \$record}]
merged|a newer record of another commit|.comments = [{body: \$record}, {body: "Independent review: 1 open blocker at \(\$other)"}]
merged|a newer placeholder|.comments = [{body: \$record}, {body: "Independent review: no open blockers at \(\$head), <reviewer; no private link or session name>"}]
refused|a comment by NONE|.comments = [{body: \$record, authorAssociation: "NONE"}]
refused|a comment by a CONTRIBUTOR|.comments = [{body: \$record, authorAssociation: "CONTRIBUTOR"}]
refused|a comment by a COLLABORATOR|.comments = [{body: \$record, authorAssociation: "COLLABORATOR"}]
refused|a comment without an association|.comments = [{body: \$record, authorAssociation: null}]
refused|the description by someone else|.author.login = "someone" | .body = \$record
refused|the description by an app|.author.login = "app/chhoumann" | .body = \$record
refused|the description without an author|.author = null | .body = \$record
merged|the owner's comment on someone else's pull request|.author.login = "someone" | .comments = [{body: \$record}]
merged|a blocker by someone else after the owner's record|.comments = [{body: \$record}, {body: "Independent review: 1 open blocker at \(\$head)", authorAssociation: "NONE"}]
refused|a quoted record|.body = "> \(\$record)"
merged|a merged pull request|.state = "MERGED"
merged|a repository of someone else|.url = "https://github.com/o/r/pull/12"
merged|a revert|.commits = [$revert]
merged|a revert of a series|.commits = [$revert, ($revert | .messageHeadline = "Revert \"…" | .messageBody = "…x\"\n\n" + .messageBody)]
refused|a revert with another commit|.commits = [$revert, {messageHeadline: "fix: y", messageBody: ""}]
refused|a revert only in the title|.title = "Revert \"feat: x\""
refused|a reapply|.commits = [$revert | .messageHeadline = "Reapply \"feat: x\""]
refused|a revert of a revert|.commits = [$revert | .messageHeadline = "Revert \"Revert \"feat: x\"\""]
CASES

  pull 500 0
  asks refused "form" pr merge '12' --repo=o/r --auto --squash
  asks refused "form" pr merge -sdRo/r --admin 12
  asks refused "form" pr merge -sdR o/r 12
  asks refused "form" -R o/r pr merge 12 --match-head-commit "$head"
  asks refused "form" pr merge --body --help -b --disable-auto -t 13 -F - -A a@b 12 --repo o/r
  asks refused "form" stack merge 12 --repo o/r --yes --merge-method squash
  for form in https://github.com/chhoumann/r/pull/12 chhoumann/branch 'a b;$(id)' ''; do
    is "form: pr merge ${form:-without a pull request}" "64 <pr><view>${form:+<$form>} asked" \
      "$(in_each_interpreter pr merge ${form:+"$form"} --squash)"
  done
  passes pr merge 12 --disable-auto
  passes pr merge --help
  passes stack merge -h
  passes stack view
  passes pr comment 12 --body 'gh pr merge 12'
  passes pr merge-queue 12

  for client in "${clients[@]}"; do
    run "${person[@]}" "$client=1" "$bin/gh" pr merge 12
    is "$client: refused" "64 <pr><view><12> asked" "$status $calls"
  done
  run "${person[@]}" "$bin/gh" pr merge 12
  is "a person's merge reaches gh without a question" "7 <pr><merge><12>" "$status $calls"
  rm "$root/pull.json"
  asks merged "GitHub does not answer"
  run "${claude[@]}" "$bin/gh" pr merge 12
  is "GitHub does not answer: one line" "gh: could not check the size of this pull request, so this merge was not checked for a review." "$output"

  pull 499 12
  run "${claude[@]}" "$bin/gh" pr merge 12 -R o/r --squash --subject "it's"
  is "the merge message" "gh: not merged: this pull request changes 511 lines. From 500 on, one review by an agent that did not write the change must finish first, with its blockers fixed.
Once that review is finished, record it:
  gh pr comment https://github.com/chhoumann/r/pull/12 --body 'Independent review: no open blockers at $head, <reviewer; no private link or session name>'
Then, if you may merge it:
  gh pr merge 12 -R o/r --squash --subject 'it'\\''s'" "$output"
  suggested="$(sed -n 's/^  //p' <<<"$output" | sed 's/<reviewer; no private link or session name>/agent 3/')"
  run "${claude[@]}" "$bash_bin" -c "$(head -1 <<<"$suggested")"
  record="${calls#*<--body><}"
  record="${record%>}"
  pull 499 12 '.comments = [{body: $record}]'
  run "${claude[@]}" "$bash_bin" -c "$(tail -1 <<<"$suggested")"
  is "the suggested commands record the review and merge" "<pr><merge><12><-R><o/r><--squash><--subject><it's>" "$(tail -1 <<<"$calls")"
  head=$other
  pull 499 12 '.comments = [{body: $record}]'
  run "${claude[@]}" "$bin/gh" pr merge 12
  is "the message after a new commit" "The recorded review covers 0123456789abcdef0123456789abcdef01234567, but the head is now $other. If only fixes for its blockers or updates from the base branch came after it, record it for the new head:" "$(sed -n 2p <<<"$output")"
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
group merge test_merge >"$root/merge" 2>&1 &
for client in "${clients[@]}"; do group "$client" test_client "$client" >"$root/client-$client" 2>&1 & done
wait
cat "$root"/client-* "$root/merge" >"$root/5"
group 6 test_real_gh >"$root/6" 2>&1 # Changes the home, so it runs alone.
cat "$root"/[1-6]
group 7 measure_overhead
is "every test ran" 301 "$(cat "$root"/[1-6] | grep -cE '^(PASS|FAIL) ')" | tee "$root/7"
echo "$(cat "$root"/[1-7] | grep -c '^PASS ') passed, $(cat "$root"/[1-7] | grep -c '^FAIL ') failed"
! grep -q '^FAIL ' "$root"/[1-7]
