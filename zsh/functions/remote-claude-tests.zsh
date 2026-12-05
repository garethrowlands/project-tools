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

# --- sessions -> rows, path mapping, name resolution (pure; no ssh) ---
_fixture=${0:A:h}/remote-claude-fixtures/agents-all.json
_project=${0:A:h}/project.zsh
_home=$_zt/home
mkdir -p "$_home/github.com/garethrowlands/project-tools"
git -C "$_home/github.com/garethrowlands/project-tools" init -q
# runs CODE in a clean zsh with the lib and project.zsh sourced and HOME=$_home;
# stdout to $_zt/out, stderr to $_zt/err, rc in $rc
_lib_run() {  # $1 = code, then its arguments
  HOME=$_home KITTY_LISTEN_ON= zsh -f -c 'source "$1"; source "$2"; shift 2; eval "$1"' \
    _ "$_lib" "$_project" "$@" > "$_zt/out" 2> "$_zt/err"
  rc=$?
}

_lib_run '_rc_local_path /home/gareth/github.com/o/r/.claude/worktrees/fix /home/gareth'
_assert_eq "$(<$_zt/out)" "$_home/github.com/o/r" "path: worktree cwd maps to the repo"
_lib_run '_rc_local_path /opt/x /home/gareth'
_assert_eq "$(<$_zt/out)" "/opt/x" "path: outside the laptop home is unchanged"

_pt=$_home/github.com/garethrowlands/project-tools
_lib_run '_rc_rows "$(<$2)" /home/gareth' "$_fixture"
_assert_eq "$(<$_zt/out)" "0902624f	probe-work	working	background	$_pt	project-tools
0c61ee1a	probe-wait	idle	background	$_pt	project-tools
c88f0b44	probe-exit	exited	background	$_pt	project-tools
69112a11	probe-wt	done	background	$_pt	project-tools
c19a2117	probe-ask	blocked	background	$_pt	project-tools
-	probe-int	idle	interactive	$_pt	project-tools" "rows: one per session with state, kind, project"
_assert_eq "$rc" 0 "rows: ... exits 0"

_lib_run '_rc_rows "$2" /home/gareth' '[
  {"id":"a1","name":"lap","kind":"background","pid":1,"status":"busy","state":"working","cwd":"/home/gareth/github.com/o/only-on-laptop"},
  {"name":"i1","kind":"interactive","pid":2,"status":"busy","cwd":"/opt/x"},
  {"name":"i2","kind":"interactive","pid":3,"status":"waiting","cwd":"/opt/x"},
  {"id":"a2","name":"n","kind":"background","pid":4,"status":"idle","state":null,"cwd":"/opt/x"}]'
_assert_eq "$(<$_zt/out)" "a1	lap	working	background	$_home/github.com/o/only-on-laptop	only-on-laptop
-	i1	working	interactive	/opt/x	x
-	i2	blocked	interactive	/opt/x	x
a2	n	idle	background	/opt/x	x" "rows: project not on the Mac is labelled by folder name; interactive and null states"

_sessions='[
  {"id":"11111111","name":"test sessions messaging","kind":"background","pid":1,"state":"working"},
  {"id":"22222222","name":"api","kind":"background","pid":2,"state":"done"},
  {"id":"33333333","name":"api-tests","kind":"background","pid":3,"state":"done"},
  {"name":"desk","kind":"interactive","pid":4,"status":"idle"}]'
_resolve() { _lib_run '_rc_resolve "$2" "${@:3}"' "$_sessions" "$@" }

_resolve 'test sessions messaging'
_assert_eq "$rc:$(<$_zt/out)" "0:11111111" "resolve: exact name with spaces"
_resolve 'test ses'
_assert_eq "$rc:$(<$_zt/out)" "0:11111111" "resolve: prefix with a space"
_resolve 33333333
_assert_eq "$rc:$(<$_zt/out)" "0:33333333" "resolve: id"
_resolve nope
_assert_eq "$rc:$(<$_zt/out)$(<$_zt/err)" "1:no session matching 'nope'" "resolve: no match"

_resolve api
_assert_eq "$rc:$(<$_zt/out)" "0:22222222" "resolve: an exact name wins over prefix matches"
_resolve ap
_assert_eq "$rc:$(<$_zt/out)$(<$_zt/err)" "1:'ap' matches several sessions:
api
api-tests" "resolve: ambiguous prefix lists candidates"

_resolve api-t --exact
_assert_eq "$rc:$(<$_zt/out)$(<$_zt/err)" "1:no session matching 'api-t'" "resolve --exact: a prefix is refused"
_resolve api-tests --exact
_assert_eq "$rc:$(<$_zt/out)" "0:33333333" "resolve --exact: an exact name resolves"
_resolve 22222222 --exact
_assert_eq "$rc:$(<$_zt/out)" "0:22222222" "resolve --exact: an id resolves"

_resolve desk
_assert_eq "$rc:$(<$_zt/out)$(<$_zt/err)" "1:desk is an interactive session; attach it where it was started" "resolve: interactive session explains itself"
_resolve de
_assert_eq "$rc:$(<$_zt/out)$(<$_zt/err)" "1:no session matching 'de'" "resolve: a prefix never matches an interactive session"

# --- fix round 1 ---
_sessions='[{"name":"api","kind":"interactive","pid":1,"status":"idle"},{"id":"9","name":"api-tests","kind":"background","pid":2,"state":"done"}]'
_resolve api
_assert_eq "$rc:$(<$_zt/out)$(<$_zt/err)" "1:api is an interactive session; attach it where it was started" "resolve: an exact interactive name wins over a background prefix"
_resolve ''
_assert_eq "$rc:$(<$_zt/out)$(<$_zt/err)" "1:no session matching ''" "resolve: an empty query is refused"

_lib_run '_rc_rows "$2" /home/gareth' '[{"id":"a1","kind":"background","pid":1,"state":"working","cwd":"/opt/x"},{"id":"a2","name":"n","pid":2,"state":"done","cwd":"/opt/y"}]'
_assert_eq "$(<$_zt/out)" "a1		working	background	/opt/x	x
a2	n	done		/opt/y	y" "rows: an empty name or kind keeps the columns in place"
_lib_run '_rc_rows "not json" /home/gareth'
[[ $rc != 0 && -z "$(<$_zt/out)" ]] && _pass "rows: invalid JSON fails" || _fail "rows: invalid JSON: rc $rc, out $(<$_zt/out)"

_lib_run '_rc_local_path /opt/x ""'
_assert_eq "$(<$_zt/out)" "/opt/x" "path: an empty laptop home maps nothing"
_lib_run '_rc_local_path /home/gareth/p /home/gareth/'
_assert_eq "$(<$_zt/out)" "$_home/p" "path: a trailing slash on the laptop home is ignored"
_lib_run '_rc_local_path /home/gareth/p "/home/*"'
_assert_eq "$(<$_zt/out)" "/home/gareth/p" "path: the laptop home is not a glob pattern"
_lib_run '_rc_local_path /home/gareth /home/gareth'
_assert_eq "$(<$_zt/out)" "$_home" "path: the laptop home itself maps to HOME"

rm -rf "$_zt"
if (( _failures == 0 )); then print "\nAll tests passed."; else print "\n$_failures test(s) failed."; exit 1; fi
