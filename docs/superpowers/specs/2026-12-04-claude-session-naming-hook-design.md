# Claude Code names its own sessions — design

## Intent

Many kitty windows running Claude Code show only the word `claude` in the tab
bar and the pickers (`window`, `next-agent`, `tidy-windows`), because the
session has no title. The user wants each session's name to say **what the
session is about, so sessions can be told apart** — above all several
Claude windows in one project tab (tabs are per project).

The name must come from Claude Code itself through its documented
interfaces, not be a proxy we invent (project name, slug, session id). The
earlier decisions stand: no reads of transcripts or
`~/.claude*/sessions/*.json` (see
`docs/superpowers/specs/2026-12-03-claude-session-lookup-design.md`).

## What we know (verified 2026-12-04, Claude Code 2.1.336)

- Claude Code's own generated titles are lost on `--resume`: a restored
  window shows Claude's placeholder until you next prompt it. Of 10 open
  Claude windows, 7 showed `claude` for this reason. Sessions also went
  unnamed before restarts; 8 of the 10 were `claudek` sessions, which run
  with `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` — plausibly why Claude
  didn't title them (not confirmed).
- A hook can name the session: `UserPromptSubmit` and `SessionStart` may
  return `hookSpecificOutput.sessionTitle`, "the same effect as `/rename`"
  ([hooks reference](https://code.claude.com/docs/en/hooks)). Hook input
  carries `session_title` only when a custom name is set (`--name`,
  `/rename`, a hook).
- Spike (throwaway, `UserPromptSubmit` hook calling the Messages API):
  - the name appears in Claude's prompt bar, the window title, and
    `claude agents --json` `name` at once;
  - Claude's own titling did not overwrite it, idle or on later prompts;
  - a later `sessionTitle` renames it;
  - it survives `--resume`: back in the prompt bar, in `agents --json`, in
    the hook's input, and — resumed from a shell prompt, as `save-session`
    restores — in the watcher's `agent_title` and so the tab bar, within
    seconds, before any prompt;
  - the API call took ~0.5 s (`claude -p --model haiku`: ~2.3 s).

So a hook-set name fixes both the restart gap and the never-named gap, and
nothing downstream (watcher, tab bar, pickers, `save-session`) needs to
change.

## Goals

- Every Claude Code session, in both config dirs (`~/.claude`,
  `~/.claude-k`), gets a short name on its first prompt.
- The name follows what the session is doing now, without being checked on
  every prompt.
- Names survive kitty restarts (comes free with a hook-set name).
- The hook never holds up or breaks a prompt.

## Non-goals

- Changing the watcher, tab bar, pickers or `save-session` behaviour.
- Naming sessions that are never prompted again (e.g. windows already
  showing `claude` get named on their next prompt, not before).
- Reading transcripts or other internal Claude Code state.

## Anti-goals

- Renaming a session the user named themselves (`--name`, `/rename`).
- Name churn: a name that changes every prompt is as useless as none.
- Noticeable prompt latency, or a failing hook surfacing errors in Claude.
- More than one model call a minute per session through the gateway.

## Approaches considered

- **A. Naming hook, checked now and then (chosen).** A `UserPromptSubmit`
  hook decides whether to check; when it does, a small model gets the
  current name and the new prompt and either keeps the name or gives a new
  one, returned as `sessionTitle`. Follows the work; survives restarts; one
  fast call on some prompts.
- **B. Make Claude's own titles stick.** The hook copies Claude's generated
  title (read from the kitty window title) into `sessionTitle`. Rejected:
  Claude rarely titles (see above), and once a custom name is set Claude
  stops updating it, so it wouldn't follow the work.
- **C. Keep names through restarts only.** `save-session` relaunches with
  `--name <last title>`. Rejected: leaves the never-named half, and the
  spike showed hook-set names already survive restarts.

## Design

### When to check (all per session)

1. **First prompt** with no `session_title`: check (name the session).
2. Afterwards check on **every 5th prompt** since the last check, or on the
   **first prompt after a pause of 30 minutes or more**.
3. **Never more than one check a minute**, whatever 1–2 say (user's limit,
   mainly for the `~/.claude-k` gateway; applied everywhere for simplicity).
4. **Never touch a name the user set**: if `session_title` is set and isn't
   the name the hook last set for this session, stop checking that session
   (my call — protects `--name`, `/rename`, demo chapter 3).

A check sends the model the current name (or none) and the prompt, asking
for a 3–5 word name for what the session is about now and to keep the
current name if it still fits. If the answer equals the current name,
output nothing.

### Per-session state

A small JSON file per session id (prompt count since last check, time of
last check, last prompt time, name the hook last set) under
`${XDG_STATE_HOME:-~/.local/state}/claude-session-name/` (my call). The
session id stays the same across `--resume` (seen in the spike). Files
untouched for 90 days are pruned (my call). With no state file, a
`session_title` counts as the user's and is left alone (rule 4) — safe, and
only a session resumed after 90 days is affected.

### Using the session's own inference service

Hooks inherit Claude's environment, so the hook reaches the model the same
way that Claude Code session does:

- `ANTHROPIC_BASE_URL` if set (the `claudek` gateway), else the public API;
- `ANTHROPIC_AUTH_TOKEN` as a bearer token if set, else `ANTHROPIC_API_KEY`
  (`x-api-key`); with neither, do nothing. The token must win: `claudek`
  sessions have both set, and the gateway rejects the public key
  (`claude -p`, which prefers the key, got `403 Invalid user token`);
- `NODE_EXTRA_CA_CERTS` added to the trusted CAs (Python doesn't read it);
- the small model from `ANTHROPIC_DEFAULT_HAIKU_MODEL` if set, else
  `claude-haiku-5-5`.

`CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` does not stop the hook: the user
accepted the call at once a minute at most.

Verified 2026-12-04: the `claudek` gateway (bearer token, company CA) lists
its models at `/v1/models` and answered Messages calls for
`claude-haiku-4-5`, `claude-haiku-4-5-20251001` and `claude-haiku-5-5`.

Billing (user's decision): plain `claude` sessions run on the user's
claude.ai login, which a hook can't use; their naming calls are billed to
`ANTHROPIC_API_KEY` (exported in `~/.zshenv`, also used by `tidy-windows`).
That's accepted.

### Failure and speed

- A check is synchronous (my call): the session is named on its first
  prompt, at ~0.5 s on roughly one prompt in five. Request timeout 2 s
  (my call). Naming one prompt late from a detached check was rejected as
  not worth the extra machinery.
- Any error, timeout or missing credentials: output nothing, exit 0. Errors go to a log file, not to Claude.
- The common no-check path must be fast (well under 100 ms): plain
  `python3`, standard library only (spike: `urllib`), no `uv`/SDK start-up.

### Where it lives and how it's installed

- Code in `python/claude-session-name/` (hook script + pytest suite),
  following `python/tidy-windows-advise`. Logic (when to check, state,
  request building, env handling) is testable without the network.
- Registered as a `UserPromptSubmit` command hook in both
  `~/.claude/settings.json` and `~/.claude-k/settings.json`, added by the
  install step (see the `install-scripts` skill) without disturbing their
  other settings, and idempotently.
- Docs: `docs/project-picker.md` (how names come about), `CLAUDE.md` test
  list, the install skill.
- `zsh/bin/save-session`: correct the comment that says the watcher's user
  vars are dropped — `agent_title` is kept, deliberately (the right name for
  the resumed session until Claude sets the title). No behaviour change.

## Left to the builder

- Exact model prompt wording and name length cap.
- State file format.
- How `NODE_EXTRA_CA_CERTS` is combined with the default CA bundle.
- Log location.
