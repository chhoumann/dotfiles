#!/usr/bin/env bash
# Tests what sync-remote.sh does on the box. ssh runs its commands here, with the box's home and PATH.
# shellcheck disable=SC2016  # The stand-in scripts expand these variables.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
root="$(mktemp -d)"
echo "test files: $root"
unset GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
export root real_git HOME="$root/mac" XDG_CONFIG_HOME="$root/config" GIT_CONFIG_NOSYSTEM=1
real_git="$(command -v git)"
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com

script() {
  mkdir -p "$(dirname "$1")"
  { echo '#!/usr/bin/env bash'; cat; } >"$1"
  chmod +x "$1"
}
script "$root/bin/ssh" <<<'shift; HOME="$root/box" PATH="$root/box-bin:$PATH" bash -c "$*"'
script "$root/box-bin/skills-sync" <<<'exit 0'
script "$root/box-bin/agent-host-doctor" <<<'exit 0'
export PATH="$root/bin:$PATH"

mac="$root/mac/Developer"
script "$root/seed/dotfiles/scripts/bootstrap-linux.sh" <<<'echo ran >"$HOME/bootstrapped"'
cp "$repo/scripts/sync-remote.sh" "$root/seed/dotfiles/scripts/"
for name in bootstrap-skills bootstrap-agents-fsn1; do script "$root/seed/skills/scripts/$name.sh" <<<'exit 0'; done
for name in dotfiles skills; do
  git init -q "$root/seed/$name"
  git -C "$root/seed/$name" add .
  git -C "$root/seed/$name" commit -qm first
  git clone -q --bare "$root/seed/$name" "$root/$name.git"
  git clone -q "$root/$name.git" "$mac/$name"
done
git clone -q "$root/dotfiles.git" "$root/box/dotfiles"
git clone -q "$root/skills.git" "$root/box/Developer/skills"
old="$(git -C "$mac/dotfiles" rev-parse HEAD)"
git -C "$mac/dotfiles" commit -q --allow-empty -m second
sync() { "$mac/dotfiles/scripts/sync-remote.sh" box >"$root/output" 2>&1; }

script "$root/box-bin/git" <<<'[ "$*" != version ] || { echo git version 2.53.0; exit; }; exec "$real_git" "$@"'
status=0
sync || status=$?
if ((status == 0)) || [[ "$(git -C "$root/box/dotfiles" rev-parse HEAD)" != "$old" || -e "$root/box/bootstrapped" ]]; then
  echo "FAIL a box with Git before 2.54 keeps its dotfiles: exit=$status"
  exit 1
fi
grep -q 'ppa:git-core/ppa' "$root/output"
echo "PASS a box with Git before 2.54 keeps its dotfiles"

rm "$root/box-bin/git"
sync || { cat "$root/output"; exit 1; }
[[ "$(git -C "$root/box/dotfiles" rev-parse HEAD)" == "$(git -C "$mac/dotfiles" rev-parse HEAD)" && -e "$root/box/bootstrapped" ]]
echo "PASS a box with a newer Git gets them"
