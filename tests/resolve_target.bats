#!/usr/bin/env bats

load helpers

setup()    { setup_env ; }
teardown() { teardown_env ; }

# Helper: define a fake versions hook inline. Epoch 1000000000 (~2001) is
# always "old enough"; epoch 9999999999 (~2286) is always "too new".
FAKE='
_zpun_min_age_versions_demo() {
  print -r -- $'\''14.1.0\t9999999999\tstable'\''
  print -r -- $'\''14.0.0\t1000000000\tstable'\''
  print -r -- $'\''13.5.0\t1000000000\tstable'\''
  print -r -- $'\''13.0.0\t1000000000\tstable'\''
}
'

@test "resolve_target: picks newest old-enough below too-new latest" {
  run run_plugin_zsh "
    zsh_pkg_update_nag_min_age_demo=7
    $FAKE
    _zpun_min_age_resolve_target demo pkg 13.0.0 14.1.0
  "
  [ "$status" -eq 0 ]
  [ "$output" = "14.0.0" ]
}

@test "resolve_target: excludes prereleases" {
  run run_plugin_zsh "
    zsh_pkg_update_nag_min_age_demo=7
    _zpun_min_age_versions_demo() {
      print -r -- \$'14.0.0\t1000000000\tprerelease'
      print -r -- \$'13.5.0\t1000000000\tstable'
    }
    _zpun_min_age_resolve_target demo pkg 13.0.0 14.0.0
  "
  [ "$status" -eq 0 ]
  [ "$output" = "13.5.0" ]
}

@test "resolve_target: excludes yanked" {
  run run_plugin_zsh "
    zsh_pkg_update_nag_min_age_demo=7
    _zpun_min_age_versions_demo() {
      print -r -- \$'14.0.0\t1000000000\tyanked'
      print -r -- \$'13.5.0\t1000000000\tstable'
    }
    _zpun_min_age_resolve_target demo pkg 13.0.0 14.0.0
  "
  [ "$status" -eq 0 ]
  [ "$output" = "13.5.0" ]
}

@test "resolve_target: hides (exit 1) when nothing newer qualifies" {
  run run_plugin_zsh "
    zsh_pkg_update_nag_min_age_demo=7
    _zpun_min_age_versions_demo() {
      print -r -- \$'14.1.0\t9999999999\tstable'
      print -r -- \$'13.0.0\t1000000000\tstable'
    }
    _zpun_min_age_resolve_target demo pkg 13.0.0 14.1.0
  "
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "resolve_target: fail-open (exit 2) when no versions hook" {
  run run_plugin_zsh "
    zsh_pkg_update_nag_min_age_nohook=7
    _zpun_min_age_resolve_target nohook pkg 1.0.0 2.0.0
  "
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "resolve_target: fail-open (exit 2) when hook returns nothing" {
  run run_plugin_zsh "
    zsh_pkg_update_nag_min_age_demo=7
    _zpun_min_age_versions_demo() { return 1 }
    _zpun_min_age_resolve_target demo pkg 1.0.0 2.0.0
  "
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "resolve_target: ignores versions above latest" {
  run run_plugin_zsh "
    zsh_pkg_update_nag_min_age_demo=7
    _zpun_min_age_versions_demo() {
      print -r -- \$'15.0.0\t1000000000\tstable'
      print -r -- \$'14.0.0\t1000000000\tstable'
    }
    _zpun_min_age_resolve_target demo pkg 13.0.0 14.0.0
  "
  [ "$status" -eq 0 ]
  [ "$output" = "14.0.0" ]
}

@test "resolve_target: threshold 0 returns latest unchanged" {
  run run_plugin_zsh "
    zsh_pkg_update_nag_min_age_demo=0
    _zpun_min_age_resolve_target demo pkg 13.0.0 14.1.0
  "
  [ "$status" -eq 0 ]
  [ "$output" = "14.1.0" ]
}

@test "resolve_target: a cached list gives the same answer as the first call" {
  # Removing the hook means only the cache can answer the second call.
  run run_plugin_zsh "
    zsh_pkg_update_nag_min_age_demo=7
    _zpun_min_age_versions_demo() {
      print -r -- \$'1.0.0\t1000000000\tstable'
      print -r -- \$'1.1.0\t1000000000\tstable'
      print -r -- \$'1.2.0\t9999999999\tstable'
    }
    _zpun_min_age_resolve_target demo pkg 1.0.0 1.2.0
    unfunction _zpun_min_age_versions_demo
    _zpun_min_age_resolve_target demo pkg 1.0.0 1.2.0
  "
  [ "$status" -eq 0 ]
  [ "$output" = $'1.1.0\n1.1.0' ]
}

# resolve <current> <latest> <row>... — resolve against a fake version list.
# Each row is `version:old|new:status`; min-age is 7 days.
resolve() {
  local current=$1 latest=$2 row ver age vstatus epoch rows=""
  shift 2
  for row in "$@"; do
    IFS=: read -r ver age vstatus <<<"$row"
    epoch=1000000000
    [ "$age" = old ] || epoch=9999999999
    rows="${rows}print -r -- \$'${ver}\t${epoch}\t${vstatus}'
"
  done
  run run_plugin_zsh "
    zsh_pkg_update_nag_min_age_demo=7
    _zpun_min_age_versions_demo() { $rows }
    _zpun_min_age_resolve_target demo pkg '$current' '$latest'
  "
}

@test "resolve_target: a release candidate is offered its final release" {
  resolve 2.0.0-rc.1 2.0.0 2.0.0:old:stable 2.0.0-rc.1:old:prerelease
  [ "$status" -eq 0 ]
  [ "$output" = "2.0.0" ]
}

@test "resolve_target: a prerelease install falls back within its channel" {
  resolve 7.2.0-dev.1 7.2.0-dev.3 \
    7.2.0-dev.3:new:prerelease 7.2.0-dev.2:old:prerelease 7.1.2:old:stable
  [ "$status" -eq 0 ]
  [ "$output" = "7.2.0-dev.2" ]
}

@test "resolve_target: a prerelease from another channel is not a substitute" {
  resolve 2.0.0-rc.1 2.0.1-rc.1 2.0.1-rc.1:new:prerelease 2.0.1-canary.1:old:prerelease
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "resolve_target: a stable install is never offered a prerelease substitute" {
  resolve 1.0.0 2.0.0-rc.2 2.0.0-rc.2:new:prerelease 2.0.0-rc.1:old:prerelease
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "resolve_target: a too-new stable release doesn't fall back to a prerelease" {
  resolve 2.0.0-rc.1 2.0.0 2.0.0:new:stable 2.0.0-rc.2:old:prerelease
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "resolve_target: channel labels ignore a hyphenated hash and date" {
  # React's style: one hyphenated identifier.
  resolve 19.3.0-canary-aa-20261201 19.3.0-canary-cc-20261220 \
    19.3.0-canary-cc-20261220:new:prerelease 19.3.0-canary-bb-20261210:old:prerelease
  [ "$output" = "19.3.0-canary-bb-20261210" ]
}

@test "resolve_target: channel labels ignore a digit suffix" {
  resolve 2.0.0-beta1 2.0.0-beta3 2.0.0-beta3:new:prerelease 2.0.0-beta2:old:prerelease
  [ "$output" = "2.0.0-beta2" ]
}

@test "resolve_target: unlabelled prereleases share one channel" {
  resolve 1.0.0-0 1.0.0-2 1.0.0-2:new:prerelease 1.0.0-1:old:prerelease
  [ "$status" -eq 0 ]
  [ "$output" = "1.0.0-1" ]
}

@test "resolve_target: yanked prereleases stay excluded" {
  resolve 7.2.0-dev.1 7.2.0-dev.3 7.2.0-dev.3:new:prerelease 7.2.0-dev.2:old:yanked
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}
