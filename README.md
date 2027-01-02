# Dotfiles

Automated macOS development environment setup with Homebrew, dotbot, and system preferences automation.

Read about my tools & workflows: https://bagerbach.com/blog/developer-workflow-on-windows-using-wsl-tmux-and-vscode

## Quick Start (Fresh Mac)

```bash
# 1. Install Homebrew
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

# 2. Clone this repo
mkdir -p ~/Developer
git clone https://github.com/chhoumann/dotfiles ~/Developer/dotfiles
cd ~/Developer/dotfiles

# 3. Run bootstrap (installs everything!)
./bootstrap.sh
```

That's it! The bootstrap script will:
- Install Xcode Command Line Tools
- Install all packages from Brewfile (CLI tools + GUI apps)
- Install and configure Vite+ as the preferred Node runtime manager
- Create necessary directories
- Symlink the stable dotfile profiles
- Apply macOS system preferences (optional)
- Enable Touch ID for sudo (optional)
- Configure git user info

## What Gets Installed

### CLI Tools
- **Modern Unix**: `bat`, `eza`, `fzf`, `zoxide`
- **Development**: `git`, `gh`, `lazygit`
- **Languages**: `go`, `rust`, `bun`
- **Terminal**: `zellij`, `starship`, `btop`
- **Python**: `uv`
- **Utilities**: `topgrade`

Node note: bootstrap installs `Vite+` with `curl -fsSL https://vite.plus | bash`, enables managed mode, and sets the default runtime to Node LTS. There is no `mise` or `fnm` setup in this repo anymore, and Homebrew no longer installs `node`.

## Profiles

This repo now uses three installation layers:

- `default`: stable, low-churn core shell/tooling
- `mac`: macOS-specific but still stable config
- `apps`: optional high-churn editor/agent/app state

Fresh-machine bootstrap installs `default` + `mac`.

If you also want the noisier app/editor state, opt in explicitly:

```bash
cd ~/Developer/dotfiles
./install mac apps
```

That `apps` profile is where live app state such as Claude, VS Code, Cursor, and Zed lives. Keeping it separate reduces accidental repo churn.

Git identity is intentionally local now. Shared Git behavior lives in [gitconfig](gitconfig), while per-machine identity lives in `~/.gitconfig.local`. Start from [gitconfig.local.example](gitconfig.local.example) on new machines.

## Tool Ownership

This repo is opinionated about which tool owns which layer:

- Homebrew: system packages, GUI apps, native CLIs
- Vite+: Node runtime and global Node shims
- `uv`: Python tooling
- Cargo: Rust CLIs
- Dotbot: linking tracked config into place

If something drifts, fix it at the owning layer instead of patching around it elsewhere.

### GUI Applications
- **Productivity**: Obsidian, Notion Calendar, Raycast, Anki
- **Development**: Cursor, Zed, Ghostty, Orbstack
- **System**: Karabiner Elements, Stats, Ice
- **Media**: OBS, Spotify, Calibre, Zotero
- **Communication**: Discord

### App Configurations
All configs are version controlled and symlinked:
- Zsh (with zinit, starship, custom aliases)
- Zellij (terminal multiplexer)
- Ghostty (terminal emulator)
- Karabiner Elements (keyboard customization)
- Zed (code editor)
- Lazygit (git TUI)
- npm (`min-release-age=7`)
- pnpm (48 hours: `config/pnpm/rc` for pnpm 10, `config/pnpm/config.yaml` for later versions)
  - To let one version through, such as an urgent security patch, add `minimumReleaseAgeExclude: ["hono@5.0.6"]` to the project's `pnpm-workspace.yaml`. In that project it replaces the shared exclusions.
- uv (`exclude-newer = "7 days"`)
- Safe Chain checks `pip`, `pipx` and `uv` installs for malware and package age, but not `python3 -m pip`: it reports a killed `python3` as a success, and a killed test run must never look like a pass. Use `uv`.
- Claude Code
- Shared agent instructions (`agents/AGENTS.md` linked to `~/.codex/AGENTS.md`, `~/.claude/CLAUDE.md`, and `~/.gemini/GEMINI.md`)
- Atuin (shell history, AI Threads sync, and MCP)
- Scrawl custom transcriber (`config/scrawl/`)
- And more in `config/`

## Individual Commands

If you don't want to run the full bootstrap, use individual commands:

```bash
# Just install packages
brew bundle --file=~/Developer/dotfiles/Brewfile

# Just install or repair Vite+
curl -fsSL https://vite.plus | bash
eval "$("$HOME/.vite-plus/bin/vp" env print)"
vp env setup && vp env on && vp env default lts && vp env install

# Just symlink stable dotfiles
cd ~/Developer/dotfiles && ./install mac

# Include the optional app-state profile
cd ~/Developer/dotfiles && ./install mac apps

# Preview dotbot changes without executing
cd ~/Developer/dotfiles && ./install --dry-run mac

# Verify machine invariants
cd ~/Developer/dotfiles && ./scripts/doctor.sh

# Just apply macOS preferences
bash ~/Developer/dotfiles/macos/defaults.sh

# Just enable Touch ID for sudo
bash ~/Developer/dotfiles/macos/enable-touchid-sudo.sh

# Set up Scrawl custom transcriber (symlink, secrets.env, config.json)
~/Developer/dotfiles/scripts/setup-scrawl.sh

# Register Atuin MCP across installed coding agents (Claude Code, Codex, OpenCode)
~/Developer/dotfiles/scripts/setup-atuin-mcp.sh
```

### Agent history retention, analytics and skill descriptions

Claude Code and Gemini CLI delete sessions after 30 days by default. On every platform, `./install` runs `scripts/bootstrap/sync-agent-history.sh`, which changes only these keys in the live files:

- Claude Code: `cleanupPeriodDays` in `~/.claude/settings.json`, raised to the 365 in `claude/settings.json`. A longer local value stays. Claude Code rejects `0`.
- Gemini CLI: `general.sessionRetention` in `~/.gemini/settings.json`, with the same number of days.
- Codex: `persistence = "save-all"` under `[history]` in `~/.codex/config.toml`, without `max_bytes`. These only control `~/.codex/history.jsonl`. Codex 0.180.0 never deletes session transcripts by age.
- Codex: `enabled = false` under `[analytics]` in the same file.
- Codex: `omit_skill_descriptions = false` under `[features]` in the same file. Codex 0.176.0 and later otherwise list skills by name only.

If Codex has no config file yet, run `./install` again after its first start.

### npm login

`~/.npmrc` is a local file on each machine, because `npm login` writes a plain-text token into it. `./install` copies the release-age policy from `npmrc` into it and keeps every other line. Change the policy in `npmrc`, and log in with `npm login`.

Publishing needs no `NPM_TOKEN`: npm reads the login from `~/.npmrc`, and release workflows use OIDC. Never export the token from a shell file, because Orca and every agent it starts would inherit it.

### Shell environment

`shell/env.sh` sets the constants, tool homes and `PATH` for zsh and bash, and `config/environment.d/90-agents.conf` holds the constants, which systemd reads too. Both reach every agent, so they hold no secrets. A client that needs a token reads its own file, as `rouse` does with `~/.config/rouse/env`.

On macOS, `shell/env.sh` also adds `--mute-audio` to `AGENT_BROWSER_ARGS`, so that `agent-browser` never plays sound. `agent-browser` compares the variable with the running browser on every command, so keep the arguments the same for a whole task:

- For more Chromium flags, run `export AGENT_BROWSER_ARGS="<extra>,--mute-audio"` first, with commas between flags. If only one command passes `--args`, the next one relaunches Chrome and loses the page.
- Firefox, Lightpanda and Obscura refuse Chrome arguments. Run `export AGENT_BROWSER_ARGS=` before the first command, not only in front of it.
- Every new shell adds the mute again, and agents often get a new shell for each command. Repeat the `export` in each one.
- The variable overrides `args` in a trusted config file, such as the one in `AGENT_BROWSER_CONFIG`. Put those flags in the variable instead.

Shells that coding agents start get no aliases, so `ls`, `cat` and `find` are the standard tools. On Linux, `~/.local/bin` also holds wrappers for `tail` (accepts `tail -3 a b`) and for `pkill` and `pgrep`, which pass `--ignore-ancestors` to every call so that a pattern never matches the shell that runs it. On macOS, it holds a wrapper for `timeout` that runs `gtimeout` from Homebrew's `coreutils`.

On every host, `pkill` and `killall` in `~/.local/bin` also guard the shells of Claude Code, Codex and Antigravity. If a process matches that the agent's session did not start, they kill nothing and ask for the exact PID. Outside those shells they run the system's commands. They do not cover full paths such as `/usr/bin/killall`, `sudo`, or `pgrep` piped into `kill`. For options that the guard does not know, such as `killall -w`, it also kills nothing. macOS hides the environment of its own programs, so there it can also refuse such a program from an earlier command, and `kill <pid>` still works.

In the same shells, and in those of Gemini CLI, Cursor, Copilot CLI, OpenCode, Orca agent sessions and any agent that sets `AI_AGENT`, the `gh` wrapper in `~/.local/bin` refuses `gh pr checks --watch` and `gh run watch` unless `--interval` is 60 seconds or more, because all agents share one GitHub API limit. It exits with 64 before it calls GitHub, and prints the `gh event listen` or `rouse watch` command to use instead.

There it also refuses `gh pr merge` and `gh stack merge` for an open pull request of 500 or more changed lines in a `chhoumann` repository, until its description or a comment has the line `Independent review: no open blockers at <head commit>, <reviewer; no private link or session name>`. A pull request in which every commit says `This reverts commit <sha>` passes, except when it restores a reverted change. Of several records for the head commit, the newest decides. If the check fails, for example because GitHub answers with an error, the merge goes through and one line on stderr says so. If the connection hangs, the command hangs too. It checks one pull request, so not the lower layers of a stack or a stack given by its stack number, and does not cover `gh api`, the website or a full path to `gh`. It takes the record at its word.

On macOS, in the same shells as `gh`, the `xcodebuild` wrapper in `~/.local/bin` fails a `test` or `test-without-building` run with `-only-testing` that executed no test, because `xcodebuild` itself reports `TEST SUCCEEDED` and exits with 0. The wrapper exits with 64 and names the right selectors: Swift Testing needs a trailing `()`, as in `-only-testing:'Target/Suite/testName()'`, and XCTest is `Target/Class/testMethod`. If `xcodebuild` printed no test count, for example with `-quiet`, only a single selector of a Swift Testing function without `()` fails.

The same wrapper adds `-packageAuthorizationProvider netrc` to an agent's calls that open a project, even for `clean`, because `xcodebuild` then resolves packages. It otherwise looks for a login in the keychain and can hang on a password dialog when it downloads a binary package. Logins for private downloads over HTTPS then come from `~/.netrc`, which may be missing. Pass `-packageAuthorizationProvider keychain` to use the keychain anyway. Calls that open no project, such as `-version`, `-downloadPlatform` and `-exportArchive`, stay the same.

It also adds `-collect-test-diagnostics never` to an agent's `test` and `test-without-building` runs, because `xcodebuild` can otherwise collect Simulator diagnostics for minutes after a failed test. The error, the crash message, the test logs and the crash report in `~/Library/Logs/DiagnosticReports` stay. Pass `-collect-test-diagnostics on-failure` to get the Simulator logs in the `.xcresult`.

For everyone, not only in an agent's shell, the wrapper stops a command with `-allowProvisioningUpdates` if the screen is locked or Xcode's cached account list is empty. Xcode 27 empties that list when it cannot reach the keychain behind a locked screen, and every later signed build then fails with `No Accounts`. An agent's command over SSH carries none of the variables that identify it, so this check does not look for them. [docs/xcodebuild-guard.md](docs/xcodebuild-guard.md) has the cause and the repair.

The wrapper does not cover `/usr/bin/xcodebuild`, `xcrun xcodebuild`, or tools that call them.

All tmux sessions of a user share one server, which keeps the environment of whoever started it. `tmux.conf` removes the variables of an agent's session from it. Each tmux session then takes only the names that the guards look for from whoever starts it or attaches to it, so the guards still cover an agent's own tmux session and never a person's. They do not cover a window that an agent opens in a person's session.

### Agent host health

`agent-host-doctor` checks the host, agent policy, environment and logins without printing secrets. `--json` gives the same report as JSON. Both replace private keys, home folders, project names, and IP and MAC addresses in the values. On macOS, `./scripts/doctor.sh` checks the Homebrew and dotfiles setup and then runs it.

### Codex through a proxy

`scripts/setup-codex-proxy.sh` points the default `~/.codex` profile at a CLIProxyAPI endpoint over the Responses API and WebSockets, with model discovery. Codex owns that file, so the script edits only its own keys and keeps a backup.

1. Save the host's own proxy key in `~/.config/cliproxy/key` (directory mode 0700, file mode 0600). Codex reads it through the provider's `auth` command. Never export it from a shell profile, because every agent shell would inherit it.
2. Preview, then apply:

   ```bash
   ./scripts/setup-codex-proxy.sh --base-url https://<proxy-host>/v1 --dry-run
   ./scripts/setup-codex-proxy.sh --base-url https://<proxy-host>/v1
   ```

`./install mac` runs the script without `--base-url`, which only repairs a profile that already selects the proxy. It leaves every other profile and its login alone.

Existing chats keep the provider they started with, and Codex refuses to change it on resume. After the switch, `codex resume --last` skips them, so resume an older chat by its ID.

A chat that started on the `openai` provider would keep calling OpenAI directly with a leftover native login. To prevent that, every run on a proxy profile also moves `auth.json` out of the Codex home, so those chats fail fast. The script never deletes or prints it. The archive is `${XDG_STATE_HOME:-~/.local/state}/codex-proxy/archived-auth/` (directory mode 0700, files mode 0600). If `auth.json` is a symlink, only the link moves. If `config.toml` is a symlink, an `auth.json` beside its target moves too, and an `auth.json` link to that file is removed instead of archived.

To go back to the native login, delete the `model_provider` line, then run `codex login` or move the archived file back to `~/.codex/auth.json`. While the profile selects the proxy, the next run archives the login again.

Bootstrap flags:

```bash
./bootstrap.sh --yes
./bootstrap.sh --non-interactive --git-name "Your Name" --git-email "you@example.com"
./bootstrap.sh --with-app-state
./bootstrap.sh --only brew,packages,vite,link
./bootstrap.sh --dry-run
```

## macOS System Settings

The `macos/defaults.sh` script automates these settings:

**Dock**
- Autohide enabled with no delay
- Fast animation (0.4s)
- Hide recent applications

**Finder**
- Show hidden files and all extensions
- Show path bar and status bar
- Column view by default
- Downloads as default location
- Disable file extension warning

**Trackpad**
- Tap to click enabled

**Mission Control**
- All hot corners disabled
- Don't rearrange spaces

**Screenshots**
- Save to `~/Pictures/Screenshots`
- PNG format

## Updating

```bash
# Update Homebrew packages
brew update && brew upgrade

# Or use topgrade to update everything
topgrade

# Pull latest dotfiles safely (never stash-pop onto live symlinked instructions)
cd ~/Developer/dotfiles
git pull --ff-only

# Re-run symlinks if needed (validates instruction files before touching symlinks)
./install mac

# Re-run the health checks
./scripts/doctor.sh
```

> Safe sync rule: `agents/AGENTS.md` is live-symlinked to `~/.codex/AGENTS.md`, `~/.claude/CLAUDE.md`, and `~/.gemini/GEMINI.md`. Keep updates fast-forward (`git pull --ff-only`) and commit or reconcile local edits in a separate branch/worktree instead of running `git stash pop` onto the live checkout. `./install` and `./bootstrap.sh` run `./scripts/validate-instructions.sh` before dotbot runs and fail closed if managed instruction files contain conflict markers or unresolved git unmerged entries.

## Project Structure

```
dotfiles/
├── bootstrap.sh              # Main setup script
├── Brewfile                  # Homebrew packages
├── apps.conf.yaml            # Optional high-churn app/editor state
├── install                   # Dotbot runner
├── default.conf.yaml         # Cross-platform dotbot config
├── mac.conf.yaml            # Mac-specific dotbot config
├── macos/
│   ├── defaults.sh          # System preferences automation
│   └── enable-touchid-sudo.sh
├── scripts/
│   ├── bootstrap/           # Bootstrap step scripts
│   ├── agent-host-doctor    # Host, agent policy, environment and login checks
│   └── doctor.sh            # macOS setup checks, then agent-host-doctor
├── config/                   # Application configs
│   ├── zellij/
│   ├── ghostty/
│   ├── topgrade/
│   ├── karabiner/
│   ├── zed/
│   └── ...
├── zshrc                    # Zsh configuration
├── zprofile                 # Login shell bootstrap
├── zprofile.local.example   # Optional machine-specific login shell extras
├── zshenv                   # Loads shell/env.sh
└── ...
```

## Customization

1. **Edit Brewfile**: Add/remove packages you want
2. **Edit macos/defaults.sh**: Adjust system preferences
3. **Edit zshrc**: Customize your shell
4. **Edit configs**: Modify stable app configurations in `config/`
5. **Use `~/.zprofile.local` / `~/.zshrc.local`**: Keep machine-local overrides out of tracked core config
6. **Use `~/.gitconfig.local`**: Keep machine-specific git identity out of tracked config
7. **Use `~/.config/secrets/api.env`**: Keep exported secrets out of the repo while still letting tracked config reference them. Every agent started from your shell inherits what it exports

## Resources

- [Dotbot](https://github.com/anishathalye/dotbot) - Dotfiles symlinking
- [Homebrew Bundle](https://github.com/Homebrew/homebrew-bundle) - Package management
- [macOS defaults](https://macos-defaults.com) - System preference reference
- [mathiasbynens/dotfiles](https://github.com/mathiasbynens/dotfiles) - Inspiration for macOS automation
