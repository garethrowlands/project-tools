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
# 3: Tailscale wants a fresh login (URL on stderr); 2: the host isn't answering;
# otherwise the remote exit status, with the remote stderr passed through.
# $REMOTE_CLAUDE_SSH overrides the ssh program.
_rc_ssh() {
  local err url pid rc host=${REMOTE_CLAUDE_HOST:-demi}
  err=$(mktemp "${TMPDIR:-/tmp}/remote-claude-ssh-XXXXXX") || return 1
  # no remote command reads stdin: </dev/null leaves typeahead for the shell and
  # keeps `remote-claude ls &` from stopping on SIGTTIN. LogLevel=INFO on the command
  # line beats a QUIET or ERROR in ssh_config, which would hide Tailscale's check banner
  ${REMOTE_CLAUDE_SSH:-ssh} -o ConnectTimeout=8 -o ServerAliveInterval=15 -o LogLevel=INFO -T \
    "$host" "bash -lc $(_rc_q "$1")" < /dev/null 2> "$err" &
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
  # already reaped if the check banner stopped it (zsh would say it's no child)
  wait $pid 2>/dev/null; rc=$?
  if grep -q 'requires an additional check' "$err"; then
    url=$(grep -oE 'https://[^[:space:]]+' "$err" | head -n 1)
    print -ru2 -- "$host wants a fresh Tailscale login: $url"
    rc=3
  elif (( rc == 255 )) && grep -qE '^ssh: (connect to host|Could not resolve hostname)|timed out' "$err"; then
    print -ru2 -- "$host isn't answering"
    rc=2
  else
    cat "$err" >&2
  fi
  rm -f "$err"
  return rc
}

# prints the Mac path for a laptop session's cwd: a worktree under
# .claude/worktrees/ maps to its repo, and LAPTOP_HOME to $HOME; a cwd outside
# LAPTOP_HOME (or with no LAPTOP_HOME) is printed unchanged
_rc_local_path() {  # LAPTOP_CWD LAPTOP_HOME
  local cwd=${1%/.claude/worktrees/*} home=${2%/}
  if [[ -n $home && ( $cwd == "$home" || $cwd == "$home"/* ) ]]; then
    cwd=$HOME${cwd#"$home"}
  fi
  print -r -- "$cwd"
}

# prints one TSV line per session in JSON (`claude agents --json --all`):
# id (- for interactive), name, state, kind, Mac project path, project label.
# A background session with no pid has exited; blocked is blocked whatever the
# status (blocked + idle is a session waiting for its first prompt, or one that
# finished and asked you to act: the two can't be told apart); an interactive one
# has only a status. Exits non-zero
# if JSON doesn't parse. Needs project.zsh.
_rc_rows() {  # JSON LAPTOP_HOME
  local id name state kind cwd dir tsv
  tsv=$(jq -r '.[] |
    (if .kind == "background" and .pid == null then "exited"
     elif .kind == "interactive" and .state == null then
       ({busy: "working", waiting: "blocked"}[.status // ""] // "idle")
     else .state // "idle" end) as $state |
    [.id // "-", .name // "", $state, .kind // "", .cwd // ""] | @tsv' <<< "$1") || return
  [[ -n $tsv ]] || return 0
  # a doubled tab in IFS isn't whitespace to zsh, so empty fields keep their place
  print -r -- "$tsv" | while IFS=$'\t\t' read -r id name state kind cwd; do
    dir=$(_rc_local_path "$cwd" "$2")
    print -r -- "$id"$'\t'"$name"$'\t'"$state"$'\t'"$kind"$'\t'"$dir"$'\t'"$(_project_tab_name "$dir")"
  done
}

# prints the id of the one session in JSON whose id or name is QUERY or, without
# --exact, whose name starts with QUERY (an exact name, an interactive session's
# too, wins over prefixes).
# Otherwise exits 1 saying why on stderr; interactive sessions (no id) never match.
_rc_resolve() {  # JSON QUERY [--exact]
  local q=$2 prefix=true interactive
  local -a hits
  [[ ${3:-} == --exact ]] && prefix=false
  if [[ -z $q ]]; then
    print -ru2 -- "no session matching ''"
    return 1
  fi
  hits=( ${(f)"$(jq -r --arg q "$q" --argjson prefix $prefix '
    . as $all | [.[] | select(.id != null)] |
    map(select(.id == $q or .name == $q)) as $exact |
    if ($exact | length) > 0 then $exact
    elif any($all[]; .id == null and .name == $q) then []
    elif $prefix then map(select(.name // "" | startswith($q)))
    else [] end | .[] | "\(.id)\t\(.name)"' <<< "$1")"} )
  if (( ${#hits} == 1 )); then
    print -r -- "${hits[1]%%$'\t'*}"
    return 0
  fi
  if (( ${#hits} > 1 )); then
    print -ru2 -- "'$q' matches several sessions:"
    print -rlu2 -- "${hits[@]#*$'\t'}"
    return 1
  fi
  interactive=$(jq -r --arg q "$q" 'first(.[] | select(.id == null and .name == $q) | .name) // empty' <<< "$1")
  if [[ -n $interactive ]]; then
    print -ru2 -- "$interactive is an interactive session; attach it where it was started"
  else
    print -ru2 -- "no session matching '$q'"
  fi
  return 1
}
