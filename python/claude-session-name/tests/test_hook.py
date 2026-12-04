import json
import subprocess
import sys
from pathlib import Path

import pytest

from hook import run

HOOK = Path(__file__).parent.parent / "hook.py"
T = 1_000_000.0


@pytest.fixture
def env(tmp_path):
    return {"HOME": str(tmp_path), "ANTHROPIC_API_KEY": "k"}


def ev(**kw):
    return json.dumps({"hook_event_name": "UserPromptSubmit", "session_id": "s-1",
                       "prompt": "fix the tab bar", **kw})


def never(*a):
    pytest.fail("model called")


def test_first_prompt_names_session(env):
    out = run(ev(), env, T, ask=lambda e, cur, p: "Tab bar fix")
    assert json.loads(out) == {"hookSpecificOutput": {"hookEventName": "UserPromptSubmit",
                                                      "sessionTitle": "Tab bar fix"}}


def test_model_gets_current_name_and_prompt(env):
    seen = []
    run(ev(), env, T, ask=lambda e, cur, p: "Tab bar fix")
    run(ev(session_title="Tab bar fix", prompt="now the picker"), env, T + 3000,
        ask=lambda e, cur, p: seen.append((cur, p)) or "Picker")
    assert seen == [("Tab bar fix", "now the picker")]


def test_same_name_prints_nothing(env):
    run(ev(), env, T, ask=lambda *a: "Tab bar fix")
    assert run(ev(session_title="Tab bar fix"), env, T + 3000, ask=lambda *a: "Tab bar fix") == ""


def test_second_prompt_does_not_call(env):
    run(ev(), env, T, ask=lambda *a: "Tab bar fix")
    assert run(ev(session_title="Tab bar fix"), env, T + 70, ask=never) == ""


def test_fifth_prompt_after_check_renames(env):
    run(ev(), env, T, ask=lambda *a: "Tab bar fix")                          # prompt 1: named
    for i in (1, 2, 3, 4):                                                   # prompts 2-5: no check
        assert run(ev(session_title="Tab bar fix"), env, T + 70 * i, ask=never) == ""
    out = run(ev(session_title="Tab bar fix"), env, T + 350, ask=lambda *a: "Picker rewrite")  # 5th since
    assert json.loads(out)["hookSpecificOutput"]["sessionTitle"] == "Picker rewrite"


def test_user_name_never_touched(env):
    assert run(ev(session_title="Mine"), env, T, ask=never) == ""


def test_api_failure_prints_nothing_and_logs(env, tmp_path):
    def boom(*a):
        raise TimeoutError("slow")
    assert run(ev(), env, T, ask=boom) == ""
    assert "slow" in (tmp_path / ".local/state/claude-session-name/hook.log").read_text()


def test_failed_check_waits_a_minute(env):
    def boom(*a):
        raise TimeoutError("slow")
    run(ev(), env, T, ask=boom)
    assert run(ev(), env, T + 30, ask=never) == ""


def test_no_credentials_no_call(tmp_path):
    assert run(ev(), {"HOME": str(tmp_path)}, T, ask=never) == ""


@pytest.mark.parametrize("stdin", [
    "not json", "{}", "[]",
    json.dumps({"hook_event_name": "UserPromptSubmit", "session_id": "../evil"}),
    json.dumps({"hook_event_name": "SessionStart", "session_id": "s-1"}),
])
def test_bad_input_prints_nothing(env, tmp_path, stdin):
    assert run(stdin, env, T, ask=never) == ""
    assert not (tmp_path / ".local/state/evil.json").exists()


def test_unwritable_state_dir_still_names(env, tmp_path):
    (tmp_path / ".local").write_text("")   # a file where the dir should be
    assert "Tab bar fix" in run(ev(), env, T, ask=lambda *a: "Tab bar fix")


def test_script_exits_zero_silently_on_garbage(tmp_path):
    r = subprocess.run([sys.executable, str(HOOK)], input="garbage", capture_output=True, text=True,
                       env={"HOME": str(tmp_path)})
    assert (r.returncode, r.stdout, r.stderr) == (0, "", "")
