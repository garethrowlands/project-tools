# focus: put work away at the weekend — design

## Intent

At the weekend the user wants to work on personal projects without work windows
in the way. Today one kitty holds everything, mostly work. They want a command,
run by hand, that shuts the work windows (and their Claude sessions) and later
brings them back as they were. Nothing needs to keep running while put away:
save-session already records what's needed to recover them.

## Goals

- `focus personal`: save the work windows, close them, bring back the personal
  windows saved last time.
- `focus work`: the mirror image.
- Claude agents come back resumed (`claude --resume` / `claudek --resume`), as
  after a kitty restart.
- A tab that mixes work and personal windows is handled window by window.

## Non-goals

- Switching automatically by day or time.
- Keeping put-away windows running (hidden tabs, a second kitty).
- Touching remote processes: a `kitten ssh` window into `abduco` on demi is
  closed like any other window, which only detaches; it comes back with its
  command typed at the prompt (save-session's existing behaviour).

## Anti-goals

- Losing a window: every closed window must be in the saved file first. If the
  save fails, nothing is closed.
- Killing a Claude mid-turn without saying so.
- Restored work windows landing in a duplicate tab beside the one that is
  still open.

## Approaches

- **A. A `focus` command on top of save-session (chosen).** Save the windows of
  one kind to a file with save-session's machinery, close them, open the other
  kind's file in the running kitty. Reuses the hard part (which agent to
  resume); the pickers, tab markers, autosave and restart recovery all keep
  working unchanged.
- B. Assign windows to kitty sessions and let kitty switch (`close_session`,
  `goto_session`). Explored and dropped (spike, 2026-12-05): a window's session
  is fixed when it is created (`launch --add-to-session`, or opened from a
  session window with its cwd) and nothing reassigns a running window. Moving a
  window into a session's tab makes tab matching (`--match-tab session:`,
  `tab_bar_filter`) count it, but `close_session` and
  `save_as_session --match=session:` go by the window's own session, so it is
  neither closed nor saved. Assigning at creation would need every way of
  opening a window to go through our code (brittle — kitty has many), and a
  window's session never follows a later `cd`. Sorting at switch time, by the
  folder a window is in then, has neither problem. kitty master (after
  0.51.1, unreleased as of 2026-12-05) adds `kitten @ set-session` and makes a
  window without a session count as its tab's; once released, `focus` could
  label the windows it sorts with a session as a bonus, but needs neither.
- C. Two kitty instances, quitting the work one. Breaks everything that assumes
  one kitty (`window`, `next-agent`, the watcher, the one restore file).

## Decided

- Command: `zsh/bin/focus personal|work`, run by hand.
- What is work (user): a window whose folder is under `~/gitlab.kfplc.com`.
  Everything else is personal. "Right now" — so the roots live in a config file
  (one path per line, `~` allowed), defaulting to `~/gitlab.kfplc.com` when the
  file is absent. *My call:* `~/.config/project-tools/work-roots`.
- Sorted per window, by its own folder (user: tabs sometimes mix). In a mixed
  tab only the work windows close; the saved file keeps the tab's name with
  just those windows.
- Files: `~/.config/kitty/sessions/work.kitty-session` and
  `personal.kitty-session`. A file that exists holds windows put away and not
  yet restored, so putting more away appends to it (*my call*). The existing
  hand-written two-tab `personal.kitty-session` counts as such: its tabs come
  back with the first `focus personal`.

## My calls (for the user to check)

- **Working agents block the switch.** If a Claude in a window about to close is
  mid-turn (`agent_state` = working, from the watcher), `focus` stops and names
  those windows; `--force` closes them anyway. Blocked, done and idle agents
  close without asking.
- **The window `focus` runs from is never closed.** If it is of the kind being
  put away, it stays open (not saved) and `focus` says so.
- **Restore into existing tabs.** Restored windows join an open tab with the
  same name (as `switch-project` finds a tab by title) rather than making a
  second one. So `focus` opens each saved window itself with `kitten @ launch`
  (the `cmd_at_shell_startup` data travels with it), into the open tab of that
  title or a new one. Not `goto_session FILE`: in kitty 0.51.1 it always builds
  new tabs, never joining an open tab of the same title, and does nothing if any
  window created in that session is still open (kitty source,
  `kitty/session.py` `create_session` / `window_for_session_name` and
  `kitty/tabs.py` `add_tabs_from_session` at v0.51.1, read 2026-12-05).
- **Restoring removes the file** it restored from (renamed to `.restored`), so
  running `focus work` twice doesn't bring the windows back twice.
- **A remote window** is sorted by the folder kitty reports for it.

## Left to the builder

- How save-session gains a window filter (an option taking window ids is the
  likely shape; its autosave use must not change).
- Test layout, following `window-tests.zsh`: fake `kitty`, temp `$HOME`.
- Docs: `docs/project-picker.md`, `CLAUDE.md` test list, the install-scripts
  skill (symlink for `focus`).
