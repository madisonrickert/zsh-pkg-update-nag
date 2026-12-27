# RubyGems outdated-global provider.
#
# `gem outdated` prints lines of the form:
#   pkgname (current < latest)

_zpun_provider_gem() {
  emulate -L zsh
  setopt local_options

  (( $+commands[gem] )) || return 0

  local raw
  # Offline, gem prints nothing and exits 0, exactly as if all were current.
  raw=$(gem outdated 2>/dev/null) || return 1

  local line name current latest
  while IFS= read -r line; do
    [[ -n $line ]] || continue
    if [[ $line =~ '^([A-Za-z0-9_.-]+)[[:space:]]+\(([^<]+)<[[:space:]]*([^)]+)\)' ]]; then
      name=${match[1]}
      current=${match[2]// /}
      latest=${match[3]// /}
      print -r -- "${name}"$'\t'"${current}"$'\t'"${latest}"
    fi
  done <<< "$raw" | _zpun_filter_by_allowlist gem
}

# _zpun_min_age_versions_gem <name> — full version history from RubyGems.
# `versions.json` carries a `prerelease` boolean per version; yanked versions
# are omitted by the API. Resolve-mode (see lib/min_age.zsh).
_zpun_min_age_versions_gem() {
  emulate -L zsh
  setopt local_options

  local name=$1
  (( $+commands[curl] && $+commands[jq] )) || return 1
  local json
  json=$(curl -fsSL --max-time 5 "https://rubygems.org/api/v1/versions/${name}.json" 2>/dev/null) || return 1
  [[ -n $json ]] || return 1

  print -r -- "$json" | jq -r '
    .[]
    | [.number, .created_at,
       (if (.prerelease == true) then "prerelease" else "stable" end)] | @tsv
  ' 2>/dev/null | _zpun_min_age_emit_versions_from_iso_tsv
}

# _zpun_min_age_lookup_gem <name> <version> — RubyGems JSON API.
_zpun_min_age_lookup_gem() {
  emulate -L zsh
  setopt local_options

  local name=$1 version=$2
  (( $+commands[curl] && $+commands[jq] )) || return 1

  local json
  json=$(curl -fsSL --max-time 5 "https://rubygems.org/api/v1/versions/${name}.json" 2>/dev/null) || return 1
  [[ -n $json ]] || return 1

  local iso
  iso=$(print -r -- "$json" | jq -r --arg v "$version" '.[] | select(.number==$v) | .created_at' 2>/dev/null | head -n 1)
  [[ -n $iso ]] || return 1
  _zpun_min_age_parse_iso8601 "$iso"
}
