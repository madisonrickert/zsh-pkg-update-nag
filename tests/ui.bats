#!/usr/bin/env bats

load helpers

setup()    { setup_env ; }
teardown() { teardown_env ; }

@test "summary renders all groups" {
  run run_plugin_zsh "NO_COLOR=1 _zpun_ui_render_summary $'brew\tgh\t2.60.0\t2.62.0' $'brew\tfd\t10.1.0\t10.2.0' $'npm\tpnpm\t9.0.0\t9.5.1'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"3 updates available"* ]] || return 1
  [[ "$output" == *"Homebrew"* ]] || return 1
  [[ "$output" == *"npm (global)"* ]] || return 1
  [[ "$output" == *"gh"* ]] || return 1
  [[ "$output" == *"pnpm"* ]] || return 1
}

@test "summary pluralizes correctly for single update" {
  run run_plugin_zsh "NO_COLOR=1 _zpun_ui_render_summary $'brew\tgh\t2.60.0\t2.62.0'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 update available"* ]] || return 1
  [[ "$output" != *"1 updates"* ]] || return 1
}

@test "NO_COLOR disables escape sequences" {
  NO_COLOR=1 run run_plugin_zsh "_zpun_ui_render_summary $'brew\tgh\t2.60.0\t2.62.0'"
  [ "$status" -eq 0 ]
  # No ANSI CSI anywhere.
  [[ "$output" != *$'\x1b['* ]] || return 1
}

@test "summary preserves literal % in pkg/version under print -P" {
  # Force the color path so the print -P branch executes; without a TTY
  # _zpun_ui_color_enabled would otherwise short-circuit.
  run run_plugin_zsh "
    _zpun_ui_color_enabled() { return 0 }
    _zpun_ui_render_summary $'brew\t100%cool\t1.0%a\t2.0%b'
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"100%cool"* ]] || return 1
  [[ "$output" == *"1.0%a"* ]] || return 1
  [[ "$output" == *"2.0%b"* ]] || return 1
}

@test "_zpun_ui_say preserves literal % in caller-supplied text" {
  run run_plugin_zsh '
    _zpun_ui_color_enabled() { return 0 }
    _zpun_ui_say err "upgrade failed for npm 100%-pkg"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"100%-pkg"* ]] || return 1
}

@test "progress dispatcher fans out to every registered hook" {
  run run_plugin_zsh '
    typeset -ga seen=()
    _hook_a() { seen+=( "a:$*" ) }
    _hook_b() { seen+=( "b:$*" ) }
    _zpun_progress_hooks=( _hook_a _hook_b )
    _zpun_progress_emit "checking foo"
    _zpun_progress_emit "querying bar"
    print -l -- "${seen[@]}"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"a:checking foo"* ]] || return 1
  [[ "$output" == *"b:checking foo"* ]] || return 1
  [[ "$output" == *"a:querying bar"* ]] || return 1
  [[ "$output" == *"b:querying bar"* ]] || return 1
}

@test "progress hooks default to forwarding to the spinner status" {
  run run_plugin_zsh '
    print -r -- "${_zpun_progress_hooks[@]}"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"_zpun_progress_to_status"* ]] || return 1
}

@test "progress emit is a no-op when no hooks are registered" {
  run run_plugin_zsh '
    _zpun_progress_hooks=()
    _zpun_progress_emit "should reach nobody" && echo OK
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"OK"* ]] || return 1
}

@test "read_choice: valid keypress passes through unchanged" {
  run run_plugin_zsh '
    _zpun_ui_read_choice "p" "yns" "y" < <(printf "s")
    print -r -- "[$REPLY]"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"[s]"* ]] || return 1
}

@test "read_choice: ESC maps to 'n' when n is in the valid set" {
  run run_plugin_zsh '
    _zpun_ui_read_choice "p" "yns" "y" < <(printf "\033")
    print -r -- "[$REPLY]"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"[n]"* ]] || return 1
}

@test "read_choice: ESC falls back to default when n is not valid" {
  run run_plugin_zsh '
    _zpun_ui_read_choice "p" "ya" "y" < <(printf "\033")
    print -r -- "[$REPLY]"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"[y]"* ]] || return 1
}

@test "read_choice: unrecognised key declines when n is in the valid set" {
  run run_plugin_zsh '
    _zpun_ui_read_choice "p" "yns" "y" < <(printf "w")
    print -r -- "[$REPLY]"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"[n]"* ]] || return 1
}

@test "read_choice: unrecognised key falls back to default when n is not valid" {
  run run_plugin_zsh '
    _zpun_ui_read_choice "p" "ya" "y" < <(printf "w")
    print -r -- "[$REPLY]"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"[y]"* ]] || return 1
}

@test "input_capture is a no-op when stdin isn't a TTY" {
  run run_plugin_zsh '
    _zpun_input_capture_begin
    print -r -- "saved=${_ZPUN_TTY_SAVED-unset}"
    print -r -- "buffer=${_ZPUN_INPUT_BUFFER-unset}"
    _zpun_input_capture_end
    print -r -- "OK"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"saved=unset"* ]] || return 1
  [[ "$output" == *"buffer=unset"* ]] || return 1
  [[ "$output" == *"OK"* ]] || return 1
}

@test "input_capture_end is idempotent" {
  run run_plugin_zsh '
    typeset -g _ZPUN_TTY_SAVED=""
    typeset -g _ZPUN_INPUT_BUFFER=""
    _zpun_input_capture_end
    _zpun_input_capture_end
    print -r -- "saved=${_ZPUN_TTY_SAVED-unset}"
    print -r -- "buffer=${_ZPUN_INPUT_BUFFER-unset}"
    print -r -- "OK"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"saved=unset"* ]] || return 1
  [[ "$output" == *"buffer=unset"* ]] || return 1
  [[ "$output" == *"OK"* ]] || return 1
}

@test "check-env reports manager status" {
  run run_plugin_zsh "_zpun_ui_print_env"
  [ "$status" -eq 0 ]
  [[ "$output" == *"zsh-pkg-update-nag"* ]] || return 1
  [[ "$output" == *"managers:"* ]] || return 1
  [[ "$output" == *"brew:"* ]] || return 1
  [[ "$output" == *"npm:"* ]] || return 1
  [[ "$output" == *"uv:"* ]] || return 1
  [[ "$output" == *"gem:"* ]] || return 1
}

# ---------------------------------------------------------------------------
# tty handling. Ending the capture restores the tty at once: verbatim if
# nothing else touched it while we held it; otherwise only what we changed is
# put back, so another program's change is never clobbered by a stale
# snapshot.
# ---------------------------------------------------------------------------

@test "tty_apply: the undo list covers only the flags it actually changed" {
  run run_plugin_pty '
    stty echo icanon
    _zpun_tty_apply -icanon echo
    print -r -- "undo=[${${(@ps:\t:)REPLY}[3]}]"
    _zpun_tty_undo "$REPLY"
  '
  [ "$status" -eq 0 ]
  # echo was already on: unchanged, so it is not in the undo list.
  [[ "$output" == *"undo=[icanon]"* ]] || return 1
}

@test "input_capture: a non-interactive run gets its tty back" {
  run run_plugin_pty '
    stty echo icanon
    _zpun_input_capture_begin
    print -r -- "held: echo=$(tty_flag echo) icanon=$(tty_flag icanon)"
    _zpun_input_capture_end
    print -r -- "ended: echo=$(tty_flag echo) icanon=$(tty_flag icanon)"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"held: echo=off icanon=off"* ]] || return 1
  [[ "$output" == *"ended: echo=on icanon=on"* ]] || return 1
}

@test "tty_undo: min and time survive a concurrent change" {
  run run_plugin_pty '
    stty -icanon ixon min 0 time 5
    _zpun_tty_apply -echo -icanon
    stty -ixon   # something else changes the tty while we hold it
    _zpun_tty_undo "$REPLY"
    stty -a
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"min = 0"* ]] || return 1
  [[ "$output" == *"time = 5"* ]] || return 1
}

@test "input_capture: unchanged tty is restored verbatim (echo-off start stays off)" {
  run run_plugin_pty '
    stty -echo icanon
    _zpun_input_capture_begin
    _zpun_input_capture_end
    print -r -- "ended: echo=$(tty_flag echo) icanon=$(tty_flag icanon)"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"ended: echo=off icanon=on"* ]] || return 1
}

@test "input_capture: a concurrent tty change survives; only our flags flip back" {
  run run_plugin_pty '
    stty echo icanon ixon
    _zpun_input_capture_begin
    stty -ixon   # something else changes the tty while we hold it
    _zpun_input_capture_end
    print -r -- "ended: echo=$(tty_flag echo) icanon=$(tty_flag icanon) ixon=$(tty_flag ixon)"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"ended: echo=on icanon=on ixon=off"* ]] || return 1
}

@test "has_typed_input: leaves the tty exactly as it found it" {
  run run_plugin_pty '
    stty echo icanon
    _zpun_has_typed_input
    print -r -- "after: echo=$(tty_flag echo) icanon=$(tty_flag icanon)"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"after: echo=on icanon=on"* ]] || return 1
}

# read_choice runs in the calling shell (REPLY, not $(...)): type-ahead it
# drains before reading must survive in _ZPUN_INPUT_BUFFER to be replayed,
# rather than vanishing with a subshell's copy.
@test "read_choice: type-ahead drained during a capture survives for replay" {
  run run_plugin_pty '
    stty echo icanon
    _zpun_input_capture_begin
    functions -c _zpun_input_capture_drain _real_drain
    _zpun_input_capture_drain() { _real_drain; print -r -- DRAINED }
    print -r -- READY
    zmodload zsh/zselect
    zselect -t 1000 -r 0   # until "abc" is typed, queued while captured
    sleep 0.2
    _zpun_ui_read_choice "P?" yn y 2>/dev/null
    print -r -- "choice=[$REPLY] buffer=[$_ZPUN_INPUT_BUFFER]"
  ' abc y
  [ "$status" -eq 0 ]
  [[ "$output" == *"choice=[y] buffer=[abc]"* ]] || return 1
}
