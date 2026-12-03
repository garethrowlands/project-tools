# Claude session lookup without Claude Code's internal files — design

## Intent

Our tools find out about the `claude` running in a kitty window (its title,
its state, its session id) by reading Claude Code's undocumented internal
files: `~/.claude*/sessions/<pid>.json` and the transcripts under
`~/.claude*/projects/`. Those can change in any Claude Code release, and
several workarounds exist only because of them (the pid-reuse guard, the
two-config-dirs-same-pid rule, the parked-job title lookup). The goal is to
get the same information from supported interfaces only, so a Claude Code
upgrade can't quietly break the tab bar, the pickers, `tidy-windows` or
session saving.

Background: `~/notes/personal/inbox/terminal-config.md` (OSC 7501,
notifications); the earlier step,
`docs/superpowers/specs/2026-11-04-program-status-agent-state-design.md`.

## Goals

- No reads of `~/.claude*/sessions/*.json` or of transcripts anywhere in the
  repo once this is done.
- A `claude` window's title comes from the terminal title Claude Code sets
  (documented: `claude --help` on `--name`; `CLAUDE_CODE_DISABLE_TERMINAL_TITLE`
  in the settings docs).
- pid → session id / status / config dir comes from `claude agents --json`.
- Tabs keep showing their project, including a tab you made by detaching a
  window by hand.

## Non-goals

- Hooks (deferred by the user).
- Duplicate notifications (Claude's own plus the watcher's) — deferred.
- Recovering what is lost with `statusUpdatedAt`, `waitingFor`, `nameSource`,
  `parkedJobId` beyond what is stated below — deferred.

## Anti-goals

- Blocking kitty: `focus_watcher.py` and `tab_bar.py` run inside kitty's
  process; nothing there may wait on a subprocess.
- A tab bar that shows conversation titles where a project name belongs.

## Decisions (made with the user)

### Titles: the window title, not the status line, not transcripts

Approaches considered:

1. **Status-line hook** — the status-line command gets the documented
   `session_name` (rename, else AI title) and publishes it with
   `kitty @ set-user-var`. Exact, but needs a hook script and a `kitty @`
   call per status-line run.
2. **Window title** (chosen) — Claude Code sets the terminal title to the
   same thing. Tested 2026-12-03 (Claude Code 2.1.335) in a window whose title
   wasn't locked: `claude` → `✳ Claude Code` → `Claude Code` → the AI title
   about 1s after the first reply; `/rename x` → `x` at once. No hook and no
   extra calls; every tool already gets the title from `kitty @ ls`.
3. Keep reading transcripts for the AI title — rejected: transcripts are
   internal too, and the user doesn't want to keep the AI-title lookups.

Consequences:

- `set_kitty_title` in the user's `~/.zshrc` (outside this repo, line ~389)
  must set the title with `kitty @ set-window-title --temporary`, so Claude
  can replace it, and must set it at every prompt rather than only when
  `$PWD` changes, so Claude's title doesn't linger after `claude` exits.
  This is an edit to the user's own dotfile: propose it, or make it with the
  user's say-so; document it in the install-scripts skill.
- A title of `claude` or `Claude Code` (with or without a leading symbol such
  as `✳`) means "no title yet". Strip a leading non-alphanumeric symbol and
  space from any title (a busy-spinner prefix is possible; turns in the test
  were too quick to see one).
- Parked windows (interactive session waiting on a background job): show
  whatever Claude puts in the window title; if that is "no title", show the
  project label. No `parkedJobId` lookup (user's choice).
- `agent_hint` (last prompt, from the transcript) is dropped. Until a title
  arrives a window shows the project label (user's choice).

### Session id, status, config dir: `claude agents --json`

- One call per config dir: `claude agents --json` for `~/.claude`, and with
  `CLAUDE_CONFIG_DIR=<dir>` for each other config dir (today `~/.claude-k`,
  `~/.claude-demo`). The config dir a session belongs to is the one whose call
  returned it. Output: an array of `pid, cwd, kind, sessionId, name, status,
  startedAt`; background jobs have `pid: null`; only live sessions.
- Parse stdout only (once, a run with stderr merged failed to parse); treat a
  failed call or bad JSON as "nothing known", never an error.
- ~0.12s per call.
- Keep the "foreground process is `claude` right now" guard (cheap).

### Tabs work out their project

kitty shows an untitled tab's active window title. With Claude's titles in
windows, an untitled tab would show a conversation. The user sometimes
detaches a window into a new tab by hand, so untitled tabs are normal.

- A tab with its own title (set by `switch-project`, `tidy-windows`, or by
  hand) keeps it.
- An untitled tab shows its project label: the rule of `_project_tab_name`
  in `zsh/functions/project.zsh` (the git common dir's parent's name, so
  worktrees share their repo's name; else the directory's basename), applied
  to the active window's cwd.
- Applies everywhere a tab's name is shown or matched: `kitty/tab_bar.py`
  (drawing), `advise`'s `tab_name` (matching tabs to projects),
  `window-list`'s tab header rows (and the tab name it saves with closed rows),
  `sw-preview`, and the watcher's notification body (`notify()` uses
  `tab.effective_title`). So the rule exists in both Python and zsh (zsh
  already has `_project_tab_name`).

## The change, by file

- **`kitty/focus_watcher.py`**
  - `agent_title` user var: set from the window's title (cleaned as above)
    while `claude` is the foreground process; unset otherwise. kitty's
    `on_title_change` watcher event can replace polling for it.
  - `agent_hint`: no longer published; clear any left over.
  - `session_status` (demotes OSC `working` to `background` when the
    conversation's turn is over): status from `claude agents --json`, run
    without blocking (e.g. `Popen` started on one poll, read on a later one)
    and cached between polls.
  - `window_state` fallback for windows with no OSC 7501 records: status from
    the same cached agents data. `statusUpdatedAt` is gone, so for "done
    since you last looked" the watcher stamps the time it saw the status
    change itself (builder's call how to seed it when kitty starts).
  - Remove `session_file`, `read_session`, `last_ai_title`, `last_prompt`,
    `prompt_in`, `session_title`, `window_hint` and their caches.
- **`kitty/tab_bar.py`** — `agent_hint` rendering goes; an untitled tab's
  label is its project label (above). Draws must stay fast: cache by cwd.
- **`zsh/bin/window-list`, `zsh/bin/sw-preview`** — title from the
  `agent_title` user var; with none yet, the name column shows `claude` (as
  the tab bar does for an idle agent — the row already ends with the project,
  so repeating it there adds nothing; my call); drop `agent_hint` and the
  `_claude_session_title` fallback. Untitled tabs' header rows use the project
  label.
- **`zsh/functions/claude-session.zsh`** — `_claude_session_file` and the
  title functions go; keep `_claude_session_marker`. A shared helper for
  "run `claude agents --json` across config dirs" may live here for
  `save-session`.
- **`zsh/bin/save-session`** — session id and config dir from
  `claude agents --json` (match on pid, including the suspended-claude case
  it already handles); command still named after the config dir (`claude`,
  `claudek`).
- **`python/tidy-windows-advise/advise`** — title from `agent_title`, else
  project label; state from the watcher's `agent_state` user var (as the
  pickers do), so `claude_agent_state`, `claude_session_name`,
  `_session_file`, the transcript helpers and the `agent_hint` use go;
  `tab_name` uses the project label for untitled tabs.
- **`zsh/bin/hunk-dock`** — name the Hunk window after the project label of
  `$dir`, not the calling window's title (which is now Claude's).
- **Docs** — `docs/project-picker.md` "Claude session names" and "Claude
  session state" rewritten; `CLAUDE.md` and the install-scripts skill where
  they mention titles, hints or session files; the `set_kitty_title` change.
- **Tests** — fakes for a `claude` on PATH printing canned JSON per
  `CLAUDE_CONFIG_DIR`; window titles in the fake `kitty @ ls` output; remove
  session-file fixtures; untitled-tab fixtures. Suites: `window-tests.zsh`,
  `sw-tests.zsh`, `tidy-windows-tests.zsh`, advise pytest.
  `focus_watcher.py` and `tab_bar.py` are tested in `kitty/tests/test_kittens.py`
  (`kitty +launch kitty/tests/test_kittens.py`, with fake windows and boss);
  their changes are tested there, with a fake `claude` script in place of the
  real one. The non-blocking `Popen` is also checked by hand in kitty.

## Checked, unaffected

`zsh/bin/window` (overlay copies its parent's title; still fine),
`window-list`'s title fallback for an unknown cwd, `btop-dock` (matches a
title it sets), `project.zsh:36` (compares tab titles; untitled tabs already
fail it), `kitty/demo` (sets its tab titles explicitly).

## Left to the builder

- Config-dir enumeration (today: `~/.claude*` with a `sessions/` subdir —
  itself internal layout; something like "`~/.claude` plus `~/.claude-*`
  directories" is fine).
- Cache lifetimes and the non-blocking mechanism in the watcher.
- How the tab bar tells an untitled tab from a titled one (kitty's `Tab.name`
  via the boss, or similar).
- Whether to keep the `agent_title` var name.
- Order of work; tests first.
