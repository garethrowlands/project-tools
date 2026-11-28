# Browser Profile Switcher Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `ctrl+alt+b`, then one letter, brings up that browser profile's existing window.

**Architecture:** `hammerspoon/profiles.lua` holds the pure logic (query, parsing, menu item choice, `open` arguments). `hammerspoon/profile-switch.lua` is the `hs.*` glue: it reads OpenIn's database, draws the overlay and presses the browser's Profiles menu item. `init.lua` starts it.

**Tech Stack:** Hammerspoon Lua (`hs.sqlite3`, `hs.axuielement`, `hs.canvas`, `hs.hotkey.modal`).

**Spec:** `docs/superpowers/specs/2026-11-28-browser-profile-switcher-design.md`

## Global Constraints

- OpenIn's database is only ever opened read-only:
  `~/Library/Group Containers/4QE86VV38D.app.loshadki.OpenIn/Library/Application Support/OpenIn/local.sqlite`
- Entries are read each time the overlay opens.
- The repo is public: no real profile, employer or client names in code, tests, docs or commit messages. Use made-up ones.
- The menu is `Profiles` (English UI).
- Never use `open -n`: it opens a new window even when the profile has one.

## Review Focus

- An OpenIn entry with no letter, a multi-character letter, or a letter already used: skipped (first wins), the rest still work.
- A display name containing `(`, `-`, `.` or `%`: matched literally.
- A display name that is part of another's (`Work` and `Work Old`): only the exact or bracketed name matches.
- A profile entry with an empty display name: an error, never an arbitrary menu item.
- A profile entry with an empty profile directory while the browser is not running: the browser is started without `--profile-directory`.

---

### Task 1: Pure logic

**Files:**
- Create: `hammerspoon/profiles.lua`
- Test: `hammerspoon/profiles-tests.lua`

**Interfaces:**
- Produces (module returns a table):
  - `QUERY: string` — selects the `https` handler's apps in `ZAPPORDER` order, with columns aliased `key, label, bundle, useProfiles, dir, display, icon`. Join: `ZOPENINHANDLERAPP.ZHANDLER = ZOPENINHANDLER.Z_PK` where `ZSCHEME = 'https'`; other columns are `ZCUSTOMKEY, ZNAME, ZBUNDLEIDENTIFIER, ZBROWSERUSEPROFILES, ZBROWSERPROFILENAME, ZBROWSERPROFILEDISPLAYNAME, ZBROWSERPROFILEICON`.
  - `entries(rows) -> {{key, label, bundleID, useProfiles: boolean, dir: string, display: string, icon: string|nil}}` — `rows` are tables keyed by those aliases; `useProfiles` is true when the column is `1`; keys are lowercased; missing `dir`/`display` become `""`.
  - `menuItem(titles: string[], display: string) -> index | nil, "none"|"ambiguous"`
  - `openArgs(entry) -> string[]` — arguments for `/usr/bin/open`.

- [ ] **Step 1: Write the failing tests**

Follow `hammerspoon/stack-tests.lua` (same header comment, `check` helper, load by `here`, return a summary string).

```lua
local p = dofile(here .. "/profiles.lua")
local function row(key, label, extra)
    local r = {key = key, label = label, bundle = "com.example.browser", useProfiles = 1,
               dir = "Profile 1", display = label}
    for k, v in pairs(extra or {}) do r[k] = v end
    return r
end

-- entries
local e = p.entries({row("A", "Acme"), row("", "No letter"), row("ab", "Two"),
                     row("a", "Duplicate"), row("s", "Plain", {useProfiles = 0})})
check(#e == 2, "unusable and duplicate letters skipped")
check(e[1].key == "a" and e[1].label == "Acme" and e[1].bundleID == "com.example.browser"
      and e[1].useProfiles == true and e[1].dir == "Profile 1", "fields")
check(e[2].useProfiles == false, "entry without profiles")

-- menuItem
local titles = {"Pat", "Pat (Acme)", "", "Home", "Work Old", "A.b (x-y%)", "Add Profile…"}
check(p.menuItem(titles, "Acme") == 2, "bracketed name")
check(p.menuItem(titles, "Home") == 4, "exact name")
check(p.menuItem(titles, "A.b (x-y%)") == 6, "literal punctuation")
check(select(2, p.menuItem(titles, "Work")) == "none", "no partial match")
check(select(2, p.menuItem(titles, "")) == "none", "empty display matches nothing")
check(select(2, p.menuItem({"Home", "Pat (Home)"}, "Home")) == "ambiguous", "two matches")
check(p.menuItem({"Ho\u{200B}me"}, "Home") == 1, "invisible characters ignored")

-- openArgs
local function joined(entry) return table.concat(p.openArgs(entry), "|") end
check(joined(e[1]) == "-b|com.example.browser|--args|--profile-directory=Profile 1", "with profile")
check(joined(e[2]) == "-b|com.example.browser", "without profiles")
check(joined({bundleID = "x", useProfiles = true, dir = ""}) == "-b|x", "empty directory")

-- QUERY, against an in-memory copy of the columns it reads
local db = hs.sqlite3.open_memory()
assert(db:exec([[
  create table ZOPENINHANDLER (Z_PK integer, ZSCHEME text);
  create table ZOPENINHANDLERAPP (ZHANDLER integer, ZAPPORDER integer, ZCUSTOMKEY text, ZNAME text,
    ZBUNDLEIDENTIFIER text, ZBROWSERUSEPROFILES integer, ZBROWSERPROFILENAME text,
    ZBROWSERPROFILEDISPLAYNAME text, ZBROWSERPROFILEICON blob);
  insert into ZOPENINHANDLER values (1, 'https'), (2, 'mailto');
  insert into ZOPENINHANDLERAPP values
    (1, 3, 'b', 'Second', 'x', 1, 'Default', 'Home', null),
    (1, 0, 'a', 'First', 'y', 0, null, null, null),
    (2, 1, 'm', 'Mail', 'z', 0, null, null, null);
]]) == hs.sqlite3.OK)
local got = {}
for r in db:nrows(p.QUERY) do got[#got + 1] = r end
db:close()
check(#got == 2 and got[1].label == "First" and got[2].label == "Second", "https apps in order")
check(got[2].key == "b" and got[2].bundle == "x" and got[2].useProfiles == 1
      and got[2].dir == "Default" and got[2].display == "Home", "column aliases")
```

- [ ] **Step 2: Run to verify failure**

Run: `hs -c 'return dofile("'$PWD'/hammerspoon/profiles-tests.lua")'`
Expected: error, cannot open `profiles.lua`.

- [ ] **Step 3: Implement `hammerspoon/profiles.lua`**

No `hs.*`. `menuItem` removes U+200B–U+200F, U+2060 and U+FEFF from both sides, then accepts a title equal to `display` or ending with ` (display)`, compared as plain strings (no Lua patterns on `display`). A usable key is one ASCII letter or digit.

- [ ] **Step 4: Run to verify it passes**

Same command. Expected: the summary string, no error.

- [ ] **Step 5: Commit** (with the spec and this plan)

```bash
git add hammerspoon/profiles.lua hammerspoon/profiles-tests.lua docs/superpowers/specs/2026-11-28-browser-profile-switcher-design.md docs/superpowers/plans/2026-11-28-browser-profile-switcher.md
git commit -m "hammerspoon: browser profile switcher logic"
```

### Task 2: Overlay, switching and wiring

**Files:**
- Create: `hammerspoon/profile-switch.lua`
- Modify: `hammerspoon/init.lua` (header comment; start the module near `pointerFollow`)
- Modify: `~/.skhdrc` (outside the repo: remove the `ctrl + alt - b` line)
- Modify: `CLAUDE.md` (add the test command under Running Tests; an Architecture bullet)

**Interfaces:**
- Consumes: Task 1's `QUERY`, `entries`, `menuItem`, `openArgs`.
- Produces: `dofile(...).start({mods = {"ctrl", "alt"}, key = "b"}) -> {show, choose(letter), hide}`; `init.lua` keeps it in the global `profileSwitch`.

- [ ] **Step 1: Write the module**

- `show`: open the database with `hs.sqlite3.open(path, hs.sqlite3.OPEN_READONLY)`, run `QUERY`, close it. On any failure or no entries, `hs.alert.show("Can't read browser entries from OpenIn")` and show nothing.
- Overlay: styled like `showStackHud` in `init.lua`, titled `Switch to browser`, one row per entry (letter, icon, label), footer `esc cancel`, centred on the focused window's screen. It stays until a letter, Escape or `ctrl+alt+b`.
- Icon: the blob is TIFF; use `hs.image.imageFromURL("data:image/tiff;base64," .. hs.base64.encode(blob))`, falling back to `hs.image.imageFromAppBundle(bundleID)`.
- Keys: an `hs.hotkey.modal` per showing, binding each entry's letter, `escape` and `ctrl+alt+b`; delete it on hide.
- `choose`, profile entry, browser running: find the menu bar item titled `Profiles` through `hs.axuielement.applicationElement(app)` attribute `AXMenuBar`; its `AXChildren[1]` holds the items. Pass their `AXTitle`s to `menuItem`, `performAction("AXPress")` on the match, then `app:activate()`. On `none`/`ambiguous`/no menu, alert naming the entry's label and the reason. (Do not use `app:getMenuItems()`: it hung on these browsers.)
- `choose`, profile entry, not running: `hs.task.new("/usr/bin/open", nil, openArgs(entry)):start()`.
- `choose`, entry without profiles: focus the first standard window of that bundle in `hs.window.orderedWindows()`; else the first standard one in `app:allWindows()`, unminimised then focused; else `open` as above.

- [ ] **Step 2: Wire it up**

Load from `init.lua` the same way `pointer-follow.lua` is loaded. Remove the skhd line, then run `skhd --reload`.

- [ ] **Step 3: Reload and check it loads**

Run: `hs -c 'hs.reload()'`, then `hs -c 'return type(profileSwitch.show)'`
Expected: `function` (the reload itself may report an invalid ipc port).

- [ ] **Step 4: Check by hand with the user**

Ask the user to confirm each, and fix what fails:

1. `ctrl+alt+b` shows the OpenIn web entries, in order, with icons. If macOS asks to let Hammerspoon read another app's data, the user decides; do not click it for them.
2. From another app, each Edge and Chrome letter brings up the existing window; no new window appears.
3. Same from a different window of the same browser (wrong profile in front).
4. Safari's letter, with a window open, minimised, and with none.
5. A profile with a closed window, and a browser that has been quit.
6. Escape and `ctrl+alt+b` both dismiss; typing afterwards reaches the app normally.
7. The pointer follows to the chosen window (`pointer-follow.lua`).

- [ ] **Step 5: Update `CLAUDE.md`, run all Hammerspoon tests, commit**

Run the `profiles`, `stack` and `pointer` test commands. Expected: three summaries, no errors.

```bash
git add hammerspoon/profile-switch.lua hammerspoon/init.lua CLAUDE.md
git commit -m "hammerspoon: switch to a browser profile with ctrl+alt+b"
```
