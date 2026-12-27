#!/usr/bin/env bats

load helpers

setup()    { setup_env ; }
teardown() { teardown_env ; }

@test "tier-1 'n' skips everything and prints 'Skipped'" {
  run run_plugin_zsh "
    NO_COLOR=1
    lines=( \$'brew\tgh\t2.60.0\t2.62.0' \$'npm\tpnpm\t9.0.0\t9.5.1' )
    _zpun_ui_prompt_and_upgrade \"\${lines[@]}\" <<< 'n'
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"2 updates available"* ]] || return 1
  [[ "$output" == *"Update all?"* ]] || return 1
  [[ "$output" == *"Skipped."* ]] || return 1
  [[ "$output" != *"fixture upgraded"* ]] || return 1
  [[ "$output" != *"fixture installed"* ]] || return 1
}

@test "tier-1 'Y' upgrades all packages" {
  run run_plugin_zsh "
    NO_COLOR=1
    lines=( \$'brew\tgh\t2.60.0\t2.62.0' \$'npm\tpnpm\t9.0.0\t9.5.1' )
    _zpun_ui_prompt_and_upgrade \"\${lines[@]}\" <<< 'y'
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"brew fixture upgraded: gh"* ]] || return 1
  [[ "$output" == *"npm fixture installed"* ]] || return 1
  [[ "$output" == *"Done."* ]] || return 1
}

@test "tier-2 's' then 'y','n' upgrades only the first" {
  run run_plugin_zsh "
    NO_COLOR=1
    lines=( \$'brew\tgh\t2.60.0\t2.62.0' \$'npm\tpnpm\t9.0.0\t9.5.1' )
    _zpun_ui_prompt_and_upgrade \"\${lines[@]}\" <<< 'syn'
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"brew fixture upgraded: gh"* ]] || return 1
  [[ "$output" != *"npm fixture installed"* ]] || return 1
  [[ "$output" == *"Done."* ]] || return 1
}

@test "collect returns nothing when all managers report empty" {
  ZPUN_FIXTURE_BREW=empty ZPUN_FIXTURE_NPM=empty ZPUN_FIXTURE_PNPM=empty ZPUN_FIXTURE_BUN=empty ZPUN_FIXTURE_UV=empty ZPUN_FIXTURE_CARGO=empty \
    run run_plugin_zsh "_zpun_collect_outdated"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "collect aggregates across multiple managers with manager-prefix" {
  # Export so the per-provider subshell inherits the override.
  run run_plugin_zsh "export zsh_pkg_update_nag_gem=all; _zpun_collect_outdated"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'brew\tgh\t2.60.0\t2.62.0'* ]] || return 1
  [[ "$output" == *$'npm\tpnpm\t9.0.0\t9.5.1'* ]] || return 1
  [[ "$output" == *$'uv\truff\t0.6.0\t0.6.4'* ]] || return 1
  [[ "$output" == *$'gem\trails\t7.1.0\t7.2.0'* ]] || return 1
  [[ "$output" == *$'cargo\tripgrep\t13.0.0\t14.1.0'* ]] || return 1
}

@test "collect emits only well-formed manager rows (regression for #4)" {
  # Regression for #4: `local pkg_current pkg_rest target rc` was re-declared
  # inside the per-manager loop. Once a second manager had updates, re-running
  # `local` on already-set names printed their leftover values
  # (pkg_current=…, rc=…) onto the collector's captured stdout. Those bogus
  # lines carry no tabs, so the renderer's ${(s:\t:)line}[N] char-indexed them
  # into single-character garbage ("p", "k", …) and the upgrade path reported
  # "unknown manager: p". Assert every emitted row is a real manager-prefixed
  # TSV line so any such stdout leak fails the suite.
  run run_plugin_zsh "export zsh_pkg_update_nag_gem=all; _zpun_collect_outdated"
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  bogus="$(printf '%s\n' "$output" | grep -vE $'^(brew|npm|pnpm|bun|uv|gem|cargo)\t' | grep -v '^$' || true)"
  [ -z "$bogus" ] || { echo "non-row output leaked into collector:"; echo "$bogus"; false; }
}

@test "collect surfaces bun rows that need a version comparison" {
  # The collector runs each provider in a bare subshell with only the config
  # and that provider loaded, so this covers bun sourcing min_age.zsh itself.
  # Earlier provider tests can't: the test helper loads everything up front.
  only_bun="export zsh_pkg_update_nag_brew=off zsh_pkg_update_nag_npm=off zsh_pkg_update_nag_pnpm=off zsh_pkg_update_nag_uv=off zsh_pkg_update_nag_gem=off zsh_pkg_update_nag_cargo=off"
  ZPUN_FIXTURE_BUN=channel run run_plugin_zsh "$only_bun; _zpun_collect_outdated"
  [ "$status" -eq 0 ]
  [ "$output" = $'bun\ttypescript\t7.2.0-dev.20261205.1\t7.2.0-dev.20261217.1' ]
  ZPUN_FIXTURE_BUN=partial run run_plugin_zsh "$only_bun; _zpun_collect_outdated"
  [ "$status" -eq 1 ]   # incomplete
  [ "$output" = $'bun\tsemver\t7.5.0\t7.6.0' ]
}

@test "collect drops npm and pnpm downgrades but keeps their upgrades" {
  # Min-age is off, so each provider has to load the comparison itself.
  local others="zsh_pkg_update_nag_brew=off zsh_pkg_update_nag_bun=off zsh_pkg_update_nag_uv=off zsh_pkg_update_nag_gem=off zsh_pkg_update_nag_cargo=off"
  ZPUN_FIXTURE_NPM=older run run_plugin_zsh "export $others zsh_pkg_update_nag_pnpm=off; _zpun_collect_outdated"
  [ "$status" -eq 0 ]
  [ "$output" = $'npm\trc-tool\t2.0.0-rc.1\t2.0.0\nnpm\tis-number\t6.0.0\t7.0.0' ]
  ZPUN_FIXTURE_PNPM=older run run_plugin_zsh "export $others zsh_pkg_update_nag_npm=off; _zpun_collect_outdated"
  [ "$status" -eq 0 ]
  [ "$output" = $'pnpm\trc-tool\t2.0.0-rc.1\t2.0.0\npnpm\tis-number\t6.0.0\t7.0.0' ]
}

@test "a repeat scan from the version cache matches the first" {
  # typescript 5.5.0 is too new, so 5.4.5 is offered in its place.
  only_npm="export zsh_pkg_update_nag_brew=off zsh_pkg_update_nag_pnpm=off zsh_pkg_update_nag_bun=off zsh_pkg_update_nag_uv=off zsh_pkg_update_nag_gem=off zsh_pkg_update_nag_cargo=off"
  scan="$only_npm; zsh_pkg_update_nag_min_age=7; _zpun_collect_outdated"
  run run_plugin_zsh "$scan"
  [ "$status" -eq 0 ]
  [ "$output" = $'npm\ttypescript\t5.4.0\t5.4.5' ]
  ZPUN_FIXTURE_NPM_VERSIONS=fail run run_plugin_zsh "$scan"
  [ "$status" -eq 0 ]
  [ "$output" = $'npm\ttypescript\t5.4.0\t5.4.5' ]
}

@test "min-age threshold drops fresh updates from the aggregated output" {
  # ZPUN_FIXTURE_NPM_AGE=fresh + ZPUN_FIXTURE_CURL=fresh make every age-lookup
  # return "now"; with global threshold = ~3 years (in days), every row should
  # be filtered out. Brew gets the threshold too but its lookup will fail-open
  # (no stubbed git repo), so we expect brew rows to still appear.
  ZPUN_FIXTURE_NPM_AGE=fresh ZPUN_FIXTURE_CURL=fresh \
    run run_plugin_zsh "
      export zsh_pkg_update_nag_gem=all
      zsh_pkg_update_nag_min_age_npm=999
      zsh_pkg_update_nag_min_age_uv=999
      zsh_pkg_update_nag_min_age_gem=999
      _zpun_collect_outdated
    "
  [ "$status" -eq 0 ]
  # Anchor on line-start: `npm\t` is also a substring of `pnpm\t`, so an
  # unanchored pattern would always match and never actually verify filtering.
  local re=$'(^|\n)npm\t'
  [[ ! "$output" =~ $re ]] || return 1
  re=$'(^|\n)uv\t'
  [[ ! "$output" =~ $re ]] || return 1
  re=$'(^|\n)gem\t'
  [[ ! "$output" =~ $re ]] || return 1
  [[ "$output" == *$'brew\tgh\t'* ]] || return 1   # brew is unfiltered (no min_age_brew set)
}

@test "min-age per-manager override of 0 disables filtering for that manager only" {
  ZPUN_FIXTURE_NPM_AGE=fresh \
    run run_plugin_zsh "
      zsh_pkg_update_nag_min_age=999
      zsh_pkg_update_nag_min_age_npm=0
      _zpun_collect_outdated
    "
  [ "$status" -eq 0 ]
  # npm rows survive because the per-manager override forces gating off.
  [[ "$output" == *$'npm\tpnpm'* ]] || return 1
}

@test "upgrade_all bails out on Ctrl-C without running any upgrades" {
  run run_plugin_zsh "
    NO_COLOR=1
    _ZPUN_INTERRUPTED=1
    lines=( \$'brew\tgh\t2.60.0\t2.62.0' \$'npm\tpnpm\t9.0.0\t9.5.1' )
    _zpun_ui_upgrade_all \"\${lines[@]}\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stopped (Ctrl-C)."* ]] || return 1
  [[ "$output" != *"fixture upgraded"* ]] || return 1
  [[ "$output" != *"fixture installed"* ]] || return 1
  [[ "$output" != *"Done."* ]] || return 1
}

@test "upgrade_individually bails out on Ctrl-C without prompting" {
  run run_plugin_zsh "
    NO_COLOR=1
    _ZPUN_INTERRUPTED=1
    lines=( \$'brew\tgh\t2.60.0\t2.62.0' \$'npm\tpnpm\t9.0.0\t9.5.1' )
    _zpun_ui_upgrade_individually \"\${lines[@]}\" <<< 'yy'
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stopped (Ctrl-C)."* ]] || return 1
  [[ "$output" != *"fixture upgraded"* ]] || return 1
  [[ "$output" != *"fixture installed"* ]] || return 1
  [[ "$output" != *"update brew gh"* ]] || return 1
}

@test "external upgrades preserve literal package and version arguments" {
  _stub gem <<'EOF_GEM'
#!/bin/sh
printf '<%s>\n' "$@"
EOF_GEM
  local pkg="-two words 'quoted'" version='1 "beta" $(echo evaluated)'
  PATH="$TMP_DIR/bin:$PATH" run run_plugin_zsh \
    "_zpun_run_upgrade gem $(printf '%q %q' "$pkg" "$version")"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'<install>\n'"<$pkg>"$'\n<-v>\n'"<$version>" ]] || return 1
}

@test "a manager function takes precedence over PATH and retains shell state" {
  run run_plugin_zsh '
    secret="shell only"
    brew() { print -r -- "FUNCTION:$secret:$1:$2"; return 7 }
    _zpun_run_upgrade brew gh
  '
  [ "$status" -eq 7 ]
  [[ "$output" == *"FUNCTION:shell only:upgrade:gh"* ]] || return 1
}

@test "_zpun_run_upgrade builds correct pinned command per manager" {
  run run_plugin_zsh "
    _zpun_run_upgrade brew pnpm
    _zpun_run_upgrade npm typescript 5.4.5
    _zpun_run_upgrade pnpm rollup 4.30.5
    _zpun_run_upgrade bun is-number 7.0.0
    _zpun_run_upgrade uv ruff 0.6.3
    _zpun_run_upgrade gem rails 7.1.5
    _zpun_run_upgrade cargo ripgrep 14.1.0
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"brew upgrade pnpm"* ]] || return 1
  [[ "$output" == *"npm install -g typescript@5.4.5"* ]] || return 1
  [[ "$output" == *"pnpm add -g rollup@4.30.5"* ]] || return 1
  [[ "$output" == *"bun add -g is-number@7.0.0"* ]] || return 1
  [[ "$output" == *"uv tool install --force ruff==0.6.3"* ]] || return 1
  [[ "$output" == *"gem install rails -v 7.1.5"* ]] || return 1
  # cargo upgrades via cargo-update; with no min-age set it tracks latest and
  # adds no --cooldown. The version arg is ignored (cooldown is cargo's pin).
  [[ "$output" == *"cargo install-update ripgrep"* ]] || return 1
  [[ "$output" != *"--cooldown"* ]] || return 1
}

# ---------------------------------------------------------------------------
# Before installing an exact version, check the scan's row still holds
# ---------------------------------------------------------------------------

# _recheck <npm ls line> — upgrade foo 1.0.0 → 1.1.0, then bar, with an npm
# that lists the given line and bar 1.0.0.
_recheck() {
  _stub npm <<EOF_NPM
#!/bin/bash
case "\$1" in
  ls) printf '%s\n' "$1" "/p/bar:bar@1.0.0" ;;
  install) echo "RAN:\$3" ;;
esac
EOF_NPM
  PATH="$TMP_DIR/bin:$PATH" run_plugin_zsh "
    NO_COLOR=1
    _zpun_ui_upgrade_all \$'npm\tfoo\t1.0.0\t1.1.0' \$'npm\tbar\t1.0.0\t1.1.0'
  "
}

@test "re-check: an unchanged package is upgraded" {
  run _recheck "/p/foo:foo@1.0.0"
  [ "$status" -eq 0 ]
  [[ "$output" == *"RAN:foo@1.1.0"*"RAN:bar@1.1.0"*"Done."* ]] || return 1
}

@test "re-check: a package that changed is skipped, and the rest go on" {
  run _recheck "/p/foo:foo@1.2.0"
  [ "$status" -eq 0 ]
  [[ "$output" == *"foo is now 1.2.0, skipped"*"RAN:bar@1.1.0"*"Done."* ]] || return 1
  [[ "$output" != *"RAN:foo"* ]] || return 1
  [[ "$output" != *"upgrade failed"* ]] || return 1
}

@test "re-check: a package that was removed is not reinstalled" {
  run _recheck "/p/other:other@1.0.0"
  [ "$status" -eq 0 ]
  [[ "$output" == *"foo is no longer installed, skipped"*"RAN:bar@1.1.0"* ]] || return 1
  [[ "$output" != *"RAN:foo"* ]] || return 1
}

@test "re-check: an unreadable list skips the package and says so" {
  printf '#!/bin/bash\n[ "$1" = install ] && echo "RAN:$3"\nexit 1\n' | _stub npm
  PATH="$TMP_DIR/bin:$PATH" run run_plugin_zsh "
    NO_COLOR=1
    _zpun_run_upgrade npm foo 1.1.0 1.0.0
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not read the installed version of foo, skipped"* ]] || return 1
  [[ "$output" != *"RAN:"* ]] || return 1
}

@test "re-check: pnpm, bun and uv are checked too" {
  local m
  printf '#!/bin/bash\n[ "$1" = ls ] && echo '"'"'[{"dependencies":{"foo":{"version":"1.2.0"}}}]'"'"' || echo "RAN:$*"\n' | _stub pnpm
  printf '#!/bin/bash\n[ "$1" = pm ] && echo "└── foo@1.2.0" || echo "RAN:$*"\n' | _stub bun
  printf '#!/bin/bash\n[ "$2" = list ] && echo "foo v1.2.0" || echo "RAN:$*"\n' | _stub uv
  for m in pnpm bun uv; do
    PATH="$TMP_DIR/bin:$PATH" run run_plugin_zsh "NO_COLOR=1; _zpun_run_upgrade $m foo 1.1.0 1.0.0"
    [ "$status" -eq 0 ] || return 1
    [[ "$output" == *"foo is now 1.2.0, skipped"* ]] || return 1
    [[ "$output" != *"RAN:"* ]] || return 1
  done
}

# None of these can be downgraded by us: brew and cargo take no version, and
# gem keeps the newer version beside the older one.
@test "re-check: brew, cargo and gem run only their upgrade command" {
  local m
  for m in brew cargo gem; do
    printf '#!/bin/bash\necho "RAN:$*"\n' | _stub "$m"
    PATH="$TMP_DIR/bin:$PATH" run run_plugin_zsh "NO_COLOR=1; _zpun_run_upgrade $m foo 1.1.0 1.0.0"
    [ "$status" -eq 0 ] || return 1
    [ "$(grep -c '^RAN:' <<< "$output")" -eq 1 ] || return 1
  done
}

@test "_zpun_run_upgrade brew leaves Homebrew's own confirmation alone by default" {
  # Brew asks only when the plan exceeds the named package, so those prompts
  # carry information the nag summary can't — the default must not skip them.
  run run_plugin_zsh "_zpun_run_upgrade brew gh"
  [ "$status" -eq 0 ]
  [[ "$output" != *"--yes"* ]] || return 1
  [[ "$output" == *"brew fixture upgraded: gh"* ]] || return 1
}

@test "_zpun_run_upgrade brew passes --yes when brew_ask is off" {
  run run_plugin_zsh "zsh_pkg_update_nag_brew_ask=off; _zpun_run_upgrade brew gh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"brew upgrade --yes gh"* ]] || return 1
  # The flag must not displace the package name.
  [[ "$output" == *"brew fixture upgraded: gh"* ]] || return 1
}

@test "_zpun_run_upgrade cargo forwards --cooldown when min-age is set" {
  # Closes the upgrade-time gap: a configured cargo min-age must reach the
  # actual upgrade, so accepting it cannot install a version newer than the
  # cooldown the scan applied.
  run run_plugin_zsh "zsh_pkg_update_nag_min_age_cargo=7; _zpun_run_upgrade cargo ripgrep 14.1.0"
  [ "$status" -eq 0 ]
  [[ "$output" == *"cargo install-update ripgrep --cooldown 7d"* ]] || return 1
}

@test "_zpun_run_upgrade bun installs a prerelease exactly, then saves its range" {
  # Exact first: `bun add pkg@^2.0.0-rc.1` alone can install a newer stable
  # release than the one that was approved. The range second: bun stops listing
  # a global pinned to an exact prerelease.
  run run_plugin_zsh "_zpun_run_upgrade bun typescript 7.2.0-dev.2"
  [ "$status" -eq 0 ]
  installs="$(printf '%s\n' "$output" | grep '^bun fixture installed')"
  [ "$installs" = "bun fixture installed: add -g typescript@7.2.0-dev.2
bun fixture installed: add -g typescript@^7.2.0-dev.2" ]
}

@test "_zpun_run_upgrade bun installs a stable version in one step" {
  run run_plugin_zsh "_zpun_run_upgrade bun is-number 7.0.0; _zpun_run_upgrade bun x 1.0.0+a-b"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^bun fixture installed')" -eq 2 ]
  [ "$(printf '%s\n' "$output" | grep -c '@^')" -eq 0 ]
}

@test "_zpun_run_upgrade bun stops when the prerelease install fails" {
  ZPUN_FIXTURE_BUN_ADD=fail-exact run run_plugin_zsh "_zpun_run_upgrade bun typescript 7.2.0-dev.2"
  [ "$status" -ne 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '@^')" -eq 0 ]
}

@test "_zpun_run_upgrade bun reports an installed prerelease whose range wasn't saved" {
  ZPUN_FIXTURE_BUN_ADD=fail-range run run_plugin_zsh "_zpun_run_upgrade bun typescript 7.2.0-dev.2"
  [ "$status" -eq 0 ]
  [[ "$output" == *"installed typescript 7.2.0-dev.2"*"later prereleases may not be listed"* ]] || return 1
}

@test "_zpun_run_upgrade bun handles prereleases without the lazy helpers loaded" {
  # As in a real shell with min-age off: only the plugin file is sourced.
  run env -i HOME="$HOME" PATH="$PATH" TERM=xterm-256color ZDOTDIR="$TMP_DIR" \
    XDG_STATE_HOME="$XDG_STATE_HOME" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" \
    ZSH_PKG_UPDATE_NAG_NO_AUTORUN=1 \
    zsh -c "source '$ZPUN_PLUGIN_ROOT/zsh-pkg-update-nag.plugin.zsh'
      (( ! \$+functions[_zpun_version_channel] )) || exit 9
      _zpun_run_upgrade bun typescript 7.2.0-dev.2"
  [ "$status" -eq 0 ]
  [[ "$output" == *"installed: add -g typescript@^7.2.0-dev.2"* ]] || return 1
}

@test "_zpun_run_upgrade without a version falls back to latest-tracking" {
  run run_plugin_zsh "_zpun_run_upgrade npm typescript; _zpun_run_upgrade gem rails"
  [ "$status" -eq 0 ]
  [[ "$output" == *"npm install -g typescript@latest"* ]] || return 1
  [[ "$output" == *"gem update rails"* ]] || return 1
}

@test "collect resolve-mode rewrites npm row to held-back target" {
  # npm --json fixture: typescript 5.5.0 is "now" (too new), 5.4.5 is 2020
  # (old enough), current is 5.4.0. With a large npm threshold the row should
  # be rewritten to the held-back 5.4.5 rather than hidden.
  run run_plugin_zsh "
    zsh_pkg_update_nag_min_age_npm=999
    _zpun_collect_outdated
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *$'npm\ttypescript\t5.4.0\t5.4.5'* ]] || return 1
  # pnpm 9.5.1 is the only version above current 9.0.0 and it's too new → hidden.
  local re=$'(^|\n)npm\tpnpm\t'
  [[ ! "$output" =~ $re ]] || return 1
}

@test "collect gate-mode (brew) is unaffected by npm resolve threshold" {
  run run_plugin_zsh "
    zsh_pkg_update_nag_min_age_npm=999
    _zpun_collect_outdated
  "
  [ "$status" -eq 0 ]
  # brew has no min_age set → its rows pass through unchanged (gate mode).
  [[ "$output" == *$'brew\tgh\t2.60.0\t2.62.0'* ]] || return 1
}
