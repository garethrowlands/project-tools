"""Tab title for kitty: a short title, and under it (in a vertical tab bar) what the tab is doing.

kitty calls `draw_title` for `{custom}` in the tab title template; it draws the
activity symbol and the title too, so it replaces `{activity_symbol}` and
`{title}` in kitty.conf:

    tab_title_template "{fmt.fg.red}{bell_symbol}{fmt.fg.tab}{activity_symbol * 0}{custom}"

`{activity_symbol * 0}` draws nothing, and has to be there: kitty puts its own
activity symbol in front of any template that doesn't name the field, which
would show it for agents after all, and twice for other windows.

A tab gets one marker for the agents in its windows — the most pressing of
red `!` (one is blocked on you), green `✓` (one has finished since you last
looked) and yellow `…` (one is working) — or nothing, in bold. A dim `◦` marks
an agent that is idle but has background work running (a dev server, a monitor,
a task): the conversation is waiting for you, so it is less pressing than a busy
one. The states are the `agent_state` user vars that focus_watcher.py keeps up
to date.

With `tab_bar_edge left` (or right) and `tab_title_max_lines` above 1 a line
for each agent follows the title, led by its marker, in front of the Claude
session title (`agent_title`, also from focus_watcher.py), then a line for each
other window; see status_lines. In a
horizontal bar, where kitty drops everything after the first line, the
most pressing agent's marker leads the title instead, and nothing follows it.

The activity symbol (`tab_activity_symbol`, in red) is kitty's, but only for
windows without an agent: Claude Code repaints when it loses focus, which kitty
counts as activity, so a tab of agents would always show it. Agents have their
marker instead. The symbol stays on the first line, with the bell.

A tab with no name of its own (one you made by detaching a window, say) would
show its active window's title, which for a `claude` window is the
conversation's; it shows its project instead (tab_label).

A title that is a path keeps its last directory whole and cuts the ones above
it to their first letter, fish style, dropping all but the nearest few:
`github.com/garethrowlands/project-tools` is `g/g/project-tools`, and
`/Users/gareth/worktrees/project-tools/fix-tabs` is `…/w/p/fix-tabs`. That
`…/` is drawn dimmer than the title, to tell it from the working marker.
"""

from typing import Any

from kitty.fast_data_types import LEFT_EDGE, RIGHT_EDGE, get_boss, get_options
from kitty.tab_bar import color_from_int

# most pressing first: (states, marker, colour)
MARKERS = (
    (('blocked',), '!', 'red'),
    (('error',), '✗', 'red'),
    (('done',), '✓', 'green'),
    (('working',), '…', 'yellow'),
)


# how many directories above the last one keep their first letter
MAX_ANCESTORS = 2


def short_title(title: str, dim: str = '', plain: str = '') -> str:
    # `dim` and `plain` are the colour codes around the mark for dropped directories
    if '/' not in title:
        return title
    *ancestors, name = title.rstrip('/').split('/')
    if not name:
        return title
    root = ''
    if ancestors and not ancestors[0]:
        root, ancestors = '/', ancestors[1:]
    if len(ancestors) > MAX_ANCESTORS:
        root, ancestors = f'{dim}…/{plain}', ancestors[-MAX_ANCESTORS:]
    # a hidden directory keeps its dot: .config is .c
    initials = (a[:2] if a.startswith('.') else a[:1] for a in ancestors)
    return root + ''.join(f'{i}/' for i in initials) + name


def tab_is_bold(fg: Any) -> bool:
    # whether the tab being drawn has a bold title anyway (kitty's default for the active tab)
    try:
        opts = get_options()
        return (opts.active_tab_font_style if fg.tab_data.is_active else opts.inactive_tab_font_style)[0]
    except Exception:
        return False


def state_marker(data: dict[str, Any], state: str) -> str:
    # the marker for one agent's state: bold, in the state's colour, then back to
    # the tab's own; '' for idle, which gets none, as in the window picker
    try:
        if state == 'background':
            dim, plain = dim_colour(data)
            return f'{dim}◦{plain}'
        fmt = data['fmt']
        fg = fmt.fg
        for wanted, symbol, colour in MARKERS:
            if state in wanted:
                nobold = '' if tab_is_bold(fg) else fmt.nobold
                return f'{fmt.bold}{getattr(fg, colour)}{symbol}{nobold}{fg.tab}'
    except Exception:
        pass
    return ''


def dim_colour(data: dict[str, Any]) -> tuple[str, str]:
    # the tab's text colour, halfway to its background; then back to the text colour
    try:
        fg = data['fmt'].fg
        text = color_from_int(fg.draw_data.tab_fg(fg.tab_data))
        back = color_from_int(fg.draw_data.tab_bg(fg.tab_data))
        mixed = ((getattr(text, c) + getattr(back, c)) // 2 for c in ('red', 'green', 'blue'))
        return getattr(fg, '_' + ''.join(f'{v:02x}' for v in mixed)), fg.tab
    except Exception:
        return '', ''


def activity(data: dict[str, Any]) -> str:
    try:
        symbol = get_options().tab_activity_symbol
        tab = get_boss().tab_for_id(data['tab_id'])
        if symbol and tab and any(
                w.has_activity_since_last_focus and not w.user_vars.get('agent_state') for w in tab):
            fg = data['fmt'].fg
            return f'{fg.red}{symbol}{fg.tab}'
    except Exception:
        pass
    return ''


# every agent state, most pressing first: the order of the agents' lines
PRESSING = ('blocked', 'error', 'done', 'working', 'background', 'idle')


def option(name: str, default: int) -> int:
    try:
        return int(getattr(get_options(), name))
    except Exception:
        return default


def cut(text: str, room: int) -> str:
    # kitty cuts a line that is too long itself, but leaves a stray last
    # character after the ellipsis, and takes a +N with it: cut it here
    if room > 0 and len(text) > room:
        return text[:max(room - 1, 1)].rstrip() + '…'
    return text


def shell_name(window: Any) -> str:
    # what the window's foreground process is called: the shell, for one at a prompt
    try:
        return str(window.child.foreground_processes[-1]['cmdline'][0]).rsplit('/', 1)[-1].lstrip('-')
    except Exception:
        return ''


def program_entries(tab: Any) -> list[tuple[str, str, str]]:
    # what the windows that aren't agents are running: the command, as typed
    # (shell integration reports it), else the process's name, which for a shell
    # at a prompt is the shell's. Commands first, the tab's active window's first
    # of them, then the windows at a prompt.
    active = getattr(tab, 'active_window', None)
    entries = []
    for window in sorted(tab, key=lambda w: (bool(getattr(w, 'at_prompt', True)), w is not active)):
        if window.user_vars.get('agent_state'):
            continue
        command = ''
        if not getattr(window, 'at_prompt', True):
            command = ' '.join(str(getattr(window, 'last_cmd_cmdline', '') or '').split())
        command = command or shell_name(window)
        if command:
            entries.append(('', command, 'program'))
    return entries


def agent_entries(data: dict[str, Any], tab: Any) -> list[tuple[str, str, str]]:
    # (marker, session title, 'agent') of each agent in the tab, the most
    # pressing first and, of equals, the most recently changed. An agent with no
    # title yet is just its marker, or for an idle one the word "claude", so that
    # it still shows that it is there.
    agents = []
    for window in tab:
        state = window.user_vars.get('agent_state')
        if state:
            rank = PRESSING.index(state) if state in PRESSING else len(PRESSING)
            at = float(window.user_vars.get('agent_state_at') or '0')
            title = str(window.user_vars.get('agent_title') or '')
            agents.append((rank, -at, state, title))
    agents.sort(key=lambda a: a[:2])
    entries = []
    for _, _, state, title in agents:
        mark = state_marker(data, state)
        if title:
            entries.append((mark, title, 'agent'))
        elif state in ('idle', 'background'):
            entries.append((mark, 'claude', 'program'))
        else:
            entries.append((mark, '', 'agent'))
    return entries


def status_lines(data: dict[str, Any]) -> list[str]:
    # what a vertical tab (tab_title_max_lines 2 or more) says below its title:
    # a line for each agent, the most pressing first: its marker (! ✓ …) then
    # its Claude session title, in the dim colour like every line but the
    # first; just the marker until the session has a title. Then a line for each command running in a
    # window that isn't an agent. When there are more than there are lines, the
    # last says how many more ("+3 more"); with a single line, it is the most
    # pressing agent's, and "+N" for its other agents. No lines, so the tab
    # stays one, when there is nothing to say. No indent: under tab_bar_style
    # separator the first line has none either.
    tab = get_boss().tab_for_id(data['tab_id'])
    if not tab:
        return []
    slots = max(1, option('tab_title_max_lines', 2) - 1)
    limit = option('tab_title_max_length', 0)
    agents = agent_entries(data, tab)
    entries = agents + program_entries(tab)
    if not entries:
        return []
    more = 0
    suffix = ''
    if slots == 1:
        if entries[0][2] == 'agent' and entries[0][1] and len(agents) > 1:
            suffix = f' +{len(agents) - 1}'
        shown = entries[:1]
    elif len(entries) > slots:
        shown = entries[:slots - 1]
        more = len(entries) - len(shown)
    else:
        shown = entries
    # the marker's cell is kept on every line, so that the text starts in the same
    # column whatever the state, and wherever a marker turns up
    pad = ' '
    dim, plain = dim_colour(data)
    lines = []
    for mark, text, kind in shown:
        prefix = mark or pad
        # a marker, or the pad that stands in for one, is one cell wide
        text = cut(text, limit - (1 if prefix else 0) - len(suffix) if limit > 0 else 0)
        lines.append(f'{prefix}{dim}{text}{suffix}{plain}' if text else mark)
    if more:
        lines.append(f'{pad}{dim}+{more} more{plain}')
    return lines


def status_line(data: dict[str, Any]) -> str:
    try:
        return '\n'.join(status_lines(data))
    except Exception:
        return ''


def vertical() -> bool:
    # whether the tab bar is on a side: a title can have lines under it there.
    # Assumed when kitty can't say.
    try:
        return get_options().tab_bar_edge in (LEFT_EDGE, RIGHT_EDGE)
    except Exception:
        return True


def lead_marker(data: dict[str, Any]) -> str:
    # the marker of the tab's most pressing agent, '' if none is not idle
    try:
        tab = get_boss().tab_for_id(data['tab_id'])
        return next((mark for mark, _, _ in agent_entries(data, tab) if mark), '') if tab else ''
    except Exception:
        return ''


# cwd -> its project's name
project_labels: dict[str, str] = {}


def project_label(cwd: str) -> str:
    """The name of the project `cwd` is in, by the rule of `_project_tab_name` in
    zsh/functions/project.zsh, which names the tabs switch-project makes: the
    repo's directory name, a linked worktree's main repo's, else the directory's
    own name. Read from the files git keeps, without running git: it is called
    for every tab drawn."""
    if not cwd:
        return ''
    if cwd in project_labels:
        return project_labels[cwd]
    import os
    label = os.path.basename(cwd.rstrip('/'))
    d = cwd
    while True:
        dot_git = os.path.join(d, '.git')
        if os.path.isdir(dot_git):
            label = os.path.basename(d)
            break
        if os.path.isfile(dot_git):
            # a linked worktree: .git says `gitdir: <main>/.git/worktrees/<name>`,
            # whose commondir file leads back to <main>/.git
            try:
                with open(dot_git) as f:
                    gitdir = f.read().strip().removeprefix('gitdir:').strip()
                gitdir = os.path.join(d, gitdir)
                with open(os.path.join(gitdir, 'commondir')) as f:
                    common = os.path.realpath(os.path.join(gitdir, f.read().strip()))
                label = os.path.basename(os.path.dirname(common)) if os.path.basename(common) == '.git' else os.path.basename(d)
            except Exception:
                label = os.path.basename(d)
            break
        parent = os.path.dirname(d)
        if parent == d:
            break
        d = parent
    project_labels[cwd] = label
    return label


def tab_label(tab: Any, title: str) -> str:
    # a tab's name if it has one; kitty gives an untitled tab its active window's
    # title, which for a claude window is the conversation, so that one is
    # named for the project its active window is in
    name = getattr(tab, 'name', None) if tab is not None else None
    if name is None or name:
        return title
    window = getattr(tab, 'active_window', None)
    return project_label(str(getattr(window, 'cwd_of_child', '') or '')) or title


def draw_title(data: dict[str, Any]) -> str:
    try:
        tab = get_boss().tab_for_id(data['tab_id'])
    except Exception:
        tab = None
    title = activity(data) + short_title(tab_label(tab, str(data.get('title', ''))), *dim_colour(data))
    if not vertical():
        mark = lead_marker(data)
        return f'{mark} {title}' if mark else title
    second = status_line(data)
    return f'{title}\n{second}' if second else title
