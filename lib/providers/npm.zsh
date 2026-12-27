# npm outdated-global provider.
#
# `npm outdated -g --parseable` emits colon-delimited rows even when npm itself
# exits 1 (which it does whenever *any* package is outdated). We tolerate that.
#
# npm lists a package whenever latest differs from what's installed, so latest
# can be OLDER: npm's own min-release-age holds it back, or the global is a
# prerelease. npm names no newer version in that case, so the row is dropped.

# Captured at source time: the provider runs in a `zsh -c` subshell where
# $_ZPUN_DIR isn't set, and min_age.zsh (for _zpun_filter_newer) is only sourced
# on demand.
typeset -g _ZPUN_NPM_LIB_DIR="${${(%):-%x}:A:h:h}"

_zpun_provider_npm() {
  emulate -L zsh
  setopt local_options

  (( $+commands[npm] )) || return 0

  local raw prefix
  integer rc=0
  prefix=$(npm config get prefix 2>/dev/null) || {
    _zpun_debug_log "npm: config get prefix failed, skipping provider"
    return 1
  }

  raw=$(npm outdated -g --parseable 2>/dev/null)
  rc=$?
  # npm exits 1 both when something is outdated and when it fails; only a
  # failure prints no rows. It also fails, with ENOENT, when nothing was ever
  # installed under a custom prefix, so there is no lib/ to list.
  if [[ -z $raw ]]; then
    (( rc )) && [[ -e $prefix/lib ]] && return 1
    return 0
  fi

  (( $+functions[_zpun_filter_newer] )) \
    || source "$_ZPUN_NPM_LIB_DIR/min_age.zsh"

  local line name current latest
  local -a parts
  while IFS= read -r line; do
    [[ -n $line ]] || continue
    # Format: path:wanted:current:latest:location[:type]
    parts=( ${(s.:.)line} )
    (( ${#parts} >= 4 )) || continue

    # Fields 3/4 are name@version (or @scope/name@version). The last `@` is the
    # version separator; everything before is the name, everything after is the
    # version. This correctly handles scoped packages like @types/node@1.2.3.
    current=${parts[3]##*@}
    latest=${parts[4]##*@}
    name=${parts[3]%@*}

    # Fallback to path basename if the @-split didn't yield a name (shouldn't
    # happen for npm's parseable output, but is defensive).
    [[ -n $name ]] || name=${parts[1]:t}

    [[ -n $name && -n $current && -n $latest && $current != $latest ]] || continue
    print -r -- "${name}"$'\t'"${current}"$'\t'"${latest}"
  done <<< "$raw" | _zpun_filter_newer | _zpun_filter_by_allowlist npm
}

# _zpun_installed_version_npm <name> — print the version installed right now,
# from npm's local listing. Returns 1 if the package isn't in the list, 2 if
# there is no list. npm exits non-zero over unrelated dependency problems and
# still prints the list, so its status is ignored.
_zpun_installed_version_npm() {
  emulate -L zsh
  setopt local_options

  local raw line version
  raw=$(npm ls -g --depth=0 --parseable --long 2>/dev/null)
  [[ -n $raw ]] || return 2
  # Format: path:name@version[:link target]. The first line is the prefix
  # itself, as `name@` with no version.
  for line in ${(f)raw}; do
    [[ $line == *:"$1"@* ]] || continue
    version=${${line##*:"$1"@}%%:*}
    [[ -n $version ]] || continue
    print -r -- "$version"
    return 0
  done
  return 1
}

# _zpun_min_age_lookup_npm <name> <version> — query the npm registry through
# the npm CLI (which respects user proxy / auth config). We fetch the full
# `time` map as JSON and pick the version key with jq, because npm's
# property-accessor syntax (`time.<version>`) treats dots as path separators
# and silently returns nothing on real semver versions.
_zpun_min_age_lookup_npm() {
  emulate -L zsh
  setopt local_options

  local name=$1 version=$2
  (( $+commands[npm] && $+commands[jq] )) || return 1

  local map iso
  map=$(npm view "$name" time --json 2>/dev/null) || return 1
  [[ -n $map ]] || return 1
  iso=$(print -r -- "$map" | jq -r --arg v "$version" '.[$v] // empty' 2>/dev/null)
  [[ -n $iso && $iso != null ]] || return 1
  _zpun_min_age_parse_iso8601 "$iso"
}

# _zpun_min_age_versions_npm <name> — full version history via the npm CLI
# (`npm view <name> --json` returns the packument: a .time map plus per-version
# .versions objects carrying `deprecated`). Resolve-mode (see lib/min_age.zsh).
_zpun_min_age_versions_npm() {
  emulate -L zsh
  setopt local_options

  local name=$1
  (( $+commands[npm] && $+commands[jq] )) || return 1
  local doc
  doc=$(npm view "$name" --json 2>/dev/null) || return 1
  [[ -n $doc ]] || return 1
  print -r -- "$doc" | _zpun_min_age_emit_versions_from_npm_doc
}
