# shellcheck shell=bash
# Claude Code pastes this text into every Bash call, after its shell snapshot and before the
# command. Keep it to this line, because a syntax error in pasted text would break every call.
. "${CLAUDE_ENV_FILE%/*}/claude-shell.sh"
