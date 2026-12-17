#!/usr/bin/env bash
# Bootstrap a Debian/Ubuntu agent box (e.g. agents-fsn1) from this repo.
#
# Idempotent: every step checks before it acts, so rerunning is the normal
# way to converge a box after the repo changes. Run it via
# scripts/sync-remote.sh from the Mac, or directly on the box:
#
#   ~/dotfiles/scripts/bootstrap-linux.sh --git-name "Name" --git-email you@example.com
#
# No Homebrew on Linux: apt where the archive is good enough, upstream
# release binaries in ~/.local/bin where it is not. Secret values are never
# installed from this repository. A headless host can provide its own
# 1Password service-account token at ~/.config/agent-auth/op-service-account-token.
set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCAL_BIN="$HOME/.local/bin"

git_name=""
git_email=""

while (($#)); do
  case "$1" in
    --git-name)
      shift
      git_name="${1:-}"
      ;;
    --git-email)
      shift
      git_email="${1:-}"
      ;;
    -h|--help)
      sed -n '2,13p' "${BASH_SOURCE[0]}"
      exit 0
      ;;
    *)
      printf 'unknown option: %s\n' "$1" >&2
      exit 1
      ;;
  esac
  shift
done

if [[ ! -f /etc/debian_version ]]; then
  echo "This bootstrap targets Debian/Ubuntu; unsupported system." >&2
  exit 1
fi

step() { printf '\n==> %s\n' "$1"; }

mkdir -p "$LOCAL_BIN"
export PATH="$LOCAL_BIN:$PATH"

step "apt packages"
# gh from GitHub's own apt repo; the Ubuntu archive lags far behind.
if [[ ! -f /etc/apt/sources.list.d/github-cli.list ]]; then
  sudo install -dm 755 /etc/apt/keyrings
  curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg |
    sudo tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" |
    sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null
fi

# 1Password CLI from its signed upstream repository. Service-account auth is
# handled by scripts/op after dotfiles are linked.
if [[ ! -f /etc/apt/sources.list.d/1password.list ]]; then
  curl -sS https://downloads.1password.com/linux/keys/1password.asc |
    sudo gpg --dearmor --yes --output /usr/share/keyrings/1password-archive-keyring.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/1password-archive-keyring.gpg] https://downloads.1password.com/linux/debian/$(dpkg --print-architecture) stable main" |
    sudo tee /etc/apt/sources.list.d/1password.list >/dev/null
  sudo install -dm 755 /etc/debsig/policies/AC2D62742012EA22 /usr/share/debsig/keyrings/AC2D62742012EA22
  curl -sS https://downloads.1password.com/linux/debian/debsig/1password.pol |
    sudo tee /etc/debsig/policies/AC2D62742012EA22/1password.pol >/dev/null
  curl -sS https://downloads.1password.com/linux/keys/1password.asc |
    sudo gpg --dearmor --yes --output /usr/share/debsig/keyrings/AC2D62742012EA22/debsig.gpg
fi
sudo apt-get update -qq

# Filter the wishlist against what this release actually ships, so one
# missing package (e.g. eza on older Ubuntus) doesn't sink the whole run.
apt_wanted=(
  zsh tmux git curl unzip jq ripgrep fd-find bat tree rsync
  zoxide eza btop direnv shellcheck hyperfine gh 1password-cli
)
apt_missing=()
apt_install=()
for pkg in "${apt_wanted[@]}"; do
  if apt-cache show "$pkg" >/dev/null 2>&1; then
    apt_install+=("$pkg")
  else
    apt_missing+=("$pkg")
  fi
done
sudo apt-get install -y -qq "${apt_install[@]}"
if ((${#apt_missing[@]})); then
  printf 'not in apt on this release, skipped: %s\n' "${apt_missing[*]}"
fi

step "ubuntu binary-name shims (fd, bat)"
if command -v fdfind >/dev/null && [[ ! -e "$LOCAL_BIN/fd" ]]; then
  ln -s "$(command -v fdfind)" "$LOCAL_BIN/fd"
fi
if command -v batcat >/dev/null && [[ ! -e "$LOCAL_BIN/bat" ]]; then
  ln -s "$(command -v batcat)" "$LOCAL_BIN/bat"
fi

step "upstream release binaries"
version_ge() {
  [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | sed -n '1p')" == "$2" ]]
}

installed_version() {
  local raw
  raw="$("$1" --version 2>/dev/null || true)"
  if [[ "$raw" =~ ([0-9]+\.[0-9]+\.[0-9]+) ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  fi
}

# install_release <cmd> <owner/repo> <asset-suffix> [min-version]
# Downloads the latest release asset whose name ends with the suffix,
# extracts it, and installs the binary named <cmd> into ~/.local/bin.
# Skips when the command already exists anywhere on PATH, unless
# min-version is provided and the installed version is older (never
# downgrades). Suffix matching (not substring) keeps .sha256 and sibling
# packages like atuin-server from being picked up.
install_release() {
  local cmd="$1" repo="$2" match="$3" min_ver="${4:-}"
  local current_ver="" release_json="" latest_tag="" latest_ver="" url="" tmp="" bin=""
  if command -v "$cmd" >/dev/null 2>&1; then
    if [[ -z "$min_ver" ]]; then
      echo "$cmd already installed"
      return 0
    fi
    current_ver="$(installed_version "$cmd")"
    if [[ -n "$current_ver" ]] && version_ge "$current_ver" "$min_ver"; then
      echo "$cmd $current_ver already installed (>= $min_ver)"
      return 0
    fi
    echo "upgrading $cmd (${current_ver:-unknown} -> >= $min_ver)"
  fi
  release_json="$(curl -fsSL "https://api.github.com/repos/$repo/releases/latest")"
  latest_tag="$(jq -r '.tag_name // ""' <<<"$release_json")"
  if [[ "$latest_tag" =~ ([0-9]+\.[0-9]+\.[0-9]+) ]]; then
    latest_ver="${BASH_REMATCH[1]}"
  fi
  if [[ -n "$current_ver" && -n "$latest_ver" ]] && ! version_ge "$latest_ver" "$current_ver"; then
    echo "WARN: latest $repo release ($latest_ver) is older than installed $cmd ($current_ver); skipping downgrade" >&2
    return 0
  fi
  if [[ -n "$min_ver" && -n "$latest_ver" ]] && ! version_ge "$latest_ver" "$min_ver"; then
    echo "WARN: latest $repo release ($latest_ver) is below required $min_ver; skipping $cmd" >&2
    return 0
  fi
  url="$(jq -r --arg m "$match" '[.assets[].browser_download_url | select(endswith($m))] | first // empty' <<<"$release_json")"
  if [[ -z "$url" ]]; then
    echo "WARN: no release asset matching '$match' for $repo; skipping $cmd" >&2
    return 0
  fi
  tmp="$(mktemp -d)"
  curl -fsSL "$url" -o "$tmp/asset"
  tar -xzf "$tmp/asset" -C "$tmp"
  bin="$(find "$tmp" -type f -name "$cmd" -print -quit)"
  if [[ -n "$bin" ]]; then
    install -m 755 "$bin" "$LOCAL_BIN/$cmd.tmp"
    mv -f "$LOCAL_BIN/$cmd.tmp" "$LOCAL_BIN/$cmd"
  fi
  rm -rf "$tmp"
  if command -v "$cmd" >/dev/null 2>&1; then
    echo "installed $cmd $(installed_version "$cmd")"
  else
    echo "WARN: $cmd install failed" >&2
  fi
}

# fzf from upstream: the archive's version predates `fzf --zsh`, which the
# zshrc relies on outside of Homebrew.
install_release fzf junegunn/fzf "linux_amd64.tar.gz"
install_release delta dandavison/delta "x86_64-unknown-linux-gnu.tar.gz"
install_release lazygit jesseduffield/lazygit "linux_x86_64.tar.gz"
install_release zellij zellij-org/zellij "zellij-x86_64-unknown-linux-musl.tar.gz"
case "$(uname -m)" in
  x86_64|amd64) atuin_arch="x86_64-unknown-linux-gnu" ;;
  aarch64|arm64) atuin_arch="aarch64-unknown-linux-gnu" ;;
  *) atuin_arch="x86_64-unknown-linux-gnu" ;;
esac
# Atuin Threads, cross-agent resume, and [mcp] feedback = false require >= 18.28.0.
install_release atuin atuinsh/atuin "atuin-${atuin_arch}.tar.gz" "18.28.0"
install_release uca chhoumann/uca "linux_amd64.tar.gz"

# install_verified_binary <cmd> <owner/repo> <asset-prefix>
# Downloads the latest release binary (<asset-prefix>-linux-<arch>) and verifies
# its SHA-256 against the same release's SHA256SUMS asset before installing into
# ~/.local/bin/<cmd>. Supports x86_64/amd64 and aarch64/arm64, and skips when
# the command already exists anywhere on PATH.
install_verified_binary() {
  local cmd="$1" repo="$2" prefix="$3" arch asset_name
  if command -v "$cmd" >/dev/null 2>&1; then
    echo "$cmd already installed"
    return 0
  fi
  case "$(uname -m)" in
    x86_64|amd64) arch="amd64" ;;
    aarch64|arm64) arch="arm64" ;;
    *)
      echo "WARN: unsupported architecture '$(uname -m)' for $cmd; skipping" >&2
      return 0
      ;;
  esac
  asset_name="${prefix}-linux-${arch}"
  (
    set -euo pipefail
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT

    release_json="$(curl -fsSL "https://api.github.com/repos/$repo/releases/latest")"
    asset_url="$(jq -r --arg name "$asset_name" \
      '.assets[] | select(.name == $name) | .browser_download_url' <<<"$release_json" | head -1)"
    sums_url="$(jq -r \
      '.assets[] | select(.name == "SHA256SUMS") | .browser_download_url' <<<"$release_json" | head -1)"
    if [[ -z "$asset_url" || -z "$sums_url" ]]; then
      echo "ERROR: missing release asset '$asset_name' or SHA256SUMS for $repo" >&2
      exit 1
    fi

    curl -fsSL "$asset_url" -o "$tmp/$asset_name"
    curl -fsSL "$sums_url" -o "$tmp/SHA256SUMS"

    expected_sha="$(awk -v name="$asset_name" '
      {
        sub(/\r$/, "")
        file = $2
        sub(/^\*/, "", file)
        sub(/^\.\//, "", file)
        if (NF == 2 && file == name) { print tolower($1); exit }
      }
    ' "$tmp/SHA256SUMS")"
    if [[ ! "$expected_sha" =~ ^[0-9a-f]{64}$ ]]; then
      echo "ERROR: no valid SHA-256 entry for '$asset_name' in $repo SHA256SUMS" >&2
      exit 1
    fi

    if command -v sha256sum >/dev/null 2>&1; then
      actual_sha="$(sha256sum "$tmp/$asset_name" | awk '{print tolower($1)}')"
    elif command -v shasum >/dev/null 2>&1; then
      actual_sha="$(shasum -a 256 "$tmp/$asset_name" | awk '{print tolower($1)}')"
    else
      echo "ERROR: neither sha256sum nor shasum found; cannot verify $cmd" >&2
      exit 1
    fi

    if [[ "$actual_sha" != "$expected_sha" ]]; then
      echo "ERROR: SHA-256 mismatch for $asset_name (expected $expected_sha, got $actual_sha)" >&2
      exit 1
    fi

    install -m 755 "$tmp/$asset_name" "$LOCAL_BIN/$cmd"
  ) || return 1
  echo "installed $cmd"
}

install_verified_binary witr pranshuparmar/witr "witr"

step "starship"
if command -v starship >/dev/null 2>&1; then
  echo "starship already installed"
else
  curl -sS https://starship.rs/install.sh | sh -s -- -y -b "$LOCAL_BIN"
fi

step "uv"
if command -v uv >/dev/null 2>&1; then
  echo "uv already installed"
else
  # The installer respects this and leaves shell rc files alone (PATH
  # already covers ~/.local/bin via zshenv).
  curl -LsSf https://astral.sh/uv/install.sh | env UV_NO_MODIFY_PATH=1 INSTALLER_NO_MODIFY_PATH=1 sh
fi

step "node + agent CLIs"
if ! command -v node >/dev/null 2>&1; then
  curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
  sudo apt-get install -y -qq nodejs
fi

# npm globals go under ~/.local so the agent CLIs can update themselves
# without sudo (uca, `claude update`). Set in npm's machine-global config,
# not ~/.npmrc, which dotbot links to the repo file shared with the Mac.
# Single quotes keep ${HOME} literal; npm expands it per user.
npm_globalconfig="$(npm config get globalconfig)"
if ! sudo grep -qs '^prefix=' "$npm_globalconfig"; then
  sudo install -dm 755 "$(dirname "$npm_globalconfig")"
  # shellcheck disable=SC2016  # ${HOME} must stay literal; npm expands it.
  echo 'prefix=${HOME}/.local' | sudo tee -a "$npm_globalconfig" >/dev/null
fi

# Migrate agent CLIs that earlier bootstraps installed root-owned under /usr.
for pkg in @anthropic-ai/claude-code @openai/codex; do
  if [[ -d "/usr/lib/node_modules/$pkg" ]]; then
    echo "migrating root-owned $pkg to user prefix"
    sudo npm rm -g --prefix /usr "$pkg"
  fi
done

command -v pnpm >/dev/null 2>&1 || corepack enable --install-directory "$LOCAL_BIN" pnpm
command -v claude >/dev/null 2>&1 || npm install -g @anthropic-ai/claude-code
command -v codex >/dev/null 2>&1 || npm install -g @openai/codex

step "zinit"
"$DOTFILES_DIR/scripts/bootstrap/install-zinit.sh"

step "git identity"
git_args=(--non-interactive)
[[ -n "$git_name" ]] && git_args+=(--name "$git_name")
[[ -n "$git_email" ]] && git_args+=(--email "$git_email")
"$DOTFILES_DIR/scripts/bootstrap/configure-git.sh" "${git_args[@]}"

step "link dotfiles (dotbot, default profile)"
"$DOTFILES_DIR/install"

step "claude settings"
# The repo file is a baseline, not the live file: Claude Code and hook
# installers also write to ~/.claude/settings.json, so we merge — baseline
# wins for the keys it defines, while machine-local keys not in the baseline
# (such as `hooks`) survive. `permissions.allow` is intentionally reset to
# the repo baseline on every run so dotfiles stays the single source of truth
# across Linux hosts without silent per-machine drift.
mkdir -p "$HOME/.claude"
claude_settings="$HOME/.claude/settings.json"
if [[ -s "$claude_settings" ]]; then
  merged="$(
    jq -s '
      .[0] as $local | .[1] as $baseline |
      ($local * $baseline)
      | if ($baseline.permissions | type == "object") and ($baseline.permissions | has("allow")) then
          .permissions.allow = $baseline.permissions.allow
        elif (.permissions | type == "object") then
          del(.permissions.allow)
        else
          .
        end
    ' "$claude_settings" "$DOTFILES_DIR/claude/settings.json"
  )"
  printf '%s\n' "$merged" > "$claude_settings"
else
  cp "$DOTFILES_DIR/claude/settings.json" "$claude_settings"
fi
echo "merged claude baseline into $claude_settings"

step "codex config and policy"
mkdir -p "$HOME/.codex"
codex_config="$HOME/.codex/config.toml"
if [[ ! -f "$codex_config" ]]; then
  cp "$DOTFILES_DIR/codex/config.linux.toml" "$HOME/.codex/config.toml"
  echo "installed codex config baseline"
else
  # Codex may add runtime-owned settings to this file. Converge only the
  # policy keys that define the safe automatic mode and preserve the rest.
  python3 - "$DOTFILES_DIR/codex/config.linux.toml" "$codex_config" <<'PY'
import re
import sys
from pathlib import Path

baseline_path, live_path = map(Path, sys.argv[1:])
managed = ("approval_policy", "sandbox_mode", "approvals_reviewer")
baseline = baseline_path.read_text()
live = live_path.read_text()

for key in managed:
    match = re.search(rf"(?m)^{re.escape(key)}\s*=\s*(.+)$", baseline)
    if match is None:
        raise SystemExit(f"missing managed Codex key in baseline: {key}")
    replacement = f"{key} = {match.group(1)}"
    pattern = rf"(?m)^{re.escape(key)}\s*=.*$"
    if re.search(pattern, live):
        live = re.sub(pattern, replacement, live, count=1)
    else:
        section = re.search(r"(?m)^\[", live)
        offset = section.start() if section else len(live)
        live = live[:offset].rstrip() + "\n" + replacement + "\n\n" + live[offset:].lstrip()

live_path.write_text(live)
PY
  echo "converged managed Codex policy keys"
fi

step "atuin MCP registration"
"$DOTFILES_DIR/scripts/setup-atuin-mcp.sh"

step "login shell"
zsh_path="$(command -v zsh)"
if [[ "$(getent passwd "$USER" | cut -d: -f7)" == "$zsh_path" ]]; then
  echo "login shell already $zsh_path"
else
  grep -qx "$zsh_path" /etc/shells || echo "$zsh_path" | sudo tee -a /etc/shells >/dev/null
  sudo chsh -s "$zsh_path" "$USER"
  echo "login shell set to $zsh_path"
fi

if [[ "$(hostname -s)" == "agents-fsn1" ]]; then
  step "effective agent skills"
  "$HOME/Developer/skills/scripts/bootstrap-agents-fsn1.sh"
fi

step "agent host health"
agent-host-doctor --json

printf '\nBootstrap complete. One-time manual steps (interactive OAuth, no stored keys):\n'
printf '  claude        # Claude Code login\n'
printf '  codex login   # Codex login\n'
