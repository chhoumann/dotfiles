#!/usr/bin/env bash
# Tests for agent-host-doctor. The host, services and logins are stubs and fixtures.
# Usage: test-agent-host-doctor.sh [host|policy|logins]   (default: all, in parallel)
set -euo pipefail

if (($# == 0)); then
  "$0" host & host=$!
  "$0" policy & policy=$!
  "$0" logins & logins=$!
  status=0
  for pid in "$host" "$policy" "$logins"; do wait "$pid" || status=1; done
  exit "$status"
fi
section="$1"

repo="$(cd "$(dirname "$0")/.." && pwd)"
root="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/agent-host-doctor-test.XXXXXX")" && pwd -P)"
echo "test files: $root"
unset GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
unset CODEX_HOME OP_SERVICE_ACCOUNT_TOKEN_FILE AGENT_AUTH_CONFIG AGENT_AUTH_PROBE_REPO
umask 022
zsh_bin="$(command -v zsh)"
export HOME="$root/home" XDG_CONFIG_HOME="$root/home/.config" GIT_CONFIG_NOSYSTEM=1
export AGENT_HOST_DOCTOR_PROC="$root/proc" AGENT_HOST_DOCTOR_SYS="$root/sys"
export AGENT_HOST_DOCTOR_PSTORE="$root/pstore" AGENT_HOST_DOCTOR_MANAGED_SETTINGS="$root/managed.json"
bin="$root/bin"
real_python="$(command -v python3)"
real_git="$(command -v git)"
# Only these real tools, so that the doctor cannot find what is installed where the tests run.
mkdir -p "$bin" "$root/tools"
for tool in awk basename bash cat chmod cmp comm cp curl cut date dirname env find git grep head hostname id jq \
  ln ls mkdir mktemp mv paste python3 readlink sed sh sort stat touch tr uname uniq wc; do
  ln -s "$(command -v "$tool")" "$root/tools/$tool"
done
# An agent's rm can be a guard that finds the real one on PATH.
printf '#!/bin/sh\nPATH="%s" exec rm "$@"\n' "$PATH" >"$root/tools/rm"
chmod +x "$root/tools/rm"
export PATH="$bin:$root/tools"
mkdir -p "$HOME/.claude" "$HOME/.codex" "$HOME/.config" "$AGENT_HOST_DOCTOR_PROC" "$AGENT_HOST_DOCTOR_SYS" "$AGENT_HOST_DOCTOR_PSTORE"
failures=0

stub() {
  rm -f "$bin/$1" # It can be a link to the real command.
  {
    echo '#!/bin/sh'
    cat
  } >"$bin/$1"
  chmod +x "$bin/$1"
}

# expect "label" check=status[:actual]... runs the doctor once. The actual value is a glob.
expect() {
  local label="$1" status=0 want id got bad=""
  shift
  "$repo/scripts/agent-host-doctor" --json >"$root/report" 2>"$root/errors" || status=$?
  if ((status > 1)) || [[ -s "$root/errors" ]]; then
    bad=" exit=$status $(cat "$root/errors")"
  else
    for want in "$@"; do
      id="${want%%=*}"
      got="$(jq -r --arg id "$id" '.checks[] | select(.id == $id) | "\(.status):\(.actual)"' "$root/report")"
      [[ "$want" == *:* ]] || got="${got%%:*}"
      # shellcheck disable=SC2053  # The expected value is a glob.
      [[ "$got" == ${want#*=} ]] || bad+=" $id=$got (expected ${want#*=})"
    done
  fi
  if [[ -z "$bad" ]]; then
    printf 'PASS %s\n' "$label"
  else
    printf 'FAIL %s:%s\n' "$label" "$bad"
    failures=$((failures + 1))
  fi
}

# --- A healthy host ---

stub df <<<"case \"\$2\" in /) d=/dev/root ;; *) d=\$(cat '$root/volume') ;; esac; printf 'h\n%s 1 1 1 34%% /\n' \"\$d\""
echo /dev/data >"$root/volume"
stub findmnt <<<"case \"\$*\" in *--fstab*) cat '$root/fstab' ;; *) cat '$root/mounted' ;; esac"
printf '/ rw\n/data noatime\n/mnt/usb noauto\nnone sw\n' >"$root/fstab"
printf '/\n/data\n/proc\n' >"$root/mounted"
stub oomctl <<<"cat '$root/oomctl'"
printf 'Memory Pressure Monitored CGroups:\n\tPath: /user.slice\n' >"$root/oomctl"
stub journalctl <<<"case \"\$*\" in *systemd-oomd*) cat '$root/oomd' ;; *) cat '$root/kernel' ;; esac"
echo 'Linux version' >"$root/kernel"
: >"$root/oomd"
stub systemctl <<<"case \"\$*\" in *show-environment*) echo PLAYWRIGHT_SKIP_BROWSER_GC=1 ;; esac"
stub sudo <<<"cat '$root/lvs'"
stub zsh <<<"printf 'leak:\nplaywright:1\naliases:\nprobe:done\n' | sed '/^leak:\$/d'"
stub ps <<<"cat '$root/ps'"
echo init >"$root/ps"
stub node <<<'echo v24.0.0'
stub atuin <<<'exit 0'
for tool in bc fd killall make rg shellcheck timeout unzip zip magick; do stub "$tool" <<<'exit 0'; done
stub claude <<<'echo "{\"loggedIn\":true}"'
# Like codex-cli 0.180.0, which looks only for a native login.
stub codex <<'STUB'
[ "$*" = "login status" ] || { echo codex-cli; exit 0; }
if [ -e "${CODEX_HOME:-$HOME/.codex}/auth.json" ]; then echo "Logged in using ChatGPT"; else echo "Not logged in"; exit 1; fi
STUB
# Pillow may be missing where the tests run.
stub python3 <<<"case \"\$*\" in *'import PIL'*) exit 0 ;; esac; exec '$real_python' \"\$@\""
mkdir -p "$AGENT_HOST_DOCTOR_SYS/class/watchdog/watchdog0" "$HOME/.t3/userdata"
echo active >"$AGENT_HOST_DOCTOR_SYS/class/watchdog/watchdog0/state"
cp "$repo/claude/settings.json" "$HOME/.claude/settings.json"
cp "$repo/codex/config.linux.toml" "$HOME/.codex/config.toml"
echo '{}' >"$HOME/.codex/auth.json"

t3_db() {
  "$real_python" - "$HOME/.t3/userdata/statev2.sqlite" "$@" <<'PY'
import sqlite3
import sys

db = sqlite3.connect(sys.argv[1])
db.execute("drop table if exists orchestration_v2_projection_threads")
db.execute("create table orchestration_v2_projection_threads (runtime_mode text, created_at text, deleted_at text)")
for index, mode in enumerate(sys.argv[2:]):
    db.execute("insert into orchestration_v2_projection_threads values (?, ?, null)", (mode, f"2026-01-0{index + 1}"))
db.commit()
PY
}
t3_db full-access auto

if [[ "$section" == host && "$(uname -s)" == Linux ]]; then
  expect "a healthy host" root_disk=pass t3_storage=pass mounts=pass vdo_pool=skip hardware_watchdog=pass oomd=pass \
    oom_kills=pass kernel_crashes=pass cli_tools=pass node_installs=pass codex_policy=pass claude_attribution=pass \
    claude_policy=pass claude_retention=pass secret_env_shell=pass secret_env_processes=pass playwright_gc_guard=pass \
    user_services=pass platform_tools=pass "t3_runtime_mode=pass:latest=auto;auto=1,full-access=1" secret_argv=pass \
    agent_auth=skip codex_auth=pass claude_auth=pass

  # --- Host ---

  echo /dev/root >"$root/volume"
  expect "T3 on the only volume is fine" "t3_storage=pass:/dev/root"
  stub df <<<"[ \"\$2\" != /data ] || exit 1; printf 'h\n/dev/root 1 1 1 34%% /\n'"
  expect "a host without /data gets a report" "t3_storage=pass:/dev/root" claude_auth=pass
  stub findmnt <<<"case \"\$*\" in *--fstab*) exit 1 ;; *) cat '$root/mounted' ;; esac"
  expect "an fstab without entries gets a report" mounts=pass:0 claude_auth=pass
  stub findmnt <<<'exit 1'
  expect "unreadable mounts warn" mounts=warn
  # Like uutils coreutils, where sort follows the locale and comm compares bytes. comm checks
  # the order only after a line that is in one file, here /dev, which no fstab declares.
  printf '%s\n' / /var/tmp /data /dev /home/christian/archive /home/christian/Developer /home/christian/.cache /home/christian-old >"$root/mounted-paths"
  if [[ "$(LC_ALL=en_US.UTF-8 sort "$root/mounted-paths" 2>/dev/null)" == "$(LC_ALL=C sort "$root/mounted-paths")" ]]; then
    echo "SKIP mounts in a locale that does not sort by bytes: en_US.UTF-8 is not installed"
  else
    stub findmnt <<<"case \"\$*\" in *--fstab*) sed '/^\/dev\$/d; s/\$/ rw/' '$root/mounted-paths'; echo '/srv/Backup rw' ;; *) cat '$root/mounted-paths' ;; esac"
    stub comm <<<"LC_ALL=C exec '$root/tools/comm' \"\$@\""
    LC_ALL=en_US.UTF-8 expect "mounts in a locale that does not sort by bytes" mounts=fail:/srv/Backup
    rm "$bin/comm"
  fi
  stub findmnt <<<"case \"\$*\" in *--fstab*) cat '$root/fstab' ;; *) cat '$root/mounted' ;; esac"
  stub df <<<'exit 1'
  status=0
  "$repo/scripts/agent-host-doctor" >"$root/report" 2>&1 || status=$?
  if ((status == 2)) && [[ "$(cat "$root/report")" == "agent-host-doctor stopped after 0 checks, without a report" ]]; then
    echo "PASS a doctor that dies halfway says so"
  else
    echo "FAIL a doctor that dies halfway says so: exit=$status $(cat "$root/report")"
    failures=$((failures + 1))
  fi
  stub df <<<"case \"\$2\" in /data) d=/dev/data ;; *) d=/dev/root ;; esac; printf 'h\n%s 1 1 1 91%% /\n' \"\$d\""
  echo /data/home >>"$root/fstab"
  mkdir -p "$AGENT_HOST_DOCTOR_SYS/module/dm_vdo"
  echo '  vdopool  91.20' >"$root/lvs"
  echo inactive >"$AGENT_HOST_DOCTOR_SYS/class/watchdog/watchdog0/state"
  echo 'Memory Pressure Monitored CGroups:' >"$root/oomctl"
  echo 'Out of memory: Killed process 1 (x)' >>"$root/kernel"
  echo 'Memory cgroup out of memory: Killed process 2 (y)' >>"$root/kernel"
  echo 'Killed /user.slice/x due to memory pressure' >"$root/oomd"
  touch "$AGENT_HOST_DOCTOR_PSTORE/dmesg-efi-1"
  t3_db auto full-access
  expect "a broken host" root_disk=fail "t3_storage=fail:/dev/root" "mounts=fail:/data/home" "vdo_pool=fail:vdopool=91.20" \
    "hardware_watchdog=warn:inactive=1" "oomd=fail:0" "oom_kills=warn:kernel=2,oomd=1" "kernel_crashes=fail:1 files*" \
    "t3_runtime_mode=warn:latest=full-access;*"

  # The journal of a host that upgraded from systemd 259 holds both wordings, one per kill.
  cat >"$root/oomd" <<'LOG'
Killed /user.slice/a.scope due to memory pressure for /user.slice being 61.02% > 50.00% for > 20s with reclaim activity
Considered 3 cgroups for killing, top candidates were:
Marked /user.slice/b.scope for killing due to memory pressure for /user.slice being 61.02% > 50.00% for > 20s with reclaim activity
Marked /user.slice/c.scope for killing due to memory used (9) / total (10) and swap used (9) / total (10) being more than 90.00%
Failed to kill all processes in /user.slice/c.scope: Input/output error
LOG
  expect "oomd kills logged by old and new systemd" "oom_kills=warn:kernel=2,oomd=3"

  echo '  vdopool  82.00' >"$root/lvs"
  rm -r "$AGENT_HOST_DOCTOR_SYS/class"
  stub oomctl <<<'exit 1'
  : >"$root/kernel"
  # An old T3 database must not hide that the current one is missing.
  mv "$HOME/.t3/userdata/statev2.sqlite" "$HOME/.t3/userdata/state.sqlite"
  expect "a host with less to read" vdo_pool=warn hardware_watchdog=warn:none oomd=fail oom_kills=warn t3_runtime_mode=warn
  stub sudo <<<'exit 1'
  t3_db
  expect "VDO without sudo warns, T3 without threads is skipped" vdo_pool=warn t3_runtime_mode=skip
  mkdir "$AGENT_HOST_DOCTOR_SYS/class" # No watchdog, so later cases do not depend on it.

  # --- Tools ---

  mkdir "$root/other"
  printf '#!/bin/sh\necho v22.0.0\n' >"$root/other/node"
  chmod +x "$root/other/node"
  stub python3 <<<"case \"\$*\" in *'import PIL'*) exit 1 ;; esac; exec '$real_python' \"\$@\""
  rm "$bin/magick"
  # The wrappers without psmisc and coreutils.
  stub killall <<<'exit 127'
  stub timeout <<<'exit 127'
  PATH="$PATH:$root/other" expect "missing tools and two Node versions" \
    "cli_tools=fail:killall timeout magick python3:PIL" "node_installs=warn:v24.0.0 *,v22.0.0 *"

  # --- Environment ---

  process() {
    mkdir -p "$AGENT_HOST_DOCTOR_PROC/$1"
    echo "$2" >"$AGENT_HOST_DOCTOR_PROC/$1/comm"
    printf 'A=1\0%s\0' "$3" >"$AGENT_HOST_DOCTOR_PROC/$1/environ"
  }
  process 10 amp NPM_TOKEN= # fleet units set it empty
  process 11 rouse ROUSE_TOKEN=fixture
  expect "an empty token and the rouse client itself are fine" secret_env_processes=pass
  process 12 claude NPM_TOKEN=fixture-value
  process 13 claude NPM_TOKEN=fixture-value
  process 14 codex ROUSE_TOKEN=fixture-value
  process 15 node CLAUDE_CODE_OAUTH_TOKEN=fixture-value
  expect "tokens in agent processes" \
    "secret_env_processes=fail:CLAUDE_CODE_OAUTH_TOKEN:node=1,NPM_TOKEN:claude=2,ROUSE_TOKEN:codex=1"

  # The kernel cuts comm at 15 bytes, here inside a two-byte character.
  process 16 $'fourteen-bytes\xc3' NPM_TOKEN=fixture-value
  expect "a process name that is not UTF-8" "secret_env_processes=fail:*NPM_TOKEN:fourteen-bytes\\\\xc3=1*"

  stub systemctl <<<'exit 1'
  expect "no user service manager" user_services=warn playwright_gc_guard=fail
fi

if [[ "$section" == policy ]]; then
  # --- Shells, with the tracked zsh files ---

  ln -sf "$zsh_bin" "$bin/zsh"
  for file in zshenv zprofile zshrc; do ln -s "$repo/$file" "$HOME/.$file"; done
  expect "the tracked zsh files" secret_env_shell=pass agent_shell=pass
  echo 'export NPM_TOKEN=fixture-value' >"$HOME/.zprofile.local"
  expect "a token exported by an untracked file" "secret_env_shell=fail:NPM_TOKEN from .zprofile.local"
  if grep -q fixture-value "$root/report"; then
    echo "FAIL the report holds a token"
    failures=$((failures + 1))
  else
    echo "PASS the report holds no token"
  fi
  rm "$HOME/.zprofile.local"
  rm "$HOME/.zshrc"
  echo 'alias cat=bat' >"$HOME/.zshrc"
  expect "an alias in agent shells" "agent_shell=fail:*cat*"
  stub zsh <<<'exit 1'
  expect "zsh does not start" secret_env_shell=warn playwright_gc_guard=skip agent_shell=skip

  # --- Process arguments ---

  check_argv() {
    printf '%s\n' "$1" >"$root/ps"
    expect "$3" "secret_argv=$2"
  }
  check_argv 'server --token abc123' fail "token value in arguments"
  check_argv 'server --API-KEY=abc123' fail "API key value in arguments"
  check_argv 'env GH_TOKEN=abc123 server' fail "token assignment in arguments"
  check_argv 'server --token /run/server.token --port 1' pass "token file path in arguments"
  check_argv 'server --token /run/server.token --password abc123' fail "password next to a token file path"
  if [[ "$(uname -s)" == Linux ]]; then
    echo 'npx -y xcodebuildmcp@latest' >"$root/ps"
    expect "an Xcode MCP process" "platform_tools=fail:config_files=0,processes=1"
    echo 'claude -p fix xcodebuildmcp' >"$root/ps"
    expect "an agent whose prompt mentions Xcode MCP" platform_tools=pass
  fi

  # --- Claude settings and the commit hook ---

  settings="$HOME/.claude/settings.json"
  rm "$settings"
  expect "missing settings and global hook" claude_settings=fail git_commit_msg_hook=fail
  echo '{' >"$settings"
  expect "invalid settings" claude_settings=fail
  echo '{}' >"$settings"
  expect "empty settings" claude_attribution=fail claude_policy=fail claude_retention=fail
  echo '{"attribution":{"commit":"","pr":"","sessionUrl":false},"cleanupPeriodDays":365}' >"$AGENT_HOST_DOCTOR_MANAGED_SETTINGS"
  expect "managed settings count" claude_attribution=pass claude_policy=fail claude_retention=pass
  rm "$AGENT_HOST_DOCTOR_MANAGED_SETTINGS"
  echo '{"attribution":false}' >"$settings"
  expect "boolean attribution" claude_attribution=fail
  jq '.attribution.pr = "stale"' "$repo/claude/settings.json" >"$settings"
  expect "non-empty PR attribution" claude_attribution=fail
  jq '.attribution.sessionUrl = true' "$repo/claude/settings.json" >"$settings"
  expect "session link enabled" claude_attribution=fail
  jq '.includeCoAuthoredBy = true' "$repo/claude/settings.json" >"$settings"
  expect "legacy attribution enabled" claude_attribution=fail
  cp "$repo/claude/settings.json" "$settings"
  hooks="$HOME/.config/git/hooks"
  mkdir -p "$hooks"
  git config --global core.hooksPath "$hooks"
  cp "$repo/config/git/hooks/commit-msg" "$hooks/"
  expect "a global hooks folder, which a repository can replace" claude_attribution=pass git_commit_msg_hook=fail
  cp "$repo/gitconfig" "$HOME/.gitconfig"
  expect "the tracked Git config" "git_commit_msg_hook=pass:git version *"
  git init -q "$root/caller"
  git -C "$root/caller" config core.hooksPath .husky/_
  GIT_DIR="$root/caller/.git" expect "a repository's own hooks folder is fine" git_commit_msg_hook=pass
  git config --file "$HOME/.gitconfig.local" core.hooksPath "$hooks"
  expect "a global hooks folder next to the hook" "git_commit_msg_hook=fail:core.hooksPath=$hooks"
  rm "$HOME/.gitconfig.local"
  stub git <<<"case \"\$*\" in *' commit '*) exec '$real_git' -c hook.strip-claude-attribution.enabled=false \"\$@\" ;; esac; exec '$real_git' \"\$@\""
  expect "a Git that ignores hooks in its config" git_commit_msg_hook=fail
  rm "$bin/git"
  chmod -x "$hooks/commit-msg"
  expect "a hook that cannot start" git_commit_msg_hook=fail
  printf '#!/bin/sh\nexit 0\n' >"$hooks/commit-msg"
  chmod +x "$hooks/commit-msg"
  expect "a hook that strips nothing" git_commit_msg_hook=fail
  cp "$repo/config/git/hooks/commit-msg" "$hooks/"
  mv "$HOME/.gitconfig" "$HOME/system"
  unset GIT_CONFIG_NOSYSTEM
  export GIT_CONFIG_SYSTEM="$HOME/system"
  expect "the hook in the system config" git_commit_msg_hook=pass
  git config --file "$GIT_CONFIG_SYSTEM" core.hooksPath "$hooks"
  expect "a system hooks folder next to the hook" "git_commit_msg_hook=fail:core.hooksPath=$hooks"
fi

if [[ "$section" == logins ]]; then
  # --- Logins ---

  key="$HOME/.config/cliproxy/key"
  mkdir -p "$(dirname "$key")"
  rm "$HOME/.codex/auth.json"
  expect "Codex without a login" codex_auth=fail:direct
  rm "$HOME/.codex/config.toml"
  echo '{}' >"$HOME/.codex/auth.json" # A native login must not hide a broken key.
  expect "a direct login without a profile" codex_auth=pass:direct codex_policy=fail
  printf 'model_provider = "cliproxy"\n[model_providers.cliproxy.auth]\ncommand = "cat"\nargs = ["%s"]\n' "$key" >"$HOME/.codex/config.toml"
  expect "a missing key" codex_auth=fail:cliproxy_key_missing
  echo not-a-real-key >"$key"
  expect "a key others can read" codex_auth=fail:cliproxy_key_bad_mode:644
  chmod 200 "$key"
  [[ "$(id -u)" == 0 ]] || expect "an unreadable key" codex_auth=fail:cliproxy_key_unreadable
  chmod 600 "$key"
  mv "$HOME/.codex" "$HOME/elsewhere"
  CODEX_HOME="$HOME/elsewhere" expect "CODEX_HOME selects the profile" codex_auth=pass:cliproxy
  mv "$HOME/elsewhere" "$HOME/.codex"
  : >"$key"
  expect "an empty key" codex_auth=fail:cliproxy_key_empty
  rm "$key"
  mkdir "$key"
  expect "a key directory" codex_auth=fail:cliproxy_key_not_a_file
  echo 'model_provider = "cliproxy"' >"$HOME/.codex/config.toml"
  expect "a profile without a key command" codex_auth=fail:cliproxy_key_not_configured
  echo 'token = "placeholder' >"$HOME/.codex/config.toml"
  expect "an invalid profile is not echoed" codex_auth=fail:bad_config

  auth="$HOME/.config/agent-auth"
  stub gh <<<'[ "$*" = "auth token" ]'
  expect "no GitHub App tools" agent_auth=skip
  mkdir -p "$HOME/.local/bin"
  touch "$HOME/.local/bin/github-app-token"
  expect "App tools next to a stored gh login" agent_auth=skip
  stub gh <<<'exit 1'
  expect "App tools without config or gh login" agent_auth=fail
  stub gh <<<'exit 0' # A stored login must not hide that a host lost its App config.
  mkdir -p "$HOME/.cache/agent-auth"
  expect "lost config after the App has worked" agent_auth=fail
  rm -r "$HOME/.cache/agent-auth"
  mkdir "$auth"
  expect "lost config in an existing directory" agent_auth=fail
  echo '{"onePasswordVault":"Agents","privateProbeRepository":"example/probe"}' >"$auth/config.json"
  stub op <<<'echo "[{\"name\":\"Agents\"}]"'
  stub github-app-token <<<'echo ghs_fake'
  stub gh <<<'echo 7'
  stub git <<<"case \"\$1\" in ls-remote) exit 0 ;; esac; exec '$real_git' \"\$@\""
  stub claude <<<'echo "{\"loggedIn\":false}"; exit 1'
  expect "a missing 1Password token, Claude logged out" onepassword_token=fail:missing claude_auth=fail
  echo fake >"$auth/op-service-account-token"
  expect "a 1Password token others can read" onepassword_token=fail:644
  chmod 600 "$auth/op-service-account-token"
  expect "working App logins" onepassword_token=pass onepassword_vaults=pass:Agents github_app=pass:7
  stub op <<<'echo "[{\"name\":\"Agents\"},{\"name\":\"Private\"}]"'
  stub git <<<"case \"\$1\" in ls-remote) exit 1 ;; esac; exec '$real_git' \"\$@\""
  expect "too many vaults and no private clone" "onepassword_vaults=fail:Agents,Private" github_app=fail:example/probe
  stub github-app-token <<<'exit 1'
  expect "no GitHub App token" github_app=fail
fi

((failures == 0))
