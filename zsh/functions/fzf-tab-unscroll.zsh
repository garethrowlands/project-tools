# fzf-tab-unscroll.zsh — in kitty, scroll the screen back down after the fzf-tab
# menu closes. Source from ~/.zshrc after fzf-tab is loaded.
#
# Near the bottom of a window the menu scrolls the screen up to make room, and it
# stays there. The prompt's row is read before and after completing; the screen
# is then scrolled down by the difference with kitty's unscroll (CSI n + T),
# which refills the top from scrollback.
# https://sw.kovidgoyal.net/kitty/unscroll/

# Reads the terminal's cursor report (ESC [ row ; col R) from stdin. Sets REPLY
# to the row and _ftu_typed to any keys that arrived ahead of the report.
_ftu_read_row() {
  emulate -L zsh -o extended_glob
  local chunk input=''
  local MATCH MBEGIN MEND
  local -a match mbegin mend
  REPLY=''
  typeset -g _ftu_typed=''
  while IFS= read -rs -t 1 -d R chunk; do
    input+=$chunk
    if [[ $input == (#b)(*)$'\e['(<->)';'<-> ]]; then
      _ftu_typed=$match[1] REPLY=$match[2]
      return 0
    fi
    input+=R   # an R that was typed, not the end of the report
  done
  _ftu_typed=$input$chunk
  return 1
}

# Sets REPLY to the cursor's screen row, or '' if the terminal does not say.
_ftu_cursor_row() {
  print -n '\e[6n' >/dev/tty
  _ftu_read_row </dev/tty
  local ret=$?
  [[ -n $_ftu_typed ]] && zle -U -- "$_ftu_typed"   # give typed keys back to zle
  return ret
}

# _ftu_sequence BEFORE AFTER: unscroll by the lines the cursor moved up, then
# move the cursor down so that it stays with the prompt.
_ftu_sequence() {
  [[ -n $1 && -n $2 ]] || return 0
  local -i n=$(( $1 - $2 ))
  (( n > 0 )) && printf '\e[%d+T\e[%dB' $n $n
  return 0
}

fzf-tab-unscroll() {
  local REPLY before
  _ftu_cursor_row
  before=$REPLY
  zle fzf-tab-complete
  if [[ -n $before ]]; then
    zle -R   # the cursor must be back on the prompt before it is measured
    _ftu_cursor_row
    _ftu_sequence $before "$REPLY" >/dev/tty
  fi
  # Always succeed, or zsh beeps. A cancelled menu cannot be told apart from
  # nothing to complete: fzf-completion, if fzf-tab runs through it, gives 1 for both.
  return 0
}

# Takes over Tab, in kitty only: tmux draws its own screen.
if [[ -o interactive && $TERM == xterm-kitty && -z $TMUX ]]; then
  zle -N fzf-tab-unscroll
  bindkey '^I' fzf-tab-unscroll
fi
