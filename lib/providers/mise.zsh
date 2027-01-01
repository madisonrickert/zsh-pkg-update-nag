# mise outdated-tool provider (table parse, no jq).
# Upgrade: mise upgrade <tool> [--minimum-release-age Nd] (no --bump).
# Min-age is handled natively by mise (`minimum_release_age` in config, and
# `--minimum-release-age` on CLI). Prefer the config setting for install-time
# protection; when the plugin min-age is set we also forward it on scan/upgrade.

_zpun_provider_mise() {
  emulate -L zsh
  setopt local_options

  (( $+commands[mise] )) || return 0

  # Mirror cargo: resolve threshold inline (provider subshell may lack min_age.zsh).
  local threshold
  if (( ${+zsh_pkg_update_nag_min_age_mise} )); then
    threshold=${zsh_pkg_update_nag_min_age_mise:-0}
  else
    threshold=${zsh_pkg_update_nag_min_age:-0}
  fi

  local -a outdated_cmd
  outdated_cmd=(mise outdated)
  if (( threshold > 0 )); then
    # Best-effort: older mise without the flag is detected via --help.
    if mise outdated --help 2>/dev/null | grep -q -- '--minimum-release-age'; then
      outdated_cmd+=(--minimum-release-age "${threshold}d")
    fi
  fi

  local raw line name current latest
  # Prefer --no-header when available; otherwise skip the header by pattern.
  if mise outdated --help 2>/dev/null | grep -q -- '--no-header'; then
    outdated_cmd+=(--no-header)
  fi
  raw=$("${outdated_cmd[@]}" 2>/dev/null) || return 0
  [[ -n $raw ]] || return 0

  while IFS= read -r line; do
    [[ -n $line && $line != Plugin* && $line != TOOL* && $line != ---* ]] || continue
    # name  requested  current  latest
    if [[ $line =~ '^[[:space:]]*([A-Za-z0-9_@./+-]+)[[:space:]]+[^[:space:]]+[[:space:]]+([^[:space:]]+)[[:space:]]+([^[:space:]]+)' ]]; then
      name=${match[1]}; current=${match[2]}; latest=${match[3]}
      [[ $current != "$latest" ]] || continue
      print -r -- "${name}"$'	'"${current}"$'	'"${latest}"
    fi
  done <<< "$raw" | _zpun_filter_by_allowlist mise
}
