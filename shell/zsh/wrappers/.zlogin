# Temporary ZDOTDIR wrapper: source the user's .zlogin, then make sure the
# integration hooks survive a .zlogin that resets precmd or preexec.
if [[ -r ${ZDOTDIR:-}/zdotdir.zsh ]]; then
  source "${ZDOTDIR}/zdotdir.zsh"
fi

if (( ${+functions[_davinci_source_startup]} )); then
  _davinci_source_startup zlogin
elif [[ -n ${DAVINCI_ZSH_USER_ZDOTDIR-} && -r ${DAVINCI_ZSH_USER_ZDOTDIR}/.zlogin ]]; then
  source "${DAVINCI_ZSH_USER_ZDOTDIR}/.zlogin"
elif [[ -z ${DAVINCI_ZSH_USER_ZDOTDIR-} && -r ${HOME-}/.zlogin ]]; then
  source "${HOME}/.zlogin"
fi

if (( ${+functions[_davinci_install]} )); then
  _davinci_install
fi

if (( ${+functions[_davinci_finish_zdotdir]} )); then
  _davinci_finish_zdotdir
fi
