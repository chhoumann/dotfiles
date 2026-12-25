#!/usr/bin/env bash
# Shared by the macOS and agent host doctors. Callers provide add_check.

probe_commit_hook() (
  local dir
  dir="$(mktemp -d)" || return 1
  trap 'rm -rf "$dir"' EXIT
  cd "$dir" || return 1
  git -c core.hooksPath=/dev/null init -q --template= || return 1
  printf '%s\n\n%s\n' 'Doctor probe' 'Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>' >message
  "$1" message && [[ "$(cat message)" == 'Doctor probe' ]]
)

check_attribution() {
  local settings="$HOME/.claude/settings.json" actual hooks
  if ! actual="$(jq -cs '
    if length == 1 and (.[0] | type == "object")
    then .[0] | {attribution,includeCoAuthoredBy}
    else error("invalid settings") end
  ' "$settings" 2>/dev/null)"; then
    add_check claude_attribution fail "Claude settings are missing or invalid" "$settings"
  elif jq -e '
    (.attribution | type == "object" and .commit == "" and .pr == "" and .sessionUrl == false)
    and (.includeCoAuthoredBy // false) == false
  ' <<<"$actual" >/dev/null; then
    add_check claude_attribution pass "Claude attribution is disabled" "$actual"
  else
    add_check claude_attribution fail "Expected empty Claude commit and PR attribution with sessionUrl and co-authorship disabled" "$actual"
  fi

  # Read system and global config outside the caller's repository. --path expands ~.
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  if ! hooks="$(git -C / config --path --get core.hooksPath)" || [[ -z "$hooks" ]]; then
    add_check git_commit_msg_hook fail "Git core.hooksPath is missing" "unset"
  elif [[ ! -d "$hooks" || ! -f "$hooks/commit-msg" || ! -x "$hooks/commit-msg" ]]; then
    add_check git_commit_msg_hook fail "Git commit-msg hook is missing or not executable" "$hooks/commit-msg"
  elif ! probe_commit_hook "$hooks/commit-msg" >/dev/null 2>&1; then
    add_check git_commit_msg_hook fail "Git commit-msg hook failed to strip Claude attribution" "$hooks/commit-msg"
  else
    add_check git_commit_msg_hook pass "Git commit-msg hook strips Claude attribution" "$hooks/commit-msg"
  fi
}
