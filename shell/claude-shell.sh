# shellcheck shell=bash
# Changes the shell that Claude Code gives to agents, in zsh and bash. Loaded by claude-env.sh.

# Claude Code runs `eval '<command>' && pwd -P >| <file>`, and shells ignore `set -e` on the left
# of `&&`. If the command has one, start this shell again with eval on its own.
claude_set_e() {
  local call="${ZSH_EXECUTION_STRING-}${BASH_EXECUTION_STRING-}" setup command file
  local eval=" && eval '" pwd=" && pwd -P >| "
  case "$call" in
    *"set -e"* | *"set -"[A-Za-z]"e"* | *"set -o errexit"*) ;;
    *) return ;;
  esac
  # A quote in the command is written '"'"', so the first eval and the last pwd are the real ones.
  setup="${call%%"$eval"*}"
  file="${call##*"$pwd"}"
  command="${call#"$setup$eval"}"
  command="${command%"$pwd$file"}"
  case "$setup$eval$command$pwd$file" in "$call") ;; *) file= ;; esac
  case "$command" in *"'" | *"' < /dev/null") ;; *) file= ;; esac
  case "$file" in
    "" | *[!A-Za-z0-9/._+-]*)
      echo "Not run: set -e would do nothing, because Claude Code changed how it runs commands (see shell/claude-shell.sh in the dotfiles). Use bash -euo pipefail -c '...' or a script file." >&2
      exit 2
      ;;
  esac
  CLAUDE_CALL_RESTARTED=1 exec "${ZSH_ARGZERO:-$BASH}" -c "$setup; eval '$command; (exit \$?)$pwd$file"
}
[ -n "${CLAUDE_CALL_RESTARTED-}" ] || claude_set_e
# Without this, `>> "$CLAUDE_ENV_FILE"` in a command would write to the dotfiles.
unset CLAUDE_CALL_RESTARTED CLAUDE_ENV_FILE

cd() {
  builtin cd "$@" && return
  case "$PWD/" in
    */"${1%/}"/) echo "cd: the shell is already in $PWD" ;;
    *) echo "cd: the shell is in $PWD" ;;
  esac >&2
  return 1
}

# Claude Code's grep function runs ugrep, which rejects patterns such as `.{0,160}x.{0,160}`.
# Make it run the real grep first, except to search folders, where that would also read
# node_modules and .git. A function or alias with a new name would break exported functions,
# because a child shell would not have that name. Not on macOS, whose own grep has no -P.
claude_grep=
case "$OSTYPE" in darwin*) ;; *) claude_grep="$(typeset -f grep)" ;; esac
[ -z "$claude_grep" ] || eval 'function grep {
  local _grep_arg _grep_folders=
  for _grep_arg do
    case "$_grep_arg" in
      -[rR]* | -[!-]*[rR]* | --*recursive | *recurse) _grep_folders=1 ;;
    esac
  done
  if [ -z "$_grep_folders" ]; then
    command grep "$@"
    return
  fi
'"${claude_grep#*'{'}"
unset claude_grep
