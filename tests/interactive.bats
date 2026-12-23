#!/usr/bin/env bats
# End-to-end behavior in a real interactive shell on a pseudo-terminal: what
# the user types, what they see, and the state their terminal is left in.
#
# Assertions use `[ ]` or `|| return 1`: bash 3.2 (macOS) does not fail a
# test on a non-final `[[ ]]` that is false.

load helpers

setup()    { setup_env ; }
teardown() { teardown_env ; }

# _STUBS — rc text: a scan that finds two updates, upgrades that only say so,
# and `st`, which reports whether the terminal is in its normal line-editing
# state. Marker words are split so the echoed command line never matches.
_STUBS='
_zpun_collect_outdated() {
  print -r -- $'\''brew\tgh\t1\t2'\''
  print -r -- $'\''npm\tfoo\t1\t2'\''
}
_zpun_run_upgrade() { print -r -- "UPGRADED:$2" }
st() {
  local cur=" ${$(stty -a)//[;$'\''\n'\''$'\''\t'\'']/ } "
  [[ $cur == *" echo "* && $cur == *" icanon "* ]] && print TTY""OK || print TTY""BAD
}
'

# _SLOW_SCAN — rc text: announce the scan has begun, then take a while.
_SLOW_SCAN='
_zpun_collect_outdated() {
  print -u2 -r -- SCAN""NING
  sleep 2
  print -r -- $'\''brew\tgh\t1\t2'\''
}
'

# ---------------------------------------------------------------------------
# The terminal is handed back as soon as the capture ends
# ---------------------------------------------------------------------------

@test "tty: --now answered n leaves echo and icanon on for the next command" {
  run run_plugin_tty "$_STUBS" \
    'P1> ' $'zsh-pkg-update-nag --now; st\n' \
    'Update all*›' n \
    'TTY(OK|BAD)'
  [ "$status" -eq 0 ]
  [[ "$output" == *"TTYOK"* ]] || return 1
}

@test "tty: Ctrl-C during a --now scan leaves echo and icanon on" {
  run run_plugin_tty "$_STUBS$_SLOW_SCAN" \
    'P1> ' $'zsh-pkg-update-nag --now; st\n' \
    'SCANNING' $'\003' \
    'TTY(OK|BAD)'
  [ "$status" -eq 0 ]
  [[ "$output" == *"TTYOK"* ]] || return 1
}

@test "tty: upgraders get echo and icanon for their own questions" {
  run run_plugin_tty "$_STUBS
_zpun_run_upgrade() { st }" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"TTYOK"*"TTYOK"* ]] || return 1
  [[ "$output" != *"TTYBAD"* ]] || return 1
}

@test "tty: text typed during a scan lands on the next prompt" {
  run run_plugin_tty "$_STUBS$_SLOW_SCAN" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'SCANNING' 'print TYPED""AHEAD' \
    'P2> ' $'\n' \
    'TYPEDAHEAD'
  [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Ctrl-C at a prompt means no, to this question and every later one
# ---------------------------------------------------------------------------

@test "Ctrl-C at the per-package prompt, then Enter, upgrades nothing" {
  run run_plugin_tty "$_STUBS" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' s \
    'update brew*\]' $'\003' \
    '(P2> |update npm*\])' $'\n' \
    'P3> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stopped (Ctrl-C)."* ]] || return 1
  [[ "$output" != *"UPGRADED"* ]] || return 1
}

@test "Ctrl-C at [Y/n/s] stops" {
  run run_plugin_tty "$_STUBS" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' $'\003' \
    'P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stopped (Ctrl-C)."* ]] || return 1
  [[ "$output" != *"Skipped"* ]] || return 1
  [[ "$output" != *"UPGRADED"* ]] || return 1
}

# A trap's `return` only leaves the function the signal landed in, so a
# Ctrl-C inside a helper resumes its caller, which must not then read a key.
@test "Ctrl-C inside a helper of the per-package prompt still stops" {
  run run_plugin_tty "$_STUBS
functions -c _zpun_tty_apply _real_tty_apply
_zpun_tty_apply() {
  _real_tty_apply \"\$@\"
  local rc=\$?
  [[ \"\$*\" == '-icanon echo' ]] && kill -INT \$\$
  return \$rc
}" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' s \
    'P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stopped (Ctrl-C)."* ]] || return 1
  [[ "$output" != *"UPGRADED"* ]] || return 1
}

# ---------------------------------------------------------------------------
# `exec zsh` replaces the shell but keeps its PID and its running scan
# ---------------------------------------------------------------------------

@test "exec zsh: results the old shell never showed become a notice" {
  run run_plugin_tty "$_STUBS
if [[ ! -e \$TMP_DIR/second ]]; then
  touch \$TMP_DIR/second
  _zpun_dispatch
  precmd_functions=( _prompt_count )   # this shell never gets to show them
  while [[ -e \$(_zpun_state_dir)/scan.\$\$ || ! -e \$(_zpun_pending_path) ]]; do sleep 0.05; done
else
  _zpun_dispatch
fi" \
    'P1> ' $'exec zsh -d -i\n' \
    'P1> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"gh"*"to upgrade"* ]] || return 1
  [[ "$output" != *"Update all"* ]] || return 1
}

@test "exec zsh: the new shell waits for the scan already running" {
  run run_plugin_tty "$_STUBS
_zpun_collect_outdated() {
  print -r -- started >> \$TMP_DIR/scans
  while [[ ! -e \$TMP_DIR/go ]]; do sleep 0.05; done
  print -r -- \$'brew\tgh\t1\t2'
}
_zpun_dispatch" \
    'P1> ' $'exec zsh -d -i\n' \
    'P1> ' $'touch $TMP_DIR/go; while [[ -e $(_zpun_state_dir)/scan.$$ ]]; do sleep 0.05; done\n' \
    'P2> ' $'print SCANS=$(grep -c . $TMP_DIR/scans)\n' \
    'SCANS=[0-9]'
  [ "$status" -eq 0 ]
  [[ "$output" == *"gh"*"to upgrade"* ]] || return 1
  [[ "$output" == *"SCANS=1"* ]] || return 1
}
