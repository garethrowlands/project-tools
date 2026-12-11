---
name: install-scripts
description: Install this repo's zsh scripts (ide, close-project, switch-project, window, next-agent, save-session, focus, tidy-windows, project-web, hunk-dock, btop-dock, tab-bar, kitty-resync, bell-log, remote-claude, web, note) onto PATH via symlinks, set up kitty.conf for bin/window's live preview and key bindings, and install the kitty link handling in kitty/ (open_local.py, hint_menu.py, open-actions.conf, links.conf, kitty-cd-link.zsh), the quick-access terminal config (quick-access-terminal.conf, quick-access.conf) and the custom shader pipeline in kitty/shaders/ with its kitty settings in kitty/shaders.conf. Use when setting up a new machine or adding a symlink for a newly added bin script.
---

## Installation

Symlink the executables onto your PATH:

```zsh
ln -s $PWD/zsh/bin/ide ~/.local/bin/ide
ln -s $PWD/zsh/bin/close-project ~/.local/bin/close-project
ln -s $PWD/zsh/bin/switch-project ~/.local/bin/switch-project
ln -s $PWD/zsh/bin/window ~/.local/bin/window
ln -s $PWD/zsh/bin/window-list ~/.local/bin/window-list
ln -s $PWD/zsh/bin/next-agent ~/.local/bin/next-agent
ln -s $PWD/zsh/bin/save-session ~/.local/bin/save-session
ln -s $PWD/zsh/bin/focus ~/.local/bin/focus
ln -s $PWD/zsh/bin/tidy-windows ~/.local/bin/tidy-windows
ln -s $PWD/zsh/bin/project-web ~/.local/bin/project-web
ln -s $PWD/zsh/bin/hunk-dock ~/.local/bin/hunk-dock
ln -s $PWD/zsh/bin/btop-dock ~/.local/bin/btop-dock
ln -s $PWD/zsh/bin/tab-bar ~/.local/bin/tab-bar
ln -s $PWD/zsh/bin/kitty-resync ~/.local/bin/kitty-resync
ln -s $PWD/zsh/bin/bell-log ~/.local/bin/bell-log
ln -s $PWD/zsh/bin/remote-claude ~/.local/bin/remote-claude
ln -s $PWD/zsh/bin/web ~/.local/bin/web
ln -s $PWD/zsh/bin/note ~/.local/bin/note
```

`tidy-windows` shells out to `python/tidy-windows-advise/advise` (resolved relative to the repo, no separate symlink needed) which requires `uv` to be installed, and `ANTHROPIC_API_KEY` set in the environment for AI-judged close/keep recommendations (it still works without a key, falling back to move-only/keep-only recommendations).

`remote-claude` needs `demi` (or `$REMOTE_CLAUDE_HOST`) as an `~/.ssh/config` host reachable over Tailscale, with `claude` on its login `PATH`.

`save-session` is run by hand before quitting kitty; it writes `~/.config/kitty/sessions/restore.kitty-session`. To have kitty open that on starting, set in `kitty.conf` (needs kitty's shell integration, which is what resumes each Claude agent):

```
startup_session ~/.config/kitty/sessions/restore.kitty-session
```

kitty 0.50's `restore_session_after_logout yes` (also in `kitty.conf`) saves every instance, scrollback included, when you log out, restart or shut down with kitty running, and restores it at the next start *instead of* `startup_session`, once. It restarts nothing but the shell, so Claude agents come back as bare shells with their scrollback, not resumed. To have the agents resumed after a restart, run `save-session` and quit kitty yourself, then start it again: with no saved logout state, `startup_session` applies. On macOS the saved state is encrypted with a key in the login keychain.

For `bin/window` live preview, enable socket-based remote control in `kitty.conf`:

```
allow_remote_control socket-only
listen_on unix:${HOME}/.config/kitty/kitty-{kitty_pid}.sock
```

Restrict the config directory so the socket is only accessible to you:

```zsh
chmod 700 ~/.config/kitty
```

Kitty key binding examples:

```
map kitty_mod+§       launch --type=overlay --cwd=current switch-project
map option+tab        launch --type=overlay --cwd=current window
map kitty_mod+shift+w launch --type=overlay --cwd=current tidy-windows
map kitty_mod+i       launch --type=overlay --cwd=current ide
map kitty_mod+n       launch --type=overlay --cwd=current note
map kitty_mod+b       launch --type=overlay --cwd=current project-web
map kitty_mod+j       launch --type=overlay --cwd=current next-agent
map kitty_mod+shift+j launch --type=overlay --cwd=current next-agent --prev
action_alias tab_bar_cycle launch --type=background --copy-env tab-bar toggle
map shift+opt+t       tab_bar_cycle
```

`tab-bar` (shift+option+t; the alias gives it a name of its own in kitty's command palette, where a bare `launch …` mapping is just `[Miscellaneous]`) moves the running kitty from the vertical tab bar to a horizontal one on the bottom edge, to none, and back, with `kitten @ load-config -o …` overrides, so `kitty.conf` doesn't change and a restart is vertical. It is launched `--type=background --copy-env`: a background process gets no `KITTY_LISTEN_ON` of its own, and without it `kitten @` has nothing to talk to. (The theme's colours are not re-read by `load-config`, see below.)

`window`'s "done, unseen" marker and `next-agent`'s jump to a finished agent need to know when you last looked at each window. Symlink the watcher that records it and enable it (kitty only attaches it to windows created after the config is loaded):

```zsh
ln -s $PWD/kitty/focus_watcher.py ~/.config/kitty/focus_watcher.py
echo 'watcher focus_watcher.py' >> ~/.config/kitty/kitty.conf
```

The same watcher drives the tab markers (`!` an agent in the tab is blocked, `✓` one has finished unseen, `…` one is working) and the "Claude needs you" / "Claude finished" desktop notifications. The markers also need `tab_bar.py`, and `{custom}` in place of `{activity_symbol}` and `{title}` in the tab title template in `kitty.conf` (`tab_bar.py` draws the activity symbol, leaving out agents' windows, then the title, shortening a path to `g/g/project-tools`; with `tab_bar_edge left` and `tab_title_max_lines 2` the marker leads a second line with the agent's Claude session title, see docs/project-picker.md):

```zsh
ln -s $PWD/kitty/tab_bar.py ~/.config/kitty/tab_bar.py
```

```
tab_title_template "{fmt.fg.red}{bell_symbol}{fmt.fg.tab}{activity_symbol * 0}{custom}"
```

kitty loads a watcher file once and caches it by path, so after changing `focus_watcher.py` a config reload isn't enough. Either restart kitty, or — to keep your windows — symlink it under a fresh name, point the `watcher` line at that, and reload the config (Cmd+Ctrl+,):

```zsh
ln -s $PWD/kitty/focus_watcher.py ~/.config/kitty/agent_watcher.py   # then: watcher agent_watcher.py
```

The watcher also logs every focus change of a window (`focus: window N os_window M in|out`) to `~/.cache/project-tools/kitty-focus.log` (rotated at 200KB to `kitty-focus.log.1`). `bin/kitty-resync` logs to it too.

With kitty 0.50 and Claude Code 2.1.295 or later the watcher takes an agent's state straight from its Program Status Protocol records (`window.program_status`), and falls back to `claude agents --json` (run for `~/.claude` and each `~/.claude-*`) for windows without one. Nothing to configure; the protocol is negotiated by Claude Code at startup.

A claude window's name (`agent_title`) is the title Claude Code sets on its window, which the watcher reads as kitty's `child_title`, so a `set_kitty_title` hook in `~/.zshrc` doesn't hide it. If you also want kitty's own window title (and an untitled tab's, before `tab_bar.py` names it for its project) to follow Claude, call `kitty @ set-window-title --temporary`: without `--temporary` the hook's title overrides every later title a program sets.

## Claude session naming hook (`python/claude-session-name/`)

`zsh config/install.zsh` registers `python/claude-session-name/hook.py` as a `UserPromptSubmit` hook in the `settings.json` of `~/.claude` and every `~/.claude-*` config dir Claude Code has used, keeping the original as `settings.json.pre-hook`. The hook command names this checkout and the `python3` found at install time by full path, so run `config/install.zsh` again after moving the repo or changing Python (the old entry is replaced). Run it from the main checkout, not a worktree. New sessions pick it up; running ones on their next start. See `docs/project-picker.md` ("Claude session names").

## kitty link handling (`kitty/`)

Symlink the kittens and config into the kitty config directory (kitty follows the symlinks), include the mappings, and source the zsh side. Move any existing `~/.config/kitty/open-actions.conf` aside first — this one replaces it.

```zsh
for f in open_local.py hint_menu.py open-actions.conf links.conf; do
  ln -s $PWD/kitty/$f ~/.config/kitty/$f
done
echo 'include links.conf' >> ~/.config/kitty/kitty.conf
```

A `~/.zshrc` from the `zsh/zshrc` template (below) already has the zsh side: `kitty-cd-link.zsh` and hyperlinking `ls`/`ll`/`tree`, `rg` and `fd`. Without it, add `source $PWD/kitty/kitty-cd-link.zsh` and `source $PWD/zsh/functions/aliases.zsh` to `~/.zshrc`.

Then reload kitty's config (Cmd+Ctrl+,) and start a new shell. Needs kitty's shell integration and `micro`, `mdfried`, `yazi` on `PATH`. See `docs/kitty-links.md`.

## Unscroll after fzf-tab (`zsh/functions/fzf-tab-unscroll.zsh`)

Source it from `~/.zshrc` after fzf-tab is loaded (after `source $ZSH/oh-my-zsh.sh`). It takes over Tab in kitty, outside tmux; check with `bindkey '^I'`, which should print `fzf-tab-unscroll`.

## ~/.zshrc: shared base, one file per OS (`zsh/zshrc`, `zsh/zshrc-base.zsh`, `zsh/macos.zsh`, `zsh/linux.zsh`)

The same split as kitty.conf below. `~/.zshrc` is the machine's own file: it sources `zsh/zshrc-base.zsh` (oh-my-zsh with p10k, fzf-tab and its unscroll, atuin, zoxide, the completion and fzf-tab styles, carapace, kitty integration, `set_kitty_title`, the eza `ls`/`ll`/`tree`, `project.zsh`, `sw.zsh`, `y`, `kitty-cd-link.zsh`), which sources `macos.zsh` or `linux.zsh` by `$OSTYPE` (`ZSHRC_OS=macos|linux` overrides). Its own lines go after that; work-only settings (the Athena proxy aliases, the `npm` wrapper that reads a GitLab token from 1Password, `no_proxy`) live only there, never in the public repo. Every optional tool is checked for first: oh-my-zsh gets only the plugins that are installed (and whose command is on `PATH`, for those that complain without it), p10k falls back to robbyrussell, and without oh-my-zsh the base runs `compinit` and sets `HISTFILE` itself, so a new machine has a working shell before it has the tools.

`zsh config/install.zsh` writes `~/.zshrc` from the template only where there is none, pointing it at this checkout; an existing one is left alone. To switch a machine over, copy the template to a temp file, add the machine's own lines to it, and compare:

```zsh
cp zsh/zshrc /tmp/new.zshrc   # then add this machine's own lines
zsh/zshrc-diff /tmp/new.zshrc # PATH, options, aliases, functions, zstyles, bindkeys, hooks, env
cp ~/.zshrc ~/.zshrc.pre-template && cp /tmp/new.zshrc ~/.zshrc
```

On Ubuntu, `config/install-ubuntu-packages.sh` installs oh-my-zsh (with `--keep-zshrc`), p10k and the plugins, atuin, direnv, and carapace and yazi from their GitHub releases. A machine without `~/.p10k.zsh` gets p10k's setup wizard at the first prompt; copy another machine's `~/.p10k.zsh` instead to match it.

## kitty.conf: shared base, one file per OS (`kitty/kitty-base.conf`, `kitty/macos.conf`, `kitty/linux.conf`)

kitty's own settings are kept in the repo and shared between machines. `~/.config/kitty/kitty.conf` is the machine's own file and only includes them:

```
include kitty-base.conf      # everything that is the same everywhere
include ${KITTY_OS}.conf     # macos.conf or linux.conf: kitty_mod and the OS-specific keys and options
# machine-local overrides below (e.g. open_url_with /mnt/c/Windows/explorer.exe on WSL: wslu is not packaged for Ubuntu 26.04)
```

`config/install.zsh` links the three files into `~/.config/kitty`, along with what `kitty-base.conf` includes or names (`links.conf`, `open-actions.conf`, `open_local.py`, `hint_menu.py`, `shaders.conf` and the shaders, `tab_bar.py`, and `focus_watcher.py` under the name of the base's `watcher` line), so the manual steps in the sections below are only needed on a machine not using the shared config. It writes `kitty.conf` from the `kitty/kitty.conf` template only where there is none: an existing `kitty.conf` is never touched. To switch an existing machine over:

```zsh
zsh kitty/config-diff                         # must print "no difference"
cp ~/.config/kitty/kitty.conf ~/.config/kitty/kitty.conf.bak-split-$(date +%Y%m%d)
cp kitty/kitty.conf ~/.config/kitty/kitty.conf
```

then reload kitty's config. `kitty/config-diff` compares kitty's effective config (every option and every resolved key and mouse binding, dumped by `kitty/config_dump.py`) for your config directory as it is and with the repo's files in place, on a symlinked copy in a temp dir. Run it again after editing the shared files to see exactly what changes. To go back, copy the backup over `kitty.conf` and reload.

On Linux `kitty_mod` is `ctrl+shift`, so the base's `kitty_mod+shift+X` bindings would be the same keys as `kitty_mod+X`; `linux.conf` moves them to `kitty_mod+alt+X` (Ctrl+Alt+Shift). `switch-project` is `kitty_mod+grave` (no § key) and `window` is `alt+grave` (Windows takes Alt+Tab, and `kitty_mod+tab` is kitty's previous tab). `kitty/tests/test_config.py` checks the bindings each OS file exists for, loading the template as each OS. `shaders.conf` is included by `macos.conf`, not the base: on demi (WSL) the shaders are too slow. A Linux machine whose GPU copes can add `include shaders.conf` to its own `kitty.conf`, above `include ${KITTY_OS}.conf`: `shaders.conf` sets macOS's `hide_window_decorations titlebar-and-corners`, and `linux.conf`'s setting has to come after it to win. `linux.conf` sets `hide_window_decorations yes` for WSLg. There, kitty's frame is drawn on the Linux side, with an invisible shadow margin that Windows counts as part of the window, and Win+arrow snapping came out unreliable. Without it, Windows' own snapping places kitty exactly. Placing the window from another Windows program (AutoHotkey's `WinMove`, `SetWindowPos`, `SetWindowPlacement`) was tried and doesn't work. WSLg passes only Windows' own snap, maximise and restore through to Linux; a plain move makes Windows stretch or crop the picture Linux last drew. `micro-keys.conf` (also included by `macos.conf`) is not in the repo yet; it lives in `~/.config/kitty` only.

## Colour theme (`kitty/themes/`, `zsh/functions/theme.zsh`)

The palette is Catppuccin Mocha with the crust background (`#11111B`), dark mode only. The theme lives in `kitty/themes/catppuccin-mocha-crust.conf` (deviations from the official file are commented in it); kitty's own theme files just include it by absolute path, so edit it in the repo. The files that have to live under `~/.config` are kept in `config/` and put in place by one idempotent script (a real file in the way is moved aside to `NAME.pre-symlink`; tests in `config/install-tests.zsh`):

```zsh
zsh config/install.zsh
```

It also links `skhd/kitty_console` (the Option+Space kitty toggle bound in `~/.skhdrc`) to `~/.config/skhd/kitty_console`. That script launches kitty, or, when kitty is frontmost, focuses the next window down the z-order through `hs -c` instead of hiding kitty (so there is no unhide flicker; it falls back to hiding if there is no other window or Hammerspoon doesn't answer within 3s). It writes kitty's `current-theme.conf` and `dark-theme.auto.conf` (each an `include` of the repo theme), links `config/btop/themes/catppuccin_mocha.theme` and `config/mdfried/config.toml` (which sets `code_theme = "Catppuccin Mocha"`) into place, and sets `color_theme = "catppuccin_mocha"` in `btop.conf` in place, since btop rewrites that file itself. For micro it links `config/micro/colorschemes/catppuccin-mocha-transparent.micro` (from catppuccin/micro; the terminal's own background shows through) and sets `colorscheme` in micro's `settings.json` in place, for the same reason.

`zsh/functions/theme.zsh` (sourced by `project.zsh`, `notes-lib.zsh` and `bin/tidy-windows`) sets `BAT_THEME=ansi` (bat follows the terminal's 16 colours) and Mocha colours in `FZF_DEFAULT_OPTS`. hunk is already `theme=catppuccin-mocha` in its own config. The shader colours (below) are Mocha's too, in linear RGB: lavender pane glow (matches `active_border_color`), peach cursor trail, red bell, rosewater spotlight and ripple, and a dark slate for the unfocused window.

## kitty shaders (`kitty/shaders/`)

Symlink the pipeline and its local shaders into kitty's `shaders/` config directory and enable it (kitty 0.49+; the cursor trail group needs `cursor_trail` > 0 in `kitty.conf`). Move any existing files of the same names aside first.

```zsh
mkdir -p ~/.config/kitty/shaders
for f in gentle.pipeline cursor-trail-blaze-local.slang focus-highlight-local.slang os-window-focus-border.slang bell-ring.slang pond-ripple-local.slang spotlight-local.slang; do
  ln -s $PWD/kitty/shaders/$f ~/.config/kitty/shaders/$f
done
# the kitty settings the pipeline depends on live in the tracked kitty/shaders.conf: custom_shaders, the
# visual bell (the bell shader only gets bell-in-window events with one; 0.01s keeps kitty's own flash
# invisible) and the rounded pane borders and hidden title bar (window_border_radius, window_padding_width, draw_minimal_borders no, hide_window_decorations)
ln -s $PWD/kitty/shaders.conf ~/.config/kitty/shaders.conf
grep -q '^include shaders.conf' ~/.config/kitty/kitty.conf || echo 'include shaders.conf' >> ~/.config/kitty/kitty.conf
```

`shaders.conf` is included last, so remove any `custom_shaders`, `visual_bell_duration`, `window_border_radius`, `window_padding_width`, `draw_minimal_borders` or `hide_window_decorations` lines of your own from `kitty.conf` or they will be overridden (or override it, if they come after the include).

`window_border_radius` in `kitty/shaders.conf` is in pixels (`32px`), so it is the same on every display, and `hide_window_decorations titlebar-and-corners` there removes the title bar and macOS's window corners (restart kitty for it to take effect). If you change the radius, change the pipeline-level `WINDOW_RADIUS_PX` at the top of `gentle.pipeline` to match: kitty doesn't pass the radius, border width or display scale to shaders, so it can't be read from the config.

**Fixed in kitty 0.51.0: the unfocused vignette no longer sticks.** On 0.50.0 the OS-window focus fade (groups 6–7 of `gentle.pipeline`) could be left showing the unfocused look on a focused window after kitty was hidden and shown or the Mac woke (kitty queued the focus events while not rendering, and the focus-out hard-stopped group 7; kovidgoyal/kitty#10871). 0.51 fixed it, so the Hammerspoon focus bounce that worked around it was removed. If it ever returns, `zsh/bin/kitty-resync` (`kitten @ load-config`) clears it.

Then reload kitty's config (Cmd+Ctrl+,).

## Quick-access terminal (`kitty/quick-access*.conf`)

A drop-down scratch terminal (`kitten quick-access-terminal`, kitty 0.42+): it slides down from the top of the screen, and running the command again hides it, so one key toggles it. It is a separate kitty instance, so `quick-access-terminal.conf` points `kitty_conf` at `quick-access.conf`, a minimal config with just the font and theme. The main `kitty.conf` must not be used for it: it restores saved sessions at startup (`startup_session`), runs the agent watcher (a second poller duplicates notifications) and loads the shaders and the vertical tab bar. The other options keep the kitten's defaults (top edge, 25 lines, 80 columns, 0.85 opacity); add `hide_on_focus_loss yes` to `quick-access-terminal.conf` to hide it when you click away.

```zsh
for f in quick-access.conf quick-access-terminal.conf; do
  ln -s $PWD/kitty/$f ~/.config/kitty/$f
done
```

It has no remote control, so `~/.zshrc`'s `set_kitty_title` precmd hook (`kitty @ set-window-title`) must skip itself there or the first prompt prints "remote control is disabled": start the function with `[[ -n ${KITTY_LISTEN_ON-} ]] || return` (the main kitty sets `KITTY_LISTEN_ON` through `listen_on`; the quick-access terminal sets none).

The key is outside kitty. A macOS Services shortcut (System Settings, Keyboard, Keyboard Shortcuts, Services, General, "Quick access to kitty") doesn't work while the main kitty has focus (tried: it works from other apps only), so bind it with `skhd` instead, which is global and works everywhere, kitty included (tried). Don't set both: remove the Services shortcut, or two keys toggle the same window. In `~/.skhdrc` (`lalt - 0x32` is Option plus the backtick key, left of Z on an ISO MacBook keyboard), then reload with `kill -USR1 $(pgrep skhd)` (`skhd --reload` can fail with "could not open pid-file"):

```
lalt - 0x32 : /Applications/kitty.app/Contents/MacOS/kitten quick-access-terminal
```

## Hammerspoon (`hammerspoon/`)

`hammerspoon/init.lua` holds the window positioning (Control+Option+arrow snaps to halves, crossing monitors; Return maximises; adding Command moves focus) and loads the shader demo's `demoStage`. Symlink it as Hammerspoon's config (move any existing `~/.hammerspoon/init.lua` aside first) and reload Hammerspoon:

```zsh
mkdir -p ~/.hammerspoon
ln -s $PWD/hammerspoon/init.lua ~/.hammerspoon/init.lua
```

Machine-specific or private settings go in `hammerspoon/local.lua`, which `init.lua` loads if present and git ignores. Never put secrets in `init.lua` itself.

## Shader demo (optional)

`kitty/demo/play` needs Hammerspoon's CLI and the `demoStage` module, which the config above already loads. Run `hs.ipc.cliInstall("/opt/homebrew")` once in the Hammerspoon console, and check with `hs -c 'return demoStage.selftest()'` from a kitty pane. Nothing else is symlinked; run `play` from the repo. See kitty/demo/README.md.
