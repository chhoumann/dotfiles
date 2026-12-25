#!/usr/bin/env bash
set -euo pipefail

hooks="$(cd "$(dirname "$0")/.." && pwd)/config/git/hooks"
root="$(mktemp -d)"
echo "test files: $root"
unset GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
export HOME="$root" XDG_CONFIG_HOME="$root/.config" GIT_CONFIG_NOSYSTEM=1
git config --global user.name Test
git config --global user.email test@example.com
git config --global core.hooksPath "$hooks"
git init -q "$root/repo"
cd "$root/repo"

claude='Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>'
human='Co-Authored-By: Alice <alice@example.com>'
generated='🤖 Generated with [Claude Code](https://claude.com/claude-code)'
commit() { git commit -q --allow-empty -m "$1"; }
expect_message() {
  git log -1 --format=%B >"$root/actual"
  printf '%s\n\n' "$1" | diff -u - "$root/actual"
}

for trailer in "$claude" "$generated" 'co-authored-by: claude <noreply@anthropic.com>' \
    ' Generated WITH [Claude Code]' ' Co-Authored-By: someone at Anthropic'; do
  commit "Subject

Body

$trailer"
  expect_message $'Subject\n\nBody'
done
commit "Subject

$human"
expect_message "Subject

$human"
if commit "$claude" 2>"$root/error"; then exit 1; fi
grep -q 'refus' "$root/error"
echo "PASS message cleanup, human trailers and attribution-only refusal"

# Use a real verbose template. A context line in the diff matches the filter.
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
trailer="$claude" GIT_EDITOR="$root/editor" git -c commit.verbose=true commit -q
expect_message Verbose
grep -Fq " $claude" "$root/template"
sed -n '/^# /,$p' "$root/template" >"$root/comments"
sed -n '/^# /,$p' .git/COMMIT_EDITMSG | diff -u "$root/comments" -
printf 'Subject\n\n%s\n\n# comment\n' "$claude" >"$root/msg"
"$hooks/commit-msg" "$root/msg"
printf 'Subject\n# comment\n' | diff -u - "$root/msg"
printf '%s\n# comment\n' "$claude" >"$root/msg"
cat "$root/template" >>"$root/msg"
if "$hooks/commit-msg" "$root/msg" 2>"$root/error"; then exit 1; fi
grep -q refus "$root/error"
echo "PASS comments and verbose diff preserved"

local_hooks="$PWD/.git/hooks"
cat >"$local_hooks/pre-commit" <<'HOOK'
#!/bin/sh
echo pre >>"$HOME/calls"
exit "${block:-0}"
HOOK
cat >"$local_hooks/commit-msg" <<'HOOK'
#!/bin/sh
echo msg >>"$HOME/calls"
cat "$1" >>"$HOME/calls"
exit "${reject_message:-0}"
HOOK
chmod +x "$local_hooks"/{pre-commit,commit-msg}
git worktree add -q --detach "$root/linked"
for repo in "$root/repo" "$root/linked"; do
  cd "$repo"
  : >"$root/calls"
  commit "Clean

$claude"
  printf 'pre\nmsg\nClean\n' | diff -u - "$root/calls"
  if block=1 commit blocked; then exit 1; fi
  if reject_message=1 commit rejected; then exit 1; fi
  expect_message Clean
done
echo "PASS local hooks and vetoes in normal and linked worktrees"

for name in applypatch-msg pre-applypatch post-applypatch pre-merge-commit prepare-commit-msg \
    post-commit pre-rebase post-checkout post-merge pre-push post-rewrite reference-transaction; do
  cat >"$local_hooks/$name" <<'HOOK'
#!/bin/sh
printf '%s %s\n' "$1" "$2"
cat
HOOK
  chmod +x "$local_hooks/$name"
  printf 'input\n' | "$hooks/$name" one 'two words' >"$root/result"
  printf 'one two words\ninput\n' | diff -u - "$root/result"
done
echo "PASS forwarded arguments and stdin"

mkdir -p .husky/_
cat >.husky/_/commit-msg <<'HOOK'
#!/bin/sh
echo local >>"$1"
HOOK
chmod +x .husky/_/commit-msg
git config core.hooksPath .husky/_
commit "$claude"
expect_message "$claude
local"
echo "PASS repository hooksPath override"
