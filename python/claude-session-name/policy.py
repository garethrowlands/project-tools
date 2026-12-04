"""When the naming hook checks a session's name.

A session is named on its first prompt, then checked again on every 5th prompt
or on the first prompt after a long pause, never more than once a minute, and
never once someone else (the user's --name or /rename) has named it.
"""

from dataclasses import dataclass, replace

EVERY_N_PROMPTS = 5
PAUSE_SECONDS = 1800
MIN_INTERVAL_SECONDS = 60


@dataclass
class State:
    """What the hook remembers about one session."""

    prompts_since_check: int = 0
    last_check: float | None = None
    last_prompt: float | None = None
    hook_title: str | None = None   # the name the hook last set


def should_check(state: State, session_title: str | None, now: float) -> bool:
    """Whether this prompt should ask the model for a name (counts this prompt)."""
    if session_title and session_title != state.hook_title:
        return False   # named by someone else: leave it alone
    if state.last_check is not None and now - state.last_check < MIN_INTERVAL_SECONDS:
        return False
    if not session_title:
        return True
    if state.prompts_since_check + 1 >= EVERY_N_PROMPTS:
        return True
    return state.last_prompt is not None and now - state.last_prompt >= PAUSE_SECONDS


def after_prompt(state: State, now: float, checked: bool, new_title: str | None) -> State:
    """The state after this prompt: a check (even a failed one) resets the count."""
    return replace(
        state,
        last_prompt=now,
        last_check=now if checked else state.last_check,
        prompts_since_check=0 if checked else state.prompts_since_check + 1,
        hook_title=new_title if new_title is not None else state.hook_title,
    )
