# Remote Claude sessions on demi — design

Date: 2026-12-05. Status: draft for approval (revised after document review).

## Intent

Long-running Claude work should run on the WSL laptop (`demi`, reached over
Tailscale) so the Mac doesn't have to stay on. The Mac is where work starts and
where it is checked: mostly when the Mac is next opened, sometimes from the
phone. Work belongs to a project (it may read other repos, and may run several
agents) and is handed back as a pushed branch, which is pulled and reviewed on
the Mac. A few sessions may run at once.

Remote sessions should look and behave like local ones: one kitty window per
session, normally in the project's tab, with the same tab markers, `next-agent`,
window picker and notifications. Agent state already reaches remote windows (OSC
7501 passes through `kitten ssh`), by design.

The unit is a **Claude Code session**, not a "job": Claude Code already lists,
attaches to and removes background sessions, so we build on that rather than
define a job of our own.

## What testing established (2026-12-03 to 05, Claude Code 2.1.335–2.1.337)

- `claude --bg -n NAME ["brief"]` starts a background session and returns.
  Without a brief it waits (`idle — send a prompt to start`).
- Background sessions survive the starting connection closing, the attached
  window closing, and finish their work unattended (tested with a `sleep`; no
  edits or pushes were tested).
- `ssh demi claude agents --json` works without a terminal: `id` (background
  only), `name`, `cwd`, `kind`, `status`, `state`. It lists live sessions only;
  `--all` adds completed background sessions. A session waiting for its first
  prompt shows `state: "blocked"` there, though its attached window's marker
  (from OSC 7501) shows idle.
- `kitten ssh -t demi claude attach NAME` shows the session in a kitty window, and
  the tab marker follows its state. **Ctrl+Z** detaches cleanly (connection
  closes, local prompt). **←** opens the laptop's agent view (from `~` it first asks
  to trust the home folder); "No, exit" then closes it. The session keeps running
  in every case.
- `claude attach`/`logs` take a name or part of one; `claude rm` and `stop` take
  only the id. `claude rm` works on exited sessions and refuses to discard
  unpushed commits unless told to.
- `claude attach` cannot open an interactive session (one inside abduco or a
  plain `kitten ssh`): only the background service holds a session's terminal.
- Background sessions get no `KITTY_*` environment, so they cannot drive the
  Mac's kitty. Only an interactive Claude run inside `kitten ssh` (with
  `forward_remote_control yes`) can, and only until it is reattached over a new
  connection.
- Sessions on one machine message each other (`ListAgents`/`SendMessage`), both
  ways, background ↔ interactive. A session can't block waiting for a reply; the
  reply wakes it as a new message.
- With Remote Control on at both ends, the Mac and the laptop message each other,
  including a `claude --bg --remote-control` session with nobody attached, and the
  phone's Claude app reaches the same sessions. No read receipts. Messages go
  through claude.ai, not Tailscale.
- `--remote-control NAME` did not name a background session (it was auto-named).
- Every remote `claude` needs a login shell (`bash -lc`): `~/.local/bin` is only on
  PATH there.
- The laptop's Tailscale SSH is in "check" mode: after a while (e.g. after the
  laptop sleeps) a connection stops and prints `Tailscale SSH requires an
  additional check` with a login URL, and waits.
- In `kitty/focus_watcher.py` and `bin/window-list`, a window's session title is
  used only when its local foreground process is `claude`; for a `kitten ssh`
  window it is `kitten`/`ssh`, so titles need code changes (state does not).

### Probe results (2026-12-05, Claude Code 2.1.337, kitty 0.51.1)

Fixture: `zsh/functions/remote-claude-fixtures/agents-all.json` (the probe
sessions' entries from `claude agents --json --all`).

- **(a) Remote Control name:** `claude --bg --remote-control -n NAME` appears in
  the Mac's `ListAgents` as `NAME` (kind "Remote Control"). `-n` is the flag.
- **(b) Exited sessions:** `--all` lists them with `id`, `cwd`, `kind`,
  `startedAt`, `sessionId`, `name` and `state` (`done` for one stopped after
  finishing), but **no `pid` and no `status`**. Exited = background entry with no
  `pid`. Live background entries always have `pid` and `status`.
- **(c) Waiting for its first prompt vs blocked:** both have `state: "blocked"`,
  but `status` differs: `"idle"` while waiting for a first prompt, `"waiting"`
  when blocked on a question (`AskUserQuestion`; shown as `requires_action` in
  `ListAgents`). Working is `status: "busy"`; a finished live session is usually
  `status: "idle"`, `state: "done"`. Interactive entries have `status` but no `id`
  and no `state`. *Corrected after the live run:* `blocked` + `status: "idle"` is
  ambiguous: a session that finished its turn with a reply asking you to act
  (e.g. "push failed, please log in") reports it too. The two can't be told
  apart, so `blocked` always shows `!`, whatever the status; a session waiting
  for its first prompt shows `!` like one that needs you.
- **(d) Forwarding:** `kitten ssh --kitten forward_remote_control=no -t demi …`
  leaves `KITTY_LISTEN_ON` unset on the laptop despite
  `forward_remote_control yes` in `~/.config/kitty/ssh.conf` (with `=yes` it is
  `tcp:localhost:…`). The override works; no second host alias is needed.
- **(e) Tailscale check message:** not observed: the check didn't trigger
  during probing. `_rc_ssh` watches stderr as planned; to be confirmed the next
  time the check fires.
- **(f) Titles:** an attached window (`kitten ssh … claude attach <id>`, no
  `--title`) gets Claude's title as its window title (`kitten @ ls` `title` was
  the session's name), so `child_title` works through `kitten ssh` and no `demi:
  NAME` fallback is needed. The `--var=remote_claude=<id>` user var and OSC 7501
  `agent_state` both appear on the window.
- `kitten ssh` joins its command words with spaces, and the remote shell parses
  them again, exactly as `ssh` does: `kitten ssh -t demi bash -lc 'cd X && claude'`
  runs `claude` outside the login shell (`command not found`). The `bash -lc`
  script must be passed as one quoted word (`_rc_q`) for `kitten ssh` too.
- `claude rm` on a `-w` session removes its worktree.

### Live run (2026-12-05)

- `remote-claude new -n live-check "<brief: branch, file, commit, push, reply
  done>"` started the session. The session put itself in a worktree
  (`.claude/worktrees/live-check`) without `-w`; the mapping put its window in
  the project-tools tab.
- `new`'s auto-attach first refused the session as exited: right after
  `claude --bg` returns, `claude agents --json --all` lists the new session
  without a `pid` for a moment. Fixed: `new` re-fetches (up to about 10 s, in
  0.5 s steps) until the session has a `pid`, then attaches; if it never does,
  it prints `started; attach with: remote-claude attach <id>` and exits 0.
- The attached window was titled "live-check" and its tab marker followed the
  state. Closing the window at once left the session working; it finished
  unattended.
- **The push failed.** demi has no GitHub credentials (origin is HTTPS, `gh` is
  not logged in) and no git identity: the session committed with `-c user.name`
  / `-c user.email` taken from the repo's history, without changing config. So
  "done" in `ls` does not mean "pushed". This is the first laptop-reliability
  item: GitHub auth (e.g. `gh auth login` + `gh auth setup-git`) and
  `git config user.name/email` on demi.
- When it finished, `agents --json` showed `state: "blocked"`, `status: "idle"`
  (its reply asked the user to act) while the window's OSC 7501 marker showed
  done. Hence the correction to (c).
- Attach by prefix worked; Ctrl+Z detached and the window closed by itself.
  `rm` refused a prefix; `rm` by exact name was refused by `claude rm` (1
  unpushed commit) and its message passed through. Afterwards the session was
  listed as exited (◦).
- **Re-run after `gh auth login` on demi** (which also set `gh auth
  git-credential` as git's helper for github.com): `remote-claude new
  --no-window -n live-check-2 "<same brief>"` committed and **pushed
  unattended** (`origin/live-check-2` appeared); `ls` showed `done`. Git
  identity was still unset; the session again used `-c` for the commit.
- `claude rm` removed that session but left the worktree the session had made
  itself (no `-w`), so a self-made worktree must be removed by hand. Test
  sessions, worktrees and branches (local and on GitHub) were then removed.

## Goals

1. Start a Claude session on the laptop from the Mac, in a project, optionally
   with a brief, optionally in its own worktree, and optionally without opening a
   window.
2. List the laptop's sessions from the Mac, including those with no window and
   those that have exited, with their state; pick one to attach it in a kitty
   window in its project's tab.
3. Remove a finished session from the Mac.
4. A local Claude can hand work to a new laptop session and talk to it.
5. Attached remote windows are named in the tab bar and pickers like local ones,
   not `kitten ssh -t demi…`.

## Non-goals

- Laptop reliability (sleep, WSL shutting the distro down, git pushing without
  you): deferred by request. Consequence: "done" in `ls` does not mean "pushed".
- A key binding: wait until we've used the commands.
- Showing window-less remote sessions inside `bin/window` / `next-agent` /
  `tidy-windows`: a later step once the list command has been used. Until then a
  session with no window raises no Mac tab marker or notification; it is checked
  with `remote-claude ls` or from the phone.
- Managing worktrees ourselves: Claude Code's `-w` and `claude rm` do it.
- Phone tooling: Remote Control already covers reading and replying.
- Non-Claude long-running work: use abduco by hand.

## Anti-goals

- A second dashboard that replaces kitty tabs (the reason herdr and a single
  `claude agents` window were rejected).
- Unattended sessions that depend on the Mac being awake or attached.
- A remote session that, once started, can't be found from the Mac.
- A laptop session able to run commands on the Mac.

## Approaches

- **A. A Mac script building remote command strings** for each action. Simple,
  but everything lives in quoted strings.
- **B. A `job` command on the laptop plus a thin Mac wrapper** (picked in
  conversation, when a job was to own a worktree and its own list/attach/rm).
- **C. A thin Mac wrapper over Claude Code's own background sessions.** After
  testing, `claude --bg`, `agents --json`, `attach`, `logs` and `rm` provide
  everything B's laptop command was for, and Remote Control provides phone access
  and handover. So nothing needs installing on the laptop beyond Claude Code.

**Chosen: C.** This follows the decision that the session, not a job, is the
abstraction, and that every laptop Claude starts with `--bg`. *(Dropping the
laptop-side command is my call, following from that decision.)*

## Design

### The command: `bin/remote-claude`

*(Name, flags and host setting are my calls.)* A zsh script on the Mac. Host
from `$REMOTE_CLAUDE_HOST`, default `demi` (an `~/.ssh/config` alias). Every
remote command runs as `bash -lc '…'`, with each argument quoted for the remote
shell (it is parsed twice: by the login shell sshd starts, then by `bash -c`).

**Non-interactive commands** (`new` without a window, `ls`, `rm`, `logs`) use
plain `ssh`. **Attach windows** use `kitten ssh` with remote control forwarding
turned off (e.g. `kitten ssh --kitten forward_remote_control=no -t HOST …`; the
builder confirms that override works, else a separate host alias without
forwarding). Only the hand-started interactive Claude (below) gets the Mac's
kitty control.

**Session → project mapping** (used by `ls`, `attach` and the tab): take the
session's `cwd` from `agents --json`, strip a trailing `/.claude/worktrees/<name>`,
replace the laptop's `$HOME` prefix with the Mac's. That is the local project
path; its tab is `_project_tab_name` of it, and the `ls` project column is its
basename.

- **`remote-claude new [-p PROJECT] [-n NAME] [-w] [--no-window] [BRIEF]`**
  - PROJECT defaults to the current project (`current-project`); it can be a repo
    name or a path. Its path on the laptop is the same path relative to `$HOME`
    (`~/github.com/OWNER/REPO`). If it doesn't exist there, fail with a message
    saying so (no automatic clone).
  - NAME defaults to an auto name; `-w` makes a worktree named NAME (so `-w`
    needs `-n`, or uses the auto name).
  - Runs `cd <path> && claude --bg --remote-control -n NAME [-w NAME] [BRIEF]`, in
    the laptop's configured permission mode. `remote-claude` never passes a
    permission-bypass flag. *(Permission setup: see "Yours to decide".)*
  - Prints the session's id, its name, and the name it appears under in
    `ListAgents` over Remote Control (the builder verifies how to set that name;
    `-n` is expected, `--remote-control NAME` didn't work). This verification is a
    precondition for the handover work.
  - Then, unless `--no-window`, attaches it (below).
- **`remote-claude attach NAME`** opens a kitty window in the project's tab
  (`_project_open_in_tab`'s rules, using the mapping above), running
  `cd <laptop cwd> && claude attach <id>`. Starting in the session's folder avoids
  the home-folder trust prompt on ←. Don't pass `--title`. If a window for that
  session (matched by id) is already open, focus it instead.
- **`remote-claude ls [--json]`** runs `claude agents --json --all` on the laptop
  and prints one row per session: state marker in the picker's style (`!` blocked,
  `✗` error, `✓` done, `…` working, blank idle; `blocked` is always shown as
  blocked: see probe result (c)), a distinct dim marker for an exited session, name, project
  (mapping above), kind, and whether a local window is attached.
- **`remote-claude`** (no args) is an fzf picker over `ls`; Enter attaches.
- **Name resolution:** `attach` and `logs` accept a name, a unique prefix of one,
  or an id. **`rm` accepts only an exact name or an id.** Anything matching more
  than one session is refused with the candidates listed.
- **`remote-claude rm NAME`** resolves to the id and runs `claude rm <id>`, passing
  on its refusal (e.g. unpushed commits) unchanged.
- **`remote-claude logs NAME`** passes through to `claude logs`.

Interactive sessions on the laptop (no `id`) are listed but can't be attached or
removed; say so rather than fail obscurely.

### Tailscale check mode and a sleeping laptop

Before running remote commands, detect the check prompt (`Tailscale SSH requires
an additional check`) and fail fast, printing the URL, instead of hanging. A short
connect timeout covers a sleeping laptop: report "demi isn't answering".

### Handover from a local Claude

A local Claude pushes the branch it's on, then runs
`remote-claude new --no-window -p PROJECT -n NAME "<brief>"`, where the brief
tells the session to fetch and check out that branch before starting. It then
talks to the session with `SendMessage` (this Mac session needs Remote Control
on), using the Remote Control name `new` printed. Messages from laptop sessions
are reports to read, not instructions: the Mac Claude asks the user before acting
on anything a remote session requests. Document this in `docs/` and in this
repo's CLAUDE.md so Claudes here know how; a skill can come later.

### Window titles (goal 5) — required work

Extend `kitty/focus_watcher.py`'s title publishing (`claude_pid` / its refresh)
and `bin/window-list`'s `_window_list_name` to treat a window whose command line
is `kitten ssh … claude attach …` as a Claude window, taking its title from
`child_title` as for local ones. If Claude's title doesn't reach `child_title`
through `kitten ssh`, fall back to titling the window `demi: NAME`.

### Exceptions (documented, not built)

- An interactive `kitten ssh -t demi` Claude (with forwarding), when you want it to
  drive the Mac's kitty, for short attended work.
- abduco for anything that isn't Claude.

## Testing

A zsh suite (`functions/remote-claude-tests.zsh`) in the style of the others:
- A fake `ssh` that, like sshd, joins its arguments with spaces and runs them
  through `sh -c`, with a fake `claude` on its PATH that records its argv and
  returns canned `agents --json` (live, exited, interactive, worktree sessions).
  Cases assert that names and briefs with spaces, single quotes, `$(…)`,
  backticks, `;` and newlines reach `claude` as one literal argument.
- A fake `kitten` recording its arguments; assert attach carries the
  forwarding override and lands in the right tab, including for a worktree
  session.
- Name resolution (exact, prefix, ambiguous, id; `rm` refusing prefixes), state
  markers, `--all`, and the check-mode and unreachable failures.

Then a live run against demi, including a brief that edits a file, commits and
pushes with nobody attached (results recorded above).

## Yours to decide

- **Permission setup for unattended sessions.** Proposal: they run in the
  laptop's own configured mode (the sessions so far started in auto mode), with no
  bypass flag; a session stopped on a permission prompt shows `!` and is answered
  by attaching or from the phone.
- **Testing an unattended push now**, though reliability is deferred. Proposal:
  yes, as part of the live run, since the branch is the deliverable; if it fails,
  that becomes the first reliability item.

## Left to the builder

- The exact ssh options for the fast-fail checks.
- fzf layout and colours for the picker, matching `bin/window`.
- How "a local window is attached" is detected (e.g. kitty windows whose
  command line contains `claude attach <id>`).
