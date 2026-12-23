#!/usr/bin/env bats

load helpers

setup()    { setup_env ; }
teardown() { teardown_env ; }

@test "brew provider emits tsv for outdated formulae and casks" {
  run run_plugin_zsh "_zpun_provider_brew"
  [ "$status" -eq 0 ]
  [[ "$output" == *"gh	2.60.0	2.62.0"* ]] || return 1
  [[ "$output" == *"fd	10.1.0	10.2.0"* ]] || return 1
  [[ "$output" == *"example-app@latest	0.9.0	0.9.1"* ]] || return 1
}

@test "brew provider is silent when nothing is outdated" {
  ZPUN_FIXTURE_BREW=empty run run_plugin_zsh "_zpun_provider_brew"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "npm provider tolerates exit 1 when any outdated" {
  run run_plugin_zsh "_zpun_provider_npm"
  [ "$status" -eq 0 ]
  [[ "$output" == *"pnpm	9.0.0	9.5.1"* ]] || return 1
  [[ "$output" == *"typescript	5.4.0	5.5.0"* ]] || return 1
}

@test "pnpm provider parses --format json output" {
  run run_plugin_zsh "_zpun_provider_pnpm"
  [ "$status" -eq 0 ]
  [[ "$output" == *"rollup	4.30.0	4.31.0"* ]] || return 1
  [[ "$output" == *"vite	5.0.0	5.1.0"* ]] || return 1
}

@test "pnpm provider is silent when nothing is outdated" {
  ZPUN_FIXTURE_PNPM=empty run run_plugin_zsh "_zpun_provider_pnpm"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "npm provider never offers a version older than the installed one" {
  ZPUN_FIXTURE_NPM=older run run_plugin_zsh "_zpun_provider_npm"
  [ "$status" -eq 0 ]
  [ "$output" = $'rc-tool\t2.0.0-rc.1\t2.0.0\nis-number\t6.0.0\t7.0.0' ]
}

@test "npm provider applies the allowlist to the rows that are upgrades" {
  ZPUN_FIXTURE_NPM=older run run_plugin_zsh "zsh_pkg_update_nag_npm=(typescript is-number); _zpun_provider_npm"
  [ "$status" -eq 0 ]
  [ "$output" = $'is-number\t6.0.0\t7.0.0' ]
}

@test "pnpm provider never offers a version older than the installed one" {
  ZPUN_FIXTURE_PNPM=older run run_plugin_zsh "_zpun_provider_pnpm"
  [ "$status" -eq 0 ]
  [ "$output" = $'rc-tool\t2.0.0-rc.1\t2.0.0\nis-number\t6.0.0\t7.0.0' ]
}

@test "pnpm provider applies the allowlist to the rows that are upgrades" {
  ZPUN_FIXTURE_PNPM=older run run_plugin_zsh "zsh_pkg_update_nag_pnpm=(typescript is-number); _zpun_provider_pnpm"
  [ "$status" -eq 0 ]
  [ "$output" = $'is-number\t6.0.0\t7.0.0' ]
}

@test "bun provider parses the outdated -g table" {
  run run_plugin_zsh "_zpun_provider_bun"
  [ "$status" -eq 0 ]
  [[ "$output" == *"is-number	6.0.0	7.0.0"* ]] || return 1
  [[ "$output" == *"@scope/x	1.0.0	1.2.0"* ]] || return 1
  [[ "$output" != *"same"* ]] || return 1
  [[ "$output" != *"Package"* ]] || return 1
}

@test "bun provider is silent when nothing is outdated" {
  ZPUN_FIXTURE_BUN=empty run run_plugin_zsh "_zpun_provider_bun"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "bun provider keeps bun-min-age-capped rows only when they upgrade" {
  ZPUN_FIXTURE_BUN=capped run run_plugin_zsh "_zpun_provider_bun"
  [ "$status" -eq 0 ]
  [[ "$output" == *"semver	7.5.0	7.6.0"* ]] || return 1
  [[ "$output" != *"is-number"* ]] || return 1
  [[ "$output" != *"*"* ]] || return 1
}

@test "bun provider offers Update when Latest is older than installed" {
  # A prerelease global: `latest` would be a downgrade, but the channel moved on.
  ZPUN_FIXTURE_BUN=channel run run_plugin_zsh "_zpun_provider_bun"
  [ "$status" -eq 0 ]
  [ "$output" = "typescript	7.2.0-dev.20261205.1	7.2.0-dev.20261217.1" ]
}

@test "bun provider drops a row when neither column is newer" {
  ZPUN_FIXTURE_BUN=older run run_plugin_zsh "_zpun_provider_bun"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "bun provider strips the min-age marker from Update" {
  ZPUN_FIXTURE_BUN=capped-update run run_plugin_zsh "_zpun_provider_bun"
  [ "$status" -eq 0 ]
  [ "$output" = "semver	7.5.0	7.6.0" ]
}

@test "bun provider keeps complete rows when bun exits non-zero" {
  ZPUN_FIXTURE_BUN=partial run run_plugin_zsh "_zpun_provider_bun"
  [ "$status" -eq 0 ]
  [ "$output" = "semver	7.5.0	7.6.0" ]
}

@test "bun provider parses the table when the user exports FORCE_COLOR" {
  run run_plugin_zsh "export FORCE_COLOR=1; _zpun_provider_bun; print -r -- \"FORCE_COLOR=\$FORCE_COLOR\""
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "is-number	6.0.0	7.0.0" ]
  [ "${lines[1]}" = "@scope/x	1.0.0	1.2.0" ]
  [ "${lines[2]}" = "FORCE_COLOR=1" ]
}

@test "bun provider is silent when bun fails" {
  ZPUN_FIXTURE_BUN=fail run run_plugin_zsh "_zpun_provider_bun"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "bun versions hook delegates to the npm registry lookup" {
  run run_plugin_zsh "_zpun_min_age_versions_bun rollup"
  [ "$status" -eq 0 ]
  [ -n "$output" ]
}

@test "uv provider parses 'latest: vX' lines" {
  run run_plugin_zsh "_zpun_provider_uv"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ruff	0.6.0	0.6.4"* ]] || return 1
}

@test "gem provider parses 'pkg (current < latest)' lines" {
  run run_plugin_zsh "zsh_pkg_update_nag_gem=all; _zpun_provider_gem"
  [ "$status" -eq 0 ]
  [[ "$output" == *"rails	7.1.0	7.2.0"* ]] || return 1
  [[ "$output" == *"rspec	3.12.0	3.13.0"* ]] || return 1
}

@test "cargo provider emits tsv for rows tagged 'Yes'" {
  run run_plugin_zsh "_zpun_provider_cargo"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ripgrep	13.0.0	14.1.0"* ]] || return 1
  [[ "$output" == *"cargo-edit	0.12.0	0.13.0"* ]] || return 1
  # Up-to-date rows ("No") must be filtered out.
  [[ "$output" != *"cargo-update	"* ]] || return 1
}

@test "cargo provider is silent when every row is 'No'" {
  ZPUN_FIXTURE_CARGO=empty run run_plugin_zsh "_zpun_provider_cargo"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "cargo provider skips silently when cargo-install-update is missing" {
  ZPUN_FIXTURE_CARGO=missing run run_plugin_zsh "_zpun_provider_cargo"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "cargo provider stays silent when 'install-update --list' fails" {
  # A non-zero `--list` (registry unreachable, malformed cooldown, etc.)
  # must fail-open to an empty result, not surface a partial/garbage row.
  ZPUN_FIXTURE_CARGO=fail run run_plugin_zsh "_zpun_provider_cargo"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "cargo provider forwards --cooldown when min_age threshold is set" {
  # Fixture's default mode emits no Yes rows when --cooldown is passed,
  # simulating native cargo-update cooldown filtering. A configured
  # threshold should round-trip through the fixture as an empty result set.
  run run_plugin_zsh "zsh_pkg_update_nag_min_age_cargo=7; _zpun_provider_cargo"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "cargo provider omits --cooldown when min_age is 0" {
  # Sanity: without a threshold, the full outdated set comes through (the
  # fixture only suppresses rows when --cooldown is on the command line).
  run run_plugin_zsh "_zpun_provider_cargo"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ripgrep	13.0.0	14.1.0"* ]] || return 1
}

@test "cargo provider skips --cooldown on legacy cargo-update lacking the flag" {
  # 'old' mode's --help omits --cooldown; the provider should detect that
  # and not pass the flag, surfacing every Yes row unfiltered even when
  # min_age is set. We log the degradation but don't block the scan.
  ZPUN_FIXTURE_CARGO=old run run_plugin_zsh "zsh_pkg_update_nag_min_age_cargo=7; _zpun_provider_cargo"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ripgrep	13.0.0	14.1.0"* ]] || return 1
  [[ "$output" == *"cargo-edit	0.12.0	0.13.0"* ]] || return 1
}

@test "cargo provider skips silently when another cargo holds the package-cache lock" {
  # Simulate a concurrent cargo process by holding an exclusive flock on the
  # package-cache file in a background subshell while the provider runs.
  mkdir -p "$TMP_DIR/cargo-home"
  : > "$TMP_DIR/cargo-home/.package-cache"

  CARGO_HOME="$TMP_DIR/cargo-home" run run_plugin_zsh '
    zmodload zsh/system
    coproc { zsystem flock "$CARGO_HOME/.package-cache" && read -r _ }
    # Wait until the coprocess has acquired the lock — probe non-blockingly
    # ourselves until acquisition fails, which means the coproc holds it.
    integer i=0
    while (( i++ < 50 )); do
      if ! ( zsystem flock -t 0 "$CARGO_HOME/.package-cache" ) 2>/dev/null; then
        break
      fi
      sleep 0.05
    done
    _zpun_provider_cargo
    # Release the coprocess so it can exit cleanly.
    print -p done
    wait
  '
  [ "$status" -eq 0 ]
  # The fixture would normally emit ripgrep + cargo-edit rows; the lock probe
  # should bail before invoking the fixture, leaving stdout empty.
  [ -z "$output" ]
}

@test "allowlist filters brew results" {
  run run_plugin_zsh "zsh_pkg_update_nag_brew=(gh); _zpun_config_load; _zpun_provider_brew"
  [ "$status" -eq 0 ]
  [[ "$output" == *"gh	"* ]] || return 1
  [[ "$output" != *"fd	"* ]] || return 1
}

@test "manager set to off is skipped" {
  run run_plugin_zsh "zsh_pkg_update_nag_brew=off; _zpun_manager_enabled brew && echo ENABLED || echo DISABLED"
  [ "$status" -eq 0 ]
  [[ "$output" == *"DISABLED"* ]] || return 1
}

@test "npm versions hook classifies stable/prerelease and excludes unpublished" {
  run run_plugin_zsh "_zpun_min_age_versions_npm typescript"
  [ "$status" -eq 0 ]
  # stable release
  [[ "$output" == *$'5.4.5\t'*$'\tstable'* ]] || return 1
  # prerelease (semver -)
  [[ "$output" == *$'5.5.0-rc.1\t'*$'\tprerelease'* ]] || return 1
  # `npm view --json` returns `.versions` as a plain array with no per-version
  # deprecation, so a normal version is classified stable. (Deprecation is a
  # registry-document signal, exercised by the pnpm hook below.)
  [[ "$output" == *$'5.4.0\t'*$'\tstable'* ]] || return 1
  # header keys must not leak as versions
  [[ "$output" != *"created"* ]] || return 1
  [[ "$output" != *"modified"* ]] || return 1
  # unpublished version (in .time but absent from the .versions array) excluded
  [[ "$output" != *$'5.4.6\t'* ]] || return 1
}

@test "npm versions hook returns non-zero on fetch failure" {
  ZPUN_FIXTURE_NPM_VERSIONS=fail run run_plugin_zsh "_zpun_min_age_versions_npm typescript"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "pnpm versions hook classifies stable/prerelease/yanked from registry" {
  run run_plugin_zsh "_zpun_min_age_versions_pnpm rollup"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'5.1.0\t'*$'\tstable'* ]] || return 1
  [[ "$output" == *$'5.2.0-rc.1\t'*$'\tprerelease'* ]] || return 1
  [[ "$output" == *$'4.0.0\t'*$'\tyanked'* ]] || return 1
}

@test "pnpm versions hook returns non-zero on curl failure" {
  ZPUN_FIXTURE_CURL=fail run run_plugin_zsh "_zpun_min_age_versions_pnpm rollup"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "uv versions hook classifies stable/prerelease/yanked from pypi" {
  run run_plugin_zsh "_zpun_min_age_versions_uv ruff"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'0.6.4\t'*$'\tstable'* ]] || return 1
  [[ "$output" == *$'0.7.0a1\t'*$'\tprerelease'* ]] || return 1
  [[ "$output" == *$'0.5.0\t'*$'\tyanked'* ]] || return 1
}

@test "uv versions hook returns non-zero on curl failure" {
  ZPUN_FIXTURE_CURL=fail run run_plugin_zsh "_zpun_min_age_versions_uv ruff"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "gem versions hook classifies stable/prerelease from rubygems" {
  run run_plugin_zsh "_zpun_min_age_versions_gem rails"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'7.2.0\t'*$'\tstable'* ]] || return 1
  [[ "$output" == *$'7.3.0.beta1\t'*$'\tprerelease'* ]] || return 1
}

@test "gem versions hook returns non-zero on curl failure" {
  ZPUN_FIXTURE_CURL=fail run run_plugin_zsh "_zpun_min_age_versions_gem rails"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}
