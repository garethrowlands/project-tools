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
`seen_at`. A window with no such record — an older Claude Code, or one whose
idle record kitty dropped at a prompt — falls back to Claude Code's
~/.claude*/sessions/<pid>.json, by the same rules as `agent_state` in
python/tidy-windows-advise/advise — keep the two in step. The window picker,
its project preview and next-agent read the state this publishes. That file is
undocumented internal state, so anything missing or malformed means "no
state", never an error.
"""

import json
import os
import shutil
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
# transcript path -> (bytes read so far, last ai-title in them): a transcript
# only grows, so each poll reads what was appended since the last
title_cache: dict[str, tuple[int, str]] = {}
# window id -> (at a prompt, last command) last seen for it, for redrawing the
# tab bar's program line when it changes
program_seen: dict[int, tuple[bool, str]] = {}
# window id -> the last-prompt hint last published for it
published_hint: dict[int, str] = {}
# transcript path -> (size when read, last prompt in it)
prompt_cache: dict[str, tuple[int, str]] = {}
# how much of a transcript's end is read to find its last prompt, doubling
# until found, up to the cap
PROMPT_TAIL = 64 * 1024
PROMPT_TAIL_MAX = 4 * 1024 * 1024
HINT_LENGTH = 100
# a prompt shorter than this ("yes") doesn't say which session it is
HINT_MIN_LENGTH = 12
timer_started = False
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


def config_dirs() -> list[str]:
    """~/.claude and every ~/.claude-* directory: `claude agents --json` lists
    one config dir's sessions, so a `claude` started with CLAUDE_CONFIG_DIR set
    (a separate work profile) is only listed by a run with that set."""
    home = os.path.expanduser('~')
    default = os.path.join(home, '.claude')
    others = sorted(p for p in glob(os.path.join(glob_escape(home), '.claude-*')) if os.path.isdir(p))
    return ([default] if os.path.isdir(default) else []) + others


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
    import tempfile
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
    exited (waiting for them if `wait`); False if they are still running."""
    global agents
    if not wait and any(proc.poll() is None for _, proc, _ in agents_batch):
        return False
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


def refresh_agents(wait: bool = False) -> None:
    """Keeps `agents` up to date without kitty waiting on `claude`: a call starts
    a run of `claude agents --json` for each config dir, and a later call, once
    they have all exited, takes their listings as the new snapshot. With `wait`,
    any run under way is finished and a fresh one is run to the end."""
    if agents_batch and not finish_agents_batch(wait):
        return
    if wait or not agents_batch:
        start_agents_batch()
        if wait:
            finish_agents_batch(True)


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


def session_file(pid: int) -> str:
    """The session file of a claude process, searching every config dir (a
    process started with CLAUDE_CONFIG_DIR set uses that dir, not ~/.claude).
    Should two dirs have one for this pid, the newest is the live process's."""
    paths = glob(os.path.expanduser(f'~/.claude*/sessions/{pid}.json'))
    return max(paths, key=os.path.getmtime) if paths else ''


def read_session(path: str) -> dict[str, Any]:
    try:
        with open(path) as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def last_ai_title(transcript: str) -> str:
    """The last `{"type":"ai-title","aiTitle":...}` line of a transcript. The
    title is regenerated as the conversation goes on, so it is the last that
    counts; only the lines added since the previous call are parsed."""
    try:
        size = os.path.getsize(transcript)
        offset, title = title_cache.get(transcript, (0, ''))
        if size < offset:
            offset, title = 0, ''
        if size == offset:
            return title
        with open(transcript, 'rb') as f:
            f.seek(offset)
            data = f.read(size - offset)
        # a line still being written has no newline yet: leave it for next time
        complete = data[:data.rfind(b'\n') + 1]
        for line in complete.splitlines():
            if b'"ai-title"' not in line:
                continue
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if entry.get('type') == 'ai-title' and isinstance(entry.get('aiTitle'), str) and entry['aiTitle']:
                title = entry['aiTitle']
        title_cache[transcript] = (offset + len(complete), title)
        return title
    except Exception:
        return ''


def prompt_in(data: bytes, whole: bool) -> tuple[str, str]:
    """The last prompts in the end of a transcript, from its
    `{"type":"last-prompt","lastPrompt":...}` lines: (the last that is long
    enough to say which session it is, the last of any length), each '' if
    there is none. Commands (`/clear`, a `<command-name>` entry) are not prompts.
    A prompt is collapsed to one line. The first line of a partial read may be
    cut short, so it is left out."""
    lines = data.split(b'\n')
    if not whole:
        lines = lines[1:]
    last = ''
    for line in reversed(lines):
        if b'"last-prompt"' not in line:
            continue
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        prompt = entry.get('lastPrompt') if entry.get('type') == 'last-prompt' else None
        if not isinstance(prompt, str):
            continue
        prompt = ' '.join(prompt.split())[:HINT_LENGTH]
        if not prompt or prompt[0] in '/<':
            continue
        last = last or prompt
        if len(prompt) >= HINT_MIN_LENGTH:
            return prompt, last
    return '', last


def last_prompt(transcript: str) -> str:
    """What you last asked in a session: it says which session is which until
    it has a title. A reply like "yes" doesn't, so it is the last prompt of
    HINT_MIN_LENGTH characters or more, or failing that the last of any length.
    Read from the end of the transcript, which is only looked at again when it
    has grown."""
    try:
        size = os.path.getsize(transcript)
        cached = prompt_cache.get(transcript)
        if cached and cached[0] == size:
            return cached[1]
        tail, found, last = PROMPT_TAIL, '', ''
        with open(transcript, 'rb') as f:
            while True:
                start = max(0, size - tail)
                f.seek(start)
                found, last = prompt_in(f.read(size - start), start == 0)
                if found or start == 0 or tail >= PROMPT_TAIL_MAX:
                    break
                tail *= 2
        prompt = found or last
        prompt_cache[transcript] = (size, prompt)
        return prompt
    except Exception:
        return ''


def session_title(path: str, seen: tuple[str, ...] = ()) -> str:
    """The title of the Claude session whose sessions/<pid>.json is `path`, by
    the same rules as `_claude_session_title` in zsh/functions/claude-session.zsh
    and `claude_session_name` in python/tidy-windows-advise/advise - keep the
    three in step, except that this one has no "name" slug to fall back on (a
    tab bar line of `context-37` says nothing) and puts a name you gave the
    session (`nameSource` "user") first: that, else its own ai-title, else
    (parked on a background job) the job's title by the same rule, else ''.
    Undocumented internal state, so anything missing means ''."""
    data = read_session(path)
    # a name you gave it yourself (/rename) beats any generated title; one Claude
    # Code derived at startup (`nameSource` "derived") is only a slug
    name = data.get('name')
    if data.get('nameSource') == 'user' and isinstance(name, str) and name:
        return name
    config_dir = os.path.dirname(os.path.dirname(path))
    session_id = data.get('sessionId')
    if isinstance(session_id, str) and session_id:
        found = glob(os.path.join(glob_escape(config_dir), 'projects', '*', f'{glob_escape(session_id)}.jsonl'))
        title = last_ai_title(found[0]) if found else ''
        if title:
            return title
    job_id = data.get('parkedJobId')
    if isinstance(job_id, str) and job_id and path not in seen:
        for other in glob(os.path.join(glob_escape(config_dir), 'sessions', '*.json')):
            if other != path and read_session(other).get('jobId') == job_id:
                title = session_title(other, seen + (path,))
                if title:
                    return title
                break
    return ''


def window_title(window: Any) -> str:
    pid = claude_pid(window)
    path = session_file(pid) if pid else ''
    return session_title(path) if path else ''


def window_hint(window: Any) -> str:
    """The last prompt of the window's session, for telling it apart before it
    has a title."""
    pid = claude_pid(window)
    path = session_file(pid) if pid else ''
    session_id = read_session(path).get('sessionId') if path else None
    if not (isinstance(session_id, str) and session_id):
        return ''
    config_dir = os.path.dirname(os.path.dirname(path))
    found = glob(os.path.join(glob_escape(config_dir), 'projects', '*', f'{glob_escape(session_id)}.jsonl'))
    return last_prompt(found[0]) if found else ''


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


def claude_pid(window: Any) -> int:
    """The pid of the window's frontmost foreground process if that is `claude`
    right now, else 0. Session files outlive their process and pids get
    reused, so a state is only ever read for a live claude."""
    try:
        process = window.child.foreground_processes[-1]
        name = os.path.basename((process['cmdline'] or [''])[0].lstrip('-'))
        return int(process['pid']) if name == 'claude' else 0
    except Exception:
        return 0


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


def session_status(window: Any) -> str:
    """The status `claude agents --json` gives a `claude` anywhere among the
    window's foreground processes (not only the frontmost: a background job
    such as `glab` or a dev server can be listed after it), '' if it lists
    none of them."""
    try:
        for process in window.child.foreground_processes:
            if os.path.basename((process['cmdline'] or [''])[0].lstrip('-')) != 'claude':
                continue
            agent = agents.get(int(process['pid']))
            if agent:
                return agent['status']
    except Exception:
        pass
    return ''


def window_state(window: Any, looked_at: bool) -> str:
    state = status_state(status_records(window))
    if state == 'working' and session_status(window) in ('idle', 'shell'):
        # the records are working, but the conversation's own turn is over: what
        # runs is background work (a dev server, a monitor, a task), which
        # doesn't need you and isn't the agent being busy
        return 'background'
    if state:
        return state
    pid = claude_pid(window)
    agent = agents.get(pid) if pid else None
    if not agent:
        return ''
    # whole seconds, like seen_at: a change in the second you looked counts as seen
    since = status_since(pid, agent['status'], float(int(time.time())))
    return agent_state(agent['status'], since, str(window.user_vars.get('seen_at', '')), looked_at)


def is_looked_at(boss: Any, window: Any) -> bool:
    from kitty.fast_data_types import current_focused_os_window_id
    return boss.active_window is window and window.os_window_id == current_focused_os_window_id()


def notify(boss: Any, window: Any, state: str) -> None:
    tab = window.tabref()
    where = [tab.effective_title if tab else '', os.path.basename(window.cwd_of_child or '')]
    manager = boss.notification_manager
    cmd = manager.create_notification_cmd()
    cmd.title = NOTIFY[state]
    cmd.body = ' › '.join(x for x in where if x)
    window_id = window.id
    cmd.on_activation = lambda *a: boss.set_active_window(window_id, switch_os_window_if_needed=True)
    manager.notify_with_command(cmd, window_id)


def refresh(boss: Any, window: Any, looked_at: bool) -> None:
    """Publishes the window's agent state, the title of its session and, while
    it has none, what you last asked in it, if any of them has changed."""
    state = window_state(window, looked_at)
    title = window_title(window) if state else ''
    hint = window_hint(window) if state and not title else ''
    state_changed = state != published.get(window.id, '')
    # None for a window not seen before, so its title is checked even if it is '':
    # a var left by an older copy of this watcher may still be there
    title_changed = title != published_title.get(window.id)
    hint_changed = hint != published_hint.get(window.id)
    if not (state_changed or title_changed or hint_changed):
        return
    redraw = state_changed
    if state_changed:
        published[window.id] = state
        window.set_user_var('agent_state', state or None)
        # when it changed: next-agent goes to the most recent first
        window.set_user_var('agent_state_at', str(int(time.time())) if state else None)
    for value, cache, changed, var in ((title, published_title, title_changed, 'agent_title'),
                                       (hint, published_hint, hint_changed, 'agent_hint')):
        if changed:
            cache[window.id] = value
            if value != (window.user_vars.get(var) or ''):
                window.set_user_var(var, value or None)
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


def poll(boss: Any) -> None:
    refresh_agents()
    windows = list(boss.all_windows)
    for window in windows:
        try:
            refresh(boss, window, is_looked_at(boss, window))
            refresh_program(boss, window)
        except Exception:
            pass
    live = {window.id for window in windows}
    for window_id in [i for i in program_seen if i not in live]:
        del program_seen[window_id]
    for window_id in [i for i in published if i not in live]:
        del published[window_id]
    for window_id in [i for i in published_title if i not in live]:
        del published_title[window_id]
    for window_id in [i for i in published_hint if i not in live]:
        del published_hint[window_id]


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


def on_program_status_change(boss: Any, window: Any, data: dict[str, Any]) -> None:
    # straight away, so a ! or ✓ shows as it happens rather than at the next poll
    try:
        refresh(boss, window, is_looked_at(boss, window))
        start_timer()
    except Exception:
        pass


FOCUS_LOG = os.path.expanduser('~/.cache/project-tools/kitty-focus.log')
FOCUS_LOG_MAX = 200 * 1024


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
