#!/bin/sh

# Unit tests for lib/env.sh. Sourced by tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# shellcheck disable=SC1090 # modules are checked on their own
for module in common env; do
  . "$REPO_ROOTDIR/lib/$module.sh"
done

test_get_env_reads_single_variable() {
  printf 'A=one\nB="two words"\n' > "$TEST_TMP/vars.env"
  assert_eq "one" "$(get_env "$TEST_TMP/vars.env" A)"
  assert_eq "two words" "$(get_env "$TEST_TMP/vars.env" B)"
  assert_eq "" "$(get_env "$TEST_TMP/missing.env" A)"
  get_env "$TEST_TMP/vars.env" A >/dev/null
  assert_eq "" "${B:-}" "get_env should not leak variables"
}

test_get_env_rejects_invalid_names() {
  printf 'A=one\n' > "$TEST_TMP/vars.env"
  for name in "" "1A" "A;touch $TEST_TMP/pwned" 'A"; touch pwned; "' "A-B" "A B"; do
    if get_env "$TEST_TMP/vars.env" "$name" > "$TEST_TMP/value"; then
      fail "get_env should reject variable name '$name'"
    fi
    assert_eq "" "$(cat "$TEST_TMP/value")"
  done
  assert_no_file "$TEST_TMP/pwned" "get_env must not execute code"
  assert_no_file "$TEST_TMP/pwned\""
}

test_env_load_parses_values() {
  printf '%s\n' \
    '# A comment' \
    '' \
    '  RUNNER_PLAIN=plain  # trailing comment' \
    'export RUNNER_EXPORTED=yes' \
    'RUNNER_DOUBLE="with # hash"' \
    "RUNNER_SINGLE='single quoted'" \
    'RUNNER_EMPTY= # only a comment' \
    'RUNNER_HASH=a#b' \
    'RUNNER_EQUALS=a=b' \
    > "$TEST_TMP/test.env"
  printf 'RUNNER_CRLF=dos\r\n' >> "$TEST_TMP/test.env"
  env_load "$TEST_TMP/test.env" "" "" RUNNER_
  assert_eq "plain" "$RUNNER_PLAIN"
  assert_eq "yes" "$RUNNER_EXPORTED"
  assert_eq "with # hash" "$RUNNER_DOUBLE"
  assert_eq "single quoted" "$RUNNER_SINGLE"
  assert_eq "" "$RUNNER_EMPTY"
  assert_eq "a#b" "$RUNNER_HASH"
  assert_eq "a=b" "$RUNNER_EQUALS"
  assert_eq "dos" "$RUNNER_CRLF"
}

test_env_load_reads_last_line_without_newline() {
  printf 'RUNNER_LAST=last' > "$TEST_TMP/test.env"
  env_load "$TEST_TMP/test.env" "" "" RUNNER_
  assert_eq "last" "$RUNNER_LAST"
}

test_env_load_exports() {
  printf 'ORCHESTRATOR_X=orch\nRUNNER_X=runner\n' > "$TEST_TMP/test.env"
  env_load "$TEST_TMP/test.env" "" "" ORCHESTRATOR_ RUNNER_
  # shellcheck disable=SC2016 # Expanded by the child shell
  assert_eq "orch runner" "$(sh -c 'printf "%s %s" "$ORCHESTRATOR_X" "$RUNNER_X"')"
}

test_env_load_never_evaluates() {
  # shellcheck disable=SC2016 # Literal content of the env file
  printf 'RUNNER_CMD=$(touch %s/pwned)\nRUNNER_VAR="$HOME"\n' "$TEST_TMP" > "$TEST_TMP/test.env"
  env_load "$TEST_TMP/test.env" "" "" RUNNER_
  assert_no_file "$TEST_TMP/pwned"
  assert_eq "\$(touch $TEST_TMP/pwned)" "$RUNNER_CMD"
  # shellcheck disable=SC2016 # Literal value expected
  assert_eq '$HOME' "$RUNNER_VAR"
}

test_env_load_ignores_unknown_and_invalid() {
  printf '%s\n' \
    'OTHER_VAR=x' \
    'PATH=/nowhere' \
    'RUNNER-BAD=x' \
    'not a key value line' \
    'RUNNER_OK=ok' \
    > "$TEST_TMP/test.env"
  env_load "$TEST_TMP/test.env" "" "" ORCHESTRATOR_ RUNNER_ 2> "$TEST_TMP/err"
  # shellcheck disable=SC2153 # set by env_load
  assert_eq "ok" "$RUNNER_OK"
  assert_eq "" "${OTHER_VAR:-}"
  assert_ne "/nowhere" "$PATH"
  assert_contains "$TEST_TMP/err" "OTHER_VAR does not start with any of: ORCHESTRATOR_ RUNNER_"
  assert_contains "$TEST_TMP/err" "Invalid variable name RUNNER-BAD"
  assert_contains "$TEST_TMP/err" ":4: Not a KEY=VALUE line"
}

test_env_load_skips_names() {
  RUNNER_KEPT=from-env
  printf 'RUNNER_KEPT=file\nRUNNER_LOADED=file\n' > "$TEST_TMP/test.env"
  env_load "$TEST_TMP/test.env" "RUNNER_OTHER RUNNER_KEPT" "" RUNNER_
  assert_eq "from-env" "$RUNNER_KEPT"
  assert_eq "file" "$RUNNER_LOADED"
}

test_env_check_private_file_is_quiet() {
  printf 'RUNNER_PAT=ghp_x\n' > "$TEST_TMP/test.env"
  chmod 600 "$TEST_TMP/test.env"
  env_check "$TEST_TMP/test.env" RUNNER_PAT 2> "$TEST_TMP/err"
  assert_eq "" "$(cat "$TEST_TMP/err")"
}

test_env_check_readable_without_secret_is_quiet() {
  printf 'RUNNER_IMAGE=example.com/image:1\n' > "$TEST_TMP/test.env"
  chmod 644 "$TEST_TMP/test.env"
  env_check "$TEST_TMP/test.env" RUNNER_PAT 2> "$TEST_TMP/err"
  assert_eq "" "$(cat "$TEST_TMP/err")"
}

test_env_check_warns_on_readable_secret() {
  printf '  export RUNNER_PAT = ghp_x\n' > "$TEST_TMP/test.env"
  chmod 640 "$TEST_TMP/test.env"
  env_check "$TEST_TMP/test.env" RUNNER_TOKEN RUNNER_PAT 2> "$TEST_TMP/err"
  assert_contains "$TEST_TMP/err" "sets RUNNER_PAT and can be read by other users"
  assert_not_contains "$TEST_TMP/err" "RUNNER_TOKEN"
  chmod 604 "$TEST_TMP/test.env"
  env_check "$TEST_TMP/test.env" RUNNER_PAT 2> "$TEST_TMP/err"
  assert_contains "$TEST_TMP/err" "sets RUNNER_PAT and can be read by other users"
}

test_env_check_warns_on_writable() {
  printf 'RUNNER_IMAGE=example.com/image:1\n' > "$TEST_TMP/test.env"
  chmod 620 "$TEST_TMP/test.env"
  env_check "$TEST_TMP/test.env" 2> "$TEST_TMP/err"
  assert_contains "$TEST_TMP/err" "can be changed by other users"
  chmod 602 "$TEST_TMP/test.env"
  env_check "$TEST_TMP/test.env" 2> "$TEST_TMP/err"
  assert_contains "$TEST_TMP/err" "can be changed by other users"
}

test_env_check_secret_private_is_quiet() {
  printf 'ghp_x\n' > "$TEST_TMP/pat"
  chmod 600 "$TEST_TMP/pat"
  env_check_secret "$TEST_TMP/pat" RUNNER_PAT 2> "$TEST_TMP/err"
  assert_eq "" "$(cat "$TEST_TMP/err")"
}

test_env_check_secret_warns_on_others() {
  printf 'ghp_x\n' > "$TEST_TMP/pat"
  for mode in 640 604 620 602; do
    chmod "$mode" "$TEST_TMP/pat"
    env_check_secret "$TEST_TMP/pat" RUNNER_PAT 2> "$TEST_TMP/err"
    assert_contains "$TEST_TMP/err" "holds RUNNER_PAT and can be read or changed by other users"
  done
}

test_env_from_files_warns_on_readable_secret() {
  printf 'ghp_x\n' > "$TEST_TMP/pat"
  chmod 644 "$TEST_TMP/pat"
  RUNNER_PAT_FILE=$TEST_TMP/pat
  env_from_files RUNNER_PAT RUNNER_ 2> "$TEST_TMP/err"
  assert_eq "ghp_x" "$RUNNER_PAT"
  assert_contains "$TEST_TMP/err" "holds RUNNER_PAT and can be read or changed by other users"
}

test_env_from_files_quiet_on_readable_public() {
  printf 'example.com/image:1\n' > "$TEST_TMP/image"
  chmod 644 "$TEST_TMP/image"
  RUNNER_IMAGE_FILE=$TEST_TMP/image
  env_from_files RUNNER_PAT RUNNER_ 2> "$TEST_TMP/err"
  assert_eq "" "$(cat "$TEST_TMP/err")"
}

test_env_load_warns_on_readable_secret_file() {
  printf 'ghp_x\n' > "$TEST_TMP/pat"
  chmod 644 "$TEST_TMP/pat"
  printf 'RUNNER_PAT_FILE=pat\n' > "$TEST_TMP/test.env"
  env_load "$TEST_TMP/test.env" "" RUNNER_PAT RUNNER_ 2> "$TEST_TMP/err"
  assert_contains "$TEST_TMP/err" "holds RUNNER_PAT and can be read or changed by other users"
}

test_env_load_warns_on_bad_quotes() {
  printf '%s\n' \
    'RUNNER_OPEN="no end' \
    "RUNNER_SOPEN='no end" \
    'RUNNER_JUNK="kept" junk' \
    "RUNNER_COMMENTED='kept' # comment" \
    'RUNNER_HASHED="kept"# comment' \
    > "$TEST_TMP/test.env"
  env_load "$TEST_TMP/test.env" "" "" RUNNER_ 2> "$TEST_TMP/err"
  assert_eq "" "${RUNNER_OPEN:-}"
  assert_eq "" "${RUNNER_SOPEN:-}"
  assert_contains "$TEST_TMP/err" ":1: Unterminated quote in the value of RUNNER_OPEN"
  assert_contains "$TEST_TMP/err" ":2: Unterminated quote in the value of RUNNER_SOPEN"
  assert_eq "kept" "$RUNNER_JUNK"
  assert_contains "$TEST_TMP/err" ":3: Text after the closing quote of RUNNER_JUNK"
  assert_eq "kept" "$RUNNER_COMMENTED"
  assert_eq "kept" "$RUNNER_HASHED"
  assert_not_contains "$TEST_TMP/err" ":4:"
  assert_not_contains "$TEST_TMP/err" ":5:"
}

test_unexport_keeps_value_but_not_export() {
  RUNNER_X='  spaced value  '
  export RUNNER_X
  unexport RUNNER_X
  assert_eq '  spaced value  ' "$RUNNER_X"
  # shellcheck disable=SC2016 # Expanded by the child shell
  assert_eq "unset" "$(sh -c 'printf %s "${RUNNER_X-unset}"')"
}

test_unexport_keeps_multiline_values() {
  RUNNER_X=$(printf 'first\nsecond')
  export RUNNER_X
  unexport RUNNER_X
  assert_eq "$(printf 'first\nsecond')" "$RUNNER_X"
  # shellcheck disable=SC2016 # Expanded by the child shell
  assert_eq "unset" "$(sh -c 'printf %s "${RUNNER_X-unset}"')"
}

test_unexport_leaves_others_alone() {
  RUNNER_LOCAL=local
  unset RUNNER_UNSET
  unexport RUNNER_LOCAL RUNNER_UNSET
  assert_eq "local" "$RUNNER_LOCAL"
  assert_eq "unset" "${RUNNER_UNSET-unset}"
}

test_exec_exported_exports_to_command_only() {
  RUNNER_X=secret
  unset RUNNER_UNSET
  # shellcheck disable=SC2016 # Expanded by the child shell
  exec_exported RUNNER_X RUNNER_UNSET -- \
    sh -c 'printf "%s %s %s\n" "$$" "$RUNNER_X" "${RUNNER_UNSET-unset}"' > "$TEST_TMP/out" &
  pid=$!
  wait "$pid"
  assert_eq "$pid secret unset" "$(cat "$TEST_TMP/out")"
  # shellcheck disable=SC2016 # Expanded by the child shell
  assert_eq "unset" "$(sh -c 'printf %s "${RUNNER_X-unset}"')"
}

test_env_load_keeps_private_names_unexported() {
  printf 'RUNNER_PAT=ghp_x\nRUNNER_PUBLIC=public\n' > "$TEST_TMP/test.env"
  env_load "$TEST_TMP/test.env" "" "RUNNER_TOKEN RUNNER_PAT" RUNNER_
  assert_eq "ghp_x" "$RUNNER_PAT"
  # shellcheck disable=SC2016 # Expanded by the child shell
  assert_eq "unset public" "$(sh -c 'printf "%s %s" "${RUNNER_PAT-unset}" "$RUNNER_PUBLIC"')"
}

test_env_load_reads_file_variables() {
  mkdir -p "$TEST_TMP/conf/secrets"
  printf 'ghp_fromfile\n\n' > "$TEST_TMP/conf/secrets/pat"
  printf 'example.com/image:1' > "$TEST_TMP/image"
  printf 'line 1\nline 2\n' > "$TEST_TMP/lines"
  printf '%s\n' \
    'RUNNER_PAT_FILE=secrets/pat' \
    "RUNNER_IMAGE_FILE=\"$TEST_TMP/image\"" \
    "RUNNER_LINES_FILE=$TEST_TMP/lines" \
    > "$TEST_TMP/conf/test.env"
  env_load "$TEST_TMP/conf/test.env" "" "RUNNER_PAT" RUNNER_
  assert_eq "ghp_fromfile" "$RUNNER_PAT" "relative to the env file, trailing newlines removed"
  assert_eq "example.com/image:1" "$RUNNER_IMAGE"
  assert_eq "line 1
line 2" "$RUNNER_LINES"
  assert_eq "unset unset" "${RUNNER_PAT_FILE-unset} ${RUNNER_IMAGE_FILE-unset}" "_FILE variables are not set"
  # shellcheck disable=SC2016 # Expanded by the child shell
  assert_eq "unset example.com/image:1" "$(sh -c 'printf "%s %s" "${RUNNER_PAT-unset}" "$RUNNER_IMAGE"')"
}

test_env_load_file_variables_follow_rules_of_their_name() {
  printf 'file\n' > "$TEST_TMP/value"
  printf '%s\n' \
    "RUNNER_KEPT_FILE=$TEST_TMP/value" \
    "OTHER_FILE=$TEST_TMP/value" \
    "RUNNER_MISSING_FILE=$TEST_TMP/missing" \
    "RUNNER_DIR_FILE=$TEST_TMP" \
    > "$TEST_TMP/test.env"
  RUNNER_KEPT=from-env
  env_load "$TEST_TMP/test.env" "RUNNER_KEPT" "" RUNNER_ 2> "$TEST_TMP/err"
  assert_eq "from-env" "$RUNNER_KEPT"
  assert_eq "unset" "${OTHER-unset}"
  assert_contains "$TEST_TMP/err" "OTHER does not start with any of: RUNNER_"
  assert_eq "unset" "${RUNNER_MISSING-unset}"
  assert_contains "$TEST_TMP/err" ":3: Cannot read RUNNER_MISSING_FILE from $TEST_TMP/missing"
  assert_eq "unset" "${RUNNER_DIR-unset}"
  assert_contains "$TEST_TMP/err" ":4: Cannot read RUNNER_DIR_FILE"
}

test_env_from_files_sets_and_unsets() {
  printf 'ghp_fromfile\n' > "$TEST_TMP/pat"
  printf '3\n' > "$TEST_TMP/runners"
  RUNNER_PAT_FILE=$TEST_TMP/pat
  ORCHESTRATOR_RUNNERS_FILE=$TEST_TMP/runners
  export RUNNER_PAT_FILE ORCHESTRATOR_RUNNERS_FILE
  env_from_files "RUNNER_PAT" ORCHESTRATOR_ RUNNER_
  assert_eq "ghp_fromfile" "$RUNNER_PAT"
  assert_eq "3" "$ORCHESTRATOR_RUNNERS"
  assert_eq "unset unset" "${RUNNER_PAT_FILE-unset} ${ORCHESTRATOR_RUNNERS_FILE-unset}"
  # shellcheck disable=SC2016 # Expanded by the child shell
  assert_eq "unset 3" "$(sh -c 'printf "%s %s" "${RUNNER_PAT-unset}" "$ORCHESTRATOR_RUNNERS"')"
}

test_env_from_files_keeps_set_variables() {
  printf 'fromfile\n' > "$TEST_TMP/token"
  RUNNER_TOKEN=fromenv
  RUNNER_TOKEN_FILE=$TEST_TMP/token
  RUNNER_MISSING_FILE=$TEST_TMP/missing
  OTHER_FILE=$TEST_TMP/token
  export RUNNER_TOKEN_FILE RUNNER_MISSING_FILE OTHER_FILE
  env_from_files "" RUNNER_ 2> "$TEST_TMP/err"
  assert_eq "fromenv" "$RUNNER_TOKEN"
  assert_contains "$TEST_TMP/err" "Both RUNNER_TOKEN and RUNNER_TOKEN_FILE are set, RUNNER_TOKEN_FILE ignored"
  assert_eq "unset" "${RUNNER_MISSING-unset}"
  assert_contains "$TEST_TMP/err" "Cannot read RUNNER_MISSING_FILE from $TEST_TMP/missing"
  assert_eq "$TEST_TMP/token" "$OTHER_FILE" "other prefixes are left alone"
  assert_eq "unset" "${OTHER-unset}"
}

test_env_from_files_keeps_names_within_prefixes() {
  printf 'fromfile\n' > "$TEST_TMP/value"
  RUNNER_FILE=$TEST_TMP/value
  export RUNNER_FILE
  env_from_files "" RUNNER_
  assert_eq "unset" "${RUNNER-unset}"
  assert_eq "$TEST_TMP/value" "$RUNNER_FILE"
}

test_env_assign_round_trips_multiline_values() {
  RUNNER_MULTI=$(printf "first 'line'\nsecond \$HOME \"line\"")
  RUNNER_EMPTY=
  { env_assign RUNNER_MULTI; env_assign RUNNER_EMPTY; } > "$TEST_TMP/vars.env"
  assert_eq "$RUNNER_MULTI" "$(get_env "$TEST_TMP/vars.env" RUNNER_MULTI)"
  assert_eq "" "$(get_env "$TEST_TMP/vars.env" RUNNER_EMPTY)"
  unset RUNNER_MULTI RUNNER_EMPTY
}

test_env_names_ignores_lines_of_multiline_values() {
  # shellcheck disable=SC2034 # found by env_names through set
  RUNNER_NOTES=$(printf 'first\nRUNNER_BOGUS_FILE=x\nRUNNER_NOTES=again')
  assert_eq "RUNNER_NOTES" "$(env_names RUNNER_ | tr ' ' '\n' | grep -E '^RUNNER_(NOTES|BOGUS)')"
  unset RUNNER_NOTES
}
