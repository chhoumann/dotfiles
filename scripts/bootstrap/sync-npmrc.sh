#!/usr/bin/env bash
# Put the shared release-age policy from npmrc into ~/.npmrc. The live file must
# not link to the repo: `npm login` writes a plain-text token into it.
set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
live="$HOME/.npmrc"
new="$(mktemp "$HOME/.npmrc.XXXXXX")" # mode 0600

cat "$DOTFILES_DIR/npmrc" > "$new"
if [[ -e "$live" ]]; then
  # Keep every local line except old copies of the policy.
  sed -E '/^[[:space:]]*min-release-age(-exclude(\[\])?)?[[:space:]]*=/d' "$live" >> "$new"
fi
mv -f "$new" "$live" # replaces a symlink, not its target
echo "synced npm release-age policy into $live"
