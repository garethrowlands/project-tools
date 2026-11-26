#!/usr/bin/env zsh
zmodload zsh/zpty
_script="${0:A:h}/fzf-tab-unscroll.zsh"
source "$_script"

_pass() { print "PASS: $1" }
_fail() { print "FAIL: $1"; (( _failures++ )) }
_assert_eq() { [[ "$1" == "$2" ]] && _pass "$3" || _fail "$3: expected ${(qqqq)2}, got ${(qqqq)1}" }

integer _failures=0

# ── _ftu_read_row ────────────────────────────────────────────────────────────

_ftu_read_row < <(printf '\e[12;5R')
_assert_eq "$REPLY/$_ftu_typed" "12/" "_ftu_read_row: row from a cursor report"

_ftu_read_row < <(printf 'ls\e[A\e[40;1R')
_assert_eq "$REPLY/$_ftu_typed" $'40/ls\e[A' "_ftu_read_row: keeps keys typed ahead of the report"

_ftu_read_row < <(printf 'aRb\e[7;3R')
_assert_eq "$REPLY/$_ftu_typed" "7/aRb" "_ftu_read_row: a typed R does not end the report early"

_ftu_read_row < <(printf 'abc')
_assert_eq "$?/$REPLY/$_ftu_typed" "1//abc" "_ftu_read_row: fails with no report, keeping what was typed"

# ── _ftu_sequence ────────────────────────────────────────────────────────────

_assert_eq "$(_ftu_sequence 40 30)" $'\e[10+T\e[10B' "_ftu_sequence: unscrolls and moves the cursor down with the prompt"
_assert_eq "$(_ftu_sequence 12 12)" "" "_ftu_sequence: nothing when the screen did not scroll"
_assert_eq "$(_ftu_sequence 12 13)" "" "_ftu_sequence: nothing when the cursor moved down"
_assert_eq "$(_ftu_sequence '' 13)$(_ftu_sequence 12 '')" "" "_ftu_sequence: nothing when a row is unknown"

# ── the widget, in a real zsh on a pty ───────────────────────────────────────
# The test plays the terminal: it answers each cursor query (ESC[6n).

_out=''
# _expect GLOB: read pty output until it matches, for up to 3s.
_expect() {
  local chunk
  integer tries=300
  _out=''
  while (( tries-- )); do
    if zpty -r -t z chunk; then
      _out+=$chunk
      [[ $_out == ${~1} ]] && return 0
    else
      sleep 0.01
    fi
  done
  return 1
}

# _shell TERM TMUX: an interactive zsh with a fake fzf-tab-complete bound to Tab,
# which inserts "done", then the script sourced.
_shell() {
  zpty -d z 2>/dev/null
  zpty -b z "TERM=$1 TMUX=$2 zsh -f -i"
  zpty -w z "PS1='> '; unsetopt zle_bracketed_paste; zmodload zsh/zleparameter; fzf-tab-complete() { LBUFFER+=done }; zle -N fzf-tab-complete; bindkey -e; bindkey '^I' fzf-tab-complete; source ${(q)_script}; bindkey '^I'; print rea''dy"
  _expect $'*\nready*'
}

_query=$'*\e\\[6n*'

_shell xterm-kitty ''
_assert_eq "${${(M)_out:#*'"^I" fzf-tab-unscroll'*}:+bound}" bound "install: takes over Tab in kitty"

zpty -n -w z $': \t'
_expect $_query && zpty -n -w z $'\e[40;5R'
_expect $_query && zpty -n -w z $'\e[30;5R'
_expect $'*\e\\[10+T\e\\[10B*'
_assert_eq $? 0 "widget: unscrolls by the number of lines the prompt moved up"

_shell xterm-kitty ''
zpty -n -w z $'print -r -- "<\t'
_expect $_query && zpty -n -w z $'XY\e[40;5R'
_expect $_query && zpty -n -w z $'\e[40;5R'
zpty -n -w z $'>"\r'
_expect $'*\n<doneXY>*'
_assert_eq $? 0 "widget: keys typed ahead of the report reach the command line, after the completion"

_shell xterm-kitty ''
zpty -n -w z $'print -r -- "<\t'
# No reports at all. Keep reading while waiting: zsh blocks if output backs up.
_expect '*done*' && zpty -n -w z $'>"\r'
_expect $'*\n<done>*'
_assert_eq $? 0 "widget: still completes when the terminal does not answer"

# _bells STATUS: how many times the shell beeps when completion returns STATUS.
_bells() {
  _shell xterm-kitty ''
  zpty -w z "fzf-tab-complete() { return $1 }; print rea''dy"
  _expect $'*\nready*> *'
  zpty -n -w z $'\t'
  _expect $_query && zpty -n -w z $'\e[40;5R'
  _expect $_query && zpty -n -w z $'\e[40;5R'
  zpty -n -w z Z
  _expect '*Z*'
  REPLY=${#_out//[^$'\a']/}
}

_bells 130; _assert_eq $REPLY 0 "widget: no bell when the menu is cancelled"
# fzf-completion, when fzf-tab runs through it, reports a cancel as 1.
_bells 1;   _assert_eq $REPLY 0 "widget: no bell whatever status completion returns"

_shell xterm-256color ''
_assert_eq "${${(M)_out:#*'"^I" fzf-tab-complete'*}:+left}" left "install: leaves Tab alone outside kitty"

_shell xterm-kitty /tmp/tmux
_assert_eq "${${(M)_out:#*'"^I" fzf-tab-complete'*}:+left}" left "install: leaves Tab alone inside tmux"

zpty -d z

(( _failures == 0 )) && print "All tests passed" || { print "$_failures test(s) failed"; exit 1 }
