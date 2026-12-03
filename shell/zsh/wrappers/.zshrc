# Temporary ZDOTDIR wrapper: source the user's .zshrc, then add daVinci
# integration. The user's prompt and hooks are already in place, so a failure
# here leaves an ordinary interactive shell.
if [[ -r ${ZDOTDIR:-}/zdotdir.zsh ]]; then
  source "${ZDOTDIR}/zdotdir.zsh"
fi

if (( ${+functions[_davinci_source_startup]} )); then
  _davinci_source_startup zshrc
elif [[ -n ${DAVINCI_ZSH_USER_ZDOTDIR-} && -r ${DAVINCI_ZSH_USER_ZDOTDIR}/.zshrc ]]; then
  source "${DAVINCI_ZSH_USER_ZDOTDIR}/.zshrc"
elif [[ -z ${DAVINCI_ZSH_USER_ZDOTDIR-} && -r ${HOME-}/.zshrc ]]; then
  source "${HOME}/.zshrc"
fi

if [[ -r ${ZDOTDIR:-}/davinci.zsh ]]; then
  source "${ZDOTDIR}/davinci.zsh" || true
fi

if (( ${+functions[_davinci_install]} )); then
  _davinci_install
fi

# An interactive non-login shell reads no more startup files.
if (( ${+functions[_davinci_finish_zdotdir]} )) && [[ ! -o login ]]; then
  _davinci_finish_zdotdir
fi
