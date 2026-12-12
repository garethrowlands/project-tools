"""Tests for the tidy-windows-advise `advise` script."""

import json
import subprocess
import sys
from importlib.machinery import SourceFileLoader
import importlib.util
from pathlib import Path

SCRIPT = Path(__file__).parent.parent / "advise"


def load_module():
    loader = SourceFileLoader("advise", str(SCRIPT))
    spec = importlib.util.spec_from_loader("advise", loader)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def run_script(args: list[str], input: str = "") -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, str(SCRIPT)] + args,
        input=input,
        capture_output=True,
        text=True,
    )


def make_kitty_ls(windows_by_tab: dict[int, list[dict]], tab_titles: dict[int, str] | None = None) -> list:
    tab_titles = tab_titles or {}
    tabs = []
    for tab_id, windows in windows_by_tab.items():
        tabs.append(
            {
                "id": tab_id,
                "title": tab_titles.get(tab_id, f"tab{tab_id}"),
                "windows": windows,
            }
        )
    return [{"tabs": tabs}]


def make_window(id, cwd, cmdline=None, is_focused=False, is_self=False, last_focused_at=0.0, title="win", pid=None):
    return {
        "id": id,
        "title": title,
        "is_focused": is_focused,
        "is_self": is_self,
        "last_focused_at": last_focused_at,
        "foreground_processes": [{"cwd": cwd, "cmdline": cmdline or ["-zsh"], "pid": pid}],
    }


# --- build_rows ---


def test_build_rows_excludes_self():
    module = load_module()
    ls = make_kitty_ls({1: [make_window(1, "/p/a"), make_window(2, "/p/a", is_self=True)]})
    rows = module.build_rows(ls)
    assert [r["id"] for r in rows] == [1]


def test_build_rows_excludes_null_cwd():
    module = load_module()
    ls = make_kitty_ls({1: [make_window(1, None)]})
    rows = module.build_rows(ls)
    assert rows == []


def test_build_rows_maps_fields_including_tab_id():
    module = load_module()
    ls = make_kitty_ls({7: [make_window(1, "/p/a", cmdline=["nvim"], is_focused=True, last_focused_at=12.5, pid=4242)]},
                        tab_titles={7: "myproj"})
    rows = module.build_rows(ls)
    row = rows[0]
    assert row["id"] == 1
    assert row["tab_id"] == 7
    assert row["tab_title"] == "myproj"
    assert row["cwd"] == "/p/a"
    assert row["cmdline"] == ["nvim"]
    assert row["is_focused"] is True
    assert row["last_focused_at"] == 12.5
    assert row["pid"] == 4242
    assert row["proc"] == "nvim"
    assert row["seen_at"] is None


def test_build_rows_reads_seen_at_user_var():
    module = load_module()
    window = {**make_window(1, "/p/a"), "user_vars": {"seen_at": "1700000000"}}
    assert module.build_rows(make_kitty_ls({7: [window]}))[0]["seen_at"] == "1700000000"


def test_running_commands_empty_at_a_shell_prompt():
    module = load_module()
    assert module.running_commands([{"cmdline": ["-zsh"]}]) == []
    assert module.running_commands([{}]) == []


def test_running_commands_lists_non_shell_processes_once():
    module = load_module()
    fg = [{"cmdline": ["/x/esbuild", "--service", "--ping"]}, {"cmdline": ["node", "likec4", "dev"]},
          {"cmdline": ["node", "worker"]}]
    assert module.running_commands(fg) == ["esbuild", "node"]


def test_running_commands_empty_for_a_forgotten_picker():
    module = load_module()
    fg = [{"cmdline": ["fzf", "--ansi"]}, {"cmdline": ["zsh", "/x/bin/window"]}, {"cmdline": ["zsh", "/x/bin/window"]}]
    assert module.running_commands(fg) == []


def test_running_commands_empty_for_a_claude_window():
    module = load_module()
    fg = [{"cmdline": ["glab", "mcp", "serve"]}, {"cmdline": ["caffeinate", "-i"]}, {"cmdline": ["claude"]}]
    assert module.running_commands(fg) == []


def test_build_rows_lists_every_foreground_process():
    module = load_module()
    window = make_window(1, "/p/a")
    window["foreground_processes"] = [{"cwd": "/p/a", "cmdline": ["esbuild", "--service"]},
                                      {"cwd": "/p/a", "cmdline": ["node", "likec4", "dev"]}]
    row = module.build_rows(make_kitty_ls({7: [window]}))[0]
    assert row["processes"] == ["esbuild --service", "node likec4 dev"]
    assert row["running"] == ["esbuild", "node"]


def test_build_rows_marks_overlays_from_tab_groups():
    module = load_module()
    ls = make_kitty_ls({7: [make_window(1, "/p/a"), make_window(2, "/p/a"), make_window(3, "/p/b")]})
    ls[0]["tabs"][0]["groups"] = [{"id": 10, "windows": [2, 1]}, {"id": 11, "windows": [3]}]  # kitty lists the overlay first
    assert [r["is_overlay"] for r in module.build_rows(ls)] == [False, True, False]


def test_build_rows_no_overlays_without_groups():
    module = load_module()
    assert module.build_rows(make_kitty_ls({7: [make_window(1, "/p/a")]}))[0]["is_overlay"] is False


# --- claude state, from the watcher's agent_state var ---


def test_claude_state_of_maps_watcher_states():
    module = load_module()
    assert [module.claude_state_of(s) for s in ("blocked", "working", "done", "idle", "error", "background", None, "new")] == \
        ["blocked", "working", "done", "idle", "blocked", "idle", "idle", "idle"]


def test_nothing_reads_claude_code_internal_files():
    text = SCRIPT.read_text()
    for internal in ("sessions/", ".jsonl", "ai-title", "parkedJobId", "statusUpdatedAt", "nameSource"):
        assert internal not in text, internal


# --- kitty_now / idle_seconds / idle_label ---


def test_kitty_now_is_newest_last_focused_at_including_self():
    module = load_module()
    ls = make_kitty_ls({1: [make_window(1, "/p/a", last_focused_at=100.0)],
                        2: [make_window(2, "/p/b", last_focused_at=250.5, is_self=True)]})
    assert module.kitty_now(ls) == 250.5


def test_kitty_now_none_without_any_stamp():
    module = load_module()
    window = make_window(1, "/p/a")
    del window["last_focused_at"]
    assert module.kitty_now(make_kitty_ls({1: [window]})) is None


def test_idle_seconds_prefers_seen_at():
    module = load_module()
    assert module.idle_seconds(100.0, "1000", 400.0, 1600.0) == 600


def test_idle_seconds_falls_back_to_kitty_clock():
    module = load_module()
    assert module.idle_seconds(100.0, None, 400.0, 1600.0) == 300.0
    assert module.idle_seconds(100.0, "not-a-number", 400.0, 1600.0) == 300.0


def test_idle_seconds_unknown_without_either():
    module = load_module()
    assert module.idle_seconds(None, None, 400.0, 1600.0) is None
    assert module.idle_seconds(100.0, None, None, 1600.0) is None


def test_idle_seconds_never_negative():
    module = load_module()
    assert module.idle_seconds(500.0, None, 400.0, 1600.0) == 0
    assert module.idle_seconds(None, "2000", None, 1600.0) == 0


def test_idle_label_unknown_falls_back_to_idle():
    module = load_module()
    assert module.idle_label(None, False) == "idle"


def test_idle_label_focused():
    module = load_module()
    assert module.idle_label(10000.0, True) == "active in tab"


def test_idle_label_minutes():
    module = load_module()
    assert module.idle_label(300.0, False) == "5m idle"
    assert module.idle_label(5.0, False) == "1m idle"


def test_idle_label_hours():
    module = load_module()
    assert module.idle_label(3 * 3600.0, False) == "3h idle"


def test_idle_label_days():
    module = load_module()
    assert module.idle_label(2 * 86400.0, False) == "2d idle"


# --- git_summary ---


def run_git(cwd, *args):
    subprocess.run(["git", "-C", str(cwd), *args], check=True, capture_output=True)


def init_repo(tmp_path) -> Path:
    repo = tmp_path / "repo"
    repo.mkdir()
    run_git(repo, "init", "-q", "-b", "main")
    run_git(repo, "config", "user.email", "test@example.com")
    run_git(repo, "config", "user.name", "Test")
    (repo / "file.txt").write_text("hello\n")
    run_git(repo, "add", ".")
    run_git(repo, "commit", "-q", "-m", "initial")
    return repo


def test_git_summary_clean_repo(tmp_path):
    module = load_module()
    repo = init_repo(tmp_path)
    summary = module.git_summary(str(repo))
    assert summary["root"] == str(repo.resolve())
    assert summary["branch"] == "main"
    assert summary["dirty"] is False
    assert "no commits" not in summary["last_commit_relative"]


def test_git_summary_dirty_repo(tmp_path):
    module = load_module()
    repo = init_repo(tmp_path)
    (repo / "file.txt").write_text("changed\n")
    summary = module.git_summary(str(repo))
    assert summary["dirty"] is True


def test_git_summary_subdirectory_reports_repo_root(tmp_path):
    module = load_module()
    repo = init_repo(tmp_path)
    subdir = repo / "sub"
    subdir.mkdir()
    summary = module.git_summary(str(subdir))
    assert summary["root"] == str(repo.resolve())


def test_git_summary_worktree_belongs_to_the_main_repo(tmp_path):
    module = load_module()
    repo = init_repo(tmp_path)
    worktree = tmp_path / "repo-feature"
    run_git(repo, "worktree", "add", "-q", str(worktree), "-b", "feature")
    summary = module.git_summary(str(worktree))
    assert summary["root"] == str(worktree.resolve())
    assert summary["branch"] == "feature"
    assert summary["project_root"] == str(repo.resolve())
    assert module.git_summary(str(repo))["project_root"] == str(repo.resolve())


def test_git_summary_non_git_dir_returns_none(tmp_path):
    module = load_module()
    plain = tmp_path / "plain"
    plain.mkdir()
    assert module.git_summary(str(plain)) is None


# --- build_windows_payload ---


def test_build_windows_payload_merges_and_dedupes_git(tmp_path):
    module = load_module()
    rows = [
        {"id": 1, "tab_id": 1, "cwd": "/p/a", "is_focused": False, "last_focused_at": 0.0},
        {"id": 2, "tab_id": 1, "cwd": "/p/a", "is_focused": True, "last_focused_at": 0.0},
    ]
    git_cache = {"/p/a": {"root": "/p/a", "branch": "main"}}
    windows = module.build_windows_payload(rows, git_cache, kitty_now_s=0.0, now_epoch_s=0.0)
    assert windows[0]["git"] is windows[1]["git"]
    assert windows[1]["idle_label"] == "active in tab"


def test_build_rows_reads_agent_title_user_var():
    module = load_module()
    window = {**make_window(1, "/p/a"), "user_vars": {"agent_title": "fluent modules review"}}
    assert module.build_rows(make_kitty_ls({7: [window]}))[0]["agent_title"] == "fluent modules review"
    assert module.build_rows(make_kitty_ls({7: [make_window(1, "/p/a")]}))[0]["agent_title"] is None


def test_build_rows_reads_agent_state_tab_title_overridden_and_is_active():
    module = load_module()
    window = {**make_window(1, "/p/a"), "user_vars": {"agent_state": "done"}, "is_active": True}
    ls = make_kitty_ls({7: [window]})
    ls[0]["tabs"][0]["title_overridden"] = False
    row = module.build_rows(ls)[0]
    assert (row["agent_state"], row["tab_title_overridden"], row["is_active"]) == ("done", False, True)
    # a kitty that doesn't say: the title is taken to be the tab's own
    assert module.build_rows(make_kitty_ls({7: [make_window(1, "/p/a")]}))[0]["tab_title_overridden"] is True
    assert "agent_hint" not in row


def test_build_rows_carries_the_tabs_active_cwd_even_when_that_is_the_overlay():
    module = load_module()
    overlay = {**make_window(9, "/p/a", is_self=True), "is_active": True}
    ls = make_kitty_ls({7: [make_window(1, "/p/foo"), make_window(2, "/p/a"), overlay]})
    rows = module.build_rows(ls)
    assert [r["tab_active_cwd"] for r in rows] == ["/p/a", "/p/a"]


def test_build_windows_payload_title_is_the_agent_title_var():
    module = load_module()
    row = {"id": 1, "tab_id": 1, "cwd": "/p/a", "is_focused": False, "last_focused_at": 0.0, "pid": 42, "proc": "claude"}
    named = module.build_windows_payload([{**row, "agent_title": "fluent modules review"}], {}, kitty_now_s=0.0, now_epoch_s=0.0)
    assert named[0]["claude_session"] == "fluent modules review"
    unnamed = module.build_windows_payload([{**row, "agent_title": None}], {}, kitty_now_s=0.0, now_epoch_s=0.0)
    assert unnamed[0]["claude_session"] is None


def test_build_windows_payload_ignores_a_stale_agent_title_on_a_non_claude_window():
    module = load_module()
    row = {"id": 1, "tab_id": 1, "cwd": "/p/a", "is_focused": False, "last_focused_at": 0.0, "pid": 42, "proc": "zsh", "agent_title": "old"}
    assert module.build_windows_payload([row], {}, kitty_now_s=0.0, now_epoch_s=0.0)[0]["claude_session"] is None


def test_build_windows_payload_claude_state_from_the_agent_state_var():
    module = load_module()
    base = {"cwd": "/p/a", "last_focused_at": 0.0, "is_focused": False}
    rows = [
        {**base, "id": 1, "proc": "claude", "agent_state": "done"},
        {**base, "id": 2, "proc": "claude", "agent_state": "background"},
        {**base, "id": 3, "proc": "claude"},
        {**base, "id": 4, "proc": "zsh", "agent_state": "done"},
    ]
    windows = module.build_windows_payload(rows, {}, kitty_now_s=0.0, now_epoch_s=0.0)
    assert [w["claude_state"] for w in windows] == ["done", "idle", "idle", None]


def test_a_claude_window_without_agent_state_is_never_closed():
    module = load_module()
    row = {"id": 1, "tab_id": 1, "cwd": "/p/a", "is_focused": False, "last_focused_at": 0.0, "proc": "claude", "processes": ["claude"], "running": []}
    windows = module.build_windows_payload([row], {}, kitty_now_s=0.0, now_epoch_s=0.0)
    recs = {"recommendations": [{"id": 1, "action": "close", "reason": "idle"}]}
    merged = module.merge_actions(windows, recs, {})
    assert merged[0]["action"] == "close"  # what the model said
    assert module.protect_active_agents(merged)[0]["action"] == "keep"


# --- project_key / project_label ---


def test_project_key_groups_a_worktree_with_its_main_repo():
    module = load_module()
    w = {"cwd": "/p/a-feature/sub", "git": {"root": "/p/a-feature", "project_root": "/p/a"}}
    assert module.project_key(w) == "/p/a"
    assert module.project_label(w) == "a"


def test_project_key_uses_git_root():
    module = load_module()
    w = {"cwd": "/p/a/sub", "git": {"root": "/p/a"}}
    assert module.project_key(w) == "/p/a"
    assert module.project_label(w) == "a"


def test_project_key_falls_back_to_cwd_without_git():
    module = load_module()
    w = {"cwd": "/p/nogit", "git": None}
    assert module.project_key(w) == "/p/nogit"
    assert module.project_label(w) == "nogit"


# --- plan_moves ---


def _w(id, tab_id, cwd, root=None, tab_title="", project_root=None, overridden=True, active=False):
    git = {"root": root or cwd}
    if project_root:
        git["project_root"] = project_root
    return {"id": id, "tab_id": tab_id, "tab_title": tab_title, "tab_title_overridden": overridden, "is_active": active,
            "cwd": cwd, "git": git}


def test_plan_moves_single_tab_project_no_move():
    module = load_module()
    windows = [_w(1, 1, "/p/a"), _w(2, 1, "/p/a")]
    assert module.plan_moves(windows) == {}


def test_plan_moves_splits_across_tabs_moves_minority():
    module = load_module()
    windows = [_w(1, 1, "/p/a"), _w(2, 1, "/p/a"), _w(3, 2, "/p/a")]
    moves = module.plan_moves(windows)
    assert moves == {3: 1}


def test_plan_moves_tie_break_lowest_tab_id():
    module = load_module()
    windows = [_w(1, 5, "/p/a"), _w(2, 2, "/p/a")]
    moves = module.plan_moves(windows)
    assert moves == {1: 2}


def test_plan_moves_no_move_when_no_shared_tab():
    module = load_module()
    windows = [_w(1, 1, "/p/a"), _w(2, 2, "/p/b")]
    assert module.plan_moves(windows) == {}


def test_plan_moves_tab_titled_for_project_is_home_even_with_fewer_windows():
    module = load_module()
    windows = [_w(1, 1, "/p/a", tab_title="a"), _w(2, 2, "/p/a"), _w(3, 2, "/p/a")]
    assert module.plan_moves(windows) == {2: 1, 3: 1}


def test_plan_moves_matches_tab_title_by_last_path_component():
    module = load_module()
    windows = [_w(1, 1, "/p/a", tab_title="github.com/me/a"), _w(2, 2, "/p/a"), _w(3, 2, "/p/a")]
    assert module.plan_moves(windows) == {2: 1, 3: 1}


def test_plan_moves_untitled_tab_is_named_for_its_active_windows_project():
    module = load_module()
    # kitty shows an untitled tab's active window's title: for a claude window, the conversation
    windows = [_w(1, 1, "/p/a", tab_title="Fix tabs", overridden=False, active=True), _w(2, 2, "/p/a"), _w(3, 2, "/p/a")]
    assert module.plan_moves(windows) == {2: 1, 3: 1}


def test_plan_moves_untitled_tab_with_the_picker_overlay_active_goes_by_its_parent():
    module = load_module()
    # the overlay (left out of the rows) is the tab's active window; it was launched
    # with --cwd=current, so the tab's active cwd is its parent's: /p/a, not the first window's
    foo, a, a2 = ({**_w(i, 1, cwd, tab_title="Fix tabs", overridden=False), "tab_active_cwd": "/p/a"}
                  for i, cwd in ((1, "/p/foo"), (2, "/p/a"), (3, "/p/a")))
    assert module.tab_label([foo, a, a2]) == "a"


def test_plan_moves_stray_window_in_other_projects_tab_goes_to_a_new_tab():
    module = load_module()
    windows = [_w(1, 1, "/p/bar", tab_title="bar"), _w(2, 1, "/p/bar"), _w(3, 1, "/p/foo")]
    assert module.plan_moves(windows) == {3: "new:foo"}


def test_plan_moves_all_of_a_projects_strays_share_one_new_tab():
    module = load_module()
    windows = [_w(1, 1, "/p/bar", tab_title="bar"), _w(2, 1, "/p/foo"), _w(3, 1, "/p/foo")]
    assert module.plan_moves(windows) == {2: "new:foo", 3: "new:foo"}


def test_plan_moves_leaves_a_mixed_untitled_tab_alone_when_nothing_owns_it():
    module = load_module()
    windows = [_w(1, 1, "/p/bar"), _w(2, 1, "/p/foo"), _w(3, 2, "/p/baz")]
    assert module.plan_moves(windows) == {}


def test_plan_moves_tab_titled_for_another_project_is_not_a_home():
    module = load_module()
    windows = [_w(1, 1, "/p/bar", tab_title="bar"), _w(2, 1, "/p/foo"), _w(3, 2, "/p/foo")]
    assert module.plan_moves(windows) == {2: 2}


def test_plan_moves_worktree_window_goes_to_main_projects_tab():
    module = load_module()
    windows = [
        _w(1, 1, "/p/a", tab_title="a"),
        _w(2, 2, "/p/a/.claude/worktrees/x", root="/p/a/.claude/worktrees/x", project_root="/p/a"),
    ]
    assert module.plan_moves(windows) == {2: 1}


def test_plan_moves_tied_tab_goes_to_the_one_project_without_a_home():
    module = load_module()
    windows = [
        _w(1, 1, "/p/a", tab_title="a"),
        _w(2, 2, "/p/a"),
        _w(3, 2, "/p/b"),
        _w(4, 3, "/p/b"),
        _w(5, 3, "/p/c"),
        _w(6, 4, "/p/c", tab_title="c"),
    ]
    assert module.plan_moves(windows) == {2: 1, 4: 2, 5: 4}


def test_plan_moves_tab_tied_between_projects_that_both_have_homes_stays_unowned():
    module = load_module()
    windows = [
        _w(1, 1, "/p/a", tab_title="a"),
        _w(2, 2, "/p/b", tab_title="b"),
        _w(3, 3, "/p/a"),
        _w(4, 3, "/p/b"),
    ]
    assert module.plan_moves(windows) == {3: 1, 4: 2}


def test_plan_moves_tab_tied_between_projects_with_no_homes_is_left_alone():
    module = load_module()
    windows = [_w(1, 1, "/p/a"), _w(2, 1, "/p/b")]
    assert module.plan_moves(windows) == {}


def _nogit(id, tab_id, cwd, tab_title=""):
    return {**_w(id, tab_id, cwd, tab_title=tab_title), "git": None}


def test_plan_moves_non_git_windows_group_by_directory():
    module = load_module()
    windows = [_nogit(1, 1, "/p/notes", tab_title="notes"), _nogit(2, 2, "/p/notes")]
    assert module.plan_moves(windows) == {2: 1}


def test_plan_moves_non_git_stray_goes_to_a_tab_named_for_its_directory():
    module = load_module()
    windows = [_nogit(1, 1, "/p/notes", tab_title="notes"), _nogit(2, 1, "/p/misc")]
    assert module.plan_moves(windows) == {2: "new:misc"}


# --- recommend: close / keep by rule ---

HOUR = 3600


def _shell(id, cwd="/p/a", idle_s=2 * HOUR, git="clean", **extra):
    git_info = {"clean": {"dirty": False, "ahead": 0}, "dirty": {"dirty": True, "ahead": 0},
                "ahead": {"dirty": False, "ahead": 2}, None: None}[git]
    return {"id": id, "cwd": cwd, "proc": "zsh", "running": [], "is_overlay": False, "git": git_info,
            "idle_s": idle_s, "idle_label": f"{round(idle_s / HOUR)}h idle" if idle_s is not None else "idle",
            **extra}


def _rec(windows):
    module = load_module()
    return {r["id"]: r for r in module.recommend(windows)["recommendations"]}


def test_recommend_closes_an_idle_clean_shell():
    r = _rec([_shell(1)])[1]
    assert r["action"] == "close"
    assert "2h idle" in r["reason"] and "clean tree" in r["reason"]


def test_recommend_closes_an_idle_shell_outside_a_repo():
    r = _rec([_shell(1, git=None)])[1]
    assert r["action"] == "close"
    assert "not a git repo" in r["reason"]


def test_recommend_keeps_a_recently_used_shell():
    assert _rec([_shell(1, idle_s=10 * 60)])[1]["action"] == "keep"


def test_recommend_threshold_is_one_hour():
    assert _rec([_shell(1, idle_s=HOUR - 1)])[1]["action"] == "keep"
    assert _rec([_shell(1, idle_s=HOUR)])[1]["action"] == "close"


def test_recommend_keeps_when_idle_time_is_unknown():
    assert _rec([_shell(1, idle_s=None)])[1]["action"] == "keep"


def test_recommend_keeps_a_dirty_tree():
    r = _rec([_shell(1, git="dirty")])[1]
    assert (r["action"], r["reason"]) == ("keep", "uncommitted changes")


def test_recommend_keeps_unpushed_commits():
    r = _rec([_shell(1, git="ahead")])[1]
    assert r["action"] == "keep" and "not pushed" in r["reason"]


def test_recommend_keeps_a_window_running_something():
    r = _rec([_shell(1, running=["node"])])[1]
    assert (r["action"], r["reason"]) == ("keep", "running node")


def test_recommend_keeps_a_claude_window():
    r = _rec([_shell(1, proc="claude")])[1]
    assert (r["action"], r["reason"]) == ("keep", "running claude")


def test_recommend_leaves_an_overlay_to_merge_actions():
    assert _rec([_shell(1, is_overlay=True)])[1]["action"] == "keep"


def test_recommend_closes_the_older_of_two_shells_in_one_directory_even_if_recent():
    recs = _rec([_shell(1, idle_s=60), _shell(2, idle_s=300)])
    assert recs[1]["action"] == "keep"
    assert recs[2]["action"] == "close"
    assert "duplicate" in recs[2]["reason"]


def test_recommend_duplicate_tie_keeps_the_lowest_id():
    recs = _rec([_shell(2, idle_s=60), _shell(1, idle_s=60)])
    assert (recs[1]["action"], recs[2]["action"]) == ("keep", "close")


def test_recommend_shells_in_different_directories_are_not_duplicates():
    recs = _rec([_shell(1, cwd="/p/a", idle_s=60), _shell(2, cwd="/p/b", idle_s=60)])
    assert recs[1]["action"] == recs[2]["action"] == "keep"


def test_recommend_a_claude_window_does_not_make_a_shell_a_duplicate():
    recs = _rec([_shell(1, idle_s=60, proc="claude"), _shell(2, idle_s=300)])
    assert recs[2]["action"] == "keep"


def test_recommend_a_dirty_duplicate_is_kept():
    recs = _rec([_shell(1, idle_s=60, git="dirty"), _shell(2, idle_s=300, git="dirty")])
    assert recs[2]["action"] == "keep"


def test_recommend_gives_every_window_a_row():
    module = load_module()
    windows = [_shell(1), _shell(2, cwd="/p/b"), _shell(3, proc="claude")]
    assert {r["id"] for r in module.recommend(windows)["recommendations"]} == {1, 2, 3}


def test_build_windows_payload_carries_idle_seconds():
    module = load_module()
    row = {"id": 1, "cwd": "/p/a", "last_focused_at": 100.0, "is_focused": False, "proc": "zsh"}
    (w,) = module.build_windows_payload([row], {}, 400.0, 0.0)
    assert w["idle_s"] == 300.0


# --- merge_actions ---


def test_merge_actions_close_wins_over_pending_move():
    module = load_module()
    windows = [{"id": 1, "cwd": "/p/a", "idle_label": "1h idle", "git": None}]
    recs = {"recommendations": [{"id": 1, "action": "close", "reason": "stale"}]}
    moves = {1: 2}
    result = module.merge_actions(windows, recs, moves)
    assert result[0]["action"] == "close"
    assert result[0]["reason"] == "stale"


def test_a_move_survives_a_close_that_a_protection_overrides():
    module = load_module()
    windows = [{"id": 1, "cwd": "/p/a", "idle_label": "1h idle", "git": None, "running": ["node"]}]
    recs = {"recommendations": [{"id": 1, "action": "close", "reason": "stale"}]}
    rows = module.protect_running_processes(module.merge_actions(windows, recs, {1: 2}))
    assert rows[0]["action"] == "move"
    assert rows[0]["target_tab"] == 2


def test_an_active_agent_that_is_not_to_be_closed_is_still_moved():
    module = load_module()
    windows = [{"id": 1, "cwd": "/p/a", "idle_label": "x", "git": None, "claude_state": "working"}]
    recs = {"recommendations": [{"id": 1, "action": "close", "reason": "stale"}]}
    rows = module.protect_active_agents(module.merge_actions(windows, recs, {1: "new:a"}))
    assert (rows[0]["action"], rows[0]["target_tab"]) == ("move", "new:a")


def test_to_fzf_tsv_names_a_new_tab():
    module = load_module()
    rows = [{"id": 1, "action": "move", "target_tab": "new:foo", "reason": "r", "label": "x"}]
    assert module.to_fzf_tsv(rows).split("\t")[:3] == ["1", "move", "new:foo"]
    assert "new foo tab" in module.to_fzf_tsv(rows)


def test_merge_actions_move_applies_when_kept():
    module = load_module()
    windows = [{"id": 1, "cwd": "/p/a", "idle_label": "1h idle", "git": None}]
    recs = {"recommendations": [{"id": 1, "action": "keep", "reason": "active work"}]}
    moves = {1: 2}
    result = module.merge_actions(windows, recs, moves)
    assert result[0]["action"] == "move"
    assert result[0]["target_tab"] == 2


def test_merge_actions_plain_keep():
    module = load_module()
    windows = [{"id": 1, "cwd": "/p/a", "idle_label": "1h idle", "git": None}]
    recs = {"recommendations": [{"id": 1, "action": "keep", "reason": "active work"}]}
    result = module.merge_actions(windows, recs, {})
    assert result[0]["action"] == "keep"
    assert result[0]["reason"] == "active work"


def test_merge_actions_unknown_id_defaults_to_keep():
    module = load_module()
    windows = [{"id": 1, "cwd": "/p/a", "idle_label": "1h idle", "git": None}]
    result = module.merge_actions(windows, {"recommendations": []}, {})
    assert result[0]["action"] == "keep"
    assert result[0]["reason"] == module.NO_RECOMMENDATION


def test_merge_actions_label_includes_claude_session_when_present():
    module = load_module()
    windows = [{"id": 1, "cwd": "/p/a", "idle_label": "1h idle", "git": None, "claude_session": "my-session"}]
    result = module.merge_actions(windows, {"recommendations": []}, {})
    assert "[my-session]" in result[0]["label"]


def test_merge_actions_label_omits_bracket_when_no_claude_session():
    module = load_module()
    windows = [{"id": 1, "cwd": "/p/a", "idle_label": "1h idle", "git": None, "claude_session": None}]
    result = module.merge_actions(windows, {"recommendations": []}, {})
    assert "[" not in result[0]["label"]


def test_merge_actions_label_marks_agent_state():
    module = load_module()
    base = {"cwd": "/p/a", "idle_label": "1h idle", "git": None, "claude_session": "my-session"}
    windows = [{**base, "id": 1, "claude_state": "blocked"}, {**base, "id": 2, "claude_state": "idle"}]
    result = module.merge_actions(windows, {"recommendations": []}, {})
    assert result[0]["label"].endswith("(1h idle) ! [my-session]")
    assert result[1]["label"].endswith("(1h idle) [my-session]")
    assert [r["claude_state"] for r in result] == ["blocked", "idle"]


# --- protect_active_agents ---


def test_protect_active_agents_overrides_close():
    module = load_module()
    for state in ("working", "blocked", "done"):
        rows = [{"id": 1, "action": "close", "target_tab": None, "reason": "stale", "label": "x", "claude_state": state}]
        result = module.protect_active_agents(rows)
        assert result[0]["action"] == "keep"
        assert result[0]["reason"] == module.ACTIVE_AGENT_REASONS[state]


def test_protect_active_agents_keeps_an_idle_claude_session_too():
    module = load_module()
    rows = [{"id": 1, "action": "close", "target_tab": None, "reason": "stale", "label": "x", "claude_state": "idle"}]
    assert module.protect_active_agents(rows)[0]["action"] == "keep"


def test_protect_active_agents_leaves_non_claude_closes():
    module = load_module()
    rows = [{"id": 2, "action": "close", "target_tab": None, "reason": "stale", "label": "y", "claude_state": None}]
    assert module.protect_active_agents(rows)[0]["action"] == "close"


def test_protect_active_agents_leaves_moves_alone():
    module = load_module()
    rows = [{"id": 1, "action": "move", "target_tab": 2, "reason": "r", "label": "x", "claude_state": "working"}]
    result = module.protect_active_agents(rows)
    assert result[0]["action"] == "move"
    assert result[0]["target_tab"] == 2


def test_merge_actions_label_names_what_is_running():
    module = load_module()
    windows = [{"id": 1, "cwd": "/p/a", "idle_label": "1h idle", "git": None, "running": ["esbuild", "node"]}]
    result = module.merge_actions(windows, {"recommendations": []}, {})
    assert result[0]["label"].endswith("(1h idle) (esbuild, node)")
    assert result[0]["running"] == ["esbuild", "node"]


def test_merge_actions_always_closes_an_overlay():
    module = load_module()
    windows = [{"id": 1, "cwd": "/p/a", "idle_label": "1h idle", "git": None, "is_overlay": True, "running": ["less"]}]
    recs = {"recommendations": [{"id": 1, "action": "keep", "reason": "looks busy"}]}
    result = module.merge_actions(windows, recs, {1: 2})
    assert result[0]["action"] == "close"
    assert result[0]["reason"] == module.OVERLAY_REASON
    assert "(overlay) (less)" in result[0]["label"]
    # ...and running something doesn't save it
    assert module.protect_running_processes(result)[0]["action"] == "close"


def test_overlay_with_an_active_agent_is_still_kept():
    module = load_module()
    windows = [{"id": 1, "cwd": "/p/a", "idle_label": "1h idle", "git": None, "is_overlay": True, "claude_state": "working"}]
    result = module.protect_active_agents(module.merge_actions(windows, {}, {}))
    assert result[0]["action"] == "keep"


# --- protect_running_processes ---


def test_protect_running_processes_overrides_close():
    module = load_module()
    rows = [{"id": 1, "action": "close", "target_tab": None, "reason": "stale", "label": "x", "running": ["node"]}]
    result = module.protect_running_processes(rows)
    assert result[0]["action"] == "keep"
    assert "running node" in result[0]["reason"]


def test_protect_running_processes_leaves_shell_windows_and_moves_alone():
    module = load_module()
    rows = [
        {"id": 1, "action": "close", "target_tab": None, "reason": "stale", "label": "x", "running": []},
        {"id": 2, "action": "move", "target_tab": 3, "reason": "r", "label": "y", "running": ["node"]},
    ]
    assert [r["action"] for r in module.protect_running_processes(rows)] == ["close", "move"]


# --- protect_current_window ---


def test_protect_current_window_overrides_close():
    module = load_module()
    rows = [{"id": 1, "action": "close", "target_tab": None, "reason": "stale", "label": "proj > win (idle)"}]
    result = module.protect_current_window(rows, 1)
    assert result[0]["action"] == "keep"
    assert result[0]["target_tab"] is None
    assert result[0]["reason"] == module.CURRENT_WINDOW_REASON
    assert module.CURRENT_WINDOW_MARKER in result[0]["label"]


def test_protect_current_window_leaves_a_move_alone():
    module = load_module()
    rows = [{"id": 1, "action": "move", "target_tab": 2, "reason": "consolidate", "label": "proj > win (idle)"}]
    result = module.protect_current_window(rows, 1)
    assert result[0]["action"] == "move"
    assert result[0]["target_tab"] == 2
    assert result[0]["reason"] == "consolidate"
    assert module.CURRENT_WINDOW_MARKER in result[0]["label"]


def test_protect_current_window_close_with_a_planned_move_becomes_that_move():
    module = load_module()
    rows = [{"id": 1, "action": "close", "target_tab": None, "reason": "stale", "label": "a",
             "planned_move": (2, "consolidate")}]
    result = module.protect_current_window(rows, 1)
    assert result[0]["action"] == "move"
    assert result[0]["target_tab"] == 2
    assert module.CURRENT_WINDOW_MARKER in result[0]["label"]


def test_protect_current_window_close_without_a_move_becomes_keep():
    module = load_module()
    rows = [{"id": 1, "action": "close", "target_tab": None, "reason": "stale", "label": "a",
             "planned_move": None}]
    result = module.protect_current_window(rows, 1)
    assert result[0]["action"] == "keep"
    assert result[0]["reason"] == module.CURRENT_WINDOW_REASON


def test_protect_current_window_leaves_other_rows_alone():
    module = load_module()
    rows = [
        {"id": 1, "action": "close", "target_tab": None, "reason": "stale", "label": "a"},
        {"id": 2, "action": "keep", "target_tab": None, "reason": "active", "label": "b"},
    ]
    result = module.protect_current_window(rows, 2)
    assert result[0]["action"] == "close"
    assert result[1]["action"] == "keep"
    assert result[1]["reason"] == module.CURRENT_WINDOW_REASON


def test_protect_current_window_none_is_noop():
    module = load_module()
    rows = [{"id": 1, "action": "close", "target_tab": None, "reason": "stale", "label": "a"}]
    result = module.protect_current_window(rows, None)
    assert result[0]["action"] == "close"
    assert result[0]["reason"] == "stale"


def test_protect_current_window_unmatched_id_is_noop():
    module = load_module()
    rows = [{"id": 1, "action": "close", "target_tab": None, "reason": "stale", "label": "a"}]
    result = module.protect_current_window(rows, 999)
    assert result[0]["action"] == "close"


# --- to_fzf_tsv / render_dry_run ---


def test_to_fzf_tsv_excludes_keep_rows():
    module = load_module()
    rows = [
        {"id": 1, "action": "keep", "target_tab": None, "reason": "", "label": "a"},
        {"id": 2, "action": "close", "target_tab": None, "reason": "", "label": "b"},
    ]
    lines = module.to_fzf_tsv(rows).splitlines()
    assert len(lines) == 1
    assert lines[0].startswith("2\t")


def test_to_fzf_tsv_all_kept_yields_empty_string():
    module = load_module()
    rows = [{"id": 1, "action": "keep", "target_tab": None, "reason": "", "label": "a"}]
    assert module.to_fzf_tsv(rows) == ""


def test_to_fzf_tsv_sorts_by_label():
    module = load_module()
    rows = [
        {"id": 1, "action": "move", "target_tab": 9, "reason": "", "label": "z-project"},
        {"id": 2, "action": "close", "target_tab": None, "reason": "", "label": "a-project"},
    ]
    lines = module.to_fzf_tsv(rows).splitlines()
    assert lines[0].startswith("2\t")
    assert lines[1].startswith("1\t")


def test_to_fzf_tsv_columns():
    module = load_module()
    rows = [{"id": 5, "action": "move", "target_tab": 3, "reason": "consolidate", "label": "proj"}]
    line = module.to_fzf_tsv(rows)
    cols = line.split("\t")
    assert cols[0] == "5"
    assert cols[1] == "move"
    assert cols[2] == "3"
    assert "MOVE" in cols[3]


def test_render_dry_run_contains_reason():
    module = load_module()
    rows = [{"id": 1, "action": "close", "target_tab": None, "reason": "very stale", "label": "proj"}]
    assert "very stale" in module.render_dry_run(rows)


# --- main() ---


def test_main_dry_run_keeps_a_just_used_window(tmp_path, monkeypatch, capsys):
    module = load_module()
    repo = init_repo(tmp_path)
    ls = make_kitty_ls({1: [make_window(1, str(repo))]})
    ls_path = tmp_path / "ls.json"
    ls_path.write_text(json.dumps(ls))

    monkeypatch.setattr(sys, "argv", ["advise", "--kitty-ls", str(ls_path), "--dry-run"])

    module.main()
    out = capsys.readouterr().out
    assert "keep" in out
    assert "close" not in out.split("\t")[1:2]  # no close action present


# --- CLI validation (subprocess) ---


def test_cli_reads_kitty_ls_from_file(tmp_path):
    ls = make_kitty_ls({1: []})
    ls_path = tmp_path / "ls.json"
    ls_path.write_text(json.dumps(ls))
    result = run_script(["--kitty-ls", str(ls_path)])
    assert result.returncode == 0
    assert result.stdout == ""
    assert "no open windows to review" in result.stderr


def test_main_prints_stderr_message_when_nothing_actionable(tmp_path, monkeypatch, capsys):
    """All windows recommended "keep" - to_fzf_tsv's output is empty, but the user should
    still get a clear "reviewed, nothing to do" message rather than silence."""
    module = load_module()
    repo = init_repo(tmp_path)
    ls = make_kitty_ls({1: [make_window(1, str(repo))]})
    ls_path = tmp_path / "ls.json"
    ls_path.write_text(json.dumps(ls))

    monkeypatch.setattr(sys, "argv", ["advise", "--kitty-ls", str(ls_path)])

    module.main()
    captured = capsys.readouterr()
    assert captured.out == ""
    assert "nothing to close, move or rename" in captured.err


# ── rename project home tabs ─────────────────────────────────────────────────


def test_plan_renames_path_title():
    module = load_module()
    assert module.plan_renames([_w(1, 1, "/p/a", tab_title="github.com/me/old-name")]) == {1: "a"}


def test_plan_renames_path_ending_in_the_project_name_kept():
    module = load_module()
    assert module.plan_renames([_w(1, 1, "/p/a", tab_title="/Users/me/p/a")]) == {}


def test_plan_renames_untitled_path_ending_in_the_project_name_kept():
    module = load_module()
    windows = [_w(1, 1, "/p/a", tab_title="/p/a", overridden=False, active=True)]
    assert module.plan_renames(windows) == {}


def test_plan_renames_untitled_tab():
    module = load_module()
    windows = [_w(1, 1, "/p/a", tab_title="Fix tabs", overridden=False, active=True)]
    assert module.plan_renames(windows) == {1: "a"}


def test_plan_renames_empty_overridden_title():
    module = load_module()
    assert module.plan_renames([_w(1, 1, "/p/a", tab_title="")]) == {1: "a"}


def test_plan_renames_plain_word_kept():
    module = load_module()
    windows = [_w(1, 1, "/p/a", tab_title="work"), _w(2, 1, "/p/a", tab_title="work")]
    assert module.plan_renames(windows) == {}


def test_plan_renames_already_bare():
    module = load_module()
    assert module.plan_renames([_w(1, 1, "/p/a", tab_title="a")]) == {}


def test_plan_renames_not_a_home():
    module = load_module()
    windows = [_w(1, 1, "/p/a", tab_title="a"), _w(2, 2, "/p/a", overridden=False)]
    assert module.plan_renames(windows) == {}


def test_plan_renames_overlay_never_carries_it():
    module = load_module()
    windows = [
        {**_w(1, 1, "/p/a", overridden=False), "is_overlay": True},
        _w(2, 1, "/p/a", overridden=False),
    ]
    assert module.plan_renames(windows) == {2: "a"}


def test_plan_renames_new_tab_not_renamed():
    module = load_module()
    windows = [
        _w(1, 1, "/p/a", tab_title="a"), _w(2, 1, "/p/a", tab_title="a"),
        _w(3, 1, "/p/foo", tab_title="a"),
    ]
    assert module._plan(windows)[0] == {3: "new:foo"}
    assert module.plan_renames(windows) == {}


def test_merge_renames_adds_a_rename_row():
    module = load_module()
    windows = [_w(1, 1, "/p/a", tab_title="x/a")]
    rows = module.merge_renames([], windows, {1: "a"})
    assert len(rows) == 1
    r = rows[0]
    assert (r["id"], r["action"], r["target_tab"], r["label"]) == (1, "rename", "a", "a tab")
    assert r["is_overlay"] is False and r["running"] == [] and r["claude_state"] is None
    assert r["planned_move"] is None and "a" in r["reason"]


def test_to_fzf_tsv_rename_row_columns():
    module = load_module()
    rows = module.merge_renames([], [_w(7, 1, "/p/a", tab_title="x/a")], {7: "a"})
    cols = module.to_fzf_tsv(rows).split("\t")
    assert cols[:3] == ["7", "rename", "a"]
    assert cols[3].startswith("[RENAME tab→a]")


def test_protect_current_window_leaves_a_rename_row_alone():
    module = load_module()
    keep = {"id": 1, "action": "keep", "target_tab": None, "reason": "r", "label": "L",
            "claude_state": None, "running": [], "is_overlay": False, "planned_move": None}
    rename = module.merge_renames([], [_w(1, 1, "/p/a", tab_title="x/a")], {1: "a"})[0]
    before = dict(rename)
    module.protect_current_window([keep, rename], 1)
    assert rename == before
    assert keep["label"].endswith(module.CURRENT_WINDOW_MARKER)
