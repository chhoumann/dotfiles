#!/usr/bin/env bash
# Put the shared release-age policy from npmrc into ~/.npmrc. The live file must
# not link to the repo: `npm login` writes a plain-text token into it.
set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
live="$HOME/.npmrc"
new="$(mktemp "$HOME/.npmrc.XXXXXX")" # mode 0600

cat "$DOTFILES_DIR/npmrc" > "$new"
if [[ -e "$live" ]]; then
  # Keep every local line except old copies of the policy, and the login line this repo once
  # tracked: yarn 1 aborts when NPM_TOKEN is unset, and no shell exports it.
  # shellcheck disable=SC2016  # Match the literal ${NPM_TOKEN}.
  sed -E -e '/^[[:space:]]*min-release-age(-exclude(\[\])?)?[[:space:]]*=/d' \
    -e '/^\/\/registry\.npmjs\.org\/:_authToken=\$\{NPM_TOKEN\}$/d' "$live" >> "$new"
fi
mv -f "$new" "$live" # replaces a symlink, not its target
echo "synced npm release-age policy into $live"
