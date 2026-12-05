#!/usr/bin/env zsh
# Tests for remote-claude-lib.zsh against a fake `ssh` that runs its command with
# `sh -c` the way sshd does, so quoting is parsed twice as on demi. Nothing here
# reaches demi or a live kitty.

_pass() { print "PASS: $1" }
_fail() { print "FAIL: $1"; (( _failures++ )) }
_assert_eq()       { [[ "$1" == "$2" ]] && _pass "$3" || _fail "$3: expected $(printf '%q' "$2"), got $(printf '%q' "$1")" }
_assert_not_contains() { [[ "$1" != *"$2"* ]] && _pass "$3" || _fail "$3: output unexpectedly contains $(printf '%q' "$2")" }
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

# --- bin/remote-claude: ls, rm, logs (fake ssh, fake kitten) ---
_rc=${0:A:h}/../bin/remote-claude
mkdir -p "$_zt/sbin"
# fake ssh: unquotes the `bash -lc '<script>'` it is given, records the script, and
# answers the fetch with /home/gareth and $FAKE_JSON (default the fixture), unless
# $FAKE_FETCH_RC is set; any other script prints $FAKE_OUT / $FAKE_ERR and exits $FAKE_RC
print -r -- '#!/bin/sh
for a; do last=$a; done
eval "set -- $last"
printf "%s\n" "$3" >> '"$_zt"'/scripts
case "$3" in
  *"agents --json --all"*)
    [ -n "$FAKE_FETCH_ERR" ] && printf "%s\n" "$FAKE_FETCH_ERR" >&2
    [ -n "$FAKE_FETCH_RC" ] && exit "$FAKE_FETCH_RC"
    printf "%s\n" /home/gareth; cat "${FAKE_JSON:-'"$_fixture"'}" ;;
  *)
    [ -n "$FAKE_OUT" ] && printf "%s\n" "$FAKE_OUT"
    [ -n "$FAKE_ERR" ] && printf "%s\n" "$FAKE_ERR" >&2
    exit "${FAKE_RC:-0}" ;;
esac' > "$_zt/sbin/ssh"
# fake kitten and kitty: `@ ls` answers $FAKE_LS, or fails (kitty not reachable) if it is empty
for k in kitten kitty; do
  print -r -- '#!/bin/sh
[ "$2" = ls ] && [ -n "$FAKE_LS" ] && { printf "%s\n" "$FAKE_LS"; exit 0; }
exit 1' > "$_zt/sbin/$k"
done
chmod +x "$_zt/sbin/"*

# runs bin/remote-claude ARGS in a clean zsh; stdout to $_zt/out, stderr to $_zt/err,
# rc in $rc, the remote scripts it ran (one per line) in $_zt/scripts
_srun() {
  : > "$_zt/scripts"
  HOME=$_home KITTY_LISTEN_ON= PATH="$_zt/sbin:$PATH" REMOTE_CLAUDE_SSH=$_zt/sbin/ssh \
    zsh -f "$_rc" "$@" > "$_zt/out" 2> "$_zt/err" < /dev/null
  rc=$?
}
_fetch_script='printf "%s\n" "$HOME"; claude agents --json --all'
_line() { grep -F -- "$1" "$_zt/out" }

unset FAKE_LS
_srun ls
_assert_eq "$rc" 0 "ls: exits 0"
_assert_eq "$(wc -l < $_zt/out | tr -d ' ')" 6 "ls: a row per session"
[[ $(_line probe-ask) == $'\033[1;31m!\033[0m'* ]] && _pass "ls: the blocked row starts with the red !" || _fail "ls: blocked row: $(_line probe-ask | od -c | head -2)"
[[ $(_line probe-exit) == $'\033[2m◦\033[0m'* ]] && _pass "ls: the exited row starts with a dim ◦" || _fail "ls: exited row: $(_line probe-exit)"
[[ $(_line probe-work) == $'\033[33m…\033[0m'* ]] && _pass "ls: the working row starts with …" || _fail "ls: working row: $(_line probe-work)"
_assert_contains "$(_line probe-int)" interactive "ls: the interactive row says interactive"
_assert_not_contains "$(<$_zt/out)" background "ls: background kind is omitted"
_assert_contains "$(_line probe-wt)" project-tools "ls: rows show the project label"
_assert_not_contains "$(<$_zt/out)" "⇄" "ls: kitty not reachable: no attached marks"
_assert_eq "$(<$_zt/err)" "" "ls: kitty not reachable: ... and no error"
_assert_eq "$(<$_zt/scripts)" "$_fetch_script" "ls: fetches with one remote call"

export FAKE_LS='[{"tabs":[{"id":1,"windows":[{"id":5,"user_vars":{}},{"id":6,"user_vars":{"remote_claude":"0902624f"}}]}]}]'
_srun ls
[[ $(_line probe-work) == *' ⇄' ]] && _pass "ls: an attached window is marked" || _fail "ls: attached: $(_line probe-work)"
_assert_not_contains "$(_line probe-wait)" "⇄" "ls: ... and only that one"
unset FAKE_LS

_srun ls --json
_assert_eq "$(<$_zt/out)" "$(<$_fixture)" "ls: --json passes the remote JSON through"

FAKE_FETCH_RC=127 FAKE_FETCH_ERR='bash: claude: command not found' _srun ls
_assert_eq "$rc" 127 "ls: a remote error is reported, not an empty list: exit status"
_assert_contains "$(<$_zt/err)" "bash: claude: command not found" "ls: ... the remote error on stderr"
_assert_eq "$(<$_zt/out)" "" "ls: ... and nothing on stdout"

print -r -- '[{"id":"0badc0de","name":"not json' > "$_zt/bad.json"
FAKE_JSON=$_zt/bad.json _srun ls
[[ $rc != 0 && -z "$(<$_zt/out)" && -n "$(<$_zt/err)" ]] && _pass "ls: output that isn't JSON is an error" || _fail "ls: bad JSON: rc $rc out $(<$_zt/out) err $(<$_zt/err)"

_srun rm probe-wait
_assert_eq "$rc" 0 "rm: exits 0"
_assert_eq "$(<$_zt/scripts)" "$_fetch_script
'claude' 'rm' '0c61ee1a'" "rm: removes by exact name"

_srun rm c19a2117
_assert_eq "$(sed -n 2p $_zt/scripts)" "'claude' 'rm' 'c19a2117'" "rm: removes by id"

_srun rm probe-wa
_assert_eq "$rc" 1 "rm: refuses a prefix"
_assert_eq "$(<$_zt/scripts)" "$_fetch_script" "rm: ... and runs nothing after the fetch"
_assert_contains "$(<$_zt/err)" "no session matching 'probe-wa'" "rm: ... saying why"

FAKE_RC=1 FAKE_ERR='refusing: unpushed commits' _srun rm probe-wait
_assert_eq "$rc" 1 "rm: claude rm's refusal passes through: status"
_assert_contains "$(<$_zt/err)" "unpushed commits" "rm: ... and message"

print -r -- '[{"id":"11111111","name":"test sessions messaging","kind":"background","pid":1,"state":"working","cwd":"/opt/x"},
  {"id":"22222222","name":"api","kind":"background","pid":2,"state":"done","cwd":"/opt/x"},
  {"id":"33333333","name":"api-tests","kind":"background","pid":3,"state":"done","cwd":"/opt/x"}]' > "$_zt/spaces.json"
FAKE_JSON=$_zt/spaces.json _srun rm 'test sessions messaging'
_assert_eq "$rc:$(sed -n 2p $_zt/scripts)" "0:'claude' 'rm' '11111111'" "rm: a name with spaces resolves"

_srun rm
_assert_eq "$rc" 64 "rm: no name is a usage error"
_assert_eq "$(<$_zt/scripts)" "" "rm: ... with nothing run"

FAKE_OUT='log line' _srun logs probe-wo
_assert_eq "$rc:$(sed -n 2p $_zt/scripts)" "0:'claude' 'logs' '0902624f'" "logs: prefix works"
_assert_eq "$(<$_zt/out)" "log line" "logs: ... and its output passes through"

FAKE_JSON=$_zt/spaces.json _srun logs ap
_assert_eq "$rc" 1 "logs: an ambiguous prefix is refused"
_assert_contains "$(<$_zt/err)" "api-tests" "logs: ... listing the candidates"

_srun logs probe-int
_assert_eq "$rc" 1 "logs: an interactive session is refused"

_srun
_assert_eq "$rc" 64 "usage: no subcommand exits 64"
_assert_contains "$(<$_zt/err)" "usage: remote-claude" "usage: ... printed to stderr"
_srun frobnicate
_assert_eq "$rc" 64 "usage: an unknown subcommand exits 64"
_assert_eq "$(<$_zt/scripts)" "" "usage: ... with nothing run"

rm -rf "$_zt"
if (( _failures == 0 )); then print "\nAll tests passed."; else print "\n$_failures test(s) failed."; exit 1; fi
