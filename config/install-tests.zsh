#!/usr/bin/env zsh
# Tests for config/install.zsh, run against a temp $HOME (the real one is
# never touched).
#
#   zsh config/install-tests.zsh
#
# Exits 1 if any test fails.

ROOT=${0:A:h:h}
T=$(mktemp -d)
trap 'rm -rf $T' EXIT
fail=0

ok()  { print -r "PASS $1" }
bad() { print -r "FAIL $1"; fail=1 }
is()  { [[ $2 == "$3" ]] && ok $1 || bad "$1: got ${(q+)2}, want ${(q+)3}" }

H=$T/home
C=$H/.config
mkdir -p $C/kitty $C/btop/themes $C/mdfried $C/skhd $C/micro
print -r -- '{"colorscheme": "default", "softwrap": true}' > $C/micro/settings.json
print -r -- 'old toggle' > $C/skhd/kitty_console
print -r -- 'foreground #cccccc' > $C/kitty/current-theme.conf
print -r -- 'font_family = "mine"' > $C/mdfried/config.toml
print -r -- $'#? btop\ncolor_theme = "Default"\ntheme_background = true' > $C/btop/btop.conf

# Claude Code config dirs: ~/.claude with settings of its own, ~/.claude-k used
# (it has .claude.json) but with no settings.json yet, and a backup that isn't one.
mkdir -p $H/.claude $H/.claude-k $H/.claude-backup
print -r -- '{"model": "sonnet", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}' > $H/.claude/settings.json
print -r -- '{}' > $H/.claude-k/.claude.json

HOME=$H XDG_CONFIG_HOME= zsh $ROOT/config/install.zsh > $T/out1 2>&1

want="include $ROOT/kitty/themes/catppuccin-mocha-crust.conf"
is 'kitty current-theme.conf includes the repo theme' "$(grep -x "include.*" $C/kitty/current-theme.conf)" $want
is 'kitty dark-theme.auto.conf is created' "$(grep -x "include.*" $C/kitty/dark-theme.auto.conf)" $want
is 'the old kitty theme is kept' "$(<$C/kitty/current-theme.conf.pre-symlink)" 'foreground #cccccc'
for f in kitty-base.conf macos.conf linux.conf; do
  is "kitty $f is a link into the repo" "$(readlink $C/kitty/$f)" $ROOT/kitty/$f
done
for f in links.conf open-actions.conf open_local.py hint_menu.py shaders.conf tab_bar.py shaders/gentle.pipeline shaders/bell-ring.slang; do
  is "kitty $f is a link into the repo" "$(readlink $C/kitty/$f)" $ROOT/kitty/$f
done
watcher=$(awk '$1 == "watcher" {print $2}' $ROOT/kitty/kitty-base.conf)
is "the watcher kitty-base.conf names ($watcher) is focus_watcher.py" "$(readlink $C/kitty/$watcher)" $ROOT/kitty/focus_watcher.py
is 'a missing kitty.conf is written from the template' "$(cmp -s $C/kitty/kitty.conf $ROOT/kitty/kitty.conf && echo same)" same
# An existing kitty.conf is never touched, whether or not it uses the shared files.
H2=$T/home2; mkdir -p $H2/.config/kitty
print -r -- 'font_size 9' > $H2/.config/kitty/kitty.conf
HOME=$H2 XDG_CONFIG_HOME= zsh $ROOT/config/install.zsh > $T/out-kitty 2>&1
is 'an existing kitty.conf is left alone' "$(<$H2/.config/kitty/kitty.conf)" 'font_size 9'
is 'an existing kitty.conf without the include is reported' "$(grep -c '^skipped.*kitty.conf' $T/out-kitty)" 1
print -r -- $'include kitty-base.conf\ninclude ${KITTY_OS}.conf\nfont_size 9' > $H2/.config/kitty/kitty.conf
HOME=$H2 XDG_CONFIG_HOME= zsh $ROOT/config/install.zsh > $T/out-kitty2 2>&1
is 'a kitty.conf with the include is ok' "$(grep -c '^ok.*kitty/kitty.conf' $T/out-kitty2)" 1
is 'a kitty.conf with the include keeps its own lines' "$(tail -1 $H2/.config/kitty/kitty.conf)" 'font_size 9'
want="source $ROOT/zsh/zshrc-base.zsh"
is 'a missing ~/.zshrc is written from the template, for this checkout' "$(grep -x 'source .*' $H/.zshrc)" $want
is '~/.zshrc keeps the rest of the template' "$(grep -vx 'source .*' $H/.zshrc)" "$(grep -vx 'source .*' $ROOT/zsh/zshrc)"
# An existing ~/.zshrc is never touched, whether or not it uses the shared files.
print -r -- 'alias mine=true' > $H2/.zshrc
HOME=$H2 XDG_CONFIG_HOME= zsh $ROOT/config/install.zsh > $T/out-zshrc 2>&1
is 'an existing ~/.zshrc is left alone' "$(<$H2/.zshrc)" 'alias mine=true'
is 'an existing ~/.zshrc without zshrc-base.zsh is reported' "$(grep -c '^skipped.*\.zshrc' $T/out-zshrc)" 1
print -r -- $'source ~/elsewhere/zsh/zshrc-base.zsh\nalias mine=true' > $H2/.zshrc
HOME=$H2 XDG_CONFIG_HOME= zsh $ROOT/config/install.zsh > $T/out-zshrc2 2>&1
is 'a ~/.zshrc that sources zshrc-base.zsh is ok' "$(grep -c '^ok.*\.zshrc' $T/out-zshrc2)" 1
is 'a ~/.zshrc that sources zshrc-base.zsh keeps its own lines' "$(tail -1 $H2/.zshrc)" 'alias mine=true'
is 'btop theme is a link into the repo' "$(readlink $C/btop/themes/catppuccin_mocha.theme)" $ROOT/config/btop/themes/catppuccin_mocha.theme
is 'mdfried config is a link into the repo' "$(readlink $C/mdfried/config.toml)" $ROOT/config/mdfried/config.toml
is 'the old mdfried config is kept' "$(<$C/mdfried/config.toml.pre-symlink)" 'font_family = "mine"'
for f in init.lua yazi.toml keymap.toml theme.toml package.toml; do
  is "yazi $f is a link into the repo" "$(readlink $C/yazi/$f)" $ROOT/config/yazi/$f
done
is 'yazi puml plugin is a link into the repo' "$(readlink $C/yazi/plugins/puml.yazi)" $ROOT/config/yazi/plugins/puml.yazi
# carapace reads specs from its config dir: $XDG_CONFIG_HOME/carapace if set,
# else ~/Library/Application Support/carapace on macOS, ~/.config/carapace elsewhere
[[ $OSTYPE == darwin* ]] && carapace_dir="$H/Library/Application Support/carapace" || carapace_dir=$C/carapace
is 'carapace focus spec is a link into the repo' "$(readlink "$carapace_dir/specs/focus.yaml")" $ROOT/config/carapace/specs/focus.yaml
is 'carapace focus spec follows XDG_CONFIG_HOME' "$(HOME=$T/xdg XDG_CONFIG_HOME=$T/xdg/cfg zsh $ROOT/config/install.zsh >/dev/null 2>&1; readlink $T/xdg/cfg/carapace/specs/focus.yaml)" $ROOT/config/carapace/specs/focus.yaml
is 'skhd kitty_console is a link into the repo' "$(readlink $C/skhd/kitty_console)" $ROOT/skhd/kitty_console
is 'the old skhd kitty_console is kept' "$(<$C/skhd/kitty_console.pre-symlink)" 'old toggle'
is 'btop color_theme is set' "$(grep '^color_theme' $C/btop/btop.conf)" 'color_theme = "catppuccin_mocha"'
is 'btop.conf keeps its other lines' "$(grep -c 'theme_background = true' $C/btop/btop.conf)" 1
is 'the old btop.conf is kept' "$(grep '^color_theme' $C/btop/btop.conf.pre-theme)" 'color_theme = "Default"'
is 'micro theme is a link into the repo' "$(readlink $C/micro/colorschemes/catppuccin-mocha-transparent.micro)" $ROOT/config/micro/colorschemes/catppuccin-mocha-transparent.micro
is 'micro colorscheme is set' "$(jq -r .colorscheme $C/micro/settings.json)" catppuccin-mocha-transparent
is 'micro settings.json keeps its other settings' "$(jq -r .softwrap $C/micro/settings.json)" true
is 'the old micro settings.json is kept' "$(jq -r .colorscheme $C/micro/settings.json.pre-theme)" default

hook_cmd="${commands[python3]} $ROOT/python/claude-session-name/hook.py || true"
is 'naming hook added to ~/.claude' "$(jq -r '.hooks.UserPromptSubmit[0].hooks[0].command' $H/.claude/settings.json)" $hook_cmd
# exit 2 from a UserPromptSubmit hook blocks the prompt: a hook.py that has gone
# (repo moved, branch without it) must not stop every prompt in every session.
installed_cmd=$(jq -r '.hooks.UserPromptSubmit[0].hooks[0].command' $H/.claude/settings.json)
sh -c "${installed_cmd/claude-session-name\/hook.py/claude-session-name/gone.py}" </dev/null >/dev/null 2>&1
is 'the installed naming hook exits 0 when hook.py is missing' $? 0
is 'naming hook has a timeout' "$(jq -r '.hooks.UserPromptSubmit[0].hooks[0].timeout' $H/.claude/settings.json)" 5
is '~/.claude keeps its other settings' "$(jq -r '.model + " " + .hooks.Stop[0].hooks[0].command' $H/.claude/settings.json)" 'sonnet say done'
is 'the old ~/.claude settings.json is kept' "$(jq -r .model $H/.claude/settings.json.pre-hook)" sonnet
is 'settings.json written in ~/.claude-k' "$(jq -r '.hooks.UserPromptSubmit[0].hooks[0].command' $H/.claude-k/settings.json)" $hook_cmd
is 'a ~/.claude-* that is not a config dir is left alone' "$(ls -A $H/.claude-backup)" ''

# A second run changes nothing and says so.
cp -p $C/btop/btop.conf $T/btop.before
HOME=$H XDG_CONFIG_HOME= zsh $ROOT/config/install.zsh > $T/out2 2>&1
is 'a second run reports nothing moved, linked, written or edited' "$(grep -cE '^(moved|linked|wrote|edited)' $T/out2)" 0
is 'a second run leaves btop.conf alone' "$(cmp -s $C/btop/btop.conf $T/btop.before && echo same)" same
is 'a second run adds no second naming hook' "$(jq '.hooks.UserPromptSubmit | length' $H/.claude/settings.json)" 1

# With no btop.conf yet it is skipped, not created.
rm $C/btop/btop.conf
HOME=$H XDG_CONFIG_HOME= zsh $ROOT/config/install.zsh > $T/out3 2>&1
[[ ! -e $C/btop/btop.conf ]] && ok 'no btop.conf is created' || bad 'btop.conf was created'
is 'a missing btop.conf is reported' "$(grep -c '^skipped' $T/out3)" 1

# With no micro settings.json yet it is created; one jq cannot read is left alone.
rm $C/micro/settings.json
HOME=$H XDG_CONFIG_HOME= zsh $ROOT/config/install.zsh > $T/out4 2>&1
is 'a missing micro settings.json is created' "$(jq -r .colorscheme $C/micro/settings.json)" catppuccin-mocha-transparent
print -r -- $'{\n  // mine\n  "softwrap": true\n}' > $C/micro/settings.json
cp $C/micro/settings.json $T/micro.before
HOME=$H XDG_CONFIG_HOME= zsh $ROOT/config/install.zsh > $T/out5 2>&1
is 'an unreadable micro settings.json is left alone' "$(cmp -s $C/micro/settings.json $T/micro.before && echo same)" same
is 'an unreadable micro settings.json is reported' "$(grep -c '^skipped.*micro' $T/out5)" 1

# A naming hook from an old checkout or python is replaced, not added to.
jq '.hooks.UserPromptSubmit[0].hooks[0].command = "python3 /old/python/claude-session-name/hook.py"' $H/.claude-k/settings.json > $T/s && mv $T/s $H/.claude-k/settings.json
HOME=$H XDG_CONFIG_HOME= zsh $ROOT/config/install.zsh > $T/out6 2>&1
is 'a stale naming hook is replaced' "$(jq -r '[.hooks.UserPromptSubmit[].hooks[0].command] | join(",")' $H/.claude-k/settings.json)" $hook_cmd

# A Claude settings.json jq cannot read is left alone.
print -r -- '{ // mine' > $H/.claude-k/settings.json
cp $H/.claude-k/settings.json $T/claude.before
HOME=$H XDG_CONFIG_HOME= zsh $ROOT/config/install.zsh > $T/out7 2>&1
is 'an unreadable Claude settings.json is left alone' "$(cmp -s $H/.claude-k/settings.json $T/claude.before && echo same)" same
is 'an unreadable Claude settings.json is reported' "$(grep -c '^skipped.*\.claude-k' $T/out7)" 1

exit $fail
