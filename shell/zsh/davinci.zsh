# daVinci zsh integration.
#
# Sourced after the user's .zshrc from a temporary ZDOTDIR. It adds semantic
# prompt marks and reports the working directory without replacing the user's
# PROMPT, RPROMPT or prompt hooks. Existing precmd, preexec and zle hooks keep
# running because everything is appended with add-zsh-hook and
# add-zle-hook-widget.

# A user rc may reset PATH completely. Keep the bundle's CLI directory on PATH
# so `davinci` still resolves in the pane. The directory is only appended when
# absent, so a copy the person put earlier on PATH still wins.
if [[ -n ${DAVINCI_CLI-} ]]; then
  _davinci_cli_dir=${DAVINCI_CLI:h}
  if [[ -d $_davinci_cli_dir && ":${PATH-}:" != *":${_davinci_cli_dir}:"* ]]; then
    PATH="${PATH:+${PATH}:}${_davinci_cli_dir}"
    export PATH
  fi
  unset _davinci_cli_dir
fi

[[ -o interactive ]] || return 0

_DAVINCI_SHELL_INTEGRATION=zsh
export _DAVINCI_SHELL_INTEGRATION

typeset -g _DAVINCI_ZSH_COMMAND_STARTED=0
typeset -g _DAVINCI_ZSH_LINE_OPEN=0

_davinci_emit() {
  builtin printf '\033]%s\033\\' "$1"
}

_davinci_osc7_payload() {
  emulate -L zsh
  local LC_ALL=C
  local dir=${PWD-}
  local out=
  local hex
  local i c

  for (( i = 1; i <= ${#dir}; i++ )); do
    c=$dir[i]
    case $c in
      [A-Za-z0-9._~/-]) out+=$c ;;
      *)
        builtin printf -v hex '%%%02X' $(( #c ))
        out+=$hex
        ;;
    esac
  done

  builtin printf '7;file://%s%s' "${HOST:-localhost}" "$out"
}

_davinci_emit_osc7() {
  local payload
  payload=$(_davinci_osc7_payload) || return 0
  _davinci_emit "$payload"
}

_davinci_precmd() {
  local exit_status=$?

  if (( _DAVINCI_ZSH_COMMAND_STARTED )); then
    _davinci_emit "133;D;${exit_status}"
    _DAVINCI_ZSH_COMMAND_STARTED=0
  fi
  _DAVINCI_ZSH_LINE_OPEN=0

  _davinci_emit '133;A'
  _davinci_emit_osc7
}

_davinci_preexec() {
  # Without a zle line hook, still open the command region before output.
  if (( ! _DAVINCI_ZSH_LINE_OPEN )); then
    _davinci_emit '133;B'
  fi
  _DAVINCI_ZSH_LINE_OPEN=0
  _DAVINCI_ZSH_COMMAND_STARTED=1
  _davinci_emit '133;C'
}

_davinci_line_init() {
  if (( ! _DAVINCI_ZSH_LINE_OPEN )); then
    _DAVINCI_ZSH_LINE_OPEN=1
    _davinci_emit '133;B'
  fi
}

_davinci_install() {
  emulate -L zsh

  autoload -Uz add-zsh-hook 2>/dev/null || return 0
  add-zsh-hook precmd _davinci_precmd
  add-zsh-hook preexec _davinci_preexec

  if [[ -o zle ]]; then
    autoload -Uz add-zle-hook-widget 2>/dev/null || return 0
    add-zle-hook-widget line-init _davinci_line_init
  fi
}

_davinci_install
