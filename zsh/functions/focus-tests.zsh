#!/usr/bin/env zsh
# Tests for zsh/bin/focus (the work/personal switch), run against a fake kitty
# (canned `@ ls` and `save_as_session`, records every call) and a temp $HOME.
# The real zsh/bin/save-session beside focus does the saving.
#
#   zsh functions/focus-tests.zsh     exits 1 if any test fails

ROOT=${0:A:h:h:h}
T=$(mktemp -d)
trap 'rm -rf $T' EXIT
fail=0
ok()  { print -r "PASS $1" }
bad() { print -r "FAIL $1"; fail=1 }
is()  { [[ $2 == "$3" ]] && ok $1 || bad "$1: got ${(q+)2}, want ${(q+)3}" }

H=$T/home
mkdir -p $T/bin $H/gitlab.kfplc.com/a $H/gitlab.kfplc.com/b $H/gitlab.kfplc.com-old $H/notes
print -r -- '#!/bin/zsh
print -r -- "$*" >> '$T'/kitty.calls
if [[ $1 == @ && $2 == ls ]]; then
  cat '$T'/ls.json
elif [[ "$1 $2 $3 $4" == "@ action save_as_session --save-only" ]]; then
  cp '$T'/saved.session $5
elif [[ $1 == @ && $2 == launch ]]; then
  [[ -e '$T'/launch.fails ]] && exit 1
  n=$(( $(cat '$T'/next.id 2>/dev/null || echo 100) + 1 )); print $n >| '$T'/next.id; print $n
fi
return 0' >| $T/bin/kitty
print -r -- '#!/bin/zsh
return 0' >| $T/bin/ps
# claude: `agents --json` lists $T/agents.json for ~/.claude
print -r -- '#!/bin/zsh
[[ "$1 $2" == "agents --json" && -f '$T'/agents.json ]] && cat '$T'/agents.json
return 0' >| $T/bin/claude
chmod +x $T/bin/kitty $T/bin/ps $T/bin/claude

# window ID CWD [VAR=VALUE...] — one window's `kitty @ ls` entry
window() {
  local id=$1 cwd=$2; shift 2
  local vars='{}' kv
  for kv in "$@"; do vars=$(jq -c --arg k ${kv%%=*} --arg v ${kv#*=} '. + {($k): $v}' <<< $vars); done
  jq -nc --argjson id $id --arg cwd $cwd --argjson vars $vars \
    '{id: $id, title: "t\($id)", cwd: $cwd, pid: (100 + $id), at_prompt: true, user_vars: $vars,
      foreground_processes: [{pid: (100 + $id), cwd: $cwd, cmdline: ["-zsh"]}]}'
}
# tab ID TITLE WINDOW_JSON...
tab() { local id=$1 title=$2; shift 2; jq -sc --argjson id $id --arg t $title '{id: $id, title: $t, windows: .}' <<< "${(F)@}" }
write_ls() { jq -s '[{tabs: .}]' <<< "${(F)@}" >| $T/ls.json }

# The fixture: tab "mixed" (11 work, 12 personal — 12 is where focus runs),
# "home" (13, a folder that only shares a prefix with the work root), "w" (14 work).
W11=$(window 11 $H/gitlab.kfplc.com/a)
W12=$(window 12 $H/notes)
W13=$(window 13 $H/gitlab.kfplc.com-old)
W14=$(window 14 $H/gitlab.kfplc.com/b 'agent_title=Fix "the" thing')
SAVED="new_tab mixed
layout tall
cd $H/gitlab.kfplc.com/a
launch 'kitty-unserialize-data={\"id\": 11}' --title=t11
cd $H/notes
launch 'kitty-unserialize-data={\"id\": 12}' --title=t12
new_tab home
layout stack
cd $H/gitlab.kfplc.com-old
launch 'kitty-unserialize-data={\"id\": 13}' --title=t13
new_tab w
layout stack
cd $H/gitlab.kfplc.com/b
launch 'kitty-unserialize-data={\"id\": 14}' --title=t14
focus_tab 0"

reset_fixture() {
  write_ls "$(tab 1 mixed $W11 $W12)" "$(tab 2 home $W13)" "$(tab 3 w $W14)"
  print -r -- "$SAVED" >| $T/saved.session
  rm -f $T/kitty.calls $T/launch.fails $T/next.id $H/.config/project-tools/work-roots
  rm -rf $H/.config/kitty/sessions $H/.cache/project-tools/focus $H/.claude $T/agents.json
}
# make_claude ID — window ID's foreground process is claude (pid 100 + ID)
make_claude() {
  jq --argjson id $1 '(.[].tabs[].windows[] | select(.id == $id) | .foreground_processes) = [{pid: (100 + $id), cwd: "/", cmdline: ["/usr/local/bin/claude"]}]' $T/ls.json >| $T/ls.tmp && mv $T/ls.tmp $T/ls.json
}
# agent_for ID SESSION — `claude agents --json` (config dir ~/.claude) knows window ID's claude
agent_for() {
  mkdir -p $H/.claude && touch $H/.claude/.claude.json
  jq -n --argjson pid $(( 100 + $1 )) --arg sid $2 '[{pid: $pid, sessionId: $sid, status: "idle"}]' >| $T/agents.json
}
# only_window ID — `kitty @ ls` lists just that window (and 12, where focus runs)
only_window() {
  local w=W$1
  write_ls "$(tab 1 mixed $W12)" "$(tab 9 x ${(P)w})"
  rm -f $T/kitty.calls
}
# set_var ID NAME VALUE — sets a user var on window ID in `kitty @ ls`
set_var() {
  jq --argjson id $1 --arg k $2 --arg v $3 '(.[].tabs[].windows[] | select(.id == $id) | .user_vars) += {($k): $v}' $T/ls.json >| $T/ls.tmp && mv $T/ls.tmp $T/ls.json
}
# drop_from_saved ID — kitty's saved session leaves window ID out
drop_from_saved() { grep -v "\"id\": $1}" $T/saved.session >| $T/saved.tmp && mv $T/saved.tmp $T/saved.session }

# zsh -f: the user's ~/.zshenv would put the real kitty back first on PATH
run() { HOME=$H PATH=$T/bin:$PATH KITTY_WINDOW_ID=12 zsh -f $ROOT/zsh/bin/focus "$@" }
W=$H/.config/kitty/sessions/work.kitty-session

reset_fixture
is 'focus: usage'                         "$(run 2>&1; echo $?)" "usage: focus [--force] personal|work
2"
is 'focus: prefix-only folder is personal' "$(run personal >/dev/null; grep -c '"id": 13' $W)" 0
is 'focus: work windows saved'            "$(grep -o '"id": *1[14]' $W | tr -d ' ' | tr '\n' ' ')" '"id":11 "id":14 '
is 'focus: work windows closed'           "$(grep -c 'close-window --match id:1[14]$' $T/kitty.calls)" 2
is 'focus: personal windows not closed'   "$(grep -c 'close-window --match id:1[23]$' $T/kitty.calls)" 0
is 'focus: reports'                       "$(reset_fixture; run personal | head -1)" "put away 2 work windows to $W"
is 'focus: second run adds, keeps first'  "$(reset_fixture; run personal >/dev/null; only_window 14; run personal >/dev/null; grep -c '"id": 11' $W) $(grep -c '"id": 14' $W)" "1 2"
is 'focus: roots file, ~ and trailing /'  "$(reset_fixture; mkdir -p $H/.config/project-tools; print '# work\n~/gitlab.kfplc.com-old/\n' > $H/.config/project-tools/work-roots; run personal >/dev/null; grep -o '"id": *1[0-9]' $W | tr -d ' ')" '"id":13'
is 'focus: working agent blocks'          "$(reset_fixture; set_var 14 agent_state working; run personal 2>&1 >/dev/null; echo $?)" 'Claude is working in: w: Fix "the" thing — wait, or use --force
2'
is 'focus: blocked closes nothing'        "$(grep -c close-window $T/kitty.calls)" 0
is 'focus: --force closes anyway'         "$(run --force personal >/dev/null; grep -c 'close-window --match id:14$' $T/kitty.calls)" 1
is 'focus: save fails, nothing closed'    "$(reset_fixture; print -n >| $T/saved.session; run personal >/dev/null 2>&1; echo $? $(grep -c close-window $T/kitty.calls) $([[ -e $W ]] && echo file || echo nofile))" "1 0 nofile"
is 'focus: window missing from save'      "$(reset_fixture; drop_from_saved 14; run personal >/dev/null 2>&1; echo $? $(grep -c close-window $T/kitty.calls) $([[ -e $W ]] && echo file || echo nofile))" "1 0 nofile"
is 'focus: self of the kind stays'        "$(reset_fixture; KITTY_WINDOW_ID=11 HOME=$H PATH=$T/bin:$PATH zsh -f $ROOT/zsh/bin/focus personal 2>&1 >/dev/null; grep -c 'close-window --match id:11$' $T/kitty.calls)" "this window stays open
0"
is 'focus: nothing to put away'           "$(reset_fixture; only_window 13; run personal | head -1)" "no work windows open"

# Restore: personal.kitty-session, as save-session writes it. Tab "mixed" is
# still open (id 1); "newone" isn't. 21 is a claude to resume, 23 an overlay.
P=$H/.config/kitty/sessions/personal.kitty-session
put_personal() {
  mkdir -p ${P:h}
  print -r -- 'new_tab mixed
layout tall
cd /p/x
launch '\''kitty-unserialize-data={"id":21,"cmd_at_shell_startup":"setopt aliases; eval \"claude --resume sid-9 <$TTY >$TTY 2>&1\""}'\'' '\''--var=agent_title=Say "hi" there'\'' --title=t21
new_tab newone
layout stack
launch '\''kitty-unserialize-data={"id": 22}'\'' --cwd=/p/y --title=t22
launch '\''kitty-unserialize-data={"id": 23}'\'' --type=overlay save-session
focus_tab 0' >| $P
}
fail_launch() { touch $T/launch.fails }
launches() { grep '^@ launch' $T/kitty.calls }
is 'restore: brings them back'            "$(reset_fixture; put_personal; run personal | tail -1)" "brought back 2 personal windows from $P"
is 'restore: into the open tab, by id'    "$(launches | grep -c -- '--type=window --match id:1 ')" 1
is 'restore: new tab, by title'           "$(launches | grep -c -- '--type=tab --tab-title newone --location=by-title')" 1
is 'restore: new tab gets its layout'     "$(grep -c '^@ goto-layout --match window_id:[0-9]* stack$' $T/kitty.calls)" 1
is 'restore: cd line gives the cwd'       "$(launches | grep -c -- '--cwd=/p/x')" 1
is 'restore: --cwd wins'                  "$(launches | grep -c -- '--cwd=/p/y')" 1
is 'restore: overlay not restored'        "$(launches | wc -l | tr -d ' ')" 2
is 'restore: var with quotes intact'      "$(launches | grep -c -- '--var=agent_title=Say "hi" there')" 1
is 'restore: startup via a file, no $'    "$(launches | grep -o 'KITTY_SI_RUN_COMMAND_AT_STARTUP=[^ ]* [^ ]*' | grep -c '\$')" 0
is 'restore: the file holds the command'  "$(f=$(launches | grep -o 'KITTY_SI_RUN_COMMAND_AT_STARTUP=\. [^ ]*' | cut -d' ' -f2); grep -c 'claude --resume sid-9 <\$TTY' ${(Q)f:-/dev/null})" 1
is 'restore: file renamed'                "$([[ -e $P.restored && ! -e $P ]] && echo yes)" yes
is 'restore: nothing saved'               "$(reset_fixture; run personal | tail -1)" "no saved personal windows"
is 'restore: launch fails, file kept'     "$(reset_fixture; put_personal; fail_launch; run personal 2>&1 >/dev/null | tail -1; [[ -e $P ]] && echo kept)" "could not restore all windows; $P kept
kept"

# A Claude that save-session could not give a --resume is not closed silently.
is 'claude not resumable: refused'        "$(reset_fixture; make_claude 14; run personal 2>&1 >/dev/null; echo $?)" 'cannot resume the Claude in: w: Fix "the" thing — use --force to close it anyway
2'
is 'claude not resumable: nothing closed' "$(grep -c close-window $T/kitty.calls) $([[ -e $W ]] && echo file || echo nofile)" "0 nofile"
is 'claude not resumable: --force closes' "$(run --force personal >/dev/null 2>&1; grep -c 'close-window --match id:14$' $T/kitty.calls)" 1
is 'claude resumable: put away'           "$(reset_fixture; make_claude 14; agent_for 14 sid-14; run personal >/dev/null 2>&1; echo $? $(grep -c 'close-window --match id:14$' $T/kitty.calls) $(grep -c 'resume sid-14' $W))" "0 1 1"

# A tab saved without a title (a bare new_tab line) comes back as one tab.
is 'restore: untitled tab, one tab'       "$(reset_fixture; mkdir -p ${P:h}; print -r -- "new_tab
layout stack
cd /p/u
launch 'kitty-unserialize-data={\"id\": 31}'
launch 'kitty-unserialize-data={\"id\": 32}'" >| $P; run personal >/dev/null; launches | grep -c -- '--type=tab')" 1
is 'restore: untitled tab, no stray title' "$(launches | grep -c -- '--tab-title --location')" 0
is 'restore: untitled tab, second joins'  "$(launches | grep -c -- '--type=window --match window_id:')" 1

# A hand-written session file: `launch --cwd ~/notes` (a space, and ~).
is 'restore: --cwd VALUE and ~'           "$(reset_fixture; mkdir -p ${P:h}; print -r -- 'new_tab personal
layout grid
launch --cwd ~/

new_tab background-personal
layout grid
launch --cwd ~/notes' >| $P; run personal >/dev/null; launches | grep -o -- '--cwd=[^ ]*' | tr '\n' ' ')" "--cwd=$H/ --cwd=$H/notes "

exit $fail
