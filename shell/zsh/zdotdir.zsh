# Startup helpers for the temporary ZDOTDIR launch.
#
# The launcher points ZDOTDIR at a temporary directory holding our wrappers.
# Each wrapper sources the matching user file between _davinci_enter_startup
# and _davinci_leave_startup, so the user's files run in zsh's normal order,
# with their own options and their original ZDOTDIR visible.
# The temporary directory is removed once zsh has read its last startup file.

# zsh derives a default HISTFILE from ZDOTDIR after .zshenv runs. Record whether
# this shell is about to get that default, so finish can point it at the user's
# directory before the temporary one is removed with the history inside it.
if (( ! ${+_DAVINCI_ZSH_HISTFILE_CAPTURED} )); then
  _DAVINCI_ZSH_HISTFILE_CAPTURED=1
  # The wrapper directory: the launcher's temporary one, or the app bundle's
  # when the daemon points ZDOTDIR at it directly.
  _DAVINCI_ZSH_WRAPPER_ROOT=${ZDOTDIR-}
  if [[ ${+HISTFILE} -eq 0 && -n ${ZDOTDIR-} ]]; then
    _DAVINCI_ZSH_AUTO_HISTFILE=1
  else
    _DAVINCI_ZSH_AUTO_HISTFILE=0
  fi
fi

# The wrappers source each user file themselves, at the top level. Sourcing it
# from inside a function would run it under this function's emulation and
# LOCAL_OPTIONS, so every setopt in the user's file would be undone on return
# and a plain typeset or local there would vanish with the function. These two
# helpers only switch ZDOTDIR around that source.
_davinci_enter_startup() {
  emulate -L zsh
  local startup=${1-}
  local user_dir

  typeset -g _davinci_wrapper_dir=${ZDOTDIR-}
  if (( ${+DAVINCI_ZSH_USER_ZDOTDIR} )); then
    user_dir=${DAVINCI_ZSH_USER_ZDOTDIR}
    ZDOTDIR=$user_dir
  else
    user_dir=${HOME-}
    unset ZDOTDIR
  fi

  typeset -g _davinci_startup_file=
  if [[ -n $user_dir && -r ${user_dir}/.${startup} ]]; then
    _davinci_startup_file=${user_dir}/.${startup}
  fi
}

_davinci_leave_startup() {
  emulate -L zsh

  # A user file may move ZDOTDIR. Later startup files must then come from the
  # new directory, just as they would without integration.
  if (( ${+ZDOTDIR} )); then
    DAVINCI_ZSH_USER_ZDOTDIR=$ZDOTDIR
    export DAVINCI_ZSH_USER_ZDOTDIR
  else
    unset DAVINCI_ZSH_USER_ZDOTDIR
  fi

  ZDOTDIR=${_davinci_wrapper_dir-}
  export ZDOTDIR
  unset _davinci_startup_file _davinci_wrapper_dir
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

  # If HISTFILE was derived from the wrapper ZDOTDIR (zsh's default, or
  # /etc/zshrc's ${ZDOTDIR:-$HOME}), move it back so the user's history is read
  # and saved in their own directory, never in a temporary directory or the app
  # bundle. An explicit HISTFILE the user set is left alone.
  local root=${_DAVINCI_ZSH_WRAPPER_ROOT-}
  if (( ${_DAVINCI_ZSH_AUTO_HISTFILE:-0} )) &&
     [[ -n $root && ${HISTFILE-} == "$root/.zsh_history" ]]; then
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
