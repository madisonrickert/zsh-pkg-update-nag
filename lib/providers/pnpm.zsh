# pnpm outdated-global provider.
#
# `pnpm outdated --global --format json` emits a single JSON object keyed by
# package name with `current` / `latest` / `wanted` fields. Like npm, pnpm
# exits non-zero when anything is outdated, so we ignore the status and parse
# whatever JSON came out. The empty-result case is `{}`.
#
# pnpm 8 to 12 already omit packages whose latest is older than what's
# installed. We check anyway, so a change there can't turn into a downgrade.

# Captured at source time: the provider runs in a `zsh -c` subshell where
# $_ZPUN_DIR isn't set, and min_age.zsh (for _zpun_filter_newer) is only sourced
# on demand.
typeset -g _ZPUN_PNPM_LIB_DIR="${${(%):-%x}:A:h:h}"

_zpun_provider_pnpm() {
  emulate -L zsh
  setopt local_options

  (( $+commands[pnpm] && $+commands[jq] )) || return 0

  local raw
  integer rc=0
  raw=$(pnpm outdated --global --format json 2>/dev/null)
  rc=$?
  # pnpm exits 1 both when something is outdated and when it fails; only a
  # failure prints nothing on stdout.
  if [[ -z $raw ]]; then
    (( rc )) && return 1
    return 0
  fi

  (( $+functions[_zpun_filter_newer] )) \
    || source "$_ZPUN_PNPM_LIB_DIR/min_age.zsh"

  print -r -- "$raw" | jq -r '
    if type == "object" then
      to_entries[] |
      select(.value.current and .value.latest and .value.current != .value.latest) |
      [.key, .value.current, .value.latest] | @tsv
    else
      empty
    end
  ' 2>/dev/null | _zpun_filter_newer | _zpun_filter_by_allowlist pnpm
}

# _zpun_installed_version_pnpm <name> — print the version installed right now.
# Returns 1 if the package isn't in pnpm's list, 2 if there is no list. The
# list is an array: recent pnpm keeps globals in separate projects.
_zpun_installed_version_pnpm() {
  emulate -L zsh
  setopt local_options

  local raw version
  raw=$(pnpm ls -g --depth=0 --json 2>/dev/null)
  [[ -n $raw ]] || return 2
  version=$(print -r -- "$raw" | jq -r --arg n "$1" \
    '[.[].dependencies[$n].version // empty][0] // empty' 2>/dev/null) || return 2
  [[ -n $version ]] || return 1
  print -r -- "$version"
}

# _zpun_min_age_lookup_pnpm <name> <version> — npm registry's JSON metadata
# exposes a `.time` map of version → ISO-8601. pnpm resolves from the same
# registry, so the answer is identical to npm's; we hit the registry directly
# rather than shell out to a CLI so users without `npm` installed can still
# get min-age gating on their pnpm globals.
_zpun_min_age_lookup_pnpm() {
  emulate -L zsh
  setopt local_options

  local name=$1 version=$2
  (( $+commands[curl] && $+commands[jq] )) || return 1

  local json
  json=$(curl -fsSL --max-time 5 "https://registry.npmjs.org/${name}" 2>/dev/null) || return 1
  [[ -n $json ]] || return 1

  local iso
  iso=$(print -r -- "$json" | jq -r --arg v "$version" '.time[$v] // empty' 2>/dev/null)
  [[ -n $iso && $iso != null ]] || return 1
  _zpun_min_age_parse_iso8601 "$iso"
}

# _zpun_min_age_versions_pnpm <name> — full version history from the npm
# registry (pnpm resolves from the same registry). Same packument shape as
# npm, so we reuse the shared parser. Resolve-mode (see lib/min_age.zsh).
_zpun_min_age_versions_pnpm() {
  emulate -L zsh
  setopt local_options

  local name=$1
  (( $+commands[curl] && $+commands[jq] )) || return 1
  local json
  json=$(curl -fsSL --max-time 5 "https://registry.npmjs.org/${name}" 2>/dev/null) || return 1
  [[ -n $json ]] || return 1
  print -r -- "$json" | _zpun_min_age_emit_versions_from_npm_doc
}
