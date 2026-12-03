#!/bin/sh

# Unit tests for lib/common.sh. Sourced by tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# shellcheck source=SCRIPTDIR/../../lib/common.sh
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

# An empty argument must not read stdin: feed stdin with content that would
# show up in the result if it did.
test_to_lower_empty_argument_ignores_stdin() {
  assert_eq "" "$(printf 'FROM STDIN\n' | to_lower "")"
  # Not through a pipe: printf could be killed by SIGPIPE and, under pipefail,
  # hide is_true succeeding.
  if is_true "" <<EOF
TRUE
EOF
  then fail "is_true \"\" should not read stdin"; fi
}

test_random_string_default_length() {
  assert_eq 7 "$(random_string | wc -c | tr -d ' ')"
}

test_random_string_empty() {
  assert_eq "" "$(random_string 0)"
}

# GitHub Actions starts steps with SIGPIPE ignored, where the BSD tr, e.g. on
# macOS, would never stop reading /dev/urandom.
test_random_string_with_sigpipe_ignored() {
  # shellcheck disable=SC2016 # Expanded by the shell started
  s=$(with_timeout 10 sh -c 'trap "" PIPE; . "$1"; random_string 12' sh "$REPO_ROOTDIR/lib/common.sh")
  assert_eq 12 "${#s}"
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

# Force the kill -0 fallback (busybox ps), by shadowing ps with a function that
# rejects -p, as busybox does.
test_running_without_ps_p() {
  # shellcheck disable=SC2329 # Called indirectly, through running()
  ps() {
    for _a; do [ "$_a" = "-p" ] && return 1; done
    command ps "$@"
  }
  sleep 2 &
  alive=$!
  sh -c 'exit 0' &
  dead=$!
  wait "$dead"
  assert_eq "$alive" "$(running "$alive" "$dead")"
  assert_eq "" "$(running "$dead")"
  assert_eq "" "$(running)"
  kill "$alive"
}

# With ps -p, processes are seen whatever their owner (kill -0 would fail with
# EPERM on processes of other users). PID 1 always exists.
test_running_sees_other_users_processes() {
  if ! ps -o pid= -p "$$" >/dev/null 2>&1; then
    return 0; # ps -p not supported here (busybox), covered by the fallback test
  fi
  assert_eq 1 "$(running 1)"
  assert_eq "" "$(running)"
}

test_with_timeout() {
  assert_succeeds with_timeout 5 true
  if with_timeout 5 sh -c 'exit 3'; then fail "status should be propagated"; fi
  start=$(date +%s)
  # A command with a child process: both must be killed.
  # shellcheck disable=SC2016 # $! and $1 are for the inner shell
  if with_timeout 1 sh -c 'sleep 30 & echo "$!" > "$1"; wait' sh "$TEST_TMP/child" 2>"$TEST_TMP/err"; then
    fail "timed out command should fail"
  fi
  [ $(( $(date +%s) - start )) -lt 10 ] || fail "with_timeout did not kill in time"
  assert_contains "$TEST_TMP/err" "TIMEOUT after 1s"
  assert_file "$TEST_TMP/child" "child PID file"
  assert_eq "" "$(running "$(cat "$TEST_TMP/child")")" "child should be killed too"
}

# The top command dies on TERM, but its child ignores TERM: the watchdog must
# still get to escalate to KILL, i.e. not be cancelled when the top command ends.
test_with_timeout_escalates_to_kill() {
  # shellcheck disable=SC2016 # $! and $1 are for the inner shell
  if with_timeout 1 sh -c '(trap "" TERM; exec sleep 30) & echo "$!" > "$1"; wait' sh "$TEST_TMP/stubborn" 2>/dev/null; then
    fail "timed out command should fail"
  fi
  assert_file "$TEST_TMP/stubborn" "stubborn child PID file"
  stubborn=$(cat "$TEST_TMP/stubborn")
  # Leave some time for the orphan to be reaped (zombies are still listed)
  for _ in 1 2 3; do
    [ -z "$(running "$stubborn")" ] && break
    sleep 1
  done
  assert_eq "" "$(running "$stubborn")" "TERM-ignoring child should be killed with KILL"
}

test_error_exits() {
  assert_fails error "boom"
  assert_contains "$TEST_TMP/out" "[ERR]"
}

# Count the processes which command line is exactly the one passed as an
# argument.
count_processes() {
  _procs=$(ps -A -o args)
  printf %s\\n "$_procs" | grep -cxF -- "$1" || true
}

test_kill_background_kills_child_and_descendants() {
  sh -c 'sleep 61; :' &
  child=$!
  ticks=50
  until [ "$(count_processes 'sleep 61')" = 1 ]; do
    ticks=$((ticks-1)); [ "$ticks" -gt 0 ] || fail "child did not start"; sleep 0.1
  done
  kill_background "$child"
  wait "$child" 2>/dev/null || true
  sleep 0.2
  assert_eq 0 "$(count_processes 'sleep 61')" "descendants killed too"
}

# A PID that is not a child of the shell anymore might have been reused: it
# must not be signalled. Here, a process started by another one.
test_kill_background_spares_other_processes() {
  sh -c 'sleep 62 & echo $!' > "$TEST_TMP/pid"
  other=$(cat "$TEST_TMP/pid")
  kill_background "$other"
  sleep 0.2
  kill -0 "$other" 2>/dev/null || fail "process that is not a child was killed"
  kill "$other"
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
