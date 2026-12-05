"""Print kitty's effective configuration for a kitty.conf, as kitty itself reads it.

    kitty +launch kitty/config_dump.py [CONF ...]

Every option (sets sorted, so the output is stable), then every resolved key
and mouse binding: keys sorted, each key's definitions in the order kitty saw
them (the last one wins). Two configs that dump the same are the same to kitty,
whatever their layout or comments. Relative includes are read from the kitty
config directory: set KITTY_CONFIG_DIRECTORY to dump a copy kept elsewhere.
Used by kitty/config-diff and kitty/tests/test_config.py.
"""

import sys

from kitty.config import load_config


def dump(*paths: str) -> list[str]:
    opts = load_config(*paths)
    out = []
    for name in sorted(opts._fields):
        if name in ('map', 'mouse_map'):   # finalised into the maps below
            continue
        v = getattr(opts, name)
        out.append(f'{name} {sorted(v) if isinstance(v, (set, frozenset)) else v!r}')
    for mode, km in sorted(opts.keyboard_modes.items()):
        for key, defs in sorted(km.keymap.items(), key=lambda kv: repr(kv[0])):
            for d in defs:
                out.append(f'map {mode!r} {key} {d.definition} {d.options}')
    for key, action in sorted(opts.mousemap.items(), key=lambda kv: repr(kv[0])):
        out.append(f'mouse_map {key} {action}')
    return out


if __name__ == '__main__':
    print('\n'.join(dump(*sys.argv[1:])))
