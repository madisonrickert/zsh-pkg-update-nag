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
  [ "$status" -eq 3 ]   # rows are good, but some may be missing
  [ "$output" = "semver	7.5.0	7.6.0" ]
}

@test "bun provider parses the table when the user exports FORCE_COLOR" {
  run run_plugin_zsh "export FORCE_COLOR=1; _zpun_provider_bun; print -r -- \"FORCE_COLOR=\$FORCE_COLOR\""
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "is-number	6.0.0	7.0.0" ]
  [ "${lines[1]}" = "@scope/x	1.0.0	1.2.0" ]
  [ "${lines[2]}" = "FORCE_COLOR=1" ]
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

@test "uv provider parses uv 0.14's '[latest: X]' lines" {
  run run_plugin_zsh "_zpun_provider_uv"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[1]}" = "ansible	14.3.1	15.1.0" ]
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

@test "cargo provider reports a failed scan when another cargo holds the package-cache lock" {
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
    print -r -- "rc=$?"
    # Release the coprocess so it can exit cleanly.
    print -p done
    wait
  '
  [ "$status" -eq 0 ]
  # The fixture would normally emit ripgrep + cargo-edit rows; the lock probe
  # should bail before invoking the fixture, without any rows.
  [ "$output" = "rc=1" ]
}

# _allowlisted <value> — an allowlist given as a string, as an exported
# variable has to be. Prints the brew rows that pass.
_allowlisted() {
  run_plugin_zsh "zsh_pkg_update_nag_brew=$1; _zpun_provider_brew | cut -f1"
}

@test "allowlist as a string: several names, however they are separated" {
  local v
  for v in "'gh fd'" "\$'gh\tfd'" "\$'  gh \t\n fd '"; do
    run _allowlisted "$v"
    [ "$status" -eq 0 ]
    [ "$output" = $'gh\nfd' ] || { echo "$v -> $output"; return 1; }
  done
}

@test "allowlist as a string: one name" {
  run _allowlisted gh
  [ "$status" -eq 0 ]
  [ "$output" = gh ]
}

@test "allowlist as a string: only whitespace turns the manager off" {
  run run_plugin_zsh "zsh_pkg_update_nag_brew=\$' \t '; _zpun_manager_enabled brew && echo ON || echo OFF"
  [ "$output" = OFF ]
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

# ---------------------------------------------------------------------------
# _zpun_installed_version_<m>: what is installed right now, from the manager's
# own local listing. 1 = not in the list, 2 = no usable list.
# ---------------------------------------------------------------------------

# _installed <manager> <package>… — print "<version>|<status>" for each.
_installed() {
  local m=$1; shift
  PATH="$TMP_DIR/bin:$PATH" run_plugin_zsh "
    local v p
    for p in $*; do v=\$(_zpun_installed_version_$m \$p); print -r -- \"\$v|\$?\"; done
  "
}

@test "installed version, npm: exact names, scopes, links, and a non-zero exit" {
  _stub npm <<'EOF'
#!/bin/bash
[ "$*" = "ls -g --depth=0 --parseable --long" ] || exit 9
cat <<'OUT'
/p/lib:lib@
/p/lib/node_modules/@types/node:@types/node@20.0.0
/p/lib/node_modules/foo-bar:foo-bar@3.0.0
/p/lib/node_modules/foo:foo@1.0.0-rc.1
/p/lib/node_modules/linked:linked@4.0.0:/src/linked
OUT
exit 1
EOF
  run _installed npm foo foo-bar @types/node node linked lib
  [ "$status" -eq 0 ]
  [ "$output" = $'1.0.0-rc.1|0\n3.0.0|0\n20.0.0|0\n|1\n4.0.0|0\n|1' ]
}

@test "installed version, pnpm: every project in the list counts" {
  _stub pnpm <<'EOF'
#!/bin/bash
[ "$*" = "ls -g --depth=0 --json" ] || exit 9
cat <<'OUT'
[{"path":"/a","dependencies":{"foo-bar":{"version":"3.0.0"}}},
 {"path":"/b"},
 {"path":"/c","dependencies":{"@types/node":{"version":"20.0.0"},"foo":{"version":"1.0.0"}}}]
OUT
EOF
  run _installed pnpm foo @types/node node
  [ "$status" -eq 0 ]
  [ "$output" = $'1.0.0|0\n20.0.0|0\n|1' ]
}

@test "installed version, bun: reads the tree, in color or not" {
  _stub bun <<'EOF'
#!/bin/bash
[ "$*" = "pm ls -g" ] && [ -z "$FORCE_COLOR" ] && [ "$NO_COLOR" = 1 ] || exit 9
cat <<'OUT'
/home/me/.bun/install/global node_modules (3)
├── @types/node@20.0.0
├── foo-bar@3.0.0
└── foo@1.0.0
OUT
EOF
  run _installed bun foo @types/node node
  [ "$status" -eq 0 ]
  [ "$output" = $'1.0.0|0\n20.0.0|0\n|1' ]
}

@test "installed version, uv: skips the executables under each tool" {
  _stub uv <<'EOF'
#!/bin/bash
[ "$*" = "tool list" ] || exit 9
cat <<'OUT'
foo-bar v3.0.0
- foo
- foo-bar
ruff v0.6.0
- ruff
OUT
EOF
  run _installed uv ruff foo-bar foo
  [ "$status" -eq 0 ]
  [ "$output" = $'0.6.0|0\n3.0.0|0\n|1' ]
}

@test "installed version: a listing that fails is not the same as not installed" {
  local m
  for m in npm pnpm bun uv; do
    printf '#!/bin/bash\necho broken >&2\nexit 1\n' | _stub "$m"
    run _installed "$m" foo
    [ "$status" -eq 0 ] || return 1
    [ "${lines[${#lines[@]}-1]}" = "|2" ] || return 1
  done
}

@test "empty array allowlist entries disable rather than broaden a manager" {
  run run_plugin_zsh 'zsh_pkg_update_nag_npm=("" ""); _zpun_manager_enabled npm && echo ON || echo OFF; _zpun_provider_npm'
  [ "$status" -eq 0 ]
  [ "$output" = OFF ]
}

@test "whitespace-only array allowlist disables a manager" {
  run run_plugin_zsh "zsh_pkg_update_nag_npm=(' ' \$'\t'); _zpun_manager_enabled npm && echo ON || echo OFF"
  [ "$status" -eq 0 ]
  [ "$output" = OFF ]
}

@test "array allowlist with blank entries still offers its named package only" {
  run run_plugin_zsh 'zsh_pkg_update_nag_npm=("" " " typescript); _zpun_manager_enabled npm && echo ON || echo OFF; _zpun_provider_npm'
  [ "$status" -eq 0 ]
  [ "$output" = $'ON\ntypescript\t5.4.0\t5.5.0' ]
}

@test "a manager whose listing fails reports a failed scan, not an empty one" {
  export ZPUN_FIXTURE_BREW=fail ZPUN_FIXTURE_NPM=fail ZPUN_FIXTURE_PNPM=fail \
    ZPUN_FIXTURE_BUN=fail ZPUN_FIXTURE_UV=fail ZPUN_FIXTURE_GEM=fail ZPUN_FIXTURE_CARGO=fail
  local m
  for m in brew npm pnpm bun uv gem cargo; do
    run run_plugin_zsh "_zpun_provider_$m"
    [ "$status" -eq 1 ] || { echo "$m -> status $status"; return 1; }
    [ -z "$output" ] || { echo "$m -> $output"; return 1; }
  done
}

@test "a manager with nothing outdated reports a good scan" {
  export ZPUN_FIXTURE_BREW=empty ZPUN_FIXTURE_NPM=empty ZPUN_FIXTURE_PNPM=empty \
    ZPUN_FIXTURE_BUN=empty ZPUN_FIXTURE_UV=empty ZPUN_FIXTURE_GEM=empty ZPUN_FIXTURE_CARGO=empty
  local m
  for m in brew npm pnpm bun uv gem cargo; do
    run run_plugin_zsh "_zpun_provider_$m"
    [ "$status" -eq 0 ] || { echo "$m -> status $status"; return 1; }
    [ -z "$output" ] || { echo "$m -> $output"; return 1; }
  done
}

@test "bun provider: no globals installed is not a failed scan" {
  ZPUN_FIXTURE_BUN=none run run_plugin_zsh "_zpun_provider_bun"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# _npm_prefix <dir> — an npm whose global prefix is <dir> and whose listing
# fails the way npm 11 does when <dir>/lib doesn't exist.
_npm_prefix() {
  _stub npm <<EOF_NPM
#!/bin/sh
[ "\$1" = config ] && { echo "$1"; exit 0; }
echo "npm error code ENOENT" >&2
exit 254
EOF_NPM
  PATH="$TMP_DIR/bin:$PATH"
}

@test "npm provider: a global prefix never installed into is not a failed scan" {
  _npm_prefix "$TMP_DIR/prefix"
  run run_plugin_zsh "_zpun_provider_npm"
  [ "$status" -eq 0 ]
  mkdir -p "$TMP_DIR/prefix/lib"
  run run_plugin_zsh "_zpun_provider_npm"
  [ "$status" -eq 1 ]
}

@test "npm provider: an unreadable npm config is a failed scan" {
  printf '#!/bin/sh\nexit 1\n' | _stub npm
  PATH="$TMP_DIR/bin:$PATH" run run_plugin_zsh "_zpun_provider_npm"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "brew provider without jq: a failed half keeps the other half's rows" {
  _stub brew <<'EOF_BREW'
#!/bin/sh
case "$*" in *--cask*) exit 1 ;; esac
echo gh
EOF_BREW
  # Some systems ship jq in /usr/bin, so use a PATH with only what's needed.
  local tool
  for tool in env zsh mkdir cat; do ln -s "$(command -v "$tool")" "$TMP_DIR/bin/$tool"; done
  PATH="$TMP_DIR/bin" run run_plugin_zsh "_zpun_provider_brew"
  [ "$status" -eq 3 ]
  [ "$output" = $'gh\t?\t?' ]
}

@test "collector: a failed manager is reported and the others' rows are kept" {
  export ZPUN_FIXTURE_UV=fail ZPUN_FIXTURE_BUN=partial
  run run_plugin_zsh "_zpun_collect_outdated"
  [ "$status" -eq 1 ]
  [[ "$output" == *$'npm\ttypescript\t5.4.0\t5.5.0'* ]] || return 1
  [[ "$output" == *$'bun\tsemver\t7.5.0\t7.6.0'* ]] || return 1
  [[ "$output" != *$'uv\t'* ]] || return 1
}

@test "allowlist array holding only all or off means all or off" {
  local v
  for v in "(all)" "('' all)"; do
    run _allowlisted "$v"
    [ "$output" = $'gh\nfd\nexample-app@latest' ] || { echo "$v -> $output"; return 1; }
  done
  run run_plugin_zsh "zsh_pkg_update_nag_brew=(off); _zpun_manager_enabled brew && echo ON || echo OFF"
  [ "$output" = OFF ]
  run _allowlisted "(all gh)"
  [ "$output" = gh ]
}
