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
# Use it only to search folders, where the real grep would also read node_modules and .git.
# Not on macOS, whose own grep has no -P.
claude_grep() {
  local arg
  for arg do
    case "$arg" in
      -[rR]* | -[!-]*[rR]* | --*recursive | *recurse)
        \grep "$@"
        return
        ;;
    esac
  done
  command grep "$@"
}
case "$OSTYPE" in darwin*) ;; *) alias grep=claude_grep ;; esac
