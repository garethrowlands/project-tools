# Claude Session Naming Hook Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Claude Code `UserPromptSubmit` hook that names each session on its first prompt and re-checks the name now and then, so the kitty tab bar and pickers show what each session is about.

**Architecture:** A plain-`python3`, standard-library-only hook in `python/claude-session-name/`: a pure policy (when to check), a per-session state store, a client that reaches the session's own inference service from Claude's environment, and an entry script that ties them together and never fails a prompt. `config/install.zsh` registers it in every Claude config dir's `settings.json`. Nothing downstream (watcher, tab bar, pickers, `save-session`) changes behaviour: a hook-set name already reaches them and survives `--resume`.

**Tech Stack:** Python ≥3.11 standard library (`json`, `urllib.request`, `ssl`, `dataclasses`), pytest via `uv run pytest`; zsh + `jq` for the installer.

**Spec:** `docs/superpowers/specs/2026-12-04-claude-session-naming-hook-design.md`. Spike code (throwaway, for reference only): `/private/tmp/claude-501/s/524667271675/scratchpad/spike/name_hook.py` (hook shape, timing log) and `gw.py` (gateway call with bearer token + company CA).

## Global Constraints

- Only documented interfaces: hook stdin JSON (`session_id`, `prompt`, `session_title`, `hook_event_name`) and `hookSpecificOutput.sessionTitle` output. No reads of transcripts or `~/.claude*/sessions/*.json`.
- Check rule: first prompt with no `session_title`; then every **5th** prompt since the last check, or the first prompt after a pause of **≥ 30 minutes** (1800 s); **never more than one check per 60 s** per session.
- Never rename a session whose `session_title` is set and isn't the name the hook last set (including when there's no state).
- Model: `ANTHROPIC_DEFAULT_HAIKU_MODEL` if set, else `claude-haiku-5-5`. Auth: `ANTHROPIC_AUTH_TOKEN` as `authorization: Bearer …` wins over `ANTHROPIC_API_KEY` as `x-api-key`; neither → no call. Base URL: `ANTHROPIC_BASE_URL`, else `https://api.anthropic.com`. Extra CA: `NODE_EXTRA_CA_CERTS` added to the default trust store. Header `anthropic-version: 2023-06-01`.
- Request timeout **2 s**. Any failure: print nothing, exit 0.
- Standard library only in the hook (no-check path must start fast, well under 100 ms).
- State: `${XDG_STATE_HOME:-$HOME/.local/state}/claude-session-name/<session_id>.json`; files untouched for **90 days** pruned.
- `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` does not disable the hook.

## Review Focus

1. A huge pasted prompt (tens of KB) — the request must stay small: the prompt is cut to 2000 characters (Task 3 test).
2. A model reply that is quoted, multi-line, very long or empty — a clean single-line name of at most 60 characters, or no name at all (Task 3 test).
3. A corrupt or unwritable state file/dir — the prompt goes through, no output, no traceback on stderr (Task 2 and Task 4 tests).
4. Malformed stdin (not JSON, no `session_id`, a `session_id` with `/` or `..`) — nothing printed, exit 0, nothing written outside the state dir (Task 4 test).
5. `ANTHROPIC_BASE_URL` with a trailing slash or `NODE_EXTRA_CA_CERTS` pointing at a missing file — a correct URL, and the default trust store (Task 3 test).

---

## File Structure

- Create `python/claude-session-name/pyproject.toml` — uv project for the tests only (`dependencies = ["pytest>=8.0"]`, `testpaths = ["tests"]`), mirroring `python/tidy-windows-advise/pyproject.toml`.
- Create `python/claude-session-name/policy.py` — `State` and the pure check decision.
- Create `python/claude-session-name/store.py` — state dir, load/save, pruning, error log.
- Create `python/claude-session-name/client.py` — endpoint from env, request building, reply cleaning, the call.
- Create `python/claude-session-name/hook.py` — entry point run by Claude Code.
- Create `python/claude-session-name/tests/test_{policy,store,client,hook}.py`, plus `tests/conftest.py` putting the project dir on `sys.path`.
- Modify `config/install.zsh`, `config/install-tests.zsh` — register the hook.
- Modify `docs/project-picker.md` ("Claude session names"), `CLAUDE.md` (test list, architecture line), `.claude/skills/install-scripts/SKILL.md`, `zsh/bin/save-session` (comment only).

---

### Task 1: Check policy

**Files:**
- Create: `python/claude-session-name/pyproject.toml`, `python/claude-session-name/policy.py`, `python/claude-session-name/tests/conftest.py`
- Test: `python/claude-session-name/tests/test_policy.py`

**Interfaces:**
- Produces:
  - `@dataclass class State: prompts_since_check: int = 0; last_check: float | None = None; last_prompt: float | None = None; hook_title: str | None = None`
  - `should_check(state: State, session_title: str | None, now: float) -> bool` — counts the current prompt (`state.prompts_since_check + 1`) without mutating.
  - `after_prompt(state: State, now: float, checked: bool, new_title: str | None) -> State` — returns the updated state: `last_prompt = now`; if `checked`: `last_check = now`, `prompts_since_check = 0`, else `prompts_since_check + 1`; `hook_title = new_title` when `new_title` is not None.
  - Constants `EVERY_N_PROMPTS = 5`, `PAUSE_SECONDS = 1800`, `MIN_INTERVAL_SECONDS = 60`.

- [ ] **Step 1: Write the failing tests** (`tests/test_policy.py`; `conftest.py` inserts `Path(__file__).parent.parent` into `sys.path`)

```python
T = 1_000_000.0
def test_first_prompt_unnamed_checks():            assert should_check(State(), None, T)
def test_unnamed_retries_after_a_minute():         assert should_check(State(last_check=T - 61), None, T)
def test_never_twice_within_a_minute():            assert not should_check(State(last_check=T - 59, prompts_since_check=10), None, T)
def test_user_named_without_state_is_left_alone(): assert not should_check(State(), "My own name", T)
def test_user_renamed_after_hook_is_left_alone():  assert not should_check(State(hook_title="Hook name", last_check=T - 999), "Renamed by me", T)
def test_fifth_prompt_since_check():
    s = State(hook_title="X", last_check=T - 120, last_prompt=T - 10, prompts_since_check=4)
    assert should_check(s, "X", T)
def test_fourth_prompt_does_not_check():
    s = State(hook_title="X", last_check=T - 120, last_prompt=T - 10, prompts_since_check=3)
    assert not should_check(s, "X", T)
def test_first_prompt_after_30_minute_pause():
    s = State(hook_title="X", last_check=T - 4000, last_prompt=T - 1800, prompts_since_check=1)
    assert should_check(s, "X", T)
def test_pause_still_capped_by_minute():  # pause rule can't beat the cap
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
```

- [ ] **Step 2: Run** `cd python/claude-session-name && uv run pytest tests/test_policy.py -q` — Expected: FAIL (`ModuleNotFoundError: policy`).
- [ ] **Step 3: Implement `policy.py`** with the interfaces above. Order in `should_check`: user-named guard → minute cap → unnamed → 5th prompt → pause.
- [ ] **Step 4: Run** the same command — Expected: all pass.
- [ ] **Step 5: Commit** `git add python/claude-session-name && git commit -m "claude-session-name: when to check a session's name"`

### Task 2: Per-session state store

**Files:**
- Create: `python/claude-session-name/store.py`
- Test: `python/claude-session-name/tests/test_store.py`

**Interfaces:**
- Consumes: `policy.State`.
- Produces:
  - `state_dir(env: Mapping[str, str]) -> Path` — `$XDG_STATE_HOME/claude-session-name` if set and non-empty, else `$HOME/.local/state/claude-session-name`.
  - `valid_session_id(sid: object) -> bool` — non-empty `str` matching `^[A-Za-z0-9-]{1,100}$`.
  - `load(directory: Path, sid: str) -> State` — missing or unreadable/corrupt file → `State()`.
  - `save(directory: Path, sid: str, state: State) -> None` — creates the dir; writes `<sid>.json` atomically (temp file + `os.replace`).
  - `prune(directory: Path, now: float, max_age: float = 90 * 86400) -> None` — deletes `*.json` whose mtime is older than `max_age`; ignores errors.
  - `log_error(directory: Path, message: str) -> None` — appends a timestamped line to `directory / "hook.log"`; ignores errors.

- [ ] **Step 1: Write the failing tests** (use `tmp_path`)

```python
def test_state_dir_prefers_xdg(tmp_path):     assert state_dir({"XDG_STATE_HOME": "/x", "HOME": "/h"}) == Path("/x/claude-session-name")
def test_state_dir_defaults_under_home():     assert state_dir({"HOME": "/h", "XDG_STATE_HOME": ""}) == Path("/h/.local/state/claude-session-name")
def test_round_trip(tmp_path):
    save(tmp_path, "abc-1", State(3, 1.0, 2.0, "Name")); assert load(tmp_path, "abc-1") == State(3, 1.0, 2.0, "Name")
def test_missing_is_fresh(tmp_path):          assert load(tmp_path, "nope") == State()
def test_corrupt_is_fresh(tmp_path):
    (tmp_path / "bad.json").write_text("{not json"); assert load(tmp_path, "bad") == State()
def test_invalid_ids():                       assert not any(valid_session_id(s) for s in ["", "../x", "a/b", None, 5, "a" * 101])
def test_uuid_is_valid():                     assert valid_session_id("e8bdc418-8f88-482d-86c6-55a7a7082971")
def test_prune_drops_only_old(tmp_path):
    save(tmp_path, "old", State()); save(tmp_path, "new", State())
    os.utime(tmp_path / "old.json", (0, 0)); prune(tmp_path, now=91 * 86400)
    assert sorted(p.name for p in tmp_path.glob("*.json")) == ["new.json"]
def test_save_into_unwritable_dir_raises_oserror(tmp_path):  # the hook catches it (Task 4)
    (tmp_path / "f").write_text(""); with pytest.raises(OSError): save(tmp_path / "f", "x", State())
def test_log_error_appends(tmp_path):
    log_error(tmp_path, "one"); log_error(tmp_path, "two"); assert (tmp_path / "hook.log").read_text().count("\n") == 2
```

- [ ] **Step 2: Run** `uv run pytest tests/test_store.py -q` — Expected: FAIL (no `store`).
- [ ] **Step 3: Implement `store.py`** (state serialised with `dataclasses.asdict`; `load` ignores unknown keys).
- [ ] **Step 4: Run** — Expected: pass.
- [ ] **Step 5: Commit** `git commit -m "claude-session-name: per-session state"`

### Task 3: Client for the session's own inference service

**Files:**
- Create: `python/claude-session-name/client.py`
- Test: `python/claude-session-name/tests/test_client.py`

**Interfaces:**
- Produces:
  - `@dataclass class Endpoint: url: str; headers: dict[str, str]; model: str; ca_file: str | None`
  - `endpoint_from_env(env: Mapping[str, str]) -> Endpoint | None` — per Global Constraints; `url` is `<base without trailing />/v1/messages`; `ca_file` only if the path exists.
  - `build_body(current: str | None, prompt: str) -> dict` — `{"model": …}` is filled by `ask`; body has `max_tokens: 30` and one user message containing the current name (or `(none)`) and the prompt cut to `PROMPT_LIMIT = 2000` characters, asking for a 3–5 word name for what the session is about now, keeping the current name if it still fits (wording is the builder's).
  - `clean_name(text: str) -> str | None` — first non-empty line, stripped of whitespace and surrounding quotes/backticks/trailing full stop, cut to `NAME_LIMIT = 60` characters; empty → `None`.
  - `ask(endpoint: Endpoint, current: str | None, prompt: str, timeout: float = 2.0, urlopen=None) -> str | None` (`None` → `urllib.request.urlopen`, imported inside) — POSTs JSON, returns `clean_name` of `content[0].text`; raises on network/HTTP/parse errors (the hook catches).

- [ ] **Step 1: Write the failing tests**

```python
def test_token_wins_over_key():
    e = endpoint_from_env({"ANTHROPIC_AUTH_TOKEN": "t", "ANTHROPIC_API_KEY": "k"})
    assert e.headers["authorization"] == "Bearer t" and "x-api-key" not in e.headers
def test_key_alone():                assert endpoint_from_env({"ANTHROPIC_API_KEY": "k"}).headers["x-api-key"] == "k"
def test_no_credentials():           assert endpoint_from_env({}) is None
def test_default_url_and_model():
    e = endpoint_from_env({"ANTHROPIC_API_KEY": "k"})
    assert (e.url, e.model, e.headers["anthropic-version"]) == ("https://api.anthropic.com/v1/messages", "claude-haiku-5-5", "2023-06-01")
def test_gateway_url_trailing_slash_and_model():
    e = endpoint_from_env({"ANTHROPIC_AUTH_TOKEN": "t", "ANTHROPIC_BASE_URL": "https://gw.example/api/anthropic/",
                           "ANTHROPIC_DEFAULT_HAIKU_MODEL": "claude-haiku-4-5"})
    assert (e.url, e.model) == ("https://gw.example/api/anthropic/v1/messages", "claude-haiku-4-5")
def test_missing_ca_file_ignored():  assert endpoint_from_env({"ANTHROPIC_API_KEY": "k", "NODE_EXTRA_CA_CERTS": "/nope.crt"}).ca_file is None
def test_huge_prompt_is_cut():
    body = build_body(None, "x" * 50_000); assert len(json.dumps(body)) < 3000 and body["max_tokens"] == 30
def test_current_name_is_sent():     assert "Tab bar fix" in json.dumps(build_body("Tab bar fix", "hi"))
@pytest.mark.parametrize("raw,want", [('"Tab bar fix"', "Tab bar fix"), ("Tab bar fix.\nMore text", "Tab bar fix"),
                                      ("  `Picker rewrite`  ", "Picker rewrite"), ("", None), ("\n \n", None)])
def test_clean_name(raw, want):      assert clean_name(raw) == want
def test_clean_name_cut_to_60():     assert len(clean_name("word " * 40)) <= 60
def test_ask_posts_and_parses():
    seen = {}
    def fake(req, timeout, context=None):
        seen.update(url=req.full_url, headers=dict(req.header_items()), body=json.loads(req.data), timeout=timeout)
        return io.BytesIO(json.dumps({"content": [{"type": "text", "text": "Picker rewrite"}]}).encode())
    e = endpoint_from_env({"ANTHROPIC_AUTH_TOKEN": "t"})
    assert ask(e, None, "rewrite the picker", urlopen=fake) == "Picker rewrite"
    assert seen["timeout"] == 2.0 and seen["body"]["model"] == "claude-haiku-5-5" and seen["headers"]["Authorization"] == "Bearer t"
```

(`fake` returns a context manager: wrap `io.BytesIO` so `with urlopen(...) as r` works — `io.BytesIO` already is one.)

- [ ] **Step 2: Run** `uv run pytest tests/test_client.py -q` — Expected: FAIL.
- [ ] **Step 3: Implement `client.py`.** SSL: `ssl.create_default_context()`, then `load_verify_locations(ca_file)` when set (adds to, doesn't replace, the default store); pass as `context=`.
- [ ] **Step 4: Run** — Expected: pass.
- [ ] **Step 5: Commit** `git commit -m "claude-session-name: name a session through its own inference service"`

### Task 4: Hook entry point

**Files:**
- Create: `python/claude-session-name/hook.py`
- Test: `python/claude-session-name/tests/test_hook.py`

**Interfaces:**
- Consumes: Tasks 1–3.
- Produces:
  - `run(stdin_text: str, env: Mapping[str, str], now: float, ask=client.ask) -> str` — returns what to print (`""` or the JSON line `{"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "sessionTitle": NAME}}`). Flow: parse JSON → ignore unless `hook_event_name == "UserPromptSubmit"` and `valid_session_id` → `load` → `should_check` → if checking and `endpoint_from_env` gives one: `ask(endpoint, session_title, prompt)`; on exception `log_error` and treat as no name → `after_prompt(checked=<a call was attempted>, new_title=<name if it differs from session_title>)` → `save` (and `prune` when a check ran) → output only when the name differs from `session_title`. Any exception anywhere: `log_error` if possible, return `""`.
  - `main() -> None` — `print(run(sys.stdin.read(), os.environ, time.time()), end="")`, `sys.exit(0)`; no traceback ever reaches stderr. Script starts with `#!/usr/bin/env python3`.

- [ ] **Step 1: Write the failing tests** (`env = {"HOME": str(tmp_path), "ANTHROPIC_API_KEY": "k"}`; `ev(**kw)` builds the stdin JSON with `hook_event_name="UserPromptSubmit"`, `session_id="s-1"`, `prompt="fix the tab bar"`)

```python
def test_first_prompt_names_session(tmp_path):
    out = run(ev(), env, T, ask=lambda e, cur, p: "Tab bar fix")
    assert json.loads(out) == {"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "sessionTitle": "Tab bar fix"}}
def test_same_name_prints_nothing(tmp_path):
    run(ev(), env, T, ask=lambda *a: "Tab bar fix")
    assert run(ev(session_title="Tab bar fix"), env, T + 3000, ask=lambda *a: "Tab bar fix") == ""
def test_second_prompt_does_not_call(tmp_path):
    run(ev(), env, T, ask=lambda *a: "Tab bar fix")
    assert run(ev(session_title="Tab bar fix"), env, T + 70, ask=lambda *a: pytest.fail("called")) == ""
def test_user_name_never_touched(tmp_path):
    assert run(ev(session_title="Mine"), env, T, ask=lambda *a: pytest.fail("called")) == ""
def test_api_failure_prints_nothing_and_logs(tmp_path):
    def boom(*a): raise TimeoutError("slow")
    assert run(ev(), env, T, ask=boom) == ""
    assert "slow" in (tmp_path / ".local/state/claude-session-name/hook.log").read_text()
def test_no_credentials_no_call(tmp_path):
    assert run(ev(), {"HOME": str(tmp_path)}, T, ask=lambda *a: pytest.fail("called")) == ""
@pytest.mark.parametrize("stdin", ["not json", "{}", json.dumps({"hook_event_name": "UserPromptSubmit", "session_id": "../evil"}),
                                   json.dumps({"hook_event_name": "SessionStart", "session_id": "s-1"})])
def test_bad_input_prints_nothing(tmp_path, stdin):
    assert run(stdin, env, T, ask=lambda *a: pytest.fail("called")) == ""
    assert not (tmp_path / ".local/state/claude-session-name/../evil.json").exists()
def test_unwritable_state_dir_still_names(tmp_path):
    (tmp_path / ".local").write_text("")   # a file where the dir should be
    assert "Tab bar fix" in run(ev(), env, T, ask=lambda *a: "Tab bar fix")
def test_script_exits_zero_silently_on_garbage(tmp_path):
    r = subprocess.run([sys.executable, str(HOOK)], input="garbage", capture_output=True, text=True, env={"HOME": str(tmp_path)})
    assert (r.returncode, r.stdout, r.stderr) == (0, "", "")
```

- [ ] **Step 2: Run** `uv run pytest tests/test_hook.py -q` — Expected: FAIL.
- [ ] **Step 3: Implement `hook.py`.** Import `policy`, `store`, `client` at the top; `client` imports `ssl` and `urllib.request` inside the functions that use them, so the no-check path doesn't load them (`ask`'s default `urlopen=None` then means `urllib.request.urlopen`). A failed `save` is logged and the name still printed; the hook then has no record of it, so the next prompt treats it as the user's (rule 4) — accepted, since the state dir being unwritable is already broken.
- [ ] **Step 4: Run** the whole suite `uv run pytest -q` — Expected: all pass. Then time the no-check path: `echo '{"hook_event_name":"UserPromptSubmit","session_id":"x","session_title":"Mine"}' | (time python3 hook.py)` — Expected: well under 0.1 s.
- [ ] **Step 5: Commit** `git commit -m "claude-session-name: the UserPromptSubmit hook"`

### Task 5: Register the hook in every Claude config dir

**Files:**
- Modify: `config/install.zsh` (new section before the final `print`)
- Test: `config/install-tests.zsh`

**Interfaces:**
- Consumes: `python/claude-session-name/hook.py`.
- Produces: in each config dir's `settings.json`, `.hooks.UserPromptSubmit` contains exactly one entry `{"hooks": [{"type": "command", "command": "<python3 abs path> <ROOT>/python/claude-session-name/hook.py", "timeout": 5}]}`. Config dirs: `$HOME/.claude` and each `$HOME/.claude-*` directory holding `.claude.json` or `settings.json` (same rule as `kitty/focus_watcher.py` `config_dirs`). `<python3 abs path>` is `${commands[python3]}` at install time (the hook runs in Claude's environment, whose `PATH` may reach `/usr/bin/python3` 3.9 first).

Behaviour (messages in the script's existing `ok`/`edited`/`wrote`/`skipped` style):
- `settings.json` missing in a config dir → write `{"hooks": {"UserPromptSubmit": [ENTRY]}}`.
- Already has an entry whose command contains `claude-session-name/hook.py` equal to the wanted one → `ok`; a different one (repo moved, other python) → replace it.
- Otherwise append ENTRY, keeping every other key and hook; original kept as `settings.json.pre-hook`.
- `jq` can't read it → `skipped`, file untouched.

- [ ] **Step 1: Write the failing tests** in `config/install-tests.zsh`, set up before the existing install run: `$H/.claude/settings.json` = `{"model": "sonnet", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}`; `$H/.claude-k/.claude.json` = `{}` (no settings.json); `$H/.claude-backup/` empty (not a config dir).

```zsh
hook_cmd="${commands[python3]} $ROOT/python/claude-session-name/hook.py"
is 'naming hook added to ~/.claude'     "$(jq -r '.hooks.UserPromptSubmit[0].hooks[0].command' $H/.claude/settings.json)" $hook_cmd
is 'other settings kept'                "$(jq -r '.model + " " + .hooks.Stop[0].hooks[0].command' $H/.claude/settings.json)" 'sonnet say done'
is 'original kept as .pre-hook'         "$(jq -r .model $H/.claude/settings.json.pre-hook)" sonnet
is 'settings.json written in ~/.claude-k' "$(jq -r '.hooks.UserPromptSubmit[0].hooks[0].command' $H/.claude-k/settings.json)" $hook_cmd
is 'non-config dir left alone'          "$(ls -A $H/.claude-backup)" ''
# after the suite's second install run (out2):
is 'second run adds no duplicate'       "$(jq '.hooks.UserPromptSubmit | length' $H/.claude/settings.json)" 1
# a stale path is replaced
jq '.hooks.UserPromptSubmit[0].hooks[0].command = "python3 /old/claude-session-name/hook.py"' $H/.claude-k/settings.json > $T/s && mv $T/s $H/.claude-k/settings.json
HOME=$H XDG_CONFIG_HOME= zsh $ROOT/config/install.zsh > /dev/null 2>&1
is 'stale hook path replaced'           "$(jq -r '[.hooks.UserPromptSubmit[].hooks[0].command] | join(",")' $H/.claude-k/settings.json)" $hook_cmd
```

- [ ] **Step 2: Run** `zsh config/install-tests.zsh` — Expected: the new checks FAIL, the old ones PASS.
- [ ] **Step 3: Implement** the section in `config/install.zsh` with `jq` (`--indent 2`), following the micro `settings.json` block's pattern.
- [ ] **Step 4: Run** `zsh config/install-tests.zsh` — Expected: all PASS, exit 0.
- [ ] **Step 5: Commit** `git commit -m "install: register the session naming hook in each Claude config dir"`

### Task 6: Docs, live install and live check

**Files:**
- Modify: `docs/project-picker.md` ("Claude session names": a paragraph saying sessions are named by the hook — when it checks, the never-rename-yours rule, which service it calls and how it's billed, that hook-set names survive `--resume` and reach the tab bar — pointing at the spec); `CLAUDE.md` (add `(cd python/claude-session-name && uv run pytest)` to Running Tests with a one-line description; mention `python/claude-session-name/` in the project-picker architecture bullet); `.claude/skills/install-scripts/SKILL.md` (that `config/install.zsh` registers the hook in every config dir, and to re-run it after moving the repo); `zsh/bin/save-session` (the comment above the `awk` call: `agent_title` is kept on purpose — the resumed session's own name until Claude sets the title; `agent_state` and `seen_at` are dropped).

- [ ] **Step 1: Make the doc and comment edits.**
- [ ] **Step 2: Run every suite in `CLAUDE.md`'s Running Tests that this touches** — `(cd python/claude-session-name && uv run pytest -q)`, `zsh config/install-tests.zsh`, `zsh functions/window-tests.zsh` (save-session) — Expected: all pass.
- [ ] **Step 3: Commit** `git commit -m "docs: sessions named by the naming hook"`
- [ ] **Step 4: Live install (ask the user first — it edits `~/.claude/settings.json` and `~/.claude-k/settings.json`):** `zsh config/install.zsh` — Expected: `edited`/`wrote` lines for both config dirs.
- [ ] **Step 5: Live check, both config dirs:** in a new kitty tab (`kitten @ launch --type=tab --keep-focus --cwd=<repo>`), start `claude` and send a prompt; within a few seconds `kitten @ ls` shows the window's `user_vars.agent_title` set to a short name. Repeat with `claudek` (via `zsh -ic`, since it's an alias) — Expected: named through the gateway; `~/.local/state/claude-session-name/hook.log` has no new errors. `/exit` and close the tab.
