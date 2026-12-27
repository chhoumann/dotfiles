#!/usr/bin/env bash
# Behaviour checks for claude/hooks/dedupe-session-env.sh. Linux only (GNU stat).
# Usage: test-dedupe-session-env.sh [awk binary]
# With an awk binary given, the guard runs with that awk first on PATH.
GUARD="$(cd "$(dirname "$0")/.." && pwd)/claude/hooks/dedupe-session-env.sh"
AWKBIN=${1:-}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
if [ -n "$AWKBIN" ]; then
  mkdir "$T/bin"
  case "$AWKBIN" in
    *busybox) printf '#!/bin/sh\nexec %s awk "$@"\n' "$AWKBIN" > "$T/bin/awk"; chmod +x "$T/bin/awk" ;;
    *) ln -s "$AWKBIN" "$T/bin/awk" ;;
  esac
  PATH="$T/bin:$PATH"
fi
pass=0; fail=0
ok() { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
S=$T/cfg/session-env/sess-1; mkdir -p "$S"
# The hook input as Claude Code sends it. The prompt text carries a decoy session id.
INPUT='{"session_id":"sess-1","hook_event_name":"UserPromptSubmit","prompt":"say \"session_id\":\"sess-2\""}'
run() { printf '%s' "$INPUT" | CLAUDE_CONFIG_DIR="$T/cfg" sh "$GUARD"; }
# Runs the guard and reports its exit status plus every byte it printed on stdout or stderr.
run_report() { run 2>&1; echo "status=$?"; }
check() { # name, file, expected content
  if [ "$(cat "$2")" = "$3" ]; then ok; else bad "$1"; echo "  got:      $(tr '\n' '|' < "$2")"; echo "  expected: $(printf '%s' "$3" | tr '\n' '|')"; fi
}
# Every variable a file sets, as bash and as zsh see it after sourcing the file.
vars_after() { for sh in bash zsh; do env -i "$sh" -c '. "$1"; export -p; set' _ "$1" 2>&1 | grep -E '^(export |declare -x |typeset -x )?(A|B|C|D|E|F|CODEX_[A-Z_]+|CLAUDE_PLUGIN_DATA)=' | sort; done; }
same_vars() { # name, original copy, rewritten file
  if [ "$(vars_after "$2")" = "$(vars_after "$3")" ] && [ -n "$(vars_after "$3")" ]; then ok; else bad "$1: sourcing the rewritten file gives different variables"; fi
}
id_of() { stat -c '%i %y' "$1"; }
F=$S/sessionstart-hook-1.sh

# 1. The incident shape: three lines repeated 369 times collapse to the three lines, in order.
BLOCK="export CODEX_COMPANION_SESSION_ID='72fe'
export CODEX_COMPANION_TRANSCRIPT_PATH='/p/a b/72fe.jsonl'
export CLAUDE_PLUGIN_DATA='/d/codex'"
for _ in $(seq 369); do printf '%s\n' "$BLOCK"; done > "$F"; cp "$F" "$T/orig"
run; check "repeated block collapses to one copy" "$F" "$BLOCK"
same_vars "repeated block" "$T/orig" "$F"

# 2. A later assignment still wins: the last occurrence of each line is the one kept.
printf '%s\n' 'A=1' 'B=2' 'A=3' 'B=2' 'A=1' > "$F"; cp "$F" "$T/orig"
run; check "last occurrence kept, order preserved" "$F" "A=3
B=2
A=1"
same_vars "reassigned variable" "$T/orig" "$F"

# 3. Every accepted form of a literal one-line assignment, repeated, is deduped.
PLAIN="export A='x'
export B='it'\"'\"'s'
C=1
declare -x D=\"b \\\"c\\\"\"
export E=/usr/bin:a=b,c@d%e+f-g.h
export F=
# a comment"
printf '%s\n%s\n' "$PLAIN" "$PLAIN" > "$F"; cp "$F" "$T/orig"
run; check "all literal forms are deduped" "$F" "$PLAIN"
same_vars "literal forms" "$T/orig" "$F"

# 4. A line that is not a literal one-line assignment leaves the whole file byte-identical.
#    Lines that expand a variable are in this group: dropping an earlier copy of a line can
#    change what a later expansion sees.
while IFS= read -r line; do
  printf '%s\n' 'export A=1' "$line" 'export A=1' "$line" > "$F"; cp "$F" "$T/before"
  run
  cmp -s "$F" "$T/before" && ok || bad "file with a non-literal line was rewritten: $line"
done <<'EOF'
if [ -d x ]; then
fi
source ~/.nvm/nvm.sh
export A='unterminated
export A="unterminated
export A=1; touch /tmp/x
export A=$(date)
export A="$(date)"
export A="`date`"
export A=b\
export A="b\
export A=`date`
export A=${B
export A="${B"
export A=$'x'
export PATH="$PATH:./node_modules/.bin"
export B=$A
export B="$A"
export B=~/bin
A+=x
cat <<EOT
}
export A=1 B=2
EOF
printf '%s\n' 'A=red' 'B=$A' 'A=red' > "$F"; cp "$F" "$T/before"
run
cmp -s "$F" "$T/before" && ok || bad "a file where B reads A was rewritten: $(tr '\n' '|' < "$F")"

# 5. A file with no repeats is not written to at all.
printf '%s\n' "$BLOCK" > "$F"; before=$(id_of "$F")
run
[ "$(id_of "$F")" = "$before" ] && ok || bad "file without repeats was written to"

# 6. Running twice changes nothing more, and nothing but the env file is left behind.
for _ in 1 2 3; do printf '%s\n' "$BLOCK"; done > "$F"
run; before=$(id_of "$F"); run
[ "$(id_of "$F")" = "$before" ] && ok || bad "second run wrote the file again"
[ "$(ls -A "$S")" = "sessionstart-hook-1.sh" ] && ok || bad "leftovers: $(ls -A "$S" | tr '\n' ' ')"

# 7. Every SessionStart file of the session is handled. Files of other events and of other
#    sessions are left alone, since their hooks can be writing at prompt time.
TWICE=$(printf '%s\n%s' "$BLOCK" "$BLOCK")
printf '%s\n' "$TWICE" > "$S/sessionstart-hook-0.sh"
printf '%s\n' "$TWICE" > "$F"
printf '%s\n' "$TWICE" > "$S/filechanged-hook-0.sh"
mkdir "$T/cfg/session-env/sess-2"; printf '%s\n' "$TWICE" > "$T/cfg/session-env/sess-2/sessionstart-hook-0.sh"
: > "$S/sessionstart-hook-3.sh"
report=$(run_report)
check "first SessionStart file deduped" "$S/sessionstart-hook-0.sh" "$BLOCK"
check "second SessionStart file deduped" "$F" "$BLOCK"
check "FileChanged file untouched" "$S/filechanged-hook-0.sh" "$TWICE"
check "other session untouched (decoy id in the prompt ignored)" "$T/cfg/session-env/sess-2/sessionstart-hook-0.sh" "$TWICE"
[ -f "$S/sessionstart-hook-3.sh" ] && [ ! -s "$S/sessionstart-hook-3.sh" ] && ok || bad "empty file changed or removed"

# 8. Exit 2 from a UserPromptSubmit hook blocks the prompt, and its stdout is added to the
#    model's context. The guard must exit 0 and print nothing, whatever it finds.
[ "$report" = "status=0" ] && ok || bad "after a rewrite: $report"
report=$(run_report)
[ "$report" = "status=0" ] && ok || bad "with nothing to do: $report"
printf '%s\n' 'if x; then' 'if x; then' > "$F"
report=$(run_report)
[ "$report" = "status=0" ] && ok || bad "with a skipped file: $report"
report=$(printf '%s' '{"session_id":"no-such-session"}' | CLAUDE_CONFIG_DIR="$T/cfg" sh "$GUARD" 2>&1; echo "status=$?")
[ "$report" = "status=0" ] && ok || bad "session without env files: $report"

# 9. Without CLAUDE_CONFIG_DIR the default config home under HOME is used.
mkdir -p "$T/home/.claude/session-env/sess-1"; printf '%s\n' "$TWICE" > "$T/home/.claude/session-env/sess-1/sessionstart-hook-0.sh"
printf '%s' "$INPUT" | env -u CLAUDE_CONFIG_DIR HOME="$T/home" sh "$GUARD"
check "default config home" "$T/home/.claude/session-env/sess-1/sessionstart-hook-0.sh" "$BLOCK"

# 10. Env files can hold secrets. A rewrite must never leave a file more readable than it was.
printf '%s\n' "$TWICE" > "$F"; chmod 600 "$F"
(umask 022; run)
check "private file deduped" "$F" "$BLOCK"
[ "$(stat -c %a "$F")" = 600 ] && ok || bad "a 0600 file became $(stat -c %a "$F") after the rewrite"

# 11. A config home whose path holds a backslash sequence is taken literally.
W="$T/c\\tfg"; mkdir -p "$W/session-env/sess-1"; printf '%s\n' "$TWICE" > "$W/session-env/sess-1/sessionstart-hook-0.sh"
report=$(printf '%s' "$INPUT" | CLAUDE_CONFIG_DIR="$W" sh "$GUARD" 2>&1; echo "status=$?")
check "config home with a backslash in its path" "$W/session-env/sess-1/sessionstart-hook-0.sh" "$BLOCK"
[ "$report" = "status=0" ] && ok || bad "config home with a backslash: $report"

# 12. The file is replaced in one step, never written into: a reader that already holds the
#     old file keeps seeing its complete old content, not a half-written one.
printf '%s\n' "$TWICE" > "$F"; ln "$F" "$T/held"
run
check "file deduped" "$F" "$BLOCK"
check "old file content left intact" "$T/held" "$TWICE"

# 13. Claude Code runs the guard twice at once when user and managed settings name it by
#     different paths. The mv wrapper fixes the worst interleaving: a second guard runs from
#     start to finish between the first one's write and its rename.
mkdir "$T/mvbin"
cat > "$T/mvbin/mv" <<EOT
#!/bin/sh
PATH='$PATH'
printf '%s' '{"session_id":"sess-1"}' | CLAUDE_CONFIG_DIR='$T/cfg' sh '$GUARD' > '$T/second' 2>&1
echo "status=\$?" >> '$T/second'
exec mv "\$@"
EOT
chmod +x "$T/mvbin/mv"
rm -r "$S"; mkdir "$S"; printf '%s\n' "$TWICE" > "$F"
report=$(PATH="$T/mvbin:$PATH" run_report)
[ "$report" = "status=0" ] && ok || bad "a guard overtaken by a second one failed: $report"
check "the overtaking guard succeeds" "$T/second" "status=0"
check "file deduped by overlapping guards" "$F" "$BLOCK"
[ "$(ls -A "$S")" = "sessionstart-hook-1.sh" ] && ok || bad "leftovers of overlapping guards: $(ls -A "$S" | tr '\n' ' ')"

# 14. The same with real concurrency: both guards succeed silently in every trial.
failed=0
for _ in $(seq 100); do
  for _ in $(seq 200); do printf '%s\n' "$BLOCK"; done > "$F"
  run_report > "$T/r1" & run_report > "$T/r2" & wait
  [ "$(cat "$T/r1" "$T/r2")" = "status=0
status=0" ] && [ "$(cat "$F")" = "$BLOCK" ] && [ "$(ls -A "$S")" = "sessionstart-hook-1.sh" ] || failed=$((failed+1))
done
[ "$failed" = 0 ] && ok || bad "$failed of 100 concurrent trials failed, last: $(cat "$T/r1" "$T/r2" | tr '\n' '|')"

# 15. A failed rename is reported, and leaves the env file as it was with no temp file beside it.
printf '#!/bin/sh\nexit 1\n' > "$T/mvbin/mv"
printf '%s\n' "$TWICE" > "$F"
report=$(PATH="$T/mvbin:$PATH" run_report)
[ "$report" = "status=1" ] && ok || bad "failed rename: $report"
check "file intact after a failed rename" "$F" "$TWICE"
[ "$(ls -A "$S")" = "sessionstart-hook-1.sh" ] && ok || bad "leftovers after a failed rename: $(ls -A "$S" | tr '\n' ' ')"

echo "awk=$(readlink -f "$(command -v awk)")${AWKBIN:+ as $AWKBIN}: $pass passed, $fail failed"
[ "$fail" = 0 ]
