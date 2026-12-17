#!/usr/bin/env bash

set -euo pipefail

DOTFILES_DIR="${1:?dotfiles dir required}"

brew_bin="$(command -v brew || true)"
if [[ -z "$brew_bin" ]]; then
  for candidate in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [[ -x "$candidate" ]]; then
      brew_bin="$candidate"
      break
    fi
  done
fi

if [[ -z "$brew_bin" ]]; then
  echo "Homebrew not found in PATH, /opt/homebrew/bin, or /usr/local/bin" >&2
  exit 1
fi

echo "Installing packages from Brewfile..."
"$brew_bin" bundle --file="${DOTFILES_DIR}/Brewfile"
