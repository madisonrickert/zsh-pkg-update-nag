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
