#!/usr/bin/env bash
# Tests that tmux.conf parses, and that a pane does not belong to the agent whose shell started
# the tmux server.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
# A short path, because macOS limits that of a socket to 104 bytes.
root="$(mktemp -d /tmp/tmux-conf.XXXXXX)"
echo "test files: $root"
clean=(env -i PATH="$PATH" HOME="$root" TMUX_TMPDIR="$root" SHELL=/bin/sh TERM=dumb)
trap '"${clean[@]}" tmux -L conf kill-server 2>/dev/null || true' EXIT
failures=0

is() {
  if [[ "$2" == "$3" ]]; then
    printf 'PASS %s\n' "$1"
  else
    printf 'FAIL %s: %s (expected %s)\n' "$1" "$3" "$2"
    failures=$((failures + 1))
  fi
}

# As the shells of Claude Code, Codex and Orca have them, and the names that scripts/gh looks for.
session=(CLAUDE_CODE_SESSION_ID CLAUDE_CODE_CHILD_SESSION CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_MESSAGING_SOCKET
  CLAUDE_CODE_MESSAGING_TOKEN CLAUDE_PID CODEX_COMPANION_SESSION_ID CODEX_COMPANION_TRANSCRIPT_PATH
  ORCA_AGENT_SESSION_SPAWN_TOKEN ORCA_CHAT_SCRATCH_DIR ORCA_STRUCTURED_SESSION ORCA_TERMINAL_HANDLE
  CLAUDE_ENV_FILE BASH_ENV)
while IFS= read -r name; do session+=("$name"); done < <(sed -n 's/^agent=//p' "$repo/scripts/gh" | grep -oE '[A-Z][A-Z_]+')
agent=(ANTHROPIC_BASE_URL=/dev/null) # Belongs to the host, so it stays.
for name in "${session[@]}"; do agent+=("$name=/dev/null"); done

# Prints which of the variables above a new session has.
names() { # <session> <option or variable>...
  local name="$1"
  shift
  "${clean[@]}" "${agent[@]}" tmux -L conf -f "$repo/tmux.conf" new-session -d -s "$name" "$@" \
    "env >'$root/$name'; tmux -L conf wait-for -S '$name'; sleep 60"
  "${clean[@]}" tmux -L conf wait-for "$name"
  sed -n 's#=/dev/null$##p' "$root/$name" | sort | paste -sd, -
}

is "a server that an agent started" ANTHROPIC_BASE_URL "$(names agent)"
is "a variable that the caller sets for its own session" ANTHROPIC_BASE_URL,CODEX_THREAD_ID \
  "$(names own -e CODEX_THREAD_ID=/dev/null)"
# The server shows errors in the file it starts with only in a pane.
is "tmux.conf parses" "" "$("${clean[@]}" tmux -L conf source-file "$repo/tmux.conf" 2>&1)"

((failures == 0))
