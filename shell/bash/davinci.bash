# daVinci bash integration.
#
# macOS ships bash 3.2, which cannot load our startup file without replacing
# the one the user configured. Add this file to the user's own profile
# instead:
#
#     source /path/to/shell/bash/davinci.bash
#
# That one line is the whole installation. It appends prompt, command and exit
# marks (OSC 133) and reports the working directory (OSC 7) without replacing
# the user's PS1 or PROMPT_COMMAND. Sourcing it twice, running a nested shell
# or exec'ing another shell leaves a normal shell behind.

# A shell started from an integrated shell inherits the exported guard. Its
# own startup files may still source this file; in that case stay out of the
# way and let the outer shell report the one command that is running.
if [ -n "${_DAVINCI_SHELL_INTEGRATION:-}" ]; then
  return 0 2>/dev/null || exit 0
fi

# Non-interactive shells must never answer prompts or write marks.
case $- in
  *i*) ;;
  *) return 0 2>/dev/null || exit 0 ;;
esac

_DAVINCI_SHELL_INTEGRATION=bash
export _DAVINCI_SHELL_INTEGRATION

_DAVINCI_BASH_READY=0
_DAVINCI_BASH_COMMAND_STARTED=0

_davinci_emit() {
  builtin printf '\033]%s\033\\' "$1"
}

# OSC 7 carries a file URL, so the path must be percent-encoded. C locale makes
# ${#path} and ${path:i:1} count bytes rather than multibyte characters.
_davinci_osc7_payload() {
  local LC_ALL=C
  local path=${PWD-}
  local out=
  local hex
  local i c

  for (( i = 0; i < ${#path}; i++ )); do
    c=${path:i:1}
    case $c in
      [A-Za-z0-9._~/-]) out=$out$c ;;
      "'") out=$out%27 ;;
      *)
        builtin printf -v hex '%%%02X' "'$c"
        out=$out$hex
        ;;
    esac
  done

  builtin printf '7;file://%s%s' "${HOSTNAME:-localhost}" "$out"
}

_davinci_emit_osc7() {
  local payload
  payload=$(_davinci_osc7_payload) || return 0
  _davinci_emit "$payload"
}

_davinci_precmd() {
  local status=$1

  if [ "$_DAVINCI_BASH_COMMAND_STARTED" = 1 ]; then
    _davinci_emit "133;D;${status}"
    _DAVINCI_BASH_COMMAND_STARTED=0
  fi

  _davinci_emit '133;A'
  _davinci_emit_osc7
  _DAVINCI_BASH_READY=1
}

# bash 3.2 has no PS0 and no preexec hook. A DEBUG trap is the only signal
# before a command runs, but it must stay out of the prompt command itself and
# out of startup commands. _DAVINCI_BASH_READY is cleared until the first
# prompt, and the wrapper name is filtered explicitly. Bash does not trace the
# body of an untraced function, so the rest of the prompt command is quiet.
_davinci_preexec() {
  case $BASH_COMMAND in
    _davinci_prompt_command*) return 0 ;;
  esac

  [ "$_DAVINCI_BASH_READY" = 1 ] || return 0
  [ "$_DAVINCI_BASH_COMMAND_STARTED" = 0 ] || return 0

  _davinci_emit '133;B'
  _DAVINCI_BASH_COMMAND_STARTED=1
  _davinci_emit '133;C'
}

# Replace PROMPT_COMMAND with a wrapper so we can capture the command's status
# before any user hook runs. The old value (scalar on 3.2, possibly an array on
# newer bash) is replayed afterwards with $? restored to that same status, so
# the prompt and the user's hooks still see the command's result.
_DAVINCI_BASH_OLD_PROMPT_COMMAND=()
if [ -n "${PROMPT_COMMAND+x}" ] && [ -n "${PROMPT_COMMAND[*]}" ]; then
  _DAVINCI_BASH_OLD_PROMPT_COMMAND=("${PROMPT_COMMAND[@]}")
fi

_davinci_prompt_command() {
  local status=$?
  _davinci_precmd "$status"

  local saved
  for saved in "${_DAVINCI_BASH_OLD_PROMPT_COMMAND[@]}"; do
    [ -n "$saved" ] || continue
    ( exit "$status" )
    eval "$saved"
  done

  ( exit "$status" )
}

PROMPT_COMMAND=_davinci_prompt_command

# Do not replace another DEBUG trap; bash-preexec and similar hooks own that
# signal. Without it we still emit prompt and directory marks, but no
# command-start or exit marks.
if [ -z "$(trap -p DEBUG)" ]; then
  trap '_davinci_preexec' DEBUG
fi
