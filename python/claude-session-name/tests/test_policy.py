from policy import State, after_prompt, should_check

T = 1_000_000.0


def test_first_prompt_unnamed_checks():
    assert should_check(State(), None, T)


def test_unnamed_retries_after_a_minute():
    assert should_check(State(last_check=T - 61), None, T)


def test_never_twice_within_a_minute():
    assert not should_check(State(last_check=T - 59, prompts_since_check=10), None, T)


def test_user_named_without_state_is_left_alone():
    assert not should_check(State(), "My own name", T)


def test_user_renamed_after_hook_is_left_alone():
    assert not should_check(State(hook_title="Hook name", last_check=T - 999), "Renamed by me", T)


def test_fifth_prompt_since_check():
    s = State(hook_title="X", last_check=T - 120, last_prompt=T - 10, prompts_since_check=4)
    assert should_check(s, "X", T)


def test_fourth_prompt_does_not_check():
    s = State(hook_title="X", last_check=T - 120, last_prompt=T - 10, prompts_since_check=3)
    assert not should_check(s, "X", T)


def test_first_prompt_after_30_minute_pause():
    s = State(hook_title="X", last_check=T - 4000, last_prompt=T - 1800, prompts_since_check=1)
    assert should_check(s, "X", T)


def test_pause_still_capped_by_minute():
    s = State(hook_title="X", last_check=T - 30, last_prompt=T - 1800)
    assert not should_check(s, "X", T)


def test_after_prompt_check_resets_counter():
    s = after_prompt(State(prompts_since_check=4), T, checked=True, new_title="New")
    assert (s.prompts_since_check, s.last_check, s.last_prompt, s.hook_title) == (0, T, T, "New")


def test_after_prompt_no_check_counts():
    s = after_prompt(State(prompts_since_check=2, hook_title="X"), T, checked=False, new_title=None)
    assert (s.prompts_since_check, s.last_prompt, s.hook_title) == (3, T, "X")


def test_failed_check_still_counts_for_the_cap():
    s = after_prompt(State(), T, checked=True, new_title=None)
    assert s.last_check == T and s.hook_title is None
