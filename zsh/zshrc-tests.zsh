#!/usr/bin/env zsh
# Tests for the shared zsh setup (zsh/zshrc, zshrc-base.zsh, macos.zsh,
# linux.zsh) and zsh/zshrc-diff. Each runs an interactive zsh against a temp
# $HOME and a PATH of the system's directories plus a fake bin, so what is
# installed on this machine doesn't matter.
#
#   zsh zsh/zshrc-tests.zsh
#
# Exits 1 if any test fails.

ROOT=${0:A:h:h}
T=$(mktemp -d)
trap 'rm -rf $T' EXIT
fail=0

ok()  { print -r "PASS $1" }
bad() { print -r "FAIL $1"; fail=1 }
is()  { [[ $2 == "$3" ]] && ok $1 || bad "$1: got ${(q+)2}, want ${(q+)3}" }

# A home with ~/.zshrc written from the template, as config/install.zsh does.
new_home() {   # new_home DIR
  mkdir -p $1/bin
  sed "s|^source .*/zsh/zshrc-base.zsh\$|source $ROOT/zsh/zshrc-base.zsh|" $ROOT/zsh/zshrc > $1/.zshrc
}
# Runs CMD in an interactive zsh in HOME; stdout to $T/out, stderr to $T/err.
run() {   # run HOME [VAR=VALUE...] CMD
  local h=$1; shift
  local cmd=${@[-1]}
  env -i HOME=$h TERM=xterm-kitty PATH=$h/bin:/usr/bin:/bin ${@[1,-2]} \
    zsh -i -c $cmd > $T/out 2> $T/err </dev/null
}

# ── A machine with none of the optional tools ────────────────────────────────
H=$T/bare; new_home $H
run $H 'print ok'
is 'a bare machine starts with nothing on stderr' "$(<$T/err)" ''
is 'a bare machine runs the command' "$(<$T/out)" ok
run $H 'print -r -- ${functions[ls]:+fn} ${functions[ll]:+fn} ${functions[tree]:+fn}'
is 'ls, ll and tree are eza functions' "$(<$T/out)" 'fn fn fn'
run $H 'print -r -- ${+functions[sw]} ${+functions[set_kitty_title]}'
is 'sw.zsh and set_kitty_title are loaded' "$(<$T/out)" '1 1'
run $H 'print -r -- $HISTFILE $HISTSIZE $SAVEHIST'
is 'history is kept without oh-my-zsh' "$(<$T/out)" "$H/.zsh_history 120000 100000"
run $H 'bindkey "^I"'
is 'Tab is not taken over without fzf-tab' "$(<$T/out)" '"^I" expand-or-complete'
run $H 'print -r -- $PROJECT_TOOLS'
is 'PROJECT_TOOLS is this checkout' "$(<$T/out)" $ROOT
run $H 'print -r -- ${+functions[compdef]}'
is 'completion is initialised without oh-my-zsh' "$(<$T/out)" 1

# ── Each OS file loads cleanly on a bare machine ─────────────────────────────
for os in macos linux; do
  run $H ZSHRC_OS=$os 'print -r -- $ZSHRC_OS'
  is "$os.zsh starts with nothing on stderr" "$(<$T/err)" ''
  is "$os.zsh is chosen by ZSHRC_OS" "$(<$T/out)" $os
done
run $H 'print -r -- $ZSHRC_OS'
is 'the OS file follows OSTYPE' "$(<$T/out)" ${${OSTYPE/darwin*/macos}/linux*/linux}
run $H ZSHRC_OS=macos 'print -r -- ${${(s.:.)PATH}[(I)/opt/homebrew/opt/coreutils/libexec/gnubin]}'
[[ $(<$T/out) != 0 ]] && ok 'macos.zsh puts coreutils on PATH' || bad 'macos.zsh puts coreutils on PATH'

# ── oh-my-zsh: only the plugins and theme that are installed ─────────────────
# A fake oh-my-zsh that records what it was asked to load.
H=$T/omz; new_home $H
Z=$H/.oh-my-zsh
mkdir -p $Z/plugins/{git,autojump,1password,zoxide} $Z/custom/plugins/zsh-autosuggestions
print -r -- 'print -r -- "theme=$ZSH_THEME plugins=$plugins" > $HOME/omz-loaded; autoload -Uz compinit; compinit -u' > $Z/oh-my-zsh.sh
for c in git zoxide; do print '#!/bin/sh' > $H/bin/$c; chmod +x $H/bin/$c; done
run $H 'true'
is 'oh-my-zsh gets only the installed plugins whose command is there' "$(<$H/omz-loaded)" \
  'theme=robbyrussell plugins=git zoxide zsh-autosuggestions'
mkdir -p $Z/custom/themes/powerlevel10k
print '#!/bin/sh' > $H/bin/autojump; chmod +x $H/bin/autojump
run $H 'true'
is 'p10k is the theme once installed, autojump once on PATH' "$(<$H/omz-loaded)" \
  'theme=powerlevel10k/powerlevel10k plugins=git autojump zoxide zsh-autosuggestions'

# ── zshrc-diff ───────────────────────────────────────────────────────────────
H=$T/diff; new_home $H
cp $H/.zshrc $H/same.zshrc
{ cat $H/.zshrc; print "alias zz='echo extra'"; } > $H/more.zshrc
HOME=$H PATH=$H/bin:/usr/bin:/bin $ROOT/zsh/zshrc-diff $H/same.zshrc > $T/out 2>&1
is 'zshrc-diff exits 0 when the shells match' $? 0
is 'zshrc-diff prints nothing when the shells match' "$(<$T/out)" ''
HOME=$H PATH=$H/bin:/usr/bin:/bin $ROOT/zsh/zshrc-diff $H/more.zshrc > $T/out 2>&1
is 'zshrc-diff exits 1 when they differ' $? 1
is 'zshrc-diff shows what the new one adds' "$(grep -c "^+zz='echo extra'" $T/out)" 1

exit $fail
