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

# --- final review fixes: ssh options, host in messages, stdin ---
print -r -- '#!/bin/sh
printf "%s\n" "$@" > '"$_zt"'/ssh-args' > "$_zt/ssh-args-rec"
chmod +x "$_zt/ssh-args-rec"
_ssh=$_zt/ssh-args-rec
_run true
_assert_contains "$(<$_zt/ssh-args)" $'-o\nLogLevel=INFO\n' "ssh: LogLevel=INFO on the command line, so ssh_config can't hide the Tailscale banner"

_ssh=$_zt/ssh-check
REMOTE_CLAUDE_HOST=lappy _run true
_assert_contains "$(<$_zt/err)" "lappy wants a fresh Tailscale login: https://login.tailscale.com/a/abc" "check mode: names \$REMOTE_CLAUDE_HOST"
_assert_eq "$(<$_zt/err)" "lappy wants a fresh Tailscale login: https://login.tailscale.com/a/abc" "check mode: ... and nothing else on stderr"
_ssh=$_zt/ssh-down
REMOTE_CLAUDE_HOST=lappy _run true
_assert_eq "$rc:$(<$_zt/err)" "2:lappy isn't answering" "unreachable: names \$REMOTE_CLAUDE_HOST"
unset _ssh

# typeahead on the terminal is left for the shell, not read by ssh
print typed | HOME=$_zt PATH="$_zt/bin:$PATH" REMOTE_CLAUDE_SSH=$_zt/bin/ssh \
  zsh -f -c 'source "$1"; _rc_ssh cat; read -r x; print -r -- "left:$x"' _ "$_lib" > "$_zt/out" 2> "$_zt/err"
_assert_eq "$(<$_zt/out)" "left:typed" "stdin: ssh doesn't read the terminal"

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
0c61ee1a	probe-wait	blocked	background	$_pt	project-tools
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
# answers the fetch with $FAKE_FETCH_JUNK (a login profile's chatter), the home
# sentinel, /home/gareth and $FAKE_JSON (default the fixture) — the first fetch with
# $FAKE_JSON_FIRST if that is set — unless $FAKE_FETCH_RC is set; any other script
# prints $FAKE_OUT / $FAKE_ERR and exits $FAKE_RC
print -r -- '#!/bin/sh
for a; do last=$a; done
eval "set -- $last"
printf "%s\n" "$3" >> '"$_zt"'/scripts
case "$3" in
  *"agents --json --all"*)
    [ -n "$FAKE_FETCH_ERR" ] && printf "%s\n" "$FAKE_FETCH_ERR" >&2
    [ -n "$FAKE_FETCH_RC" ] && exit "$FAKE_FETCH_RC"
    [ -n "$FAKE_FETCH_JUNK" ] && printf "%s\n" "$FAKE_FETCH_JUNK"
    if [ -n "$FAKE_JSON_FIRST" ] && [ ! -e '"$_zt"'/fetched ]; then
      : > '"$_zt"'/fetched
      printf "%s\n" @@rc-home@@ /home/gareth; cat "$FAKE_JSON_FIRST"; exit 0
    fi
    printf "%s\n" @@rc-home@@ /home/gareth; cat "${FAKE_JSON:-'"$_fixture"'}" ;;
  *)
    [ -n "$FAKE_EXEC" ] && exec bash -lc "$3"
    [ -n "$FAKE_OUT" ] && printf "%s\n" "$FAKE_OUT"
    [ -n "$FAKE_ERR" ] && printf "%s\n" "$FAKE_ERR" >&2
    exit "${FAKE_RC:-0}" ;;
esac' > "$_zt/sbin/ssh"
# fake kitten and kitty: `@ ls` (noted in $_zt/kitten-ls) answers $FAKE_LS, or fails
# (kitty not reachable) if it is empty; any other call is recorded in $_zt/kitten, one
# line a call, each argument followed by a tab; launch prints window id $FAKE_WID (42)
for k in kitten kitty; do
  print -r -- '#!/bin/sh
if [ "$2" = ls ]; then
  echo ls >> '"$_zt"'/kitten-ls
  [ -n "$FAKE_LS" ] && { printf "%s\n" "$FAKE_LS"; exit 0; }
  exit 1
fi
printf "%s\t" "$@" >> '"$_zt"'/kitten; echo >> '"$_zt"'/kitten
[ "$2" = launch ] && echo "${FAKE_WID:-42}"
exit 0' > "$_zt/sbin/$k"
done
# with $FAKE_EXEC, the fake ssh runs other scripts with bash (minus login profiles)
# and this fake claude, which records its argv (NUL-separated) and directory and
# says it backgrounded session $FAKE_NEW_ID (default 0902624f, in the fixture) named
# -n's NAME or $FAKE_AUTO_NAME, followed by $FAKE_SUFFIX; with $FAKE_CLAUDE_RC it
# prints a line and exits with that status instead
cp "$_zt/bin/bash" "$_zt/sbin/bash"
print -r -- '#!/bin/sh
for a; do printf "%s\0" "$a" >> '"$_zt"'/argv; done
pwd > '"$_zt"'/pwd
[ -n "$FAKE_CLAUDE_RC" ] && { echo "claude said: bad flag"; exit "$FAKE_CLAUDE_RC"; }
name=${FAKE_AUTO_NAME:-auto-named}
while [ $# -gt 0 ]; do [ "$1" = -n ] && name=$2; shift; done
printf "backgrounded · %s · %s%s\n" "${FAKE_NEW_ID:-0902624f}" "$name" "$FAKE_SUFFIX"
printf "%s\n" "  claude attach <id>   attach" "  claude logs <id>     logs"' > "$_zt/sbin/claude"
# fake fzf: records that it ran (and its arguments), and picks the first line
# containing $FAKE_PICK
print -r -- '#!/bin/sh
printf "%s\n" "$*" > '"$_zt"'/fzf-ran
grep -F -- "$FAKE_PICK" | head -n 1' > "$_zt/sbin/fzf"
chmod +x "$_zt/sbin/"*

# runs bin/remote-claude ARGS in a clean zsh; stdout to $_zt/out, stderr to $_zt/err,
# rc in $rc, the remote scripts it ran (one per line) in $_zt/scripts
# (in $_cwd if set, with $_sssh for the ssh program if set; kitten calls in $_zt/kitten,
# the fake claude's argv in $_zt/argv)
_srun() {
  : > "$_zt/scripts"; : > "$_zt/kitten"; : > "$_zt/argv"; : > "$_zt/sleeps"; : > "$_zt/kitten-ls"
  rm -f "$_zt/pwd" "$_zt/fzf-ran" "$_zt/fetched"
  ( cd "${_cwd:-.}" &&
    HOME=$_home KITTY_LISTEN_ON= KITTY_WINDOW_ID=${_kwid-1} PATH="$_zt/sbin:$PATH" REMOTE_CLAUDE_SSH=${_sssh:-$_zt/sbin/ssh} \
      zsh -f "$_rc" "$@" > "$_zt/out" 2> "$_zt/err" < /dev/null )
  rc=$?
}
_fetch_script='printf "%s\n" "@@rc-home@@" "$HOME"; claude agents --json --all'
_line() { grep -F -- "$1" "$_zt/out" }

unset FAKE_LS
_srun ls
_assert_eq "$rc" 0 "ls: exits 0"
_assert_eq "$(wc -l < $_zt/out | tr -d ' ')" 6 "ls: a row per session"
[[ $(_line probe-ask) == $'\033[1;31m!\033[0m'* ]] && _pass "ls: the blocked row starts with the red !" || _fail "ls: blocked row: $(_line probe-ask | od -c | head -2)"
[[ $(_line probe-exit) == $'\033[2m◦\033[0m'* ]] && _pass "ls: the exited row starts with a dim ◦" || _fail "ls: exited row: $(_line probe-exit)"
[[ $(_line probe-work) == $'\033[33m…\033[0m'* ]] && _pass "ls: the working row starts with …" || _fail "ls: working row: $(_line probe-work)"
_assert_contains "$(_line probe-int)" interactive "ls: the interactive row says interactive"
[[ $(_line probe-wait) == $'\033[1;31m!\033[0m'* ]] && _pass "ls: a blocked session with status idle also starts with the red !" || _fail "ls: blocked+idle row: $(_line probe-wait | od -c | head -2)"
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

# --- bin/remote-claude: attach, new and the picker ---
# a fake sleep that records the 0.5 s steps and skips them, so the wait is quick
mkdir -p "$_zt/fast"
print -r -- '#!/bin/sh
[ "$1" = 0.5 ] && { echo "$1" >> '"$_zt"'/sleeps; exit 0; }
exec /bin/sleep "$@"' > "$_zt/fast/sleep"
chmod +x "$_zt/fast/sleep"
_q() { zsh -f -c 'source "$1"; _rc_q "$2"' _ "$_lib" "$1" }
_lh=/home/gareth/github.com/garethrowlands/project-tools
# the tail every attach launch ends with: the session's window over kitten ssh
_tail() {  # LAPTOP_CWD ID
  print -r -- "kitten	ssh	--kitten	forward_remote_control=no	-t	demi	bash	-lc	$(_q "cd $(_q "$1") && claude attach $(_q "$2")")	"
}
_tab_ls() {  # TITLE: kitty has a tab with that title and a plain window
  print -r -- '[{"tabs":[{"id":1,"title":"'"$1"'","windows":[{"id":5,"user_vars":{}}]}]}]'
}

export FAKE_LS=$(_tab_ls project-tools)
_srun attach probe-work
_assert_eq "$rc" 0 "attach: exits 0"
_assert_eq "$(sed -n 1p $_zt/kitten)" "@	launch	--type=window	--match	title:^project-tools\$	--var=remote_claude=0902624f	--cwd=$_pt	$(_tail $_lh 0902624f)" \
  "attach: opens in the project's tab without forwarding"
_assert_not_contains "$(<$_zt/kitten)" "	--title" "attach: ... with no --title"
_assert_eq "$(sed -n 1p $_zt/scripts)" "$_fetch_script" "attach: ... after one fetch"
_assert_eq "$(wc -l < $_zt/scripts | tr -d ' ')" 1 "attach: ... and no other remote call"

_srun attach probe-wt
_assert_eq "$(sed -n 1p $_zt/kitten)" "@	launch	--type=window	--match	title:^project-tools\$	--var=remote_claude=69112a11	--cwd=$_pt	$(_tail $_lh/.claude/worktrees/probe-wt 69112a11)" \
  "attach: a worktree session goes to its repo's tab"

export FAKE_LS=$(_tab_ls other)
_srun attach probe-wo
_assert_eq "$(sed -n 1p $_zt/kitten)" "@	launch	--type=tab	--tab-title=project-tools	--location=by-title	--var=remote_claude=0902624f	--cwd=$_pt	$(_tail $_lh 0902624f)" \
  "attach: with no tab for the project, the window is made as that tab (by prefix)"

print -r -- '[{"id":"abcd1234","name":"dotty","kind":"background","pid":1,"state":"working","cwd":"/home/gareth/github.com/o/my.repo+x"}]' > "$_zt/dot.json"
export FAKE_LS=$(_tab_ls my.repo+x)
FAKE_JSON=$_zt/dot.json _srun attach dotty
_assert_eq "$(sed -n 1p $_zt/kitten)" "@	launch	--type=window	--match	title:^my\\.repo\\+x\$	--var=remote_claude=abcd1234	$(_tail /home/gareth/github.com/o/my.repo+x abcd1234)" \
  "attach: a project not on the Mac: tab by folder name, regex-escaped, no --cwd"

export FAKE_LS='[{"tabs":[{"id":1,"title":"project-tools","windows":[{"id":5,"user_vars":{}},{"id":6,"user_vars":{"remote_claude":"0902624f"}}]}]}]'
_srun attach probe-work
_assert_eq "$rc:$(<$_zt/kitten)" "0:@	focus-window	--match	var:remote_claude=0902624f	" "attach: an open window is focused, not duplicated"

export FAKE_LS=$(_tab_ls project-tools)
_srun attach probe-exit
_assert_eq "$rc" 1 "attach: an exited session is refused"
_assert_contains "$(<$_zt/err)" 'probe-exit exited; `remote-claude rm probe-exit` to remove it' "attach: ... saying how to remove it"
_assert_eq "$(<$_zt/kitten)" "" "attach: ... with no window"

_srun attach probe-int
_assert_eq "$rc" 1 "attach: an interactive session is refused"
_assert_contains "$(<$_zt/err)" "interactive session" "attach: ... saying so"

_srun attach
_assert_eq "$rc" 64 "attach: no name is a usage error"

FAKE_FETCH_RC=255 _sssh=$_zt/ssh-down _srun attach probe-work
_assert_eq "$rc:$(<$_zt/kitten)" "2:" "attach: a sleeping laptop fails with no window"

# --- final review fixes: attach ---
export FAKE_LS=$(_tab_ls project-tools)
_srun attach probe-work
_assert_eq "$(sed -n 2p $_zt/kitten)" "@	focus-window	--match	id:42	" "attach: into an existing tab, the new window is focused (launch doesn't switch tabs)"
_assert_eq "$(<$_zt/out)" "" "attach: ... with nothing on stdout"
export FAKE_LS=$(_tab_ls other)
FAKE_WID=7 _srun attach probe-work
_assert_eq "$(sed -n 2p $_zt/kitten)" "@	focus-window	--match	id:7	" "attach: a new tab's window is focused too"

export FAKE_LS=$(_tab_ls project-tools)
FAKE_FETCH_JUNK=$'Welcome to Ubuntu\n/home/someone-else' _srun attach probe-work
_assert_contains "$(sed -n 1p $_zt/kitten)" "	--cwd=$_pt	" "fetch: a login profile's output before it doesn't break the path mapping"
FAKE_FETCH_JUNK='Welcome to Ubuntu' _srun ls --json
_assert_eq "$(<$_zt/out)" "$(<$_fixture)" "fetch: ... nor the JSON"

export FAKE_LS='[{"tabs":[{"id":1,"title":"project-tools","windows":[{"id":6,"user_vars":{"remote_claude":"0902624f"}}]}]}]'
_kwid= _srun ls
_assert_eq "$rc:$(<$_zt/kitten-ls)" "0:" "ls: outside kitty, kitty isn't asked (it would stall)"
_assert_not_contains "$(<$_zt/out)" "⇄" "ls: ... and nothing is marked attached"
_kwid= _srun attach probe-work
_assert_eq "$rc" 1 "attach: outside kitty fails"
_assert_contains "$(<$_zt/err)" "attach needs kitty" "attach: ... saying it needs kitty"
_assert_eq "$(<$_zt/scripts)$(<$_zt/kitten)$(<$_zt/kitten-ls)" "" "attach: ... before any remote call or kitty call"

# right after `new --no-window` a live session is briefly listed without a pid
export FAKE_LS=$(_tab_ls project-tools)
jq --argjson t $(( $(date +%s) * 1000 )) \
  'map(if .id == "0902624f" then del(.pid, .status) | .startedAt = $t else . end)' "$_fixture" > "$_zt/fresh.json"
PATH=$_zt/fast:$PATH FAKE_JSON_FIRST=$_zt/fresh.json _srun attach probe-work
_assert_eq "$rc" 0 "attach: a just-started session listed without a pid: exits 0"
_assert_contains "$(<$_zt/kitten)" "--var=remote_claude=0902624f" "attach: ... and attaches once it has one"
_assert_eq "$(grep -c 'agents --json --all' $_zt/scripts):$(grep -c . $_zt/sleeps)" "2:1" "attach: ... after one 0.5 s step and fetching again"
PATH=$_zt/fast:$PATH FAKE_JSON=$_zt/fresh.json _srun attach probe-work
_assert_eq "$rc:$(<$_zt/kitten)" "1:" "attach: a just-started session that never gets a pid is refused"
_assert_contains "$(<$_zt/err)" "probe-work exited" "attach: ... as exited"
_assert_eq "$(grep -c . $_zt/sleeps)" 6 "attach: ... after six 0.5 s steps"
PATH=$_zt/fast:$PATH _srun attach probe-exit
_assert_eq "$rc:$(grep -c . $_zt/sleeps):$(grep -c 'agents --json --all' $_zt/scripts)" "1:0:1" "attach: a session that exited long ago is refused without waiting"

# new
export FAKE_EXEC=1
_brief="fix it; don't \$(break)"
_cwd=$_pt _srun new -n fix-tabs "$_brief"
_assert_eq "$rc" 0 "new: exits 0"
printf '%s\0' --bg --remote-control -n fix-tabs "$_brief" > "$_zt/want"
cmp -s "$_zt/argv" "$_zt/want" && _pass "new: starts in the project with the brief as one argument" \
  || _fail "new: claude got $(tr '\0' '|' < "$_zt/argv")"
_assert_eq "$(<$_zt/pwd)" "$_pt" "new: ... in the project's directory on the laptop"
_assert_contains "$(<$_zt/out)" "0902624f" "new: prints the id"
_assert_contains "$(<$_zt/out)" "fix-tabs" "new: ... and the name"
_assert_contains "$(<$_zt/kitten)" "--var=remote_claude=0902624f" "new: ... then attaches it"
_assert_contains "$(<$_zt/kitten)" "forward_remote_control=no" "new: ... without forwarding"

# right after `claude --bg`, agents --json lists the new session without a pid
jq 'map(if .id == "0902624f" then del(.pid, .status) else . end)' "$_fixture" > "$_zt/nopid.json"
FAKE_JSON_FIRST=$_zt/nopid.json _cwd=$_pt _srun new -n fix-tabs
_assert_eq "$rc" 0 "new: a session listed at first without a pid: exits 0"
_assert_contains "$(<$_zt/kitten)" "--var=remote_claude=0902624f" "new: ... and attaches it once it has one"
_assert_eq "$(grep -c 'agents --json --all' $_zt/scripts)" 2 "new: ... after fetching again"
_assert_eq "$(<$_zt/err)" "" "new: ... with nothing on stderr"

PATH=$_zt/fast:$PATH FAKE_JSON=$_zt/nopid.json _cwd=$_pt _srun new -n fix-tabs
_assert_eq "$rc" 0 "new: a session that never gets a pid: exits 0 (it did start)"
_assert_contains "$(<$_zt/err)" "started; attach with: remote-claude attach 0902624f" "new: ... saying how to attach it"
_assert_eq "$(<$_zt/kitten)" "" "new: ... with no window"
_assert_contains "$(<$_zt/out)" "0902624f" "new: ... after printing the id"
_assert_eq "$(grep -c . $_zt/sleeps)" 20 "new: ... after re-checking 20 times, 0.5 s apart"
_assert_eq "$(grep -c 'agents --json --all' $_zt/scripts)" 21 "new: ... fetching after each step"

_cwd=$_pt _srun new -n fix-tabs -w
printf '%s\0' --bg --remote-control -n fix-tabs -w fix-tabs > "$_zt/want"
cmp -s "$_zt/argv" "$_zt/want" && _pass "new: -w names the worktree after the session" \
  || _fail "new: -w: claude got $(tr '\0' '|' < "$_zt/argv")"

_cwd=$_pt _srun new -w
_assert_eq "$rc:$(<$_zt/scripts)" "64:" "new: -w without -n is a usage error"

_srun new -p "$_home/github.com/o/r"
_assert_eq "$rc" 4 "new: a project missing on demi exits 4"
_assert_contains "$(<$_zt/err)" "no github.com/o/r on demi" "new: ... saying so"
_assert_eq "$(<$_zt/kitten)" "" "new: ... with no window"
_assert_eq "$(<$_zt/argv)" "" "new: ... and no claude"

_cwd=$_pt _srun new --no-window
_assert_eq "$rc:$(<$_zt/kitten)" "0:" "new: --no-window opens nothing"
_assert_contains "$(<$_zt/out)" "0902624f" "new: --no-window prints the id"
_assert_contains "$(<$_zt/out)" "auto-named" "new: without -n, prints the name claude chose"
printf '%s\0' --bg --remote-control > "$_zt/want"
cmp -s "$_zt/argv" "$_zt/want" && _pass "new: without -n or a brief, just --bg --remote-control" \
  || _fail "new: bare: claude got $(tr '\0' '|' < "$_zt/argv")"
_assert_eq "$(grep -c . $_zt/scripts)" 1 "new: --no-window makes one remote call"

_srun new -p project-tools --no-window
_assert_eq "$rc:$(<$_zt/pwd)" "0:$_pt" "new: -p takes a repo name under ~/github.com"

git -C "$_pt" -c user.name=t -c user.email=t commit -q --allow-empty -m init
git -C "$_pt" worktree add -q "$_zt/wt" 2>/dev/null
_cwd=$_zt/wt _srun new --no-window
_assert_eq "$rc:$(<$_zt/pwd)" "0:$_pt" "new: from a Mac worktree, starts in its main worktree's project"

_cwd=$_zt/sbin _srun new --no-window
[[ $rc != 0 && -z "$(<$_zt/scripts)" ]] && _pass "new: outside a git repo with no -p is refused" || _fail "new: no repo: rc $rc"
_assert_contains "$(<$_zt/err)" "-p" "new: ... suggesting -p"

_srun new -p /opt/x --no-window
[[ $rc != 0 && -z "$(<$_zt/scripts)" ]] && _pass "new: a project outside HOME is refused" || _fail "new: outside HOME: rc $rc"

# --- final review fixes: new ---
FAKE_CLAUDE_RC=2 _cwd=$_pt _srun new -n fix-tabs
_assert_eq "$rc" 2 "new: claude failing: its status"
_assert_contains "$(<$_zt/err)" "claude said: bad flag" "new: ... and its output, on stderr"
_assert_not_contains "$(<$_zt/out)" "id:" "new: ... and no id"

_cwd=$_pt _srun new -n fix-tabs
_assert_eq "$(grep -c . $_zt/out)" 3 "new: prints the id and name lines only (attach adds nothing on stdout)"

_cwd=$_pt _srun new -n "fix (tabs)" --no-window
_assert_eq "$(_line 'remote control:')" "remote control: fix (tabs)" "new: -n NAME with parentheses is printed whole"
_assert_eq "$(_line 'name:')" "name:           fix (tabs)" "new: ... on the name line too"
FAKE_SUFFIX=' (idle — send a prompt to start)' _cwd=$_pt _srun new -n "fix (tabs)" --no-window
_assert_eq "$(_line 'remote control:')" "remote control: fix (tabs)" "new: -n NAME is printed as given, whatever claude adds"
FAKE_SUFFIX=' (idle — send a prompt to start)' _cwd=$_pt _srun new --no-window
_assert_eq "$(_line 'remote control:')" "remote control: auto-named" "new: an auto name loses claude's idle suffix"
FAKE_AUTO_NAME='fix (tabs)' _cwd=$_pt _srun new --no-window
_assert_eq "$(_line 'remote control:')" "remote control: fix (tabs)" "new: ... but keeps parentheses of its own"

FAKE_FETCH_RC=255 FAKE_FETCH_ERR='ssh: connect to host demi port 22: Operation timed out' _cwd=$_pt _srun new -n fix-tabs
_assert_eq "$rc" 0 "new: the fetch failing after the start: exits 0 (it did start)"
_assert_contains "$(<$_zt/err)" "demi isn't answering" "new: ... with ssh's message"
_assert_contains "$(<$_zt/err)" "started; attach with: remote-claude attach 0902624f" "new: ... then how to attach it"
_assert_eq "$(<$_zt/kitten)" "" "new: ... with no window"

_kwid= _cwd=$_pt _srun new -n fix-tabs
_assert_eq "$rc:$(<$_zt/kitten)$(<$_zt/kitten-ls)" "0:" "new: outside kitty, starts it with no window"
_assert_contains "$(<$_zt/err)" "started; attach with: remote-claude attach 0902624f" "new: ... saying how to attach it"
_assert_eq "$(grep -c 'agents --json --all' $_zt/scripts)" 0 "new: ... without waiting for it"
unset FAKE_EXEC

# picker: needs a tty on stdin and stdout, which `script` gives it
_prun() {
  : > "$_zt/scripts"; : > "$_zt/kitten"; rm -f "$_zt/fzf-ran"
  HOME=$_home KITTY_LISTEN_ON= KITTY_WINDOW_ID=${_kwid-1} PATH="$_zt/sbin:$PATH" REMOTE_CLAUDE_SSH=${_sssh:-$_zt/sbin/ssh} \
    script -q /dev/null zsh -f "$_rc" > "$_zt/out" 2>&1 < /dev/null
  rc=$?
}
_sssh=$_zt/ssh-down _prun
_assert_eq "$rc" 2 "picker: a sleeping laptop fails before fzf"
[[ -e $_zt/fzf-ran ]] && _fail "picker: fzf was run" || _pass "picker: ... fzf never run"
_assert_contains "$(<$_zt/out)" "demi isn't answering" "picker: ... with the message"

FAKE_PICK=probe-wait _prun
_assert_eq "$rc" 0 "picker: exits 0"
_assert_contains "$(<$_zt/fzf-ran)" "--ansi" "picker: fzf runs with --ansi"
_assert_contains "$(<$_zt/kitten)" "--var=remote_claude=0c61ee1a" "picker: Enter attaches the chosen session"

FAKE_PICK=nothing-matches _prun
_assert_eq "$rc:$(<$_zt/kitten)" "0:" "picker: nothing chosen attaches nothing"

_kwid= FAKE_PICK=probe-wait _prun
_assert_eq "$rc" 1 "picker: outside kitty fails"
_assert_contains "$(<$_zt/out)" "attach needs kitty" "picker: ... saying it needs kitty"
[[ -e $_zt/fzf-ran ]] && _fail "picker: outside kitty, fzf was run" || _pass "picker: ... before fzf"
unset FAKE_LS

rm -rf "$_zt"
if (( _failures == 0 )); then print "\nAll tests passed."; else print "\n$_failures test(s) failed."; exit 1; fi
