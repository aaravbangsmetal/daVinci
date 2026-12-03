# Startup helpers for the temporary ZDOTDIR launch.
#
# The launcher points ZDOTDIR at a temporary directory holding our wrappers.
# Each wrapper calls _davinci_source_startup for the matching user file, so the
# user's files run in zsh's normal order with their original ZDOTDIR visible.
# The temporary directory is removed once zsh has read its last startup file.

# zsh derives a default HISTFILE from ZDOTDIR after .zshenv runs. Record whether
# this shell is about to get that default, so finish can point it at the user's
# directory before the temporary one is removed with the history inside it.
if (( ! ${+_DAVINCI_ZSH_HISTFILE_CAPTURED} )); then
  _DAVINCI_ZSH_HISTFILE_CAPTURED=1
  if [[ ${+HISTFILE} -eq 0 && -n ${ZDOTDIR-} ]]; then
    _DAVINCI_ZSH_AUTO_HISTFILE=1
  else
    _DAVINCI_ZSH_AUTO_HISTFILE=0
  fi
fi

_davinci_source_startup() {
  emulate -L zsh
  local startup=${1-}
  local wrapper_dir=${ZDOTDIR-}
  local user_dir
  local had_user=0

  if (( ${+DAVINCI_ZSH_USER_ZDOTDIR} )); then
    user_dir=${DAVINCI_ZSH_USER_ZDOTDIR}
    had_user=1
  else
    user_dir=${HOME-}
  fi

  if (( had_user )); then
    ZDOTDIR=$user_dir
  else
    unset ZDOTDIR
  fi

  local user_file="${user_dir}/.${startup}"
  if [[ -n $user_dir && -r $user_file ]]; then
    source "$user_file"
  fi

  # A user file may move ZDOTDIR. Later startup files must then come from the
  # new directory, just as they would without integration.
  if (( ${+ZDOTDIR} )); then
    DAVINCI_ZSH_USER_ZDOTDIR=$ZDOTDIR
    export DAVINCI_ZSH_USER_ZDOTDIR
  else
    unset DAVINCI_ZSH_USER_ZDOTDIR
  fi

  ZDOTDIR=$wrapper_dir
  export ZDOTDIR
}

_davinci_cleanup_zdotdir() {
  emulate -L zsh

  local tmp=${DAVINCI_ZSH_TMPDIR-}
  local owner=${DAVINCI_ZSH_TMPDIR_OWNER-}
  if [[ -n $tmp && $tmp == ${TMPDIR:-/tmp}/davinci-zsh.* ]] &&
     [[ -z $owner || $owner == $$ ]]; then
    command rm -rf -- "$tmp" 2>/dev/null || true
  fi
}

_davinci_install_cleanup() {
  emulate -L zsh

  local hook=_davinci_cleanup_zdotdir
  if (( ${zshexit_functions[(I)$hook]:-0} )); then
    return 0
  fi
  if autoload -Uz add-zsh-hook 2>/dev/null; then
    add-zsh-hook zshexit $hook
  else
    typeset -ga zshexit_functions
    zshexit_functions+=($hook)
  fi
}

_davinci_finish_zdotdir() {
  emulate -L zsh

  # If zsh took its default HISTFILE from the temporary ZDOTDIR, move it back
  # so the user's history is read and saved after the temporary directory is
  # removed. An explicit HISTFILE the user set is left alone.
  local tmp=${DAVINCI_ZSH_TMPDIR-}
  if (( ${_DAVINCI_ZSH_AUTO_HISTFILE:-0} )) &&
     [[ -n $tmp && ${HISTFILE-} == "$tmp/.zsh_history" ]]; then
    local user_dir=${DAVINCI_ZSH_USER_ZDOTDIR-}
    [[ -n $user_dir ]] || user_dir=${HOME-}
    if [[ -n $user_dir ]]; then
      HISTFILE="$user_dir/.zsh_history"
    fi
  fi

  if (( ${+DAVINCI_ZSH_USER_ZDOTDIR} )); then
    ZDOTDIR=$DAVINCI_ZSH_USER_ZDOTDIR
    export ZDOTDIR
  else
    unset ZDOTDIR
  fi

  # zsh keeps session history under ZDOTDIR, so the temporary directory stays
  # until the shell exits rather than disappearing during startup.
  _davinci_install_cleanup
}

# Install cleanup as soon as .zshenv runs, so a user file that exits or fails
# during startup still removes the temporary directory.
_davinci_install_cleanup
