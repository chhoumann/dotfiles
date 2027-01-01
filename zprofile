DOTFILES_DIR="${${(%):-%N}:A:h}"

if [[ -x /opt/homebrew/bin/brew ]]; then
  eval "$(/opt/homebrew/bin/brew shellenv)"
elif [[ -x /usr/local/bin/brew ]]; then
  eval "$(/usr/local/bin/brew shellenv)"
fi

source "${DOTFILES_DIR}/shell/shared.zsh"

if [[ -f "$HOME/.config/secrets/api.env" ]]; then
  source "$HOME/.config/secrets/api.env"
fi

# Local machine-specific login shell overrides.
if [[ -f "$HOME/.zprofile.local" ]]; then
  # Remote hosts attach SSH logins to Zellij in this file. Orca terminals can have SSH_CONNECTION
  # too (Orca sets it so that Codex copies through the terminal), so hide it from the file.
  if [[ -n "${SSH_CONNECTION-}" ]] && _dotfiles_in_orca; then
    _dotfiles_ssh_connection="$SSH_CONNECTION"
    unset SSH_CONNECTION
    source "$HOME/.zprofile.local"
    export SSH_CONNECTION="$_dotfiles_ssh_connection"
    unset _dotfiles_ssh_connection
  else
    source "$HOME/.zprofile.local"
  fi
fi


# Added by Antigravity CLI installer
export PATH="/Users/christian/.local/bin:$PATH"
