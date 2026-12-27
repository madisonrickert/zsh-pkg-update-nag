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

@test "Ctrl-C at the last per-package prompt says stopped, not done" {
  run run_plugin_tty "$_STUBS" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' s \
    'update brew*\]' n \
    'update npm*\]' $'\003' \
    'P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stopped (Ctrl-C)."* ]] || return 1
  [[ "$output" != *"Done."* ]] || return 1
}

# _SLOW_UPGRADE — rc text: an upgrader that Ctrl-C kills.
_SLOW_UPGRADE='
_zpun_run_upgrade() { print -r -- "UPGRADING:$2"; sleep 3 }
'

@test "Ctrl-C during an upgrade, after Y: the next one does not start" {
  run run_plugin_tty "$_STUBS$_SLOW_UPGRADE" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'UPGRADING:gh' $'\003' \
    'P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stopped (Ctrl-C)."* ]] || return 1
  [[ "$output" != *"UPGRADING:foo"* ]] || return 1
}

@test "Ctrl-C during an upgrade, after s: the next one is not offered" {
  run run_plugin_tty "$_STUBS$_SLOW_UPGRADE" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' s \
    'update brew*\]' y \
    'UPGRADING:gh' $'\003' \
    'P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stopped (Ctrl-C)."* ]] || return 1
  [[ "$output" != *"update npm"* ]] || return 1
}

# ---------------------------------------------------------------------------
# The same with the plugin's real upgrade code and stub upgraders on PATH. In
# an interactive shell the terminal sends Ctrl-C to the upgrader's process
# group only, so how the upgrader exits is all the shell itself gets to see.
# ---------------------------------------------------------------------------

# _REAL — rc text: a scan that finds two brew updates; stubs come first.
_REAL='
path=( $TMP_DIR/bin $path )
_zpun_collect_outdated() {
  print -r -- $'\''brew\tgh\t1\t2'\''
  print -r -- $'\''brew\tfoo\t1\t2'\''
}
'

# _brew_on_int <trap action> — a stub brew that runs <trap action> on Ctrl-C.
# An empty action leaves Ctrl-C to kill it.
_brew_on_int() {
  _stub brew <<EOF_BREW
#!/bin/bash
[ -z '$1' ] || trap '$1' INT
echo "START:\$2"
n=0; while [ \$n -lt 30 ]; do sleep 0.1; n=\$((n+1)); done
echo "END:\$2"
EOF_BREW
}

# _assert_stopped — the run ended at the first package, and says only that.
_assert_stopped() {
  [ "$status" -eq 0 ] || return 1
  [[ "$output" == *"Stopped (Ctrl-C)."* ]] || return 1
  [[ "$output" != *"START:foo"* ]] || return 1
  [[ "$output" != *"upgrade failed"* ]] || return 1
  [[ "$output" != *"Done."* ]] || return 1
}

@test "Ctrl-C, upgrader catches it and exits 0: the run stops" {
  _brew_on_int 'exit 0'
  run run_plugin_tty "$_REAL" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'START:gh' $'\003' \
    'P2> '
  _assert_stopped
}

@test "Ctrl-C overrides an upgrader's exit 7 with 130 and blocks the next command" {
  _brew_on_int 'exit 7'
  run run_plugin_tty "$_REAL"'
_ZPUN_INTERRUPTED=0
upgrade() {
  _zpun_run_upgrade brew gh
  print -r -- "RESULT:$?:$_ZPUN_INTERRUPTED"
  _zpun_run_upgrade brew foo
}' \
    'P1> ' $'upgrade\n' \
    'START:gh' $'\003' \
    'P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"RESULT:130:1"* ]] || return 1
  [[ "$output" != *"START:foo"* ]] || return 1
}

@test "Ctrl-C, upgrader catches it and exits 130: the run stops" {
  _brew_on_int 'exit 130'
  run run_plugin_tty "$_REAL" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'START:gh' $'\003' \
    'P2> '
  _assert_stopped
}

@test "Ctrl-C kills the upgrader: the run stops" {
  _brew_on_int ''
  run run_plugin_tty "$_REAL" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'START:gh' $'\003' \
    'P2> '
  _assert_stopped
}

@test "Ctrl-C twice, upgrader cleans up after the first: the run stops" {
  _brew_on_int 'echo CLEANING; trap "exit 0" INT'
  run run_plugin_tty "$_REAL" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'START:gh' $'\003' \
    'CLEANING' $'\003' \
    'P2> '
  _assert_stopped
}

@test "Ctrl-C after s, upgrader exits 0: the next one is not offered" {
  _brew_on_int 'exit 0'
  run run_plugin_tty "$_REAL" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' s \
    'update brew gh*\]' y \
    'START:gh' $'\003' \
    'P2> '
  _assert_stopped
  [[ "$output" != *"update brew foo"* ]] || return 1
}

@test "Ctrl-C during the last upgrade, upgrader exits 0: stopped, not done" {
  _brew_on_int 'exit 0'
  run run_plugin_tty "$_REAL
_zpun_collect_outdated() { print -r -- \$'brew\tgh\t1\t2' }" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'START:gh' $'\003' \
    'P2> '
  _assert_stopped
}

@test "session start, Ctrl-C, upgrader exits 0: the run stops" {
  _brew_on_int 'exit 0'
  run run_plugin_tty "$_REAL
_zpun_dispatch
while [[ ! -e \$(_zpun_pending_path) ]]; do sleep 0.05; done" \
    'Update all*›' y \
    'START:gh' $'\003' \
    'P1> '
  _assert_stopped
}

@test "run from a script, Ctrl-C, upgrader exits 0: the run stops" {
  _brew_on_int 'exit 0'
  cat > "$TMP_DIR/script.zsh" <<EOF_SCRIPT
source '$ZPUN_PLUGIN_ROOT/zsh-pkg-update-nag.plugin.zsh'
TMP_DIR='$TMP_DIR'
$_REAL
zsh-pkg-update-nag --now
EOF_SCRIPT
  run run_plugin_tty "" \
    'P1> ' $'zsh -f $TMP_DIR/script.zsh\n' \
    'Update all*›' y \
    'START:gh' $'\003' \
    'P2> '
  _assert_stopped
}

# ---------------------------------------------------------------------------
# Ctrl-Z during an upgrade, then fg: that upgrade finishes, its real result
# counts, and the run carries on.
# ---------------------------------------------------------------------------

# _brew_slow [<exit status>] — a stub brew that takes about 1.5 s.
_brew_slow() {
  _stub brew <<EOF_BREW
#!/bin/bash
echo "START:\$2"
n=0; while [ \$n -lt 15 ]; do sleep 0.1; n=\$((n+1)); done
echo "END:\$2"
[ "\$2" != gh ] || exit ${1:-0}
EOF_BREW
}

# _assert_carried_on — gh finished before foo started, and both finished.
_assert_carried_on() {
  [ "$status" -eq 0 ] || return 1
  [[ "$output" == *"END:gh"*"START:foo"*"END:foo"*"Done."* ]] || return 1
}

@test "Ctrl-Z then fg after repeated SIGSTOPs returns the real status without spinning" {
  _stub brew <<'EOF_BREW'
#!/bin/bash
echo "$$ $PPID:started"
sleep 0.5
echo "END:$2"
exit 3
EOF_BREW
  cat > "$TMP_DIR/.zshrc" <<'EOF_RC'
unsetopt zle promptcr promptsp
PS1='READY> '
zmodload zsh/parameter
precmd() { print -r -- "$jobstates" }
source "$ZPUN_PLUGIN_ROOT/zsh-pkg-update-nag.plugin.zsh"
mkdir -p "$(_zpun_state_dir)"
upgrade() {
  _zpun_run_upgrade brew gh
  print -r -- "RESULT:$?"
}
EOF_RC
  run env -i HOME="$TMP_DIR" ZDOTDIR="$TMP_DIR" PATH="$TMP_DIR/bin:$PATH" \
    ZPUN_PLUGIN_ROOT="$ZPUN_PLUGIN_ROOT" ZSH_PKG_UPDATE_NAG_NO_AUTORUN=1 \
    python3 -B "$BATS_TEST_DIRNAME/stop_race.py"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"END:gh"*"RESULT:3"* ]] || return 1
}

# After a second Ctrl-Z and fg, zsh can report "stopped" for an upgrade that is
# running again. It did so in about 1 run in 15, so this `zsh` forces it: it
# leaves the wrapper running, continued, and returns the stopped status.
@test "an upgrade reported as stopped while it still runs is waited for" {
  _stub brew <<'EOF_BREW'
#!/bin/bash
sleep 1
echo "END:$2"
exit 3
EOF_BREW
  _stub zsh <<EOF_ZSH
#!/bin/bash
"$(command -v zsh)" "\$@" &
sleep 0.3
kill -CONT \$!
exit $(( 128 + $(kill -l TSTP) ))
EOF_ZSH
  run run_plugin_zsh "
    path=( $TMP_DIR/bin \$path )
    mkdir -p \$(_zpun_state_dir)
    typeset -g _ZPUN_INTERRUPTED=0
    _zpun_run_upgrade brew gh
    print -r -- \"RESULT:\$?:\$_ZPUN_INTERRUPTED\"
    print -rl -- \$(_zpun_state_dir)/upgrade_*(N)"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'END:gh\nRESULT:3:0' ]] || return 1
}

@test "Ctrl-Z then fg: the upgrade finishes and the next one follows" {
  _brew_slow
  run run_plugin_tty "$_REAL" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'START:gh' $'\032' \
    'P2> ' $'fg\n' \
    'P3> '
  _assert_carried_on
  [[ "$output" != *"upgrade failed"* ]] || return 1
}

@test "Ctrl-Z then fg: an upgrade that then fails is reported as failed" {
  _brew_slow 3
  run run_plugin_tty "$_REAL" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'START:gh' $'\032' \
    'P2> ' $'fg\n' \
    'P3> '
  _assert_carried_on
  [ "$(grep -c 'upgrade failed for brew gh' <<< "$output")" -eq 1 ]
}

@test "Ctrl-Z then fg, after s: the next one is offered" {
  _brew_slow
  run run_plugin_tty "$_REAL" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' s \
    'update brew gh*\]' y \
    'START:gh' $'\032' \
    'P2> ' $'fg\n' \
    'update brew foo*\]' y \
    'P3> '
  _assert_carried_on
  [[ "$output" != *"upgrade failed"* ]] || return 1
}

@test "Ctrl-Z then fg, twice on one upgrade and once on the next" {
  _brew_slow
  run run_plugin_tty "$_REAL" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'START:gh' $'\032' \
    'P2> ' $'fg\n' \
    'continued' $'\032' \
    'P3> ' $'fg\n' \
    'START:foo' $'\032' \
    'P4> ' $'fg\n' \
    'P5> '
  _assert_carried_on
  [[ "$output" != *"upgrade failed"* ]] || return 1
}

@test "Ctrl-Z, fg, then Ctrl-C: the run stops" {
  _brew_on_int ""
  run run_plugin_tty "$_REAL" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'START:gh' $'\032' \
    'P2> ' $'fg\n' \
    'continued' $'\003' \
    'P3> '
  _assert_stopped
}

@test "session start, Ctrl-Z then fg: the run carries on" {
  _brew_slow
  run run_plugin_tty "$_REAL
_zpun_dispatch
while [[ ! -e \$(_zpun_pending_path) ]]; do sleep 0.05; done" \
    'Update all*›' y \
    'START:gh' $'\032' \
    'P1> ' $'fg\n' \
    'P2> '
  _assert_carried_on
  [[ "$output" != *"upgrade failed"* ]] || return 1
}

@test "Ctrl-Z then fg during bun's first command: the second still runs" {
  _stub bun <<'EOF_BUN'
#!/bin/bash
echo "START:$3"
n=0; while [ $n -lt 15 ]; do sleep 0.1; n=$((n+1)); done
echo "END:$3"
EOF_BUN
  run run_plugin_tty "path=( \$TMP_DIR/bin \$path )
_zpun_still_installed() { return 0 }
_zpun_collect_outdated() { print -r -- \$'bun\tfoo\t1.0.0\t2.0.0-beta.2' }" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'START:' $'\032' \
    'P2> ' $'fg\n' \
    'P3> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"END:foo@2.0.0-beta.2"*"START:foo@^2.0.0-beta.2"*"Done."* ]] || return 1
  [[ "$output" != *"failed"* ]] || return 1
}

@test "tty: external upgrades keep all three terminals, PATH and exports without reading .zshenv" {
  _stub brew <<'EOF_BREW'
#!/bin/sh
[ -t 0 ] && [ -t 1 ] && [ -t 2 ] && [ "$PATH" = "$EXPECTED_PATH" ] || exit 1
echo "ENV:$TOKEN"
EOF_BREW
  run run_plugin_tty "$_REAL"'
export EXPECTED_PATH=$PATH TOKEN="from caller"
print -r -- "export TOKEN=changed" > "$ZDOTDIR/.zshenv"' \
    'P1> ' $'_zpun_run_upgrade brew gh\n' \
    'P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"ENV:from caller"* ]] || return 1
}

@test "an upgrader's own question is answered from the terminal" {
  _stub brew <<'EOF_BREW'
#!/bin/bash
printf 'ASK:%s ' "$2"
read -r answer
echo "GOT:$2=$answer"
EOF_BREW
  run run_plugin_tty "$_REAL" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'ASK:gh' $'yes\n' \
    'ASK:foo' $'no\n' \
    'P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"GOT:gh=yes"* ]] || return 1
  [[ "$output" == *"GOT:foo=no"* ]] || return 1
  [[ "$output" == *"Done."* ]] || return 1
}

# A bun prerelease takes two commands: the exact version, then its range.
_BUN_PRERELEASE='
path=( $TMP_DIR/bin $path )
_zpun_collect_outdated() { print -r -- $'\''bun\tbaz\t2.0.0-beta.1\t2.0.0-beta.2'\'' }
'

@test "Ctrl-C during bun's first command: the second does not run" {
  _stub bun <<'EOF_BUN'
#!/bin/bash
[ "$1" = pm ] && echo '└── baz@2.0.0-beta.1'
[ "$1" = add ] || exit 0
trap 'exit 0' INT
echo "START:$3"
n=0; while [ $n -lt 30 ]; do sleep 0.1; n=$((n+1)); done
EOF_BUN
  run run_plugin_tty "$_BUN_PRERELEASE" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'START:baz@2.0.0-beta.2' $'\003' \
    'P2> '
  _assert_stopped
  [[ "$output" != *"baz@^2.0.0-beta.2"* ]] || return 1
}

# The signal is sent as the first command returns, before the second starts.
@test "Ctrl-C between bun's two commands: the second does not run" {
  _stub bun <<'EOF_BUN'
#!/bin/bash
[ "$1" = pm ] && echo '└── baz@2.0.0-beta.1'
[ "$1" = add ] && echo "START:$3"
exit 0
EOF_BUN
  run run_plugin_tty "$_BUN_PRERELEASE
functions -c _zpun_run_cmd _real_run_cmd 2>/dev/null
_zpun_run_cmd() {
  _real_run_cmd \"\$@\"
  local rc=\$?
  [[ \"\$*\" == *baz@2.0.0-beta.2 ]] && kill -INT \$\$
  return \$rc
}" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'START:baz@2.0.0-beta.2' '' \
    'P2> '
  _assert_stopped
  [[ "$output" != *"baz@^2.0.0-beta.2"* ]] || return 1
  [[ "$output" == *"bun could not save its version range"* ]] || return 1
}

# A TRAPINT of the user's own that returns 0 tells zsh the signal was handled,
# so an interrupted `read` would carry on and take the next key as the answer.
# At session start no _zpun_main is around the prompt to set its own trap.
_USER_TRAPINT='
TRAPINT() { print CAU""GHT; return 0 }
_dispatch_ready() {
  _zpun_dispatch
  while [[ ! -e $(_zpun_pending_path) ]]; do sleep 0.05; done
}
_dispatch_ready
'

@test "session start, user TRAPINT: Ctrl-C at [Y/n/s], then Enter, upgrades nothing" {
  run run_plugin_tty "$_STUBS$_USER_TRAPINT" \
    'Update all*›' $'\003' \
    '(P1> |CAUGHT)' $'\n' \
    'P[12]> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stopped (Ctrl-C)."* ]] || return 1
  [[ "$output" != *"UPGRADED"* ]] || return 1
}

@test "session start, user TRAPINT: Ctrl-C during an upgrade stops the rest" {
  run run_plugin_tty "$_STUBS$_SLOW_UPGRADE$_USER_TRAPINT" \
    'Update all*›' y \
    'UPGRADING:gh' $'\003' \
    'P1> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stopped (Ctrl-C)."* ]] || return 1
  [[ "$output" != *"UPGRADING:foo"* ]] || return 1
}

@test "session start: the user's own TRAPINT works again afterwards" {
  run run_plugin_tty "$_STUBS$_USER_TRAPINT" \
    'Update all*›' n \
    'P1> ' $'kill -INT $$\n' \
    'CAUGHT'
  [ "$status" -eq 0 ]
}

# The prompt turns echo on for the answer key. If the terminal had echo off
# to begin with, a Ctrl-C right then must still put it back off.
@test "tty: Ctrl-C as the prompt enables echo leaves an echo-off terminal off" {
  run run_plugin_tty "$_STUBS
stty() {
  command stty \"\$@\"
  local rc=\$?
  [[ \"\$*\" == echo && -z \$_hit ]] && { typeset -g _hit=1; kill -INT \$\$ }
  return \$rc
}
t() {
  command stty -echo
  zsh-pkg-update-nag --now
  local cur=\" \${\$(command stty -a)//[;\$'\n\t']/ } \"
  command stty echo
  [[ \$cur == *' -echo '* ]] && print ECHO_OFF || print ECHO_ON
}" \
    'P1> ' $'t\n' \
    'ECHO_(ON|OFF)'
  [ "$status" -eq 0 ]
  [[ "$output" == *"ECHO_OFF"* ]] || return 1
}

# ---------------------------------------------------------------------------
# Ctrl-C while --now is still scanning
# ---------------------------------------------------------------------------

_assert_scan_stopped() {
  [ "$status" -eq 0 ] || return 1
  [ "$(grep -c 'Stopped (Ctrl-C)\.' <<< "$output")" -eq 1 ] || return 1
  [[ "$output" != *"available"* ]] || return 1
  [[ "$output" != *"Update all"* ]] || return 1
}

@test "Ctrl-C during a --now scan that has found updates: no list, no prompt" {
  run run_plugin_tty "_zpun_collect_outdated() {
  print -r -- \$'brew\tgh\t1\t2'
  print -u2 -r -- SCAN\"\"NING
  sleep 2
  print -r -- \$'npm\tfoo\t1\t2'
}" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'SCANNING' $'\003' \
    'P2> '
  _assert_scan_stopped
}

@test "Ctrl-C during a --now scan that has found nothing yet says stopped" {
  run run_plugin_tty "$_SLOW_SCAN" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'SCANNING' $'\003' \
    'P2> '
  _assert_scan_stopped
}

# ---------------------------------------------------------------------------
# --now shows a newer list than anything still waiting to be shown
# ---------------------------------------------------------------------------

# _P10K_READY — rc text: a finished background scan whose result p10k's
# instant prompt holds back until the second prompt.
_P10K_READY='
POWERLEVEL9K_INSTANT_PROMPT=quiet
_zpun_dispatch
while [[ -e $(_zpun_state_dir)/scan.$$ || ! -e $(_zpun_pending_path) ]]; do sleep 0.05; done
'

# _assert_listed_once — one list, from --now, however many prompts followed.
_assert_listed_once() {
  [ "$status" -eq 0 ] || return 1
  [ "$(grep -c 'available' <<< "$output")" -eq 1 ] || return 1
}

@test "--now answered y: the older background result is not shown afterwards" {
  run run_plugin_tty "$_STUBS$_P10K_READY" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'P2> ' $'\n' \
    'P3> '
  _assert_listed_once
}

@test "--now answered n: the older background result is not shown afterwards" {
  run run_plugin_tty "$_STUBS$_P10K_READY" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' n \
    'P2> ' $'\n' \
    'P3> '
  _assert_listed_once
}

@test "--now: a dead shell's leftover is not shown afterwards" {
  run run_plugin_tty "$_STUBS
POWERLEVEL9K_INSTANT_PROMPT=quiet
mkdir -p \$(_zpun_state_dir)
integer dead_pid=99000
while kill -0 \$dead_pid 2>/dev/null; do (( dead_pid++ )); done
print -r -- \$'brew\told\t1\t2' > \$(_zpun_state_dir)/pending.\$dead_pid
_zpun_rate_limit_stamp
_zpun_dispatch" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' n \
    'P2> ' $'\n' \
    'P3> '
  _assert_listed_once
}

# The result lands while the first command line is being typed.
@test "--now: a result that landed after the first prompt is not shown afterwards" {
  run run_plugin_tty "$_STUBS
functions -c _zpun_collect_outdated _real_collect
_zpun_collect_outdated() {
  integer n=0
  while [[ ! -e \$TMP_DIR/go ]] && (( n++ < 200 )); do sleep 0.05; done
  _real_collect
}
_zpun_dispatch
_go() { touch \$TMP_DIR/go }
precmd_functions+=( _go )   # after the plugin's own hook
_await_result() { while [[ -e \$(_zpun_state_dir)/scan.\$\$ ]]; do sleep 0.05; done }
zle -N _await_result
bindkey '^T' _await_result" \
    'P1> ' $'\024zsh-pkg-update-nag --now\n' \
    'Update all*›' n \
    'P2> ' $'\n' \
    'P3> '
  _assert_listed_once
}

@test "Ctrl-C during a --now scan keeps the older background result" {
  run run_plugin_tty "$_STUBS$_P10K_READY$_SLOW_SCAN" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'SCANNING' $'\003' \
    'P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stopped (Ctrl-C)."*"to upgrade"* ]] || return 1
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
  integer n=0
  while [[ ! -e \$TMP_DIR/go ]] && (( n++ < 200 )); do sleep 0.05; done
  print -r -- \$'brew\tgh\t1\t2'
}
_zpun_dispatch" \
    'P1> ' $'exec zsh -d -i\n' \
    'P1> ' $'touch $TMP_DIR/go; sleep 1\n' \
    'P2> ' $'print SCANS=$(grep -c . $TMP_DIR/scans)\n' \
    'SCANS=[0-9]'
  [ "$status" -eq 0 ]
  [[ "$output" == *"gh"*"to upgrade"* ]] || return 1
  [[ "$output" == *"SCANS=1"* ]] || return 1
}

# ---------------------------------------------------------------------------
# The blocking prompt belongs to a session that is just starting: the plugin
# was loaded by the startup files and no command has run. Anything else gets
# the notice, which never reads the keyboard.
# ---------------------------------------------------------------------------

# _DISPATCH_READY — rc text: start the scan and wait for its result, so it is
# there before the next prompt.
_DISPATCH_READY='
_dispatch_ready() {
  _zpun_dispatch
  while [[ ! -e $(_zpun_pending_path) ]]; do sleep 0.05; done
}
'

_assert_notice() {
  [ "$status" -eq 0 ]
  [[ "$output" == *"gh"*"to upgrade"* ]] || return 1
  [[ "$output" != *"Update all"* ]] || return 1
}

@test "session start: results ready at the first prompt get the prompt" {
  run run_plugin_tty "$_STUBS$_DISPATCH_READY
_dispatch_ready" \
    'Update all*›' n \
    'P1> '
  [ "$status" -eq 0 ]
}

@test "session start: results landing after the first prompt get the notice" {
  run run_plugin_tty "$_STUBS
_zpun_collect_outdated() {
  integer n=0
  while [[ ! -e \$TMP_DIR/go ]] && (( n++ < 200 )); do sleep 0.05; done
  print -r -- \$'brew\tgh\t1\t2'
}
_zpun_dispatch
_go() { touch \$TMP_DIR/go }
precmd_functions+=( _go )   # after the plugin's own hook
_await_result() { while [[ ! -e \$(_zpun_pending_path) ]]; do sleep 0.05; done }
zle -N _await_result
bindkey '^T' _await_result" \
    'P1> ' $'\024\n' \
    '(P2> |Update all)'
  _assert_notice
}

@test "p10k: bare Enter first still gets the prompt" {
  run run_plugin_tty "$_STUBS$_DISPATCH_READY
POWERLEVEL9K_INSTANT_PROMPT=quiet
_dispatch_ready" \
    'P1> ' $'\n' \
    'Update all*›' n \
    'P2> '
  [ "$status" -eq 0 ]
}

@test "p10k: a first command that repeats history gets the notice" {
  run run_plugin_tty "$_STUBS$_DISPATCH_READY
POWERLEVEL9K_INSTANT_PROMPT=quiet
setopt hist_ignore_dups
print -s true
_dispatch_ready" \
    'P1> ' $'true\n' \
    '(P2> |Update all)'
  _assert_notice
}

# Plugin managers that defer loading run it from a hook, after the first prompt.
_LOAD_FROM_HOOK='
_late() {
  precmd_functions=( ${precmd_functions:#_late} )
  _dispatch_ready
}
precmd_functions+=( _late )
'

@test "loaded late from a hook: the notice" {
  run run_plugin_tty "$_STUBS$_DISPATCH_READY$_LOAD_FROM_HOOK" \
    'P1> ' $'\n' \
    '(P2> |Update all)'
  _assert_notice
}

@test "loaded late from a hook under p10k: the notice" {
  run run_plugin_tty "$_STUBS$_DISPATCH_READY$_LOAD_FROM_HOOK
POWERLEVEL9K_INSTANT_PROMPT=quiet" \
    'P1> ' $'\n' \
    'P2> ' $'\n' \
    '(P3> |Update all)'
  _assert_notice
}

@test "sourced by hand mid-session: the notice" {
  run run_plugin_tty "$_STUBS$_DISPATCH_READY
print -r -- _dispatch_ready > \$TMP_DIR/late.zsh" \
    'P1> ' $'source $TMP_DIR/late.zsh\n' \
    '(P2> |Update all)'
  _assert_notice
}

# The startup load found nothing due, so its answer was never used up.
@test "loaded at startup, then sourced again by hand: the notice" {
  run run_plugin_tty "$_STUBS$_DISPATCH_READY
mkdir -p \$(_zpun_state_dir)
_zpun_rate_limit_stamp
_zpun_dispatch
print -r -- 'rm -f \$(_zpun_rate_limit_stamp_path); _dispatch_ready' > \$TMP_DIR/late.zsh" \
    'P1> ' $'source $TMP_DIR/late.zsh\n' \
    '(P2> |Update all)'
  _assert_notice
}

# ---------------------------------------------------------------------------
# A prompt can sit open while the package is upgraded somewhere else
# ---------------------------------------------------------------------------

# _NPM_ELSEWHERE — rc text: npm offers foo 1.0.0 → 1.1.0, and foo is upgraded
# to 1.2.0 by hand while the question is on screen.
_NPM_ELSEWHERE='
path=( $TMP_DIR/bin $path )
print 1.0.0 > $TMP_DIR/installed
_zpun_collect_outdated() { print -r -- $'\''npm\tfoo\t1.0.0\t1.1.0'\'' }
functions -c _zpun_ui_read_choice _real_read_choice
_zpun_ui_read_choice() {
  [[ $1 == *"$_CHANGE_AT"* ]] && print 1.2.0 > $TMP_DIR/installed
  _real_read_choice "$@"
}
'

# _stub_npm — npm whose one global, foo, has its version in $TMP_DIR/installed.
_stub_npm() {
  _stub npm <<EOF_NPM
#!/bin/bash
case "\$1" in
  ls) echo "/p/lib:lib@"; echo "/p/lib/node_modules/foo:foo@\$(cat $TMP_DIR/installed)" ;;
  install) echo "\${3##*@}" > $TMP_DIR/installed ;;
esac
EOF_NPM
}

@test "answering an old prompt with y does not downgrade" {
  _stub_npm
  run run_plugin_tty "$_NPM_ELSEWHERE
_CHANGE_AT='Update all'" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"foo is now 1.2.0, skipped"* ]] || return 1
  [ "$(cat "$TMP_DIR/installed")" = "1.2.0" ]
}

@test "answering an old per-package prompt with y does not downgrade" {
  _stub_npm
  run run_plugin_tty "$_NPM_ELSEWHERE
_CHANGE_AT='update npm foo'" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' s \
    'update npm foo*\]' y \
    'P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"foo is now 1.2.0, skipped"* ]] || return 1
  [ "$(cat "$TMP_DIR/installed")" = "1.2.0" ]
}

@test "Ctrl-C while the installed version is being checked installs nothing" {
  _stub npm <<'EOF_NPM'
#!/bin/bash
case "$1" in
  ls) echo CHECKING >&2; echo CHECKING > /dev/tty; sleep 3; echo "/p/lib/node_modules/foo:foo@1.0.0" ;;
  install) echo "START:foo" ;;
esac
EOF_NPM
  run run_plugin_tty "
path=( \$TMP_DIR/bin \$path )
_zpun_collect_outdated() { print -r -- \$'npm\tfoo\t1.0.0\t1.1.0' }" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'CHECKING' $'\003' \
    'P2> '
  _assert_stopped
}

# ---------------------------------------------------------------------------
# --now always says something
# ---------------------------------------------------------------------------

# _BG_SCAN — rc text: a background scan that runs until $TMP_DIR/go exists,
# and counts how often a scan started. A scan by --now itself doesn't wait.
_BG_SCAN='
_zpun_collect_outdated() {
  print x >> $TMP_DIR/scans
  integer n=0
  while [[ ! -e $TMP_DIR/go ]] && (( n++ < 200 )); do sleep 0.05; done
  _results
}
_results() { [[ -n $NOTHING ]] || print -r -- $'\''brew\tgh\t1\t2'\'' }
_zpun_ui_status() { print -u2 -r -- "STATUS:$*" }
_zpun_dispatch
while [[ ! -e $TMP_DIR/scans ]]; do sleep 0.05; done
_when() {   # _when <file> <command…>: run it once the file exists, or give up
  integer n=0
  while [[ ! -e $TMP_DIR/$1 ]] && (( n++ < 200 )); do sleep 0.05; done
  shift; [[ -d $TMP_DIR ]] && sleep 0.3 && "$@"
}
_when waiting touch $TMP_DIR/go &!
'

@test "--now during this shell's own scan waits for it, then prompts" {
  run run_plugin_tty "$_STUBS$_BG_SCAN" \
    'P1> ' $'touch $TMP_DIR/waiting; zsh-pkg-update-nag --now; st\n' \
    'STATUS:Waiting*Update all*›' y \
    'TTY(OK|BAD)*P2> ' $'\n' \
    'P3> '
  _assert_listed_once
  [[ "$output" == *"UPGRADED:gh"*"TTYOK"* ]] || return 1
  [ "$(wc -l < "$TMP_DIR/scans")" -eq 1 ]
}

@test "--now during this shell's own scan that finds nothing says so, once" {
  run run_plugin_tty "NOTHING=1
$_STUBS$_BG_SCAN" \
    'P1> ' $'touch $TMP_DIR/waiting; zsh-pkg-update-nag --now\n' \
    'P2> ' $'\n' \
    'P3> '
  [ "$status" -eq 0 ]
  [ "$(grep -c 'All packages up to date\.' <<< "$output")" -eq 1 ]
}

@test "--now scans itself if the scan it waited for failed" {
  # Kill the worker from outside while --now is waiting for it.
  run run_plugin_tty "$_STUBS$_BG_SCAN
_kill_scan() { kill -TERM \$(<\$(_zpun_state_dir)/scan.\$\$); touch \$TMP_DIR/go }
_when killit _kill_scan &!" \
    'P1> ' $'touch $TMP_DIR/killit; zsh-pkg-update-nag --now\n' \
    'STATUS:Waiting*Update all*›' n \
    'P2> '
  _assert_listed_once
}

@test "Ctrl-C while --now waits: the scan keeps its lock and still delivers" {
  run run_plugin_tty "$_STUBS$_BG_SCAN" \
    'P1> ' $'zsh-pkg-update-nag --now; st\n' \
    'STATUS:Waiting' $'\003' \
    'Stopped*TTY(OK|BAD)*P2> ' $'ls $(_zpun_state_dir)/lock.d; touch $TMP_DIR/go; sleep 1\n' \
    'owner.*P3> '
  _assert_listed_once
  [[ "$output" == *"TTYOK"* ]] || return 1
  [[ "$output" != *"Update all"* ]] || return 1
}

@test "--now while another shell holds the lock says so" {
  run run_plugin_tty "$_STUBS
mkdir -p \$(_zpun_state_dir)/lock.d
: > \$(_zpun_state_dir)/lock.d/owner.other" \
    'P1> ' $'zsh-pkg-update-nag --now; st\n' \
    'TTY(OK|BAD)'
  [ "$status" -eq 0 ]
  [[ "$output" == *"Another shell is checking for or installing updates."*"TTYOK"* ]] || return 1
  [[ "$output" != *"available"* ]] || return 1
}

@test "--now while this shell's run is paused with Ctrl-Z points at fg" {
  _brew_slow
  run run_plugin_tty "$_REAL" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'START:gh' $'\032' \
    'P2> ' $'zsh-pkg-update-nag --now\n' \
    'fg*P3> ' $'fg\n' \
    'P4> '
  _assert_carried_on
  [[ "$output" == *"earlier run in this shell"* ]] || return 1
}

@test "--now with nothing to update says so" {
  run run_plugin_tty "_zpun_collect_outdated() { : }" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'P2> '
  [ "$status" -eq 0 ]
  [ "$(grep -c 'All packages up to date\.' <<< "$output")" -eq 1 ]
}

@test "--now when turned off by ZSH_PKG_UPDATE_NAG_DISABLE says so" {
  run run_plugin_zsh "ZSH_PKG_UPDATE_NAG_DISABLE=1 zsh-pkg-update-nag --now"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ZSH_PKG_UPDATE_NAG_DISABLE=1"* ]] || return 1
}

@test "--now when the state directory can't be written says so" {
  run run_plugin_zsh "XDG_STATE_HOME=/dev/null zsh-pkg-update-nag --now"
  [ "$status" -eq 0 ]
  [[ "$output" == *"can't write to /dev/null/zsh-pkg-update-nag"* ]] || return 1
}

# Output at startup would break p10k's instant prompt.
@test "the synchronous startup check stays silent when it has nothing to show" {
  local setup
  for setup in ':' 'mkdir -p $(_zpun_state_dir)/lock.d' 'export ZSH_PKG_UPDATE_NAG_DISABLE=1'; do
    run run_plugin_pty "_zpun_should_run() { [[ \${ZSH_PKG_UPDATE_NAG_DISABLE:-0} != 1 ]] }
_zpun_collect_outdated() { : }
$setup
ZSH_PKG_UPDATE_NAG_BACKGROUND=0 _zpun_dispatch"
    [ "$status" -eq 0 ]
    [ "$(tr -d '\n' <<< "$output")" = PTY_DONE ] || { echo "$setup: $output"; return 1; }
  done
}

# The lock covers the upgrades too, not only the scan it waited for.
@test "--now holds the lock while it upgrades with results it waited for" {
  run run_plugin_tty "$_STUBS$_BG_SCAN
_zpun_run_upgrade() { print -r -- LOCK:\$(ls \$(_zpun_state_dir)/lock.d) }" \
    'P1> ' $'touch $TMP_DIR/waiting; zsh-pkg-update-nag --now\n' \
    'STATUS:Waiting*Update all*›' y \
    'P2> ' $'print AFTER""WARDS:$(ls $(_zpun_state_dir))\n' \
    'P3> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"LOCK:owner."* ]] || return 1
  [[ "${output##*AFTERWARDS:}" != *"lock.d"* ]] || return 1
}

@test "--now does not prompt if another shell takes the lock as the wait ends" {
  run run_plugin_tty "$_STUBS$_BG_SCAN
functions -c _zpun_wait_for_own_scan _real_wait
_zpun_wait_for_own_scan() {
  _real_wait
  local rc=\$?
  mkdir \$(_zpun_state_dir)/lock.d; : > \$(_zpun_state_dir)/lock.d/owner.other
  return \$rc
}" \
    'P1> ' $'touch $TMP_DIR/waiting; zsh-pkg-update-nag --now; st\n' \
    'STATUS:Waiting*TTY(OK|BAD)*P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"Another shell is checking"*"TTYOK"* ]] || return 1
  [[ "$output" != *"Update all"* ]] || return 1
  # The results are not lost: they arrive as a notice.
  [[ "$output" == *"1 update available"* ]] || return 1
}

# Suspending here would leave this shell believing its input is still captured.
@test "Ctrl-Z while --now waits does nothing: the wait goes on to the prompt" {
  run run_plugin_tty "$_STUBS$_BG_SCAN" \
    'P1> ' $'touch $TMP_DIR/waiting; zsh-pkg-update-nag --now; print CAP""TURE:${+_ZPUN_TTY_SAVED}; st\n' \
    'STATUS:Waiting' $'\032' \
    'Update all*›' n \
    'CAPTURE:*TTY(OK|BAD)*P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"CAPTURE:0"*"TTYOK"* ]] || return 1
  [[ "$output" != *"suspended"* ]] || return 1
}

@test "Ctrl-Z then fg, result unknown: says so and starts nothing else" {
  _brew_slow
  run run_plugin_tty "$_REAL" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'Update all*›' y \
    'START:gh' $'\032' \
    'P2> ' $'chmod 500 $(_zpun_state_dir); fg\n' \
    'P3> ' $'chmod 700 $(_zpun_state_dir)\n' \
    'P4> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"END:gh"*"could not tell"* ]] || return 1
  [[ "$output" != *"START:foo"* ]] || return 1
  [[ "$output" != *"Ctrl-C"* ]] || return 1
}

# _BROKEN — rc text: npm's scan fails, everything else is off.
_BROKEN='
for m in brew pnpm bun uv gem cargo; do typeset -g zsh_pkg_update_nag_$m=off; done
_zpun_timeout_prefix() { print false }
'

@test "--now does not claim everything is up to date when a scan failed" {
  run run_plugin_tty "$_BROKEN" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not be checked"* ]] || return 1
  [[ "$output" != *"up to date"* ]] || return 1
}

@test "--now does not claim that either when the scan it waited for failed" {
  run run_plugin_tty "$_BROKEN
functions -c _zpun_collect_outdated _real_collect
_zpun_collect_outdated() { sleep 2; _real_collect }
_zpun_dispatch" \
    'P1> ' $'zsh-pkg-update-nag --now\n' \
    'P2> '
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not be checked"* ]] || return 1
  [[ "$output" != *"up to date"* ]] || return 1
}
