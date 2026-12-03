# Claude Code lookups for kitty windows running `claude`, from supported
# interfaces only: the marker for a window's agent state, and the live sessions
# `claude agents --json` lists. Sourced by zsh/bin/window-list, zsh/bin/sw-preview
# and zsh/bin/save-session. The state and the title are not looked up here:
# kitty/focus_watcher.py publishes them as the window's `agent_state` and
# `agent_title` user vars (the state from Claude Code's own OSC 7501 status, the
# title from the one Claude Code gives the window).

# Prints `PID<TAB>SESSION_ID<TAB>CONFIG_DIR` for each live Claude Code session
# that has a pid (background jobs have none), from the supported
# `claude agents --json`. It lists one config dir's sessions at a time — a
# `claude` started with CLAUDE_CONFIG_DIR=~/.claude-k (a separate work profile)
# is only listed by a call with that set — so it is run for ~/.claude and every
# ~/.claude-* config dir, and CONFIG_DIR says which call listed the session. A
# failed call, or output that isn't JSON, lists nothing.
_claude_agents() {
  local dir
  for dir in ~/.claude(N/) ~/.claude-*(N/); do
    # only a dir Claude Code has used: `claude agents` writes its own files into
    # the one it is pointed at, so a ~/.claude-* backup is left alone
    [[ -e $dir/.claude.json || -e $dir/settings.json ]] || continue
    CLAUDE_CONFIG_DIR=$dir claude agents --json 2>/dev/null </dev/null |
      jq -r --arg dir $dir '.[]? | select(.pid | type == "number") | "\(.pid)\t\(.sessionId // "")\t\($dir)"' 2>/dev/null
  done
}

# The one-character state column the pickers start a window's row with: a
# coloured marker for a `claude` window's agent_state (as kitty/tab_bar.py draws
# them), a blank for an idle one, one idle with background work running, and for
# every other window, so labels stay aligned.
_claude_session_marker() {
  case $1 in
    blocked) print -rn -- $'\033[1;31m!\033[0m' ;;
    error)   print -rn -- $'\033[1;31m✗\033[0m' ;;
    working) print -rn -- $'\033[33m…\033[0m' ;;
    'done')  print -rn -- $'\033[1;32m✓\033[0m' ;;
    *)       print -rn -- ' ' ;;
  esac
}
