# Temporary ZDOTDIR wrapper: source the user's .zprofile.
if [[ -r ${ZDOTDIR:-}/zdotdir.zsh ]]; then
  source "${ZDOTDIR}/zdotdir.zsh"
fi

if (( ${+functions[_davinci_enter_startup]} )); then
  _davinci_enter_startup zprofile
  if [[ -n ${_davinci_startup_file-} ]]; then
    source "$_davinci_startup_file"
  fi
  _davinci_leave_startup
elif [[ -n ${DAVINCI_ZSH_USER_ZDOTDIR-} && -r ${DAVINCI_ZSH_USER_ZDOTDIR}/.zprofile ]]; then
  source "${DAVINCI_ZSH_USER_ZDOTDIR}/.zprofile"
elif [[ -z ${DAVINCI_ZSH_USER_ZDOTDIR-} && -r ${HOME-}/.zprofile ]]; then
  source "${HOME}/.zprofile"
fi

# A non-interactive login shell reads the user's .zlogin directly after this.
if (( ${+functions[_davinci_finish_zdotdir]} )) && [[ ! -o interactive ]]; then
  _davinci_finish_zdotdir
fi
