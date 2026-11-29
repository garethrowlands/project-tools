# IDE Project Switcher Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `ctrl+cmd+i` lists the projects open in VS Code and IntelliJ IDEA, and a two-character code or a click switches to one.

**Architecture:** Project names come from each IDE's Window menu, read with `hs.axuielement`; choosing presses that menu item. Pure logic (names, codes, typing) is in `ide-projects.lua`; the overlay and `hs.*` calls are in `ide-switch.lua`.

**Tech Stack:** Hammerspoon Lua.

**Spec:** `docs/superpowers/specs/2026-11-29-ide-project-switcher-design.md`

## Global Constraints

- Shortcut `ctrl+cmd+i`; bundle IDs `com.jetbrains.intellij` and `com.microsoft.VSCode`.
- Alert text with nothing open: `No IDE projects open`. Overlay title `Switch to project`, footer `esc  cancel`.
- Every code is exactly two characters from `a-z0-9`.
- Never launch an IDE.
- `profiles.lua` and `profile-switch.lua` are not modified. `ide-switch.lua` has its own overlay and reuses only `profiles.inside`, `profiles.rowAt` and `profiles.swallows`.
- Walk `AXMenuBar`; do not use `app:getMenuItems()`.
- The repository is public: no real employer, client or project names (other than this repo's) in committed files or commit messages. This includes anything copied from menu output.
- `~/.hammerspoon/init.lua` links to the main checkout, so live checks only see files there.
- `hs -c` is flaky: wrap in `timeout`, retry, and write results to a file if output is empty. Preload `hs.axuielement`.

## Review Focus

- VS Code titles with an unsaved marker, no folder, ` — ` in the file part, or ` (Workspace)`: the project name is still right (Task 2).
- The marker item is missing from a Window menu (IDE update, other language): an alert naming the IDE, not a silent "nothing open" (Tasks 2, 3).
- Two projects with the same name in one IDE: each row reaches its own window (Tasks 2, 3).
- Many names sharing a first letter: codes stay unique and two characters (Task 2).
- Two processes of one IDE (`open -n` starts these): both are listed, and choosing presses the right one's menu (Task 3).

---

### Task 1: Check what the Window menus do

Throwaway scripts in the scratchpad; nothing but findings is committed.

**Files:**
- Modify: `docs/superpowers/specs/2026-11-29-ide-project-switcher-design.md` (the "Check first" section)

**Interfaces:**
- Produces: for each IDE, the marker item and the menu layout with zero, one and several projects. Task 2's `menuProjects` assumes the layout below; correct its tests first if the findings differ.

Assumed layout: marker item (`Merge All Project Windows` / `Arrange in Front`), then a blank title, then one item per project up to the next blank or the end.

- [ ] **Step 1:** With two projects open in each IDE, write each Window menu's item titles to a scratchpad file.
- [ ] **Step 2:** Ask the user to put a target window on another Space, then full screen, then minimised. For each, run a script that waits 3 seconds, presses its menu item (`performAction("AXPress")`) and calls `app:activate()`. Expected: the target window ends up focused and visible every time. Record which order of press and activate works.
- [ ] **Step 3:** Ask the user to close down to one project, then none (IDE still running), and dump the menu again each time.
- [ ] **Step 4:** If any case in Step 2 fails, **stop** and return to the choice of approach with the user. Otherwise replace "Check first" with a "Checked" section stating the results, with no real project names.
- [ ] **Step 5:** Commit: `docs: what the IDE Window menus do`

### Task 2: Pure logic

**Files:**
- Create: `hammerspoon/ide-projects.lua`
- Test: `hammerspoon/ide-projects-tests.lua` (same shape as `profiles-tests.lua`; returns `"ide-projects-tests: N passed"`)

**Interfaces:**
- Produces:
  - `M.APPS`: array of `{bundleID, name, marker}`, names `"IntelliJ IDEA"` and `"VS Code"`.
  - `M.projectName(bundleID, title) -> string`
  - `M.menuProjects(bundleID, titles) -> {{name, bundleID, index, nth}, ...}`, or `nil` when the marker is not in `titles`. `index` is the position in `titles`; `nth` counts same-named projects from 1.
  - `M.rows(found) -> found` sorted by lower-cased name, then bundle ID, then `index`, each with a `code`. Extra fields are kept.
  - `M.press(rows, typed, key) -> action, value`: `("typed", string)`, `("choose", row)` or `("close")`. `key` is a character, `"delete"` or `"escape"`.

- [ ] **Step 1: Write the failing tests**

```lua
local IJ, VS = "com.jetbrains.intellij", "com.microsoft.VSCode"

check(p.projectName(VS, "main.lua — project-tools") == "project-tools", "file and project")
check(p.projectName(VS, "project-tools") == "project-tools", "no file")
check(p.projectName(VS, "● a — b.md — notes") == "notes", "unsaved, dash in file")
check(p.projectName(VS, "● Untitled-1") == "Untitled-1", "unsaved, no folder")
check(p.projectName(VS, "x.ts — shop (Workspace)") == "shop", "workspace")
check(p.projectName(IJ, "catalog-data") == "catalog-data", "plain")
check(p.projectName(IJ, "catalog-data [~/a/catalog-data]") == "catalog-data", "path suffix")

local ij = p.menuProjects(IJ, {"Minimize", "", "Merge All Project Windows", "", "demo", "demo"})
check(#ij == 2 and ij[1].name == "demo" and ij[1].bundleID == IJ and ij[1].index == 5
      and ij[1].nth == 1 and ij[2].index == 6 and ij[2].nth == 2, "intellij, same name twice")
local vs = p.menuProjects(VS, {"Arrange in Front", "", "a.lua — one", "", "Other"})
check(#vs == 1 and vs[1].name == "one", "stops at the next blank")
check(#p.menuProjects(VS, {"Bring All to Front", "Arrange in Front"}) == 0, "none open")
check(p.menuProjects(VS, {"Minimize", "", "one"}) == nil, "no marker")
check(#p.menuProjects(IJ, {"Merge All Project Windows", "", "IntelliJ IDEA Home"}) == 0, "welcome screen")

local function codes(...)
    local found = {}
    for i, name in ipairs({...}) do found[i] = {name = name, bundleID = IJ, index = i} end
    local out = {}
    for i, r in ipairs(p.rows(found)) do out[i] = r.name .. "=" .. r.code end
    return table.concat(out, " ")
end
check(codes("project-tools", "catalog-search", "catalog-data")
      == "catalog-data=cd catalog-search=cs project-tools=pt", "initials, sorted")
check(codes("notes") == "notes=no", "one word")
check(codes("Big_red.box") == "Big_red.box=br", "separators, case, three words")
check(codes("catalog-search", "cart-service") == "cart-service=cs catalog-search=ca", "clash")
check(codes("catalog-data", "catalog-data") == "catalog-data=cd catalog-data=ca", "same name")

local many = {}
for i = 1, 40 do many[i] = {name = "c-" .. i, bundleID = IJ, index = i} end
local seen = {}
for _, r in ipairs(p.rows(many)) do
    check(r.code:match("^[a-z0-9][a-z0-9]$") and not seen[r.code], "unique code " .. r.code)
    seen[r.code] = true
end
for _, name in ipairs({"x", "é", "---"}) do
    check(p.rows({{name = name, bundleID = IJ, index = 1}})[1].code:match("^[a-z0-9][a-z0-9]$"),
          "two characters for " .. name)
end

local list = {{code = "cd"}, {code = "cs"}}
local a, v = p.press(list, "", "c"); check(a == "typed" and v == "c", "first key")
a, v = p.press(list, "c", "s"); check(a == "choose" and v == list[2], "second key")
a, v = p.press(list, "c", "delete"); check(a == "typed" and v == "", "backspace")
a, v = p.press(list, "", "delete"); check(a == "typed" and v == "", "backspace when empty")
check(p.press(list, "", "z") == "close", "no match")
check(p.press(list, "c", "z") == "close", "no match on second key")
check(p.press(list, "c", "escape") == "close", "escape")
```

- [ ] **Step 2: Run to verify failure**

Run: `timeout 20 hs -c 'return dofile("'$PWD'/hammerspoon/ide-projects-tests.lua")'`
Expected: error, `ide-projects.lua` not found.

- [ ] **Step 3: Implement the interfaces above in `hammerspoon/ide-projects.lua`**

No `hs.*`. Code assignment, one pass over the sorted rows: words are the name split on `-`, `_`, `.` and space, lower-cased, keeping only `a-z0-9`, empty words dropped. Preferred code: first characters of the first two words, or the first two characters of a single word. If it is taken or shorter than two characters, keep the first character and try, in order: each later character of the joined words, then `a-z0-9`; then any unused pair. A name with no usable characters takes any unused pair.

- [ ] **Step 4: Run the tests**

Same command. Expected: `ide-projects-tests: N passed`.

- [ ] **Step 5: Commit**: `hammerspoon: IDE project switcher logic`

### Task 3: Overlay, switching and shortcut

**Files:**
- Create: `hammerspoon/ide-switch.lua` (follow `hammerspoon/profile-switch.lua`)
- Modify: `hammerspoon/init.lua` (after the `profileSwitch` block)
- Modify: `CLAUDE.md` (test command beside `profiles-tests.lua`; an Architecture bullet)

**Interfaces:**
- Consumes: Task 2's module; `profiles.inside`, `profiles.rowAt`, `profiles.swallows`; Task 1's press/activate order.
- Produces: `M.start({mods, key}) -> api` with `show()`, `hide()`, `press(key)`, `isShown()`; global `ideSwitch`, started with `{mods = {"ctrl", "cmd"}, key = "i"}`.

Behaviour the code must have:

- Read every running process of each bundle ID; each found project also carries its `app`. No marker in a menu, or no menu: alert `<IDE name>: can't read the Window menu`, and still list the other IDE. Nothing found and no such failure: `No IDE projects open`.
- Rows: code, the app's icon (`hs.image.imageFromAppBundle`), name. After one character, rows whose code does not start with it are drawn dimmed, and the typed character is highlighted in the others.
- A modal hotkey binds every `a-z0-9`, `escape` and `delete` to `press` (so keys are still caught under secure input). The event tap swallows any other key, closing for Cmd or Ctrl and otherwise rejecting (`tapAction`; a rejected key leaves the list open, see the spec); autorepeat is swallowed without closing.
- Mouse: hover highlights, left click on a row chooses, click outside closes and passes through (as in `profile-switch.lua`, including choosing from a timer).
- Choosing re-reads that process's menu, takes the project with the same `name` and `nth`, presses it and activates the app. Alerts: `<name>: no longer open`, `<name>: couldn't choose it in the menu`.
- IntelliJ's menu can be stale until it is in front (see the spec's "Checked"). So after activating, re-read the menu once the app is frontmost (from a timer); if the project has gone, alert `<name>: no longer open`. Check by hand that a closed project's row does this; if the menu does not refresh, use `app:activate(true)`.

- [ ] **Step 1: Write `ide-switch.lua`, wire it in `init.lua`, reload Hammerspoon**

After `hs.reload()` the calling `hs -c` may report an invalid ipc port; that is expected.

- [ ] **Step 2: Smoke check from the shell**

Run: `timeout 20 hs -c 'ideSwitch.show(); local s = ideSwitch.isShown(); ideSwitch.press("escape"); return tostring(s) .. " " .. tostring(ideSwitch.isShown())'`
Expected: `true false` (with at least one IDE project open).

- [ ] **Step 3: Check by hand with the user**

Each must pass: switch by code in each IDE; switch by click; Backspace; wrong key closes and types nothing in the editor; Esc; click outside; shortcut toggles; a window on another Space and one full screen; nothing open shows the alert; a project closed while the list is up alerts; two same-named projects each reach their own window; a second IntelliJ process (`open -n`) is listed and reachable; `ctrl+cmd+b` still works.

- [ ] **Step 4: Run both test files**

Run: `ide-projects-tests.lua` as above and the same for `profiles-tests.lua`. Expected: all pass.

- [ ] **Step 5: Update `CLAUDE.md`**, naming the three files, the shortcut and the spec.

- [ ] **Step 6: Commit**: `hammerspoon: switch to an open IDE project with ctrl+cmd+i`
