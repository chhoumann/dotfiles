#!/usr/bin/env bash
# Tests for what shells give to agents: shell/env.sh, zshenv, zprofile, zshrc and bashrc,
# the timeout, tail, pkill and pgrep wrappers, and the environment that setup-system.sh writes.
# shellcheck disable=SC2016  # Child shells expand these.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
root="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/shell-env-test.XXXXXX")" && pwd -P)"
echo "test files: $root"
failures=0

is() {
  if [[ "$2" == "$3" ]]; then
    printf 'PASS %s\n' "$1"
  else
    printf 'FAIL %s\n  expected: %s\n  got:      %s\n' "$1" "$2" "$3"
    failures=$((failures + 1))
  fi
}

# A home as ./install leaves it, with tokens in the files their commands read.
home="$root/home"
bin="$root/bin"
mkdir -p "$home/.config/rouse" "$home/.local/bin" "$home/.cargo/bin" "$home/.local/share/pnpm" "$bin"
for file in zshenv zprofile zshrc bashrc; do ln -s "$repo/$file" "$home/.$file"; done
printf 'export ROUSE_URL=http://rouse\nexport ROUSE_TOKEN=fixture\n' >"$home/.config/rouse/env"
echo '//registry.npmjs.org/:_authToken=fixture' >"$home/.npmrc"
echo 'alias grep="grep --personal"' >"$home/.zshrc.local"
for tool in bat eza fd tofu; do
  printf '#!/bin/sh\necho "%s $*"\n' "$tool" >"$bin/$tool"
  chmod +x "$bin/$tool"
done

zsh_bin="$(command -v zsh)"
clean=(env -i HOME="$home" TERM=dumb PATH="$bin:$PATH" __NIXOS_SET_ENVIRONMENT_DONE=1)
tokens='env | grep -cE "^(NPM|ROUSE)_" || true'

is "zsh -c holds no token" 0 "$("${clean[@]}" "$zsh_bin" -c "$tokens" </dev/null)"
is "zsh -lc holds no token" 0 "$("${clean[@]}" "$zsh_bin" -lc "$tokens" </dev/null)"
is "zsh -lic holds no token" 0 "$("${clean[@]}" "$zsh_bin" -lic "$tokens" </dev/null 2>/dev/null)"
is "an agent's zsh holds no token" 0 "$("${clean[@]}" CLAUDECODE=1 "$zsh_bin" -lic "$tokens" </dev/null 2>/dev/null)"
is "bash with bashrc holds no token" 0 "$("${clean[@]}" bash -c ". ~/.bashrc; $tokens" </dev/null)"
is "bash with BASH_ENV holds no token" 0 "$("${clean[@]}" BASH_ENV="$repo/shell/env.sh" bash -c "$tokens" </dev/null)"
is "a token the caller sets for one command still arrives" fixture \
  "$("${clean[@]}" NPM_TOKEN=fixture "$zsh_bin" -c 'print -r "$NPM_TOKEN"' </dev/null)"

# zsh, bash and BASH_ENV give the same environment.
show='printf "%s\n" "$PATH" "$PLAYWRIGHT_SKIP_BROWSER_GC $T3CODE_TELEMETRY_ENABLED $T3CODE_OTEL_SDK_DISABLED $UV_TORCH_BACKEND $AGENT_BROWSER_OBSERVE $EDITOR"'
from_zsh="$("${clean[@]}" "$zsh_bin" -c "$show" </dev/null)"
is "the constants are exported" "1 false true auto 1 vim" "$(tail -n 1 <<<"$from_zsh")"
is "bashrc matches zshenv before its interactive check" "$from_zsh" "$("${clean[@]}" bash -c ". ~/.bashrc; $show" </dev/null)"
is "BASH_ENV matches zshenv" "$from_zsh" "$("${clean[@]}" BASH_ENV="$repo/shell/env.sh" bash -uc "$show" </dev/null)"
observe='echo "$AGENT_BROWSER_OBSERVE"'
is "a zsh script keeps the caller's AGENT_BROWSER_OBSERVE=0" 0 "$("${clean[@]}" AGENT_BROWSER_OBSERVE=0 "$zsh_bin" -c "$observe" </dev/null)"
is "a bash script keeps the caller's AGENT_BROWSER_OBSERVE=0" 0 \
  "$("${clean[@]}" AGENT_BROWSER_OBSERVE=0 BASH_ENV="$repo/shell/env.sh" bash -c "$observe" </dev/null)"
env_file='echo "$CLAUDE_ENV_FILE"'
is "Claude Code finds the file for its shells" "$repo/shell/claude-env.sh" "$("${clean[@]}" "$zsh_bin" -c "$env_file" </dev/null)"
is "a SessionStart hook in zsh keeps the file Claude Code gave it" /hook.sh \
  "$("${clean[@]}" CLAUDE_ENV_FILE=/hook.sh "$zsh_bin" -c "$env_file" </dev/null)"
is "personal bins move to the front once, pnpm's leaves" "$home/.local/bin:$home/.cargo/bin:/a:/b" \
  "$(env -i HOMEBREW_PREFIX=/none HOME="$home" PATH="/a:$home/.cargo/bin:$home/.local/share/pnpm:/b:$home/.local/bin:$home/.cargo/bin" \
    "$(command -v bash)" --norc -c '. "$1/shell/env.sh"; echo "$PATH"' _ "$repo" </dev/null |
    sed -E 's#(:/usr/local/bin|:/usr/sbin|:/sbin)*$##')"
pnpm_last='HOMEBREW_PREFIX=/none HOME=$HOME/none; PATH=/a:/b:$HOME/.local/share/pnpm; . "$0"; echo "${PATH%%:/usr*}"'
is "zsh drops pnpm's bin as the last entry" "/a:/b" "$("${clean[@]}" "$zsh_bin" -fc "$pnpm_last" "$repo/zshenv" </dev/null)"
is "bash drops pnpm's bin as the last entry" "/a:/b" "$("${clean[@]}" bash --norc -c "$pnpm_last" "$repo/shell/env.sh" </dev/null)"
# agent-browser separates arguments with commas or newlines, so a space would join two into one.
browser_args='OSTYPE=$1; . "$0"; printenv AGENT_BROWSER_ARGS || echo unset'
browser_args_are() { # name, OSTYPE, expected value, [NAME=value]
  is "zsh: $1" "$3" "$("${clean[@]}" "${@:4}" "$zsh_bin" -fc "$browser_args" "$repo/zshenv" "$2" </dev/null)"
  is "bash: $1" "$3" "$("${clean[@]}" "${@:4}" bash --norc -uc "$browser_args" "$repo/shell/env.sh" "$2" </dev/null)"
}
browser_args_are "macOS mutes agent-browser" darwin25.0 --mute-audio
browser_args_are "macOS mutes agent-browser when its arguments are empty" darwin25.0 --mute-audio AGENT_BROWSER_ARGS=
for value in --lang=en-GB --disable-features=A,B "--lang=en-GB --mute-audio" --mute-audio-output; do
  browser_args_are "macOS adds the mute after $value" darwin25.0 "$value,--mute-audio" AGENT_BROWSER_ARGS="$value"
done
for value in --mute-audio --mute-audio,--lang=en-GB "--lang=en-GB, --mute-audio" $'--lang=en-GB\n--mute-audio'; do
  browser_args_are "macOS keeps one mute in ${value//$'\n'/\\n}" darwin25.0 "$value" AGENT_BROWSER_ARGS="$value"
done
browser_args_are "Linux sets no agent-browser arguments" linux-gnu unset
browser_args_are "Linux keeps the caller's agent-browser arguments" linux-gnu --lang=en-GB AGENT_BROWSER_ARGS=--lang=en-GB
for dir in /usr/sbin /sbin; do
  [[ -d "$dir" ]] || continue
  is "$dir is on PATH" yes "$([[ ":$(head -n 1 <<<"$from_zsh"):" == *":$dir:"* ]] && echo yes || echo no)"
done

aliases='print -r "${(j:,:)${(k)aliases}}${(j:,:)${(k)saliases}}"; whence -w cat find grep ls | cut -d" " -f2 | sort -u'
for marker in CLAUDECODE=1 CODEX_MANAGED_BY_NPM=1 CODEX_MANAGED_BY_BUN=1 NO_TERMINAL=1; do
  is "no alias reaches an agent shell ($marker)" $'\ncommand' \
    "$("${clean[@]}" "$marker" "$zsh_bin" -lic "$aliases" </dev/null 2>/dev/null)"
done
# Run a command in a terminal and print what follows RESULT: in its output. script(1) differs
# between macOS and Linux, so use Python.
in_terminal() {
  python3 - "$@" <<'PY'
import os
import pty
import sys

pid, terminal = pty.fork()
if pid == 0:
    os.execvp(sys.argv[1], sys.argv[1:])
output = b""
while True:
    try:
        chunk = os.read(terminal, 4096)
    except OSError:
        break
    if not chunk:
        break
    output += chunk
os.waitpid(pid, 0)
print(output.decode().partition("RESULT:")[2].partition("\r\n")[0])
PY
}
is "a person's terminal keeps the aliases" "eza --icons --git --group-directories-first|bat" \
  "$(in_terminal "${clean[@]}" "$zsh_bin" -ic 'print -r "RESULT:${aliases[ls]}|${aliases[cat]}"')"

# Claude Code copies an agent's functions from a login shell, but not those whose names start with
# one underscore, so a function that an agent can call must not need one of them.
printf '#!/bin/sh\necho "safe-chain $*"\nexec "$@"\n' >"$home/.local/bin/safe-chain"
for tool in bun npm pnpm uv; do printf '#!/bin/sh\necho "%s $*"\n' "$tool" >"$home/.local/bin/$tool"; done
chmod +x "$home/.local/bin/"*
snapshot="$root/snapshot.zsh"
"${clean[@]}" CLAUDECODE=1 "$zsh_bin" -lic 'functions -m "[^_]*"; print -r "export PATH=${(q)PATH}"' </dev/null >"$snapshot" 2>/dev/null
for command in "bun --version" "npm install" "pnpm --version" "uv --version"; do
  wrapped="safe-chain $command"$'\n'"$command"$'\nexit 0'
  is "a shell runs $command through Safe Chain" "$wrapped" \
    "$("${clean[@]}" "$zsh_bin" -lic "$command; echo \"exit \$?\"" </dev/null 2>&1)"
  is "a shell snapshot runs $command through Safe Chain" "$wrapped" \
    "$("${clean[@]}" "$zsh_bin" -fc ". '$snapshot'; $command; echo \"exit \$?\"" </dev/null 2>&1)"
done
is "type shows that bun goes through Safe Chain" 1 \
  "$("${clean[@]}" "$zsh_bin" -lic 'type -f bun' </dev/null 2>/dev/null | grep -c 'safe_chain_wrap bun "$@"')"

# zsh prints the code it has parsed with one indent per level, so a function ends at its own indent.
is "no function calls one that a snapshot leaves out" "" "$(
  "$zsh_bin" -fc 'for file; do functions[code]="$(<$file)"; print -r -- "$functions[code]"; done' _ "$repo/zshrc" "$repo"/shell/*.zsh |
    awk '
      /^\t+[^ \t]+ \(\) \{$/ {
        defined[$1]
        if (caller == "") { caller = $1; end = $0; sub(/[^\t].*/, "}", end) }
        next
      }
      $0 == end { caller = end = "" }
      caller ~ /^[^_]/ {
        count = split($0, words, /[^A-Za-z0-9_]+/)
        for (i = 1; i <= count; i++) if (words[i] ~ /^_/) calls[caller " calls " words[i]] = words[i]
      }
      END {
        for (call in calls) if (calls[call] in defined) print call
        if (!("bun" in defined && "gfb" in defined && "ld" in defined && "sf" in defined)) print "cannot read the functions"
      }' | sort
)"

# Zellij starts by itself in Ghostty (zshrc) and in SSH logins (agents-fsn1's ~/.zprofile.local),
# but never in an Orca terminal, where Orca types into the shell that it started.
cat >"$home/.zprofile.local" <<'LOCAL'
if [[ -n "${SSH_CONNECTION-}" && -z "${ZELLIJ_SESSION_NAME-}" && -t 0 && -t 1 ]] \
  && [[ "${TERM_PROGRAM-}" != "zed" && -z "${ZED_TERM-}" ]] \
  && command -v zellij >/dev/null 2>&1; then
  exec zellij attach --create main
fi
export LOCAL_LOGIN=loaded
LOCAL
zellij="$home/.local/bin/zellij"
printf '#!/bin/sh\necho "zellij $*" >>"$0.log"\n' >"$zellij"
chmod +x "$zellij"
zellij_calls() {
  cat "$zellij.log" 2>/dev/null || true
  rm -f "$zellij.log"
}
# Orca gives remote Codex terminals this value, so that Codex copies through the terminal.
orca_ssh="127.0.0.1 0 127.0.0.1 0"
real_ssh="10.0.0.1 55555 10.0.0.2 22"
login='print -r "RESULT:$(printenv SSH_CONNECTION || echo unset)|$LOCAL_LOGIN|${(k)parameters[(I)_dotfiles_ssh*]}"'

result="$(in_terminal "${clean[@]}" TERM_PROGRAM=Orca ORCA_REMOTE_VIEWER_CLIPBOARD=1 SSH_CONNECTION="$orca_ssh" "$zsh_bin" -lic "$login")"
is "an Orca Codex login does not start zellij" "" "$(zellij_calls)"
is "an Orca Codex login keeps SSH_CONNECTION and ~/.zprofile.local" "$orca_ssh|loaded|" "$result"
result="$(in_terminal "${clean[@]}" TERM_PROGRAM=Orca SSH_CONNECTION="$real_ssh" SSH_TTY=/dev/pts/1 "$zsh_bin" -lic "$login")"
is "an Orca login with a real SSH_CONNECTION does not start zellij" "" "$(zellij_calls)"
is "an Orca login keeps a real SSH_CONNECTION and ~/.zprofile.local" "$real_ssh|loaded|" "$result"
result="$(in_terminal "${clean[@]}" TERM_PROGRAM=Orca "$zsh_bin" -lic "$login")"
is "an Orca login without SSH_CONNECTION does not gain one" "unset|loaded|" "$result"
is "an Orca terminal that inherits Ghostty's TERM_PROGRAM does not start zellij" "started|" \
  "$(in_terminal "${clean[@]}" TERM_PROGRAM=ghostty ORCA_TERMINAL_HANDLE=term_x "$zsh_bin" -ic 'print RESULT:started')|$(zellij_calls)"
in_terminal "${clean[@]}" TERM_PROGRAM=ghostty SSH_CONNECTION="$real_ssh" SSH_TTY=/dev/pts/1 "$zsh_bin" -lic true >/dev/null
is "an SSH login starts zellij" "zellij attach --create main" "$(zellij_calls)"
in_terminal "${clean[@]}" TERM_PROGRAM=ghostty "$zsh_bin" -ic true >/dev/null
is "a Ghostty terminal starts zellij" $'zellij list-sessions --no-formatting --short\nzellij ' "$(zellij_calls)"

# The CPU limit ends a wrapper that keeps calling itself, which would otherwise hang the test.
wrapper="$root/timeout-wrapper"
mkdir "$wrapper"
ln -s "$repo/scripts/timeout" "$wrapper/timeout"
run_timeout='ulimit -t 5; timeout -k 1 5 cmd "a b" "" "*"; echo "exit $?"'
run_wrapper=(env -i PATH="$wrapper" "$(command -v bash)" --norc -c "$run_timeout")
is "timeout without coreutils says what to install" \
  $'timeout: gtimeout is not on PATH; run: brew install coreutils\nexit 127' "$("${run_wrapper[@]}" 2>&1)"
printf '#!/bin/sh\nprintf "<%%s>" "$@"\nexit 124\n' >"$wrapper/gtimeout"
chmod +x "$wrapper/gtimeout"
is "timeout passes gtimeout every argument and returns its status" \
  '<-k><1><5><cmd><a b><><*>exit 124' "$("${run_wrapper[@]}" 2>&1)"

if [[ "$(uname -s)" == Linux ]]; then
  ln -s "$repo/scripts/tail" "$home/.local/bin/tail"
  ln -s "$repo/scripts/pkill" "$home/.local/bin/pkill"
  ln -s "$repo/scripts/pkill" "$home/.local/bin/pgrep"
  export PATH="$home/.local/bin:$PATH"
  cd "$root"
  seq 5 >a
  seq 11 15 >b
  is "tail -N takes several files" $'==> a <==\n4\n5\n\n==> b <==\n14\n15' "$(tail -2 a b)"
  is "tail -N takes options after the count" $'5\n15' "$(tail -1 -q a b)"
  is "tail -N reads stdin" $'4\n5' "$(tail -2 <a)"
  is "tail -n still works" $'5' "$(tail -n 1 a)"
  is "tail +N still works" $'5' "$(tail -n +5 a)"
  is "tail -c still works" $'5' "$(tail -c 2 a)"
  is "tail without options still works" "$(cat a)" "$(tail a)"

  # The marker is in the calling shell's own arguments, as in an agent's `bash -c`.
  marker="agent-trap-$$-$RANDOM"
  is "pkill -f spares the shell that calls it" survived "$(bash -c "pkill -f $marker; echo survived")"
  is "pgrep -f does not match the shell that calls it" "" "$(bash -c "pgrep -f $marker; true")"
  # The sleep outlives its shell, so do not let it hold a pipe that reads this test.
  bash -c "sleep 60; : $marker" >/dev/null 2>&1 &
  is "pgrep -f finds another process" "$!" "$(bash -c "pgrep -f $marker; true")"
  bash -c "pkill -9 -f $marker; true"
  status=0
  wait "$!" 2>/dev/null || status=$?
  is "pkill -f with a signal kills another process" 137 "$status"
fi

# Run the block that owns /etc/environment against a fixture root.
etc="$root/etc"
mkdir -p "$etc/profile.d" "$etc/environment.d" "$root/user"
printf 'PATH="/usr/bin"\nTMPDIR=/old\nPLAYWRIGHT_SKIP_BROWSER_GC=1\n' >"$etc/environment"
touch "$etc/profile.d/data-tmp.sh" "$etc/profile.d/other.sh"
sed -n '/^echo "== shared environment/,/^ensure_bind_mount/p' "$repo/server/setup-system.sh" | sed '$d' |
  sed "s#/home/christian#$root/user#g; s#/etc/#$etc/#g" |
  sed "s#\$SERVER_DIR$etc/#\$SERVER_DIR/etc/#g" >"$root/block.sh"
for _ in 1 2; do SERVER_DIR="$repo/server" bash -euo pipefail "$root/block.sh" >/dev/null; done
is "setup-system.sh writes each variable once" $'PATH="/usr/bin"\nTMPDIR=/data/home/tmp\nCODEX_HOME=/data/home/codex' "$(cat "$etc/environment")"
is "setup-system.sh removes only its old copies" other.sh "$(ls "$etc/profile.d")"
is "systemd gets the same file" "" "$(diff "$repo/server/etc/environment.d/50-agentbox.conf" "$etc/environment.d/50-agentbox.conf")"

((failures == 0))
