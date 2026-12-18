#!/usr/bin/env zsh
# Tests for the Claude agent-state side of the window switcher, and for
# saving the windows as a session: the real zsh/bin/window-list,
# zsh/bin/next-agent and zsh/bin/save-session, run against a fake kitty (canned
# `@ ls`, records every call) and a fake claude (canned `agents --json` per
# config dir) on PATH, with a temp $HOME. Needs neither kitty nor Claude Code.
#
#   zsh zsh/functions/window-tests.zsh
#
# Exits 1 if any test fails.

ROOT=${0:A:h:h:h}
T=$(mktemp -d)
trap 'rm -rf $T' EXIT
fail=0

ok()  { print -r "PASS $1" }
bad() { print -r "FAIL $1"; fail=1 }
is()  { [[ $2 == "$3" ]] && ok $1 || bad "$1: got ${(q+)2}, want ${(q+)3}" }

mkdir -p $T/bin $T/home/.claude $T/home/.claude-k
# what makes a directory a config dir: Claude Code's own files in it
touch $T/home/.claude/.claude.json $T/home/.claude-k/settings.json
print -r -- '#!/bin/zsh
print -r -- "$*" >> '$T'/kitty.calls
if [[ "$*" == "@ ls --match state:overlay_parent" ]]; then
  [[ -s '$T'/parent.json ]] && cat '$T'/parent.json
elif [[ $1 == @ && $2 == ls ]]; then
  cat '$T'/ls.json
elif [[ "$1 $2 $3 $4" == "@ action save_as_session --save-only" ]]; then
  cp '$T'/saved.session $5
fi
return 0' >| $T/bin/kitty
chmod +x $T/bin/kitty
print -r -- '#!/bin/zsh
[[ -s '$T'/ps.out ]] && cat '$T'/ps.out
return 0' >| $T/bin/ps
chmod +x $T/bin/ps
# claude: `agents --json` prints the canned listing for $CLAUDE_CONFIG_DIR, if any
mkdir -p $T/agents
print -r -- '#!/bin/zsh
print -r -- "$CLAUDE_CONFIG_DIR" >> '$T'/claude.calls
[[ "$1 $2" == "agents --json" ]] && [[ -f '$T'/agents/${CLAUDE_CONFIG_DIR:t}.json ]] && cat '$T'/agents/${CLAUDE_CONFIG_DIR:t}.json
return 0' >| $T/bin/claude
chmod +x $T/bin/claude

# agent PID SESSION_ID STATUS [CONFIG_DIR] — adds a live session to that config
# dir's `claude agents --json` listing
agent() {
  local f=$T/agents/${4:-.claude}.json
  [[ -s $f ]] || print -r -- '[]' >| $f
  jq --argjson pid $1 --arg sid $2 --arg s $3 '. + [{pid: $pid, cwd: "/p", kind: "interactive", sessionId: $sid, name: "slug-\($pid)", status: $s, startedAt: 0}]' $f >| $f.tmp && mv $f.tmp $f
}

# windows ACTIVE_ID SPEC... — writes `kitty @ ls` for one focused OS window with
# one tab "proj"; each SPEC is ID:PROC:CWD_BASENAME:AGENT_STATE[:AGENT_TITLE[:AGENT_HINT[:REMOTE_CLAUDE]]] (pid is
# 100 + ID, an empty AGENT_STATE means no user var, and AGENT_TITLE, AGENT_HINT and REMOTE_CLAUDE, if
# there, are the window's agent_title, agent_hint and remote_claude user vars; no colons in them). ACTIVE_ID is the window next-agent's
# overlay covers; the overlay itself (id 99, is_self) is the tab's active window.
windows() {
  local active=$1; shift
  print -rl -- "$@" | jq -R --argjson active $active '
    split(":") | (.[0] | tonumber) as $id |
    {id: $id, title: "t", is_self: false, is_focused: false, is_active: false,
     user_vars: ((if .[3] == "" then {} else {agent_state: .[3]} end) + (if (.[4] // "") == "" then {} else {agent_title: .[4]} end) + (if (.[5] // "") == "" then {} else {agent_hint: .[5]} end) + (if (.[6] // "") == "" then {} else {remote_claude: .[6]} end)),
     foreground_processes: [{pid: (100 + $id), cwd: "/p/\(.[2])", cmdline: ["/usr/local/bin/\(.[1])"]}]}
  ' | jq -s '. + [{id: 99, title: "next-agent", is_self: true, is_focused: true, is_active: true, user_vars: {},
                   foreground_processes: [{pid: 199, cwd: "/p", cmdline: ["zsh"]}]}] |
             [{is_focused: true, tabs: [{id: 1, title: "proj", title_overridden: true, is_focused: true, is_active: true, windows: .}]}]' >| $T/ls.json
  jq --argjson active $active '.[0].tabs[0].windows |= map(select(.id == $active))' $T/ls.json >| $T/parent.json
}

# zsh -f: the user's ~/.zshenv would put the real kitty back first on PATH
list() {
  : >| $T/order
  HOME=$T/home PATH=$T/bin:$PATH WINDOW_CURRENT_ID=$1 zsh -f $ROOT/zsh/bin/window-list $T/closed $T/order \
    | sed $'s/\033\\[[0-9;]*m//g'
}
# a row's label, the padding between its name and project squeezed to one space
row() { print -r -- "$LIST" | awk -F'\t' -v id=$1 '$1 == id {print $2}' | sed 's/\([^ ]\)  */\1 /g' }
# relist — like list, but keeps the order file, as fzf's reload after a close does
relist() {
  HOME=$T/home PATH=$T/bin:$PATH zsh -f $ROOT/zsh/bin/window-list $T/closed $T/order \
    | sed $'s/\033\\[[0-9;]*m//g'
}
ids() { print -r -- "$LIST" | cut -f1 | tr '\n' ' ' }
next_agent() {
  : >| $T/kitty.calls
  HOME=$T/home PATH=$T/bin:$PATH zsh -f $ROOT/zsh/bin/next-agent "$@" >| $T/out
  grep '^@ focus-window' $T/kitty.calls
}

ALL=(1:claude:a:blocked 2:claude:b:working 3:claude:c:done 4:claude:d:idle 5:claude:e: 6:zsh:f:done
     7:claude:g:error 8:claude:h: 9:claude:i:blocked 10:claude:j:background)

# --- window-list: one marker per state, from the agent_state user var
# (kitty/focus_watcher.py); a claude window with no agent_title is "claude" ---

: >| $T/closed
windows 7 $ALL
LIST=$(list 7)
is 'blocked'                                      "$(row 1)" '  ! claude a'
is 'working'                                      "$(row 2)" '  … claude b'
is 'done'                                         "$(row 3)" '  ✓ claude c'
is 'idle has a blank marker'                      "$(row 4)" '    claude d'
is 'no var: no marker'                            "$(row 5)" '    claude e'
is 'a stale var on a window not running claude'   "$(row 6)" '    zsh f'
is 'error'                                        "$(row 7)" '  ✗ claude g'
is 'claude with no agent_title is just claude'    "$(row 8)" '    claude h'
is 'blocked, no title'                            "$(row 9)" '  ! claude i'
is 'background is blank'                          "$(row 10)" '    claude j'
is 'a tab header, then its windows in kitty order'  "$(ids)" 'tab:1 1 2 3 4 5 6 7 8 9 10 '
is 'the tab is a header row'                     "$(row tab:1)" "proj ${(l:8::─:):-}"

# --- window-list: the agent_title user var (kitty/focus_watcher.py) comes first ---

windows 7 11:claude:k:blocked:'fluent modules review' 12:claude:l:working 13:zsh:m::'stale title' 9:claude:i:blocked:'Named by me'
LIST=$(list 7)
is 'agent_title is the name, with the state marker'      "$(row 11)" '  ! fluent modules review k'
is 'no agent_title is just claude'                  "$(row 12)" '  … claude l'
is 'agent_title names a blocked window too'          "$(row 9)"  '  ! Named by me i'
is 'agent_title on a window not running claude is stale' "$(row 13)" '    zsh m'

# --- window-list: a window attached to a remote Claude session (remote-claude
# attach) runs kitten here, and is marked by the remote_claude user var ---

windows 7 15:kitten:o:working:'Fix tabs'::ab12 16:kitten:p::'stale title'
LIST=$(list 7)
is 'a remote_claude window is named by its agent_title'  "$(row 15)" '  … Fix tabs o'
is 'a kitten window without the var is just kitten'      "$(row 16)" '    kitten p'

# --- window-list: agent_hint (from an older watcher) is not shown ---

windows 7 14:claude:n:working::'which service owns it?'
LIST=$(list 7)
is 'a left-over agent_hint is not shown'          "$(row 14)" '  … claude n'
# the tests below use the windows and the list as they were
windows 7 $ALL
LIST=$(list 7)

is 'projects line up after the longest name'     "$(print -r -- "$LIST" | awk -F'\t' '$1 == 6 {print $2}')" '    zsh     f'

# --- window-list: a window that has rung the bell ---

jq '(.[0].tabs[0].windows[] | select(.id == 2 or .id == 6)) |= . + {needs_attention: true}' $T/ls.json >| $T/tmp.json && mv $T/tmp.json $T/ls.json
LIST=$(list 7)
is 'a window with an unseen bell ends in one'    "$(row 6)" '    zsh f 🔔'
is 'the bell follows an agent row too'           "$(row 2)" '  … claude b 🔔'
is 'no bell on a window that has not rung'       "$(row 1)" '  ! claude a'
windows 7 $ALL

# --- window-list: one header per tab, before its windows (the list runs top to bottom,
# as in the tab bar) ---

# two_tabs TITLE ID... — moves those windows to a second tab (id 2) called TITLE
two_tabs() {
  local title=$1; shift
  jq --arg title $title --argjson ids "[${(j:,:)@}]" '
    .[0].tabs[0].windows as $w |
    .[0].tabs[0].windows = [$w[] | select(.id as $i | $ids | index($i) | not)] |
    .[0].tabs += [{id: 2, title: $title, is_focused: false, is_active: false,
                   windows: [$w[] | select(.id as $i | $ids | index($i))]}]
  ' $T/ls.json >| $T/tmp.json && mv $T/tmp.json $T/ls.json
}
windows 1 1:claude:proj: 6:zsh:f: 2:claude:b:working 3:zsh:other:
two_tabs '~/src/some/other' 2 3
LIST=$(list 1)
is 'each tab precedes its own windows'          "$(ids)" 'tab:1 1 6 tab:2 2 3 '
is 'a path for a tab title is cut to its tail'   "$(row tab:2)" "other ${(l:11::─:):-}"
is 'every rule ends where the widest row does'   "$(row tab:1)" "proj ${(l:12::─:):-}"
is 'a window names its project'                  "$(row 2)" '  … claude b'
is 'even when it is only the tab'"'"'s name'     "$(row 3)" '    zsh other'

# closing: the row stays put, dimmed, under its header; a header closes nothing
print -r -- "$LIST" | cut -f1 | sed 's/^closed://' >| $T/order
: >| $T/kitty.calls
HOME=$T/home PATH=$T/bin:$PATH zsh -f $ROOT/zsh/bin/window-list $T/closed $T/order close tab:2
is 'closing a header row does nothing'           "$(grep -c close-window $T/kitty.calls)" '0'
HOME=$T/home PATH=$T/bin:$PATH zsh -f $ROOT/zsh/bin/window-list $T/closed $T/order close 2
HOME=$T/home PATH=$T/bin:$PATH zsh -f $ROOT/zsh/bin/window-list $T/closed $T/order close 3
is 'closing a window asks kitty to'              "$(grep -c close-window $T/kitty.calls)" '2'
jq 'del(.[0].tabs[1])' $T/ls.json >| $T/tmp.json && mv $T/tmp.json $T/ls.json
LIST=$(relist)
is 'a closed tab keeps its header and rows'      "$(ids)" 'tab:1 1 6 tab:2 closed:2 closed:3 '
is 'a closed row keeps its label'                "$(row closed:2)" '  [closed] claude b'
: >| $T/closed

# a tab with no name of its own: kitty shows its active window's title (for a
# claude window, the conversation), so its header is the project instead - of
# its active window, which while the picker is open is the overlay, opened
# with the cwd of the window under it
mkdir -p $T/repos/shop-api/src && git -C $T/repos/shop-api init -q
windows 7 1:claude:a:blocked:'Fix tabs'
jq --arg cwd $T/repos/shop-api/src '.[0].tabs[0] |= (.title = "Fix tabs" | .title_overridden = false
    | .windows |= map(if .id == 99 then .foreground_processes[0].cwd = $cwd else . end))' $T/ls.json >| $T/tmp.json && mv $T/tmp.json $T/ls.json
LIST=$(list 7)
is 'an untitled tab is headed by its project'    "$(row tab:1 | sed 's/ ─*$//')" 'shop-api'
HOME=$T/home PATH=$T/bin:$PATH zsh -f $ROOT/zsh/bin/window-list $T/closed $T/order close 1
is 'a closed window keeps its tab'"'"'s project' "$(cut -f4 $T/closed)" 'shop-api'
: >| $T/closed

# a remote_claude window's closed row says claude too, as its live row's name would
windows 7 15:kitten:o:working:'Fix tabs'::ab12
HOME=$T/home PATH=$T/bin:$PATH zsh -f $ROOT/zsh/bin/window-list $T/closed $T/order close 15
is 'a closed remote_claude window is a claude window' "$(cut -f2 $T/closed | sed $'s/\033\\[[0-9;]*m//g; s/  */ /g')" ' claude o'
: >| $T/closed

windows 1 11:claude:k:unknown 12:claude:l:working
LIST=$(list 1)
is 'a state the picker does not know is blank'   "$(row 11)" '    claude k'

# --- next-agent: reads the agent_state / agent_state_at user vars that
# kitty/focus_watcher.py publishes. Blocked first, then error, then done, most
# recent first within each, cycling; with none of those, the most recently
# focused other claude window. Windows with no state are never ranked ---

# agents ACTIVE_ID SPEC... — each SPEC is ID:PROC:STATE:STATE_AT:LAST_FOCUSED_AT
# (an empty STATE means no user vars). ACTIVE_ID is the window the overlay covers.
agents() {
  local active=$1; shift
  print -rl -- "$@" | jq -R '
    split(":") | (.[0] | tonumber) as $id |
    {id: $id, title: "t", is_self: false, is_focused: false, is_active: false,
     last_focused_at: (.[4] | tonumber),
     user_vars: (if .[2] == "" then {} else {agent_state: .[2], agent_state_at: .[3]} end),
     foreground_processes: [{pid: (100 + $id), cwd: "/p", cmdline: ["/usr/local/bin/\(.[1])"]}]}
  ' | jq -s '. + [{id: 99, title: "next-agent", is_self: true, is_focused: true, is_active: true, user_vars: {},
                   last_focused_at: 9999, foreground_processes: [{pid: 199, cwd: "/p", cmdline: ["zsh"]}]}] |
             [{is_focused: true, tabs: [{id: 1, title: "proj", is_focused: true, is_active: true, windows: .}]}]' >| $T/ls.json
  jq --argjson active $active '.[0].tabs[0].windows |= map(select(.id == $active))' $T/ls.json >| $T/parent.json
}

# queue, most pressing first: blocked 2 (newer) 1, error 3, done 5 (newer) 4
A=(1:claude:blocked:100:10 2:claude:blocked:300:20 3:claude:error:200:30 4:claude:done:250:40
   5:claude:done:400:50 6:zsh:::0 7:claude:idle:50:900 8:claude:working:60:500 9:claude::0:800)
agents 7 $A
is 'from elsewhere: the newest blocked agent'    "$(next_agent)" '@ focus-window --match id:2'
agents 2 $A
is 'next: the older blocked agent'               "$(next_agent)" '@ focus-window --match id:1'
agents 1 $A
is 'then the error agent, above done'            "$(next_agent)" '@ focus-window --match id:3'
agents 3 $A
is 'then the newest done agent'                  "$(next_agent)" '@ focus-window --match id:5'
agents 5 $A
is 'then the older done agent'                   "$(next_agent)" '@ focus-window --match id:4'
agents 4 $A
is 'from the last: wraps round'                  "$(next_agent)" '@ focus-window --match id:2'
agents 7 $A
is '--prev from elsewhere: the last in the queue' "$(next_agent --prev)" '@ focus-window --match id:4'
agents 2 $A
is '--prev from the first: wraps to the last'    "$(next_agent --prev)" '@ focus-window --match id:4'
agents 3 $A
is '--prev steps back through the queue'         "$(next_agent --prev)" '@ focus-window --match id:1'

# nothing needs you: the most recently focused other claude window, including
# ones with no state; --prev the least recent. Window 6 is a shell.
Q=(7:claude:idle:50:900 8:claude:working:60:500 9:claude::0:800 10:claude:idle:70:300 6:zsh:::950)
agents 7 $Q
is 'none needs you: the most recently focused'   "$(next_agent)" '@ focus-window --match id:9'
is 'none needs you: nothing printed'             "$(<$T/out)" ''
agents 9 $Q
is 'and back again: it toggles'                  "$(next_agent)" '@ focus-window --match id:7'
agents 7 $Q
is 'none needs you, --prev: the least recent'    "$(next_agent --prev)" '@ focus-window --match id:10'
agents 6 $Q
is 'from a non-agent window: the most recent'    "$(next_agent)" '@ focus-window --match id:7'

agents 1 1:claude:blocked:100:10 2:claude:idle:50:20
is 'only the current one needs you: the last focused' "$(next_agent)" '@ focus-window --match id:2'

agents 2 2:claude:idle:50:20 6:zsh:::30
is 'the only agent window: stays put'            "$(next_agent)" ''

# run from a shell there is no overlay: the current window is the active one
agents 2 $A
jq '.[0].tabs[0].windows |= map(select(.id != 99) | .is_active = (.id == 2))' $T/ls.json >| $T/tmp.json && mv $T/tmp.json $T/ls.json
: >| $T/parent.json
is 'no overlay: current is the active window'    "$(next_agent)" '@ focus-window --match id:1'

# save-session: kitty's own session file, with each claude window resuming its
# session. Window 3 is a shell, 5 the overlay save-session runs in, and 6 a
# claude under another config dir.
save_session() { HOME=$T/home PATH=$T/bin:$PATH KITTY_WINDOW_ID=${2:-5} zsh -f $ROOT/zsh/bin/save-session $1 }
windows 2 2:claude:b: 3:zsh:c: 6:claude:f:
agent 102 sid-102 busy
agent 104 sid-104 idle
agent 106 sid-106 idle .claude-k
# a background job has no pid, and is no window's
print -r -- '[{"pid": null, "kind": "background", "sessionId": "sid-job", "status": "busy"}]' >| $T/agents/.claude-demo.json
mkdir -p $T/home/.claude-demo && touch $T/home/.claude-demo/.claude.json
SAVED="new_tab proj
layout tall
cd /p/b
launch 'kitty-unserialize-data={\"id\": 2}' --var=seen_at=1000 --var=agent_state=done --title=keep
launch 'kitty-unserialize-data={\"id\": 5}' --type=overlay save-session
focus
launch 'kitty-unserialize-data={\"id\": 3}' --cwd=/p/c
launch 'kitty-unserialize-data={\"id\": 6}' --cwd=/p/f"
print -r -- "$SAVED" >| $T/saved.session
is 'save-session: reports what it saved'         "$(save_session $T/s/out.session)" "saved 3 windows, 2 Claude sessions, 0 other commands to $T/s/out.session"
is 'save-session: claude windows resume'         "$(<$T/s/out.session)" "new_tab proj
layout tall
cd /p/b
launch 'kitty-unserialize-data={\"id\":2,\"cmd_at_shell_startup\":\"setopt aliases; eval \\\"claude --resume sid-102 <\$TTY >\$TTY 2>&1\\\"\"}' --title=keep
focus
launch 'kitty-unserialize-data={\"id\": 3}' --cwd=/p/c
launch 'kitty-unserialize-data={\"id\":6,\"cmd_at_shell_startup\":\"setopt aliases; eval \\\"claudek --resume sid-106 <\$TTY >\$TTY 2>&1\\\"\"}' --cwd=/p/f"
is 'save-session: default file'                  "$(save_session)" "saved 3 windows, 2 Claude sessions, 0 other commands to $T/home/.config/kitty/sessions/restore.kitty-session"
cp $T/agents/.claude-k.json $T/agents.keep
print -r -- 'not json' >| $T/agents/.claude-k.json
is 'save-session: bad JSON from one config dir is ignored' "$(save_session $T/s/bad.session)" "saved 3 windows, 1 Claude sessions, 0 other commands to $T/s/bad.session"
mv $T/agents.keep $T/agents/.claude-k.json
save_session $T/s/shell.session 3 >/dev/null
is 'save-session: run from a shell, it is kept'  "$(grep -c '"id": 3' $T/s/shell.session)" 1
: >| $T/saved.session
is 'save-session: nothing saved, old file kept'  "$(save_session $T/s/out.session 2>&1; grep -c resume $T/s/out.session)" "kitty saved no session
2"
# a ~/.claude-* directory without Claude Code's files (a backup, say) is not a
# config dir: `claude agents` would write its own files into it
mkdir -p $T/home/.claude-old
print -r -- '[{"pid": 777, "sessionId": "sid-old", "status": "idle"}]' >| $T/agents/.claude-old.json
: >| $T/claude.calls
out=$(HOME=$T/home PATH=$T/bin:$PATH zsh -fc "source $ROOT/zsh/functions/claude-session.zsh; _claude_agents")
is '_claude_agents: a dir that is no config dir is not asked' "$(grep -c claude-old $T/claude.calls)" 0
is '_claude_agents: nor listed' "$(print -r -- $out | grep -c 777)" 0
is '_claude_agents: the config dirs are' "$(sed 's:.*/::' $T/claude.calls | paste -sd' ' -)" '.claude .claude-demo .claude-k'


# save-session --auto: quiet, locked, keeps the old file as .prev, and leaves
# an unchanged file alone
print -r -- "$SAVED" >| $T/saved.session
save_auto() { HOME=$T/home PATH=$T/bin:$PATH zsh -f $ROOT/zsh/bin/save-session --auto $1 }
rm -f $T/s/auto.session $T/s/auto.session.prev
is 'save-session --auto: quiet'                  "$(save_auto $T/s/auto.session)" ""
is 'save-session --auto: wrote the file'         "$(grep -c resume $T/s/auto.session)" 2
touch -t 200001010000 $T/s/auto.session
save_auto $T/s/auto.session
is 'save-session --auto: unchanged, left alone'  "$(zmodload zsh/datetime zsh/stat; zstat -F %Y +mtime $T/s/auto.session)" 2000
is 'save-session --auto: unchanged, no .prev'    "$([[ -e $T/s/auto.session.prev ]] && echo yes || echo no)" no
print -r -- "$SAVED
launch 'kitty-unserialize-data={\"id\": 9}'" >| $T/saved.session
save_auto $T/s/auto.session
is 'save-session --auto: changed, .prev kept'    "$(grep -c 'id\": 9' $T/s/auto.session.prev) $(grep -c 'id\": 9' $T/s/auto.session)" "0 1"
print -r -- "$SAVED" >| $T/saved.session
mkdir -p $T/home/.cache/project-tools/save-session.lock
cp $T/s/auto.session $T/s/before.session
save_auto $T/s/auto.session
is 'save-session --auto: lock held, skipped'     "$(cmp -s $T/s/auto.session $T/s/before.session && echo same || echo changed)" same
touch -t 200001010000 $T/home/.cache/project-tools/save-session.lock
save_auto $T/s/auto.session
is 'save-session --auto: stale lock taken over'  "$(grep -c 'id\": 9' $T/s/auto.session)" 0
is 'save-session --auto: lock released'          "$([[ -e $T/home/.cache/project-tools/save-session.lock ]] && echo held || echo free)" free

# a claude suspended with Ctrl+Z: the window's foreground is its shell (pid
# 500), and claude (pid 104) a stopped child of it
print -r -- "$SAVED" >| $T/saved.session
jq '.[0].tabs[0].windows |= map(if .id == 3 then .pid = 500 else . end)' $T/ls.json >| $T/tmp.json && mv $T/tmp.json $T/ls.json
print -r -- '  500   104 /usr/local/bin/claude --resume x
  500   777 vim claude
    1   105 claude' >| $T/ps.out
save_session $T/s/out.session >/dev/null
is 'save-session: a suspended claude resumes'    "$(grep '"id":3' $T/s/out.session)" "launch 'kitty-unserialize-data={\"id\":3,\"cmd_at_shell_startup\":\"setopt aliases; eval \\\"claude --resume sid-104 <\$TTY >\$TTY 2>&1\\\"\"}' --cwd=/p/c"
: >| $T/ps.out

# a window in the middle of a command comes back with it typed, not run: 3 was
# running a dev server; 2 is a claude, which resumes instead; 6 is at its
# prompt; 9 (not in the session) is where save-session was typed
startup() { print -r -- ${${"$(grep "\"id\":$1" $T/s/out.session)"#*data=}%%\' --*} | jq -r .cmd_at_shell_startup }
print -r -- "$SAVED" >| $T/saved.session
jq --arg cmd "FOO=1 pnpm dev | tee 'my log'" '.[0].tabs[0].windows |= map(
      if .id == 3 then .pid = 3 | .at_prompt = false | .last_reported_cmdline = $cmd
      elif .id == 2 then .at_prompt = false | .last_reported_cmdline = "claude"
      else .at_prompt = true | .last_reported_cmdline = "ls" end)' $T/ls.json >| $T/tmp.json && mv $T/tmp.json $T/ls.json
is 'save-session: counts the other commands'      "$(save_session $T/s/out.session 9)" "saved 4 windows, 2 Claude sessions, 1 other commands to $T/s/out.session"
is 'save-session: a running command comes back typed' "$(startup 3)" "print -z -- 'FOO=1 pnpm dev | tee '\''my log'\'''"
typed=$(grep '"id":3' $T/s/out.session)
is 'save-session: its quotes do not end the word' "${#${typed//[^\']/}}" 2
is 'save-session: a claude still resumes'         "$(startup 2)" 'setopt aliases; eval "claude --resume sid-102 <$TTY >$TTY 2>&1"'
is 'save-session: a window at its prompt is left' "$(grep -c '"id": 6\|"id":6,"cmd_at_shell_startup":"print' $T/s/out.session)" 0
save_session $T/s/self.session 3 >/dev/null
is 'save-session: not the window it was run from' "$(grep -c 'print -z' $T/s/self.session)" 0

# a pager is run, not typed; a pager fed by another command is only typed
pager() {
  jq --arg cmd "$1" '.[0].tabs[0].windows |= map(if .id == 3 then .last_reported_cmdline = $cmd else . end)' $T/ls.json >| $T/tmp.json && mv $T/tmp.json $T/ls.json
  save_session $T/s/out.session 9 >/dev/null
  startup 3
}
is 'save-session: a pager is run'                 "$(pager "less 'my file'")" "setopt aliases; eval 'less '\''my file'\''' '<\$TTY >\$TTY 2>&1'"
is 'save-session: man is a pager'                 "$(pager 'man zsh')" "setopt aliases; eval 'man zsh' '<\$TTY >\$TTY 2>&1'"
is 'save-session: a command piped to one is typed' "$(pager 'make deploy | less')" "print -z -- 'make deploy | less'"
is 'save-session: lesspipe is not less'           "$(pager 'lessc site.less')" "print -z -- 'lessc site.less'"

# `focus` restores a window's command through a file that removes itself, named
# in the window's env; kitty saves that env, which would override the command
# saved now with a file that is gone
print -r -- "new_tab proj
launch 'kitty-unserialize-data={\"id\": 2}' '--env=KITTY_SI_RUN_COMMAND_AT_STARTUP=. /h/.cache/project-tools/focus/run.aB1' --env=KEEP=1 --title=a
launch 'kitty-unserialize-data={\"id\": 3}' '--env=KITTY_SI_RUN_COMMAND_AT_STARTUP=. /h/.cache/project-tools/focus/run.cD2'" >| $T/saved.session
save_session $T/s/env.session 9 >/dev/null
is 'save-session: no env of an earlier restore'   "$(grep -c KITTY_SI_RUN $T/s/env.session)" 0
is 'save-session: other env and options are kept' "$(grep -c -- '--env=KEEP=1 --title=a' $T/s/env.session)" 1
is 'save-session: the claude resumes without it'  "$(grep -c 'resume sid-102' $T/s/env.session)" 1
print -r -- "$SAVED" >| $T/saved.session

# a pager that was itself restored runs before the shell's first prompt, so no
# command line is reported for it: it is taken from the running process
# restored ARGV... — window 3 running those processes (each a JSON array)
restored() {
  jq --argjson argvs "[${(j:,:)@}]" '.[0].tabs[0].windows |= map(if .id == 3 then
      .pid = 103 | .at_prompt = false | .last_reported_cmdline = "" |
      .foreground_processes = [$argvs | to_entries[] | {pid: (200 + .key), cmdline: .value}]
    else . end)' $T/ls.json >| $T/tmp.json && mv $T/tmp.json $T/ls.json
  save_session $T/s/out.session 9 >/dev/null
  startup 3
}
is 'save-session: a restored pager is kept'       "$(restored '["less","my file"]')" "setopt aliases; eval 'less '\''my file'\''' '<\$TTY >\$TTY 2>&1'"
is 'save-session: a restored man, not its pager'  "$(restored '["less","-s"]' '["/usr/bin/man","zsh"]')" "setopt aliases; eval 'man zsh' '<\$TTY >\$TTY 2>&1'"
is 'save-session: other unreported commands are left' "$(restored '["vim","x"]')" ""

# save-session --only IDS: just those windows, each with its tab and its cd
windows 2 2:claude:b: 3:zsh:c: 6:claude:f:
SAVED2="$SAVED
new_tab other
layout stack
cd /q
launch 'kitty-unserialize-data={\"id\": 7}' --title=seven
focus_tab 1"
print -r -- "$SAVED2" >| $T/saved.session
only() { HOME=$T/home PATH=$T/bin:$PATH KITTY_WINDOW_ID=5 zsh -f $ROOT/zsh/bin/save-session --only $1 $2 }
is 'save-session --only: keeps the windows asked for'  "$(only 3,7 $T/s/only.session >/dev/null; grep -o '"id": *[0-9]*' $T/s/only.session | tr -d ' ' | tr '\n' ' ')" '"id":3 "id":7 '
is 'save-session --only: summary counts kept windows'  "$(only 3,7 $T/s/only2.session)" "saved 2 windows, 0 Claude sessions, 0 other commands to $T/s/only2.session"
is 'save-session --only: a tab with none kept goes'    "$(only 7 $T/s/only3.session >/dev/null; grep -c '^new_tab' $T/s/only3.session) $(grep -c '^cd /q' $T/s/only3.session)" "1 1"
is 'save-session --only: cd before a kept window stays' "$(only 3 $T/s/only4.session >/dev/null; grep -c '^cd /p/b' $T/s/only4.session)" 1
is 'save-session --only: no focus_tab'                 "$(grep -c '^focus_tab' $T/s/only.session)" 0
is 'save-session --only: claude still resumes'         "$(only 2 $T/s/only5.session >/dev/null; grep -c 'resume sid-102' $T/s/only5.session)" 1
is 'save-session --only: none kept, file left alone'   "$(print old >| $T/s/only6.session; only 99 $T/s/only6.session 2>&1; cat $T/s/only6.session)" "kitty saved no session
old"
is 'save-session --only: with --auto, quiet'           "$(HOME=$T/home PATH=$T/bin:$PATH zsh -f $ROOT/zsh/bin/save-session --auto --only 7 $T/s/only7.session; grep -c '"id": 7' $T/s/only7.session)" 1
print -r -- "$SAVED" >| $T/saved.session

# --- bin/window: against a fake fzf (picks the row FZF_PICK, keeps what it was
# given) and a fake kitten, under the overlay the fake kitty says it covers (7) ---
print -r -- '#!/bin/zsh
print -r -- "$*" >> '$T'/kitten.calls
return 0' >| $T/bin/kitten
cat >| $T/bin/fzf <<FZF
#!/bin/zsh
print -r -- "\$*" >| $T/fzf.args
cat >| $T/fzf.in
while IFS= read -r line; do
  [[ \${line%%\$'\t'*} == \$FZF_PICK ]] && { print -r -- "\$line"; break }
done < $T/fzf.in
FZF
chmod +x $T/bin/kitten $T/bin/fzf

# window PICK — runs bin/window, picking that row
window() {
  : >| $T/kitty.calls; : >| $T/kitten.calls
  HOME=$T/home PATH=$T/bin:$PATH KITTY_WINDOW_ID=99 FZF_PICK=$1 zsh -f $ROOT/zsh/bin/window 2>&1
}

: >| $T/closed
windows 7 $ALL
window 3 >/dev/null
is 'window: enter on a window focuses it'               "$(grep -c '^@ focus-window --match id:3$' $T/kitty.calls)" 1
is 'window: the overlay takes the title of its parent'  "$(grep -c '^@ set-window-title --match id:99 t$' $T/kitty.calls)" 1
is 'window: goes to the stack layout, and back'         "$(grep -c '^@ goto-layout stack$' $T/kitten.calls) $(grep -c '^@ last-used-layout$' $T/kitten.calls)" '1 1'
is 'window: starts on the window it came from'          "$(grep -c 'load:pos(8)' $T/fzf.args)" 1
is 'window: the list is what window-list prints'        "$(cut -f1 $T/fzf.in | tr '\n' ' ')" 'tab:1 1 2 3 4 5 6 7 8 9 10 '
window tab:1 >/dev/null
is 'window: enter on a tab header goes to the tab'      "$(grep -c '^@ focus-tab --match id:1$' $T/kitty.calls)" 1
is 'window: nothing picked, nothing focused'            "$(window none >/dev/null; grep -c 'focus-' $T/kitty.calls)" 0

# kitty not answering: it says so, and leaves the layout alone
mkdir -p $T/down
print -r -- '#!/bin/zsh
return 1' >| $T/down/kitty
chmod +x $T/down/kitty
: >| $T/kitten.calls
out=$(HOME=$T/home PATH=$T/down:$T/bin:$PATH KITTY_WINDOW_ID=99 FZF_PICK=1 zsh -f $ROOT/zsh/bin/window 2>&1); code=$?
is 'window: kitty not answering is an error'            "$code $out" '1 kitty not available'
is 'window: and the layout is left alone'               "$(grep -c goto-layout $T/kitten.calls)" 0

exit $fail
