"""Where the naming hook keeps each session's State, and its error log."""

import json
import os
import re
import tempfile
import time
from collections.abc import Mapping
from dataclasses import asdict, fields
from pathlib import Path

from policy import State

_SESSION_ID = re.compile(r"[A-Za-z0-9-]{1,100}")
_FIELDS = {f.name for f in fields(State)}


def state_dir(env: Mapping[str, str]) -> Path:
    base = env.get("XDG_STATE_HOME") or os.path.join(env.get("HOME", ""), ".local", "state")
    return Path(base) / "claude-session-name"


def valid_session_id(sid: object) -> bool:
    """A session id safe to use as a file name."""
    return isinstance(sid, str) and _SESSION_ID.fullmatch(sid) is not None


def load(directory: Path, sid: str) -> State:
    """The session's state; a missing or unreadable file is a fresh State."""
    try:
        data = json.loads((directory / f"{sid}.json").read_text())
        return State(**{k: v for k, v in data.items() if k in _FIELDS})
    except (OSError, ValueError, TypeError, AttributeError):
        return State()


def save(directory: Path, sid: str, state: State) -> None:
    """Write the session's state atomically; raises OSError if it can't."""
    directory.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=directory, suffix=".tmp")
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(asdict(state), f)
        os.replace(tmp, directory / f"{sid}.json")
    except BaseException:
        os.unlink(tmp)
        raise


def prune(directory: Path, now: float, max_age: float = 90 * 86400) -> None:
    """Delete state files untouched for longer than max_age."""
    try:
        for path in directory.glob("*.json"):
            try:
                if now - path.stat().st_mtime > max_age:
                    path.unlink()
            except OSError:
                pass
    except OSError:
        pass


def log_error(directory: Path, message: str) -> None:
    """Append a line to the hook's log; never raises."""
    try:
        directory.mkdir(parents=True, exist_ok=True)
        with open(directory / "hook.log", "a") as f:
            f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S')} {message}\n")
    except OSError:
        pass
