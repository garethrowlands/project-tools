# IDE project switcher

## Intent

In kitty, `cmd+i` opens the IDE for the current project and `cmd+b` its web page.
`ctrl+cmd+b` already switches to a browser profile from anywhere. `ctrl+cmd+i`
is the IDE counterpart: switch to a project that is already open in VS Code or
IntelliJ IDEA, with little to remember.

## Goals

- One shortcut, a visible list, a short code per project.
- Switching goes to the project's existing window.

Not in this version: starting an IDE or opening a closed project (see Later
versions), and type-to-filter.

## Behaviour

```
  Switch to project
    cd  [IntelliJ icon]  catalog-data
    cs  [IntelliJ icon]  catalog-search
    pt  [VS Code icon]   project-tools
                                  esc  cancel
```

- `ctrl+cmd+i` shows every project open in either IDE, in one list; pressing it
  again closes it.
- Rows are in alphabetical order of project name. The focused project is listed
  too. A project open in both IDEs has two rows.
- Typing a code switches to that project. After the first letter, rows that no
  longer match dim; Backspace undoes it. Clicking a row also switches.
- Esc, a click outside or the shortcut closes the list. A Cmd or Ctrl
  combination closes it too, and is swallowed.
- A key matching no code is swallowed and flashes the list, which stays open
  with what was already typed. (Changed after trying it: when such a key closed
  the list, the second key of a mistyped code was typed into the app behind.)
- Row hover highlights, as in the browser switcher.
- With no projects open: a brief "No IDE projects open".
- An IDE that isn't running adds nothing and is not launched.

## Codes

- A code is the initials of the name's words: `catalog-search` is `cs`. Words
  are separated by `-`, `_`, `.` or space.
- A one-word name uses its first two letters: `notes` is `no`.
- Every code is exactly two characters, so none is a prefix of another. A name
  of three or more words uses the first two initials. (Proposed by Claude.)
- Codes are lower case, from letters and digits only.
- On a clash, names are taken in alphabetical order and the later one keeps its
  first character and takes another from further along its name, or failing that
  any unused one. So a code can change when a clashing project is opened or
  closed.

## Approaches

1. **Read each IDE's Window menu** (chosen). The IDE's own list and its own way
   of switching, and the technique the browser switcher uses. It depends on the
   menu layout and, for VS Code, on the window title format.
2. **List each IDE's windows with macOS.** Simplest, but can miss windows on
   other Spaces, including full-screen ones.
3. **Read the IDEs' saved state files.** Gives full paths and closed projects,
   but the files are undocumented, may lag, and IntelliJ's moves each version.

Chosen: 1, because the list matches what is open now.

## How

- Walk `AXMenuBar` with `hs.axuielement`, as `profile-switch.lua` does;
  `app:getMenuItems()` hung on the browsers.
- Bundle IDs: `com.jetbrains.intellij`, `com.microsoft.VSCode`.
- Seen in the Window menu on 2026-11-29:
  - IntelliJ lists project names after `Merge All Project Windows` and a
    separator.
  - VS Code lists window titles after `Arrange in Front` and a separator, such
    as `file — project`. The project is the part after the last ` — `; a title
    without one is used whole.
- Choosing re-reads the menu and presses the item for that project (VS Code's
  titles change with the active file). If it has gone, say so in an alert.
- Pure logic (names from menu titles, codes, matching typed keys) goes in a
  module without `hs.*`, with tests run like `profiles-tests.lua`.
- Update `CLAUDE.md` with the new files, test command and shortcut.

## Checked

On 2026-11-29:

- Pressing a menu item, then activating the app, reached windows that were full
  screen, on another desktop and minimised.
- The menu layout was as above with one and several projects.
- With no projects, VS Code lists nothing after `Arrange in Front`; IntelliJ
  lists its welcome screen, `IntelliJ IDEA Home`, which is not a project.
- IntelliJ's menu goes stale: after Close Project, if no other IntelliJ window
  is focused, the closed project stays listed until IntelliJ is next in front.
  macOS's window list did not show IntelliJ's windows reliably enough to filter
  it out.

A stale row is accepted. Choosing it brings IntelliJ forward, which refreshes
the menu, and the switcher then alerts `<name>: no longer open`. (The
alternative, activating IntelliJ before every listing, would move between
desktops on every press.)

## Constraints

- The browser switcher behaves as before.
- The repository is public: no real employer, client or project names in
  committed files (the sketch's names are made up) or commit messages.

## Left to the builder

File names; whether to share the overlay code with `profile-switch.lua`; sizes
and colours.

## Later versions

Starting an IDE from the chooser, for projects that are not open. With
experience this may prove more useful than the "No IDE projects open" message,
for instance by offering recent projects there instead. The saved state files
(approach 3) could supply them without changing how switching works.

Brainstormed on 2026-11-29 and parked, to see whether the empty message bothers
in real use. The kitty project switcher and `ide` already open a closed project.
If it is picked up:

- Start an IDE only; no list of closed projects.
- Preferred behaviour: each IDE with no project open gets a "Start …" row below
  the projects, whose codes are assigned first so these rows never change them.
- Start it through an interactive login shell, not as a Dock click would, since
  IDEs are always launched from one. `man open` says an opened app inherits the
  environment, so `zsh -lic 'open -b …'` may be enough (untried from
  Hammerspoon).
