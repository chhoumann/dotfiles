# Shared shell bootstrap for login and interactive Zsh shells.

if [[ -z "${HOMEBREW_PREFIX-}" ]]; then
  if [[ -d /opt/homebrew ]]; then
    export HOMEBREW_PREFIX="/opt/homebrew"
  elif [[ -d /usr/local/opt || -x /usr/local/bin/brew ]]; then
    export HOMEBREW_PREFIX="/usr/local"
  fi
fi

if [[ -n "${HOMEBREW_PREFIX-}" ]]; then
  _dotfiles_brew_site_functions="$HOMEBREW_PREFIX/share/zsh/site-functions"
  if [[ -d "$_dotfiles_brew_site_functions" ]] && (( ${fpath[(I)$_dotfiles_brew_site_functions]} == 0 )); then
    fpath=("$_dotfiles_brew_site_functions" $fpath)
  fi
  unset _dotfiles_brew_site_functions
fi

if [[ "${DOTFILES_VITE_PLUS_ENV_SOURCED-}" != "$$" && -f "$HOME/.vite-plus/env" ]]; then
  unset DOTFILES_VITE_PLUS_ENV_SOURCED
  DOTFILES_VITE_PLUS_ENV_SOURCED="$$"
  . "$HOME/.vite-plus/env"
fi

typeset -U path PATH
_dotfiles_vp_bin="${VP_HOME:-$HOME/.vite-plus}/bin"
if [[ -d "$_dotfiles_vp_bin" ]]; then
  path=("$_dotfiles_vp_bin" "${(@)path:#$_dotfiles_vp_bin}")
fi
if [[ -d "$HOME/.local/bin" ]]; then
  path=("$HOME/.local/bin" "${(@)path:#$HOME/.local/bin}")
fi
unset _dotfiles_vp_bin
