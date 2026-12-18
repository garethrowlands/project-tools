import os
import subprocess

import pytest

import window_list as wl

PLAIN = wl.ANSI


def window(id, proc='zsh', cwd='/p/proj', state=None, title=None, remote=None, bell=False, is_self=False, active=False, win_title='t'):
    user_vars = {k: v for k, v in (('agent_state', state), ('agent_title', title), ('remote_claude', remote)) if v}
    return {'id': id, 'title': win_title, 'is_self': is_self, 'is_active': active, 'needs_attention': bell, 'user_vars': user_vars,
            'foreground_processes': [{'pid': 100 + id, 'cwd': cwd, 'cmdline': [f'/usr/local/bin/{proc}']}]}


def ls(*tabs):
    # each tab is (id, title, [windows])
    return [{'tabs': [{'id': i, 'title': t, 'title_overridden': True, 'windows': ws} for i, t, ws in tabs]}]


def plain(lines):
    return [PLAIN.sub('', line) for line in lines]


def build(kitty_ls, tmp_path, closed='', order=''):
    c, o = tmp_path / 'closed', tmp_path / 'order'
    c.write_text(closed)
    o.write_text(order)
    return wl.with_headers(wl.ordered(wl.live_lines(wl.live_rows(kitty_ls)), str(c), str(o)))


def test_markers():
    assert [PLAIN.sub('', wl.marker(s)) for s in ('blocked', 'error', 'working', 'done')] == ['!', '✗', '…', '✓']
    assert wl.marker('idle') == wl.marker('background') == wl.marker('') == ' '


def test_display_width():
    assert wl.display_width('abc') == 3
    assert wl.display_width('🔔') == 2
    assert wl.display_width('e\u0301') == 1


def test_process_name():
    assert wl.process_name(window(1, 'claude')) == 'claude'
    w = window(1)
    w['foreground_processes'][-1]['cmdline'] = ['-zsh']
    assert wl.process_name(w) == 'zsh'
    # attached to a remote Claude: kitten runs here, the window is claude
    assert wl.process_name(window(2, 'kitten', remote='demi')) == 'claude'
    assert wl.process_name({'id': 3}) == ''


def test_name_and_marker_only_for_claude():
    assert wl.name_and_marker('claude', 'blocked', 'Fix tabs') == (wl.marker('blocked'), 'Fix tabs')
    assert wl.name_and_marker('claude', 'idle', '') == (' ', 'claude')
    # state and title are claude's: a shell keeps its own name
    assert wl.name_and_marker('zsh', 'blocked', 'Fix tabs') == (' ', 'zsh')


def test_label_pads_name_so_projects_line_up_and_marks_bell():
    a = PLAIN.sub('', wl.label(' ', 'zsh', '/p/proj', 6))
    b = PLAIN.sub('', wl.label(' ', 'claude', '/p/proj', 6, True))
    assert a == '  zsh     proj'
    assert b == '  claude  proj  🔔'
    assert PLAIN.sub('', wl.label(' ', 'x', '')) == '  x'


def test_long_names_do_not_widen_the_column(tmp_path):
    long = 'x' * 60
    out = plain(build(ls((1, 'proj', [window(1, 'claude', title=long), window(2, 'zsh')])), tmp_path))
    assert out[2] == '2\t    zsh  proj'
    assert out[1].startswith('1\t    ' + long + '  proj')


def test_one_header_per_tab_and_rule_reaches_widest_row(tmp_path):
    out = plain(build(ls((1, 'a', [window(1)]), (2, 'bb', [window(2), window(3)])), tmp_path))
    assert [line.split('\t')[0] for line in out] == ['tab:1', '1', 'tab:2', '2', '3']
    widest = max(wl.display_width(line.split('\t', 1)[1]) for line in out[1:] if not line.startswith('tab:'))
    assert wl.display_width(out[0].split('\t')[1]) == widest


def test_self_window_is_left_out(tmp_path):
    out = build(ls((1, 'a', [window(1), window(9, is_self=True)])), tmp_path)
    assert [line.split('\t')[0] for line in out] == ['tab:1', '1']


def test_tab_named_after_active_window_when_not_overridden(tmp_path):
    repo = tmp_path / 'myrepo'
    (repo / '.git').mkdir(parents=True)
    k = ls((1, 'conversation title', [window(1, cwd=str(repo / 'sub'), active=True)]))
    k[0]['tabs'][0]['title_overridden'] = False
    (repo / 'sub').mkdir()
    out = plain(build(k, tmp_path))
    assert out[0].startswith('tab:1\tmyrepo ')


def test_tab_title_that_is_a_path_keeps_its_last_component(tmp_path):
    out = plain(build(ls((1, '/a/b/proj', [window(1)])), tmp_path))
    assert out[0].startswith('tab:1\tproj ')


def test_project_tab_name_plain_repo_linked_worktree_and_non_repo(tmp_path):
    repo = tmp_path / 'main-repo'
    (repo / '.git' / 'worktrees' / 'wt').mkdir(parents=True)
    (repo / '.git' / 'worktrees' / 'wt' / 'commondir').write_text('../..\n')
    (repo / 'deep' / 'er').mkdir(parents=True)
    linked = tmp_path / 'elsewhere' / 'wt'
    linked.mkdir(parents=True)
    (linked / '.git').write_text(f'gitdir: {repo}/.git/worktrees/wt\n')
    plain_dir = tmp_path / 'notes'
    plain_dir.mkdir()
    assert wl.project_tab_name(str(repo)) == 'main-repo'
    assert wl.project_tab_name(str(repo / 'deep' / 'er')) == 'main-repo'
    assert wl.project_tab_name(str(linked)) == 'main-repo'
    assert wl.project_tab_name(str(plain_dir)) == 'notes'
    assert wl.project_tab_name('/no/such/dir') == 'dir'


def test_saved_order_keeps_places_and_closed_row_stays_dimmed(tmp_path):
    k = ls((1, 'a', [window(1), window(3)]))
    closed = '2\t  zsh  proj\t1\ta\n'
    out = plain(build(k, tmp_path, closed=closed, order='1\n2\n3\n'))
    assert [line.split('\t')[0] for line in out] == ['tab:1', '1', 'closed:2', '3']
    assert '[closed]' in out[2]


def test_new_windows_follow_a_saved_order(tmp_path):
    k = ls((1, 'a', [window(5), window(1)]))
    out = build(k, tmp_path, order='1\n')
    assert [line.split('\t')[0] for line in out] == ['tab:1', '1', '5']


def test_first_load_shows_closed_entries_not_live_at_the_end(tmp_path):
    k = ls((1, 'a', [window(1)]))
    out = plain(build(k, tmp_path, closed='7\tzsh  gone\t2\tb\n'))
    assert [line.split('\t')[0] for line in out] == ['tab:1', '1', 'tab:2', 'closed:7']


def test_nothing_listed_when_kitty_fails(monkeypatch):
    def boom(*a, **k):
        raise subprocess.CalledProcessError(1, 'kitty')
    monkeypatch.setattr(wl.subprocess, 'run', boom)
    assert wl.kitty_ls() == []


class FakeKitty:
    def __init__(self, listing):
        self.listing, self.calls = listing, []

    def run(self, cmd, **kw):
        self.calls.append(cmd)
        if cmd[:3] == ['kitty', '@', 'ls']:
            import json
            return subprocess.CompletedProcess(cmd, 0, stdout=json.dumps(self.listing).encode())
        return subprocess.CompletedProcess(cmd, 0)


def test_close_records_the_row_with_its_tab_and_closes_the_window(tmp_path, monkeypatch):
    fake = FakeKitty(ls((1, 'proj', [window(4, 'claude', state='blocked', title='Secret title', cwd='/p/shop')])))
    monkeypatch.setattr(wl.subprocess, 'run', fake.run)
    closed = tmp_path / 'closed'
    closed.write_text('')
    wl.close(str(closed), '4')
    line = closed.read_text().rstrip('\n').split('\t')
    # the row names the process, never the session, and has no state marker
    assert PLAIN.sub('', line[1]) == '  claude  shop'
    assert line[0] == '4' and line[2] == '1' and line[3] == 'proj' and 'Secret' not in line[1]
    assert ['kitty', '@', 'close-window', '--match', 'id:4'] in fake.calls


def test_close_ignores_headers_and_does_not_record_twice(tmp_path, monkeypatch):
    fake = FakeKitty(ls((1, 'proj', [window(4)])))
    monkeypatch.setattr(wl.subprocess, 'run', fake.run)
    closed = tmp_path / 'closed'
    closed.write_text('')
    wl.close(str(closed), 'tab:1')
    assert fake.calls == [] and closed.read_text() == ''
    wl.close(str(closed), '4')
    wl.close(str(closed), 'closed:4')
    assert closed.read_text().count('\n') == 1


def test_activity_symbol_for_a_window_without_an_agent_state(tmp_path):
    shell = window(1)
    shell['has_activity_since_last_focus'] = True
    quiet = window(2)
    quiet['has_activity_since_last_focus'] = False
    agent = window(3, 'claude', state='idle')
    agent['has_activity_since_last_focus'] = True  # Claude repaints on blur: an agent's marker is its state's
    working = window(4, 'claude', state='working', title='Fix tabs')
    working['has_activity_since_last_focus'] = True
    out = build(ls((1, 'proj', [shell, quiet, agent, working])), tmp_path)
    rows = {line.split('\t')[0]: line.split('\t', 1)[1] for line in out if not line.startswith('tab:')}
    assert wl.ACTIVITY_MARK in rows['1']
    assert wl.ACTIVITY_MARK not in rows['2']
    assert wl.ACTIVITY_MARK not in rows['3']
    assert PLAIN.sub('', rows['1']).startswith('  > zsh')
    assert PLAIN.sub('', rows['4']).startswith('  … Fix tabs')
