# shellcheck shell=bash
# The one environment for zsh and bash: constants, tool homes and PATH. zshenv and
# bashrc source it for non-interactive shells too, so keep it fast, silent and free
# of secrets: every agent and its children inherit what it exports.

_env_dir="${BASH_SOURCE:-$0}" # zsh puts the sourced file in $0
_env_dir="${_env_dir%/*}"
set -a
# shellcheck source=config/environment.d/90-agents.conf
. "$_env_dir/../config/environment.d/90-agents.conf"
set +a

# Agents get their own Atuin profile, so they neither find nor record personal shell history.
# The default daemon socket ignores ATUIN_HOME, so name it here to stay off the personal daemon.
if [ -n "${CLAUDECODE-}${CODEX_THREAD_ID-}${ANTIGRAVITY_CONVERSATION_ID-}" ]; then
  export ATUIN_HOME="$HOME/.local/state/atuin-agents"
  export ATUIN_DAEMON__SOCKET_PATH="$ATUIN_HOME/atuin.sock"
fi

export EDITOR="${EDITOR:-vim}"
export BUN_INSTALL="$HOME/.bun"
export DENO_INSTALL="$HOME/.deno"
export PNPM_HOME="$HOME/.local/share/pnpm"
export VP_HOME="${VP_HOME:-$HOME/.vite-plus}"

if [ -z "${HOMEBREW_PREFIX-}" ]; then
  if [ -d /opt/homebrew ]; then
    export HOMEBREW_PREFIX="/opt/homebrew"
  elif [ -d /usr/local/opt ] || [ -x /usr/local/bin/brew ]; then
    export HOMEBREW_PREFIX="/usr/local"
  fi
fi

# Works on a copy, because zsh (typeset -U) would remove the second of the two outer colons.
_env_path_drop() {
  local rest=":$PATH:"
  while case "$rest" in *":$1:"*) ;; *) false ;; esac; do
    rest="${rest%%":$1:"*}:${rest#*":$1:"}"
  done
  rest="${rest#:}"
  PATH="${rest%:}"
}

_env_path_prepend() {
  [ -d "$1" ] || return 0
  _env_path_drop "$1"
  PATH="$1:$PATH"
}

_env_path_append() {
  [ -d "$1" ] || return 0
  case ":$PATH:" in *":$1:"*) ;; *) PATH="$PATH:$1" ;; esac
}

if [ -n "${HOMEBREW_PREFIX-}" ]; then
  _env_path_prepend "$HOMEBREW_PREFIX/sbin"
  _env_path_prepend "$HOMEBREW_PREFIX/bin"
fi
_env_path_prepend "$HOME/bin"
_env_path_prepend "$HOME/go/bin"
_env_path_prepend "$BUN_INSTALL/bin"
_env_path_prepend "$HOME/.cargo/bin"
_env_path_prepend "$DENO_INSTALL/bin"
# Personal and Vite+ shims stay ahead of package-manager bins.
_env_path_prepend "$VP_HOME/bin"
_env_path_prepend "$HOME/.local/bin"
_env_path_drop "$PNPM_HOME"

_env_path_append /usr/local/bin
_env_path_append "$HOME/.dotnet"
# Services and agents start without these on Linux, which hides tools such as ip and sysctl.
_env_path_append /usr/sbin
_env_path_append /sbin
export PATH

unset -f _env_path_drop _env_path_prepend _env_path_append
unset _env_dir
