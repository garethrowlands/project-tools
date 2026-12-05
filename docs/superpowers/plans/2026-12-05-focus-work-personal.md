# focus (work/personal switch) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `focus personal|work` saves the other kind's kitty windows (Claude agents resumable), closes them, and brings back the windows of the kind asked for, saved by the last switch.

**Architecture:** `zsh/bin/save-session` gains `--only IDS` so it can save a chosen set of windows with its existing resume logic. A new `zsh/bin/focus` sorts every window by its folder (under a work root or not), saves and closes one kind, and restores the other from its file by opening each window itself with `kitty @ launch` into the open tab of the same title, or a new one.

**Tech Stack:** zsh, jq, kitty remote control (`kitty @`), kitty shell integration's `KITTY_SI_RUN_COMMAND_AT_STARTUP`.

**Spec:** `docs/superpowers/specs/2026-12-05-focus-work-personal-design.md`

## Global Constraints

- Work roots: `~/.config/project-tools/work-roots`, one path per line, `~` allowed, blank lines and `#` lines ignored; absent file means the single root `~/gitlab.kfplc.com`.
- A window is work if its folder (`cwd` in `kitty @ ls`), resolved (`:A`), equals a resolved root or is under it (`root/…`). Everything else is personal.
- Files: `~/.config/kitty/sessions/work.kitty-session`, `~/.config/kitty/sessions/personal.kitty-session`; a restored file is renamed to `FILE.restored` (replacing an older one).
- A kind's file existing means "put away, not yet restored": a put-away appends to it, never replaces it. The hand-written two-tab `personal.kitty-session` already there is treated the same way (its tabs come back with the first `focus personal`); this replaces the spec's "overwritten by the first `focus work`", which would lose saved windows if `focus work` ran twice.
- Nothing is closed unless every window to close is in the saved file.
- A window whose `agent_state` user var is `working` blocks the switch unless `--force`.
- The window `focus` runs in (`$KITTY_WINDOW_ID`) is never saved or closed.
- save-session's behaviour without `--only` (including `--auto`) does not change.
- Call kitty as `kitty @ …` (the tests fake `kitty`), as save-session does.
- Never put a `$` in a value passed to `kitty @ launch --env`: kitty expands it.

## Review Focus

1. Running `focus personal` twice before `focus work`: the second run's work windows are added to `work.kitty-session`, not written over the first run's. (Task 2 test.)
2. A folder that only shares a prefix with a root (`~/gitlab.kfplc.com-old`) is personal; a root written with a trailing slash or `~` still matches. (Task 2 test.)
3. A `--var` value with quotes and spaces (`agent_title`, as save-session writes them) comes back intact on the restored window. (Task 3 test.)
4. save-session failing, or saving fewer windows than asked: nothing is closed and the kind's file is unchanged. (Task 2 test.)
5. Closing a window with a running Claude through `kitty @ close-window` must not stop on a kitty confirmation prompt. Not testable with the fake kitty; check live in Task 4.

---

### Task 1: save-session --only

**Files:**
- Modify: `zsh/bin/save-session` (option parsing near the top; the awk filter that rewrites `$tmp/saved`)
- Test: `zsh/functions/window-tests.zsh` (after the existing save-session tests)

**Interfaces:**
- Produces: `save-session --only IDS FILE`. IDS is a comma-separated list of kitty window ids. The file keeps only `launch` lines whose `kitty-unserialize-data` id is in IDS, each with its tab's `new_tab`/`layout`/`enabled_layouts`/`set_layout_state` lines and the `cd` lines before it; a tab left with no `launch` line is dropped entirely, as are `focus_tab` lines. Summary line counts only kept windows. If no window is kept: prints `kitty saved no session` to stderr, exits 1, leaves FILE alone. `--only` may come with or without `--auto`; the lock applies only with `--auto`, as now.

- [ ] **Step 1: Write the failing tests** in `window-tests.zsh`, reusing the existing `SAVED` fixture (tab `proj`: windows 2, 5 overlay, 3, 6) plus a second tab added for these tests:

```zsh
SAVED2="$SAVED
new_tab other
layout stack
cd /q
launch 'kitty-unserialize-data={\"id\": 7}' --title=seven
focus_tab 1"
print -r -- "$SAVED2" >| $T/saved.session
only() { HOME=$T/home PATH=$T/bin:$PATH KITTY_WINDOW_ID=5 zsh -f $ROOT/zsh/bin/save-session --only $1 $2 }
is 'save-session --only: keeps the windows asked for'  "$(only 3,7 $T/s/only.session; grep -o '"id": *[0-9]*' $T/s/only.session | tr -d ' ' | tr '\n' ' ')" '"id":3 "id":7 '
is 'save-session --only: summary counts kept windows'  "$(only 3,7 $T/s/only2.session)" "saved 2 windows, 0 Claude sessions, 0 other commands to $T/s/only2.session"
is 'save-session --only: a tab with none kept goes'    "$(only 7 $T/s/only3.session; grep -c '^new_tab' $T/s/only3.session) $(grep -c '^cd /q' $T/s/only3.session)" "1 1"
is 'save-session --only: cd before a kept window stays' "$(only 3 $T/s/only4.session; grep -c '^cd /p/b' $T/s/only4.session)" 1
is 'save-session --only: no focus_tab'                 "$(grep -c '^focus_tab' $T/s/only.session)" 0
is 'save-session --only: claude still resumes'         "$(only 2 $T/s/only5.session; grep -c 'resume sid-102' $T/s/only5.session)" 1
is 'save-session --only: none kept, file left alone'   "$(print old >| $T/s/only6.session; only 99 $T/s/only6.session 2>&1; cat $T/s/only6.session)" "kitty saved no session
old"
print -r -- "$SAVED" >| $T/saved.session
```

- [ ] **Step 2: Run** `zsh zsh/functions/window-tests.zsh | grep -v ^PASS` — Expected: FAIL lines for the new `--only` tests only.
- [ ] **Step 3: Implement** `--only` in `save-session`: parse it with `--auto` (either order); pass the id set to the final awk as `-v only=…`, which buffers each tab's lines from `new_tab` and emits the buffer only if a kept `launch` was seen (non-kept `launch` lines and their preceding `cd` lines dropped; `cd` lines kept only ahead of a kept launch). With `--only`, an output with no `launch` line takes the existing "kitty saved no session" path.
- [ ] **Step 4: Run** `zsh zsh/functions/window-tests.zsh` — Expected: all PASS, exit 0.
- [ ] **Step 5: Commit** `save-session: --only saves a chosen set of windows`.

### Task 2: focus — sort, save, close

**Files:**
- Create: `zsh/bin/focus`
- Create: `zsh/functions/focus-tests.zsh`

**Interfaces:**
- Consumes: `save-session --only IDS FILE` (Task 1), run as `${0:A:h}/save-session`.
- Produces: `focus [--force] personal|work`. Exit 0 on success, 1 on failure (nothing closed), 2 on usage error or when blocked by a working agent. Messages (stdout unless noted):
  - `put away N work windows to FILE` (N > 0), or `no work windows open`.
  - Blocked (stderr): `Claude is working in: TAB: TITLE[, TAB: TITLE…] — wait, or use --force`, where TITLE is the `agent_title` user var, else the window title.
  - Self window of the kind put away (stderr): `this window stays open`.
  - Usage (stderr): `usage: focus [--force] personal|work`.
  - The restore half (Task 3) prints after these.
- In-script functions later tasks use: `_focus_roots` (prints resolved roots, one per line), `_focus_kind CWD` (prints `work` or `personal`).

- [ ] **Step 1: Write the failing tests** in `focus-tests.zsh`: same harness style as `window-tests.zsh` (temp `$T`, `ok`/`bad`/`is`, exit 1 on any failure). Fake `kitty` logs calls to `$T/kitty.calls`, serves `@ ls` from `$T/ls.json`, answers `@ launch` by printing a new id. Fake `save-session`: a script at `$T/bin/save-session` is not used — `focus` calls the real one beside it, so the fake kitty also answers `@ action save_as_session --save-only FILE` from `$T/saved.session` as `window-tests.zsh` does. Fixture: tab `mixed` (id 1) with window 11 cwd `$HOME/gitlab.kfplc.com/a`, window 12 cwd `$HOME/notes`; tab `home` (id 2) with window 13 cwd `$HOME/gitlab.kfplc.com-old`; tab `w` (id 3) with window 14 cwd `$HOME/gitlab.kfplc.com/b` (user var `agent_title=Fix "the" thing`); self is window 12. `saved.session` lists launches for 11, 12, 13, 14 in those tabs. Tests:

```zsh
run() { HOME=$T/home PATH=$T/bin:$PATH KITTY_WINDOW_ID=12 zsh -f $ROOT/zsh/bin/focus "$@" }
W=$T/home/.config/kitty/sessions/work.kitty-session
is 'focus: usage'                         "$(run 2>&1; echo $?)" "usage: focus [--force] personal|work
2"
is 'focus: prefix-only folder is personal' "$(run personal >/dev/null; grep -c '"id": 13' $W)" 0
is 'focus: work windows saved'            "$(grep -o '"id": *1[14]' $W | tr -d ' ' | tr '\n' ' ')" '"id":11 "id":14 '
is 'focus: work windows closed'           "$(grep -c 'close-window --match id:1[14]$' $T/kitty.calls)" 2
is 'focus: personal windows not closed'   "$(grep -c 'close-window --match id:1[23]$' $T/kitty.calls)" 0
is 'focus: reports'                       "$(reset_fixture; run personal | head -1)" "put away 2 work windows to $W"
is 'focus: second run adds, keeps first'  "$(reset_fixture; run personal >/dev/null; only_window 14; run personal >/dev/null; grep -c '"id": 11' $W) $(grep -c '"id": 14' $W)" "1 2"
is 'focus: roots file, ~ and trailing /'  "$(reset_fixture; print '# work\n~/gitlab.kfplc.com-old/\n' > $T/home/.config/project-tools/work-roots; run personal >/dev/null; grep -o '"id": *1[0-9]' $W | tr -d ' ')" '"id":13'
is 'focus: working agent blocks'          "$(reset_fixture; set_var 14 agent_state working; run personal 2>&1 >/dev/null; echo $?)" 'Claude is working in: w: Fix "the" thing — wait, or use --force
2'
is 'focus: blocked closes nothing'        "$(grep -c close-window $T/kitty.calls)" 0
is 'focus: --force closes anyway'         "$(run --force personal >/dev/null; grep -c 'close-window --match id:14$' $T/kitty.calls)" 1
is 'focus: save fails, nothing closed'    "$(reset_fixture; print -n >| $T/saved.session; run personal >/dev/null 2>&1; echo $? $(grep -c close-window $T/kitty.calls) $([[ -e $W ]] && echo file || echo nofile))" "1 0 nofile"
is 'focus: window missing from save'      "$(reset_fixture; drop_from_saved 14; run personal >/dev/null 2>&1; echo $? $(grep -c close-window $T/kitty.calls))" "1 0"
is 'focus: self of the kind stays'        "$(reset_fixture; KITTY_WINDOW_ID=11 HOME=$T/home PATH=$T/bin:$PATH zsh -f $ROOT/zsh/bin/focus personal 2>&1 >/dev/null; grep -c 'close-window --match id:11$' $T/kitty.calls)" "this window stays open
0"
```

  (`reset_fixture`, `only_window ID`, `set_var ID NAME VALUE`, `drop_from_saved ID` are test helpers that rewrite `ls.json` / `saved.session` and clear `kitty.calls` and the session files.)
- [ ] **Step 2: Run** `zsh zsh/functions/focus-tests.zsh` — Expected: FAIL (no `zsh/bin/focus`).
- [ ] **Step 3: Implement** `zsh/bin/focus` put-away half: parse args; read roots; one `kitty @ ls`; pick windows of the other kind, except the one whose id is `$KITTY_WINDOW_ID` (overlays need nothing special: they are saved as overlay launch lines, which restore skips); working-agent check; `save-session --only` to a temp file in the sessions dir; check every chosen id appears in it (`"id": *N[,}]`); append to the kind's file if it exists (from its first `new_tab`), else move into place; then `kitty @ close-window --match id:N` for each.
- [ ] **Step 4: Run** `zsh zsh/functions/focus-tests.zsh` — Expected: all PASS.
- [ ] **Step 5: Commit** `focus: put away the other kind's windows`.

### Task 3: focus — restore

**Files:**
- Modify: `zsh/bin/focus`
- Modify: `zsh/functions/focus-tests.zsh`

**Interfaces:**
- Consumes: the session file format save-session writes (Task 1): `new_tab TITLE`, `layout L`, `cd DIR` (applies to later launches in the tab), `launch 'kitty-unserialize-data=JSON' [--cwd=DIR] [--var=…] [--title=…] [--type=overlay] [PROGRAM…]`. JSON's `cmd_at_shell_startup` is a string (save-session) or an array (kitty's own ssh case: join with spaces, each word `${(q)}`-quoted).
- Produces: after the put-away half, `focus` restores the asked-for kind from its file and prints `brought back N personal windows from FILE` (or work), or `no saved personal windows`. On success renames FILE to `FILE.restored`; if any launch fails, prints `could not restore all windows; FILE kept` to stderr, exits 1, keeps FILE.

- [ ] **Step 1: Write the failing tests**: fixture `personal.kitty-session` with tab `mixed` (still open in `ls.json` as tab id 1) holding one window (cd `/p/x`, `--var=agent_title="Say "hi" there"`, startup command `setopt aliases; eval "claude --resume sid-9 <$TTY >$TTY 2>&1"`), and tab `newone` (layout `stack`) holding a plain window with `--cwd=/p/y` and an overlay launch line. Tests:

```zsh
P=$T/home/.config/kitty/sessions/personal.kitty-session
launches() { grep '^@ launch' $T/kitty.calls }
is 'restore: joins the open tab'          "$(reset_fixture; put_personal; run personal | tail -1)" "brought back 2 personal windows from $P"
is 'restore: into tab 1 by id'            "$(launches | grep -c -- '--type=window --match id:1 ')" 1
is 'restore: new tab, by title'           "$(launches | grep -c -- "--type=tab --tab-title newone --location=by-title")" 1
is 'restore: new tab gets its layout'     "$(grep -c '^@ goto-layout --match window_id:[0-9]* stack' $T/kitty.calls)" 1
is 'restore: cd line gives the cwd'       "$(launches | grep -c -- '--cwd=/p/x')" 1
is 'restore: --cwd wins'                  "$(launches | grep -c -- '--cwd=/p/y')" 1
is 'restore: overlay not restored'        "$(launches | wc -l | tr -d ' ')" 2
is 'restore: var with quotes intact'      "$(launches | grep -c -- '--var=agent_title=Say "hi" there')" 1
is 'restore: startup via a file, no $'    "$(launches | grep -o 'KITTY_SI_RUN_COMMAND_AT_STARTUP=[^ ]* [^ ]*' | grep -c '\$')" 0
is 'restore: the file holds the command'  "$(f=$(launches | grep -o "KITTY_SI_RUN_COMMAND_AT_STARTUP=\. [^ ]*" | cut -d' ' -f2); grep -c 'claude --resume sid-9' ${(Q)f})" 1
is 'restore: file renamed'                "$([[ -e $P.restored && ! -e $P ]] && echo yes)" yes
is 'restore: nothing saved'               "$(reset_fixture; run personal | tail -1)" "no saved personal windows"
is 'restore: launch fails, file kept'     "$(reset_fixture; put_personal; fail_launch; run personal 2>&1 >/dev/null | tail -1; [[ -e $P ]] && echo kept)" "could not restore all windows; $P kept
kept"
```

- [ ] **Step 2: Run** `zsh zsh/functions/focus-tests.zsh` — Expected: the new restore tests FAIL, Task 2's still PASS.
- [ ] **Step 3: Implement** the restore half: read the file line by line; split `launch` arguments with `${(Q)${(z)…}}`; decode the JSON with `jq`; skip `--type=overlay`; pass on only `--cwd=`, `--var=`, `--title=` (a program after the options is dropped — save-session never writes one for a window it restores); cwd from the last `cd` in the tab unless `--cwd=` given. Find open tabs by exact title from one `kitty @ ls`. First window of a title not open: `kitty @ launch --type=tab --tab-title TITLE --location=by-title …`, then `kitty @ goto-layout --match window_id:NEWID LAYOUT`, and later windows of that title use `--match window_id:NEWID`. Open tab: `--type=window --match id:TABID`. A startup command goes to `~/.cache/project-tools/focus/run-XXXXXX.zsh` (mktemp; the command, then a line removing the file by its literal path) and the launch gets `--env "KITTY_SI_RUN_COMMAND_AT_STARTUP=. ${(q)file}"`. All launches use `--keep-focus`.
- [ ] **Step 4: Run** `zsh zsh/functions/focus-tests.zsh` — Expected: all PASS.
- [ ] **Step 5: Commit** `focus: bring back the saved windows`.

### Task 4: Docs, install, live check

**Files:**
- Modify: `docs/project-picker.md` (a `**`bin/focus`**` paragraph near `save-session`)
- Modify: `CLAUDE.md` (test list: `zsh functions/focus-tests.zsh`; architecture bullet mentions `bin/focus`)
- Modify: `.claude/skills/install-scripts/SKILL.md` (add `focus` to the scripts symlinked onto PATH, and to the frontmatter description's list)

- [ ] **Step 1: Write the docs** — what `focus` does, the work-roots file and its default, the two session files and `.restored`, `--force`, that remote (`kitten ssh`) windows are closed like any other and come back with their command typed, and the kitty 0.51.1 note (no `goto_session`, why).
- [ ] **Step 2: Run every suite** in `CLAUDE.md`'s list that touches `zsh/bin` (`window-tests.zsh`, `focus-tests.zsh`, `config/install-tests.zsh`) — Expected: all PASS.
- [ ] **Step 3: Live check** (in kitty, after symlinking `focus` per the skill): open a throwaway tab in a folder under `~/gitlab.kfplc.com` with a shell and one in `/tmp`; run `focus personal` from the `/tmp` tab — Expected: the work tab closes without a kitty confirmation prompt, `work.kitty-session` holds it. Run `focus work` — Expected: it comes back in a tab of the same title. Then tell the user the real switch is theirs to run.
- [ ] **Step 4: Commit** `docs: focus, the work/personal switch`.
