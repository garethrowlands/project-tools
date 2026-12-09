#!/usr/bin/env zsh
# Tests for zsh/bin/tidy-windows' apply step: the real script, run against a
# fake advise (one close and one move recommendation) and fake kitty and fzf
# on PATH that record what they're given. Needs neither kitty nor the API.
#
#   zsh zsh/functions/tidy-windows-tests.zsh
#
# Exits 1 if any test fails.

ROOT=${0:A:h:h:h}
T=$(mktemp -d)
trap 'rm -rf $T' EXIT
fail=0

ok()  { print -r "PASS $1" }
bad() { print -r "FAIL $1"; fail=1 }
is()  { [[ $2 == "$3" ]] && ok $1 || bad "$1: got ${(q+)2}, want ${(q+)3}" }

# tidy-windows finds advise at ../../python/tidy-windows-advise/advise from
# its own directory, so it runs from a copy laid out the same way
mkdir -p $T/zsh/bin $T/python/tidy-windows-advise $T/bin
cp $ROOT/zsh/bin/tidy-windows $T/zsh/bin/
print -r -- '#!/bin/zsh
cat >/dev/null
print -r -- $'"'"'5\tclose\t\t[CLOSE] docs\n7\tmove\t2\t[MOVE→tab 2] shop-api\n9\tmove\tnew:foo\t[MOVE→new foo tab] foo\n10\tmove\tnew:foo\t[MOVE→new foo tab] foo'"'"'' >| $T/python/tidy-windows-advise/advise
cat >| $T/bin/kitty <<'KITTY'
#!/bin/zsh
print -r -- "$*" >> $KITTY_CALLS
case "$*" in
  "@ ls --match state:overlay_parent") [[ -n $CUR ]] && print -r -- "[{\"tabs\":[{\"windows\":[{\"id\":$CUR}]}]}]" ;;
  "@ focus-tab "*) [[ -n $FAIL_FOCUS ]] && { print -u2 -r -- 'nofocus'; exit 1 } ;;
  "@ ls --match id:"*) [[ -z $NO_TAB ]] && print -r -- '[{"tabs":[{"id":42}]}]' ;;
  "@ detach-window --match id:$FAIL_ID "*) [[ -n $FAIL_ID ]] && { print -u2 -r -- 'nope'; exit 1 } ;;
esac
return 0
KITTY
print -r -- '#!/bin/zsh
cat' >| $T/bin/fzf
chmod +x $T/python/tidy-windows-advise/advise $T/bin/kitty $T/bin/fzf

# zsh -f: the user's ~/.zshenv would put the real kitty back first on PATH
export KITTY_CALLS=$T/kitty.calls
PATH=$T/bin:$PATH zsh -f $T/zsh/bin/tidy-windows >$T/out 2>&1 </dev/null
is 'tidy-windows applies both rows' "$(tail -1 $T/out)" 'tidy-windows: closed 1, moved 3'
grep -qx '@ close-window --match id:5' $T/kitty.calls && ok 'close targets the window by id' || bad "close call: $(grep close $T/kitty.calls)"
# kitty's --target-tab takes a match expression, and without --stay-in-tab
# kitty would switch to the target tab: tidy-windows leaves you where you
# launched it
grep -qx '@ detach-window --match id:7 --target-tab id:2 --stay-in-tab' $T/kitty.calls \
  && ok 'move targets the tab by id: match, staying in this tab' || bad "move call: $(grep detach $T/kitty.calls)"

# a project with no tab of its own: every one of its windows is sent to the tab titled with
# the project name, which kitty makes (in alphabetical place) for the first and the rest join
for w in 9 10; do
  grep -qx "@ detach-window --match id:$w --target-tab=@title --tab-title=foo --location=by-title --create-if-missing --stay-in-tab" $T/kitty.calls \
    && ok "window $w goes to the tab named foo, made if missing" || bad "named-tab call for $w: $(grep "id:$w" $T/kitty.calls)"
done
grep -q 'set-tab-title\|--target-tab new' $T/kitty.calls && bad 'no ls/set-tab-title dance needed' || ok 'no ls/set-tab-title dance needed'

# --- current window, renames, focus ---
# scenario <rows...>: fake advise prints the given TSV lines; clears the call log
scenario() {
  local rows=${(pj:\n:)@}
  print -r -- '#!/bin/zsh
cat >/dev/null
print -r -- '${(qq)rows} >| $T/python/tidy-windows-advise/advise
  : >| $T/kitty.calls
}
run() { env "$@" PATH=$T/bin:$PATH zsh -f $T/zsh/bin/tidy-windows >$T/out 2>&1 </dev/null; }
line() { grep -nxF -- "$1" $T/kitty.calls | head -1 | cut -d: -f1 }
t=$'\t'

scenario "7${t}move${t}2${t}m7" "5${t}close${t}${t}c5" "8${t}move${t}3${t}m8" "9${t}rename${t}foo${t}r9"
run CUR=7
a=$(line '@ set-tab-title --match window_id:9 foo')
b=$(line '@ close-window --match id:5')
c=$(line '@ detach-window --match id:8 --target-tab id:3 --stay-in-tab')
d=$(line '@ detach-window --match id:7 --target-tab id:2 --stay-in-tab')
e=$(line '@ focus-tab --match id:42')
[[ -n $a && -n $b && -n $c && -n $d && -n $e ]] && (( a < c && c < d && d < e && e < b )) \
  && ok 'rename, moves, current move, focus, close in order' || bad "order: $a $b $c $d $e"
is 'summary counts renames' "$(grep '^tidy-windows: closed' $T/out)" 'tidy-windows: closed 1, moved 2, renamed 1'

# a close and a move into the closed window's tab: the move goes first, or kitty
# would close the emptied tab and the move would fail
scenario "5${t}close${t}${t}c5" "8${t}move${t}3${t}m8"
run CUR=7
a=$(line '@ detach-window --match id:8 --target-tab id:3 --stay-in-tab')
b=$(line '@ close-window --match id:5')
[[ -n $a && -n $b ]] && (( a < b )) && ok 'move into a tab is made before the close' || bad "move/close order: $a $b"

scenario "7${t}move${t}2${t}m7"
run CUR=7 FAIL_FOCUS=1
grep -q 'focus-tab' $T/kitty.calls && grep -q 'nofocus' $T/out && grep -q 'failed 1' $T/out \
  && ok 'failed focus-tab reported' || bad "focus failure: $(<$T/out)"

scenario "7${t}close${t}${t}c7"
run CUR=7
grep -q 'close-window' $T/kitty.calls && bad 'current window closed' || ok 'close of current window refused'
grep -q 'refusing to close the current window' $T/out && ok 'refusal reported' || bad "refusal msg: $(<$T/out)"
grep -q 'skipped 1' $T/out && ok 'refusal counted as skipped' || bad "skipped: $(<$T/out)"

scenario "7${t}move${t}2${t}m7"
run CUR=7 FAIL_ID=7
grep -q 'focus-tab' $T/kitty.calls && bad 'focused after failed move' || ok 'no focus after failed move'
grep -q 'move window 7' $T/out && ok 'failed move reported' || bad "failure msg: $(<$T/out)"

scenario "7${t}move${t}2${t}m7"
run CUR=7 NO_TAB=1
grep -q 'focus-tab' $T/kitty.calls && bad 'focused with no tab' || ok 'no focus when tab not found'
grep -q 'tab not found' $T/out && ok 'tab-not-found reported' || bad "no-tab msg: $(<$T/out)"

scenario "9${t}rename${t}foo${t}r9"
run CUR=7
grep -qx '@ set-tab-title --match window_id:9 foo' $T/kitty.calls && ok 'rename sets the tab title' || bad "rename: $(<$T/kitty.calls)"
grep -q 'focus-tab' $T/kitty.calls && bad 'rename alone focused' || ok 'rename alone does not focus'

exit $fail
