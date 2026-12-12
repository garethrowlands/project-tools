#!/usr/bin/env zsh
# Link the files in config/ to where the tools read them (carapace's focus
# spec included), write ~/.zshrc from zsh/zshrc where there is none, point
# kitty, btop and micro at the Catppuccin Mocha theme, and register Claude Code's session
# naming hook in each config dir. Safe to run again: anything that is
# already right is left alone, and a real file in the way is moved aside to
# NAME.pre-symlink first (the original is never lost).
#
#   zsh config/install.zsh
#
# Honours $HOME and $XDG_CONFIG_HOME, so it can be tried against a temp home.

ROOT=${0:A:h:h}
CONFIG=${XDG_CONFIG_HOME:-$HOME/.config}

link() {   # link SOURCE TARGET
  local src=$1 dst=$2
  mkdir -p ${dst:h}
  if [[ -L $dst && ${dst:A} == ${src:A} ]]; then
    print "ok       $dst"
    return
  fi
  if [[ -e $dst || -L $dst ]]; then
    mv $dst $dst.pre-symlink && print "moved    $dst -> $dst.pre-symlink"
  fi
  ln -s $src $dst && print "linked   $dst"
}

# kitty reads current-theme.conf and dark-theme.auto.conf, each just an
# include of the theme in the repo.
for f in current-theme.conf dark-theme.auto.conf; do
  dst=$CONFIG/kitty/$f
  want="include $ROOT/kitty/themes/catppuccin-mocha-crust.conf"
  if [[ -f $dst ]] && grep -qxF $want $dst; then
    print "ok       $dst"
    continue
  fi
  mkdir -p ${dst:h}
  [[ -e $dst ]] && mv $dst $dst.pre-symlink && print "moved    $dst -> $dst.pre-symlink"
  printf '# vim:ft=kitty\n## name: Catppuccin Mocha (crust)\n%s\n' $want > $dst && print "wrote    $dst"
done

# kitty's settings: kitty-base.conf shared, macos.conf / linux.conf per OS,
# both included by kitty.conf. kitty.conf is the machine's own file (local
# overrides go at its end), so it is written from the kitty/kitty.conf
# template only where there is none; an existing one is never touched. To
# switch one over, check with kitty/config-diff that the repo's files give the
# same config, back it up, then copy the template over it.
for f in kitty-base.conf macos.conf linux.conf; do
  link $ROOT/kitty/$f $CONFIG/kitty/$f
done
# What kitty-base.conf includes or names: link handling, the shader pipeline,
# the tab bar, and the agent watcher under the name its `watcher` line uses
# (a fresh name each time focus_watcher.py changes, since kitty caches a
# watcher by path).
for f in links.conf open-actions.conf open_local.py hint_menu.py shaders.conf tab_bar.py; do
  link $ROOT/kitty/$f $CONFIG/kitty/$f
done
for f in $ROOT/kitty/shaders/*.(pipeline|slang)(N); do
  link $f $CONFIG/kitty/shaders/${f:t}
done
watcher=$(awk '$1 == "watcher" {print $2}' $ROOT/kitty/kitty-base.conf)
[[ -n $watcher ]] && link $ROOT/kitty/focus_watcher.py $CONFIG/kitty/$watcher
kitty_conf=$CONFIG/kitty/kitty.conf
if [[ ! -e $kitty_conf ]]; then
  cp $ROOT/kitty/kitty.conf $kitty_conf && print "wrote    $kitty_conf"
elif grep -qx 'include kitty-base.conf' $kitty_conf; then
  print "ok       $kitty_conf"
else
  print "skipped  $kitty_conf (it does not include kitty-base.conf; see kitty/config-diff)"
fi

# zsh, the same way: ~/.zshrc is the machine's own file, written from the
# zsh/zshrc template (sourcing this checkout's zshrc-base.zsh) only where there
# is none. To switch one over, check with zsh/zshrc-diff, back it up, then copy
# the template over it and add back the machine's own lines.
zshrc=$HOME/.zshrc
if [[ ! -e $zshrc ]]; then
  sed "s|^source .*/zsh/zshrc-base.zsh\$|source $ROOT/zsh/zshrc-base.zsh|" $ROOT/zsh/zshrc > $zshrc &&
    print "wrote    $zshrc"
elif grep -q '^source .*/zsh/zshrc-base.zsh$' $zshrc; then
  print "ok       $zshrc"
else
  print "skipped  $zshrc (it does not source zshrc-base.zsh; see zsh/zshrc-diff)"
fi

link $ROOT/config/btop/themes/catppuccin_mocha.theme $CONFIG/btop/themes/catppuccin_mocha.theme
link $ROOT/config/mdfried/config.toml $CONFIG/mdfried/config.toml
# yazi: init.lua, yazi.toml, keymap.toml and package.toml (the plugin list;
# `ya pkg install` fetches the plugins into ~/.config/yazi/plugins).
for f in init.lua yazi.toml keymap.toml theme.toml package.toml; do
  link $ROOT/config/yazi/$f $CONFIG/yazi/$f
done
# Our own previewer plugin; the others come from package.toml.
link $ROOT/config/yazi/plugins/puml.yazi $CONFIG/yazi/plugins/puml.yazi
# carapace (the zsh completer) reads specs from its own config dir: under
# $XDG_CONFIG_HOME if set, else Go's user config dir (on macOS
# ~/Library/Application Support). focus.yaml completes zsh/bin/focus.
if [[ -n $XDG_CONFIG_HOME ]]; then
  carapace_dir=$XDG_CONFIG_HOME/carapace
elif [[ $OSTYPE == darwin* ]]; then
  carapace_dir="$HOME/Library/Application Support/carapace"
else
  carapace_dir=$HOME/.config/carapace
fi
link $ROOT/config/carapace/specs/focus.yaml "$carapace_dir/specs/focus.yaml"
link $ROOT/skhd/kitty_console $CONFIG/skhd/kitty_console   # bound in ~/.skhdrc

# btop rewrites its own btop.conf, so it is edited in place, not linked.
btop_conf=$CONFIG/btop/btop.conf
if [[ -f $btop_conf ]]; then
  if grep -qx 'color_theme = "catppuccin_mocha"' $btop_conf; then
    print "ok       $btop_conf"
  else
    sed -i.pre-theme -e 's/^color_theme = .*/color_theme = "catppuccin_mocha"/' $btop_conf &&
      print "edited   $btop_conf (original kept as btop.conf.pre-theme)"
  fi
else
  print "skipped  $btop_conf (btop has not run yet; set color_theme = \"catppuccin_mocha\" in it)"
fi

link $ROOT/config/micro/colorschemes/catppuccin-mocha-transparent.micro $CONFIG/micro/colorschemes/catppuccin-mocha-transparent.micro

# micro rewrites its own settings.json too, so it is also edited in place.
micro_conf=$CONFIG/micro/settings.json
micro_theme=catppuccin-mocha-transparent
if [[ ! -e $micro_conf ]]; then
  jq -n --arg t $micro_theme '{colorscheme: $t}' > $micro_conf && print "wrote    $micro_conf"
elif ! current=$(jq -r .colorscheme $micro_conf 2>/dev/null); then
  print "skipped  $micro_conf (jq cannot read it; set colorscheme to $micro_theme in it)"
elif [[ $current == $micro_theme ]]; then
  print "ok       $micro_conf"
else
  cp $micro_conf $micro_conf.pre-theme &&
    jq --indent 4 --arg t $micro_theme '.colorscheme = $t' $micro_conf.pre-theme > $micro_conf &&
    print "edited   $micro_conf (original kept as settings.json.pre-theme)"
fi

# Claude Code names its sessions through python/claude-session-name/hook.py, a
# UserPromptSubmit hook registered in each config dir's settings.json: ~/.claude
# and every ~/.claude-* that Claude Code has used (holds .claude.json or
# settings.json; the same rule as kitty/focus_watcher.py). The python3 found now
# is written in full, since the PATH Claude runs hooks with may reach an older
# /usr/bin/python3 first. A hook from an old checkout or python is replaced.
# `|| true`: exit 2 from this hook would block the prompt, and python exits 2
# when hook.py has gone (repo moved, a branch without it) — every prompt in
# every session would be refused.
hook_cmd="${commands[python3]} $ROOT/python/claude-session-name/hook.py || true"
for dir in $HOME/.claude(N/) $HOME/.claude-*(N/); do
  [[ -e $dir/.claude.json || -e $dir/settings.json ]] || continue
  settings=$dir/settings.json
  if [[ ! -e $settings ]]; then
    jq -n --indent 2 --arg cmd $hook_cmd \
      '{hooks: {UserPromptSubmit: [{hooks: [{type: "command", command: $cmd, timeout: 5}]}]}}' > $settings &&
      print "wrote    $settings"
  elif ! present=$(jq -r --arg cmd $hook_cmd '
      [(.hooks.UserPromptSubmit // [])[] | .hooks[]? | (.command // "") | select(contains("claude-session-name/hook.py"))]
      | if . == [$cmd] then "yes" else "no" end' $settings 2>/dev/null); then
    print "skipped  $settings (jq cannot read it; add the UserPromptSubmit hook $hook_cmd to it)"
  elif [[ $present == yes ]]; then
    print "ok       $settings"
  else
    cp $settings $settings.pre-hook &&
      jq --indent 2 --arg cmd $hook_cmd '
        .hooks.UserPromptSubmit = (
          [(.hooks.UserPromptSubmit // [])[]
           | select(any(.hooks[]?; (.command // "") | contains("claude-session-name/hook.py")) | not)]
          + [{hooks: [{type: "command", command: $cmd, timeout: 5}]}])' $settings.pre-hook > $settings &&
      print "edited   $settings (original kept as settings.json.pre-hook)"
  fi
done

print "Reload kitty's config (ctrl+shift+f5) to pick up the theme."
