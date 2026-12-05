#!/usr/bin/env zsh
# Tests for remote-claude-lib.zsh against a fake `ssh` that runs its command with
# `sh -c` the way sshd does, so quoting is parsed twice as on demi. Nothing here
# reaches demi or a live kitty.

_pass() { print "PASS: $1" }
_fail() { print "FAIL: $1"; (( _failures++ )) }
_assert_eq()       { [[ "$1" == "$2" ]] && _pass "$3" || _fail "$3: expected $(printf '%q' "$2"), got $(printf '%q' "$1")" }
_assert_contains() { [[ "$1" == *"$2"* ]] && _pass "$3" || _fail "$3: $(printf '%q' "$1") does not contain $(printf '%q' "$2")" }

integer _failures=0
_lib=${0:A:h}/remote-claude-lib.zsh
_zt=$(mktemp -d "${TMPDIR:-/tmp}/remote-claude-test-XXXXXX"); _zt=${_zt:A}
mkdir -p "$_zt/bin"
# fake ssh: drop the options and the host, then run the rest as sshd would
_fake_ssh() {  # $1 = path, $2 = body run after the options and host are dropped
  print -r -- '#!/bin/sh
while [ $# -gt 0 ]; do
  case "$1" in -o) shift 2 ;; -*) shift ;; *) break ;; esac
done
shift
'"$2" > "$1"
  chmod +x "$1"
}
_fake_ssh "$_zt/bin/ssh" 'exec sh -c "$*"'
_fake_ssh "$_zt/ssh-check" 'echo $$ > '"$_zt"'/ssh-pid
printf "%s\n" "# Tailscale SSH requires an additional check." "# To authenticate, visit: https://login.tailscale.com/a/abc" >&2
exec sleep 60'
_fake_ssh "$_zt/ssh-down" 'echo "ssh: connect to host demi-2222 port 22: Operation timed out" >&2
exit 255'
# real bash, minus the login profiles: macOS's /etc/profile runs path_helper, which
# would put /usr/local/bin and /opt/homebrew/bin (and any real claude there) ahead
# of $_zt/bin
print -r -- '#!/bin/sh
exec '"$(command -v bash)"' --noprofile "$@"' > "$_zt/bin/bash"
chmod +x "$_zt/bin/bash"
print -r -- '#!/bin/sh
for a; do printf "%s\0" "$a" >> '"$_zt"'/argv; done' > "$_zt/bin/claude"
chmod +x "$_zt/bin/claude"

# runs `_rc_ssh SCRIPT` in a clean zsh; stdout to $_zt/out, stderr to $_zt/err, rc in $rc
_run() {  # $1 = script
  : > "$_zt/argv"
  # zsh -f and HOME=$_zt: no user startup files ($_zt/bin/bash skips bash's); no kitty socket
  HOME=$_zt KITTY_LISTEN_ON= PATH="$_zt/bin:$PATH" REMOTE_CLAUDE_SSH=${_ssh:-$_zt/bin/ssh} \
    zsh -f -c 'source "$1"; _rc_ssh "$2"' _ "$_lib" "$1" > "$_zt/out" 2> "$_zt/err"
  rc=$?
}

# guard: the remote side must find the fake claude, never a real one
_run 'command -v claude'
_assert_eq "$(<$_zt/out)" "$_zt/bin/claude" "fakes: the remote side's claude is the fake one"

for arg in 'a b' "it's" '$(touch '$_zt'/pwned)' '`touch '$_zt'/pwned`' 'x; touch '$_zt'/pwned' $'line1\nline2'; do
  _run "$(zsh -f -c 'source "$1"; shift; _rc_cmd "$@"' _ "$_lib" claude attach "$arg")"
  printf '%s\0' attach "$arg" > "$_zt/want"
  shown=${${arg//$_zt/\$_zt}//$'\n'/⏎}
  if cmp -s "$_zt/argv" "$_zt/want" && [[ ! -e $_zt/pwned ]]; then
    _pass "quoting: $shown reaches claude as one literal argument"
  else
    _fail "quoting: $shown: claude got $(tr '\0' '|' < "$_zt/argv" | od -c)"
  fi
  rm -f "$_zt/pwned"
done

_assert_eq "$(zsh -f -c 'source "$1"; _rc_q "$2"' _ "$_lib" "it's")" "'it'\\''s'" "quoting: _rc_q escapes a single quote POSIX-style"

_ssh=$_zt/ssh-check
integer t0=$SECONDS
_run true
_assert_eq "$rc" 3 "check mode: exits 3"
(( SECONDS - t0 < 10 )) && _pass "check mode: ... within 10 s" || _fail "check mode: took $(( SECONDS - t0 )) s"
_assert_contains "$(<$_zt/err)" "demi wants a fresh Tailscale login: https://login.tailscale.com/a/abc" "check mode: ... with the URL on stderr"
kill -0 "$(<$_zt/ssh-pid)" 2>/dev/null && _fail "check mode: ssh was left running" || _pass "check mode: ssh is killed"

_ssh=$_zt/ssh-down
_run true
_assert_eq "$rc" 2 "unreachable: exits 2"
_assert_contains "$(<$_zt/err)" "demi isn't answering" "unreachable: ... saying demi isn't answering"

unset _ssh
_run 'echo hello; echo oops >&2; exit 5'
_assert_eq "$rc" 5 "remote failure: passes the exit status through"
_assert_eq "$(<$_zt/err)" "oops" "remote failure: ... and the remote stderr"
_assert_eq "$(<$_zt/out)" "hello" "remote failure: ... and stdout"

_run 'echo fine'
_assert_eq "$rc" 0 "success: exits 0"

leftover=( ${TMPDIR:-/tmp}/remote-claude-ssh-*(N) )
_assert_eq "${#leftover}" 0 "no temp files are left behind"

rm -rf "$_zt"
if (( _failures == 0 )); then print "\nAll tests passed."; else print "\n$_failures test(s) failed."; exit 1; fi
