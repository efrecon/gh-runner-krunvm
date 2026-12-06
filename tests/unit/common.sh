#!/bin/sh

# Unit tests for lib/common.sh. Sourced by tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# shellcheck disable=SC1090 # modules are checked on their own
for module in common; do
  . "$REPO_ROOTDIR/lib/$module.sh"
done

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

test_glob_match() {
  glob_match "runner.sh" '*.sh' || fail "*.sh should match"
  glob_match "runner.sh" '*.txt' '*.sh' || fail "the second pattern should match"
  if glob_match "runner.sh" '*.txt' 'r'; then fail "no pattern should match"; fi
  if glob_match "runner.sh"; then fail "no pattern should never match"; fi
  glob_match "" '' || fail "the empty pattern should match the empty string"
  if glob_match "x" ''; then fail "the empty pattern should only match the empty string"; fi
  glob_match "a1" '[a-z][0-9]' || fail "character classes should match"
  if glob_match "1a" '[!0-9]*'; then fail "negated classes should not match"; fi
}

test_glob_match_patterns_are_not_expanded() {
  # Files in the current directory must not replace the patterns.
  : > "$TEST_TMP/a.sh"
  glob_match "b.sh" '*.sh' || fail "*.sh should match, whatever files exist"
  glob_match "*" '[*]' || fail "a bracketed star should match a star only"
  if glob_match "x" '[*]'; then fail "a bracketed star should not match other characters"; fi
}

test_grep_lenient() {
  printf 'a=1\nb=2\n' > "$TEST_TMP/kv"
  assert_eq "b=2" "$(grep_lenient '^b=' "$TEST_TMP/kv")"
  assert_eq "" "$(grep_lenient '^c=' "$TEST_TMP/kv")" "no match prints nothing"
  grep_lenient -q '^c=' "$TEST_TMP/kv" || fail "no match should succeed"
  if grep_lenient '^a=' "$TEST_TMP/missing" 2>/dev/null; then fail "a missing file should fail"; fi
}

test_toml_value() {
  conf=$TEST_TMP/conf.toml
  printf '[engine]\nevents_logfile_path = "/var/log/a.log"\n' > "$conf"
  assert_eq "/var/log/a.log" "$(toml_value "$conf" events_logfile_path)" "double quotes"
  printf '  events_logfile_path\t=  "/var/log/a b.log"  # comment\n' > "$conf"
  assert_eq "/var/log/a b.log" "$(toml_value "$conf" events_logfile_path)" "indented, tabs, comment"
  printf "events_logfile_path='/var/log/a=b.log'\n" > "$conf"
  assert_eq "/var/log/a=b.log" "$(toml_value "$conf" events_logfile_path)" "single quotes, = in the value"
  printf 'events_logfile_path = /var/log/a.log # bare\n' > "$conf"
  assert_eq "/var/log/a.log" "$(toml_value "$conf" events_logfile_path)" "bare value"
  printf 'events_logfile_path = "/first"\nevents_logfile_path = "/second"\n' > "$conf"
  assert_eq "/first" "$(toml_value "$conf" events_logfile_path)" "first key only"
  printf '# events_logfile_path = "/x"\nevents_logfile_path_max_size = "1m"\n' > "$conf"
  assert_eq "" "$(toml_value "$conf" events_logfile_path)" "comments and longer keys do not match"
}

test_toml_value_of_shipped_containers_conf() {
  assert_eq "/var/log/podmand.log" \
    "$(toml_value "$REPO_ROOTDIR/docker/base/root/etc/containers/containers.conf" events_logfile_path)"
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

test_tac_reverses_lines() {
  assert_eq "3 2 1" "$(printf '1\n2\n3\n' | tac | tr '\n' ' ' | sed 's/ $//')"
}

# shellcheck disable=SC2034 # Used in lib/common.sh
test_log_format() {
  KRUMIRU_LOG=1
  KRUMIRU_BIN=unit
  assert_match "$(warn "hello %s" world)" '^\[unit\] \[WRN\] \[[0-9]{8}-[0-9]{6}\] hello world$'
}

# shellcheck disable=SC2034 # Used in lib/common.sh
test_verbosity_gates() {
  KRUMIRU_LOG=1
  KRUMIRU_VERBOSE=0
  assert_eq "" "$(verbose "quiet")"
  assert_eq "" "$(debug "quiet")"
  KRUMIRU_VERBOSE=1
  assert_contains "$(verbose "loud")" "[NFO]"
  assert_eq "" "$(debug "quiet")"
  KRUMIRU_VERBOSE=2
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

test_line_append_builds_a_list() {
  unset LIST
  line_append LIST "first"
  line_append LIST "with  spaces "
  # shellcheck disable=SC2016 # nothing must expand
  line_append LIST '$HOME `id` "quoted"'
  # The x keeps the trailing newline, which command substitution removes.
  # shellcheck disable=SC2016 # nothing must expand
  assert_eq "$(printf '%s\n' first 'with  spaces ' '$HOME `id` "quoted"' x)" "${LIST}x"
}

test_log_to_dash_drops_logs() {
  # shellcheck disable=SC2034 # read by warn
  KRUMIRU_LOG=-
  warn "dropped" 2> "$TEST_TMP/err" > "$TEST_TMP/out"
  assert_eq "" "$(cat "$TEST_TMP/err" "$TEST_TMP/out")"
}
