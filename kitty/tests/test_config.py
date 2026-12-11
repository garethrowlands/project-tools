"""Tests for the split kitty config: kitty.conf, kitty-base.conf, macos.conf, linux.conf.

    kitty +launch kitty/tests/test_config.py

Loads the repo's kitty.conf template the way kitty would, from a temp config
directory, once as macOS and once as Linux, and checks the bindings that the
OS files exist for: with kitty_mod ctrl+shift, kitty-base.conf's
kitty_mod+shift+X would otherwise replace kitty_mod+X on Linux. kitty sets
KITTY_OS itself, so the other OS is tried by putting its file under this
machine's name. Nothing under ~/.config is read. Exits 1 if any test fails.
"""

import os
import sys
import tempfile

from kitty.constants import is_macos
from kitty.options.utils import parse_shortcut

KITTY = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, KITTY)
from config_dump import dump  # noqa: E402
from kitty.config import load_config  # noqa: E402

failures = 0


def check(name: str, cond: bool, detail: str = '') -> None:
    global failures
    print(('PASS ' if cond else 'FAIL ') + name + ('' if cond else f': {detail}'))
    failures += 0 if cond else 1


def stage(os_file: str) -> str:
    """A config dir holding the template, the base, the OS file as this machine's OS."""
    d = tempfile.mkdtemp()
    this_os = 'macos' if is_macos else 'linux'
    links = {
        'kitty.conf': 'kitty.conf',
        'kitty-base.conf': 'kitty-base.conf',
        f'{this_os}.conf': os_file,
        'links.conf': 'links.conf',
        'shaders.conf': 'shaders.conf',
    }
    for name, src in links.items():
        os.symlink(os.path.join(KITTY, src), os.path.join(d, name))
    with open(os.path.join(d, 'current-theme.conf'), 'w') as f:
        f.write(f'include {KITTY}/themes/catppuccin-mocha-crust.conf\n')
    open(os.path.join(d, 'micro-keys.conf'), 'w').close()   # lives only in ~/.config/kitty
    return d


def load(os_file: str):
    d = stage(os_file)
    os.environ['KITTY_CONFIG_DIRECTORY'] = d
    return load_config(os.path.join(d, 'kitty.conf'))


def bound(opts, shortcut: str) -> str:
    """The definition kitty uses for a key: the last one given for it."""
    sk = parse_shortcut(shortcut)
    defs = opts.keyboard_modes[''].keymap.get(sk, [])
    defs = [d for d in defs if not d.options.when_focus_on]
    return defs[-1].definition if defs else ''


def expect(label: str, opts, table: dict) -> None:
    for key, want in table.items():
        got = bound(opts, key)
        check(f'{label}: {key} -> {want}', got == want, f'got {got!r}')


NEXT = 'launch --type=overlay --cwd=current next-agent'
PREV = NEXT + ' --prev'
SWITCH = 'launch --type=overlay --cwd=current switch-project'
WINDOW = 'launch --type=overlay --cwd=current window'
TIDY = 'launch --type=overlay --cwd=current tidy-windows'

mac = load('macos.conf')
check('macos: kitty_mod is cmd', mac.kitty_mod == parse_shortcut('cmd+a').mods)
check('macos: the macOS options are set', mac.macos_option_as_alt == 2, repr(mac.macos_option_as_alt))
expect('macos', mac, {
    'cmd+j': NEXT, 'cmd+shift+j': PREV,
    'cmd+t': 'new_tab_with_cwd', 'cmd+shift+t': 'toggle_window_title_bars',
    'cmd+left': 'neighboring_window left', 'cmd+shift+left': 'move_window_backward',
    'cmd+shift+w': TIDY,
    'cmd+§': SWITCH, 'alt+tab': WINDOW,
    'shift+alt+t': 'tab_bar_cycle', 'cmd+shift+p': 'command_palette',
    'cmd+p': 'kitten hint_menu.py',
    'ctrl+backslash': 'send_text all \\x1c',
})

linux = load('linux.conf')
check('linux: kitty_mod is ctrl+shift', linux.kitty_mod == parse_shortcut('ctrl+shift+a').mods)
expect('linux', linux, {
    'ctrl+shift+j': NEXT, 'ctrl+shift+alt+j': PREV,
    'ctrl+shift+t': 'new_tab_with_cwd', 'ctrl+shift+alt+t': 'toggle_window_title_bars',
    'ctrl+shift+left': 'neighboring_window left', 'ctrl+shift+alt+left': 'move_window_backward',
    'ctrl+shift+right': 'neighboring_window right', 'ctrl+shift+alt+right': 'move_window_forward',
    'ctrl+shift+up': 'neighboring_window up', 'ctrl+shift+alt+up': 'detach_window new-tab',
    'ctrl+shift+down': 'neighboring_window down', 'ctrl+shift+alt+down': 'detach_window ask',
    'ctrl+shift+w': 'close_window', 'ctrl+shift+alt+w': TIDY,
    'ctrl+shift+grave': SWITCH, 'alt+grave': WINDOW, 'ctrl+shift+tab': 'previous_tab',
    'shift+alt+t': 'tab_bar_cycle',
    'ctrl+shift+p': 'kitten hint_menu.py',
    'ctrl+backslash': 'send_text all \\x1c',
})
# WSLg's window frame has an invisible margin that throws off Windows' snapping.
check('linux: no window frame', linux.hide_window_decorations == 1, repr(linux.hide_window_decorations))

# The base's own settings reach both OSes.
for label, opts in (('macos', mac), ('linux', linux)):
    check(f'{label}: shaders only on macOS', bool(opts.custom_shaders) == (label == 'macos'), repr(opts.custom_shaders))
    check(f'{label}: base settings apply', opts.tab_bar_edge == 1 and opts.scrollback_lines == 20000
          and 'agent_watcher14.py' in opts.watcher)

# config_dump is what config-diff compares: the same config dumps the same.
os.environ['KITTY_CONFIG_DIRECTORY'] = d = stage('macos.conf')
check('config_dump: stable for the same config',
      dump(os.path.join(d, 'kitty.conf')) == dump(os.path.join(d, 'kitty.conf')))

print(f'\n{failures} failure(s)' if failures else '\nALL OK')
sys.exit(1 if failures else 0)
