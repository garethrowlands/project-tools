# macos.zsh — the Mac's part of the zsh setup, sourced by zshrc-base.zsh
# (after oh-my-zsh and the completion settings, before carapace). Work-only
# settings stay in the machine's own ~/.zshrc, not here.

[[ -f /opt/homebrew/etc/profile.d/autojump.sh ]] && source /opt/homebrew/etc/profile.d/autojump.sh

PATH="/opt/homebrew/opt/coreutils/libexec/gnubin:$PATH"

# pnpm
export PNPM_HOME="$HOME/Library/pnpm"
case ":$PATH:" in
  *":$PNPM_HOME:"*) ;;
  *) export PATH="$PNPM_HOME:$PATH" ;;
esac
# pnpm end

# Azure CLI completion (bash-style; zshrc-base.zsh has run bashcompinit).
(( $+commands[brew] )) && [[ -r $(brew --prefix)/etc/bash_completion.d/az ]] &&
  source $(brew --prefix)/etc/bash_completion.d/az

export PATH="/opt/homebrew/opt/openjdk@21/bin:$PATH"

export OBJC_DISABLE_INITIALIZE_FORK_SAFETY=YES

alias o=obsidian

# Added by LM Studio CLI tool (lms)
export PATH="$PATH:$HOME/.lmstudio/bin"

# Use the 1Password SSH agent for ssh-add and other tools
export SSH_AUTH_SOCK="$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
