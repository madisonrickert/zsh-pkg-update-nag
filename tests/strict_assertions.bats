#!/usr/bin/env bats
# bash 3.2 (macOS) does not fail a test when a `[[ ]]` or `(( ))` that isn't
# its last line is false, so such an assertion checks nothing there. Every
# one needs `|| return 1`; `[ ]` is fine as it is.

# _bare_assertions <file…> — print the lines that are nothing but a
# conditional. Conditionals inside quoted zsh snippets are followed by
# `&& …` or `|| …`, so they don't match.
_bare_assertions() {
  grep -nE '^[[:space:]]*(! )?(\[\[ .* \]\]|\(\( .* \)\))[[:space:]]*(#.*)?$' "$@"
}

@test "every [[ ]] and (( )) assertion can fail its test on bash 3.2" {
  run _bare_assertions "$BATS_TEST_DIRNAME"/*.bats "$BATS_TEST_DIRNAME"/helpers.bash
  echo "$output"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "the check catches bare assertions and ignores strict ones" {
  local sample="$BATS_TEST_TMPDIR/sample"
  printf '%s\n' \
    '  [[ "$output" == *"a"* ]]' \
    '  [[ "$output" == *"b"* ]]   # why' \
    '    (( n > 1 ))' \
    '  [[ "$output" == *"c"* ]] || return 1' \
    '  [[ "$output" == *"d"* ]] || return 1   # why' > "$sample"
  run _bare_assertions "$sample"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
}
