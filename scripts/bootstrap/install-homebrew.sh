#!/usr/bin/env bash

set -euo pipefail

echo "Installing Homebrew..."
if command -v brew >/dev/null 2>&1; then
  echo "Homebrew already installed"
  brew update
else
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi
