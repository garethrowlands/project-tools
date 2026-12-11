# zshrc-base.zsh — the zsh setup shared by every machine, sourced from
# ~/.zshrc (written from the zsh/zshrc template), which adds the machine's own
# lines after it. The per-OS part is in macos.zsh or linux.zsh, sourced from
# here. Each optional tool is checked for first, so a machine that lacks some
# still gets a working shell with no errors. Tested by zsh/zshrc-tests.zsh;
# zsh/zshrc-diff compares a shell started from this with the current ~/.zshrc.

PROJECT_TOOLS=${${(%):-%x}:A:h:h}
ZSHRC_OS=${ZSHRC_OS:-${${OSTYPE/darwin*/macos}/linux*/linux}}

# p10k's instant prompt and ~/.p10k.zsh are sourced from ~/.zshrc itself, not
# here: `p10k configure` looks for them only there, and adds them again if missing.

# 1Password CLI shell plugins (e.g. glab)
[[ -f ~/.config/op/plugins.sh ]] && source ~/.config/op/plugins.sh

# ── oh-my-zsh ────────────────────────────────────────────────────────────────
export ZSH="$HOME/.oh-my-zsh"
if [[ -r $ZSH/oh-my-zsh.sh ]]; then
  : ${ZSH_CUSTOM:=$ZSH/custom}
  if [[ -d $ZSH_CUSTOM/themes/powerlevel10k ]]; then
    ZSH_THEME="powerlevel10k/powerlevel10k"
  else
    ZSH_THEME="robbyrussell"
  fi
  COMPLETION_WAITING_DOTS="true"
  HIST_STAMPS="dd.mm.yyyy"
  DISABLE_AUTO_TITLE="true"

  # PLUGIN or PLUGIN:COMMAND. A plugin is loaded only if it is installed (in
  # $ZSH/plugins or $ZSH_CUSTOM/plugins) and its COMMAND, if named, is on PATH:
  # those plugins print an error at every start without it.
  plugins=()
  for _p in git:git vscode node python terraform aws 1password:op \
            autojump:autojump nvm cabal gcloud rust zoxide:zoxide fzf:fzf \
            fzf-tab zsh-autosuggestions zsh-syntax-highlighting; do
    [[ -d $ZSH_CUSTOM/plugins/${_p%%:*} || -d $ZSH/plugins/${_p%%:*} ]] || continue
    [[ $_p != *:* ]] || (( $+commands[${_p#*:}] )) || continue
    plugins+=(${_p%%:*})
  done
  unset _p
  zstyle ':omz:plugins:nvm' autoload yes
  fpath=(~/.zfunc $fpath)
  source $ZSH/oh-my-zsh.sh
else
  # What oh-my-zsh would have done for us.
  HISTFILE=${HISTFILE:-$HOME/.zsh_history}
  fpath=(~/.zfunc(N) $fpath)
  autoload -Uz compinit && compinit
fi

# After fzf-tab: scroll kitty back down when the completion menu closes. Only
# with fzf-tab loaded, since it binds Tab to fzf-tab's widget.
(( ${+widgets[fzf-tab-complete]} )) && source $PROJECT_TOOLS/zsh/functions/fzf-tab-unscroll.zsh

# After oh-my-zsh, which sets smaller defaults. HISTSIZE exceeds SAVEHIST so
# that histexpiredupsfirst has room to drop duplicates first.
HISTSIZE=120000
SAVEHIST=100000

# Ctrl-R searches Atuin (replacing fzf's widget); Up arrow stays zsh's.
(( $+commands[atuin] )) && eval "$(atuin init zsh --disable-up-arrow)"

export _ZO_FZF_OPTS="
  --height=70%
  --layout=reverse
  --border=rounded
  --info=inline
  --exact
  --no-sort
  --cycle
  --no-wrap
  --keep-right
  --tabstop=1
  --exit-0
  --bind=ctrl-p:toggle-preview
  --bind=ctrl-w:toggle-wrap
  --bind=tab:down,btab:up
  --preview='eza -la --color=always {2..}'
  --preview-window=down:30%:hidden:wrap
"
(( $+commands[zoxide] )) && eval "$(zoxide init zsh)"

# kitty titles windows itself (set_kitty_title, below), so oh-my-zsh mustn't.
autoload -Uz add-zsh-hook
add-zsh-hook -d precmd omz_termsupport_precmd
add-zsh-hook -d precmd omz_termsupport_cwd
add-zsh-hook -d preexec omz_termsupport_preexec

alias fd="fd --hyperlink"

# ── Completion ───────────────────────────────────────────────────────────────
zstyle ':completion:*' menu no
zstyle ':completion:*:descriptions' format '[%d]'
zstyle ':completion:*' list-colors ${(s.:.)LS_COLORS}
zstyle ':completion:*:git-checkout:*' sort false

# Fuzzy, case-insensitive completion
zstyle ':completion:*' matcher-list \
  'm:{a-zA-Z}={A-Za-z}'

# fzf-tab appearance
zstyle ':fzf-tab:*' fzf-flags \
  --height=60% \
  --layout=reverse \
  --border=rounded \
  --info=inline \
  --cycle \
  --pointer='▸' \
  --marker='✓' \
  --preview-window=right:55%:wrap

zstyle ':fzf-tab:*' fzf-pad 4

# carapace lists entries without their directory part, so seeding the query
# with the typed word ("docs/") would filter out every candidate.
zstyle ':fzf-tab:*' query-string prefix
zstyle ':fzf-tab:*' fzf-min-height 15
zstyle ':fzf-tab:*' switch-group '<' '>'
zstyle ':fzf-tab:*' fzf-bindings \
  'ctrl-j:down' \
  'ctrl-k:up' \
  'ctrl-/:toggle-preview'

zstyle ':fzf-tab:complete:cd:*' fzf-preview \
  'eza -a --color=always --icons --tree --level=2 "$realpath"'

# $realpath is only set for completions that go through _files; carapace
# (ls, cat, eza, ...) uses compadd directly, so fall back to the word itself,
# minus the trailing space carapace appends to each value.
zstyle ':fzf-tab:complete:*:*' fzf-preview '
  local p=${realpath:-$word}
  p=${p% }
  if [[ -d "$p" ]]; then
    eza -a --icons --color=always "$p"
  elif [[ -f "$p" ]]; then
    bat --color=always --style=numbers \
        --line-range=:200 -- "$p"
  fi'

# Branch history
zstyle ':fzf-tab:complete:git-checkout:*' fzf-preview \
  'git log --color=always --oneline --graph -20 "$word" --'

zstyle ':fzf-tab:complete:git-switch:*' fzf-preview \
  'git log --color=always --oneline --graph -20 "$word" --'

# Commit details
zstyle ':fzf-tab:complete:git-show:*' fzf-preview \
  'git show --color=always "$word" --'

# File changes
zstyle ':fzf-tab:complete:git-add:*' fzf-preview \
  'git diff --color=always -- "$word"'

export FZF_DEFAULT_OPTS="
  --color=bg+:#313244,bg:#1e1e2e,spinner:#f5e0dc
  --color=hl:#f38ba8,fg:#cdd6f4,header:#f38ba8
  --color=info:#cba6f7,pointer:#f5e0dc
  --color=marker:#b4befe,fg+:#cdd6f4,prompt:#cba6f7
  --color=hl+:#f38ba8,selected-bg:#45475a
"

zstyle ':fzf-tab:*' use-fzf-default-opts yes

[[ -f ~/.ghcup/env ]] && source ~/.ghcup/env   # ghcup-env

autoload bashcompinit && bashcompinit

# ── This OS: Homebrew paths, az completion, ... ──────────────────────────────
[[ -r $PROJECT_TOOLS/zsh/$ZSHRC_OS.zsh ]] && source $PROJECT_TOOLS/zsh/$ZSHRC_OS.zsh

(( $+commands[carapace] )) && source <(carapace _carapace zsh)

if test -n "$KITTY_INSTALLATION_DIR"; then
  export KITTY_SHELL_INTEGRATION="enabled"
  autoload -Uz -- "$KITTY_INSTALLATION_DIR"/shell-integration/zsh/kitty-integration
  kitty-integration
  unfunction kitty-integration
fi

# bun completions
[[ -s ~/.bun/_bun ]] && source ~/.bun/_bun

# bun
export BUN_INSTALL="$HOME/.bun"
export PATH="$BUN_INSTALL/bin:$PATH"

(( $+commands[moor] )) && export PAGER=moor

unalias br 2>/dev/null  # br installer - remove conflicting alias

# ── project-tools ────────────────────────────────────────────────────────────
source $PROJECT_TOOLS/zsh/functions/project.zsh

set_kitty_title() {
  # Runs before every prompt; only does the work when the directory changed.
  # Skip where remote control isn't set up (the quick-access terminal has no
  # listen_on socket): kitty @ would just print "remote control is disabled".
  [[ -n ${KITTY_LISTEN_ON-} ]] || return
  [[ $PWD == ${_kitty_title_pwd-} ]] && return
  typeset -g _kitty_title_pwd=$PWD
  local title git_root
  git_root=$(git rev-parse --show-toplevel 2>/dev/null)
  if [[ -n "$git_root" ]]; then
    title=$(_project_rel_label "$git_root")
  else
    title="${PWD##*/}"
  fi
  kitty @ set-window-title --match "id:$KITTY_WINDOW_ID" "$title"
}

# Functions, not aliases: carapace expands aliases and its eza spec rejects
# --hyperlink=auto, which silently kills TAB completion.
unalias ls ll tree 2>/dev/null
ls()   { command eza --icons auto --hyperlink=auto "$@"; }
ll()   { command eza -la --git --icons auto --hyperlink=auto "$@"; }
tree() { command eza -T --icons auto --hyperlink=auto "$@"; }

add-zsh-hook precmd set_kitty_title

alias rg="rg --hyperlink-format=kitty"

source $PROJECT_TOOLS/zsh/functions/sw.zsh

(( $+functions[nvm] )) && nvm use default --silent

(( $+commands[zoxide] )) && zoxide add "$PWD" >/dev/null 2>&1

export PATH="$HOME/go/bin:$PATH"

(( $+commands[direnv] )) && eval "$(direnv hook zsh)"

# yazi, and cd to where it was left on quitting.
function y() {
  local tmp cwd; tmp="$(mktemp -t "yazi-cwd.XXXXXX")"
  command yazi "$@" --cwd-file="$tmp"
  IFS= read -r -d '' cwd < "$tmp"
  [ "$cwd" != "$PWD" ] && [ -d "$cwd" ] && builtin cd -- "$cwd" || builtin true
  command rm -f -- "$tmp"
}

export EDITOR=micro
export VISUAL=micro

# kitty: clicking a directory hyperlink (e.g. from eza --hyperlink) cds here
source $PROJECT_TOOLS/kitty/kitty-cd-link.zsh
