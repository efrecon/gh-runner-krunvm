#!/bin/sh

# Unit tests for lib/common.sh. Sourced by tests/run.sh.

# shellcheck source=lib/common.sh
. "$REPO_ROOTDIR/lib/common.sh"

test_is_true_accepts_truthy() {
  for v in 1 true TRUE yes YES y on t; do
    is_true "$v" || fail "'$v' should be true"
  done
}

test_is_true_rejects_falsy() {
  for v in 0 false no off n f "" foo; do
    if is_true "$v"; then fail "'$v' should be false"; fi
  done
}

test_to_lower_argument_and_stdin() {
  assert_eq "hello world" "$(to_lower "HeLLo WORLD")"
  assert_eq "abc" "$(printf 'ABC\n' | to_lower)"
}

test_random_string_default_length() {
  assert_eq 7 "$(random_string | wc -c | tr -d ' ')"
}

test_random_string_custom_length_and_charset() {
  s=$(random_string 32)
  assert_eq 32 "${#s}"
  assert_match "$s" '^[a-zA-Z0-9]+$'
  assert_ne "$s" "$(random_string 32)" "two random strings should differ"
}

test_check_number() {
  assert_succeeds check_number 42 "Count"
  assert_succeeds check_number -3 "Count"
  assert_fails check_number abc "Count"
  assert_contains "$TEST_TMP/out" "Count is an invalid number: abc"
}

test_check_positive_number() {
  assert_succeeds check_positive_number 1 "Runners"
  assert_fails check_positive_number 0 "Runners"
  assert_contains "$TEST_TMP/out" "Runners must be a positive number: 0"
  assert_fails check_positive_number -1 "Runners"
  assert_fails check_positive_number x "Runners"
}

test_check_command_soft_and_hard() {
  assert_succeeds check_command sh
  if check_command -s -- this-command-does-not-exist; then
    fail "soft check of missing command should return non-zero"
  fi
  assert_fails check_command this-command-does-not-exist
  assert_contains "$TEST_TMP/out" "Command not found: this-command-does-not-exist"
}

test_find_pattern_files_and_dirs() {
  mkdir -p "$TEST_TMP/d/sub"
  touch "$TEST_TMP/d/1-abc.tkn" "$TEST_TMP/d/2-def.tkn"
  assert_eq "$TEST_TMP/d/1-abc.tkn" "$(find_pattern "$TEST_TMP/d/1-*.tkn")"
  assert_eq "" "$(find_pattern "$TEST_TMP/d/3-*.tkn")"
  assert_eq "$TEST_TMP/d/sub" "$(find_pattern "$TEST_TMP/d/s*" d)"
}

test_wait_path_times_out() {
  assert_fails wait_path -f "$TEST_TMP/never.tkn" 1 1
  assert_contains "$TEST_TMP/out" "Timeout waiting for"
}

test_wait_path_succeeds_when_file_appears() {
  ( sleep 1; touch "$TEST_TMP/1-xyz.tkn" ) &
  assert_succeeds wait_path -f "$TEST_TMP/1-*.tkn" 10 1
  wait
}

test_get_env_reads_single_variable() {
  printf 'A=one\nB="two words"\n' > "$TEST_TMP/vars.env"
  assert_eq "one" "$(get_env "$TEST_TMP/vars.env" A)"
  assert_eq "two words" "$(get_env "$TEST_TMP/vars.env" B)"
  assert_eq "" "$(get_env "$TEST_TMP/missing.env" A)"
  get_env "$TEST_TMP/vars.env" A >/dev/null
  assert_eq "" "${B:-}" "get_env should not leak variables"
}

test_tac_reverses_lines() {
  assert_eq "3 2 1" "$(printf '1\n2\n3\n' | tac | tr '\n' ' ' | sed 's/ $//')"
}

test_log_format() {
  KRUNVM_RUNNER_LOG=1
  KRUNVM_RUNNER_BIN=unit
  assert_match "$(warn "hello %s" world)" '^\[unit\] \[WRN\] \[[0-9]{8}-[0-9]{6}\] hello world$'
}

test_verbosity_gates() {
  KRUNVM_RUNNER_LOG=1
  KRUNVM_RUNNER_VERBOSE=0
  assert_eq "" "$(verbose "quiet")"
  assert_eq "" "$(debug "quiet")"
  KRUNVM_RUNNER_VERBOSE=1
  assert_contains "$(verbose "loud")" "[NFO]"
  assert_eq "" "$(debug "quiet")"
  KRUNVM_RUNNER_VERBOSE=2
  assert_contains "$(debug "loud")" "[DBG]"
}

test_running_and_waitpid() {
  sleep 2 &
  alive=$!
  sh -c 'exit 0' &
  dead=$!
  wait "$dead"
  assert_eq "$alive" "$(running "$alive" "$dead")"
  assert_eq "" "$(running "$dead")"
  start=$(date +%s)
  waitpid "$alive"
  assert_eq "" "$(running "$alive")" "waitpid should return once the process is gone"
  [ $(( $(date +%s) - start )) -ge 1 ] || fail "waitpid returned before the process ended"
}

test_error_exits() {
  assert_fails error "boom"
  assert_contains "$TEST_TMP/out" "[ERR]"
}
