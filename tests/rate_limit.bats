#!/usr/bin/env bats

load helpers

setup()    { setup_env ; }
teardown() { teardown_env ; }

@test "fresh install with no stampfile is immediately due for a check" {
  run run_plugin_zsh "_zpun_rate_limit_is_due && echo DUE || echo NOT_DUE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"DUE"* ]] || return 1
}

@test "rate-limit blocks within interval" {
  run_plugin_zsh "_zpun_rate_limit_stamp"
  run run_plugin_zsh "_zpun_rate_limit_is_due && echo DUE || echo NOT_DUE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"NOT_DUE"* ]] || return 1
}

@test "FORCE overrides rate-limit" {
  run_plugin_zsh "_zpun_rate_limit_stamp"
  ZSH_PKG_UPDATE_NAG_FORCE=1 run run_plugin_zsh "_zpun_rate_limit_is_due && echo DUE || echo NOT_DUE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"DUE"* ]] || return 1
}

@test "stamp refresh updates mtime" {
  run_plugin_zsh "_zpun_rate_limit_stamp"
  local stamp="$XDG_STATE_HOME/zsh-pkg-update-nag/last_check"
  touch -t 202001010000 "$stamp"
  # GNU stat (Linux) doesn't error on `-f %m`; it interprets `-f` as
  # "filesystem info" and prints a multi-line dump, so the OR never triggers.
  # Use the GNU form first and let BSD stat (macOS) be the fallback.
  local before=$(stat -c %Y "$stamp" 2>/dev/null || stat -f %m "$stamp")
  run_plugin_zsh "_zpun_rate_limit_stamp"
  local after=$(stat -c %Y "$stamp" 2>/dev/null || stat -f %m "$stamp")
  [ "$after" -gt "$before" ]
}

@test "lock prevents concurrent runs" {
  run run_plugin_zsh "
    # Another shell's attempt: a process that didn't inherit our lock.
    other() {
      zsh -fc \"ZSH_PKG_UPDATE_NAG_NO_AUTORUN=1 source '$ZPUN_PLUGIN_ROOT/zsh-pkg-update-nag.plugin.zsh'
        _zpun_rate_limit_acquire_lock && echo OTHER_GOT || echo OTHER_LOCKED\"
    }
    _zpun_rate_limit_acquire_lock && echo ONE
    other
    _zpun_rate_limit_release_lock
    other
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"ONE"*"OTHER_LOCKED"*"OTHER_GOT"* ]] || return 1
}

# ---------------------------------------------------------------------------
# Ownership: a release only ever frees the lock this scan took.
# ---------------------------------------------------------------------------

# _LOCK — zsh snippet: the lock's path, and `held`, which reports on it.
_LOCK='
  local lock=$(_zpun_rate_limit_lock_path)
  held() { [[ -d $lock ]] && echo HELD || echo FREE }
'

@test "releasing twice leaves another shell's lock alone" {
  run run_plugin_zsh "$_LOCK
    _zpun_rate_limit_acquire_lock
    _zpun_rate_limit_release_lock
    ( _zpun_rate_limit_acquire_lock && echo OTHER_GOT )
    _zpun_rate_limit_release_lock
    held
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"OTHER_GOT"*"HELD"* ]] || return 1
}

@test "releasing without holding the lock does nothing" {
  run run_plugin_zsh "$_LOCK
    ( _zpun_rate_limit_acquire_lock && echo OTHER_GOT )
    _zpun_rate_limit_release_lock
    held
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"OTHER_GOT"*"HELD"* ]] || return 1
}

@test "releasing after a stale takeover leaves the new owner's lock alone" {
  run run_plugin_zsh "$_LOCK
    _zpun_rate_limit_acquire_lock
    touch -t 202001010000 \$lock
    ( _zpun_rate_limit_acquire_lock && echo OTHER_GOT )
    _zpun_rate_limit_release_lock
    held
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"OTHER_GOT"*"HELD"* ]] || return 1
}

@test "a crashed scan's lock is taken over after 5 minutes, not before" {
  run run_plugin_zsh "$_LOCK
    zmodload zsh/datetime
    aged() { touch -t \$(strftime %Y%m%d%H%M.%S \$(( EPOCHSECONDS - \$1 ))) \$lock }
    ( _zpun_rate_limit_acquire_lock )
    aged 240
    _zpun_rate_limit_acquire_lock && echo EARLY || echo WAITED
    aged 360
    _zpun_rate_limit_acquire_lock && echo TAKEN || echo STUCK
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"WAITED"*"TAKEN"* ]] || return 1
}

# Left by a version of the plugin that didn't record an owner.
@test "a stale lock without an owner is taken over" {
  run run_plugin_zsh "$_LOCK
    mkdir -p \$lock
    touch -t 202001010000 \$lock
    _zpun_rate_limit_acquire_lock && echo TAKEN || echo STUCK
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"TAKEN"* ]] || return 1
}

# Two shells find the same stale lock; the other one takes it over between our
# age check and our cleanup.
@test "a stale takeover leaves a lock taken in the meantime alone" {
  run run_plugin_zsh "$_LOCK
    ( _zpun_rate_limit_acquire_lock )
    touch -t 202001010000 \$lock
    functions -c _zpun_mtime _real_mtime
    _zpun_mtime() {
      _real_mtime \"\$@\"
      functions -c _real_mtime _zpun_mtime
      _zpun_rate_limit_acquire_lock && print -u2 OTHER_GOT
    }
    _zpun_rate_limit_acquire_lock && echo BOTH_GOT || echo WAITED
    held
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"OTHER_GOT"* ]] || return 1
  [[ "$output" == *"WAITED"*"HELD"* ]] || return 1
}
