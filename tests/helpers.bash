#!/usr/bin/env bash
# Shared bats helpers: isolated state/config dirs, fixture-PATH setup, and a
# convenience function to run zsh with the plugin sourced.

setup_env() {
  TMP_DIR="$(mktemp -d -t zpun.XXXXXX)"
  export XDG_STATE_HOME="$TMP_DIR/state"
  export XDG_CONFIG_HOME="$TMP_DIR/config"
  mkdir -p "$XDG_STATE_HOME" "$XDG_CONFIG_HOME"

  # Stub PATH: only our fixtures + coreutils-ish essentials.
  local plugin_root
  plugin_root="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export ZPUN_PLUGIN_ROOT="$plugin_root"
  export PATH="$plugin_root/tests/fixtures:/usr/bin:/bin:/usr/sbin:/sbin"

  unset ZSH_PKG_UPDATE_NAG_DISABLE
  unset ZSH_PKG_UPDATE_NAG_FORCE
  unset ZSH_PKG_UPDATE_NAG_SSH
  unset ZSH_PKG_UPDATE_NAG_DEBUG
  unset NO_COLOR
}

teardown_env() {
  rm -rf "$TMP_DIR"
}

# _stub <command> — install stdin as an executable in $TMP_DIR/bin. Put that
# directory ahead of the fixtures on PATH to use it.
_stub() {
  mkdir -p "$TMP_DIR/bin"
  cat > "$TMP_DIR/bin/$1"
  chmod +x "$TMP_DIR/bin/$1"
}

# run_plugin_zsh <zsh -c args…> — invoke zsh in a way that sources the plugin.
# We bypass interactive guards by sourcing the library files directly and
# calling functions rather than relying on the source-time auto-run.
# stdin is empty, so a prompt that shouldn't be there fails the test instead
# of waiting for a key.
run_plugin_zsh() {
  env -i HOME="$HOME" PATH="$PATH" TERM=xterm-256color \
    ZDOTDIR="$TMP_DIR" \
    XDG_STATE_HOME="$XDG_STATE_HOME" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" \
    ZPUN_FIXTURE_BREW="${ZPUN_FIXTURE_BREW:-}" \
    ZPUN_FIXTURE_NPM="${ZPUN_FIXTURE_NPM:-}" \
    ZPUN_FIXTURE_NPM_AGE="${ZPUN_FIXTURE_NPM_AGE:-}" \
    ZPUN_FIXTURE_NPM_VERSIONS="${ZPUN_FIXTURE_NPM_VERSIONS:-}" \
    ZPUN_FIXTURE_PNPM="${ZPUN_FIXTURE_PNPM:-}" \
    ZPUN_FIXTURE_BUN="${ZPUN_FIXTURE_BUN:-}" \
    ZPUN_FIXTURE_BUN_ADD="${ZPUN_FIXTURE_BUN_ADD:-}" \
    ZPUN_FIXTURE_UV="${ZPUN_FIXTURE_UV:-}" \
    ZPUN_FIXTURE_GEM="${ZPUN_FIXTURE_GEM:-}" \
    ZPUN_FIXTURE_CARGO="${ZPUN_FIXTURE_CARGO:-}" \
    CARGO_HOME="${CARGO_HOME:-}" \
    ZPUN_FIXTURE_CURL="${ZPUN_FIXTURE_CURL:-}" \
    ZSH_PKG_UPDATE_NAG_FORCE="${ZSH_PKG_UPDATE_NAG_FORCE:-}" \
    ZSH_PKG_UPDATE_NAG_DEBUG="${ZSH_PKG_UPDATE_NAG_DEBUG:-}" \
    ZSH_PKG_UPDATE_NAG_MIN_AGE_LOOKUP_PARALLELISM="${ZSH_PKG_UPDATE_NAG_MIN_AGE_LOOKUP_PARALLELISM:-}" \
    ZSH_PKG_UPDATE_NAG_MIN_AGE_LIST_TTL="${ZSH_PKG_UPDATE_NAG_MIN_AGE_LIST_TTL:-}" \
    ZSH_PKG_UPDATE_NAG_NO_AUTORUN=1 \
    zsh -c "
      source '$ZPUN_PLUGIN_ROOT/zsh-pkg-update-nag.plugin.zsh'
      # The plugin no longer sources providers or min_age at load — they're
      # loaded on demand by _zpun_collect_outdated. Tests that call
      # _zpun_provider_<m> or _zpun_min_age_* directly need them present in
      # the current shell, so we source them eagerly here.
      for _zpun_test_provider in '$ZPUN_PLUGIN_ROOT'/lib/providers/*.zsh; do
        source \"\$_zpun_test_provider\"
      done
      source '$ZPUN_PLUGIN_ROOT/lib/min_age.zsh'
      _zpun_config_load
      $1
    " < /dev/null
}

# run_plugin_pty <zsh script> [typeahead answer] — like run_plugin_zsh, but
# the script runs with a pseudo-terminal on stdin (via zsh/zpty), so tty-mode
# code paths execute for real. The script's output is printed with CRs
# stripped. A helper `tty_flag <flag>` (prints on/off from `stty -a`) is
# predefined. With [typeahead answer]: once the script prints READY, type
# <typeahead>, and once it prints DRAINED, type <answer>. Each wait gives up
# after 10 s, printing TIMEOUT:<what it waited for> and returning 1.
run_plugin_pty() {
  cat > "$TMP_DIR/pty.zsh" <<EOF
source '$ZPUN_PLUGIN_ROOT/zsh-pkg-update-nag.plugin.zsh'
_zpun_config_load
tty_flag() {
  local cur=" \${\$(stty -a)//[;\$'\n'\$'\t']/ } "
  [[ \$cur == *" \$1 "* ]] && print on || print off
}
$1
print -r -- PTY_DONE
EOF
  run_plugin_zsh "
    zmodload zsh/zpty zsh/zselect zsh/datetime
    zpty -b _t 'zsh -f $TMP_DIR/pty.zsh'
    local out= chunk=
    _await() {
      float deadline=\$(( EPOCHREALTIME + 10 ))
      until [[ \$out == *\$1* ]]; do
        if zpty -r -t _t chunk 2>/dev/null; then
          out+=\$chunk
        elif (( EPOCHREALTIME > deadline )); then
          print -r -- \"\$out\"
          print -r -- \"TIMEOUT:\$1\"
          zpty -d _t
          exit 1
        else
          zselect -t 5
        fi
      done
    }
    if [[ -n '${2:-}' ]]; then
      _await READY
      zpty -w -n _t '${2:-}'
      _await DRAINED
      zpty -w -n _t '${3:-}'
    fi
    _await PTY_DONE
    zpty -d _t
    print -r -- \"\${out//\$'\\r'/}\"
  "
}

# run_plugin_tty <rc> [<wait-glob> <keys>]… — drive a real interactive zsh in
# a pseudo-terminal, the way a person would. Its .zshrc sources the plugin
# (without auto-running it), then runs <rc>. Prompts read "P1> ", "P2> ", …,
# so a wait-glob can name the prompt it expects. For each pair: wait up to
# 10 s for output matching <wait-glob>, then type <keys>. Prints the session's
# output with CRs stripped. If a wait times out, prints TIMEOUT:<wait-glob>
# last and returns 1. The final <keys> may be omitted.
run_plugin_tty() {
  local rc=$1; shift
  cat > "$TMP_DIR/.zshrc" <<EOF_RC
unset zle_bracketed_paste
TMP_DIR='$TMP_DIR'
integer _prompt_n=0
_prompt_count() { (( ++_prompt_n )); PS1="P\${_prompt_n}> " }
source '$ZPUN_PLUGIN_ROOT/zsh-pkg-update-nag.plugin.zsh'
precmd_functions=( _prompt_count )
$rc
EOF_RC
  local steps="" step
  for step in "$@"; do steps+=" $(printf '%q' "$step")"; done
  # -d skips the system-wide rc files, which differ between CI images.
  run_plugin_zsh "
    zmodload zsh/zpty zsh/zselect zsh/datetime
    zpty -b _t 'zsh -d -i'
    local out= seen= chunk= pat= keys=
    float deadline
    set -- $steps
    while (( \$# )); do
      pat=\$1 keys=\${2-}
      shift; (( \$# )) && shift
      deadline=\$(( EPOCHREALTIME + 10 ))
      until [[ \$seen == *\${~pat}* ]]; do
        if zpty -r -t _t chunk 2>/dev/null; then
          seen+=\$chunk
          continue
        fi
        if (( EPOCHREALTIME > deadline )); then
          print -r -- \"\${\${:-\$out\$seen}//\$'\\r'/}\"
          print -r -- \"TIMEOUT:\$pat\"
          zpty -d _t
          return 1
        fi
        zselect -t 5
      done
      out+=\$seen seen=
      [[ -n \$keys ]] && zpty -w -n _t \"\$keys\"
    done
    zpty -d _t
    print -r -- \"\${out//\$'\\r'/}\"
  "
}
