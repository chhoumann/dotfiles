#!/usr/bin/env bash

# Tildes in display labels should stay literal.
# shellcheck disable=SC2088
set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
failures=0

pass() {
  printf 'PASS %s\n' "$1"
}

warn() {
  printf 'WARN %s\n' "$1"
}

fail() {
  printf 'FAIL %s\n' "$1"
  failures=$((failures + 1))
}

add_check() {
  "$2" "$1: $3 ($4)"
}

# shellcheck source=scripts/check-attribution.sh
source "$DOTFILES_DIR/scripts/check-attribution.sh"
check_attribution

check_symlink_into_repo() {
  local path="$1"
  local label="$2"

  if [[ ! -L "$path" ]]; then
    fail "$label is not a symlink"
    return
  fi

  local target
  target="$(readlink "$path")"
  if [[ "$target" != "$DOTFILES_DIR/"* ]]; then
    fail "$label does not point into dotfiles"
    return
  fi

  if [[ ! -e "$path" ]]; then
    fail "$label is a broken symlink"
    return
  fi

  pass "$label linked into dotfiles"
}

if command -v brew >/dev/null 2>&1; then
  pass "homebrew installed"
else
  fail "homebrew installed"
fi

if brew --prefix >/dev/null 2>&1; then
  pass "homebrew usable"
else
  fail "homebrew usable"
fi

if [[ -x "$HOME/.vite-plus/bin/vp" ]]; then
  pass "vite+ binary present"
else
  fail "vite+ binary present"
fi

if [[ -f "$HOME/.vite-plus/env" ]]; then
  pass "vite+ env file present"
else
  fail "vite+ env file present"
fi

# shellcheck disable=SC2016  # Expand in the child zsh.
node_info="$(env -i HOME="$HOME" USER="${USER:-}" LOGNAME="${LOGNAME:-}" SHELL=/bin/zsh PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin /bin/zsh -lic 'printf "%s\n%s\n%s\n%s\n" "$(whence -p node)" "$(whence -p npm)" "$(node -v)" "$(npm -v)"' 2>/dev/null || true)"
node_path="$(printf '%s\n' "$node_info" | sed -n '1p')"
npm_path="$(printf '%s\n' "$node_info" | sed -n '2p')"

if [[ "$node_path" == "$HOME/.vite-plus/bin/"* ]]; then
  pass "node resolves via Vite+"
else
  fail "node resolves via Vite+"
fi

if [[ "$npm_path" == "$HOME/.vite-plus/bin/"* ]]; then
  pass "npm resolves via Vite+"
else
  fail "npm resolves via Vite+"
fi

# shellcheck disable=SC2016  # Expand in the child zsh.
pw_skip_gc="$(env -i HOME="$HOME" USER="${USER:-}" LOGNAME="${LOGNAME:-}" SHELL=/bin/zsh /bin/zsh -c 'printf "%s" "${PLAYWRIGHT_SKIP_BROWSER_GC-}"' 2>/dev/null || true)"
if [[ "$pw_skip_gc" == "1" ]]; then
  pass "PLAYWRIGHT_SKIP_BROWSER_GC=1 in non-interactive zsh"
else
  fail "PLAYWRIGHT_SKIP_BROWSER_GC=1 in non-interactive zsh"
fi

check_symlink_into_repo "$HOME/.zshrc" "~/.zshrc"
check_symlink_into_repo "$HOME/.zprofile" "~/.zprofile"
check_symlink_into_repo "$HOME/.zshenv" "~/.zshenv"
if [[ -f "$HOME/.npmrc" && ! -L "$HOME/.npmrc" ]]; then
  pass "~/.npmrc is a local file"
else
  fail "~/.npmrc is missing or a symlink; run ./install"
fi
check_symlink_into_repo "$HOME/.config/topgrade.toml" "~/.config/topgrade.toml"
check_symlink_into_repo "$HOME/.config/uv/uv.toml" "~/.config/uv/uv.toml"
check_symlink_into_repo "$HOME/.config/atuin/config.toml" '~/.config/atuin/config.toml'
check_symlink_into_repo "$HOME/.config/atuin/themes/github-dark.toml" '~/.config/atuin/themes/github-dark.toml'
check_symlink_into_repo "$HOME/.codex/AGENTS.md" '~/.codex/AGENTS.md'
check_symlink_into_repo "$HOME/.claude/CLAUDE.md" '~/.claude/CLAUDE.md'
check_symlink_into_repo "$HOME/.gemini/GEMINI.md" '~/.gemini/GEMINI.md'

if "$DOTFILES_DIR/scripts/validate-instructions.sh" "$DOTFILES_DIR" >/dev/null 2>&1; then
  pass "managed instruction files free of conflict markers"
else
  fail "managed instruction files contain conflict markers or unmerged entries"
fi

if "$DOTFILES_DIR/scripts/check-listing-aliases.sh"; then
  pass "ls works in agent shells"
else
  fail "ls works in agent shells"
fi

if [[ -e "$HOME/.zprofile.local" ]]; then
  if [[ -r "$HOME/.zprofile.local" ]]; then
    pass "~/.zprofile.local present"
  else
    fail "~/.zprofile.local is not readable"
  fi
else
  warn "~/.zprofile.local missing (optional)"
fi

if [[ -x "$DOTFILES_DIR/dotbot/bin/dotbot" ]]; then
  pass "dotbot checkout usable"
else
  fail "dotbot checkout usable"
fi

for config in default.conf.yaml mac.conf.yaml apps.conf.yaml; do
  if [[ -f "$DOTFILES_DIR/$config" ]]; then
    pass "$config present"
  else
    fail "$config present"
  fi
done

if [[ $failures -gt 0 ]]; then
  exit 1
fi
