#!/usr/bin/env bash
# Installs the command-line tools used with this repo on Ubuntu (e.g. WSL).
# Safe to run again.
set -euo pipefail

sudo apt update
sudo apt install -y \
  zsh zoxide bat fzf ripgrep fd-find jq eza btop micro glow gh tmux \
  git-delta presenterm kitty-terminfo atuin direnv

# Ubuntu installs bat and fd as batcat and fdfind.
mkdir -p "$HOME/.local/bin"
ln -sf /usr/bin/batcat "$HOME/.local/bin/bat"
ln -sf /usr/bin/fdfind "$HOME/.local/bin/fd"

# uv isn't packaged for Ubuntu; its installer puts it in ~/.local/bin.
command -v uv >/dev/null || curl -LsSf https://astral.sh/uv/install.sh | sh

# carapace and yazi aren't packaged for Ubuntu; each project's GitHub release
# has a .deb (fetched with gh, so it needs `gh auth login` first).
install_release_deb() {   # install_release_deb COMMAND REPO ASSET_PATTERN
  command -v "$1" >/dev/null && return
  local tmp; tmp=$(mktemp -d)
  gh release download -R "$2" -p "$3" -D "$tmp"
  sudo apt install -y "$tmp"/*.deb
  rm -rf "$tmp"
}
install_release_deb carapace carapace-sh/carapace-bin 'carapace-bin_*_linux_amd64.deb'
install_release_deb yazi sxyazi/yazi 'yazi-x86_64-unknown-linux-gnu.deb'

# oh-my-zsh, with the theme and plugins zsh/zshrc-base.zsh loads. --keep-zshrc:
# ~/.zshrc comes from the zsh/zshrc template (config/install.zsh), not from
# oh-my-zsh's own.
ZSH_DIR="$HOME/.oh-my-zsh"
[ -d "$ZSH_DIR" ] ||
  sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended --keep-zshrc
custom="$ZSH_DIR/custom"
clone() {   # clone REPO DIR
  [ -d "$2" ] || git clone --depth 1 "https://github.com/$1.git" "$2"
}
clone romkatv/powerlevel10k "$custom/themes/powerlevel10k"
clone Aloxaf/fzf-tab "$custom/plugins/fzf-tab"
clone zsh-users/zsh-autosuggestions "$custom/plugins/zsh-autosuggestions"
clone zsh-users/zsh-syntax-highlighting "$custom/plugins/zsh-syntax-highlighting"
