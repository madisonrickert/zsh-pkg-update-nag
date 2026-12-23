#!/usr/bin/env bats

load helpers

setup()    { setup_env ; }
teardown() { teardown_env ; }

@test "versions cache: put then get returns rows within TTL" {
  run run_plugin_zsh "
    _zpun_min_age_versions_cache_put uv ruff \$'0.6.4\t1577000000\tstable' \$'0.6.0\t1576000000\tstable'
    _zpun_min_age_versions_cache_get uv ruff
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *$'0.6.4\t1577000000\tstable'* ]] || return 1
  [[ "$output" == *$'0.6.0\t1576000000\tstable'* ]] || return 1
}

@test "versions cache: get misses when TTL is zero" {
  ZSH_PKG_UPDATE_NAG_MIN_AGE_LIST_TTL=0 run run_plugin_zsh "
    _zpun_min_age_versions_cache_put uv ruff \$'0.6.4\t1577000000\tstable'
    _zpun_min_age_versions_cache_get uv ruff
  "
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "versions cache: safe_name encodes scoped npm names" {
  run run_plugin_zsh "_zpun_min_age_versions_safe_name '@types/node'"
  [ "$status" -eq 0 ]
  [[ "$output" != *"/"* ]] || return 1
  [[ "$output" != *"@"* ]] || return 1
}

@test "versions cache: scoped name round-trips through put/get" {
  run run_plugin_zsh "
    _zpun_min_age_versions_cache_put npm '@types/node' \$'20.0.0\t1577000000\tstable'
    _zpun_min_age_versions_cache_get npm '@types/node'
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *$'20.0.0\t1577000000\tstable'* ]] || return 1
}

@test "versions cache: get returns one line per row" {
  run run_plugin_zsh "
    _zpun_min_age_versions_cache_put uv ruff \$'0.6.4\t1577000000\tstable' \$'0.6.2\t1576500000\tyanked' \$'0.6.0\t1576000000\tstable'
    _zpun_min_age_versions_cache_get uv ruff
  "
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" = $'0.6.4\t1577000000\tstable' ]
  [ "${lines[1]}" = $'0.6.2\t1576500000\tyanked' ]
  [ "${lines[2]}" = $'0.6.0\t1576000000\tstable' ]
}

@test "versions cache: a single-row list reads back as one row" {
  run run_plugin_zsh "
    _zpun_min_age_versions_cache_put uv ruff \$'0.6.4\t1577000000\tstable'
    _zpun_min_age_versions_cache_get uv ruff
  "
  [ "$status" -eq 0 ]
  [ "$output" = $'0.6.4\t1577000000\tstable' ]
}

@test "versions cache: past 500 files, the oldest are removed" {
  local dir="$XDG_STATE_HOME/zsh-pkg-update-nag/version_lists" i
  mkdir -p "$dir"
  for i in {1..500}; do : > "$dir/npm__new$i.tsv"; done
  for i in 1 2 3; do touch -t 202001010000 "$dir/npm__old$i.tsv"; done
  run run_plugin_zsh "_zpun_min_age_versions_cache_evict"
  [ "$status" -eq 0 ]
  [ "$(find "$dir" -name 'npm__old*' | wc -l)" -eq 0 ]
  [ "$(find "$dir" -name 'npm__new*' | wc -l)" -eq 500 ]
}
