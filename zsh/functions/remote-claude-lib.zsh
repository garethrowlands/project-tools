# Helpers for bin/remote-claude: quoting for the remote shell and the ssh runner.
# A remote script is run as `bash -lc '<script>'`, so it is parsed twice on demi
# (by the login shell sshd starts, then by bash -c): every argument in it is
# single-quoted with _rc_cmd, and the script itself with _rc_q.

# prints STRING single-quoted for a POSIX shell
_rc_q() {
  local q=\'
  print -r -- "$q${1//$q/$q\\$q$q}$q"
}

# prints the words, each single-quoted, as one shell command line
_rc_cmd() {
  local w q=\'; local -a out
  for w; do out+=("$q${w//$q/$q\\$q$q}$q"); done
  print -r -- "${(j: :)out}"
}

# runs SCRIPT on $REMOTE_CLAUDE_HOST (default demi) with stdout passed through.
# 3: Tailscale wants a fresh login (URL on stderr); 2: demi isn't answering;
# otherwise the remote exit status, with the remote stderr passed through.
# $REMOTE_CLAUDE_SSH overrides the ssh program.
_rc_ssh() {
  local err url pid rc
  err=$(mktemp "${TMPDIR:-/tmp}/remote-claude-ssh-XXXXXX") || return 1
  # stdin passed explicitly: a background job's would otherwise be /dev/null
  ${REMOTE_CLAUDE_SSH:-ssh} -o ConnectTimeout=8 -o ServerAliveInterval=15 -T \
    "${REMOTE_CLAUDE_HOST:-demi}" "bash -lc $(_rc_q "$1")" <&0 2> "$err" &
  pid=$!
  setopt localoptions localtraps
  # a background job ignores ^C, so take ssh down with us
  trap 'kill $pid 2>/dev/null; wait $pid 2>/dev/null; rm -f "$err"; return 130' INT TERM HUP
  while kill -0 $pid 2>/dev/null; do
    if grep -q 'requires an additional check' "$err"; then
      kill $pid 2>/dev/null; wait $pid 2>/dev/null
      break
    fi
    sleep 0.2
  done
  wait $pid; rc=$?
  if grep -q 'requires an additional check' "$err"; then
    url=$(grep -oE 'https://[^[:space:]]+' "$err" | head -n 1)
    print -ru2 -- "demi wants a fresh Tailscale login: $url"
    rc=3
  elif (( rc == 255 )) && grep -qE '^ssh: (connect to host|Could not resolve hostname)|timed out' "$err"; then
    print -ru2 -- "demi isn't answering"
    rc=2
  else
    cat "$err" >&2
  fi
  rm -f "$err"
  return rc
}
