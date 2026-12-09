# tidy-windows: one tab per project Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `tidy-windows` finish the one-tab-per-project job: move the window it was launched from, rename project tabs, and break ties between projects on a tab.

**Architecture:** `plan_moves` in `python/tidy-windows-advise/advise` gets a two-pass ownership step and exposes the project homes it computes; a new `plan_renames` uses them to name home tabs. `protect_current_window` stops blocking moves. `zsh/bin/tidy-windows` applies renames, close, moves, then the current window's move, then focuses the tab it landed in. Planning stays deterministic; zsh stays thin glue.

**Tech Stack:** Python 3 + pytest (`uv run pytest`), zsh, kitty remote control (`kitty @`).

**Spec:** `docs/superpowers/specs/2026-12-09-tidy-windows-one-tab-per-project-design.md`

## Global Constraints

- Work on a new branch `tidy-windows-one-tab-per-project` made from `main` (Task 0). The user has asked for this, so each task ends with a commit on that branch. Never push, and never commit to `main` or `remote-claude-sessions`.
- Python logic goes in `advise` with pytest tests; zsh stays thin.
- The current window is never closed. A failed move of it leaves it where it was and is reported.
- A tab titled with a plain word (no `/`, not untitled) is never renamed.
- Order of application: renames, close, moves (not the current window), the current window's move, then `focus-tab` to its tab. (Ruling: the spec put renames after moves; renames go first because the window id a rename row carries may be one the model recommends closing, and renaming a tab that later empties is harmless.)
- Non-goals: tab order, empty-tab cleanup (kitty does it), AI in moves.
- Test commands: `(cd python/tidy-windows-advise && uv run pytest)` and `zsh zsh/functions/tidy-windows-tests.zsh` (run from the repo root).

## Review Focus

1. The current window is due a `close` and has no planned move: it must end up `keep`, not vanish and not move (Task 1).
2. A `rename` row carries a window id that can also be the current window's id: `protect_current_window` must not turn the rename into a keep (Task 3).
3. The window id a rename row carries must be a non-overlay window of the project that stays in the home tab; overlays get closed and strays move away (Task 3).
4. A tab with an empty title and `tab_title_overridden` true must count as untitled for renaming (Task 3).
5. The current window's tab can't be found after the move (window gone): report it, skip focus, do not fail the run (Task 4).

---

### Task 0: Branch

**Files:** the untracked spec and this plan, under `docs/superpowers/`.

- [ ] **Step 1: Create the branch** with `git switch -c tidy-windows-one-tab-per-project main`. The two untracked files come along. Check with `git branch --show-current`. Expected: `tidy-windows-one-tab-per-project`.
- [ ] **Step 2: Commit** the spec and this plan: `git add docs/superpowers/specs/2026-12-09-tidy-windows-one-tab-per-project-design.md docs/superpowers/plans/2026-12-09-tidy-windows-one-tab-per-project.md` and commit with the message `docs: tidy-windows one tab per project spec and plan`.

### Task 1: The current window may be moved, never closed

**Files:**
- Modify: `python/tidy-windows-advise/advise:513-536` (`CURRENT_WINDOW_REASON`, `protect_current_window`)
- Test: `python/tidy-windows-advise/tests/test_advise.py:735-775`

**Interfaces:**
- Consumes: `_decline_close(row, reason)` (`advise:458`), which turns a `close` into the row's `planned_move` or a `keep`.
- Produces: `protect_current_window(final_rows, current_window_id)` where, for rows with `id == current_window_id` and `action != "rename"` (Task 3 adds that action): `close` goes through `_decline_close(r, CURRENT_WINDOW_REASON)`; `keep` gets `reason = CURRENT_WINDOW_REASON`; `move` is untouched; all get the `CURRENT_WINDOW_MARKER` in `label`. `CURRENT_WINDOW_REASON == "current window — never auto-closed"`.

- [ ] **Step 1: Rewrite the tests.** Replace `test_protect_current_window_overrides_move` with `test_protect_current_window_leaves_a_move_alone` (row `move` to tab 2: action stays `move`, `target_tab == 2`, reason unchanged, marker in label). Add `test_protect_current_window_close_with_a_planned_move_becomes_that_move` (row `close` with `planned_move: (2, "consolidate")` becomes `move`, `target_tab == 2`) and `test_protect_current_window_close_without_a_move_becomes_keep` (becomes `keep`, reason is `CURRENT_WINDOW_REASON`). Keep the existing close, other-rows, none and unmatched-id tests; the first one (`..._overrides_close`) has no `planned_move` key, so it still expects `keep` with `target_tab is None`.
- [ ] **Step 2: Run** `(cd python/tidy-windows-advise && uv run pytest tests/test_advise.py -k protect_current_window -v)`. Expected: the move and planned-move tests FAIL.
- [ ] **Step 3: Implement** the behaviour in the Interfaces block in `protect_current_window`, change `CURRENT_WINDOW_REASON`, and rewrite the docstring (it still says "regardless of ... a planned move").
- [ ] **Step 4: Run** the full suite `(cd python/tidy-windows-advise && uv run pytest)`. Expected: all PASS.
- [ ] **Final step: Commit** the files this task changed with the message `tidy-windows: the current window may be moved, never closed`.

### Task 2: Tie-break between projects, and non-git grouping tests

**Files:**
- Modify: `python/tidy-windows-advise/advise:304-344` (`plan_moves`)
- Test: `python/tidy-windows-advise/tests/test_advise.py` (plan_moves section, after line ~500)

**Interfaces:**
- Produces: `_plan(windows: list[dict]) -> tuple[dict[int, int | str], dict[str, int]]` returning `(moves, homes)` where `homes` is `{project_label: home_tab_id}` for projects that have a home. `plan_moves(windows)` keeps its signature and returns `_plan(windows)[0]`. Task 3 consumes `_plan`.

- [ ] **Step 1: Write failing tests** (use the existing `_w` helper):
  - `test_plan_moves_tied_tab_goes_to_the_one_project_without_a_home`: windows `_w(1,1,"/p/a",tab_title="a")`, `_w(2,2,"/p/a")`, `_w(3,2,"/p/b")`, `_w(4,3,"/p/b")`, `_w(5,3,"/p/c")`, `_w(6,4,"/p/c",tab_title="c")`. Tabs 2 (a,b) and 3 (b,c) are ties; a and c have homes (tabs 1, 4), b has none, so b owns both and its home is the lower tab, 2. Expect `{2: 1, 4: 2, 5: 4}`.
  - `test_plan_moves_tab_tied_between_projects_that_both_have_homes_stays_unowned`: `_w(1,1,"/p/a",tab_title="a")`, `_w(2,2,"/p/b",tab_title="b")`, `_w(3,3,"/p/a")`, `_w(4,3,"/p/b")`. Expect `{3: 1, 4: 2}`.
  - `test_plan_moves_tab_tied_between_projects_with_no_homes_is_left_alone`: `_w(1,1,"/p/a")`, `_w(2,1,"/p/b")`. Expect `{}`.
  - Non-git (no code change; build windows with `"git": None`): `test_plan_moves_non_git_windows_group_by_directory` (`/p/notes` windows in tabs 1 titled `notes` and 2: expect `{2: 1}`) and `test_plan_moves_non_git_stray_goes_to_a_tab_named_for_its_directory` (tab 1 titled `notes` holds a `/p/notes` window and a `/p/misc` window: expect `{<misc id>: "new:misc"}`).
- [ ] **Step 2: Run** `uv run pytest tests/test_advise.py -k plan_moves -v` (from `python/tidy-windows-advise`). Expected: only the first new test FAILS (the others pin existing behaviour).
- [ ] **Step 3: Implement** `_plan` by moving `plan_moves`' body into it and making ownership two-pass. Pass 1: as now, but a count tie records the set of tied labels (a title match or clear majority is an owner as before). Compute homes from owners (existing selection rule: titled tab, then most windows, then lowest id). Pass 2: for each tied tab, drop tied labels that have a home (a tied tab is unowned, so any such home is elsewhere); if exactly one label remains it owns the tab. Recompute homes once, then build `moves` as today. Update the `plan_moves` docstring.
- [ ] **Step 4: Run** the full suite. Expected: all PASS.
- [ ] **Final step: Commit** the files this task changed with the message `tidy-windows: break ties between projects on a tab`.

### Task 3: Rename project home tabs

**Files:**
- Modify: `python/tidy-windows-advise/advise` (new `plan_renames`, `merge_renames`, `to_fzf_tsv`, `_ACTION_ORDER`, `protect_current_window`, `main`)
- Test: `python/tidy-windows-advise/tests/test_advise.py`

**Interfaces:**
- Consumes: `_plan(windows)` from Task 2; `tab_label`, `tab_name`, `project_label`.
- Produces:
  - `plan_renames(windows: list[dict]) -> dict[int, str]`: `{window_id: new_tab_name}`. For each project with a home, if the home tab is untitled (`tab_title_overridden` false, or an empty title) or its title contains `/`, and it is not already the bare name, emit one entry. The window id is a non-overlay window of that project in the home tab (lowest id).
  - `merge_renames(final_rows: list[dict], windows: list[dict], renames: dict[int, str]) -> list[dict]`: appends one row per rename: `{"id": window_id, "action": "rename", "target_tab": name, "reason": <wording of your choice, naming the tab>, "label": f"{name} tab", "claude_state": None, "running": [], "is_overlay": False, "planned_move": None}`.
  - TSV line for it: `<window id>\trename\t<name>\t[RENAME tab→<name>] ...`. `render_dry_run` shows it like any row. `_ACTION_ORDER["rename"] = 0`.
  - `protect_current_window` skips rows whose action is `rename` entirely (no marker, no reason change).

- [ ] **Step 1: Write failing tests** for `plan_renames` (all with `_w`; "home" means `plan_moves` would consolidate onto it):
  - path title: `_w(1,1,"/p/a",tab_title="github.com/me/a")` gives `{1: "a"}`.
  - untitled: `_w(1,1,"/p/a",tab_title="Fix tabs",overridden=False,active=True)` gives `{1: "a"}`.
  - empty overridden title: `_w(1,1,"/p/a",tab_title="")` gives `{1: "a"}`.
  - plain word kept: two `/p/a` windows in tab 1 titled `work` gives `{}`.
  - already bare: tab titled `a` gives `{}`.
  - not a home: tab 1 titled `a` (window 1), tab 2 untitled with one `/p/a` window (window 2) gives `{}` (tab 2 is not the home).
  - overlay never carries it: tab 1 untitled holding an overlay `{**_w(1,1,"/p/a",overridden=False), "is_overlay": True}` and `_w(2,1,"/p/a",overridden=False)` gives `{2: "a"}`.
  - new tab not renamed: a stray window planned as `new:foo` produces no entry.
  Then tests for the rows: `test_merge_renames_adds_a_rename_row`, `test_to_fzf_tsv_rename_row_columns` (cols `[id, "rename", name, "[RENAME …"]`), `test_protect_current_window_leaves_a_rename_row_alone` (rows: current window's own `keep` row and a `rename` row with the same id; rename row's action, reason and label are unchanged).
- [ ] **Step 2: Run** `uv run pytest tests/test_advise.py -v`. Expected: the new tests FAIL (functions missing).
- [ ] **Step 3: Implement** `plan_renames` and `merge_renames` as above, the rename tag in `to_fzf_tsv` (checked before the `new:` string branch, since `target_tab` is a string), `_ACTION_ORDER`, the `protect_current_window` skip, and in `main` call `final_rows = merge_renames(final_rows, windows, plan_renames(windows))` after the protections.
- [ ] **Step 4: Run** the full suite. Expected: all PASS.
- [ ] **Step 5: Dry-run check on the live layout:** `kitty @ ls | python/tidy-windows-advise/advise --dry-run --current-window-id "$(kitty @ ls --match state:overlay_parent | jq -r '.[].tabs[].windows[].id' | head -1)"`. Expected: the current window shows a move (with the YOU ARE HERE marker) if it is off its project's tab, and rename rows appear for path-titled or untitled home tabs. Run it from a window that is not the one under test, as the handoff notes about `is_self`.
- [ ] **Final step: Commit** the files this task changed with the message `tidy-windows: rename project home tabs`.

### Task 4: Apply order, current window last, focus, renames in `bin/tidy-windows`

**Files:**
- Modify: `zsh/bin/tidy-windows:62-118`
- Test: `zsh/functions/tidy-windows-tests.zsh`

**Interfaces:**
- Consumes: TSV rows `id<TAB>action<TAB>target<TAB>display` with `action` in `close|move|rename`; `current_window_id` (already set at line 23).
- Produces: behaviour per the order in Global Constraints. A `rename` row runs `kitty @ set-tab-title --match window_id:<id> <name>` (confirm the match syntax with `kitten @ set-tab-title --help` first; use whatever kitty documents for matching the tab containing a window id). Summary line gains `, renamed N` only when N > 0.

- [ ] **Step 1: Extend the test harness.** Make the fake `kitty` configurable by environment: print `[{"tabs":[{"windows":[{"id":$CUR}]}]}]` for `@ ls --match state:overlay_parent` when `CUR` is set, print `[{"tabs":[{"id":42}]}]` for `@ ls --match id:*` unless `NO_TAB` is set, and return 1 for `detach-window` on `--match id:$FAIL_ID`. Add a helper that writes the fake advise's TSV for a scenario and resets `kitty.calls`. Existing assertions must still pass untouched.
- [ ] **Step 2: Write failing scenarios** (each asserts on `kitty.calls` order and the output tail):
  - Current window 7 has a `move` to tab 2, other rows are `close` 5 and `move` 8 to tab 3 and `rename` 9 to `foo`: calls occur in order `set-tab-title --match window_id:9 foo`, close 5, detach 8, detach 7, `focus-tab --match id:42`. (Use line numbers from `grep -n` to compare order.)
  - A `close` row for the current window is refused: no `close-window` call, output says `refusing to close the current window`, summary `skipped 1`.
  - A failed move of the current window (`FAIL_ID=7`): no `focus-tab` call, the failure is reported in the output.
  - `NO_TAB` set (the tab lookup comes back empty): no `focus-tab` call, a message says the tab was not found, the script exits 0.
  - A `rename` row alone: `set-tab-title` called with the name; no `focus-tab` call.
- [ ] **Step 3: Run** `zsh zsh/functions/tidy-windows-tests.zsh`. Expected: new scenarios FAIL, the old ones PASS.
- [ ] **Step 4: Implement** in `bin/tidy-windows`. Turn the loop body into a function applied over the selection in phases (rename, then close, then move), deferring the current window's `move` row. The guard refuses only `close` of the current window (`skipped++`, message as above). After the phases, apply the deferred move with the same detach code; on success look up the tab (`kitty @ ls --match id:$current_window_id | jq -r '.[].tabs[].id' | head -1`), then `kitty @ focus-tab --match id:<tab>`; if the lookup is empty, add a note to the failures list and skip focus. Update the header comments that say the current window is never moved.
- [ ] **Step 5: Run** `zsh zsh/functions/tidy-windows-tests.zsh`. Expected: all PASS, exit 0.
- [ ] **Step 6: Live smoke test** (kitty, throwaway tabs only; leave the user's tabs alone): open a tab with two windows in a scratch directory, run `tidy-windows` from a third tab's window whose project differs, and confirm that a current-window move lands and focus follows. If it cannot be done without touching the user's windows, skip and say so.
- [ ] **Final step: Commit** the files this task changed with the message `tidy-windows: apply the current window's move last and focus its tab`.

### Task 5: Docs

**Files:**
- Modify: `docs/project-picker.md` (the `tidy-windows` and `advise` paragraphs)

- [ ] **Step 1: Update** the paragraphs: the current window can be moved (applied last, focus follows) but never closed; home tabs titled with a path or untitled are renamed to the bare project name, plain-word titles never; tie-break rule; non-git windows are projects named by their directory; application order.
- [ ] **Step 2: Check** with `rg -n "never auto-closed/moved|keep.*current window" docs zsh python` that no stale statement that the current window is never moved remains, and fix any hit. Then run both test commands from Global Constraints once more. Expected: all PASS.
- [ ] **Final step: Commit** the files this task changed with the message `docs: tidy-windows one tab per project`.
