# project-tools

## `ide`

Opens the current project in the appropriate IDE.

```zsh
ide [path[:line[:column]]]
```

- The path may be a directory or a file; defaults to `$PWD` if no path is given
- `path:line` (and `path:line:column`) opens the project, then the file at that line: VS Code with `--goto`, IntelliJ with an `idea://open?file=…&line=…` URL sent to the running instance (after a one-second wait, `IDE_JUMP_DELAY`, so the project is open first; otherwise IntelliJ opens the file in a bare LightEdit window). A path that exists with a colon in its name is taken as a path; a line on a directory, or on a file that doesn't exist, is an error. The file is resolved through symlinks first
- When inside a git repo, opens at the repo root (not the subdirectory)
- Detects IntelliJ IDEA for Java, Gradle and Go projects (`.idea/`, `pom.xml`, `build.gradle`, `build.gradle.kts`, `go.mod`); falls back to VS Code for everything else
- If the IDE is already running, focuses the existing window rather than opening a new instance: VS Code through `code --reuse-window`, IntelliJ through `open -a "IntelliJ IDEA"`. It deliberately avoids the Toolbox `idea` shim, which runs `open -n` and so starts an extra IntelliJ process on every call
- For a project with a `package.json`, first selects an nvm-managed Node: the one `.nvmrc` names, else one satisfying `engines.node`, else nvm's default. The script doesn't source `~/.zshrc`, so without this the IDE could inherit a `PATH` with no nvm Node on it

### Installation

```zsh
ln -s $PWD/zsh/bin/ide ~/.local/bin/ide
```

---

## `close-project`

Closes the IDE window for a project — the inverse of `ide`.

```zsh
close-project [path]
```

- Defaults to `$PWD` if no path is given
- Uses `System Events` + close-button click for VS Code (no AppleScript dictionary for it)
- When called with no argument, also closes the current kitty pane

### Installation

```zsh
ln -s $PWD/zsh/bin/close-project ~/.local/bin/close-project
```

---

## `project`

Interactive fuzzy picker for git projects.

```zsh
project [--refresh] [query]
```

- Searches for git repos under the directories listed in `$PROJECT_ROOTS` (colon-separated)
- Results are cached; pass `--refresh` to rescan
- In kitty, opens the picker in a new tab and returns the selected path to the calling shell
- Outputs the selected project path, so it can be used in scripts or other commands

### Configuration

```zsh
export PROJECT_ROOTS=~/code:~/work   # directories to scan for git repos
```

Cache is stored at `$XDG_CACHE_HOME/project-tools/projects.txt` by default, or overridden with `$PROJECT_CACHE`.

### Installation

Source `zsh/functions/project.zsh` in your `.zshrc`:

```zsh
source /path/to/project-tools/zsh/functions/project.zsh
```

---

## `switch-project`

Picks a project and switches to its kitty window.

```zsh
switch-project [query]
```

- Runs the `project` picker to select a project
- Finds an existing kitty window whose CWD is the project root (or a subdirectory) and focuses it
- If no matching window exists, opens a new kitty tab at the project root
- Intended to be bound to a kitty keyboard shortcut

### Installation

```zsh
ln -s $PWD/zsh/bin/switch-project ~/.local/bin/switch-project
```

---

## `window`

Fuzzy picker over all open kitty windows; focuses the one you pick.

```zsh
window
```

- Switches to `stack` layout for full-screen display, restores the previous layout on exit
- Preview pane shows the live screen content of the highlighted window
- `ctrl-t` moves the selected window to a new tab
- Requires `listen_on` in `kitty.conf` (see below) so the preview works from fzf's subprocess

### Installation

```zsh
ln -s $PWD/zsh/bin/window ~/.local/bin/window
```

Enable socket-based remote control in `kitty.conf`:

```
allow_remote_control yes
listen_on unix:${HOME}/.config/kitty/kitty-{kitty_pid}.sock
```

Restrict the config directory so the socket is only accessible to you:

```zsh
chmod 700 ~/.config/kitty
```

---

## `project-web`

Opens a project's web page (GitHub/GitLab repo, or its origin remote's URL) in the browser.

```zsh
project-web [path]
```

- Defaults to `$PWD` if no path is given; uses the git root
- If a Microsoft Edge tab already has that repo's URL (or a sub-page like an open issue/PR) open, focuses that tab/window instead of opening a new one
- Otherwise opens the project root, using an `https://` URL derived from the origin remote (no `glab`/`gh` call, so no API token is needed)

### Installation

```zsh
ln -s $PWD/zsh/bin/project-web ~/.local/bin/project-web
```

---

## `web` / `note`

Fuzzy picker over your notes vault (`$HOME/notes`); `web` opens the note's `source`/`url` field in the browser, `note` opens the note itself in `$EDITOR`.

```zsh
web [query]
note [query]
```

- Switches to `stack` layout for full-screen display, restores the previous layout on exit
- `web` extracts the `source`/`url` frontmatter field from the picked note and opens it with `open`; errors if the note has no URL
- `note` opens the picked note directly in `$EDITOR` (defaults to `vim`)
- Intended to be bound to kitty keyboard shortcuts. For interactive-shell use instead, see the `web`/`note` functions in `functions/web.zsh`, which print an OSC 8 hyperlink rather than opening it directly

### Installation

```zsh
ln -s $PWD/zsh/bin/web ~/.local/bin/web
ln -s $PWD/zsh/bin/note ~/.local/bin/note
```

---

## `remote-claude`

Claude Code background sessions on the WSL laptop `demi`, from the Mac.

```zsh
remote-claude                      # fzf picker; Enter attaches
remote-claude ls [--json]
remote-claude new [-p PROJECT] [-n NAME] [-w] [--no-window] [BRIEF]
remote-claude attach NAME
remote-claude logs NAME
remote-claude rm NAME
```

- The host is `$REMOTE_CLAUDE_HOST` (default `demi`), reached by ssh over Tailscale
- `new` starts `claude --bg --remote-control` in PROJECT (default the repo here) at the same path under the laptop's `$HOME`; `-n` names it, `-w` puts it in a worktree of that name (needs `-n`), BRIEF is its first prompt. Then attaches unless `--no-window`
- `attach` opens a kitty window on the session in its project's tab; Ctrl+Z detaches (the session keeps running), ← opens the laptop's agent view
- Exit 3: Tailscale wants a fresh login (URL printed); exit 2: demi isn't answering (`caffeinate start` on demi keeps it awake on AC power)
- Details: `docs/ide-tools.md`

### Installation

```zsh
ln -s $PWD/zsh/bin/remote-claude ~/.local/bin/remote-claude
```

---

## kitty link handling

Clicking a file or directory link (e.g. from `eza --hyperlink`) opens it in a TUI instead of a GUI app; clicking a directory `cd`s the shell in that pane.

- Directory: `cd` in the pane's zsh when it is idle at a prompt, otherwise `yazi`
- `file#LINE` (from `rg --hyperlink-format=kitty`): `micro` at that line
- Markdown: `mdfried` (`o` to open in Obsidian when the note is in a vault)
- Other text: `micro`; anything else: `yazi` with the file selected
- `Cmd+click` opens links without kitty's double-click delay
- `Cmd+P` shows a menu of hint modes, including `p`: insert the quoted path of a listed file

Needs kitty 0.49+, zsh with kitty's shell integration, and `micro`, `mdfried` and `yazi`. Details and the kitty quirks involved: [docs/kitty-links.md](docs/kitty-links.md).

### Installation

```zsh
for f in open_local.py hint_menu.py open-actions.conf links.conf; do
  ln -s $PWD/kitty/$f ~/.config/kitty/$f
done
echo 'include links.conf' >> ~/.config/kitty/kitty.conf
echo "source $PWD/kitty/kitty-cd-link.zsh" >> ~/.zshrc
```

Links only appear if the listing tools print them; `zsh/functions/aliases.zsh` aliases `ls` (eza), `rg` and `fd` to do so:

```zsh
echo "source $PWD/zsh/functions/aliases.zsh" >> ~/.zshrc
```

`open-actions.conf` replaces any existing one; move yours aside first.

---

## Unscroll after fzf-tab

In kitty, [fzf-tab](https://github.com/Aloxaf/fzf-tab)'s menu scrolls the screen up when the prompt is near the bottom of the window. `zsh/functions/fzf-tab-unscroll.zsh` takes over Tab and scrolls back down once the menu closes, using kitty's [unscroll](https://sw.kovidgoyal.net/kitty/unscroll/). It does nothing in other terminals or inside tmux.

### Installation

Source it in `~/.zshrc`, after the line that loads fzf-tab (with oh-my-zsh, after `source $ZSH/oh-my-zsh.sh`). It binds Tab without checking that fzf-tab is there, so remove the line if you remove fzf-tab:

```zsh
source /path/to/project-tools/zsh/functions/fzf-tab-unscroll.zsh
```

---

## kitty shaders

`kitty/shaders/gentle.pipeline` combines toned-down versions of kitty's shipped [custom shaders](https://sw.kovidgoyal.net/kitty/custom-shaders/): inactive-window dimming, a focus glow on window and tab switches, a small mouse spotlight, a click ripple and the blaze cursor trail. Each tuned value is commented with the stock value. The trail uses `cursor-trail-blaze-local.slang`, a reworked copy of kitty's blaze shader: a short comet that travels to the cursor (driven by kitty's own trail animation, so `cursor_trail_decay` sets its speed), blended at reduced opacity, and no trail when focus moves to another window. The focus glow uses `focus-highlight-local.slang`, a copy of kitty's focus-highlight that adds a light band at the window's edges, so it shows on dark backgrounds. Needs kitty 0.49+ and `cursor_trail` enabled.

### Installation

```zsh
mkdir -p ~/.config/kitty/shaders
for f in gentle.pipeline cursor-trail-blaze-local.slang focus-highlight-local.slang; do
  ln -s $PWD/kitty/shaders/$f ~/.config/kitty/shaders/$f
done
echo 'custom_shaders gentle' >> ~/.config/kitty/kitty.conf
```
