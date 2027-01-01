#!/usr/bin/env bash
# Tests that tmux.conf parses, and that a pane belongs to whoever started its tmux session, not to
# the agent whose shell started the tmux server.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
# A short path, because macOS limits that of a socket to 104 bytes.
root="$(mktemp -d /tmp/tmux-conf.XXXXXX)"
echo "test files: $root"
clean=(env -i PATH="$PATH" HOME="$root" TMUX_TMPDIR="$root" SHELL=/bin/sh TERM=dumb)
trap 'for server in conf person; do "${clean[@]}" tmux -L "$server" kill-server 2>/dev/null || true; done' EXIT
failures=0

is() {
  if [[ "$2" == "$3" ]]; then
    printf 'PASS %s\n' "$1"
  else
    printf 'FAIL %s: %s (expected %s)\n' "$1" "$3" "$2"
    failures=$((failures + 1))
  fi
}

# What the guards know an agent by: those in scripts/, and agent-ssh-guard in Fleet.
markers=(CLAUDE_CODE_SESSION_ID CODEX_CI ANTIGRAVITY_AGENT)
while IFS= read -r name; do markers+=("$name"); done < <(sed -n 's/^agent=//p' "$repo/scripts/gh" | grep -oE '[A-Z][A-Z_]+')
# The rest of what the shells of Claude Code, Codex and Orca have.
private=(CLAUDE_AGENT_SDK_VERSION CLAUDE_CODE_CHILD_NOTES_DIR CLAUDE_CODE_CHILD_SESSION
  CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_MESSAGING_SOCKET
  CLAUDE_CODE_MESSAGING_TOKEN CLAUDE_CODE_SESSION_ATTENDED CLAUDE_CODE_STARTER_READS_FOLDER_SETTINGS
  CLAUDE_EFFORT CLAUDE_ENV_FILE CLAUDE_PID CLAUDE_PLUGIN_DATA CODEX_COMPANION_SESSION_ID
  CODEX_COMPANION_TRANSCRIPT_PATH ORCA_AGENT_SESSION_SPAWN_TOKEN ORCA_CHAT_SCRATCH_DIR
  ORCA_STRUCTURED_SESSION ORCA_TERMINAL_HANDLE)
# Fleet sets BASH_ENV for a whole host, so everyone has it and keeps it.
host=(BASH_ENV=/dev/null)

# Starts a tmux session as an agent or as a person, and prints which agent its pane belongs to.
pane() { # <server> <tmux session> <agent, or "person">
  local server="$1" name="$2" env=("${host[@]}") var
  if [[ "$3" != person ]]; then
    for var in "${markers[@]}" "${private[@]}"; do env+=("$var=/agent/$3"); done
  fi
  "${clean[@]}" "${env[@]}" tmux -L "$server" -f "$repo/tmux.conf" new-session -d -s "$name" \
    "env >'$root/$server-$name'; tmux -L '$server' wait-for -S '$name'; sleep 60"
  "${clean[@]}" tmux -L "$server" wait-for "$name"
  grep -E '=/agent/|^BASH_ENV=' "$root/$server-$name" | sort
}
marked() { { printf '%s\n' "${host[@]}"; printf "%s=/agent/$1\n" "${markers[@]}"; } | sort; }

is "an agent that starts the server" "$(marked one)" "$(pane conf first one)"
is "a person on a server that an agent started" "${host[*]}" "$(pane conf second person)"
is "another agent on that server" "$(marked two)" "$(pane conf third two)"
is "a person that starts the server" "${host[*]}" "$(pane person first person)"
is "an agent on a server that a person started" "$(marked one)" "$(pane person second one)"
# The server shows errors in the file it starts with only in a pane.
is "tmux.conf parses" "" "$("${clean[@]}" tmux -L conf source-file "$repo/tmux.conf" 2>&1)"

((failures == 0))
