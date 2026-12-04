#!/usr/bin/env python3
"""Claude Code UserPromptSubmit hook: give the session a name that says what
it is about, and keep it current.

Reads the hook's JSON on stdin; prints {"hookSpecificOutput": {...,
"sessionTitle": NAME}} when the name should change, else nothing. Never fails
a prompt: any error is logged to the state dir's hook.log and the hook exits 0
silently. Design: docs/superpowers/specs/2026-12-04-claude-session-naming-hook-design.md
"""

import json
import os
import sys
import time
from collections.abc import Mapping

import client
import policy
import store


def run(stdin_text: str, env: Mapping[str, str], now: float, ask=client.ask) -> str:
    """What the hook prints for this prompt ("" for nothing)."""
    directory = store.state_dir(env)
    try:
        event = json.loads(stdin_text)
        if not isinstance(event, dict) or event.get("hook_event_name") != "UserPromptSubmit":
            return ""
        sid = event.get("session_id")
        if not store.valid_session_id(sid):
            return ""
        title = event.get("session_title") or None
        state = store.load(directory, sid)

        checked, name = False, None
        if policy.should_check(state, title, now):
            endpoint = client.endpoint_from_env(env)
            if endpoint is not None:
                checked = True
                try:
                    name = ask(endpoint, title, str(event.get("prompt") or ""))
                except Exception as e:   # network, HTTP, odd reply: no name this time
                    store.log_error(directory, f"{sid}: {type(e).__name__}: {e}")
        new_title = name if name and name != title else None

        try:
            store.save(directory, sid, policy.after_prompt(state, now, checked, new_title))
            if checked:
                store.prune(directory, now)
        except OSError as e:
            store.log_error(directory, f"{sid}: saving state: {e}")

        if new_title is None:
            return ""
        return json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit",
                                                  "sessionTitle": new_title}})
    except Exception as e:
        store.log_error(directory, f"{type(e).__name__}: {e}")
        return ""


def main() -> None:
    try:
        print(run(sys.stdin.read(), os.environ, time.time()), end="")
    except BaseException:
        pass
    sys.exit(0)


if __name__ == "__main__":
    main()
