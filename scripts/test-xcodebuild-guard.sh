#!/usr/bin/env bash
# Tests for the xcodebuild wrapper: an agent's -only-testing run that executes no test fails, an
# agent's call that opens a project gets -packageAuthorizationProvider netrc, an agent's test run
# gets -collect-test-diagnostics never, anyone's signed build stops on a locked screen or without an
# Xcode account, and everything else behaves as without the wrapper.
# xcodebuild is a stub that prints what Xcode 27.0 (27A266a) printed for the same selectors, so this
# also runs on Linux.
# shellcheck disable=SC2016  # Child shells expand these.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
root="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/xcodebuild-guard-test.XXXXXX")" && pwd -P)"
echo "test files: $root"

is() {
  if [[ "$2" == "$3" ]]; then
    printf 'PASS %s\n' "$1"
  else
    printf 'FAIL %s\n  expected: %s\n  got:      %s\n' "$1" "$2" "$3"
  fi
}

# A home as ./install leaves it on macOS. In every shell, the startup files put ~/.vite-plus/bin
# right after ~/.local/bin, so the stub there comes before /usr/bin/xcodebuild.
home="$root/home"
bin="$home/.local/bin"
stub="$home/.vite-plus/bin"
mkdir -p "$bin" "$stub"
for file in zshenv zprofile zshrc bashrc bash_profile; do ln -s "$repo/$file" "$home/.$file"; done
ln -s "$repo/scripts/xcodebuild" "$bin/xcodebuild"
cat >"$stub/xcodebuild" <<'STUB'
#!/bin/sh
echo "$$" >"$XCODEBUILD_TEST_LOG.pid"
{ printf '<%s>' "$@"; echo; } >>"$XCODEBUILD_TEST_LOG"

xctest() {
  s=s; [ "$1" -ne 1 ] || s=
  printf "\t Executed %s test%s, with 0 failures (0 unexpected) in 0.00$1 (0.00$(($1 + 1))) seconds\n" "$1" "$s"
}
swift_testing() {
  s=s; [ "$1" -ne 1 ] || s=
  echo "✔ Test run with $1 test$s in 1 suite passed after 0.001 seconds."
}

# The XCTest and Swift Testing counts. Swift Testing reports only if one of its suites is selected.
quiet=
xctests=0
swift_tests=
case "$*" in *-only-testing*) ;; *) xctests=1 swift_tests=1 ;; esac
for arg do
  case "$arg" in
    -quiet) quiet=1 ;;
    *"Tests/SampleSwiftTests/swiftSample()") swift_tests=1 ;;
    *Tests/SampleSwiftTests/*) swift_tests="${swift_tests:-0}" ;;
    *Tests/SampleXCTests/testXCSample | *"Tests/SampleXCTests/testXCSample()") xctests=1 ;;
  esac
done
case " $* " in
  *" fail "*) xctest 0; exit 65 ;;
  *" stderr "*) xctest 0 >&2; exit ;;
  *" streams "*) cat; echo error >&2; printf 'no newline'; exit 7 ;;
  *" live "*) echo started; until [ -e "$XCODEBUILD_TEST_LOG.go" ]; do sleep 0.02; done ;;
  *" wait "*) trap 'exit 42' TERM; echo started; while :; do sleep 0.02; done ;;
  *" test "* | *" test-without-building "*) ;;
  *) echo "** BUILD SUCCEEDED **"; exit ;;
esac
[ -z "$quiet" ] || exit 0
xctest "$xctests"
[ -z "$swift_tests" ] || swift_testing "$swift_tests"
echo "** TEST SUCCEEDED **"
STUB
chmod +x "$stub/xcodebuild"

bash_bin="$(command -v bash)"
zsh_bin="$(command -v zsh)"

# Runs a group of tests with its own files, so that groups can run at the same time.
group() {
  local dir="$root/$1"
  log="$dir/calls"
  tmp="$dir/tmp"
  out="$dir/out"
  err="$dir/err"
  mkdir -p "$tmp"
  person=(env -i HOME="$home" TERM=dumb TMPDIR="$tmp" PATH="$bin:$stub:$PATH" XCODEBUILD_TEST_LOG="$log"
    __NIXOS_SET_ENVIRONMENT_DONE=1)
  claude=("${person[@]}" CLAUDECODE=1)
  "$1" >"$dir/results" 2>&1
}

# This script's shebang, and the other shells that can be /bin/sh.
interpreters=(/bin/sh "$bash_bin")
! command -v dash >/dev/null || interpreters+=("$(command -v dash)")
echo "interpreters: ${interpreters[*]}"

run() {
  : >"$log"
  status=0
  # The CPU limit ends a wrapper that runs itself forever.
  output="$(ulimit -t 10 && "$@" </dev/null 2>&1)" || status=$?
  calls="$(paste -sd' ' - <"$log")"
}

package=(-scheme ReproPkg -destination platform=macOS)

# result <who...> -- <arguments>: prints each different result that the interpreters give, so
# normally one: the exit status, whether the guard failed or stopped the run, and what the stub got.
result() {
  local interpreter who=()
  while [[ "$1" != -- ]]; do who+=("$1"); shift; done
  shift
  for interpreter in "${interpreters[@]}"; do
    run "${who[@]}" "$interpreter" "$bin/xcodebuild" "$@"
    echo "$status $(grep -oE '(failed by the agent guard|stopped before Xcode started): .*' <<<"$output" || echo 'no message') $calls$(ls "$tmp")"
  done | sort -u
}
all() { printf '<%s>' "$@"; }

# What the wrapper puts before the arguments of an agent's test run. "never= passes ..." expects only
# the first of them.
netrc="$(all -packageAuthorizationProvider netrc)"
never="$(all -collect-test-diagnostics never)"

# Without the guard: what a person gets, and the stub itself.
unguarded() {
  is "a person: $*" "0 no message $(all "$@")" "$(result "${person[@]}" -- "$@")"
  run "${claude[@]}" "$stub/xcodebuild" "$@"
  is "xcodebuild itself: $*" "0" "$status"
}
passes() {
  unguarded "$@"
  is "an agent passes: $*" "0 no message $netrc$never$(all "$@")" "$(result "${claude[@]}" -- "$@")"
}
fails() {
  local message="$1"
  shift
  unguarded "$@"
  is "an agent fails: $*" "64 failed by the agent guard: $message $netrc$never$(all "$@")" "$(result "${claude[@]}" -- "$@")"
}
no_tests="the selected run executed 0 tests."
no_parens="it reported no test count, and the selector has no trailing ()."

test_xcode_27() {
  local swift=ReproTests/SampleSwiftTests xctest=ReproTests/SampleXCTests
  passes test "${package[@]}"                                                      # baseline
  fails "$no_tests" test "${package[@]}" "-only-testing:$swift/swiftSample"        # a
  passes test "${package[@]}" "-only-testing:$swift/swiftSample()"                 # b
  fails "$no_tests" test "${package[@]}" "-only-testing:$swift/doesNotExist"       # c
  fails "$no_tests" test "${package[@]}" "-only-testing:$swift/doesNotExist()"     # d
  passes test "${package[@]}" "-only-testing:$xctest/testXCSample"                 # e
  passes test "${package[@]}" "-only-testing:$xctest/testXCSample()"               # f
  fails "$no_tests" test "${package[@]}" "-only-testing:$xctest/testDoesNotExist"  # g
  fails "$no_tests" test "${package[@]}" -only-testing:ReproTests/swiftSample      # h
  fails "$no_tests" test "${package[@]}" "-only-testing:ReproTests/swiftSample()"  # i
}

test_arguments() {
  local bare=ReproTests/SampleSwiftTests/swiftSample
  fails "$no_tests" test "${package[@]}" -only-testing "$bare"
  fails "$no_tests" test "${package[@]}" "-only-testing=$bare"
  fails "$no_tests" "-only-testing:$bare" "${package[@]}" clean test
  fails "$no_tests" test-without-building -xctestrun a.xctestrun "-only-testing:$bare"
  fails "$no_tests" test -scheme test "-only-testing:$bare"
  fails "$no_tests" test "-only-testing:$bare" -only-testing "$bare"
  passes test "-only-testing:$bare" -only-testing "$bare()" # The first word has no match.
  passes test "-only-testing:$bare" -only-testing:ReproTests/SampleXCTests/testXCSample
  fails "$no_tests" test stderr "-only-testing:$bare"
}

test_no_summary() {
  local selector
  for selector in Tests/Suite/swiftSample Tests/Suite/_sample Tests/Outer/Inner/swiftSample; do
    fails "$no_parens" test -quiet "-only-testing:$selector"
  done
  fails "$no_parens" test -quiet -only-testing Tests/Suite/swiftSample
  for selector in Tests/Suite/testFoo 'Tests/Suite/testFoo()' 'Tests/Suite/swiftSample()' \
    'Tests/Suite/swiftSample(value:)' Tests Tests/Suite Tests/Outer/Inner; do
    passes test -quiet "-only-testing:$selector"
  done
  passes test -quiet -only-testing:Tests/Suite/one -only-testing:Tests/Suite/two
}

# straight <who...> -- <arguments>: the wrapper becomes xcodebuild, so the process stays the same.
straight() {
  local who=() pid name="a person" added=
  while [[ "$1" != -- ]]; do who+=("$1"); shift; done
  shift
  [[ "${who[*]}" != *CLAUDECODE* ]] || name="an agent" added="$netrc$never"
  : >"$log"
  "${who[@]}" "$bin/xcodebuild" "$@" >/dev/null 2>&1 &
  pid=$!
  wait "$pid" || true
  is "straight through for $name: $*" "same process $added$(all "$@")" \
    "$([[ "$(cat "$log.pid")" == "$pid" ]] && echo same process) $(cat "$log")"
}

test_straight_through() {
  local bare=-only-testing:ReproTests/SampleSwiftTests/swiftSample
  straight "${person[@]}" -- test "${package[@]}" "$bare"
  netrc='' never='' straight "${claude[@]}" -- -version
  never='' straight "${claude[@]}" -- build "${package[@]}"
  never='' straight "${claude[@]}" -- build-for-testing "${package[@]}" "$bare"
  never='' straight "${claude[@]}" -- build-for-testing -scheme test "$bare"
  straight "${claude[@]}" -- test "${package[@]}"
  straight "${claude[@]}" -- test "${package[@]}" -skip-testing:ReproTests/SampleXCTests
  never='' straight "${claude[@]}" -- test "${package[@]}" -enumerate-tests "$bare"
}

# passes and fails also check that a person's arguments stay the same.
test_package_provider() {
  local call choice option never=
  is "an agent: no arguments" "0 no message $netrc" "$(result "${claude[@]}" --)"
  passes "${package[@]}" # The default action is build.
  for call in build build-for-testing analyze archive docbuild install clean \
    -resolvePackageDependencies -showBuildSettings -showdestinations -showTestPlans -list \
    -exportLocalizations -importLocalizations; do
    passes "$call" "${package[@]}"
  done
  passes clean
  passes clean build
  passes clean installsrc

  for call in -version -usage -help -license -checkFirstLaunchStatus -runFirstLaunch -showsdks \
    -exportArchive -exportNotarizedApp -create-xcframework -downloadAllPlatforms; do
    netrc='' passes "$call"
  done
  for option in -downloadPlatform -downloadComponent -importPlatform -showComponent \
    -deleteComponent -convert -find-executable -find-library; do
    netrc='' passes "$option" name
  done

  for choice in keychain netrc; do
    netrc='' passes build -packageAuthorizationProvider "$choice"
    netrc='' passes -packageAuthorizationProvider "$choice" -resolvePackageDependencies
  done
  passes build -packageAuthorizationProvider=netrc # xcodebuild does not take this for the option.
  for option in -scheme -derivedDataPath -only-testing; do
    passes build "$option" -packageAuthorizationProvider
  done
}

test_diagnostics() {
  local action choice option none=-only-testing:Tests/Suite/swiftSample
  for action in test test-without-building; do
    passes "$action" "${package[@]}"
    fails "$no_tests" "$action" "${package[@]}" "$none"
    is "an agent's failed $action" "65 no message $netrc$never$(all "$action" fail)" \
      "$(result "${claude[@]}" -- "$action" fail)"
    for choice in on-failure never; do
      never='' passes "$action" -collect-test-diagnostics "$choice"
      never='' fails "$no_tests" -collect-test-diagnostics "$choice" "$action" "$none"
    done
    for option in -dry-run -n -enumerate-tests; do
      never='' passes "$action" "$option" "$none"
    done
    netrc='' never='' passes "$action" -version
  done
  passes clean build test
  for choice in keychain netrc; do
    netrc='' fails "$no_tests" test -packageAuthorizationProvider "$choice" "$none"
  done
  for option in -scheme -derivedDataPath; do
    passes "$option" -collect-test-diagnostics test
  done
  fails "$no_tests" -only-testing -collect-test-diagnostics test
  never='' passes -collect-test-diagnostics on-failure build

  # The value "test" is not the action.
  for option in -scheme -target -configuration -testPlan -project -workspace -xcconfig -toolchain \
    -derivedDataPath -archivePath -exportPath -resultBundlePath -resultStreamPath \
    -testProductsPath -clonedSourcePackagesDirPath -packageCachePath -skip-testing \
    -only-test-configuration -skip-test-configuration -collect-test-diagnostics; do
    never='' passes build "$option" test "$none"
  done
  netrc='' never='' passes build -packageAuthorizationProvider test "$none"
}

test_status_and_streams() {
  local interpreter signal status pid
  local selected=(test "-only-testing:ReproTests/SampleSwiftTests/swiftSample()")
  is "an agent gets the exit status of xcodebuild" "65 no message $netrc$never$(all "${selected[@]}" fail)" \
    "$(result "${claude[@]}" -- "${selected[@]}" fail)"
  for interpreter in "${interpreters[@]}"; do
    status=0
    printf 'in \0 put\n' | "${claude[@]}" "$interpreter" "$bin/xcodebuild" "${selected[@]}" streams >"$out" 2>"$err" || status=$?
    is "$interpreter: stdin, stdout, stderr and the exit status are those of xcodebuild" "same, error, 7" \
      "$(printf 'in \0 put\nno newline' | cmp - "$out" && echo same), $(cat "$err"), $status"

    rm -f "$out"
    "${claude[@]}" "$interpreter" "$bin/xcodebuild" "${selected[@]}" live >"$out" 2>&1 &
    pid=$!
    started "$pid"
    is "$interpreter: output arrives while xcodebuild runs" "started" "$(cat "$out")"
    : >"$log.go"
    wait "$pid"
    rm "$log.go"

    for signal in TERM HUP; do
      rm "$out"
      "${claude[@]}" "$interpreter" "$bin/xcodebuild" "${selected[@]}" wait >"$out" 2>&1 &
      pid=$!
      started "$pid"
      kill -"$signal" "$pid"
      status=0
      wait "$pid" || status=$?
      is "$interpreter: SIG$signal ends xcodebuild and leaves no files" "42 started" "$status $(cat "$out")$(ls "$tmp")"
    done
  done
}
started() {
  local tries=0
  until [[ -s "$out" ]] || ! kill -0 "$1" 2>/dev/null || ((tries++ > 500)); do sleep 0.02; done
}

test_shells() {
  local client mode shell
  local command='xcodebuild test -only-testing:ReproTests/SampleSwiftTests/swiftSample; echo status=$?'
  for client in CLAUDECODE CODEX_THREAD_ID ANTIGRAVITY_CONVERSATION_ID GEMINI_CLI CURSOR_AGENT \
    COPILOT_CLI OPENCODE AI_AGENT ORCA_AGENT_SESSION_ID; do
    run "${person[@]}" "$client=1" "$bash_bin" -c "$command"
    is "$client: the guard is on" status=64 "$(grep status= <<<"$output")"
  done
  for mode in -c -lc -ic -lic; do
    for shell in "$zsh_bin" "$bash_bin"; do
      run "${claude[@]}" "$shell" "$mode" "$command"
      is "an agent's ${shell##*/} $mode" status=64 "$(grep status= <<<"$output")"
      run "${person[@]}" "$shell" "$mode" "$command"
      is "a person's ${shell##*/} $mode" status=0 "$(grep status= <<<"$output")"
    done
  done
}

test_message() {
  run "${claude[@]}" "$bash_bin" -c '"$0" test -only-testing:ReproTests/swiftSample 2>&1 >/dev/null' "$bin/xcodebuild"
  is "the message on stderr" "xcodebuild: failed by the agent guard: the selected run executed 0 tests.
Check the -only-testing selector. Without a match, xcodebuild still prints TEST SUCCEEDED.
  Swift Testing needs the trailing (): -only-testing:'Target/Suite/testName()'
  XCTest: -only-testing:Target/Class/testMethod" "$output"
}

account_id=00000000-0000-4000-8000-00005e471e10
account_email=sentinel@example.com

# Xcode settings with and without accounts. The ones without still contain the account elsewhere.
write_settings() {
  python3 -I - "$1" "$account_id" "$account_email" <<'PYTHON'
import plistlib, sys
folder, identifier, username = sys.argv[1:]
key, prod, account = "DVTDeveloperAccountManagerAppleIDLists", "IDE.Identifiers.Prod", dict(identifier=identifier, username=username)
for name, lists in {
    "accounts": {key: {prod: [account]}},
    "empty-list": {key: {prod: [], "IDE.Prod": [account]}},
    "no-list": {key: {"IDE.Prod": [account]}},
    "not-a-list": {key: {prod: account}},
    "no-key": {"Other": [account]},
}.items():
    for format in plistlib.FMT_BINARY, plistlib.FMT_XML:
        with open(f"{folder}/{name}-{format.name}.plist", "wb") as file:
            plistlib.dump(lists, file, fmt=format)
with open(f"{folder}/malformed.plist", "w") as file:
    file.write(f'<plist><dict><key>{key}</key><string>{identifier} {username}')
PYTHON
}
locked="64 stopped before Xcode started: the macOS screen is locked. "
no_accounts="64 stopped before Xcode started: Xcode's cached account list is empty or missing. "

test_signed_build() {
  local settings="$root/test_signed_build" agent name added who file call args seen=
  local signed=(build "${package[@]}" -allowProvisioningUpdates)
  write_settings "$settings"
  for agent in '' CLAUDECODE=1 ORCA_AGENT_SESSION_ID=1; do
    who=("${person[@]}") name="without an agent's variables" added=
    [[ -z "$agent" ]] || { who+=("$agent"); name="with $agent" added="$netrc"; }
    unlocked() { who+=(XCODEBUILD_GUARD_SCREEN_LOCKED=0 "XCODEBUILD_GUARD_XCODE_PLIST=$settings/$1.plist"); }

    for file in accounts-FMT_BINARY empty-list-FMT_BINARY; do
      unlocked "$file"
      is "$name, locked screen, $file: a signed build stops" "$locked" \
        "$(result "${who[@]}" XCODEBUILD_GUARD_SCREEN_LOCKED=1 -- "${signed[@]}")"
      is "$name, locked screen, $file: a signed export stops" "$locked" \
        "$(result "${who[@]}" XCODEBUILD_GUARD_SCREEN_LOCKED=1 -- -exportArchive -allowProvisioningUpdates)"
      run "${who[@]}" XCODEBUILD_GUARD_SCREEN_LOCKED=1 "$bin/xcodebuild" "${signed[@]}"
      seen+="$output"
    done
    for file in {empty-list,no-list,not-a-list,no-key}-FMT_{BINARY,XML} malformed does-not-exist; do
      unlocked "$file"
      is "$name, $file: a signed build stops" "$no_accounts" "$(result "${who[@]}" -- "${signed[@]}")"
      run "${who[@]}" "$bin/xcodebuild" "${signed[@]}"
      seen+="$output"
    done
    for file in accounts-FMT_{BINARY,XML}; do
      unlocked "$file"
      is "$name, $file: a signed build passes" "0 no message $added$(all "${signed[@]}")" \
        "$(result "${who[@]}" -- "${signed[@]}")"
      run "${who[@]}" "$bin/xcodebuild" "${signed[@]}"
      is "$name, $file: a signed build prints only what xcodebuild prints" "** BUILD SUCCEEDED **" "$output"
      seen+="$output"
    done

    # Without the exact option, neither the screen nor the accounts matter.
    unlocked empty-list-FMT_BINARY
    who+=(XCODEBUILD_GUARD_SCREEN_LOCKED=1)
    for call in "build -destination generic/platform=iOS" "build -allowProvisioningDeviceRegistration" \
      "build -allowProvisioningUpdates=YES"; do
      read -ra args <<<"$call"
      is "$name, locked screen and no accounts: ${args[*]}" "0 no message $added$(all "${args[@]}")" \
        "$(result "${who[@]}" -- "${args[@]}")"
    done
    is "$name, locked screen and no accounts: a simulator test" \
      "0 no message $added${agent:+$never}$(all test "${package[@]}")" "$(result "${who[@]}" -- test "${package[@]}")"
    for call in -version -showsdks; do
      is "$name, locked screen and no accounts: $call" "0 no message $(all "$call")" "$(result "${who[@]}" -- "$call")"
    done
  done
  is "no output contains an account" 0 "$(grep -cF -e "$account_id" -e "$account_email" <<<"$seen" || true)"

}

# Without a stand-in for the file, macOS reads the settings through defaults, and the file in the
# home folder only if that fails. The stubs keep the settings of a real Mac out of this.
test_settings_source() {
  local dir="$root/test_settings_source" defaults file expected
  local fake="$dir/bin" settings="$dir/home/Library/Preferences/com.apple.dt.Xcode.plist"
  mkdir -p "$fake" "${settings%/*}"
  write_settings "$dir"
  printf '#!/bin/sh\necho Darwin\n' >"$fake/uname"
  printf '#!/bin/sh\n[ "$*" = "export com.apple.dt.Xcode -" ] && cat "$DEFAULTS_TEST_OUTPUT" && exit\necho "%s" >&2\nexit 1\n' \
    "$account_id" >"$fake/defaults"
  chmod +x "$fake/uname" "$fake/defaults"
  while read -r defaults file expected; do
    rm -f "$settings"
    [[ "$file" == none ]] || cp "$dir/$file-FMT_BINARY.plist" "$settings"
    local who=("${person[@]}" HOME="$dir/home" PATH="$fake:$bin:$stub:$PATH" XCODEBUILD_GUARD_SCREEN_LOCKED=0
      DEFAULTS_TEST_OUTPUT="$dir/$defaults-FMT_XML.plist")
    [[ "$expected" == stops ]] && expected="$no_accounts" || expected="0 no message $(all -allowProvisioningUpdates)"
    is "defaults: $defaults, file: $file" "$expected" "$(result "${who[@]}" -- -allowProvisioningUpdates)"
    run "${who[@]}" "$bin/xcodebuild" -allowProvisioningUpdates
    is "defaults: $defaults, file: $file: no output contains an account" 0 "$(grep -cF "$account_id" <<<"$output" || true)"
  done <<'CASES'
accounts none passes
empty-list accounts stops
fails accounts passes
fails none stops
CASES
}

test_signed_build_message() {
  local who=("${person[@]}" "XCODEBUILD_GUARD_XCODE_PLIST=$root/does-not-exist")
  local command=("$bash_bin" -c '"$0" build -allowProvisioningUpdates 2>&1 >/dev/null' "$bin/xcodebuild")
  run "${who[@]}" XCODEBUILD_GUARD_SCREEN_LOCKED=1 "${command[@]}"
  is "the message for a locked screen on stderr" \
    "xcodebuild: stopped before Xcode started: the macOS screen is locked.
This signed build (-allowProvisioningUpdates) must wait until the screen is unlocked. Then run it again.
The owner does not need to sign in to Xcode again, so do not ask for that." "$output"
  run "${who[@]}" XCODEBUILD_GUARD_SCREEN_LOCKED=0 "${command[@]}"
  is "the message for no accounts on stderr" \
    "xcodebuild: stopped before Xcode started: Xcode's cached account list is empty or missing.
The list is DVTDeveloperAccountManagerAppleIDLists[\"IDE.Identifiers.Prod\"] in com.apple.dt.Xcode.plist.
Do not ask the owner to sign in to Xcode first. An earlier signed build on a locked screen probably
emptied the list, and the login in the keychain is then still intact.
To repair it, follow docs/xcodebuild-guard.md in chhoumann/dotfiles." "$output"
  is "the repair document exists" yes "$([[ -s "$repo/docs/xcodebuild-guard.md" ]] && echo yes)"
}

# Linux has no CoreGraphics, so there the wrapper asks ioreg, as it does over SSH on macOS. On macOS
# this would read the real screen.
test_ioreg() {
  local fake="$root/test_ioreg/bin" name expected root_keys
  local locked_user='<dict><key>CGSSessionScreenIsLocked</key><true/></dict>' user='<dict/>'
  mkdir "$fake"
  write_settings "$root/test_ioreg"
  printf '#!/bin/sh\necho Darwin\n' >"$fake/uname"
  printf '#!/bin/sh\n[ "$*" = "-n Root -d1 -a" ] && cat "$IOREG_TEST_OUTPUT"\n' >"$fake/ioreg"
  chmod +x "$fake/uname" "$fake/ioreg"
  while IFS='|' read -r name expected root_keys; do
    [[ "$expected" == stops ]] && expected="$locked" || expected="0 no message $(all -allowProvisioningUpdates)"
    echo "<plist version=\"1.0\"><dict>$root_keys</dict></plist>" >"$fake/output"
    [[ "$name" != "ioreg fails" ]] || rm "$fake/output"
    is "ioreg: $name" "$expected" "$(result "${person[@]}" PATH="$fake:$bin:$stub:$PATH" \
      IOREG_TEST_OUTPUT="$fake/output" XCODEBUILD_GUARD_XCODE_PLIST="$root/test_ioreg/accounts-FMT_XML.plist" \
      -- -allowProvisioningUpdates)"
  done <<CASES
login window, no list of users|stops|<key>IOConsoleLocked</key><true/>
login window, empty list of users|stops|<key>IOConsoleLocked</key><true/><key>IOConsoleUsers</key><array/>
locked|stops|<key>IOConsoleLocked</key><true/><key>IOConsoleUsers</key><array>$locked_user</array>
unlocked|passes|<key>IOConsoleLocked</key><false/><key>IOConsoleUsers</key><array>$user</array>
unlocked, another user is locked|passes|<key>IOConsoleLocked</key><false/><key>IOConsoleUsers</key><array>$locked_user</array>
no console state, locked user after an unknown item|stops|<key>IOConsoleUsers</key><array><string>non-dict</string>$locked_user</array>
no console state, unlocked user|passes|<key>IOConsoleUsers</key><array>$user</array>
ioreg fails|passes|
CASES
}

test_real_xcodebuild() {
  local copy="$root/copy" expected=0
  mkdir "$copy"
  cp "$repo/scripts/xcodebuild" "$copy/xcodebuild"
  run "${claude[@]}" PATH="$bin:$repo/scripts:$copy:$bin:$copy:$stub:$PATH" xcodebuild -version
  is "finds xcodebuild behind itself, its link and a copy" "0 <-version>" "$status $calls"
  [[ -x /usr/bin/xcodebuild ]] || expected="127 xcodebuild is not installed"
  run "${claude[@]}" PATH=/nonexistent "$bin/xcodebuild" -version
  is "falls back to /usr/bin/xcodebuild" "$expected" "$status$([[ $status -eq 0 ]] || echo " $output")"
}

groups=(test_xcode_27 test_arguments test_no_summary test_straight_through test_package_provider
  test_diagnostics test_status_and_streams test_shells test_message test_signed_build
  test_settings_source test_signed_build_message test_real_xcodebuild)
count=$((496 + 4 * ${#interpreters[@]}))
if [[ "$(uname -s)" != Darwin ]]; then
  groups+=(test_ioreg)
  count=$((count + 8))
fi
for name in "${groups[@]}"; do group "$name" & done
wait
results="$(for name in "${groups[@]}"; do cat "$root/$name/results"; done)"
results+=$'\n'"$(is "every test ran" "$count" "$(grep -cE '^(PASS|FAIL) ' <<<"$results")")"
printf '%s\n' "$results"
echo "$(grep -c '^PASS ' <<<"$results") passed, $(grep -c '^FAIL ' <<<"$results") failed"
! grep -q '^FAIL ' <<<"$results"
