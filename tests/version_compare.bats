#!/usr/bin/env bats

load helpers

setup()    { setup_env ; }
teardown() { teardown_env ; }

@test "version_compare: equal versions" {
  run run_plugin_zsh "_zpun_version_compare 1.2.3 1.2.3"
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
}

@test "version_compare: greater major" {
  run run_plugin_zsh "_zpun_version_compare 2.0.0 1.9.9"
  [ "$output" = "1" ]
}

@test "version_compare: lesser patch" {
  run run_plugin_zsh "_zpun_version_compare 1.0.0 1.0.1"
  [ "$output" = "-1" ]
}

@test "version_compare: numeric not lexical (1.10 > 1.9)" {
  run run_plugin_zsh "_zpun_version_compare 1.10.0 1.9.0"
  [ "$output" = "1" ]
}

@test "version_compare: differing segment counts pad with zero" {
  run run_plugin_zsh "_zpun_version_compare 1.2 1.2.0"
  [ "$output" = "0" ]
  run run_plugin_zsh "_zpun_version_compare 1.2 1.2.1"
  [ "$output" = "-1" ]
}

@test "version_compare: held-back vs latest (14.0.0 < 14.1.0)" {
  run run_plugin_zsh "_zpun_version_compare 14.0.0 14.1.0"
  [ "$output" = "-1" ]
}

# assert_compare <a> <b> <expected> — run one comparison and explain a miss.
# Returns non-zero explicitly: on bash 3.2 (macOS) a failing `[[ ]]` that isn't
# the last command does not fail the test.
assert_compare() {
  run run_plugin_zsh "_zpun_version_compare '$1' '$2'"
  [ "$output" = "$3" ] || { echo "$1 vs $2: want $3, got $output"; return 1; }
}

@test "version_compare: a prerelease ranks below its release" {
  assert_compare 2.0.0 2.0.0-rc.1 1 || return 1
  assert_compare 2.0.0-rc.1 2.0.0 -1 || return 1
}

@test "version_compare: a prerelease ranks above an older release" {
  assert_compare 2.0.0-rc.1 1.9.9 1 || return 1
  assert_compare 7.2.0-dev.20261217.1 7.1.2 1 || return 1
}

@test "version_compare: prerelease identifiers follow semver precedence" {
  assert_compare 2.0.0-rc.1 2.0.0-rc.1 0 || return 1
  # Numeric identifiers compare as numbers, not text.
  assert_compare 2.0.0-rc.10 2.0.0-rc.2 1 || return 1
  assert_compare 7.2.0-dev.20261217.1 7.2.0-dev.20261205.1 1 || return 1
  # With an equal prefix, more identifiers win.
  assert_compare 2.0.0-alpha 2.0.0-alpha.1 -1 || return 1
  # Numeric ranks below alphanumeric.
  assert_compare 2.0.0-alpha.1 2.0.0-alpha.beta -1 || return 1
  # Past 64 bits, where shell arithmetic would overflow.
  assert_compare 1.0.0-n.99999999999999999999 1.0.0-n.100000000000000000000 -1 || return 1
}

@test "version_compare: build metadata doesn't affect prerelease order" {
  assert_compare 2.0.0-rc.1+b2 2.0.0-rc.1+b1 0 || return 1
  # The hyphen here is inside build metadata, so 1.0.0+a-b is a release.
  assert_compare 1.0.0+a-b 1.0.0-rc.1 1 || return 1
}

@test "version_compare: prerelease labels order by ASCII in any locale" {
  run run_plugin_zsh "export LC_ALL=en_US.UTF-8; _zpun_version_compare 1.0.0-Beta 1.0.0-alpha"
  [ "$output" = "-1" ]
}

@test "version_compare: versions without a prerelease hyphen are unaffected" {
  assert_compare 1.0.0+cu118 1.0.0 1 || return 1      # uv local version
  assert_compare 1.0.0+a-b 1.0.0 1 || return 1
  assert_compare 1.0.post1 1.0 1 || return 1          # PEP 440 post-release
  assert_compare 7.1.0.rc1 7.1.0 1 || return 1        # gem dotted prerelease
}

@test "version_compare_reply: sets REPLY and prints nothing" {
  run run_plugin_zsh "_zpun_version_compare_reply 2.0.0 2.0.0-rc.1; print -r -- \"reply=\$REPLY\""
  [ "$output" = "reply=1" ]
}
