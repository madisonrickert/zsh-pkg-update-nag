# zsh-pkg-update-nag — on-demand, rate-limited global-package update prompts.

# Resolve this file's directory whether we were sourced directly or through OMZ.
typeset -g _ZPUN_DIR="${${(%):-%x}:A:h}"

# Expose the shipped completion (_zsh-pkg-update-nag) to the completion system.
# oh-my-zsh usually does this automatically for its plugins, but adding it
# explicitly makes standalone `source`-based installs work too.
fpath=("$_ZPUN_DIR" $fpath)

source "$_ZPUN_DIR/lib/config.zsh"
source "$_ZPUN_DIR/lib/rate_limit.zsh"
source "$_ZPUN_DIR/lib/ui.zsh"
# lib/min_age.zsh is sourced lazily by _zpun_collect_outdated (and by
# _zpun_ui_print_env for accurate diagnostics) only when the feature is
# enabled — it carries ~0.7 ms of source-time cost on a typical shell
# and the feature is off by default.
# Provider files (lib/providers/*.zsh) are intentionally NOT sourced here
# either. _zpun_collect_outdated re-sources the relevant one inside its
# per-manager timeout subshell, which is the only context that calls them.

# _zpun_should_run — returns 0 if the current environment is a good place to nag.
# Honors ZSH_PKG_UPDATE_NAG_DISABLE unconditionally; skips environmental guards
# when ZSH_PKG_UPDATE_NAG_FORCE=1 so `zsh-pkg-update-nag --now` works from any
# context (pipes, scripts, etc.).
_zpun_should_run() {
  emulate -L zsh
  setopt local_options

  [[ ${ZSH_PKG_UPDATE_NAG_DISABLE:-0} != 1 ]] || return 1
  [[ ${ZSH_PKG_UPDATE_NAG_FORCE:-0} == 1 ]] && return 0

  [[ -o interactive ]] || return 1
  [[ $TERM != dumb ]] || return 1
  [[ -t 0 && -t 1 ]] || return 1
  [[ -z $CI ]] || return 1
  [[ -z $INSIDE_EMACS ]] || return 1
  if [[ -n $SSH_CONNECTION || -n $SSH_CLIENT ]]; then
    [[ ${ZSH_PKG_UPDATE_NAG_SSH:-0} == 1 ]] || return 1
  fi
  return 0
}

# _zpun_min_age_active — 0 if min-age gating is enabled for at least one
# manager, 1 otherwise. Mirrors the inheritance rule of
# _zpun_min_age_threshold (per-manager override wins over the global,
# even when the override is 0) without needing lib/min_age.zsh loaded —
# the answer is what tells us whether sourcing it is worthwhile.
_zpun_min_age_active() {
  emulate -L zsh
  setopt local_options

  local m override_var t
  for m in ${_ZPUN_MANAGERS[@]}; do
    override_var="zsh_pkg_update_nag_min_age_${m}"
    # ${(P)+name}: "is the variable NAMED by override_var set" (indirect).
    # shuck: disable=C006
    if (( ${(P)+override_var} )); then
      t=${(P)override_var:-0}
    else
      t=${zsh_pkg_update_nag_min_age:-0}
    fi
    (( t > 0 )) && return 0
  done
  return 1
}

# _zpun_collect_outdated — runs each enabled provider with a timeout and
# aggregates their TSV output into an array. Lines: manager\tname\tcurrent\tlatest.
# Returns 1 if a provider failed or timed out, so rows are missing.
#
# A provider returns 0 for a good scan, with or without rows, and also when its
# tool isn't installed or can't list updates at all. 3 means it failed partway:
# the rows it printed are good, but there may be more. Anything else is a
# failure, and its output is not used.
_zpun_collect_outdated() {
  emulate -L zsh
  setopt local_options

  local manager provider_fn result line pkg_name pkg_latest threshold
  # Declared here, not inside the per-manager loop below: re-running `local`
  # on an already-set name inside a loop prints "name=value" to stdout (the
  # zsh pitfall noted in CLAUDE.md), which would land in the collector's
  # captured output as bogus package rows.
  local pkg_current pkg_rest target rc
  integer incomplete=0
  local -a timeout_cmd outdated_rows prefetch_args
  timeout_cmd=( ${(z)"$(_zpun_timeout_prefix)"} )

  # Source min-age helpers on demand. When the feature is fully off (the
  # default), we skip the whole file and the per-row gating below.
  #
  # Each provider's per-manager publish-date lookup
  # (_zpun_min_age_lookup_<m>) and any prefetch hook
  # (_zpun_min_age_prefetch_<m>) live in lib/providers/<m>.zsh, alongside
  # _zpun_provider_<m>. The provider files are also sourced inside the
  # per-manager timeout subshell below for the scan; that's a separate
  # process so the lookups defined there aren't visible to the parent.
  # When min-age is active we additionally source each enabled provider
  # in the parent so _zpun_min_age_satisfied / the prefetch dispatcher
  # can resolve the per-manager hooks. Sub-ms each on a 1µs/line basis;
  # gated on the same _zpun_min_age_active check so off-by-default users
  # pay nothing.
  local _have_min_age=0
  if _zpun_min_age_active; then
    source "$_ZPUN_DIR/lib/min_age.zsh"
    _have_min_age=1
    for manager in ${_ZPUN_MANAGERS[@]}; do
      _zpun_manager_enabled "$manager" || continue
      source "$_ZPUN_DIR/lib/providers/${manager}.zsh"
    done
  fi

  for manager in ${_ZPUN_MANAGERS[@]}; do
    _zpun_manager_enabled "$manager" || continue
    provider_fn="_zpun_provider_${manager}"

    _zpun_progress_emit "Checking ${_ZPUN_MANAGER_LABELS[$manager]:-$manager}…"

    result=$( "${timeout_cmd[@]}" zsh -c "source '$_ZPUN_DIR/lib/config.zsh'; _zpun_config_load; source '$_ZPUN_DIR/lib/providers/${manager}.zsh'; $provider_fn" 2>>"$(_zpun_debug_log_path)" )
    rc=$?
    if (( rc )); then
      incomplete=1
      _zpun_debug_log "provider $manager exited $rc"
    fi
    if (( rc == 0 || rc == 3 )); then
      outdated_rows=()
      while IFS= read -r line; do
        [[ -n $line ]] || continue
        outdated_rows+=( "$line" )
      done <<< "$result"

      (( ${#outdated_rows} )) || continue

      # Prefetch publish-date lookups in one batch when min-age is on for
      # this manager — the per-row _zpun_min_age_satisfied calls below then
      # see cache hits instead of going to brew/npm/curl one by one.
      if (( _have_min_age )); then
        threshold=$(_zpun_min_age_threshold "$manager")
        if (( threshold > 0 )); then
          prefetch_args=()
          for line in "${outdated_rows[@]}"; do
            prefetch_args+=( "${line%%$'\t'*}" "${line##*$'\t'}" )
          done
          _zpun_min_age_prefetch "$manager" "${prefetch_args[@]}"
        fi
      fi

      for line in "${outdated_rows[@]}"; do
        pkg_name=${line%%$'\t'*}
        pkg_latest=${line##*$'\t'}
        pkg_rest=${line#*$'\t'}
        pkg_current=${pkg_rest%%$'\t'*}
        if (( _have_min_age )); then
          if (( $+functions[_zpun_min_age_versions_${manager}] )); then
            # Resolve mode: rewrite latest to the newest old-enough version,
            # hide when nothing qualifies, fail-open on lookup failure.
            target=$(_zpun_min_age_resolve_target "$manager" "$pkg_name" "$pkg_current" "$pkg_latest")
            rc=$?
            case $rc in
              0) line="${pkg_name}"$'\t'"${pkg_current}"$'\t'"${target}" ;;
              1) continue ;;
              *) : ;;   # fail-open: leave the row as the provider reported it
            esac
          else
            # Gate mode (brew): hide when the latest is positively too new.
            _zpun_min_age_satisfied "$manager" "$pkg_name" "$pkg_latest" || continue
          fi
        fi
        print -r -- "${manager}"$'\t'"${line}"
      done
    fi
  done

  _zpun_ui_status_clear
  return $incomplete
}

# _zpun_timeout_prefix — print a command prefix like "timeout 10" if a timeout
# utility exists on PATH; otherwise print nothing. Consumers use `${(z)…}` to
# split safely into an argv array.
_zpun_timeout_prefix() {
  emulate -L zsh
  setopt local_options

  local secs=${ZSH_PKG_UPDATE_NAG_PROVIDER_TIMEOUT:-10}
  if (( $+commands[timeout] )); then
    print -r -- "timeout $secs"
  elif (( $+commands[gtimeout] )); then
    print -r -- "gtimeout $secs"
  fi
}

# _zpun_run_cmd <argv…> — announce and run one upgrade command. Returns its
# status, or 130 if Ctrl-C arrived while it ran, whatever it returned itself.
# On 130 it also sets _ZPUN_INTERRUPTED, if a run has declared it. Once that
# flag is set, no further command starts.
#
# An interactive shell gives each command its own process group, and Ctrl-C
# goes to that group alone. An upgrader that catches it and exits by itself
# (Homebrew exits 130, others 0) then looks like any other result from here.
# The wrapper is in the same group, so its trap sees the signal too.
#
# Ctrl-Z stops that group, and zsh moves the rest of this run into a second
# process that `fg` continues once the command has finished. Three things follow:
#   - That process never learns the command's status: its $? stays "stopped"
#     (128 + SIGTSTP). So a wrapper that was continued leaves the real status
#     in a file. If that file is missing (disk full, say), nobody knows how the
#     command ended, not even whether Ctrl-C ended it, so the run stops:
#     _ZPUN_INTERRUPTED=2.
#   - Stopped and continued again, that process can be told "stopped" while the
#     command is already running. So the wrapper also leaves its PID, and
#     nothing is read or started until it has gone.
#   - zsh loses track of the stopped command, and `fg` skips it, if a function
#     on the way here is called as `fn || …`. This function, its callers and
#     theirs therefore read $? on the next line instead.
_zpun_run_cmd() {
  emulate -L zsh
  setopt local_options

  (( ${_ZPUN_INTERRUPTED:-0} )) && return 130
  _zpun_ui_info "→ $*"

  integer rc=0
  local wrapper=$_ZPUN_DIR/lib/run_cmd.zsh
  local status_file=$(_zpun_state_dir)/upgrade_status.$$ pid=
  local pid_file=${status_file:h}/upgrade_pid.$$
  [[ -e $status_file || -e $pid_file ]] && rm -f "$status_file" "$pid_file"
  # An interactive zsh 5.9 subshell can spin waiting for a stopped child
  # after fg. Use a non-interactive shell without startup files. Only the
  # subshell can see a user's manager function, so that case keeps the bug.
  if (( $+functions[$1] )); then
    ( source "$wrapper" "$status_file" "$pid_file" "$@" )
  else
    command zsh -df "$wrapper" "$status_file" "$pid_file" "$@"
  fi
  rc=$?
  if [[ -e $pid_file ]]; then
    pid=$(<"$pid_file")
    rm -f "$pid_file"
    # A builtin wait, so that Ctrl-Z here has no child to stop.
    zmodload zsh/zselect 2>/dev/null
    while [[ $pid == <1-> ]] && kill -0 $pid 2>/dev/null; do
      if (( $+builtins[zselect] )); then zselect -t 10; else sleep 0.1; fi
    done
  fi
  if [[ -e $status_file ]]; then
    rc=$(<"$status_file")
    rm -f "$status_file"
  elif [[ ${signals[rc-127]:-} == (STOP|TSTP|TTIN|TTOU) ]]; then
    _zpun_ui_error "  could not tell how this upgrade ended"
    (( ${+_ZPUN_INTERRUPTED} )) && _ZPUN_INTERRUPTED=2
  fi
  (( rc == 130 && ${+_ZPUN_INTERRUPTED} )) && _ZPUN_INTERRUPTED=1
  return $rc
}

# _zpun_still_installed <manager> <package> <current> — 0 if <current> is
# still what's installed. Otherwise says why the package is skipped and
# returns 1. A prompt can sit open while the package is upgraded elsewhere, and
# installing the scan's exact version would then downgrade it. A list we can't
# read is a reason to skip too: installing blind could do the same.
_zpun_still_installed() {
  emulate -L zsh
  setopt local_options

  local manager=$1 pkg=$2 current=$3 installed
  integer rc=0
  # Sourced inside the substitution, so nothing is added to the user's shell.
  installed=$(source "$_ZPUN_DIR/lib/providers/${manager}.zsh" \
    && "_zpun_installed_version_${manager}" "$pkg" < /dev/null)
  rc=$?
  (( ${_ZPUN_INTERRUPTED:-0} )) && return 1
  case $rc in
    0)
      [[ $installed == "$current" ]] && return 0
      _zpun_ui_info "  ${pkg} is now ${installed}, skipped"
      ;;
    1) _zpun_ui_info "  ${pkg} is no longer installed, skipped" ;;
    *) _zpun_ui_error "  could not read the installed version of ${pkg}, skipped" ;;
  esac
  return 1
}

# _zpun_run_upgrade — execute a single upgrade command array-style.
# Arguments: <manager> <package> [<version> [<current>]]
# With <current>, the version the scan found installed, a package that has
# changed since is skipped, for the managers that would install an older version
# over a newer one. brew and cargo take no version from us, and gem keeps the
# newer version beside the older. A skip is not a failure: it returns 0.
# When version is provided, npm/pnpm/bun/uv/gem pin to that exact version.
# A bun prerelease then takes a second command that saves its version range.
# When omitted, those fall back to latest-tracking commands.
# brew always uses `brew upgrade <pkg>` (version arg is ignored), adding
# `--yes` to skip Homebrew's own confirmation only when brew_ask is off.
# cargo upgrades via cargo-update and forwards the configured min-age to its
# native `--cooldown` (the version arg is ignored) so the upgrade installs the
# same cooldown-resolved version the scan showed, not the true latest.
_zpun_run_upgrade() {
  emulate -L zsh
  setopt local_options

  local manager=$1 pkg=$2 version=${3:-} current=${4:-}
  local -a cmd

  if [[ -n $version && -n $current && $manager == (npm|pnpm|bun|uv) ]]; then
    _zpun_still_installed "$manager" "$pkg" "$current" || return 0
  fi

  case $manager in
    brew)
      # Homebrew defaults to ask-mode: `brew upgrade` prints the plan and
      # prompts whenever it pulls in dependencies, dependents, or packages
      # beyond the named one. We run brew once per package, so that re-prompts
      # once per such package after the nag prompt was already answered.
      # Opting out with brew_ask=off passes `--yes` (alias `--no-ask`) to skip
      # it; the default leaves brew alone, because those prompts are the only
      # place dependent upgrades surface. Resolved inline (not via config load)
      # so the function stays correct when called directly, as the cargo
      # min-age block below also does.
      if [[ ${zsh_pkg_update_nag_brew_ask:-on} == off ]]; then
        cmd=(brew upgrade --yes "$pkg")
      else
        cmd=(brew upgrade "$pkg")
      fi
      ;;
    npm)  cmd=(npm install -g "${pkg}@${version:-latest}") ;;
    pnpm) cmd=(pnpm add -g "${pkg}@${version:-latest}") ;;
    bun)  cmd=(bun add -g "${pkg}@${version:-latest}") ;;
    uv)   if [[ -n $version ]]; then cmd=(uv tool install --force "${pkg}==${version}")
          else cmd=(uv tool upgrade "$pkg"); fi ;;
    gem)  if [[ -n $version ]]; then cmd=(gem install "$pkg" -v "$version")
          else cmd=(gem update "$pkg"); fi ;;
    cargo)
      # Resolve the cargo min-age threshold inline (per-manager override wins
      # over the global, even at 0), mirroring lib/providers/cargo.zsh. When
      # set, forward it to cargo-update's --cooldown so accepting the upgrade
      # cannot install a version newer than the cooldown the scan applied.
      local cargo_threshold
      if (( ${+zsh_pkg_update_nag_min_age_cargo} )); then
        cargo_threshold=${zsh_pkg_update_nag_min_age_cargo:-0}
      else
        cargo_threshold=${zsh_pkg_update_nag_min_age:-0}
      fi
      if (( cargo_threshold > 0 )); then
        cmd=(cargo install-update "$pkg" --cooldown "${cargo_threshold}d")
      else
        cmd=(cargo install-update "$pkg")
      fi
      ;;
    mise)
      # Stay within the requested version range (no --bump). Pinning to an
      # exact version is possible via mise use, but the nag surfaces the
      # "latest matching request" and upgrades in place.
      # Forward plugin min-age to mise's native --minimum-release-age (same
      # idea as cargo --cooldown). Prefer minimum_release_age in mise.toml
      # for install-time protection; this only covers the nag upgrade path.
      local mise_threshold
      if (( ${+zsh_pkg_update_nag_min_age_mise} )); then
        mise_threshold=${zsh_pkg_update_nag_min_age_mise:-0}
      else
        mise_threshold=${zsh_pkg_update_nag_min_age:-0}
      fi
      if (( mise_threshold > 0 )); then
        cmd=(mise upgrade "$pkg" --minimum-release-age "${mise_threshold}d")
      else
        cmd=(mise upgrade "$pkg")
      fi
      ;;
    go)
      local import_path
      # Provider helpers are available when this runs from the interactive path
      # (providers already sourced by collect). Re-source if called standalone.
      (( $+functions[_zpun_go_import_path] )) || source "$_ZPUN_DIR/lib/providers/go.zsh"
      import_path=$(_zpun_go_import_path "$pkg") || {
        _zpun_ui_error "go: cannot resolve import path for $pkg"; return 1
      }
      cmd=(go install "${import_path}@${version:-latest}")
      ;;
    *)    _zpun_ui_error "unknown manager: $manager"; return 2 ;;
  esac

  # Not `|| return`: see _zpun_run_cmd.
  integer rc=0
  _zpun_run_cmd "${cmd[@]}"
  rc=$?
  (( rc == 0 )) || return $rc

  # A bun prerelease (hyphen ahead of any +build) needs a second command to
  # save its `^` range: bun stops listing a global pinned to an exact
  # prerelease while the `latest` tag is older. The range can't be the only
  # command, because it may install a newer stable release than the version the
  # user approved. Checked inline: min_age.zsh isn't loaded here by default.
  if [[ $manager == bun && ${version%%+*} == *-* ]]; then
    cmd=(bun add -g "${pkg}@^${version}")
    _zpun_run_cmd "${cmd[@]}"
    rc=$?
    (( rc == 0 )) || _zpun_ui_error "  installed ${pkg} ${version}, but bun could not save its version range; later prereleases may not be listed"
  fi
  return 0
}

# _zpun_retire_older_results — drop whatever this shell still has waiting to be
# shown: its background scan's result, leftovers it adopted, and the hooks and
# flags that would deliver them. For a foreground scan that has just completed
# and is about to show a newer list. Files of other live shells are theirs.
_zpun_retire_older_results() {
  emulate -L zsh
  setopt local_options

  local pending=$(_zpun_pending_path)
  local REPLY
  # A background scan of ours can still be running only if it outlived the
  # lock's stale limit. It leaves an "err" result, which is never shown.
  _zpun_own_scan_pid "${pending:h}" && kill -TERM $REPLY 2>/dev/null
  rm -f "$pending" "${_ZPUN_LEFTOVER_PENDING[@]}" 2>/dev/null
  precmd_functions=( ${precmd_functions:#_zpun_precmd_nag} )
  preexec_functions=( ${preexec_functions:#_zpun_preexec_mark} )
  unset _ZPUN_LEFTOVER_PENDING _ZPUN_PRECMD_ANNOUNCED _ZPUN_P10K_DEFERRED \
    _ZPUN_AT_STARTUP _ZPUN_SCAN_IN_FLIGHT
}

# _zpun_wait_for_own_scan — if this shell's background scan is still running,
# wait for it. Returns 0 with its rows in `reply` (none: up to date, or REPLY
# is "incomplete" because a manager's scan failed), leaving the input capture
# open for the prompt that follows; 1 if there was no scan or
# it failed; 130 on Ctrl-C, which ends the wait but not the scan.
#
# The lock belongs to the scan, but this shell holds the same token (see
# _zpun_rate_limit_acquire_lock), so nothing here may release it.
_zpun_wait_for_own_scan() {
  emulate -L zsh
  setopt local_options

  local pending=$(_zpun_pending_path) content
  _zpun_own_scan_pid "${pending:h}" || return 1
  integer pid=$REPLY stopped=0
  REPLY=

  trap 'stopped=1' INT TERM
  _zpun_input_capture_begin
  _zpun_ui_status "Waiting for the check already running…"
  # The scan removes its scan file last, once its result is in place. Waiting
  # with a builtin leaves Ctrl-Z nothing to stop: with `sleep`, zsh would move
  # the rest of this run to another process, and the capture would never end in
  # this one.
  zmodload zsh/zselect 2>/dev/null
  while (( ! stopped )) && [[ -e ${pending:h}/scan.$$ ]] && kill -0 $pid 2>/dev/null; do
    if (( $+builtins[zselect] )); then zselect -t 10; else sleep 0.1; fi
  done
  _zpun_ui_status_clear

  if (( ! stopped )); then
    content=$(<"$pending") 2>/dev/null
    case ${content%%$'\n'*} in
      ok)     reply=() ; [[ $content == *$'\n'incomplete ]] && REPLY=incomplete ; return 0 ;;
      err|'') ;;
      *)      reply=( ${(f)content} ) ; return 0 ;;
    esac
  fi
  _zpun_input_capture_end
  (( stopped )) && return 130
  return 1
}

# _zpun_explain_lock — say why --now could not take the lock.
_zpun_explain_lock() {
  emulate -L zsh
  setopt local_options

  local lock=$(_zpun_rate_limit_lock_path)
  if [[ ! -w ${lock:h} ]]; then
    _zpun_ui_error "zsh-pkg-update-nag: can't write to ${lock:h}, so no check was run."
  elif [[ -n ${_ZPUN_LOCK_TOKEN-} && -e $lock/owner.$_ZPUN_LOCK_TOKEN ]]; then
    _zpun_ui_info "An earlier run in this shell hasn't finished. If you paused it with Ctrl-Z, fg continues it."
  else
    _zpun_ui_info "Another shell is checking for or installing updates. Try again when it's done."
  fi
}

# _zpun_main [now] — orchestrate guard → rate-limit → collect → prompt → stamp.
# With `now` (someone typed --now), every way of ending without a prompt says
# why. Without it this may be running at startup, where it has to stay silent:
# output there breaks p10k's instant prompt.
_zpun_main() {
  emulate -L zsh
  setopt local_options

  local -a outdated reply
  local REPLY rows
  integer now=0 have_results=0 incomplete=0 rc=0
  [[ ${1:-} == now ]] && now=1

  if ! _zpun_should_run; then
    (( now )) && _zpun_ui_info "Update checks are turned off (ZSH_PKG_UPDATE_NAG_DISABLE=1)."
    return 0
  fi
  _zpun_config_load

  _zpun_rate_limit_is_due || return 0

  if (( now )); then
    _zpun_wait_for_own_scan
    rc=$?
    if (( rc == 130 )); then
      _zpun_ui_info "Stopped (Ctrl-C)."
      return 0
    elif (( rc == 0 )); then
      outdated=( "${reply[@]}" )
      have_results=1
      [[ $REPLY == incomplete ]] && incomplete=1
    fi
  fi

  # The scan we waited for has released its lock; upgrading needs one too. If
  # another shell got there first, the results stay put for the next prompt.
  if ! _zpun_rate_limit_acquire_lock; then
    _zpun_input_capture_end
    (( now )) && _zpun_explain_lock
    return 0
  fi
  # _ZPUN_INTERRUPTED is the trap → upgrade-loop signal: a Ctrl-C between
  # upgrades fires the trap (which cleans up state and disarms itself),
  # but control returns to the next loop iteration unless we explicitly
  # check. The upgrade loops in lib/ui.zsh test this flag around each upgrade and
  # bail out instead of charging ahead with the next package. The prompts
  # there set it themselves (see _zpun_ui_read_choice), and so does
  # _zpun_run_cmd for a Ctrl-C during an upgrade.
  typeset -g _ZPUN_INTERRUPTED=0
  # Safety net: if the user Ctrl-C's mid-scan or the shell exits during the
  # check, end the capture (restores the tty and replays any buffered
  # keystrokes), clear the status line, release the lock, and refresh the
  # stamp so we don't re-nag.
  trap '_ZPUN_INTERRUPTED=1; _zpun_input_capture_end; _zpun_ui_status_clear; _zpun_rate_limit_release_lock; _zpun_rate_limit_stamp; trap - INT TERM EXIT' INT TERM EXIT

  # Capture spans the scan, so keys typed mid-scan neither echo over the
  # spinner nor get taken as the y/n/s answer. The long hold is safe: the
  # tty is restored verbatim only if nothing else changed it meanwhile
  # (_zpun_tty_undo).
  _zpun_input_capture_begin

  if (( ! have_results )); then
    rows=$(_zpun_collect_outdated)
    incomplete=$?
    outdated=( ${(f)rows} )
  fi

  if (( _ZPUN_INTERRUPTED )); then
    # Whatever was collected so far is partial, and there is no prompt to
    # answer. Older results still waiting to be shown stay: nothing newer
    # replaces them. The trap has already cleaned up; ending the capture is
    # repeated in case the signal landed inside it.
    _zpun_input_capture_end
    _zpun_ui_info "Stopped (Ctrl-C)."
  else
    _zpun_retire_older_results
    if (( ${#outdated} )); then
      # _zpun_ui_present owns the teardown: it ends the capture after its mode
      # handler returns, replaying type-ahead onto the next prompt.
      _zpun_ui_present "${outdated[@]}"
    else
      _zpun_input_capture_end
      (( now )) && _zpun_ui_no_updates $incomplete
    fi
  fi

  _zpun_rate_limit_stamp
  _zpun_rate_limit_release_lock
  trap - INT TERM EXIT
  unset _ZPUN_INTERRUPTED
}

# _zpun_p10k_instant_prompt_active — 0 if powerlevel10k instant-prompt is
# enabled in any non-"off" mode (quiet | verbose). Output during the
# instant-prompt phase corrupts p10k's pre-prompt buffer (the "Console
# output during zsh initialization detected" warning), so callers must
# either suppress that output (cosmetic notices) or defer it past p10k's
# first precmd, which finalizes the buffer.
_zpun_p10k_instant_prompt_active() {
  emulate -L zsh
  setopt local_options
  case ${POWERLEVEL9K_INSTANT_PROMPT:-} in
    ''|off) return 1 ;;
    *)      return 0 ;;
  esac
}

# _zpun_preexec_mark — one-shot preexec hook, registered only when p10k makes
# _zpun_precmd_nag wait a prompt: the user has now run a command, so results
# may no longer block on the interactive prompt.
_zpun_preexec_mark() {
  emulate -L zsh
  setopt local_options
  unset _ZPUN_AT_STARTUP
  preexec_functions=( ${preexec_functions:#_zpun_preexec_mark} )
}

# _zpun_precmd_nag — one-shot precmd hook registered by _zpun_main_deferred.
#
# Pending file format (written atomically by the background subshell):
#   "ok"          — scan completed, no updates available. A second line,
#                   "incomplete", if a manager's scan failed.
#   "err"         — scan failed or was interrupted
#   <TSV lines>   — scan completed, updates available (manager\tname\tcurrent\tlatest)
#
# The hook prints a one-shot "checking…" notice at the first prompt while the
# scan is still running, then waits silently. When the pending file appears it
# acts on its content and removes itself.
#
# _ZPUN_PRECMD_ANNOUNCED is set by _zpun_main_deferred when this hook is
# registered, and we capture-and-clear it here as a "first call" sentinel.
# It drives the one-shot "(checking…)" notice, leftover delivery, and the
# p10k deferral below, all of which matter only on the first invocation.
#
# session_start is narrower: the first call, in a shell whose startup files
# loaded us, before the user has run a command (_ZPUN_AT_STARTUP). That is the
# one moment a blocking prompt is acceptable. Any later arrival may come the
# instant the user returns from a foreground app, when a single-key read
# would steal the leading ESC byte of their key sequences, so it gets a
# non-blocking notice instead. So does a plugin manager that loads us late:
# the user may already be typing.
_zpun_precmd_nag() {
  emulate -L zsh
  setopt local_options

  local pending=$(_zpun_pending_path)

  # Defer one precmd under p10k instant-prompt: the first precmd may run
  # BEFORE p10k finalizes its pre-prompt buffer (depends on hook registration
  # order; our hook can be registered before p10k's, since users commonly
  # source ~/.p10k.zsh after loading plugins). By the second call p10k has
  # finalized regardless of order. The first-call sentinel survives the
  # deferral so leftovers and our own results are still delivered on the
  # second call. That call follows the user's first command line, though, so
  # it only counts as session start if that was a bare Enter; a one-shot
  # preexec hook tells, since zsh runs those only for real commands.
  if (( ${+_ZPUN_PRECMD_ANNOUNCED} && ! ${+_ZPUN_P10K_DEFERRED} )) \
      && _zpun_p10k_instant_prompt_active; then
    typeset -g _ZPUN_P10K_DEFERRED=1
    preexec_functions=( ${preexec_functions:#_zpun_preexec_mark} _zpun_preexec_mark )
    return 0
  fi

  local first_call=0 session_start=0
  if (( ${+_ZPUN_PRECMD_ANNOUNCED} )); then
    first_call=1
    (( ${+_ZPUN_AT_STARTUP} )) && session_start=1
    unset _ZPUN_PRECMD_ANNOUNCED _ZPUN_P10K_DEFERRED _ZPUN_AT_STARTUP
    preexec_functions=( ${preexec_functions:#_zpun_preexec_mark} )
  fi

  # Leftover pending files from shells that died before consuming their
  # scan: deliver as a non-blocking notice on the first call. Superseded
  # (dropped quietly) when this shell's own results already landed before
  # the prompt — a fresh present beats a dead shell's rows; hour-old
  # leftovers were already deleted by _zpun_pending_leftovers.
  if (( first_call )) && (( ${+_ZPUN_LEFTOVER_PENDING} )); then
    local leftover lcontent lfirst
    local -a lrows
    for leftover in "${_ZPUN_LEFTOVER_PENDING[@]}"; do
      lcontent=$(<"$leftover") 2>/dev/null
      rm -f "$leftover" 2>/dev/null
      lfirst=${lcontent%%$'\n'*}
      if [[ $lfirst == ok || -z $lcontent ]]; then
        continue
      fi
      if [[ $lfirst == err ]]; then
        _zpun_debug_log "leftover scan from a dead shell failed"
        continue
      fi
      lrows=( ${(f)lcontent} )
      lrows=( ${lrows:#} )
      [[ -e $pending ]] && continue
      (( ${#lrows} )) && _zpun_ui_notice "${lrows[@]}"
    done
  fi
  unset _ZPUN_LEFTOVER_PENDING

  # Is anything still coming? Not if we were registered only to deliver
  # leftovers, nor if the scan is gone without a result (killed outright, so
  # its EXIT trap never ran). Ask before looking for the file: a scan that
  # finishes in between has then already written it.
  local scanning=0
  (( ${+_ZPUN_SCAN_IN_FLIGHT} )) && kill -0 $_ZPUN_SCAN_IN_FLIGHT 2>/dev/null && scanning=1

  if [[ ! -e $pending ]]; then
    if (( ! scanning )); then
      # Stop paying for this hook on every prompt.
      precmd_functions=( ${precmd_functions:#_zpun_precmd_nag} )
      unset _ZPUN_SCAN_IN_FLIGHT
      return 0
    fi
    # Scan still running. Print a one-shot notice on the first prompt so the
    # user knows something is happening, then wait silently. Suppress under
    # p10k instant-prompt — by the time we get here the user has already
    # seen a prompt, so the notice would be stale. Cosmetic loss only.
    if (( first_call )) && ! _zpun_p10k_instant_prompt_active; then
      _zpun_ui_info "(checking for package updates in the background…)"
    fi
    return 0
  fi

  precmd_functions=( ${precmd_functions:#_zpun_precmd_nag} )
  unset _ZPUN_SCAN_IN_FLIGHT

  local content
  content=$(<"$pending")
  rm -f "$pending"

  case ${content%%$'\n'*} in
    ok)
      [[ $content == *$'\n'incomplete ]]
      _zpun_ui_no_updates $(( ! $? ))
      ;;
    err)
      _zpun_debug_log "background scan failed or was interrupted"
      ;;
    *)
      local -a outdated
      outdated=( ${(f)content} )
      outdated=( ${outdated:#} )
      (( ${#outdated} )) || return 0
      if (( session_start )); then
        # Results were waiting before the user ran anything: the one moment
        # a blocking prompt is by design.
        _zpun_ui_present "${outdated[@]}"
      else
        # Mid-session arrival: never block. Render the summary and point at
        # --now; stdin untouched.
        _zpun_ui_notice "${outdated[@]}"
      fi
      ;;
  esac
}

# _zpun_main_deferred — background variant of _zpun_main. Launches the scan in
# a background subshell (so plugin load does not block shell startup) and
# registers _zpun_precmd_nag to display results before the first prompt.
# This is the default auto-run path; opt into the synchronous _zpun_main by
# setting ZSH_PKG_UPDATE_NAG_BACKGROUND=0.
_zpun_main_deferred() {
  emulate -L zsh
  setopt local_options

  _zpun_should_run || return 0
  _zpun_config_load
  # Were we loaded by the shell's startup files? The context starts with
  # "file" there however deep the plugin manager nests its loading, with
  # "shfunc" in a hook (deferred loading), and with "toplevel" when typed.
  # Set before any return below, so no earlier load's answer lingers.
  if [[ $ZSH_EVAL_CONTEXT == file* ]]; then
    typeset -g _ZPUN_AT_STARTUP=1
  else
    unset _ZPUN_AT_STARTUP
  fi
  # Pending is per-shell (pending.$$): scan results belong to the shell that
  # spawned them, so no other window's precmd can consume them there — the
  # old shared "pending_updates" file is what let a presentation (and its
  # blocking prompt) pop in a window the user wasn't watching. Files of other
  # LIVE shells are theirs to consume; files of dead shells are leftovers,
  # adopted for a non-blocking first-prompt notice (or deleted if hour-old).
  #
  # `exec zsh` replaces the shell but keeps its PID, so the shell we replaced
  # may have left us a scan that is still running (wait for it, don't start
  # another) or results it never showed. Results already on disk at startup
  # are not a fresh scan of ours, so they become a leftover. Check for the
  # running scan first: its file must not be renamed under it.
  local pending=$(_zpun_pending_path)
  local -a reply
  local REPLY own_scan=
  if _zpun_own_scan_pid "${pending:h}"; then
    own_scan=$REPLY
  elif [[ -e $pending ]]; then
    mv -f "$pending" "$pending.adopted" 2>/dev/null
  fi
  _zpun_pending_leftovers "$pending"
  typeset -ga _ZPUN_LEFTOVER_PENDING
  _ZPUN_LEFTOVER_PENDING=( "${reply[@]}" )

  if [[ -n $own_scan ]]; then
    typeset -g _ZPUN_PRECMD_ANNOUNCED=1
    typeset -g _ZPUN_SCAN_IN_FLIGHT=$own_scan
    precmd_functions=( ${precmd_functions:#_zpun_precmd_nag} _zpun_precmd_nag )
    return 0
  fi

  if ! _zpun_rate_limit_is_due || ! _zpun_rate_limit_acquire_lock; then
    if (( ${#_ZPUN_LEFTOVER_PENDING} )); then
      typeset -g _ZPUN_PRECMD_ANNOUNCED=1
      precmd_functions=( ${precmd_functions:#_zpun_precmd_nag} _zpun_precmd_nag )
    fi
    return 0
  fi

  # Stderr is redirected to the debug log; _zpun_ui_status already guards on
  # [[ -t 2 ]], so progress messages go silent without any code changes there.
  (
    local _pending=$(_zpun_pending_path)
    local _tmp="${_pending}.tmp"
    local _state_dir=$(_zpun_state_dir)
    [[ -d $_state_dir ]] || mkdir -p "$_state_dir" 2>/dev/null

    # Invariant: the pending file MUST exist when this subshell exits, so
    # _zpun_precmd_nag has a reliable "done" signal. The trap enforces that on
    # every exit path — signal, mid-scan crash, or silent failure of the mv
    # below (e.g. read-only XDG_STATE_HOME, ENOSPC). _published, not the file
    # itself, says whether the happy path got there: our shell may already
    # have consumed and removed the file, and writing "err" then would leave a
    # false result behind.
    #
    # The lock is released here and nowhere else. A second release could
    # remove the lock of another shell that took it in between. scan.$$ goes
    # last: while it exists and we are alive, a shell that replaces ours
    # through `exec` knows to wait for us.
    #
    # zsh signal traps resume execution after they run, so INT/TERM must
    # `exit` explicitly; that in turn fires the EXIT trap. HUP is ignored:
    # if the terminal closes mid-scan, the scan finishes, and its result
    # becomes a leftover the next shell adopts.
    integer _published=0
    trap '_zpun_rate_limit_release_lock; (( _published )) || [[ -e "$_pending" ]] || print -r -- "err" > "$_pending"; rm -f "$_tmp" "${_pending:h}/scan.$$"' EXIT
    trap 'exit 1' INT TERM
    trap '' HUP

    local results
    integer _incomplete=0
    results=$(_zpun_collect_outdated)
    _incomplete=$?
    if [[ -n $results ]]; then
      printf '%s' "$results" > "$_tmp"
    else
      print -r -- "ok" > "$_tmp"
      (( _incomplete )) && print -r -- "incomplete" >> "$_tmp"
    fi
    mv "$_tmp" "$_pending" && _published=1

    _zpun_rate_limit_stamp
  ) 2>>"$(_zpun_debug_log_path)" &!

  typeset -g _ZPUN_PRECMD_ANNOUNCED=1
  typeset -g _ZPUN_SCAN_IN_FLIGHT=$!
  # Best effort: without it, `exec zsh` just won't recognize this scan.
  { print -r -- $! > "${pending:h}/scan.$$" } 2>/dev/null
  precmd_functions=( ${precmd_functions:#_zpun_precmd_nag} _zpun_precmd_nag )
}

# Public subcommand: `zsh-pkg-update-nag --check-env` for diagnostics; `--now` to force.
zsh-pkg-update-nag() {
  emulate -L zsh
  setopt local_options

  case ${1:-} in
    --check-env|check-env)
      _zpun_config_load
      _zpun_ui_print_env
      ;;
    --now|now|--force|force)
      _zpun_config_load
      # On-demand invocation is an explicit request to act: always take the
      # interactive prompt path even under `reminder` mode. Signal that with
      # ZSH_PKG_UPDATE_NAG_FORCE rather than a mode override (which the config
      # reload in _zpun_main would clobber); see _zpun_ui_present for why the
      # dispatch keys off FORCE.
      ZSH_PKG_UPDATE_NAG_FORCE=1 _zpun_main now
      ;;
    --help|-h|help|'')
      print -r -- "Usage: zsh-pkg-update-nag [--now | --check-env | --help]"
      print -r -- "  --now         Run the update check immediately, ignoring rate-limit."
      print -r -- "  --check-env   Print detected managers, config, and next-check time."
      print -r -- "  --help        Show this help."
      ;;
    *)
      print -u2 -r -- "zsh-pkg-update-nag: unknown option '$1' (try --help)"
      return 2
      ;;
  esac
}

# _zpun_dispatch — pick foreground vs background based on env. Background is
# the default; set ZSH_PKG_UPDATE_NAG_BACKGROUND=0 to opt into the synchronous
# path, which is mainly useful when actively debugging the plugin.
_zpun_dispatch() {
  emulate -L zsh
  setopt local_options
  if [[ ${ZSH_PKG_UPDATE_NAG_BACKGROUND:-1} == 0 ]]; then
    _zpun_main
  else
    _zpun_main_deferred
  fi
}

# Source-time entry: run the dispatch once per shell startup. Tests that want
# to source the plugin without triggering it set ZSH_PKG_UPDATE_NAG_NO_AUTORUN=1.
if [[ ${ZSH_PKG_UPDATE_NAG_NO_AUTORUN:-0} != 1 ]]; then
  _zpun_dispatch
fi
