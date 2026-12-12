# tidy-windows: one tab per project, applied fully

Date: 2026-12-09. Size: small-to-medium change to `python/tidy-windows-advise/advise` and
`zsh/bin/tidy-windows`. Status: draft, awaiting approval.

## Intent

The convention is one kitty tab per project, with several windows inside it (worktrees
belong to their main repo's project). `tidy-windows` already plans moves towards this
(`plan_moves`), but applies it only partly. The user noticed it would not move the window
they ran it from onto a `project-tools` tab. This change makes it finish the job.

## Findings from investigating

- `protect_current_window` forces the window `tidy-windows` was launched from to `keep` and
  clears its `target_tab`. It exists to stop that window being *closed*, but it also
  blocks *moves*. On the user's real layout, `plan_moves` correctly says "move to a new
  project-tools tab"; protection discards it.
- Tested on throwaway windows in the user's kitty: `detach-window --stay-in-tab` on a
  window with an overlay on top moves the whole group (parent and overlay) together, so
  moving the current window is safe. Focus stays on the old tab; `kitty @ focus-tab
  --match id:<tab>` then selects the destination.
- Kitty closes a tab when its last window leaves or closes (tested). Empty tabs need no
  handling.
- Windows outside a git repo are already grouped by their directory's name
  (`project_key` falls back to `cwd`). This is the behaviour the user wants; it needs a
  test and a line in the docs, not new code.

## Goals

1. The current window can be moved to its project's tab. It is applied last, and
   afterwards focus goes to the tab it landed in.
2. Tabs titled with a path (or untitled) that belong to a project are renamed to the bare
   project name (unless the path already ends in it: the tab bar shows that as the name), as `switch-project` names its tabs. A later run is then unambiguous, and
   two tabs for one project (e.g. the two `KITS-App_ATG-Dev` tabs) merge reliably.
3. A tab with a tie between projects is no longer always left alone: a tied project that
   already has a home tab elsewhere is discounted (its windows leave for that home); if
   that leaves exactly one project, the tab belongs to it.
4. Non-git windows are treated as a project named by their directory, with tests.

## Non-goals

- Reordering tabs (the user doesn't need it).
- Cleaning up empty tabs (kitty does it).
- Any AI judgement in moves: planning stays deterministic.
- Making the current window closable. It is still never closed.

## Anti-goals

- The window the user is in must never be lost or left stranded. A failed move leaves it
  where it was and says so.
- No renaming of a tab the user titled on purpose (see rule 2 below).

## Approaches considered

- **A. Targeted fixes in the existing planner (chosen).** Relax the current-window
  protection to close-only, add a rename step and a tie-break pass to `plan_moves`, adjust
  the apply order in `bin/tidy-windows`. Small, builds on what is tested.
- **B. Compute a whole target layout (tab to project) and diff against reality.** Cleaner
  model, but a rewrite of tested code for the same outcome. Not worth it now.
- **C. Never move the current window; only print where it belongs.** Works, but the user
  dislikes it, and the test showed it is unnecessary.

## Design

### Current window (goal 1)

- `protect_current_window`: forces `close` to `keep`; a `move` stays. The row keeps the
  `· YOU ARE HERE` marker and its reason says it is never auto-closed.
- `bin/tidy-windows`: its guard refuses `close` of the current window, not `move`. The
  current window's move is applied after every other action. If it moved, look up the
  tab it is now in (`kitty @ ls --match id:<window>`; needed because a `new:` tab is only
  made as the move happens) and `kitty @ focus-tab --match id:<tab>`. A failed move is
  reported like any other failure, and focus is not changed.

### Renaming tabs (goal 2)

- `advise` emits a `rename` row for a project's home tab when its title is not the bare
  project name **and** the tab is untitled or titled with something containing `/`.
  A tab titled with a plain word is treated as the user's own choice and never renamed,
  even if it is owned by majority.
- The row carries a window id in the tab (the tab's first window) and the new name; the
  script runs `kitty @ set-tab-title --match window_id:<id> <name>` (the builder to
  confirm the exact match syntax against kitty's tab-match docs).
- Renames are applied after moves, so tabs that moves emptied are already gone. Only the
  home tab (the one windows consolidate onto) is renamed.
- Rows appear in the picker like moves (pre-selected, opt-out).

### Tie-break (goal 3)

`owner()` in `plan_moves` becomes two passes. Pass 1 is unchanged: a tied tab has no
owner. Homes are computed from the owned tabs. Pass 2 revisits tied tabs: of the tied
projects, drop those that have a home elsewhere; if exactly one project is left it owns
the tab, and homes are recomputed. Zero or several left: leave it alone, as now.

### Non-git windows (goal 4)

No code change. Add tests that two windows in the same non-git directory share a project
and that a window in a non-git directory is moved to a tab named for that directory. Note
in `docs/project-picker.md` that non-git windows are projects named by directory.

## Order of application in `bin/tidy-windows`

close, then moves (not the current window), then renames, then the current window's move,
then focus its tab.

## Testing

- `tests/test_advise.py`: current window keeps `move` but not `close`; rename rows (path
  title, untitled, plain-word title left alone, not emitted when the tab is not a home);
  tie-break (one project has a home elsewhere; both do; neither does); non-git grouping.
- `zsh/functions/tidy-windows-tests.zsh` (fake kitty): the current window's move comes
  last, `focus-tab` follows it, a `rename` row calls `set-tab-title`, a failed move of the
  current window skips focus and is reported, and a `close` of the current window is
  still refused.
- Update `docs/project-picker.md`'s `tidy-windows` and `advise` paragraphs.

## Left to the builder

The exact `set-tab-title` match syntax, the row format for `rename` in the TSV, label
wording for rename rows, and where `plan_moves` returns renames (a second return value or
a separate function).

## Calls I made (for the user to check)

- Plain-word tab titles are never renamed (rule in "Renaming tabs").
- Tie-break discounts projects that already have a home elsewhere.
- The current window's `move` is applied last, then focus follows it.
