# Config defaults, user-config loading, and per-manager enablement checks.

# _zpun_config_load — set defaults, then source the user's config if present.
# Idempotent; safe to call multiple times.
_zpun_config_load() {
  emulate -L zsh
  setopt local_options

  : ${zsh_pkg_update_nag_interval_hours:=4}
  : ${zsh_pkg_update_nag_brew:=all}
  : ${zsh_pkg_update_nag_npm:=all}
  : ${zsh_pkg_update_nag_pnpm:=all}
  : ${zsh_pkg_update_nag_bun:=all}
  : ${zsh_pkg_update_nag_uv:=all}
  : ${zsh_pkg_update_nag_gem:=off}
  : ${zsh_pkg_update_nag_cargo:=all}
  : ${zsh_pkg_update_nag_mise:=all}
  : ${zsh_pkg_update_nag_go:=all}
  : ${zsh_pkg_update_nag_min_age:=0}

  # Whether Homebrew runs its own confirmation prompt during an upgrade.
  # Homebrew defaults to ask-mode: `brew upgrade` prints the plan and prompts
  # whenever it pulls in dependencies, dependents, or packages beyond the named
  # one. We invoke brew once per package, so that asks once per such package,
  # after the user already answered the nag prompt.
  #
  # On (the default) leaves brew alone. Deliberately not suppressed by default:
  # brew asks only when the plan exceeds the named package, so those prompts are
  # the only place dependent upgrades surface — the nag summary lists just the
  # named packages and can't show them. Set to "off" to pass `--yes` and accept
  # the plan unseen, matching the other six managers, which never re-confirm.
  : ${zsh_pkg_update_nag_brew_ask:=on}

  # Presentation mode at the session-start nag:
  #   prompt   — render the summary and block on the [Y/n/s] upgrade prompt (default).
  #   reminder — render the summary and print a one-line instruction to upgrade
  #              on demand; never prompt. Nothing is read from the terminal.
  : ${zsh_pkg_update_nag_mode:=prompt}
  # Command suggested by reminder mode. Point it at whatever entry point you use
  # to run the upgrade interactively (an alias, a wrapper function, etc.).
  : ${zsh_pkg_update_nag_reminder_command:="zsh-pkg-update-nag --now"}

  local config_path=${ZSH_PKG_UPDATE_NAG_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/zsh-pkg-update-nag/config.zsh}
  if [[ -r $config_path ]]; then
    source "$config_path"
  fi
}

# _zpun_manager_enabled <manager> — 0 if this manager should be scanned, 1 if skipped.
# A manager is enabled if its config variable is "all" or names a package.
# An array whose only entry is "all" or "off" means the same as the string.
_zpun_manager_enabled() {
  emulate -L zsh
  setopt local_options extended_glob

  local manager=$1
  local varname="zsh_pkg_update_nag_${manager}"
  local -a as_array
  local as_string

  # Capture both scalar and array forms.
  if [[ ${(t)${(P)varname}} == *array* ]]; then
    as_array=( "${(@P)varname}" )
    # An array can contain only empty values (e.g. ("$OPTIONAL_PACKAGE")).
    # Treat it like a blank scalar: it names no package, not every package.
    as_array=( "${(@)as_array:#[[:space:]]#}" )
    (( ${#as_array} )) || return 1
    [[ ${#as_array} == 1 && ${as_array[1]} == off ]] && return 1
    return 0
  fi

  as_string=${(P)varname}
  # Only whitespace names no package. It must not read as "no restriction".
  [[ $as_string == off || -z ${as_string//[[:space:]]/} ]] && return 1
  return 0
}

# _zpun_manager_allowlist <manager> — echo the allowlist for this manager.
# Empty output alone is ambiguous; check whether the manager is enabled.
_zpun_manager_allowlist() {
  emulate -L zsh
  setopt local_options extended_glob

  local manager=$1
  local varname="zsh_pkg_update_nag_${manager}"
  local -a as_array
  local as_string

  if [[ ${(t)${(P)varname}} == *array* ]]; then
    as_array=( "${(@P)varname}" )
    as_array=( "${(@)as_array:#[[:space:]]#}" )
    [[ ${#as_array} == 1 && ${as_array[1]} == all ]] && return 0
    print -r -- "${(F)as_array}"
    return 0
  fi

  as_string=${(P)varname}
  if [[ $as_string == all ]]; then
    return 0
  fi
  # A scalar that isn't "all" or "off" is treated as a whitespace-separated list.
  local IFS=$' \t\n'
  as_array=( ${=as_string} )
  print -r -- "${(F)as_array}"
}

# _zpun_filter_by_allowlist <manager> — read TSV from stdin, drop rows whose
# first field isn't in the manager's allowlist (only "all" is pass-through).
_zpun_filter_by_allowlist() {
  emulate -L zsh
  setopt local_options

  local manager=$1
  local -a allow
  allow=( ${(f)"$(_zpun_manager_allowlist "$manager")"} )
  allow=( ${allow:#} )

  if (( ${#allow} == 0 )); then
    if _zpun_manager_enabled "$manager"; then
      cat
    else
      # Drain provider output but never turn an empty list into "all".
      cat >/dev/null
    fi
    return
  fi

  local line name
  while IFS= read -r line; do
    name=${line%%$'\t'*}
    if (( ${allow[(Ie)$name]} )); then
      print -r -- "$line"
    fi
  done
}

_zpun_state_dir() {
  emulate -L zsh
  setopt local_options
  print -r -- "${XDG_STATE_HOME:-$HOME/.local/state}/zsh-pkg-update-nag"
}

# _zpun_pending_path — per-shell pending file, keyed by PID. Scan results
# belong to the shell that spawned them, so a cross-shell precmd can no
# longer consume another window's scan and pop a presentation (with its
# blocking prompt) there. zsh keeps $$ as the parent shell's PID inside
# subshells, so the parent, the deferred subshell it forks, and the precmd
# hook all agree on the name. (The legacy shared name was "pending_updates";
# a stale legacy file is harmless and simply never gets consumed — the rate
# limit gates the next real scan.)
_zpun_pending_path() {
  emulate -L zsh
  setopt local_options
  print -r -- "$(_zpun_state_dir)/pending.$$"
}

# _zpun_own_scan_pid <state-dir> — 0, with the worker's PID in REPLY, when a
# scan launched by this shell is still running. The launching shell records the
# worker in scan.$$; since `exec zsh` keeps both $$ and its children, this also
# recognizes a scan started by the shell we replaced. A recorded PID that is
# alive may still be a stranger's (reused after a crash), so its parent must be
# us. Otherwise removes the file and returns 1. `ps` runs only when the file
# exists, so an ordinary startup pays for one file test.
_zpun_own_scan_pid() {
  emulate -L zsh
  setopt local_options
  local scan=$1/scan.$$ pid parent
  REPLY=
  [[ -e $scan ]] || return 1
  pid=$(<"$scan") 2>/dev/null
  if [[ $pid == <-> ]] && kill -0 $pid 2>/dev/null; then
    parent=$(ps -o ppid= -p $pid 2>/dev/null)
    if [[ ${parent// /} == $$ ]]; then
      REPLY=$pid
      return 0
    fi
  fi
  rm -f "$scan" 2>/dev/null
  return 1
}

# _zpun_pending_owner_alive <pending-file> — 0 when the shell that owns the
# file (the PID in pending.<pid>, pending.<pid>.adopted or scan.<pid>) is still
# running. Such a file is NOT a leftover: its
# owner is merely busy in a foreground command and will consume it at its
# next prompt. `kill -0` is a builtin, so this costs no fork. A PID reused by
# an unrelated process reads as alive, which errs on the side of leaving
# the file alone.
_zpun_pending_owner_alive() {
  emulate -L zsh
  setopt local_options
  local pid=${${1##*/(pending|scan).}%.adopted}
  [[ $pid == <-> ]] || return 1
  kill -0 $pid 2>/dev/null
}

# _zpun_pending_leftovers <own-pending> — set reply to the pending files in
# <own-pending>'s directory left by shells that have died, excluding
# <own-pending> itself and in-progress `.tmp` writes. <own-pending>.adopted
# counts as left behind: it holds results of the shell this one replaced
# through `exec`. Files over an hour old are deleted instead of returned:
# stale enough to let the rate limit govern the next real scan. Dead shells'
# scan.<pid> files are deleted too. Runs on the startup path, so it is
# fork-free unless there is something to delete: the directory comes from the
# argument rather than a $(_zpun_state_dir) subshell, and the glob qualifier
# `mm+60` does the age test without `date`/`stat` (`mh+1` would mean two hours:
# zsh drops the fraction before comparing).
_zpun_pending_leftovers() {
  emulate -L zsh
  setopt local_options extended_glob
  local own=$1
  local dir=${own:h}
  local -a candidates stale
  local f
  candidates=( $dir/pending.<->(|.adopted)(N) )
  stale=( $dir/pending.<->(|.adopted)(Nmm+60) )
  reply=()
  for f in "${candidates[@]}"; do
    [[ $f == "$own" ]] && continue
    [[ $f != "$own.adopted" ]] && _zpun_pending_owner_alive "$f" && continue
    if (( ${stale[(Ie)$f]} )); then
      rm -f "$f" 2>/dev/null
    else
      reply+=( "$f" )
    fi
  done
  for f in $dir/scan.<->(N); do
    [[ $f == */scan.$$ ]] || _zpun_pending_owner_alive "$f" || rm -f "$f" 2>/dev/null
  done
  return 0
}

_zpun_age_cache_path() {
  emulate -L zsh
  setopt local_options
  print -r -- "$(_zpun_state_dir)/age_cache.tsv"
}

_zpun_debug_log_path() {
  emulate -L zsh
  setopt local_options
  local dir=$(_zpun_state_dir)
  [[ -d $dir ]] || mkdir -p "$dir" 2>/dev/null
  print -r -- "$dir/debug.log"
}

# _zpun_debug_log <message…> — append a line to the debug log if enabled.
_zpun_debug_log() {
  emulate -L zsh
  setopt local_options

  [[ ${ZSH_PKG_UPDATE_NAG_DEBUG:-0} == 1 ]] || return 0
  local ts=$(date +%Y-%m-%dT%H:%M:%S)
  print -r -- "[$ts] $*" >> "$(_zpun_debug_log_path)" 2>/dev/null
}
