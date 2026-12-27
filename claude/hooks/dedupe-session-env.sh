#!/bin/sh
# UserPromptSubmit hook: drop exact repeated lines from this session's SessionStart env files.
#
# Claude Code reruns SessionStart hooks on every resume, and its docs tell hooks to append to
# CLAUDE_ENV_FILE, so each file gains a copy of its hook's lines per run. The files are inlined
# into the command string of every Bash tool call, and once that string passes Linux's 128 KiB
# limit for a single argument, no shell starts (E2BIG).
#
# This runs on UserPromptSubmit, not SessionStart: SessionStart hooks run in parallel, and
# replacing a file while its hook appends to it would drop the appended lines.

# Env files can hold secrets, so a replacement file is never more readable than the original.
umask 077
dir=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/session-env/$(jq -r .session_id)
# Two copies of this hook run at once when user and managed settings name it by different paths,
# so each process writes its own temp file, and removes it if it was not moved into place.
trap 'rm -f "$dir"/sessionstart-hook-*.sh.tmp.$$' EXIT
for f in "$dir"/sessionstart-hook-*.sh; do
  [ -f "$f" ] || continue
  # Only a file made purely of one-line assignments of literal values is rewritten. Such lines
  # read nothing, so each variable ends with the value from its last assignment, and keeping
  # the last occurrence of every line preserves exactly that. A line that expands something
  # ($PATH, ~, a command) or belongs to a multi-line construct fails the test, and then the
  # whole file is left alone.
  if out="$f.tmp.$$" awk '
    $0 !~ /^[ \t]*(#.*)?$|^(export +|declare -x +)?[A-Za-z_][A-Za-z0-9_]*=([A-Za-z0-9_@%+=:,.\057-]|\047[^\047]*\047|"([^"\\$`]|\\.)*")*$/ { skip = 1; exit }
    { if (!($0 in last)) distinct++; last[$0] = NR; line[NR] = $0 }
    END {
      if (skip || distinct == NR) exit 1
      for (i = 1; i <= NR; i++) if (last[line[i]] == i) print line[i] > ENVIRON["out"]
    }
  ' "$f"; then
    mv "$f.tmp.$$" "$f"
  fi
done
