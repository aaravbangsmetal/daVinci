# Temporary ZDOTDIR wrapper: source the user's .zshenv, then keep the
# temporary directory for zsh's later startup files.
if [[ -r ${ZDOTDIR:-}/zdotdir.zsh ]]; then
  source "${ZDOTDIR}/zdotdir.zsh"
fi

if (( ${+functions[_davinci_enter_startup]} )); then
  _davinci_enter_startup zshenv
  if [[ -n ${_davinci_startup_file-} ]]; then
    source "$_davinci_startup_file"
  fi
  _davinci_leave_startup
elif [[ -n ${DAVINCI_ZSH_USER_ZDOTDIR-} && -r ${DAVINCI_ZSH_USER_ZDOTDIR}/.zshenv ]]; then
  source "${DAVINCI_ZSH_USER_ZDOTDIR}/.zshenv"
elif [[ -z ${DAVINCI_ZSH_USER_ZDOTDIR-} && -r ${HOME-}/.zshenv ]]; then
  source "${HOME}/.zshenv"
fi

# A non-interactive, non-login shell reads no more startup files.
if (( ${+functions[_davinci_finish_zdotdir]} )) &&
   [[ ! -o login && ! -o interactive ]]; then
  _davinci_finish_zdotdir
fi
