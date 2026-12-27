# bun outdated-global provider.
#
# `bun outdated -g` has no machine-readable output mode (as of bun 1.4), so we
# parse its box table:
#
#   |---------------------------------------|
#   | Package   | Current | Update | Latest |
#   |-----------|---------|--------|--------|
#   | is-number | 6.0.0   | 6.0.0  | 7.0.0  |
#   |---------------------------------------|
#
# Reading it takes some care:
#
# - FORCE_COLOR, if the user exports it, overrides NO_COLOR and switches the
#   table to box-drawing characters, so we unset it for the call.
# - Bun exits 0 whether or not anything is outdated, but exits 1 after printing
#   a usable table when one registry can't be reached. We parse whatever was
#   printed and accept only complete rows, since output can also be cut short.
# - We run from $HOME so a bunfig.toml in the caller's cwd can't redirect the
#   scan.
#
# Latest is the `latest` dist-tag, which can be OLDER than Current: for a
# global installed from a prerelease tag, or when bun's own
# minimum-release-age (`install.minimumReleaseAge` in the global bunfig) caps
# it. Capped versions carry a trailing ` *`, in either column. So the target is
# Latest if it's newer than Current, else Update if that's newer (the next
# build on a prerelease channel), else the row is dropped.

# Captured at source time: the provider runs in a `zsh -c` subshell where
# $_ZPUN_DIR isn't set, and min_age.zsh (for _zpun_version_compare_reply) is only
# sourced on demand.
typeset -g _ZPUN_BUN_LIB_DIR="${${(%):-%x}:A:h:h}"

_zpun_provider_bun() {
  emulate -L zsh
  setopt local_options extended_glob

  (( $+commands[bun] )) || return 0

  local raw rows
  integer rc=0
  # stderr is kept for the check below. Its lines never look like table rows.
  raw=$(unset FORCE_COLOR; cd ~ && NO_COLOR=1 bun outdated -g --no-progress 2>&1)
  rc=$?
  # With no global ever installed, bun exits 1 too: "missing package.json,
  # nothing outdated" (or "missing lockfile").
  [[ $raw == *'nothing outdated'* ]] && rc=0
  (( rc == 0 )) || _zpun_debug_log "bun: outdated -g exited ${rc}, using any complete rows"

  local line name current target candidate cell REPLY
  local -a cells
  rows=$(while IFS= read -r line; do
    [[ $line == '|'*'|' && $line != '|-'* ]] || continue
    # ${(s:|:)} drops the empty leading/trailing fields; trim each cell.
    cells=( ${${${(s:|:)line}##[[:space:]]#}%%[[:space:]]#} )
    (( ${#cells} == 4 )) || continue
    # Workspace tables tag dev/peer deps as "name (dev)"; globals shouldn't,
    # but strip defensively so the upgrade command gets a bare name.
    name=${cells[1]%% \(*\)}
    cells=( ${cells[2,4]% \*} )
    # Also skips the header row.
    for cell in $cells; do
      [[ $cell == <->.<->.<->([-+][0-9A-Za-z.+-]##|) ]] || continue 2
    done
    current=${cells[1]}

    (( $+functions[_zpun_version_compare_reply] )) \
      || source "$_ZPUN_BUN_LIB_DIR/min_age.zsh"
    target=""
    for candidate in ${cells[3]} ${cells[2]}; do
      _zpun_version_compare_reply "$candidate" "$current"
      (( REPLY > 0 )) || continue
      target=$candidate
      break
    done
    [[ -n $target ]] || continue
    print -r -- "${name}"$'\t'"${current}"$'\t'"${target}"
  done <<< "$raw" | _zpun_filter_by_allowlist bun)

  [[ -n $rows ]] && print -r -- "$rows"
  (( rc == 0 )) && return 0
  [[ -n $rows ]] && return 3
  return 1
}

# _zpun_installed_version_bun <name> — print the version installed right now,
# from bun's tree listing ("├── name@version"). Returns 1 if the package isn't
# in it, 2 if there is no list. FORCE_COLOR and $HOME: see the notes above.
_zpun_installed_version_bun() {
  emulate -L zsh
  setopt local_options

  local raw line
  raw=$(unset FORCE_COLOR; cd ~ && NO_COLOR=1 bun pm ls -g 2>/dev/null) || return 2
  [[ -n $raw ]] || return 2
  for line in ${(f)raw}; do
    line=${line##* }
    [[ $line == "$1"@?* ]] || continue
    print -r -- "${line#"$1"@}"
    return 0
  done
  return 1
}

# Min-age hooks: bun resolves from the npm registry, so the answers are
# identical to pnpm's registry lookups. Delegate rather than duplicate; the
# pnpm provider file is sourced on first use (these run in the parent shell,
# where _ZPUN_DIR is set).
_zpun_bun_need_pnpm_hooks() {
  (( $+functions[_zpun_min_age_lookup_pnpm] )) \
    || source "$_ZPUN_DIR/lib/providers/pnpm.zsh"
}

_zpun_min_age_lookup_bun() {
  _zpun_bun_need_pnpm_hooks || return 1
  _zpun_min_age_lookup_pnpm "$@"
}

_zpun_min_age_versions_bun() {
  _zpun_bun_need_pnpm_hooks || return 1
  _zpun_min_age_versions_pnpm "$@"
}
