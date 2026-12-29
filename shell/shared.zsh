# Shared shell bootstrap for login and interactive Zsh shells.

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

# Orca types the startup command into the shell it starts, so Zellij must not take over there.
_dotfiles_in_orca() {
  [[ "${TERM_PROGRAM-}" == "Orca" || -n "${ORCA_TERMINAL_HANDLE-}${ORCA_USER_DATA_PATH-}${ORCA_REMOTE_VIEWER_CLIPBOARD-}" ]]
}
