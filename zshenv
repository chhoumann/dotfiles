# Minimal environment for every zsh invocation, including non-interactive
# scripts and GUI-spawned shells. Everything here reaches agents, so no secrets.
typeset -U path PATH
source "${${(%):-%N}:A:h}/shell/env.sh"

# ASCII BOAT SHELL INTEGRATION START boat
case ":$PATH:" in
  *":/Users/christian/.ascii/bin:"*) ;;
  *) PATH="/Users/christian/.ascii/bin:$PATH" ;;
esac
export PATH
# ASCII BOAT SHELL INTEGRATION END boat
