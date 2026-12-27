#!/usr/bin/env bash
# Tests for the commit hook that the tracked gitconfig installs, with real commits.
set -euo pipefail
trap 'echo "FAIL stopped at line $LINENO"' ERR

repo="$(cd "$(dirname "$0")/.." && pwd)"
root="$(mktemp -d)"
echo "test files: $root"
unset GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
export HOME="$root" XDG_CONFIG_HOME="$root/.config" GIT_CONFIG_NOSYSTEM=1 GIT_EDITOR=true
mkdir -p "$root/.config/git"
ln -s "$repo/config/git/hooks" "$root/.config/git/hooks"
ln -s "$repo/gitconfig" "$root/.gitconfig"
git config --file "$root/.gitconfig.local" user.name Test
git config --file "$root/.gitconfig.local" user.email test@example.com
failures=0

claude='Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>'
footer='🤖 Generated with [Claude Code](https://claude.com/claude-code)'
commit() { git commit -q --allow-empty -m "$1"; }
# expect LABEL MESSAGE compares the last commit message.
expect() {
  git log -1 --format=%B >"$root/actual"
  if printf '%s\n\n' "$2" | diff -u - "$root/actual"; then
    echo "PASS $1"
  else
    echo "FAIL $1"
    failures=$((failures + 1))
  fi
}
new_repo() {
  git init -q "$root/$1"
  cd "$root/$1"
}

# --- What goes and what stays ---

new_repo messages
for line in "$claude" "$footer" 'co-authored-by: claude <noreply@anthropic.com>' \
    '🤖 Generated with [Claude Code](https://claude.ai/code)' '🤖 Generated with Claude Code'; do
  commit "Subject

Body

$line" 2>"$root/error"
  expect "removes: $line" $'Subject\n\nBody'
done
for line in 'Co-authored-by: Claude Monet <claude@monet.fr>' 'Co-authored-by: Jean-Claude Dupont <jc@example.fr>' \
    'Co-authored-by: Alice <alice@anthropic.com>' "Co-authored-by: Alice <alice@example.com>, Claude <noreply@anthropic.com>" \
    'Generated with [Claude Code](https://claude.com/claude-code) from the API schema.' \
    "$footer is the footer that the hook removes." "$claude is the trailer that the hook removes." \
    "    $claude"; do
  commit "Subject

$line"
  expect "keeps: $line" "Subject

$line"
done
commit $'Subject\n\n# Details\n\n'"$claude"
expect "keeps the blank line above a heading" $'Subject\n\n# Details'
if commit "$claude" 2>"$root/error"; then exit 1; fi
grep -q refus "$root/error"
echo "PASS refuses a commit that is only attribution"

# --- Every repository ---

new_repo hooks-path
git config core.hooksPath .husky/_
mkdir -p .husky/_
commit "Subject

$claude"
expect "a repository with its own core.hooksPath" Subject
cat >.husky/_/commit-msg <<'HOOK'
#!/bin/sh
echo local >>"$1"
HOOK
chmod +x .husky/_/commit-msg
commit "Subject

$claude"
expect "its own commit-msg hook gets the clean message" $'Subject\nlocal'
rm .husky/_/commit-msg
git commit -q --amend --allow-empty -m "Amended

$claude"
expect "amend" Amended
git switch -qc topic
commit topic
git switch -q main
git merge -q --no-ff -m "Merge

$claude" topic
expect "merge" Merge
base="$(git rev-parse HEAD)"
for step in one two three; do
  echo "$step" >"$step"
  git add "$step"
  case "$step" in
    one) commit one ;;
    two) git commit -q --fixup=HEAD ;;
    three) git commit -q --squash=':/^one' -m "Squashed

$claude" ;;
  esac
done
git rebase -q --autosquash "$base"
expect "autosquash with fixup and squash" $'one\n\nSquashed'
[[ "$(git rev-parse HEAD~1)" == "$base" ]]

new_repo local-hooks
for name in pre-commit commit-msg; do
  cat >".git/hooks/$name" <<'HOOK'
#!/bin/sh
echo "${0##*/}" >>"$HOME/calls"
[ -z "${1:-}" ] || cat "$1" >>"$HOME/calls"
[ "${block:-}" != "${0##*/}" ]
HOOK
  chmod +x ".git/hooks/$name"
done
commit first
git worktree add -q --detach "$root/linked"
for folder in local-hooks linked; do
  cd "$root/$folder"
  : >"$root/calls"
  commit "Clean

$claude"
  printf 'pre-commit\ncommit-msg\nClean\n' | diff -u - "$root/calls"
  for name in pre-commit commit-msg; do
    if block="$name" commit blocked; then exit 1; fi
  done
  expect "hooks in .git/hooks run once and can refuse ($folder)" Clean
done

# --- Git's template ---

# A context line in the verbose diff matches the filter.
new_repo verbose
printf '%s\nold\n' "$claude" >file
git add file
commit before
printf '%s\nnew\n' "$claude" >file
git add file
cat >"$root/editor" <<'EDITOR'
#!/bin/sh
set -eu
cp "$1" "$HOME/template"
printf 'Verbose\n\n%s\n\n' "$trailer" >"$1"
cat "$HOME/template" >>"$1"
EDITOR
chmod +x "$root/editor"
trailer="$claude" GIT_EDITOR="$root/editor" git commit -q
expect "verbose commit" Verbose
grep -Fq " $claude" "$root/template"
sed -n '/^# /,$p' "$root/template" >"$root/comments"
sed -n '/^# /,$p' .git/COMMIT_EDITMSG | diff -u "$root/comments" -
hook="$repo/config/git/hooks/commit-msg"
printf 'Subject\n\n%s\n\n# comment\n' "$claude" >"$root/msg"
"$hook" "$root/msg"
# Git reduces the two blank lines to one.
printf 'Subject\n\n\n# comment\n' | diff -u - "$root/msg"
printf '%s\n# comment\n' "$claude" >"$root/msg"
cat "$root/template" >>"$root/msg"
if "$hook" "$root/msg" 2>"$root/error"; then exit 1; fi
grep -q refus "$root/error"
echo "PASS comments and verbose diff preserved"

exit "$((failures > 0))"
