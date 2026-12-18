#!/usr/bin/env python3
"""The window switcher's list (what zsh/bin/window shows in fzf), and closing a
window from it.

    window_list.py CLOSED_ENTRIES ORDER_FILE
        prints the rows: `id<TAB>label`, with a header row `tab:<tab id><TAB>...`
        before each tab's windows
    window_list.py CLOSED_ENTRIES ORDER_FILE close WINDOW_ID
        closes a window, and records its row in CLOSED_ENTRIES so that the
        list goes on showing it, dimmed, where it was

Standard library only, so that it starts as fast as python3 does: it runs on
every open of the switcher and on every reload after a close. The row for a
window is what its foreground process is (a Claude Code window's session title
and agent state, which kitty/focus_watcher.py publishes as user vars), with
its project's directory name after it and a bell if it has rung one.
"""

import json
import os
import re
import subprocess
import sys
import unicodedata

# Names can't line up past this many characters; a longer one pushes its project out
NAME_WIDTH_MAX = 48

MARKERS = {
    'blocked': '\033[1;31m!\033[0m',
    'error': '\033[1;31m✗\033[0m',
    'working': '\033[33m…\033[0m',
    'done': '\033[1;32m✓\033[0m',
}
# kitty's activity symbol (tab_activity_symbol in kitty-base.conf), in red, in the
# marker cell of a window that has had output since you last looked at it: as
# kitty/tab_bar.py draws it, and only for a window without an agent state, since
# Claude Code repaints when it loses focus, which kitty counts as activity
ACTIVITY_MARK = '\033[31m>\033[0m'
ANSI = re.compile(r'\x1b\[[0-9;]*m')


def marker(state: str) -> str:
    """The agent state's marker; a blank for any other, so labels line up."""
    return MARKERS.get(state, ' ')


def display_width(text: str) -> int:
    """Terminal cells the text takes (wide characters two, combining ones none)."""
    return sum(
        0 if unicodedata.combining(c) or unicodedata.category(c) in ('Mn', 'Me', 'Cf')
        else 2 if unicodedata.east_asian_width(c) in 'WF' else 1
        for c in text)


def tail(path: str) -> str:
    """The last component of a path, like zsh's :t."""
    return path.rstrip('/').rsplit('/', 1)[-1]


def first(*values):
    """The first value that isn't None or False, like jq's //; '' if none."""
    for v in values:
        if v is not None and v is not False:
            return v
    return ''


def project_tab_name(directory: str) -> str:
    """The title of the tab a directory's project lives in: the main worktree's
    directory name, so that a linked worktree shares its repo's tab. The same as
    `git rev-parse --git-common-dir` gives (see _project_tab_name in
    zsh/functions/project.zsh), read from the files git keeps rather than by
    running git, once for each tab."""
    d = directory
    while d:
        dot_git = os.path.join(d, '.git')
        if os.path.isdir(dot_git):
            return os.path.basename(d.rstrip('/'))
        if os.path.isfile(dot_git):
            # a linked worktree: .git says `gitdir: <main>/.git/worktrees/<name>`,
            # whose commondir file leads back to <main>/.git
            try:
                with open(dot_git) as f:
                    gitdir = os.path.join(d, f.read().strip().removeprefix('gitdir:').strip())
                with open(os.path.join(gitdir, 'commondir')) as f:
                    common = os.path.realpath(os.path.join(gitdir, f.read().strip()))
                if os.path.basename(common) == '.git':
                    return os.path.basename(os.path.dirname(common))
            except OSError:
                pass
            break
        parent = os.path.dirname(d)
        if parent == d:
            break
        d = parent
    return tail(directory)


def tab_label(title: str, overridden: bool, active_cwd: str) -> str:
    """A tab's name: its project if kitty is naming it after its active window's
    title (it has none of its own), else its title, cut to its last component if
    that is a path."""
    if not overridden and active_cwd:
        return project_tab_name(active_cwd)
    return tail(title) if '/' in title else title


def process_name(window: dict) -> str:
    """What the window's foreground process is called; `claude` for one attached
    to a remote Claude session (remote-claude attach), which runs kitten here."""
    remote = (window.get('user_vars') or {}).get('remote_claude')
    if first(remote) != '':
        return 'claude'
    procs = window.get('foreground_processes') or []
    cmdline = (procs[-1].get('cmdline') if procs else None) or []
    command = str(first(cmdline[0] if cmdline else None))
    return command.removeprefix('-').split('/')[-1]


def name_and_marker(proc: str, agent_state: str = '', agent_title: str = '') -> tuple[str, str]:
    """(marker, name) of a window's row: a claude window's session title and
    state, else the process's name."""
    if proc == 'claude':
        return marker(agent_state), agent_title or proc
    return marker(''), proc


def label(mark: str, name: str, cwd: str, width: int = 0, bell: bool = False) -> str:
    """One row's label, the name padded to `width` so that the projects line up."""
    text = f'{mark} \033[2m{name}\033[0m'
    base = tail(cwd)
    if base:
        text += ' ' * max(width - len(name), 0) + f'  \033[2m{base}\033[0m'
    return text + ('  🔔' if bell else '')


class Row:
    """A window's row, before its label is padded: the id, the window's pieces,
    and its tab."""

    def __init__(self, window: dict, tab: dict, tab_names: dict[int, str]):
        user_vars = window.get('user_vars') or {}
        procs = window.get('foreground_processes') or []
        self.id = str(window['id'])
        self.tab_id = str(tab['id'])
        if tab['id'] not in tab_names:
            active = next((w for w in tab.get('windows') or [] if w.get('is_active')), {})
            active_procs = active.get('foreground_processes') or []
            active_cwd = str(first((active_procs[0].get('cwd') if active_procs else None), active.get('cwd')))
            tab_names[tab['id']] = tab_label(str(first(tab.get('title'))), tab.get('title_overridden') is not False, active_cwd)
        self.tab = tab_names[tab['id']]
        self.cwd = str(first((procs[0].get('cwd') if procs else None), window.get('title')))
        self.proc = process_name(window)
        self.mark, self.name = name_and_marker(
            self.proc, str(first(user_vars.get('agent_state'))), str(first(user_vars.get('agent_title'))))
        self.bell = bool(window.get('needs_attention'))
        if window.get('has_activity_since_last_focus') and not user_vars.get('agent_state'):
            self.mark = ACTIVITY_MARK


def live_rows(kitty_ls: list, skip_self: bool = True) -> list[Row]:
    tab_names: dict[int, str] = {}
    return [Row(w, tab, tab_names)
            for os_window in kitty_ls for tab in os_window.get('tabs') or [] for w in tab.get('windows') or []
            if not (skip_self and w.get('is_self'))]


def live_lines(rows: list[Row]) -> list[tuple[str, str, str, str]]:
    """(id, label, tab id, tab name) of each, the names padded to line up."""
    width = max([len(r.name) for r in rows if len(r.name) <= NAME_WIDTH_MAX], default=0)
    return [(r.id, label(r.mark, r.name, r.cwd, width, r.bell), r.tab_id, r.tab) for r in rows]


def read_closed(path: str, need: int) -> dict[str, tuple[str, str, str]]:
    """id -> (label, tab id, tab name) of each closed row recorded in the file;
    a line needs at least `need` fields."""
    closed: dict[str, tuple[str, str, str]] = {}
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            for line in f.read().split('\n'):
                parts = line.split('\t')
                if len(parts) >= need and parts[0] != '':
                    parts += [''] * (4 - len(parts))
                    closed[parts[0]] = (parts[1], parts[2], parts[3])
    except OSError:
        pass
    return closed


def closed_line(window_id: str, text: str, tab_id: str, tab: str) -> tuple[str, str, str, str]:
    return (f'closed:{window_id}', f'\033[2m[closed] {text}\033[0m', tab_id, tab)


def ordered(live: list[tuple[str, str, str, str]], closed_path: str, order_path: str) -> list[tuple[str, str, str, str]]:
    """The rows in their final order. With a saved order (a reload after a
    close), each window keeps its place, a closed one in its place dimmed, and
    new windows follow. Without (the first load), kitty's order, with closed
    rows from the file where their window is, and the rest at the end."""
    try:
        with open(order_path, encoding='utf-8', errors='replace') as f:
            saved = f.read().split('\n')
        saved_nonempty = os.path.getsize(order_path) > 0
    except OSError:
        saved, saved_nonempty = [], False
    by_id = {line[0]: line for line in live if line[0]}
    if saved_nonempty:
        closed = read_closed(closed_path, 1)
        if saved and saved[-1] == '':
            saved.pop()
        rows = []
        for window_id in saved:
            if window_id in by_id:
                rows.append(by_id[window_id])
            elif window_id in closed:
                rows.append(closed_line(window_id, *closed[window_id]))
        rows += [line for line in live if line[0] and line[0] not in set(saved)]
        return rows
    closed = read_closed(closed_path, 2)
    rows, seen = [], set()
    for line in live:
        if not line[0]:
            continue
        seen.add(line[0])
        rows.append(closed_line(line[0], line[1], line[2], line[3]) if line[0] in closed else line)
    rows += [closed_line(i, *closed[i]) for i in closed if i not in seen]
    return rows


def with_headers(rows: list[tuple[str, str, str, str]]) -> list[str]:
    """Each row indented under its tab, and a header row (id `tab:<tab id>`)
    before each tab's windows, so that the list reads top to bottom in the tab
    bar's order: the tab's name and a rule out to where the widest row ends."""
    width = max([display_width(ANSI.sub('', r[1])) + 2 for r in rows if r[0]], default=0)
    lines = []
    for i, (window_id, text, tab_id, tab) in enumerate(rows):
        if not window_id:
            continue
        if i == 0 or rows[i - 1][2] != tab_id:
            rule = max(width - display_width(tab) - 1, 2)
            lines.append(f'tab:{tab_id}\t\033[1m{tab}\033[0m \033[2m{"─" * rule}\033[0m')
        lines.append(f'{window_id}\t  {text}')
    return lines


def kitty_ls() -> list:
    try:
        out = subprocess.run(['kitty', '@', 'ls'], capture_output=True, stdin=subprocess.DEVNULL, check=True).stdout
        return json.loads(out)
    except Exception:
        return []


def close(closed_path: str, window_id: str) -> None:
    window_id = window_id.removeprefix('closed:')
    # a tab's header row is not a window
    if not window_id.isdigit():
        return
    if window_id in read_closed(closed_path, 1):
        return
    rows = [r for r in live_rows(kitty_ls(), skip_self=False) if r.id == window_id]
    if rows:
        r = rows[0]
        # a closed row names the process, never the session: its state is gone
        mark, name = name_and_marker(r.proc)
        text = label(mark, name, r.cwd)
        # the tab goes along, so the row keeps its header once the tab is gone
        with open(closed_path, 'a', encoding='utf-8') as f:
            f.write(f'{window_id}\t{text}\t{r.tab_id}\t{r.tab}\n')
    subprocess.run(['kitty', '@', 'close-window', '--match', f'id:{window_id}'],
                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def main(argv: list[str]) -> int:
    if len(argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    closed_path, order_path = argv[1], argv[2]
    if len(argv) >= 5 and argv[3] == 'close':
        close(closed_path, argv[4])
        return 0
    lines = with_headers(ordered(live_lines(live_rows(kitty_ls())), closed_path, order_path))
    sys.stdout.buffer.write(''.join(line + '\n' for line in lines).encode('utf-8'))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
