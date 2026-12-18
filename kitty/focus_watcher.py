"""Global kitty watcher: tracks when you last looked at each window, and what
the Claude Code agent in it is doing.

Enable in kitty.conf (kitty loads it once, at startup):

    watcher focus_watcher.py

Two jobs:

1. Stamps each window's `seen_at` user var (wall-clock epoch seconds) both when
   it gains focus and when it loses it, so `kitty @ ls` shows it under
   `user_vars`. kitty's own `last_focused_at` only records the gain, which
   can't tell "the agent finished while I was watching" from "it finished
   after I left". (Focus events only reach windows created after the watcher
   was loaded.)

2. Works out the agent state of every window running `claude` — blocked, error,
   working, background, done or idle — and publishes it as the window's `agent_state`
   user var (and, as `agent_state_at`, the epoch second it last changed, which
   next-agent orders by): when the window's program status changes, when its focus
   changes, and every POLL_SECONDS for the windows that don't report one. When a state changes it redraws the tab
   bar (tab_bar.py turns the var into a tab marker; the window's Claude session title goes with it as `agent_title`, for the second line of a vertical tab) and, if the agent got
   blocked or finished in a window you aren't looking at, sends a desktop
   notification that focuses that window when clicked.

The state comes first from the window's Program Status Protocol (OSC 7501)
records, which Claude Code (2.1.295 and later) sends once the terminal answers
its startup query, and which kitty 0.50 keeps on `window.program_status`:
`status_state` picks the most pressing of the `claude-code` records. kitty
itself keeps `done` until you focus the window or press a key, so it needs no
`seen_at`. A window with no such record - an older Claude Code, or one whose
idle record kitty dropped at a prompt - falls back to the session's status in
`claude agents --json` (run for each config dir without kitty waiting on it,
see refresh_agents), by the same rules as `agent_state`. The watcher stamps a
status change itself, so a session it has only ever seen idle is idle, not
done. The window picker, its project preview, next-agent and tidy-windows read
the state this publishes.

The title is the one Claude Code gives the window (your `--name` or `/rename`,
else its generated title), published as `agent_title` while `claude` is the
window's foreground process. Nothing here reads Claude Code's internal session
files or transcripts.
"""

import json
import os
import shutil
import signal
import subprocess
import time
from glob import escape as glob_escape
from glob import glob
from typing import Any

POLL_SECONDS = 2.0
# autosave: events mark the session changed; every AUTOSAVE_CHECK_SECONDS a save is
# started if it is marked and the last was at least AUTOSAVE_MIN_GAP ago, and a
# save is started regardless every AUTOSAVE_FULL_SECONDS, for the changes that
# raise no event (layouts, moving windows, a new Claude session id)
AUTOSAVE_CHECK_SECONDS = 15.0
AUTOSAVE_MIN_GAP = 30.0
AUTOSAVE_FULL_SECONDS = 600.0
STATUS_APP = 'claude-code'
# most pressing first: the state a window gets when its records hold several
STATUS_ORDER = ('blocked', 'error', 'done', 'working', 'idle')
NOTIFY = {'blocked': 'Claude needs you', 'error': 'Claude failed', 'done': 'Claude finished'}

# window id -> the agent state last published for it
published: dict[int, str] = {}
# window id -> the session title last published for it
published_title: dict[int, str] = {}
# window id -> (at a prompt, last command) last seen for it, for redrawing the
# tab bar's program line when it changes
program_seen: dict[int, tuple[bool, str]] = {}
timer_started = False
# window id -> when a title change last refreshed it (monotonic), so a burst of
# them (Claude Code animates its title) doesn't re-read the process table for each
refreshed_at: dict[int, float] = {}
TITLE_REFRESH_GAP = 0.5
# KITTY_WATCHER_PROFILE=1 logs how long each poll takes (see poll)
PROFILE = bool(os.environ.get('KITTY_WATCHER_PROFILE'))
# the session has changed since the last autosave was started
save_dirty = False
last_save_at = 0.0
# kitty is quitting: its windows are closing, so a save now would record a
# session with the windows missing
quitting = False


def find_claude(path: str | None = None) -> str:
    """The `claude` to run: on PATH, else where its installer puts it (kitty
    started from the Dock has launchd's PATH, without ~/.local/bin)."""
    return shutil.which('claude', path=path) or os.path.expanduser('~/.local/bin/claude')


CLAUDE = find_claude()
# pid -> {'status', 'session_id', 'config_dir'} of every live Claude session, from
# the last complete `claude agents --json` run across the config dirs
agents: dict[int, dict[str, str]] = {}
# the run under way: (config dir, process, its output file) for each config dir
agents_batch: list[tuple[str, Any, Any]] = []
# pid -> (status, when the watcher saw it change to that; 0 if never seen changing)
status_seen: dict[int, tuple[str, float]] = {}
# when the run under way (or the last one) was started
agents_started_at = 0.0
# a run is started at most this often, and only while some window needs it: each
# `claude agents --json` is a Bun process, ~0.1s of CPU
AGENTS_INTERVAL = 6.0
# a run still going after this long is killed, and what did finish is taken
AGENTS_TIMEOUT = 10.0
# kitty/tab_bar.py, loaded for its project_label (see project_label below)
tab_bar_module: Any = None


def is_config_dir(path: str) -> bool:
    """Whether Claude Code has used `path` as a config dir: `claude agents` writes
    its own files into the directory it is pointed at, so a ~/.claude-* that
    isn't one (a backup, say) is left alone."""
    return any(os.path.exists(os.path.join(path, name)) for name in ('.claude.json', 'settings.json'))


def config_dirs() -> list[str]:
    """~/.claude and every ~/.claude-* config dir: `claude agents --json` lists
    one config dir's sessions, so a `claude` started with CLAUDE_CONFIG_DIR set
    (a separate work profile) is only listed by a run with that set."""
    home = os.path.expanduser('~')
    default = os.path.join(home, '.claude')
    others = sorted(glob(os.path.join(glob_escape(home), '.claude-*')))
    return [p for p in [default] + others if os.path.isdir(p) and is_config_dir(p)]


def parse_agents(text: str, config_dir: str) -> dict[int, dict[str, str]]:
    """pid -> status, session id and config dir of each session in one
    `claude agents --json` listing; background jobs (no pid) are left out, and
    anything that isn't a listing is nothing."""
    try:
        entries = json.loads(text)
    except ValueError:
        return {}
    found: dict[int, dict[str, str]] = {}
    if not isinstance(entries, list):
        return found
    for entry in entries:
        if isinstance(entry, dict) and isinstance(entry.get('pid'), int) and not isinstance(entry.get('pid'), bool):
            found[entry['pid']] = {'status': str(entry.get('status') or ''), 'session_id': str(entry.get('sessionId') or ''),
                                   'config_dir': config_dir}
    return found


def start_agents_batch() -> None:
    global agents_started_at
    import tempfile
    agents_started_at = time.time()
    for config_dir in config_dirs():
        out = tempfile.TemporaryFile()
        try:
            proc = subprocess.Popen([CLAUDE, 'agents', '--json'], env={**os.environ, 'CLAUDE_CONFIG_DIR': config_dir},
                                    stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.DEVNULL, start_new_session=True)
        except Exception:
            out.close()
            continue
        agents_batch.append((config_dir, proc, out))


def finish_agents_batch(wait: bool) -> bool:
    """Takes the run's listings as the new snapshot once every process has
    exited (waiting for them if `wait`); False if they are still running. One
    still running after AGENTS_TIMEOUT is killed, and lists nothing."""
    global agents
    if not wait and any(proc.poll() is None for _, proc, _ in agents_batch):
        if time.time() - agents_started_at < AGENTS_TIMEOUT:
            return False
        for _, proc, _ in agents_batch:
            if proc.poll() is None:
                try:
                    # its own session (start_new_session): the whole group, children too
                    os.killpg(proc.pid, signal.SIGKILL)
                except Exception:
                    proc.kill()
    found: dict[int, dict[str, str]] = {}
    for config_dir, proc, out in agents_batch:
        try:
            proc.wait()
            out.seek(0)
            found.update(parse_agents(out.read().decode('utf-8', 'replace'), config_dir))
        except Exception:
            pass
        finally:
            out.close()
    agents_batch.clear()
    agents = found
    return True


def refresh_agents(wait: bool = False, wanted: bool = True) -> None:
    """Keeps `agents` up to date without kitty waiting on `claude`: a call starts
    a run of `claude agents --json` for each config dir (if `wanted`, and none
    started in the last AGENTS_INTERVAL), and a later call, once they have all
    exited, takes their listings as the new snapshot. With `wait`, any run under
    way is finished and a fresh one is run to the end."""
    if agents_batch and not finish_agents_batch(wait):
        return
    if wait:
        start_agents_batch()
        finish_agents_batch(True)
    elif wanted and time.time() - agents_started_at >= AGENTS_INTERVAL:
        start_agents_batch()


def status_since(pid: int, status: str, now: float) -> float:
    """When the watcher saw `pid`'s status change to `status`: 0 the first time
    it sees the session (so an old one isn't taken for having just finished),
    else the time of the change it saw last."""
    seen = status_seen.get(pid)
    if seen is None:
        status_seen[pid] = (status, 0.0)
        return 0.0
    if seen[0] != status:
        status_seen[pid] = (status, now)
        return now
    return seen[1]


def clean_title(title: str) -> str:
    """A `claude` window's title as Claude Code sets it - your name for the
    session (`--name`, `/rename`), else its generated title - without the
    spinner or `✳` it can put in front; '' for its placeholder (`Claude Code`)
    before there is a title, or for the bare process name."""
    import unicodedata
    i = 0
    while i < len(title) and (title[i] == '·' or unicodedata.category(title[i]) in ('So', 'Sm', 'Sk', 'Zs')):
        i += 1
    title = title[i:].strip()
    return '' if title.casefold() in ('', 'claude', 'claude code') else title


def agent_state(status: str, since: float, seen_at: str, looked_at: bool) -> str:
    """`status` and `since` (epoch seconds of its last change) are the session
    file's; `seen_at` is the window's user var, '' if it has none."""
    if status == 'waiting':
        return 'blocked'
    if status == 'busy':
        return 'working'
    # 'shell': undocumented; a session sits in it once its turn has finished
    if status in ('idle', 'shell'):
        if seen_at.isdigit() and not looked_at and since > int(seen_at):
            return 'done'
        return 'idle'
    return ''


def foreground(window: Any) -> list[Any]:
    """The window's foreground processes, [] if they can't be read. Each read
    scans the machine's whole process table (and reads each process's command
    line and cwd), on kitty's main thread, so it is read once per window per
    refresh and passed on as `procs`."""
    try:
        return list(window.child.foreground_processes)
    except Exception:
        return []


def claude_pid(window: Any, procs: list[Any] | None = None) -> int:
    """The pid of the window's frontmost foreground process if that is `claude`
    right now, else 0. Session files outlive their process and pids get
    reused, so a state is only ever read for a live claude."""
    try:
        process = (foreground(window) if procs is None else procs)[-1]
        name = os.path.basename((process['cmdline'] or [''])[0].lstrip('-'))
        return int(process['pid']) if name == 'claude' else 0
    except Exception:
        return 0


def is_claude_window(window: Any, procs: list[Any] | None = None) -> bool:
    """Whether the window runs Claude Code: here (`claude_pid`), or on another
    machine through `kitten ssh` (`remote-claude attach` marks those with the
    remote_claude user var), where Claude's title still reaches child_title."""
    return claude_pid(window, procs) != 0 or bool(window.user_vars.get('remote_claude'))


def status_state(records: Any) -> str:
    """The agent state in a window's program status records (a list of dicts
    with `app` and `state`), the most pressing one of Claude Code's, or ''.
    `msg` and `title` can hold commands and paths, so they are never read."""
    try:
        states = {r['state'] for r in records if r['app'] == STATUS_APP}
        return next((s for s in STATUS_ORDER if s in states), '')
    except Exception:
        return ''


def status_records(window: Any) -> list[Any]:
    """kitty's `window.program_status` is internal, not documented, so a kitty
    without it, or that has renamed it, just means no records."""
    try:
        return window.program_status.as_list()
    except Exception:
        return []


def session_status(window: Any, procs: list[Any] | None = None) -> str:
    """The status `claude agents --json` gives a `claude` anywhere among the
    window's foreground processes (not only the frontmost: a background job
    such as `glab` or a dev server can be listed after it), '' if it lists
    none of them."""
    try:
        for process in (foreground(window) if procs is None else procs):
            if os.path.basename((process['cmdline'] or [''])[0].lstrip('-')) != 'claude':
                continue
            agent = agents.get(int(process['pid']))
            if agent:
                return agent['status']
    except Exception:
        pass
    return ''


def needs_agents(window: Any, procs: list[Any] | None = None) -> bool:
    """Whether the window's state needs `claude agents --json`: it runs `claude`,
    and its own records (OSC 7501) either say nothing or say working (which the
    listing may demote to background)."""
    try:
        if not any(os.path.basename((p['cmdline'] or [''])[0].lstrip('-')) == 'claude'
                   for p in (foreground(window) if procs is None else procs)):
            return False
    except Exception:
        return False
    return status_state(status_records(window)) in ('', 'working')


def window_state(window: Any, looked_at: bool, procs: list[Any] | None = None) -> str:
    state = status_state(status_records(window))
    if state == 'working' and session_status(window, procs) in ('idle', 'shell'):
        # the records are working, but the conversation's own turn is over: what
        # runs is background work (a dev server, a monitor, a task), which
        # doesn't need you and isn't the agent being busy
        return 'background'
    if state:
        return state
    pid = claude_pid(window, procs)
    agent = agents.get(pid) if pid else None
    if not agent:
        return ''
    # whole seconds, like seen_at: a change in the second you looked counts as seen
    since = status_since(pid, agent['status'], float(int(time.time())))
    return agent_state(agent['status'], since, str(window.user_vars.get('seen_at', '')), looked_at)


def is_looked_at(boss: Any, window: Any) -> bool:
    from kitty.fast_data_types import current_focused_os_window_id
    return boss.active_window is window and window.os_window_id == current_focused_os_window_id()


def project_label(cwd: str) -> str:
    """The project `cwd` is in, by kitty/tab_bar.py's rule (loaded from beside
    this file's real path), else the directory's name."""
    global tab_bar_module
    try:
        if tab_bar_module is None:
            import importlib.util
            path = os.path.join(os.path.dirname(os.path.realpath(__file__)), 'tab_bar.py')
            spec = importlib.util.spec_from_file_location('project_tools_tab_bar', path)
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            tab_bar_module = module
        return tab_bar_module.project_label(cwd)
    except Exception:
        return os.path.basename(cwd.rstrip('/'))


def notify(boss: Any, window: Any, state: str) -> None:
    tab = window.tabref()
    # the tab's own name, not its title: an untitled tab shows a window's title,
    # which for a claude window is the conversation, not the place; so, as on
    # the tab bar, it goes by its active window's project
    name = (tab.name or '') if tab else ''
    if tab and not name:
        active = getattr(tab, 'active_window', None) or window
        name = project_label(str(getattr(active, 'cwd_of_child', '') or ''))
    where = [name, os.path.basename(window.cwd_of_child or '')]
    if where[0] == where[1]:
        where = where[1:]  # a project's own directory: said once
    manager = boss.notification_manager
    cmd = manager.create_notification_cmd()
    cmd.title = NOTIFY[state]
    cmd.body = ' › '.join(x for x in where if x)
    window_id = window.id
    cmd.on_activation = lambda *a: boss.set_active_window(window_id, switch_os_window_if_needed=True)
    manager.notify_with_command(cmd, window_id)


def refresh(boss: Any, window: Any, looked_at: bool, procs: list[Any] | None = None) -> None:
    """Publishes the window's agent state and its session's title if either has
    changed, and clears an `agent_hint` left by an older copy of this watcher."""
    if procs is None:
        procs = foreground(window)
    state = window_state(window, looked_at, procs)
    # child_title is the title the program set; window.title puts a title set
    # from outside (`kitty @ set-window-title`, say from a shell hook) ahead of it
    raw = getattr(window, 'child_title', None)
    if raw is None:
        raw = getattr(window, 'title', '')
    raw = str(raw or '')
    # the shell titles a window with the command typed at its prompt (`fg`,
    # `claudek`), which claude may not replace: that is no session title
    if raw.strip() == str(getattr(window, 'last_cmd_cmdline', '') or '').strip():
        raw = ''
    title = clean_title(raw) if is_claude_window(window, procs) else ''
    state_changed = state != published.get(window.id, '')
    # None for a window not seen before, so its title is checked even if it is '':
    # a var left by an older copy of this watcher may still be there
    title_changed = title != published_title.get(window.id)
    redraw = state_changed
    if window.user_vars.get('agent_hint'):
        window.set_user_var('agent_hint', None)
        redraw = True
    if not (state_changed or title_changed or redraw):
        return
    if state_changed:
        published[window.id] = state
        window.set_user_var('agent_state', state or None)
        # when it changed: next-agent goes to the most recent first
        window.set_user_var('agent_state_at', str(int(time.time())) if state else None)
    if title_changed:
        published_title[window.id] = title
        if title != (window.user_vars.get('agent_title') or ''):
            window.set_user_var('agent_title', title or None)
            redraw = True
    if redraw:
        tab_manager = boss.os_window_map.get(window.os_window_id)
        if tab_manager is not None:
            tab_manager.mark_tab_bar_dirty()
    if state_changed and state in NOTIFY and not looked_at:
        notify(boss, window, state)


def refresh_program(boss: Any, window: Any) -> None:
    """Redraws the tab bar when what a window is running changes: kitty draws
    the tab on a title change, before it has been told the command, and not
    again when the command finishes, so tab_bar.py's line for the program
    would be a step behind. Agents' windows don't have one."""
    seen = (bool(getattr(window, 'at_prompt', True)), str(getattr(window, 'last_cmd_cmdline', '') or ''))
    before = program_seen.get(window.id)
    program_seen[window.id] = seen
    if before is None or before == seen or window.user_vars.get('agent_state'):
        return
    tab_manager = boss.os_window_map.get(window.os_window_id)
    if tab_manager is not None:
        tab_manager.mark_tab_bar_dirty()


def cached_processes() -> Any:
    """Shares one scan of the process table between all the windows' reads
    for the length of a poll (kitty only caches it while rendering)."""
    try:
        from kitty.child import cached_process_data
        return cached_process_data()
    except Exception:
        import contextlib
        return contextlib.nullcontext()


def poll(boss: Any) -> None:
    started = t = time.perf_counter()
    marks: dict[str, float] = {}

    def lap(name: str) -> None:
        nonlocal t
        now = time.perf_counter()
        marks[name] = (now - t) * 1000
        t = now

    windows = list(boss.all_windows)
    with cached_processes():
        procs = {window.id: foreground(window) for window in windows}
        lap('procs')
        wanted = any(needs_agents(window, procs[window.id]) for window in windows)
        batch_before = bool(agents_batch)
        refresh_agents(wanted=wanted)
        lap('agents')
        for window in windows:
            try:
                refresh(boss, window, is_looked_at(boss, window), procs[window.id])
                refresh_program(boss, window)
            except Exception:
                pass
        lap('windows')
    if PROFILE:
        # what refresh_agents did: started a run (Popen per config dir), took a
        # finished one's listings, or nothing — the phases that can be slow
        did = 'start' if agents_batch and not batch_before else 'collect' if batch_before and not agents_batch else '-'
        log_line(f'poll: {len(windows)} windows, {(time.perf_counter() - started) * 1000:.1f} ms'
                 f' (' + ', '.join(f'{k} {v:.1f}' for k, v in marks.items()) + f'; agents {did})')
    for window_id in [i for i in refreshed_at if i not in {window.id for window in windows}]:
        del refreshed_at[window_id]
    live = {window.id for window in windows}
    for window_id in [i for i in program_seen if i not in live]:
        del program_seen[window_id]
    for window_id in [i for i in published if i not in live]:
        del published[window_id]
    for window_id in [i for i in published_title if i not in live]:
        del published_title[window_id]


autosave_proc: Any = None


def save_session_path() -> str:
    here = os.path.dirname(os.path.realpath(__file__))
    mine = os.path.join(here, '..', 'zsh', 'bin', 'save-session')
    return mine if os.path.exists(mine) else (shutil.which('save-session') or '')


def autosave(boss: Any) -> bool:
    """Runs `save-session --auto` as a separate process, and never waits for it:
    it talks to this kitty through its socket (`kitty @ ls`, `save_as_session`),
    which this thread answers, so waiting here would deadlock kitty. A run
    still going when the next is due is left to finish; the script has its own
    lock for runs started from elsewhere. The finished one is reaped here.
    False if one is still going (so the caller should try again), else True."""
    global autosave_proc
    if autosave_proc is not None and autosave_proc.poll() is None:
        return False
    autosave_proc = None
    script = save_session_path()
    listen = getattr(boss, 'listening_on', '') or os.environ.get('KITTY_LISTEN_ON', '')
    if not script or not listen or not any(True for _ in boss.all_windows):
        return True
    env = dict(os.environ, KITTY_LISTEN_ON=listen)
    env.pop('KITTY_WINDOW_ID', None)
    autosave_proc = subprocess.Popen(
        [script, '--auto'], env=env, stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    return True


def mark_dirty() -> None:
    global save_dirty
    save_dirty = True


def autosave_tick(boss: Any, now: float | None = None) -> None:
    """Starts an autosave when one is due: the session is marked changed and the
    last was AUTOSAVE_MIN_GAP ago, or the last was AUTOSAVE_FULL_SECONDS ago.
    Never while kitty is quitting."""
    global save_dirty, last_save_at
    if quitting:
        return
    now = time.time() if now is None else now
    since = now - last_save_at
    if not ((save_dirty and since >= AUTOSAVE_MIN_GAP) or since >= AUTOSAVE_FULL_SECONDS):
        return
    if autosave(boss):
        save_dirty = False
        last_save_at = now


def retire_older_copies() -> None:
    """kitty caches a watcher by path and never unloads one, so a changed copy
    of this file only gets loaded under a new name, alongside the old one —
    whose timer would go on publishing states by its old rules, and sending
    its own notifications. Its poll becomes a no-op, and the focus events of
    the windows it is attached to are served by this copy."""
    from kitty.launch import watcher_modules
    for module in list(watcher_modules.values()):
        older = getattr(module.get('poll'), '__globals__', None)
        if older is None or older is globals() or 'published' not in older:
            continue
        older['poll'] = lambda boss: None
        older['autosave'] = lambda boss: True
        older['refresh'] = refresh


def autosave_safely(boss: Any) -> None:
    try:
        autosave_tick(boss)
    except Exception:
        pass


def start_timer() -> None:
    global timer_started
    if timer_started:
        return
    retire_older_copies()
    from kitty.fast_data_types import add_timer, get_boss
    add_timer(lambda *a: poll(get_boss()), POLL_SECONDS, True)
    add_timer(lambda *a: autosave_safely(get_boss()), AUTOSAVE_CHECK_SECONDS, True)
    timer_started = True


def on_load(*args: Any) -> None:
    start_timer()


def on_title_change(boss: Any, window: Any, data: dict[str, Any]) -> None:
    # Claude Code retitles the window as the session gets a title or a new name;
    # a burst of them is left to the first, and the next poll
    now = time.monotonic()
    if now - refreshed_at.get(window.id, -TITLE_REFRESH_GAP) < TITLE_REFRESH_GAP:
        return
    refreshed_at[window.id] = now
    try:
        refresh(boss, window, is_looked_at(boss, window))
    except Exception:
        pass


def on_program_status_change(boss: Any, window: Any, data: dict[str, Any]) -> None:
    # straight away, so a ! or ✓ shows as it happens rather than at the next poll
    try:
        refresh(boss, window, is_looked_at(boss, window))
        start_timer()
    except Exception:
        pass


FOCUS_LOG = os.path.expanduser('~/.cache/project-tools/kitty-focus.log')
FOCUS_LOG_MAX = 200 * 1024


def log_line(line: str) -> None:
    """Append a timestamped line to FOCUS_LOG (kept to FOCUS_LOG_MAX)."""
    try:
        os.makedirs(os.path.dirname(FOCUS_LOG), exist_ok=True)
        if os.path.exists(FOCUS_LOG) and os.path.getsize(FOCUS_LOG) > FOCUS_LOG_MAX:
            os.replace(FOCUS_LOG, FOCUS_LOG + '.1')
        with open(FOCUS_LOG, 'a') as f:
            f.write(f"{time.strftime('%F %T')} {line}\n")
    except Exception:
        pass


def log_focus(window: Any, focused: bool) -> None:
    """Append a line to FOCUS_LOG for every focus change, to line up with the
    OS-window focus shader after a wake (a focused window left showing the
    unfocused vignette). zsh/bin/kitty-resync logs its reloads there too."""
    try:
        os.makedirs(os.path.dirname(FOCUS_LOG), exist_ok=True)
        if os.path.exists(FOCUS_LOG) and os.path.getsize(FOCUS_LOG) > FOCUS_LOG_MAX:
            os.replace(FOCUS_LOG, FOCUS_LOG + '.1')
        with open(FOCUS_LOG, 'a') as f:
            f.write(f"{time.strftime('%F %T')} focus: window {window.id} "
                    f"os_window {window.os_window_id} {'in' if focused else 'out'}\n")
    except Exception:
        pass


def on_focus_change(boss: Any, window: Any, data: dict[str, Any]) -> None:
    log_focus(window, bool(data.get('focused')))
    window.set_user_var('seen_at', str(int(time.time())))
    # straight away, so a ✓ clears as you arrive rather than at the next poll
    try:
        refresh(boss, window, bool(data.get('focused')))
        start_timer()
    except Exception:
        pass


def on_close(boss: Any, window: Any, data: dict[str, Any]) -> None:
    global quitting
    if data.get('reason') == 'quit':
        quitting = True
    else:
        mark_dirty()


def on_cwd_change(boss: Any, window: Any, data: dict[str, Any]) -> None:
    mark_dirty()


def on_cmd_startstop(boss: Any, window: Any, data: dict[str, Any]) -> None:
    mark_dirty()


def on_resize(boss: Any, window: Any, data: dict[str, Any]) -> None:
    # the first call, for a new window, has an all-zero old geometry
    try:
        if not data['old_geometry'].xnum:
            mark_dirty()
    except Exception:
        pass
