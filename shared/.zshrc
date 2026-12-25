# Shared between Arch (linux/) and macOS (mac/). OS-specific bits are in the
# case block below; everything else is the same on both machines.

# Enable Powerlevel10k instant prompt. Should stay close to the top of ~/.zshrc.
# Initialization code that may require console input (password prompts, [y/n]
# confirmations, etc.) must go above this block; everything else may go below.
if [[ -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
  source "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh"
fi

# ---- Oh My Zsh ----
export ZSH="$HOME/.oh-my-zsh"
ZSH_THEME="robbyrussell"
plugins=(git)
source $ZSH/oh-my-zsh.sh

# ---- per-OS setup ----
case "$OSTYPE" in
  darwin*)
    # Homebrew (also set in ~/.zprofile for login shells)
    [[ -x /opt/homebrew/bin/brew ]] && eval "$(/opt/homebrew/bin/brew shellenv zsh)"
    P10K_THEME="/opt/homebrew/share/powerlevel10k/powerlevel10k.zsh-theme"
    export PNPM_HOME="$HOME/Library/pnpm"
    # spicetify, LM Studio
    export PATH="$PATH:$HOME/.spicetify:$HOME/.lmstudio/bin"
    ;;
  linux*)
    P10K_THEME="/usr/share/zsh-theme-powerlevel10k/powerlevel10k.zsh-theme"
    export PNPM_HOME="$HOME/.local/share/pnpm"
    alias pacman="sudo pacman"
    #spicetify
    export PATH=$PATH:$HOME/.spicetify
    ;;
esac

[[ -r "$P10K_THEME" ]] && source "$P10K_THEME"

alias n="nvim"

#vim mode
bindkey -v
# let some of the emacs feature stay. ;p
bindkey -M viins '^R' history-incremental-search-backward
bindkey -M vicmd '^R' history-incremental-search-backward
bindkey -M viins '^A' beginning-of-line
bindkey -M viins '^E' end-of-line
# To customize prompt, run `p10k configure` or edit ~/.p10k.zsh.
[[ ! -f ~/.p10k.zsh ]] || source ~/.p10k.zsh

# pnpm
case ":$PATH:" in
  *":$PNPM_HOME:"*) ;;
  *) export PATH="$PNPM_HOME:$PATH" ;;
esac
# pnpm end

#zoxide for quick navigation
export PATH="$HOME/.local/bin:$PATH"
if command -v zoxide >/dev/null; then
  eval "$(zoxide init --cmd cd zsh)"
  alias z="__zoxide_z"
fi
export PATH="$HOME/.npm-global/bin:$PATH"
alias gpp="g++ -Wall -pedantic-errors -Werror -ggdb -std=c++23"

#rust
export PATH=$PATH:$HOME/.cargo/bin

#pyenv for dynamic python versioning
export PYENV_ROOT="$HOME/.pyenv"
export PATH="$PYENV_ROOT/bin:$PATH"
command -v pyenv >/dev/null && eval "$(pyenv init --path)"
