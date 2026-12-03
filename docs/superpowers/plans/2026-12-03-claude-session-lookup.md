# Claude Session Lookup Without Internal Files — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop reading `~/.claude*/sessions/*.json` and transcripts: titles come from the window title Claude Code sets, session id/status/config dir from `claude agents --json`, and tabs work out their project themselves.

**Architecture:** `kitty/focus_watcher.py` stays the one place that turns a `claude` window into `agent_state` / `agent_title` user vars; its title source becomes `window.title` and its status source a non-blocking, cached `claude agents --json`. Every other consumer (pickers, `advise`, tab bar) reads those vars. Tabs without an explicit title (`title_overridden` false / `tab.name` empty) are labelled by `_project_tab_name`'s rule.

**Tech Stack:** zsh, jq, Python 3.11+ (kitty's bundled Python for the watcher/tab bar; `uv` + pytest for `advise`), kitty 0.51 remote control.

**Spec:** `docs/superpowers/specs/2026-12-03-claude-session-lookup-design.md`

## Global Constraints

- No code may read `<config>/sessions/*.json` or `<config>/projects/**/*.jsonl` when this is done (`rg -n 'sessions/|\.jsonl|ai-title|parkedJobId|statusUpdatedAt|nameSource' zsh kitty python` finds only docs/history).
- Config dirs: `~/.claude` plus every `~/.claude-*` directory. Each is queried as `CLAUDE_CONFIG_DIR=<dir> claude agents --json`; the dir a session belongs to is the one whose call returned it.
- Parse stdout only; a failed call, empty output or bad JSON means "nothing known", never an error. Entries with `pid: null` (background jobs) are ignored.
- Nothing in `focus_watcher.py` or `tab_bar.py` may wait on a subprocess (they run inside kitty).
- A title of `claude` or `Claude Code` (case-insensitive), after stripping leading symbols, means "no title yet".
- The "foreground process is `claude` right now" guard stays everywhere.
- `agent_hint` is gone: no longer published, read or shown; a left-over var is cleared.
- Commit only when the task says so; never push. Commit messages end with the session's attribution lines.

## Review Focus

1. **A `claude` window with no `agent_state` var** (watcher not loaded, kitty just started) — `tidy-windows` must still never recommend closing it. Test in Task 6.
2. **A renamed title that starts with punctuation** (`"TypeSpec lives…"`, a real session here) — cleaning strips the spinner/`✳` but keeps the quote. Test in Task 3.
3. **`claude` missing from kitty's PATH** (kitty started from the Dock gets launchd's PATH) — the watcher must find `~/.local/bin/claude`, and with no `claude` at all just know nothing. Test in Task 2.
4. **kitty restarted with saved `seen_at` vars** — an idle session must not come back as `done` just because the watcher saw it for the first time. Test in Task 2.
5. **An untitled tab whose active window is the picker overlay** — the overlay is launched with `--cwd=current`, so the header/tab label must still be the project, not blank. Test in Task 5.

---

### Task 1: `claude agents` helper in zsh; `save-session` uses it

**Files:**
- Modify: `zsh/functions/claude-session.zsh` (add `_claude_agents`; leave the title functions until Task 5)
- Modify: `zsh/bin/save-session:80-95`
- Test: `zsh/functions/window-tests.zsh` (fake `claude`; save-session section ~line 275)

**Interfaces:**
- Produces: `_claude_agents` — prints one `PID<TAB>SESSION_ID<TAB>CONFIG_DIR` line per live session with a numeric pid, across all config dirs (absolute `CONFIG_DIR`, e.g. `$HOME/.claude-k`). Prints nothing on any failure.

- [ ] **Step 1: Add a fake `claude` and agents fixtures to `window-tests.zsh`**

Fake on `$T/bin/claude`: for `agents --json` it cats `$T/agents/${CLAUDE_CONFIG_DIR:t}.json` if present, else prints nothing; exits 0. Helper `agent PID SESSION_ID STATUS [CONFIG_DIR]` appends `{pid, sessionId, status, kind: "interactive", name: "slug-PID"}` to that dir's array (default `.claude`). Make `$T/home/.claude` and `$T/home/.claude-k` exist without `sessions/`.

- [ ] **Step 2: Rewrite the save-session tests to use `agent` instead of `session`**

Same expected session file as today (`claude --resume sid-102`, `claudek --resume sid-106`), with fixtures `agent 102 sid-102 busy` and `agent 106 sid-106 idle .claude-k`. Add:
```zsh
agent 103 sid-103 idle; print -r -- 'not json' >| $T/agents/.claude-k.json
is 'save-session: bad JSON from one config dir is ignored' "$(save_session $T/s/bad.session)" "saved 3 windows, 1 Claude sessions, 0 other commands to $T/s/bad.session"
```
(adjust the window set so window 6's session is the one lost).

- [ ] **Step 3: Run and watch them fail**

Run: `zsh zsh/functions/window-tests.zsh 2>&1 | grep -E 'FAIL|save-session'`
Expected: the save-session tests FAIL (no session files any more).

- [ ] **Step 4: Implement `_claude_agents` and use it in `save-session`**

Config dirs `(~/.claude(N/) ~/.claude-*(N/))`; per dir `CLAUDE_CONFIG_DIR=$dir claude agents --json 2>/dev/null | jq -r --arg d $dir '.[]? | select(.pid|type=="number") | "\(.pid)\t\(.sessionId)\t\($d)"' 2>/dev/null`. `save-session` calls it once before its loop and picks the line whose first field is `$pid`; the command name rule (`${${dir:t}#.}` minus `-`) and the `sessionId` / command regex checks stay.

- [ ] **Step 5: Run the suite**

Run: `zsh zsh/functions/window-tests.zsh`
Expected: all PASS except the title/session-file tests Task 5 rewrites (note which; they must be only `row`-label tests).

- [ ] **Step 6: Commit** — `save-session: find sessions with claude agents --json`

---

### Task 2: Watcher status from a cached, non-blocking `claude agents --json`

**Files:**
- Modify: `kitty/focus_watcher.py` (`session_status`, `window_state`, `poll`; remove `session_file`, `read_session`)
- Test: `kitty/tests/test_kittens.py` (sections from line 406 and 603)

**Interfaces:**
- Produces (module-level in `focus_watcher.py`):
  - `CLAUDE: str` — `shutil.which('claude') or os.path.expanduser('~/.local/bin/claude')`; tests overwrite it.
  - `config_dirs() -> list[str]` — `~/.claude` if a dir, then sorted `~/.claude-*` dirs.
  - `parse_agents(text: str, config_dir: str) -> dict[int, dict]` — pid → `{'status': str, 'session_id': str, 'config_dir': str}`; `{}` on bad input.
  - `agents: dict[int, dict]` — the last complete snapshot.
  - `refresh_agents(wait: bool = False) -> None` — if no batch is running, starts one `subprocess.Popen` per config dir (`env` with `CLAUDE_CONFIG_DIR`, stdin/stderr `DEVNULL`, stdout to a `tempfile.TemporaryFile` so a big listing can't fill a pipe); if a batch is running and every process has exited (or `wait=True`, which waits), parses all outputs into a new `agents` and clears the batch. A missing `CLAUDE` executable leaves `agents` empty.
  - `status_since(pid: int, status: str, now: float) -> float` — first sight of a pid records `(status, 0.0)` and returns `0.0`; a change records and returns `now`; otherwise returns the stored time.
- `agent_state(status, since, seen_at, looked_at)` is unchanged.

- [ ] **Step 1: Replace the session-file fixtures with a fake `claude` script**

`write_agents(config, *entries)` writes `agent_home/fake-agents/<config>.json`; a fake executable in `agent_home` cats `fake-agents/$(basename "$CLAUDE_CONFIG_DIR").json`. Set `fw.CLAUDE` to it and create `agent_home/.claude` and `.claude-k`. Each existing test that called `write_session(...)` then `fw.poll(boss)` now calls `write_agents(...)`, `fw.refresh_agents(wait=True)`, `fw.poll(boss)`.

- [ ] **Step 2: Add the new tests**

```python
check('parse_agents skips null pids and bad JSON', fw.parse_agents('[{"pid":null,"status":"busy"},{"pid":5,"status":"idle","sessionId":"s"}]', '/c') == {5: {'status': 'idle', 'session_id': 's', 'config_dir': '/c'}})
check('parse_agents: not JSON is nothing', fw.parse_agents('oops', '/c') == {})
check('status_since: first sight is 0', fw.status_since(900, 'idle', 5000.0) == 0.0)
check('status_since: unchanged keeps it', fw.status_since(900, 'idle', 6000.0) == 0.0)
check('status_since: a change is now', fw.status_since(900, 'busy', 7000.0) == 7000.0)
# Review Focus 4: restored seen_at, first sight of an idle session -> idle, not done
# Review Focus 3: fw.CLAUDE pointing at a missing file -> refresh_agents(wait=True) leaves agents == {} and poll publishes nothing
```
Plus: `refresh_agents()` without `wait` returns at once and leaves `agents` unchanged until a later call (fake script that sleeps 0.3s); `background` demotion still works with status from `agents` (`idle` → `background`, `busy` → `working`); `poll` calls `refresh_agents()`.

- [ ] **Step 3: Run and watch them fail**

Run: `kitty +launch kitty/tests/test_kittens.py 2>&1 | grep -E 'FAIL|failure'`
Expected: the new and converted tests FAIL.

- [ ] **Step 4: Implement**. First confirm the status words: with a real session sitting on a permission prompt, `claude agents --json` should say `waiting` (the session files did; seen so far: `idle`, `busy`). If it uses another word, `parse_agents` maps it to `waiting` and the test from Step 2 covers it. Then delete `session_file`, `read_session` and every remaining call (title code still uses them until Task 3: switch those calls to Task 3's sources in the same commit, or keep `window_title`/`window_hint` returning `''` until then).

- [ ] **Step 5: Run** `kitty +launch kitty/tests/test_kittens.py` — Expected: the state/background/notify tests PASS (title/hint tests may fail until Task 3).

- [ ] **Step 6: Commit** — `focus_watcher: status from claude agents --json, not session files`

---

### Task 3: Watcher title from the window title; `agent_hint` goes

**Files:**
- Modify: `kitty/focus_watcher.py` (`refresh`, `notify`, new `clean_title`, new `on_title_change`; remove `last_ai_title`, `prompt_in`, `last_prompt`, `session_title`, `window_title`, `window_hint`, `title_cache`, `prompt_cache`, `published_hint`)
- Test: `kitty/tests/test_kittens.py` (sections from lines 652 and 750 rewritten)

**Interfaces:**
- Produces: `clean_title(title: str) -> str` — strips a leading run of characters in Unicode categories `So`, `Sm`, `Sk`, `Zs` and `·`; returns `''` for `claude` / `Claude Code` (case-insensitive) or empty.
- `refresh` publishes `agent_title = clean_title(window.title)` while `claude_pid(window)` is non-zero, else unsets it; it unsets a left-over `agent_hint`.
- `on_title_change(boss, window, data)` — kitty watcher hook; calls `refresh(boss, window, is_looked_at(boss, window))`, swallowing errors like the other hooks.
- `notify` body: `tab.name` (empty for an untitled tab) and the cwd's basename, joined by ` › `.

- [ ] **Step 1: Write the failing tests**

```python
for raw, want in [('✳ Claude Code', ''), ('Claude Code', ''), ('claude', ''), ('', ''),
                  ('✳ Fix tabs', 'Fix tabs'), ('my renamed test', 'my renamed test'),
                  ('"TypeSpec lives in each service"', '"TypeSpec lives in each service"')]:
    check(f'clean_title {raw!r}', fw.clean_title(raw) == want, fw.clean_title(raw))
```
`AgentWindow` gains `title` and its `tabref()` a `name`. Tests: a claude window titled `✳ Fix tabs` publishes `agent_title == 'Fix tabs'` and redraws; retitled to `Claude Code` the var is unset; a window not running claude gets no `agent_title`; a window with a stale `agent_hint` var loses it on poll; `on_title_change` publishes at once; notification body for an untitled tab is `shop-api` (cwd basename only), for a tab named `proj` it is `proj › shop-api`.

- [ ] **Step 2: Run** `kitty +launch kitty/tests/test_kittens.py 2>&1 | grep FAIL` — Expected: the new tests FAIL.

- [ ] **Step 3: Implement**; delete the old title/hint tests and fixtures (`write_titled_session`, `transcript`, `write_session`).

- [ ] **Step 4: Run** `kitty +launch kitty/tests/test_kittens.py` — Expected: watcher sections PASS.

- [ ] **Step 5: Commit** — `focus_watcher: title from the window title; drop agent_hint`

---

### Task 4: Tab bar — untitled tabs show their project; no hint

**Files:**
- Modify: `kitty/tab_bar.py` (`draw_title`, `agent_entries`, module docstring; new `project_label`, `tab_label`)
- Test: `kitty/tests/test_kittens.py` (tab_bar sections from line 819)

**Interfaces:**
- Produces:
  - `project_label(cwd: str) -> str` — `_project_tab_name`'s rule without a subprocess: walk up from `cwd` to the first `.git`; a `.git` directory → its parent's name; a `.git` file (`gitdir: X`) → read `X/commondir` (relative to `X`), and if the resolved common dir's name is `.git`, its parent's name; otherwise (no repo, unreadable) `basename(cwd)`. Cached per cwd.
  - `tab_label(tab, title: str) -> str` — `title` when `tab` is None or `tab.name` is non-empty; else `project_label(tab.active_window.cwd_of_child)` when there is an active window with a cwd; else `title`.
- `draw_title` passes `tab_label(get_boss().tab_for_id(data['tab_id']), data.get('title', ''))` to `short_title`.
- `agent_entries`: an agent with no title shows just its marker, or `claude` when idle/background (the hint branch goes).

- [ ] **Step 1: Write the failing tests**

Using temp dirs: a repo (`git init`) → `project_label(repo/sub) == 'repo'`; a linked worktree (`git worktree add`) of it → `'repo'`; a plain dir → its basename. A fake tab with `name=''` and an active window in the repo draws `repo`, not the passed title `Fix tabs`; with `name='proj'` it draws the passed title. Hint tests replaced by: an untitled working agent shows only its marker.

- [ ] **Step 2: Run** `kitty +launch kitty/tests/test_kittens.py 2>&1 | grep FAIL` — Expected: new tests FAIL.

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run** `kitty +launch kitty/tests/test_kittens.py` — Expected: ALL OK.

- [ ] **Step 5: Commit** — `tab_bar: an untitled tab shows its project`

---

### Task 5: Pickers — titles from `agent_title`, project labels for untitled tabs

**Files:**
- Modify: `zsh/functions/project.zsh` (new `_project_kitty_tab_label`)
- Modify: `zsh/bin/window-list` (`_window_list_name`, `_window_list_tab_name`, both jq programs; source `project.zsh`)
- Modify: `zsh/bin/sw-preview:35-80` (source `project.zsh`)
- Modify: `zsh/functions/claude-session.zsh` (remove `_claude_session_file`, `_claude_session_title`, `_claude_session_title_from_file`; rewrite the header comment)
- Test: `zsh/functions/window-tests.zsh`, `zsh/functions/sw-tests.zsh`, `zsh/functions/project-tests.zsh`

**Interfaces:**
- Consumes: `_project_tab_name DIR` (existing).
- Produces: `_project_kitty_tab_label TITLE OVERRIDDEN CWD` — prints the last path component of `TITLE` when `OVERRIDDEN` is `true`; else `_project_tab_name "$CWD"` when `CWD` is set; else the last component of `TITLE`.
- `_window_list_name PROC AGENT_STATE AGENT_TITLE` (pid and hint arguments removed): a claude window's name is `AGENT_TITLE`, or `claude` with none.
- jq rows carry, per tab, `title_overridden // true` and the active window's `foreground_processes[0].cwd // cwd`; the window-list closed-row path and live path both use `_project_kitty_tab_label`, computed once per tab id.

- [ ] **Step 1: Update fixtures and write the failing tests**

`windows()` in `window-tests.zsh`: tab gains `title_overridden: true`; drop the `AGENT_HINT` field and the `session` helper's title uses. New/changed tests:
```zsh
is 'claude with no agent_title is just claude' "$(row 8)" '    claude h'
# untitled tab: header is the project of its active window (Review Focus 5: the active one is the overlay, cwd /p)
```
For the untitled-tab test give the tab `title: "Fix tabs", title_overridden: false` and an active overlay whose cwd is a temp git repo named `proj`; the header row must read `proj`. `sw-tests.zsh`: remove the session file at line 117 and the hint test (131–136); add an untitled-tab case. `project-tests.zsh`: `_project_kitty_tab_label 'a/b' true /x` → `b`; `_project_kitty_tab_label 'Fix tabs' false $repo/sub` → repo name; `_project_kitty_tab_label 'a/b' false ''` → `b`.

- [ ] **Step 2: Run** `zsh zsh/functions/window-tests.zsh; zsh zsh/functions/sw-tests.zsh; zsh zsh/functions/project-tests.zsh` — Expected: new tests FAIL.

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run the three suites plus `zsh zsh/functions/tidy-windows-tests.zsh`** — Expected: all PASS.

- [ ] **Step 5: Commit** — `pickers: titles from agent_title, project names for untitled tabs`

---

### Task 6: `advise` — vars only, project labels for untitled tabs

**Files:**
- Modify: `python/tidy-windows-advise/advise` (`build_rows`, `build_windows_payload`, `plan_moves`, the model prompt's state description; remove `_config_dirs`, `_read_json`, `_find_transcript`, `_last_ai_title`, `_title_from_session_file`, `_session_file`, `claude_session_name`, `agent_state`, `claude_agent_state` and the comment blocks about them)
- Test: `python/tidy-windows-advise/tests/test_advise.py`

**Interfaces:**
- `build_rows` rows gain `"tab_title_overridden": tab.get("title_overridden", True)`, `"is_active": bool(window.get("is_active"))`, `"agent_state"` (user var); lose `"agent_hint"`.
- `build_windows_payload`: `claude_session = row.get("agent_title")` for claude rows; `claude_state = claude_state_of(row.get("agent_state"))` for claude rows.
- `claude_state_of(agent_state: str | None) -> str` — `blocked`, `working`, `done`, `idle` pass through; `error` → `blocked`; `background`, anything else, or None → `idle`. (Every claude window thus has a state in `ACTIVE_AGENT_REASONS` and is never closed.)
- `tab_label(members: list[dict]) -> str` — `tab_name(tab_title)` when the tab's `tab_title_overridden`; else `project_label` of its active member (else its first). `plan_moves`' `owner` and `titled` use it.

- [ ] **Step 1: Write the failing tests**

```python
def test_claude_state_of_maps_watcher_states():
    assert [advise.claude_state_of(s) for s in ("blocked", "working", "done", "idle", "error", "background", None)] == \
        ["blocked", "working", "done", "idle", "blocked", "idle", "idle"]

def test_a_claude_window_without_agent_state_is_never_closed(): ...  # Review Focus 1: model says close -> keep
def test_build_windows_payload_title_is_the_agent_title_var(): ...
def test_plan_moves_untitled_tab_is_named_for_its_active_windows_project(): ...  # title "Fix tabs", title_overridden False
```
Delete the session-file, transcript, `agent_hint` and `claude_agent_state` tests (lines ~155–290, 459–480, 495).

- [ ] **Step 2: Run** `(cd python/tidy-windows-advise && uv run pytest)` — Expected: new tests FAIL.

- [ ] **Step 3: Implement**; the model prompt's state list (around line 494) mentions only the four states `claude_state_of` produces.

- [ ] **Step 4: Run** `(cd python/tidy-windows-advise && uv run pytest)` and `zsh zsh/functions/tidy-windows-tests.zsh` — Expected: all PASS.

- [ ] **Step 5: Commit** — `advise: agent vars instead of session files; untitled tabs by project`

---

### Task 7: `hunk-dock` named after the project

**Files:**
- Modify: `zsh/bin/hunk-dock:1-10, 48-55, 82` (source `project.zsh`; drop `caller_title`)
- Test: `zsh/functions/hunk-dock-tests.zsh:36-46`

**Interfaces:** Consumes `_project_tab_name DIR`. The launch gets `--title=$(_project_tab_name "$dir")`.

- [ ] **Step 1:** Change the expected launch at `hunk-dock-tests.zsh:46` to `--title=repo` (the fixture's caller window stays titled `claude`, proving the caller's title is no longer used).
- [ ] **Step 2: Run** `zsh zsh/functions/hunk-dock-tests.zsh` — Expected: FAIL (`--title=claude`).
- [ ] **Step 3: Implement**; update the header comment (the dock is named for the project so an untitled tab keeps its name while the dock is focused).
- [ ] **Step 4: Run** it again — Expected: PASS.
- [ ] **Step 5: Commit** — `hunk-dock: name the dock after the project`

---

### Task 8: Docs, `set_kitty_title`, and a live check in kitty

**Files:**
- Modify: `docs/project-picker.md` ("Claude session names", "Claude session state", "Tab markers and notifications", the `window`/`advise` paragraphs that mention hints, session files or `tab_name`)
- Modify: `CLAUDE.md` (add `kitty +launch kitty/tests/test_kittens.py` to "Running Tests"; mention of session names)
- Modify: `.claude/skills/install-scripts/SKILL.md` (the `set_kitty_title` requirement)
- Modify: memory note `project-supported-claude-interfaces.md` (what's done; what remains: hooks, duplicate notifications)
- Not in repo: `~/.zshrc` `set_kitty_title`

- [ ] **Step 1: Show the user the `~/.zshrc` change and apply it only with their yes**: `kitty @ set-window-title --temporary …`, and drop the `$PWD`-unchanged early return so the title is reset at every prompt (keep the `KITTY_LISTEN_ON` guard).
- [ ] **Step 2: Rewrite the docs**: what each source is now (window title → `agent_title`; `claude agents --json` → status for `background` and the fallback, session id for `save-session`; `_project_tab_name` rule for untitled tabs); remove the session-file, transcript, parked-job and pid-reuse explanations except one line of history pointing at this spec.
- [ ] **Step 3: Run every suite in CLAUDE.md "Running Tests"** — Expected: all pass.
- [ ] **Step 4: Live check** (after the user reloads kitty and opens a new shell): `kitten @ ls | jq '.. | .user_vars? // empty | select(.agent_state) | {agent_state, agent_title}'` shows titles for titled sessions and no `agent_hint`; detach a `claude` window into a new tab (no title) and check the tab bar shows its project; open the `window` picker and `tidy-windows --dry-run`. Report what was seen.
- [ ] **Step 5: Commit** — `docs: Claude sessions from the window title and claude agents --json`
