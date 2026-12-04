import os
from pathlib import Path

import pytest

from policy import State
from store import load, log_error, prune, save, state_dir, valid_session_id


def test_state_dir_prefers_xdg():
    assert state_dir({"XDG_STATE_HOME": "/x", "HOME": "/h"}) == Path("/x/claude-session-name")


def test_state_dir_defaults_under_home():
    assert state_dir({"HOME": "/h", "XDG_STATE_HOME": ""}) == Path("/h/.local/state/claude-session-name")


def test_round_trip(tmp_path):
    save(tmp_path, "abc-1", State(3, 1.0, 2.0, "Name"))
    assert load(tmp_path, "abc-1") == State(3, 1.0, 2.0, "Name")


def test_missing_is_fresh(tmp_path):
    assert load(tmp_path, "nope") == State()


def test_corrupt_is_fresh(tmp_path):
    (tmp_path / "bad.json").write_text("{not json")
    assert load(tmp_path, "bad") == State()


def test_wrong_shape_is_fresh(tmp_path):
    (tmp_path / "odd.json").write_text('["a list"]')
    assert load(tmp_path, "odd") == State()


def test_unknown_keys_ignored(tmp_path):
    (tmp_path / "s.json").write_text('{"hook_title": "N", "future": 1}')
    assert load(tmp_path, "s") == State(hook_title="N")


def test_invalid_ids():
    assert not any(valid_session_id(s) for s in ["", "../x", "a/b", None, 5, "a" * 101])


def test_uuid_is_valid():
    assert valid_session_id("e8bdc418-8f88-482d-86c6-55a7a7082971")


def test_prune_drops_only_old(tmp_path):
    save(tmp_path, "old", State())
    save(tmp_path, "new", State())
    os.utime(tmp_path / "old.json", (0, 0))
    prune(tmp_path, now=91 * 86400)
    assert sorted(p.name for p in tmp_path.glob("*.json")) == ["new.json"]


def test_save_into_unwritable_dir_raises_oserror(tmp_path):
    (tmp_path / "f").write_text("")
    with pytest.raises(OSError):
        save(tmp_path / "f", "x", State())


def test_log_error_appends(tmp_path):
    log_error(tmp_path, "one")
    log_error(tmp_path, "two")
    assert (tmp_path / "hook.log").read_text().count("\n") == 2


def test_log_error_never_raises(tmp_path):
    (tmp_path / "f").write_text("")
    log_error(tmp_path / "f", "lost")
