#!/usr/bin/env bats
# Tests for the background scan path (_zpun_main_deferred + _zpun_precmd_nag).

load helpers

setup()    { setup_env ; }
teardown() { teardown_env ; }

# ---------------------------------------------------------------------------
# Helpers used only in this file
# ---------------------------------------------------------------------------

# _wait_pending — zsh snippet that polls until the pending file appears (up to
# 5 s). Paste inline inside run_plugin_zsh calls.
_WAIT_PENDING='
  local _p=$(_zpun_pending_path)
  integer _i=0
  while [[ ! -e $_p ]] && (( _i++ < 50 )); do sleep 0.1; done
'

# _wait_stamp — same but for the rate-limit stamp (written after the pending
# file, so useful when we need to verify the stamp was actually set).
_WAIT_STAMP='
  local _s=$(_zpun_rate_limit_stamp_path)
  integer _i=0
  while [[ ! -e $_s ]] && (( _i++ < 50 )); do sleep 0.1; done
'

# _DEAD_PID — zsh snippet: set dead_pid to a PID no process holds.
_DEAD_PID='
  integer dead_pid=99000
  while kill -0 $dead_pid 2>/dev/null; do (( dead_pid++ )); done
'

# ---------------------------------------------------------------------------
# Background subshell: pending file content
# ---------------------------------------------------------------------------

@test "background scan writes 'ok' when no updates found" {
  ZPUN_FIXTURE_BREW=empty ZPUN_FIXTURE_NPM=empty ZPUN_FIXTURE_PNPM=empty ZPUN_FIXTURE_BUN=empty ZPUN_FIXTURE_UV=empty ZPUN_FIXTURE_CARGO=empty \
    run run_plugin_zsh "
      _zpun_should_run() { return 0 }
      _zpun_main_deferred
      ${_WAIT_PENDING}
      cat \$(_zpun_pending_path)
    "
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "background scan writes TSV lines when updates are available" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    _zpun_main_deferred
    ${_WAIT_PENDING}
    cat \$(_zpun_pending_path)
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *$'brew\tgh\t2.60.0\t2.62.0'* ]] || return 1
  [[ "$output" == *$'npm\tpnpm\t9.0.0\t9.5.1'* ]] || return 1
}

# Regression: if the mv that finalizes the pending file fails silently (e.g.
# read-only XDG_STATE_HOME or ENOSPC), the EXIT trap must still write the 'err'
# sentinel so _zpun_precmd_nag has a "done" signal and can deregister itself.
# Pre-fix code cleared the trap before exit (`trap - INT TERM EXIT`), so a
# silent mv failure left no pending file and the precmd hook polled forever.
@test "background scan writes 'err' when mv fails silently (trap is the exit invariant)" {
  ZPUN_FIXTURE_BREW=empty ZPUN_FIXTURE_NPM=empty ZPUN_FIXTURE_PNPM=empty ZPUN_FIXTURE_BUN=empty ZPUN_FIXTURE_UV=empty ZPUN_FIXTURE_CARGO=empty \
    run run_plugin_zsh "
      _zpun_should_run() { return 0 }
      # zsh subshells inherit function definitions, so this overrides the mv
      # call inside the background subshell launched by _zpun_main_deferred.
      mv() { return 1 }
      _zpun_main_deferred
      ${_WAIT_PENDING}
      cat \$(_zpun_pending_path)
    "
  [ "$status" -eq 0 ]
  [ "$output" = "err" ]
}

# ---------------------------------------------------------------------------
# Background subshell: rate-limit housekeeping
# ---------------------------------------------------------------------------

@test "background scan stamps the rate limit on completion" {
  ZPUN_FIXTURE_BREW=empty ZPUN_FIXTURE_NPM=empty ZPUN_FIXTURE_PNPM=empty ZPUN_FIXTURE_BUN=empty ZPUN_FIXTURE_UV=empty ZPUN_FIXTURE_CARGO=empty \
    run run_plugin_zsh "
      _zpun_should_run() { return 0 }
      _zpun_main_deferred
      ${_WAIT_STAMP}
      _zpun_rate_limit_is_due && echo DUE || echo NOT_DUE
    "
  [ "$status" -eq 0 ]
  [[ "$output" == *"NOT_DUE"* ]] || return 1
}

@test "background scan releases the lock on completion" {
  ZPUN_FIXTURE_BREW=empty ZPUN_FIXTURE_NPM=empty ZPUN_FIXTURE_PNPM=empty ZPUN_FIXTURE_BUN=empty ZPUN_FIXTURE_UV=empty ZPUN_FIXTURE_CARGO=empty \
    run run_plugin_zsh "
      _zpun_should_run() { return 0 }
      _zpun_main_deferred
      ${_WAIT_PENDING}
      # Released after the result is published, so allow it a moment.
      integer _l=0
      while [[ -d \$(_zpun_rate_limit_lock_path) ]] && (( _l++ < 50 )); do sleep 0.1; done
      _zpun_rate_limit_acquire_lock && echo LOCK_FREE || echo LOCK_HELD
    "
  [ "$status" -eq 0 ]
  [[ "$output" == *"LOCK_FREE"* ]] || return 1
}

# ---------------------------------------------------------------------------
# Background subshell: teardown after the result is published. A shell can
# consume the result, and another can start its own scan, before the worker
# has finished exiting.
# ---------------------------------------------------------------------------

# _WAIT_WORKER — zsh snippet: wait (up to 5 s) for the scan launched last to
# exit, and fail the test if it doesn't: what it leaves behind isn't settled.
_WAIT_WORKER='
  integer _w=0
  while kill -0 $! 2>/dev/null; do
    (( _w++ < 50 )) || { echo WORKER_STILL_RUNNING; exit 1 }
    sleep 0.1
  done
'

@test "background scan: a consumed result does not come back as err" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    local dir=\$(_zpun_state_dir)
    # Runs right after the result is published: hold the worker there, though
    # not forever: it has this test's output open, so bats would wait for it.
    _zpun_rate_limit_stamp() {
      integer n=0
      while [[ ! -e \$dir/go ]] && (( n++ < 200 )); do sleep 0.05; done
    }
    _zpun_main_deferred
    ${_WAIT_PENDING}
    rm \$_p
    touch \$dir/go
    ${_WAIT_WORKER}
    [[ -e \$_p ]] && echo \"CAME_BACK:\$(<\$_p)\" || echo STAYED_GONE
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"STAYED_GONE"* ]] || return 1
}

@test "background scan: a finishing worker leaves another shell's lock alone" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    local dir=\$(_zpun_state_dir)
    functions -c _zpun_rate_limit_release_lock _real_release
    # Another shell takes the lock the moment it is free.
    _zpun_rate_limit_release_lock() {
      _real_release
      [[ -e \$dir/retaken ]] && return
      touch \$dir/retaken
      _zpun_rate_limit_acquire_lock
    }
    _zpun_main_deferred
    ${_WAIT_WORKER}
    [[ -e \$dir/retaken ]] && echo RETAKEN
    [[ -d \$(_zpun_rate_limit_lock_path) ]] && echo LOCK_HELD || echo LOCK_STOLEN
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"RETAKEN"* ]] || return 1
  [[ "$output" == *"LOCK_HELD"* ]] || return 1
}

# Without `timeout` installed a scan has no time limit, so it can outlive the
# 5-minute stale limit and lose its lock to another shell.
@test "background scan: one that ran past the stale limit leaves the next owner's lock alone" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    local dir=\$(_zpun_state_dir)
    _zpun_collect_outdated() {
      integer n=0
      while [[ ! -e \$dir/go ]] && (( n++ < 200 )); do sleep 0.05; done
    }
    _zpun_main_deferred
    touch -t 202001010000 \$dir/lock.d
    ( _zpun_rate_limit_acquire_lock && echo OTHER_GOT )
    touch \$dir/go
    ${_WAIT_WORKER}
    [[ -d \$dir/lock.d ]] && echo LOCK_HELD || echo LOCK_STOLEN
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"OTHER_GOT"* ]] || return 1
  [[ "$output" == *"LOCK_HELD"* ]] || return 1
}

# ---------------------------------------------------------------------------
# _zpun_retire_older_results: what a completed --now scan replaces
# ---------------------------------------------------------------------------

@test "retiring older results clears this shell's state and leaves live shells' files" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    local dir=\$(_zpun_state_dir)
    POWERLEVEL9K_INSTANT_PROMPT=quiet
    ${_DEAD_PID}
    mkdir -p \$dir
    print -r -- \$'brew\told\t1\t2' > \$dir/pending.\$dead_pid
    sleep 30 & local live=\$!
    print -r -- \$'brew\ttheirs\t1\t2' > \$dir/pending.\$live
    _zpun_main_deferred
    ${_WAIT_WORKER}
    _zpun_precmd_nag   # deferred by p10k: registers the preexec hook
    _zpun_retire_older_results
    kill \$live
    print -r -- \"HOOKS:\$precmd_functions:\$preexec_functions:\"
    print -r -- \"FLAGS:\${(k)parameters[(I)_ZPUN_(LEFTOVER_PENDING|PRECMD_ANNOUNCED|P10K_DEFERRED|AT_STARTUP|SCAN_IN_FLIGHT)]}:\"
    [[ -e \$dir/pending.\$\$ ]] && echo OWN_KEPT || echo OWN_GONE
    [[ -e \$dir/pending.\$dead_pid ]] && echo DEAD_KEPT || echo DEAD_GONE
    [[ -e \$dir/pending.\$live ]] && echo LIVE_KEPT || echo LIVE_GONE
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"HOOKS:::"* ]] || return 1
  [[ "$output" == *"FLAGS::"* ]] || return 1
  [[ "$output" == *"OWN_GONE"* ]] || return 1
  [[ "$output" == *"DEAD_GONE"* ]] || return 1
  [[ "$output" == *"LIVE_KEPT"* ]] || return 1
}

# Only possible once the scan has run past the lock's stale limit.
@test "retiring older results stops this shell's own scan if it is still running" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    _zpun_collect_outdated() {
      : > '$TMP_DIR/scanning'
      integer n=0
      while (( n++ < 100 )); do sleep 0.05; done
      print -r -- \$'brew\told\t1\t2'
    }
    _zpun_main_deferred
    integer n=0   # the worker sets its traps before it scans
    while [[ ! -e '$TMP_DIR/scanning' ]] && (( n++ < 200 )); do sleep 0.05; done
    _zpun_retire_older_results
    ${_WAIT_WORKER}
    grep -c old \$(_zpun_pending_path)
    true
  "
  [ "$status" -eq 0 ]
  [ "${lines[${#lines[@]}-1]}" = "0" ]
}

# ---------------------------------------------------------------------------
# _zpun_main_deferred: orphaned pending file from a previous shell
# ---------------------------------------------------------------------------

@test "_zpun_main_deferred registers hook when leftover pending files exist" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    # A dead shell's leftover — NOT our own pending.$$ — must be adopted.
    ${_DEAD_PID}
    print -r -- 'ok' > \"\${pending:h}/pending.\$dead_pid\"
    _zpun_rate_limit_stamp
    _zpun_main_deferred
    print -r -- \${precmd_functions[(r)_zpun_precmd_nag]:-absent}
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"_zpun_precmd_nag"* ]] || return 1
}

@test "_zpun_main_deferred does not launch a new scan when leftovers exist and not due" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    ${_DEAD_PID}
    print -r -- 'ok' > \"\${pending:h}/pending.\$dead_pid\"
    _zpun_rate_limit_stamp
    _zpun_main_deferred
    # Lock should not be held — no new scan was started.
    _zpun_rate_limit_acquire_lock && echo LOCK_FREE || echo LOCK_HELD
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"LOCK_FREE"* ]] || return 1
}

# ---------------------------------------------------------------------------
# _zpun_precmd_nag: pending file absent (scan still in flight)
# ---------------------------------------------------------------------------

@test "_zpun_precmd_nag stays registered when pending file is absent" {
  run run_plugin_zsh "
    typeset -g _ZPUN_SCAN_IN_FLIGHT=\$\$   # a live PID
    precmd_functions+=(_zpun_precmd_nag)
    _zpun_precmd_nag
    (( \${precmd_functions[(I)_zpun_precmd_nag]} )) && echo STILL_REGISTERED || echo REMOVED
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"STILL_REGISTERED"* ]] || return 1
}

@test "_zpun_precmd_nag deregisters when no scan is in flight (leftover-only)" {
  run run_plugin_zsh "
    typeset -g _ZPUN_PRECMD_ANNOUNCED=1
    precmd_functions+=(_zpun_precmd_nag)
    _zpun_precmd_nag
    (( \${precmd_functions[(I)_zpun_precmd_nag]} )) && echo STILL_REGISTERED || echo REMOVED
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"REMOVED"* ]] || return 1
}

@test "_zpun_precmd_nag prints checking notice on first call when scan is in flight" {
  run run_plugin_zsh "
    NO_COLOR=1
    typeset -g _ZPUN_PRECMD_ANNOUNCED=1
    typeset -g _ZPUN_SCAN_IN_FLIGHT=\$\$   # a live PID
    _zpun_precmd_nag
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"checking for package updates"* ]] || return 1
}

@test "_zpun_precmd_nag prints no checking notice when no scan is in flight" {
  run run_plugin_zsh "
    NO_COLOR=1
    typeset -g _ZPUN_PRECMD_ANNOUNCED=1
    _zpun_precmd_nag
  "
  [ "$status" -eq 0 ]
  [[ "$output" != *"checking for package updates"* ]] || return 1
}

@test "_zpun_precmd_nag clears the announced flag so subsequent calls are silent" {
  run run_plugin_zsh "
    NO_COLOR=1
    typeset -g _ZPUN_PRECMD_ANNOUNCED=1
    _zpun_precmd_nag
    (( \${+_ZPUN_PRECMD_ANNOUNCED} )) && echo FLAG_SET || echo FLAG_CLEARED
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"FLAG_CLEARED"* ]] || return 1
}

# ---------------------------------------------------------------------------
# _zpun_precmd_nag: pending file present — ok sentinel
# ---------------------------------------------------------------------------

@test "_zpun_precmd_nag prints 'all up to date' for ok sentinel" {
  run run_plugin_zsh "
    NO_COLOR=1
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -r -- 'ok' > \$pending
    _zpun_precmd_nag
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"All packages up to date"* ]] || return 1
}

@test "_zpun_precmd_nag does not claim everything is up to date when a scan failed" {
  run run_plugin_zsh "
    NO_COLOR=1
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -rl -- ok incomplete > \$pending
    _zpun_precmd_nag
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not be checked"* ]] || return 1
  [[ "$output" != *"up to date"* ]] || return 1
}

@test "_zpun_precmd_nag removes itself from precmd_functions for ok sentinel" {
  run run_plugin_zsh "
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -r -- 'ok' > \$pending
    precmd_functions+=(_zpun_precmd_nag)
    _zpun_precmd_nag
    (( \${precmd_functions[(I)_zpun_precmd_nag]} == 0 )) && echo REMOVED || echo STILL_REGISTERED
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"REMOVED"* ]] || return 1
}

@test "_zpun_precmd_nag removes the pending file after consuming it" {
  run run_plugin_zsh "
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -r -- 'ok' > \$pending
    _zpun_precmd_nag
    [[ -e \$pending ]] && echo FILE_EXISTS || echo FILE_GONE
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"FILE_GONE"* ]] || return 1
}

# ---------------------------------------------------------------------------
# _zpun_precmd_nag: pending file present — err sentinel
# ---------------------------------------------------------------------------

@test "_zpun_precmd_nag is silent to the user for err sentinel" {
  run run_plugin_zsh "
    NO_COLOR=1
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -r -- 'err' > \$pending
    _zpun_precmd_nag
  "
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_zpun_precmd_nag removes itself for err sentinel" {
  run run_plugin_zsh "
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -r -- 'err' > \$pending
    precmd_functions+=(_zpun_precmd_nag)
    _zpun_precmd_nag
    (( \${precmd_functions[(I)_zpun_precmd_nag]} == 0 )) && echo REMOVED || echo STILL_REGISTERED
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"REMOVED"* ]] || return 1
}

# ---------------------------------------------------------------------------
# _zpun_precmd_nag: pending file present — TSV updates
# ---------------------------------------------------------------------------

@test "_zpun_precmd_nag shows update prompt for TSV pending file" {
  run run_plugin_zsh "
    NO_COLOR=1
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -r -- \$'brew\tgh\t2.60.0\t2.62.0' > \$pending
    _zpun_precmd_nag <<< 'n'
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 update available"* ]] || return 1
  [[ "$output" == *"gh"* ]] || return 1
}

@test "_zpun_precmd_nag removes itself after showing update prompt" {
  run run_plugin_zsh "
    NO_COLOR=1
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -r -- \$'brew\tgh\t2.60.0\t2.62.0' > \$pending
    precmd_functions+=(_zpun_precmd_nag)
    _zpun_precmd_nag <<< 'n'
    (( \${precmd_functions[(I)_zpun_precmd_nag]} == 0 )) && echo REMOVED || echo STILL_REGISTERED
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"REMOVED"* ]] || return 1
}

# ---------------------------------------------------------------------------
# powerlevel10k instant-prompt compatibility
#
# When p10k instant-prompt is active, output during the first precmd can
# corrupt the pre-prompt buffer. _zpun_precmd_nag must:
#   - suppress the "(checking…)" notice (cosmetic loss),
#   - defer the first results-display call by one precmd so the print lands
#     after p10k finalizes regardless of hook registration order.
# ---------------------------------------------------------------------------

@test "_zpun_p10k_instant_prompt_active is false when var is unset" {
  run run_plugin_zsh "
    unset POWERLEVEL9K_INSTANT_PROMPT
    _zpun_p10k_instant_prompt_active && echo ACTIVE || echo INACTIVE
  "
  [[ "$output" == *"INACTIVE"* ]] || return 1
}

@test "_zpun_p10k_instant_prompt_active is false when var=off" {
  run run_plugin_zsh "
    POWERLEVEL9K_INSTANT_PROMPT=off
    _zpun_p10k_instant_prompt_active && echo ACTIVE || echo INACTIVE
  "
  [[ "$output" == *"INACTIVE"* ]] || return 1
}

@test "_zpun_p10k_instant_prompt_active is true for quiet" {
  run run_plugin_zsh "
    POWERLEVEL9K_INSTANT_PROMPT=quiet
    _zpun_p10k_instant_prompt_active && echo ACTIVE || echo INACTIVE
  "
  [[ "$output" == *"ACTIVE"* ]] || return 1
}

@test "_zpun_p10k_instant_prompt_active is true for verbose" {
  run run_plugin_zsh "
    POWERLEVEL9K_INSTANT_PROMPT=verbose
    _zpun_p10k_instant_prompt_active && echo ACTIVE || echo INACTIVE
  "
  [[ "$output" == *"ACTIVE"* ]] || return 1
}

@test "_zpun_precmd_nag suppresses checking notice under p10k instant-prompt" {
  run run_plugin_zsh "
    NO_COLOR=1
    POWERLEVEL9K_INSTANT_PROMPT=quiet
    typeset -g _ZPUN_PRECMD_ANNOUNCED=1
    _zpun_precmd_nag
  "
  [ "$status" -eq 0 ]
  [[ "$output" != *"checking for package updates"* ]] || return 1
}

@test "_zpun_precmd_nag prints checking notice when POWERLEVEL9K_INSTANT_PROMPT=off" {
  run run_plugin_zsh "
    NO_COLOR=1
    POWERLEVEL9K_INSTANT_PROMPT=off
    typeset -g _ZPUN_PRECMD_ANNOUNCED=1
    typeset -g _ZPUN_SCAN_IN_FLIGHT=\$\$   # a live PID
    _zpun_precmd_nag
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"checking for package updates"* ]] || return 1
}

@test "_zpun_precmd_nag mid-session arrival: notice, never the interactive prompt" {
  run run_plugin_zsh "
    NO_COLOR=1
    zsh_pkg_update_nag_mode=prompt
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    printf 'brew\tollama\t0.33.0\t0.40.0\n' > \$pending
    # first_call has passed: no _ZPUN_PRECMD_ANNOUNCED, no _ZPUN_SCAN_IN_FLIGHT
    _zpun_precmd_nag
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"ollama"* ]] || return 1
  [[ "$output" == *"to upgrade"* ]] || return 1
  [[ "$output" != *"Update all"* ]] || return 1
}

@test "_zpun_ui_read_choice: EOF (closed stdin) declines instead of defaulting" {
  run run_plugin_zsh "
    _zpun_ui_read_choice 'P?' 'yns' 'y' < /dev/null
    print -r -- \"[\$REPLY]\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"[n]"* ]] || return 1
}

@test "_zpun_precmd_nag defers first call under p10k when pending exists" {
  run run_plugin_zsh "
    NO_COLOR=1
    POWERLEVEL9K_INSTANT_PROMPT=quiet
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -r -- 'ok' > \$pending
    typeset -g _ZPUN_PRECMD_ANNOUNCED=1
    precmd_functions+=(_zpun_precmd_nag)
    _zpun_precmd_nag
    [[ -e \$pending ]] && echo PENDING_KEPT || echo PENDING_GONE
    (( \${precmd_functions[(I)_zpun_precmd_nag]} )) && echo HOOK_KEPT || echo HOOK_REMOVED
  "
  [ "$status" -eq 0 ]
  [[ "$output" != *"All packages up to date"* ]] || return 1
  [[ "$output" == *"PENDING_KEPT"* ]] || return 1
  [[ "$output" == *"HOOK_KEPT"* ]] || return 1
}

@test "_zpun_precmd_nag processes pending on second call after p10k defer" {
  run run_plugin_zsh "
    NO_COLOR=1
    POWERLEVEL9K_INSTANT_PROMPT=quiet
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -r -- 'ok' > \$pending
    typeset -g _ZPUN_PRECMD_ANNOUNCED=1
    precmd_functions+=(_zpun_precmd_nag)
    _zpun_precmd_nag
    _zpun_precmd_nag
    [[ -e \$pending ]] && echo PENDING_KEPT || echo PENDING_GONE
    (( \${precmd_functions[(I)_zpun_precmd_nag]} )) && echo HOOK_KEPT || echo HOOK_REMOVED
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"All packages up to date"* ]] || return 1
  [[ "$output" == *"PENDING_GONE"* ]] || return 1
  [[ "$output" == *"HOOK_REMOVED"* ]] || return 1
}

@test "_zpun_precmd_nag does not defer when POWERLEVEL9K_INSTANT_PROMPT=off" {
  run run_plugin_zsh "
    NO_COLOR=1
    POWERLEVEL9K_INSTANT_PROMPT=off
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -r -- 'ok' > \$pending
    typeset -g _ZPUN_PRECMD_ANNOUNCED=1
    _zpun_precmd_nag
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"All packages up to date"* ]] || return 1
}

@test "_zpun_main_deferred sets ANNOUNCED on the leftover branch" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    ${_DEAD_PID}
    print -r -- 'ok' > \"\${pending:h}/pending.\$dead_pid\"
    _zpun_rate_limit_stamp
    _zpun_main_deferred
    (( \${+_ZPUN_PRECMD_ANNOUNCED} )) && echo ANNOUNCED_SET || echo ANNOUNCED_UNSET
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"ANNOUNCED_SET"* ]] || return 1
}

# A pending.$$ present at startup is not this shell's own fresh scan: it was
# left by the shell this one replaced through `exec`, or by a dead one whose
# PID we reused. Keep it, but as a leftover (a notice, never the prompt).
@test "_zpun_main_deferred adopts an existing pending file at its own PID" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -r -- \$'brew\tgh\t2.60.0\t2.62.0' > \$pending
    _zpun_rate_limit_stamp
    _zpun_main_deferred
    [[ -e \$pending ]] && echo PENDING_KEPT || echo PENDING_GONE
    (( \${+_ZPUN_PRECMD_ANNOUNCED} )) && echo ANNOUNCED_SET || echo ANNOUNCED_UNSET
    print -r -- \"leftovers=\${#_ZPUN_LEFTOVER_PENDING}\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"PENDING_GONE"* ]] || return 1
  [[ "$output" == *"ANNOUNCED_SET"* ]] || return 1
  [[ "$output" == *"leftovers=1"* ]] || return 1
}

@test "two execs before a prompt do not lose the first shell's results" {
  run run_plugin_zsh "
    NO_COLOR=1
    _zpun_should_run() { return 0 }
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -r -- \$'brew\tgh\t2.60.0\t2.62.0' > \$pending
    _zpun_rate_limit_stamp
    _zpun_main_deferred
    unset _ZPUN_LEFTOVER_PENDING _ZPUN_PRECMD_ANNOUNCED
    _zpun_main_deferred
    print -r -- \"leftovers=\${#_ZPUN_LEFTOVER_PENDING}\"
    _zpun_precmd_nag
    print -r -- \"files=\$(print -rl -- \${pending:h}/pending.*(N) | grep -c .)\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"leftovers=1"* ]] || return 1
  [[ "$output" == *"gh"*"to upgrade"* ]] || return 1
  [[ "$output" == *"files=0"* ]] || return 1
}

# ---------------------------------------------------------------------------
# scan.$$: knowing whether our own scan is still running
# ---------------------------------------------------------------------------

@test "a stale scan file naming an unrelated live PID is ignored" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    local dir=\$(_zpun_state_dir)
    mkdir -p \$dir
    print -r -- \$PPID > \$dir/scan.\$\$
    _zpun_rate_limit_acquire_lock   # held by another shell
    _zpun_main_deferred
    (( \${+_ZPUN_SCAN_IN_FLIGHT} )) && echo WAITING || echo NOT_WAITING
    print -r -- \"hook=\${precmd_functions[(r)_zpun_precmd_nag]:-absent}\"
    [[ -e \$dir/scan.\$\$ ]] && echo FILE_KEPT || echo FILE_GONE
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"NOT_WAITING"* ]] || return 1
  [[ "$output" == *"hook=absent"* ]] || return 1
  [[ "$output" == *"FILE_GONE"* ]] || return 1
}

@test "a finished scan removes its scan file" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    local scan=\$(_zpun_state_dir)/scan.\$\$
    _zpun_collect_outdated() {
      integer n=0
      while [[ ! -e \$scan.go ]] && (( n++ < 200 )); do sleep 0.05; done
    }
    _zpun_main_deferred
    [[ \$(<\$scan) == \$! ]] && echo NAMES_WORKER
    touch \$scan.go
    ${_WAIT_WORKER}
    [[ -e \$scan ]] && echo FILE_KEPT || echo FILE_GONE
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"NAMES_WORKER"* ]] || return 1
  [[ "$output" == *"FILE_GONE"* ]] || return 1
}

@test "_zpun_precmd_nag stops waiting when the scan was killed" {
  run run_plugin_zsh "
    NO_COLOR=1
    _zpun_should_run() { return 0 }
    _zpun_collect_outdated() { sleep 3 }
    _zpun_main_deferred
    kill -KILL \$!
    ${_WAIT_WORKER}
    _zpun_precmd_nag
    print -r -- \"hook=\${precmd_functions[(r)_zpun_precmd_nag]:-absent}\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"hook=absent"* ]] || return 1
  [[ "$output" != *"checking for"* ]] || return 1
}

@test "an unwritable scan file is silent and the scan still delivers" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    local dir=\$(_zpun_state_dir)
    mkdir -p \$dir/scan.\$\$/in_the_way
    _zpun_collect_outdated() { : }
    _zpun_main_deferred
    ${_WAIT_PENDING}
    cat \$_p
  "
  [ "$status" -eq 0 ]
  # The scan's result and nothing else: no error message at startup.
  [ "$output" = "ok" ]
}

# ---------------------------------------------------------------------------
# Leftover adoption: only DEAD shells' files are leftovers.
# ---------------------------------------------------------------------------

@test "leftovers: a live shell's pending file is neither adopted nor deleted" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    local dir=\$(_zpun_state_dir)
    mkdir -p \$dir
    sleep 30 &
    local live=\$!
    print -r -- \$'brew\tgh\t2.60.0\t2.62.0' > \$dir/pending.\$live
    touch -t 202001010000 \$dir/pending.\$live   # old, too: still not gc'd
    _zpun_rate_limit_stamp
    _zpun_main_deferred
    print -r -- \"leftovers=\${#_ZPUN_LEFTOVER_PENDING}\"
    [[ -e \$dir/pending.\$live ]] && echo FILE_KEPT || echo FILE_GONE
    kill \$live
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"leftovers=0"* ]] || return 1
  [[ "$output" == *"FILE_KEPT"* ]] || return 1
}

@test "leftovers: a dead shell's hour-old pending file is deleted, not adopted" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    ${_DEAD_PID}
    local dir=\$(_zpun_state_dir)
    mkdir -p \$dir
    print -r -- \$'brew\tgh\t2.60.0\t2.62.0' > \$dir/pending.\$dead_pid
    touch -t 202001010000 \$dir/pending.\$dead_pid
    _zpun_rate_limit_stamp
    _zpun_main_deferred
    print -r -- \"leftovers=\${#_ZPUN_LEFTOVER_PENDING}\"
    [[ -e \$dir/pending.\$dead_pid ]] && echo FILE_KEPT || echo FILE_GONE
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"leftovers=0"* ]] || return 1
  [[ "$output" == *"FILE_GONE"* ]] || return 1
}

@test "leftovers: 90 minutes old is deleted, not adopted" {
  run run_plugin_zsh "
    zmodload zsh/datetime
    _zpun_should_run() { return 0 }
    ${_DEAD_PID}
    local dir=\$(_zpun_state_dir) ts
    mkdir -p \$dir
    print -r -- \$'brew\tgh\t2.60.0\t2.62.0' > \$dir/pending.\$dead_pid
    strftime -s ts '%Y%m%d%H%M' \$(( EPOCHSECONDS - 5400 ))
    touch -t \$ts \$dir/pending.\$dead_pid
    _zpun_rate_limit_stamp
    _zpun_main_deferred
    print -r -- \"leftovers=\${#_ZPUN_LEFTOVER_PENDING}\"
    [[ -e \$dir/pending.\$dead_pid ]] && echo FILE_KEPT || echo FILE_GONE
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"leftovers=0"* ]] || return 1
  [[ "$output" == *"FILE_GONE"* ]] || return 1
}

@test "leftovers: a dead shell's scan file is removed, a live one's is not" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    ${_DEAD_PID}
    local dir=\$(_zpun_state_dir)
    mkdir -p \$dir
    sleep 30 &
    local live=\$!
    print -r -- 1 > \$dir/scan.\$dead_pid
    print -r -- 1 > \$dir/scan.\$live
    _zpun_rate_limit_stamp
    _zpun_main_deferred
    kill \$live
    [[ -e \$dir/scan.\$dead_pid ]] && echo DEAD_KEPT || echo DEAD_GONE
    [[ -e \$dir/scan.\$live ]] && echo LIVE_KEPT || echo LIVE_GONE
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"DEAD_GONE"* ]] || return 1
  [[ "$output" == *"LIVE_KEPT"* ]] || return 1
}

@test "leftovers: delivered as a notice, then the hook deregisters" {
  run run_plugin_zsh "
    NO_COLOR=1
    _zpun_should_run() { return 0 }
    ${_DEAD_PID}
    local dir=\$(_zpun_state_dir)
    mkdir -p \$dir
    print -r -- \$'brew\tgh\t2.60.0\t2.62.0' > \$dir/pending.\$dead_pid
    _zpun_rate_limit_stamp
    _zpun_main_deferred
    _zpun_precmd_nag
    [[ -e \$dir/pending.\$dead_pid ]] && echo FILE_KEPT || echo FILE_GONE
    (( \${precmd_functions[(I)_zpun_precmd_nag]} )) && echo HOOK_KEPT || echo HOOK_REMOVED
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"gh"* ]] || return 1
  [[ "$output" == *"to upgrade"* ]] || return 1
  [[ "$output" != *"Update all"* ]] || return 1
  [[ "$output" == *"FILE_GONE"* ]] || return 1
  [[ "$output" == *"HOOK_REMOVED"* ]] || return 1
}

@test "leftovers: survive the p10k deferral and are delivered on the second call" {
  run run_plugin_zsh "
    NO_COLOR=1
    POWERLEVEL9K_INSTANT_PROMPT=quiet
    _zpun_should_run() { return 0 }
    ${_DEAD_PID}
    local dir=\$(_zpun_state_dir)
    mkdir -p \$dir
    print -r -- \$'brew\tgh\t2.60.0\t2.62.0' > \$dir/pending.\$dead_pid
    _zpun_rate_limit_stamp
    _zpun_main_deferred
    _zpun_precmd_nag
    print -r -- '--- second precmd'
    _zpun_precmd_nag
    [[ -e \$dir/pending.\$dead_pid ]] && echo FILE_KEPT || echo FILE_GONE
    (( \${precmd_functions[(I)_zpun_precmd_nag]} )) && echo HOOK_KEPT || echo HOOK_REMOVED
  "
  [ "$status" -eq 0 ]
  # Nothing before the deferral; the notice after it.
  [[ "${output%%--- second precmd*}" != *"gh"* ]] || return 1
  [[ "${output#*--- second precmd}" == *"gh"* ]] || return 1
  [[ "$output" == *"FILE_GONE"* ]] || return 1
  [[ "$output" == *"HOOK_REMOVED"* ]] || return 1
}

# ---------------------------------------------------------------------------
# Session start vs. mid-session: only results waiting before the user has run
# anything may block on the interactive prompt.
# ---------------------------------------------------------------------------

@test "p10k: deferred call is session start when no command ran (bare Enter)" {
  run run_plugin_zsh "
    NO_COLOR=1
    zsh_pkg_update_nag_mode=prompt
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -r -- \$'brew\tgh\t2.60.0\t2.62.0' > \$pending
    typeset -g _ZPUN_PRECMD_ANNOUNCED=1
    typeset -g _ZPUN_P10K_DEFERRED=1 _ZPUN_AT_STARTUP=1
    POWERLEVEL9K_INSTANT_PROMPT=quiet
    _zpun_precmd_nag <<< 'n'
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"Update all"* ]] || return 1
}

@test "p10k: deferred call after a command ran is a non-blocking notice" {
  run run_plugin_zsh "
    NO_COLOR=1
    zsh_pkg_update_nag_mode=prompt
    local pending=\$(_zpun_pending_path)
    mkdir -p \${pending:h}
    print -r -- \$'brew\tgh\t2.60.0\t2.62.0' > \$pending
    typeset -g _ZPUN_PRECMD_ANNOUNCED=1
    typeset -g _ZPUN_P10K_DEFERRED=1 _ZPUN_AT_STARTUP=1
    preexec_functions=( _zpun_preexec_mark )
    _zpun_preexec_mark 'some command'
    print -r -- \"preexec=[\${preexec_functions[*]}]\"
    POWERLEVEL9K_INSTANT_PROMPT=quiet
    _zpun_precmd_nag
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"preexec=[]"* ]] || return 1
  [[ "$output" == *"gh"* ]] || return 1
  [[ "$output" == *"to upgrade"* ]] || return 1
  [[ "$output" != *"Update all"* ]] || return 1
}

# ---------------------------------------------------------------------------
# Background subshell signal handling
# ---------------------------------------------------------------------------

# zsh signal traps resume execution after running, so the subshell must exit
# explicitly on TERM rather than carry on scanning after writing 'err'.
@test "background scan exits on TERM, writing 'err' and releasing the lock" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    local dir=\$(_zpun_state_dir)
    _zpun_collect_outdated() {
      zmodload zsh/system
      print -r -- \$sysparams[ppid] > \$dir/scan.pid
      sleep 3
      print -r -- \$'brew\tgh\t2.60.0\t2.62.0'
    }
    _zpun_main_deferred
    integer i=0
    while [[ ! -s \$dir/scan.pid ]] && (( i++ < 50 )); do sleep 0.1; done
    local scan=\$(<\$dir/scan.pid)
    kill -TERM \$scan
    ${_WAIT_PENDING}
    cat \$(_zpun_pending_path)
    i=0
    while kill -0 \$scan 2>/dev/null && (( i++ < 20 )); do sleep 0.1; done
    kill -0 \$scan 2>/dev/null && echo SCAN_ALIVE || echo SCAN_EXITED
    _zpun_rate_limit_acquire_lock && echo LOCK_FREE || echo LOCK_HELD
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"err"* ]] || return 1
  [[ "$output" == *"SCAN_EXITED"* ]] || return 1
  [[ "$output" == *"LOCK_FREE"* ]] || return 1
}

@test "background scan outlives its terminal: HUP is ignored" {
  run run_plugin_zsh "
    _zpun_should_run() { return 0 }
    local dir=\$(_zpun_state_dir)
    _zpun_collect_outdated() {
      print started > \$dir/started
      integer n=0
      while [[ ! -e \$dir/go ]] && (( n++ < 100 )); do sleep 0.05; done
      print -r -- \$'brew\tgh\t2.60.0\t2.62.0'
    }
    _zpun_main_deferred
    integer i=0
    while [[ ! -s \$dir/started ]] && (( i++ < 50 )); do sleep 0.1; done
    kill -HUP \$_ZPUN_SCAN_IN_FLIGHT
    sleep 0.2
    touch \$dir/go
    ${_WAIT_PENDING}
    cat \$(_zpun_pending_path)
  "
  [ "$status" -eq 0 ]
  [ "$output" = $'brew\tgh\t2.60.0\t2.62.0' ]
}

# ---------------------------------------------------------------------------
# Auto-run dispatch (_zpun_dispatch)
#
# Background mode is the default; ZSH_PKG_UPDATE_NAG_BACKGROUND=0 opts out.
# ---------------------------------------------------------------------------

@test "_zpun_dispatch picks _zpun_main_deferred by default" {
  run run_plugin_zsh "
    _zpun_main()          { print -r -- CALLED_MAIN }
    _zpun_main_deferred() { print -r -- CALLED_DEFERRED }
    unset ZSH_PKG_UPDATE_NAG_BACKGROUND
    _zpun_dispatch
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"CALLED_DEFERRED"* ]] || return 1
  [[ "$output" != *"CALLED_MAIN"* ]] || return 1
}

@test "_zpun_dispatch picks _zpun_main_deferred when BACKGROUND=1" {
  run run_plugin_zsh "
    _zpun_main()          { print -r -- CALLED_MAIN }
    _zpun_main_deferred() { print -r -- CALLED_DEFERRED }
    ZSH_PKG_UPDATE_NAG_BACKGROUND=1 _zpun_dispatch
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"CALLED_DEFERRED"* ]] || return 1
  [[ "$output" != *"CALLED_MAIN"* ]] || return 1
}

@test "_zpun_dispatch picks _zpun_main when BACKGROUND=0" {
  run run_plugin_zsh "
    _zpun_main()          { print -r -- CALLED_MAIN }
    _zpun_main_deferred() { print -r -- CALLED_DEFERRED }
    ZSH_PKG_UPDATE_NAG_BACKGROUND=0 _zpun_dispatch
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"CALLED_MAIN"* ]] || return 1
  [[ "$output" != *"CALLED_DEFERRED"* ]] || return 1
}

# ---------------------------------------------------------------------------
# Typed-input guard: render summary, render the prompt line as auto-skipped
# with an 'n' result rather than reading a possibly-pre-typed character.
# ---------------------------------------------------------------------------

@test "_zpun_has_typed_input returns 1 when stdin isn't a TTY" {
  run run_plugin_zsh "_zpun_has_typed_input && echo HAS || echo CLEAR"
  [ "$status" -eq 0 ]
  [[ "$output" == *"CLEAR"* ]] || return 1
}

@test "prompt_and_upgrade auto-skips with 'n' when user has typed input" {
  run run_plugin_zsh "
    NO_COLOR=1
    _zpun_has_typed_input() { return 0 }   # mock: user is typing
    lines=( \$'brew\tgh\t2.60.0\t2.62.0' \$'npm\tpnpm\t9.0.0\t9.5.1' )
    _zpun_ui_prompt_and_upgrade \"\${lines[@]}\"
  "
  [ "$status" -eq 0 ]
  # Summary still rendered so the user sees what was found.
  [[ "$output" == *"2 updates available"* ]] || return 1
  [[ "$output" == *"gh"* ]] || return 1
  # Prompt line shown as auto-dismissed.
  [[ "$output" == *"Update all? [Y/n/s]"* ]] || return 1
  [[ "$output" == *"typed input detected"* ]] || return 1
  # 'n' branch reached: skip notice, no upgrades.
  [[ "$output" == *"Skipped."* ]] || return 1
  [[ "$output" != *"fixture upgraded"* ]] || return 1
  [[ "$output" != *"fixture installed"* ]] || return 1
}

@test "prompt_and_upgrade reads normally when stdin has no typed input" {
  # _zpun_has_typed_input returns 1 (no TTY in bats), so the auto-skip
  # branch isn't taken — we fall through to the standard read.
  run run_plugin_zsh "
    NO_COLOR=1
    lines=( \$'brew\tgh\t2.60.0\t2.62.0' )
    _zpun_ui_prompt_and_upgrade \"\${lines[@]}\" <<< 'n'
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 update available"* ]] || return 1
  [[ "$output" != *"typed input detected"* ]] || return 1
  [[ "$output" == *"Skipped."* ]] || return 1
}
