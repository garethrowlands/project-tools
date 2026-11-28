# Browser profile switcher

## Intent

Switch to a browser *profile* from the keyboard without remembering much.
Contexts works (invoke, type the profile name, pick a window) but is too slow
for something this common. OpenIn's Browser Launcher has the right feel, but
opens new windows for Chrome and Edge profiles.

## Goals

- `ctrl+cmd+b` shows an overlay listing profiles, each with one letter.
- Pressing a letter brings up that profile's existing window.

Non-goals: picking a particular window or tab; choosing where links open
(OpenIn keeps doing that).

Anti-goal: a new window when the profile already has one.

## Approaches

- **A. One shortcut, then a letter (chosen).** Two keystrokes, nothing to
  memorise beyond the one shortcut, same feel as OpenIn's launcher.
- **B. A global shortcut per profile.** One keystroke, but more to remember and
  more shortcuts taken.
- **Type-to-filter list.** Rejected: too close to what Contexts already does.

To reach a profile's window:

- **The browser's Profiles menu (chosen).** Chrome and Edge reuse an existing
  window for the profile picked there (confirmed by hand), so the browser does
  the finding.
- **Matching window titles.** Rejected: depends on each browser's title format.
- **AppleScript.** Rejected: neither browser's dictionary says which profile a
  window belongs to.

## Design

- Hammerspoon binds `ctrl+cmd+b`. The old `ctrl + alt - b` line, which opened OpenIn's launcher, is removed
  from `~/.skhdrc`.
- The overlay lists each entry's letter, icon and label. A letter, or a click on its row, chooses;
  Escape or `ctrl+cmd+b` again cancels, and so does any other key, which does
  not reach the app behind (except under macOS secure input). A click outside the overlay closes it and
  still does what it would have done.
- The entries come from OpenIn, read each time the overlay opens, so OpenIn is
  the one place to add, order or re-letter them. They are the apps listed for
  its `https` handler: in `local.sqlite` (group container
  `4QE86VV38D.app.loshadki.OpenIn`, `Library/Application Support/OpenIn/`),
  `ZOPENINHANDLERAPP` rows whose `ZHANDLER` is the `ZOPENINHANDLER` row with
  `ZSCHEME = 'https'`. Used per row: `ZAPPORDER`, `ZCUSTOMKEY` (letter),
  `ZNAME` (label), `ZBUNDLEIDENTIFIER`, `ZBROWSERUSEPROFILES`,
  `ZBROWSERPROFILENAME` (profile directory), `ZBROWSERPROFILEDISPLAYNAME` and
  `ZBROWSERPROFILEICON`. The database is only ever opened read-only.
- The icon is the custom one chosen in OpenIn (`ZCUSTOMICON`), else the
  profile picture, else the app icon. OpenIn's profile-picture badge
  (`ZICONOVERLAY = '@profileicon'`) is drawn too; its other badges are not.
- An entry using profiles selects, in its browser's `Profiles` menu, the item
  named with the entry's display name (Edge), or ending with it in brackets
  (Chrome: `<account> (<display>)`). Invisible characters in names must not
  stop a match. No match, or more than one, shows an error.
- The browser must end up frontmost.
- If the browser isn't running there is no menu, so it is started with
  `open -a <app> --args --profile-directory=<dir>`.
- An entry not using profiles (Safari) brings the app's frontmost window up,
  unminimising it if necessary, or runs `open -a` if there is none.
- If the database can't be read or has no usable entries, the shortcut shows an
  error saying so, not an empty list.
- No profile names are committed: this repo is public. Tests and docs use made-up
  ones.
- Parsing entries and choosing the menu item are free of `hs.*` and tested,
  like `stack.lua`.

## Constraints and limits

- The OpenIn database format is private to OpenIn; an update could break this.
- macOS may ask to let Hammerspoon read another app's data. Untested.
- Relies on the menu being called `Profiles` (English UI).
- Edge is not Chromium's menu code as far as we can verify; its reuse of windows
  rests on use by hand.

## Left to the builder

Overlay appearance (follow the stack list in `init.lua`), file names, and
documentation updates in `CLAUDE.md`.
