#!/bin/sh

# Smoke tests for runner.sh: run the real loop end-to-end against the fake
# podman/krun in tests/fixtures/bin. Sourced by tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Distinctive PAT, so we can check where it leaks (or not).
PAT=ghp_smokesecret123

# Run runner.sh with sane defaults for the tests. Output is captured in
# $TEST_TMP/stdout and $TEST_TMP/stderr. A timeout guards against loops that
# would never end. Variables are passed explicitly through env: whether
# assignments in front of a function call (e.g. FAKE_VM_MODE=brk run_runner)
# are exported is unspecified in POSIX.
run_runner() {
  with_timeout 60 env \
    RUNNER_PAT="${RUNNER_PAT-$PAT}" \
    RUNNER_PRINCIPAL=o/r \
    RUNNER_RUNTIME="${RUNNER_RUNTIME:-podman}" \
    RUNNER_REFRESH="${RUNNER_REFRESH:-3600}" \
    RUNNER_KEEP="${RUNNER_KEEP:-2}" \
    RUNNER_ENVIRONMENT="${RUNNER_ENVIRONMENT:-}" \
    FAKE_VM_MODE="${FAKE_VM_MODE:-ok}" \
    FAKE_PODMAN_STOP_STATUS="${FAKE_PODMAN_STOP_STATUS:-0}" \
      "$REPO_ROOTDIR/runner.sh" -v "$@" \
        > "$TEST_TMP/stdout" 2> "$TEST_TMP/stderr"
}

# Print the "podman run" lines from the fake podman log
run_lines() {
  grep '^run ' "$TEST_TMP/podman.log"
}

setup_envdir() {
  mkdir -p "$TEST_TMP/env"
  RUNNER_ENVIRONMENT=$TEST_TMP/env
  export RUNNER_ENVIRONMENT
}

# The help is made from the comments of the options. Its sed must be portable,
# e.g. -E rather than the GNU -r, which macOS might not accept.
test_help_lists_options() {
  run_runner -h || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh -h failed"; }
  assert_contains "$TEST_TMP/stdout" "-k  Lifetime of each runner in seconds"
  assert_contains "$TEST_TMP/stdout" "-v  Increase verbosity"
}

# The help prints the current state, but never the PAT, nor the secret.
test_help_hides_secrets() {
  # Also with digits in the parts of names.
  RUNNER_API2_TOKEN=t0kenvalue
  export RUNNER_API2_TOKEN
  run_runner -S s3cretvalue -h || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh -h failed"; }
  assert_contains "$TEST_TMP/stdout" "RUNNER_PRINCIPAL"
  assert_not_contains "$TEST_TMP/stdout" "$PAT"
  assert_not_contains "$TEST_TMP/stdout" "s3cretvalue"
  assert_not_contains "$TEST_TMP/stdout" "t0kenvalue"
}

# Only whole parts of names, not e.g. the PAT of RUNNER_PATTERN.
test_help_shows_other_variables() {
  RUNNER_PATTERN=visible
  export RUNNER_PATTERN
  run_runner -h || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh -h failed"; }
  assert_contains "$TEST_TMP/stdout" "RUNNER_PATTERN="
}

# Regression test: the .brk file written by the VM (with the right secret) must
# stop the loop after the current runner.
test_brk_with_secret_stops_loop() {
  setup_envdir
  FAKE_VM_MODE=brk run_runner -r 5 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_eq 1 "$(count_lines "$TEST_TMP/podman.runs")" "loop should stop after first runner"
  assert_contains "$TEST_TMP/stderr" "Break file found, stopping runner loop"
  assert_eq "" "$(find "$TEST_TMP/env" -name '*.brk' -o -name '*.env')" "no .brk/.env left behind"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.state")" "microVM should be removed"
}

test_brk_wrong_secret_is_ignored() {
  setup_envdir
  FAKE_VM_MODE=brkbad run_runner -r 2 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_eq 2 "$(count_lines "$TEST_TMP/podman.runs")" "loop should continue"
  assert_contains "$TEST_TMP/stderr" "does not match the secret"
}

test_repeat_limit() {
  setup_envdir
  run_runner -r 3 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_eq 3 "$(count_lines "$TEST_TMP/podman.runs")"
  assert_eq 3 "$(sort -u "$TEST_TMP/podman.runs" | grep -c '^krumiru-0-')" "names should be unique"
  assert_contains "$TEST_TMP/stderr" "Reached maximum number of iterations (3)"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.state")" "all microVMs should be removed"
}

test_loop_id_used_in_names() {
  setup_envdir
  run_runner -r 1 -- 7 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_match "$(cat "$TEST_TMP/podman.runs")" '^krumiru-7-[a-zA-Z0-9]+$'
}

test_env_file_isolation() {
  setup_envdir
  run_runner -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  line=$(run_lines)
  assert_contains "$line" "--volume $TEST_TMP/env:/_environment:Z,rw"
  assert_contains "$line" "-E /_environment/"
  assert_contains "$line" "-k /_environment/"
  assert_not_contains "$line" "$PAT" "PAT must not be on the command line"
  assert_eq "" "$(find "$TEST_TMP/env" -name '*.env')" ".env file should be consumed"
}

test_no_isolation_passes_flags() {
  RUNNER_ENVIRONMENT='' run_runner -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  line=$(run_lines)
  assert_contains "$line" "-T $PAT"
  assert_contains "$line" "-p o/r"
  assert_contains "$line" " -e "
  assert_not_contains "$line" "/_environment"
  assert_not_contains "$line" " -P "
}

test_no_isolation_passes_pool() {
  RUNNER_ENVIRONMENT='' RUNNER_POOL=big run_runner -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_contains "$(run_lines)" " -P big "
}

test_rejects_invalid_pool() {
  if RUNNER_POOL=Big run_runner -r 1; then fail "runner.sh should reject an invalid pool name"; fi
  assert_contains "$TEST_TMP/stderr" "Invalid pool name 'Big'"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.runs")"
}

test_vm_resources() {
  setup_envdir
  run_runner -r 1 -c 4 -m 2048 -d 8.8.8.8 -i my/image:tag || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  line=$(run_lines)
  assert_contains "$line" "--cpus 4 --memory 2048m --dns 8.8.8.8"
  assert_contains "$line" " my/image:tag "
  assert_contains "$TEST_TMP/podman.log" "pull my/image:tag"
}

test_rejects_long_options() {
  setup_envdir
  if run_runner --dry-run -r 1; then fail "runner.sh should reject --dry-run"; fi
  assert_contains "$TEST_TMP/stderr" "Long options are not supported"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.runs")"
}

test_requires_pat() {
  setup_envdir
  if RUNNER_PAT='' run_runner -r 1; then fail "runner.sh should fail without PAT"; fi
  assert_contains "$TEST_TMP/stderr" "You need to specify a PAT"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.runs")"
}

# With msb, the image is run by digest, resolved once per refresh period.
test_msb_runs_image_by_digest() {
  PATH="$TESTS_ROOTDIR/fixtures/msb:$TESTS_ROOTDIR/fixtures/curl:$PATH"
  RUNNER_RUNTIME=msb run_runner -i ghcr.io/o/i:latest -r 2 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_contains "$TEST_TMP/msb.log" "pull ghcr.io/o/i@sha256:feedface"
  assert_eq 2 "$(grep '^create ' "$TEST_TMP/msb.log" | grep -c 'ghcr.io/o/i@sha256:feedface')" "both runners by digest"
  assert_eq 1 "$(grep -c '^-sSI' "$TEST_TMP/curl.log")" "resolved once within the refresh period"
}

test_msb_refresh_zero_resolves_every_runner() {
  PATH="$TESTS_ROOTDIR/fixtures/msb:$TESTS_ROOTDIR/fixtures/curl:$PATH"
  RUNNER_RUNTIME=msb RUNNER_REFRESH=0 run_runner -i ghcr.io/o/i:latest -r 2 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_eq 2 "$(grep -c '^-sSI' "$TEST_TMP/curl.log")" "resolved before every runner"
}

# A failed resolution falls back to the tag, and is retried before next runner.
test_msb_failed_resolution_is_retried() {
  PATH="$TESTS_ROOTDIR/fixtures/msb:$TESTS_ROOTDIR/fixtures/curl:$PATH"
  FAKE_CURL_MODE=fail
  export FAKE_CURL_MODE
  RUNNER_RUNTIME=msb run_runner -i ghcr.io/o/i:latest -r 2 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_contains "$TEST_TMP/msb.log" "pull ghcr.io/o/i:latest"
  assert_eq 2 "$(grep -c '^-sSI' "$TEST_TMP/curl.log")" "resolution retried before every runner"
}

# Once the image has been pulled by digest, older digests are removed.
test_msb_prunes_old_images() {
  PATH="$TESTS_ROOTDIR/fixtures/msb:$TESTS_ROOTDIR/fixtures/curl:$PATH"
  printf '2026-01-01T00:00:01.000+00:00 ghcr.io/o/i@sha256:old\n' > "$TEST_TMP/msb.images"
  RUNNER_RUNTIME=msb RUNNER_KEEP=1 run_runner -i ghcr.io/o/i:latest -r 2 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:feedface"
  assert_not_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:old"
  assert_eq 1 "$(grep -c '^image remove' "$TEST_TMP/msb.log")" "pruned once, for the new image only"
}

# Pruning is retried before next runner when images cannot be listed.
test_msb_failed_prune_is_retried() {
  PATH="$TESTS_ROOTDIR/fixtures/msb:$TESTS_ROOTDIR/fixtures/curl:$PATH"
  FAKE_MSB_LIST_FAILS=1
  export FAKE_MSB_LIST_FAILS
  RUNNER_RUNTIME=msb RUNNER_KEEP=1 run_runner -i ghcr.io/o/i:latest -r 2 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_eq 2 "$(grep -c '^image list' "$TEST_TMP/msb.log")" "listing retried before every runner"
}

# Start runner.sh in the background, as run_runner does. Its PID is in
# RUNNER_SH_PID, and it is killed at the end of the test.
start_runner() {
  env \
    RUNNER_PAT="$PAT" \
    RUNNER_PRINCIPAL=o/r \
    RUNNER_RUNTIME=podman \
    RUNNER_ENVIRONMENT="${RUNNER_ENVIRONMENT:-}" \
    FAKE_VM_MODE="${FAKE_VM_MODE:-ok}" \
    FAKE_VM_STOP_DELAY="${FAKE_VM_STOP_DELAY:-0}" \
      "$REPO_ROOTDIR/runner.sh" -v "$@" \
        > "$TEST_TMP/stdout" 2> "$TEST_TMP/stderr" &
  RUNNER_SH_PID=$!
  trap 'kill -KILL "$RUNNER_SH_PID" 2>/dev/null || true' EXIT
}

# wait_for <seconds> <cmd> [args...]: wait for the command to succeed.
wait_for() {
  _wf_ticks=$(( $1 * 10 )); shift
  until "$@"; do
    _wf_ticks=$((_wf_ticks-1))
    if [ "$_wf_ticks" -le 0 ]; then
      cat "$TEST_TMP/stderr" >&2 || true
      fail "timeout waiting for: $*"
    fi
    sleep 0.1
  done
}

vm_running() { [ -s "$TEST_TMP/podman.running" ]; }
runner_ended() { ! kill -0 "$RUNNER_SH_PID" 2>/dev/null; }

# -k: terminate each runner after some seconds, and start a new one. Without
# isolation, the microVM is stopped.
test_lifetime_stops_runner() {
  start=$(date +%s)
  FAKE_VM_MODE=long RUNNER_ENVIRONMENT='' run_runner -r 2 -k 2 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  [ $(( $(date +%s) - start )) -lt 20 ] || fail "runners should have been terminated after 2s"
  assert_eq 2 "$(count_lines "$TEST_TMP/podman.runs")" "a new runner after the first"
  assert_eq 2 "$(grep -c 'has run for 2 seconds, terminating it' "$TEST_TMP/stderr")"
  assert_eq 2 "$(grep -c '^stop krumiru-0-' "$TEST_TMP/podman.log")"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.state")" "microVMs should be removed"
}

# With isolation, the entrypoint is asked to stop the runner once idle,
# through the .xpr file, so jobs are not cancelled, and the loop goes on.
test_lifetime_requests_termination() {
  setup_envdir
  FAKE_VM_MODE=long run_runner -r 3 -k 1 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_eq 3 "$(count_lines "$TEST_TMP/podman.runs")" "the loop should go on"
  assert_eq 3 "$(grep -c 'terminating it once idle' "$TEST_TMP/stderr")"
  assert_not_contains "$TEST_TMP/stderr" "Break file found"
  assert_not_contains "$TEST_TMP/podman.log" "stop "
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.state")" "microVMs should be removed"
  assert_eq "" "$(find "$TEST_TMP/env" -name '*.brk' -o -name '*.xpr' -o -name '.*')" "nothing left behind"
}

# The token file is not needed, e.g. once removed by the orchestrator.
test_lifetime_without_token_file() {
  setup_envdir
  FAKE_VM_MODE=long start_runner -r 2 -k 2
  wait_for 20 vm_running
  find "$TEST_TMP/env" -name '*.tkn' -exec rm -f {} +
  wait_for 30 runner_ended
  assert_eq 2 "$(count_lines "$TEST_TMP/podman.runs")" "the loop should go on"
  assert_not_contains "$TEST_TMP/podman.log" "stop "
  assert_not_contains "$TEST_TMP/stderr" "Break file found"
}

# The loop still stops when asked to for other reasons than the lifetime.
test_lifetime_keeps_other_break_requests() {
  setup_envdir
  FAKE_VM_MODE=brk run_runner -r 3 -k 30 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_eq 1 "$(count_lines "$TEST_TMP/podman.runs")" "loop should stop after first runner"
  assert_contains "$TEST_TMP/stderr" "Break file found, stopping runner loop"
}

# A runner ending before its lifetime cancels the timer: it must not terminate
# the next runner, nor pile up.
test_lifetime_timer_is_cancelled() {
  RUNNER_ENVIRONMENT='' run_runner -r 2 -k 3 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  sleep 4
  assert_not_contains "$TEST_TMP/stderr" "terminating it"
  assert_not_contains "$TEST_TMP/podman.log" "stop "
}

test_lifetime_must_be_a_number() {
  if run_runner -r 1 -k soon; then fail "runner.sh should reject -k soon"; fi
  assert_contains "$TEST_TMP/stderr" "invalid number"
}

# Stopping runner.sh, e.g. from the orchestrator, while a microVM runs: with
# isolation, termination is requested through the .trm file, and waited for.
test_term_requests_termination_of_running_vm() {
  setup_envdir
  FAKE_VM_MODE=long start_runner -r 1
  wait_for 20 vm_running
  kill -TERM "$RUNNER_SH_PID"
  wait_for 20 runner_ended
  assert_contains "$TEST_TMP/stderr" "Requesting termination via"
  assert_match "$(grep '^wait ' "$TEST_TMP/podman.log")" '^wait krumiru-0-'
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.state")" "microVM should be removed"
  assert_eq "" "$(find "$TEST_TMP/env" -name '*.trm' -o -name '*.tkn' -o -name '.*')" "termination handled"
}

# Without isolation, the microVM is stopped. INT, i.e. ctrl+c, is trapped as
# TERM, but cannot be tested: a background process ignores INT, and shells
# cannot trap signals ignored when they start.
test_term_stops_running_vm() {
  FAKE_VM_MODE=long RUNNER_ENVIRONMENT='' start_runner -r 1
  wait_for 20 vm_running
  kill -TERM "$RUNNER_SH_PID"
  wait_for 20 runner_ended
  assert_match "$(grep '^stop ' "$TEST_TMP/podman.log")" '^stop krumiru-0-'
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.state")" "microVM should be removed"
}

# The microVM runs in the background of runner.sh: when stopped, runner.sh
# waits for it to end, rather than leaving it behind.
test_term_waits_for_vm_to_end() {
  FAKE_VM_MODE=long FAKE_VM_STOP_DELAY=2 RUNNER_ENVIRONMENT='' start_runner -r 1
  wait_for 20 vm_running
  kill -TERM "$RUNNER_SH_PID"
  wait_for 20 runner_ended
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.running")" "podman run should have ended"
}

# Cancelling the timer of runners that end before their lifetime must not
# leave its sleep behind: one per runner otherwise. 37 is only used here.
test_lifetime_timer_leaves_nothing_behind() {
  RUNNER_ENVIRONMENT='' run_runner -r 2 -k 37 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  sleep 0.5
  # Count with ps and grep: busybox pgrep cannot count.
  procs=$(ps -A -o args)
  assert_eq 0 "$(printf %s\\n "$procs" | grep -cx 'sleep 37' || true)" "sleep of cancelled timers"
}

# Failing before the loop starts must not leave the directory used by the
# lifetime timers behind.
test_lifetime_early_failure_leaves_no_directory() {
  mkdir -p "$TEST_TMP/tmp"
  TMPDIR=$TEST_TMP/tmp
  export TMPDIR
  if RUNNER_RUNTIME=bogus run_runner -r 1 -k 60; then fail "runner.sh should reject an unknown runtime"; fi
  assert_contains "$TEST_TMP/stderr" "Unknown microVM runtime"
  assert_eq "" "$(ls -A "$TEST_TMP/tmp")" "temporary directory left behind"
}

# The error of a microVM stopped by its lifetime is ignored only once the
# timer confirmed it stopped it: a failure to stop it ends the loop.
test_lifetime_stop_failure_ends_loop() {
  if FAKE_VM_MODE=long FAKE_PODMAN_STOP_STATUS=125 RUNNER_ENVIRONMENT='' run_runner -r 2 -k 1; then
    fail "runner.sh should fail when the microVM could not be stopped"
  fi
  assert_eq 1 "$(count_lines "$TEST_TMP/podman.runs")" "no new runner after the failure"
}

# Failures of the microVM before its lifetime still end the loop.
test_lifetime_keeps_runner_failures() {
  if FAKE_VM_MODE=fail RUNNER_ENVIRONMENT='' run_runner -r 2 -k 30; then
    fail "runner.sh should fail when the microVM fails"
  fi
  assert_eq 1 "$(count_lines "$TEST_TMP/podman.runs")" "no new runner after the failure"
}

test_version_from_repository() {
  run_runner -V || fail "runner.sh -V failed"
  assert_eq "dev" "$(cat "$TEST_TMP/stdout")"
}

test_secrets_stay_away_from_podman() {
  mkdir -p "$TEST_TMP/env"
  RUNNER_ENVIRONMENT="$TEST_TMP/env" run_runner -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_eq "$PAT" "$(cat "$TEST_TMP/podman.envfile")"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.environ")" "podman should not inherit secrets"
}

test_secrets_stay_away_from_podman_without_isolation() {
  run_runner -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_contains "$(grep '^run ' "$TEST_TMP/podman.log")" "-T $PAT"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.environ")" "podman should not inherit secrets"
}

test_pat_from_file_variable() {
  mkdir -p "$TEST_TMP/env"
  printf '%s\n' "$PAT" > "$TEST_TMP/pat"
  # run_runner always sets RUNNER_PAT: run runner.sh by hand instead.
  with_timeout 60 env \
    RUNNER_PAT_FILE="$TEST_TMP/pat" \
    RUNNER_PRINCIPAL=o/r \
    RUNNER_RUNTIME=podman \
    RUNNER_ENVIRONMENT="$TEST_TMP/env" \
    FAKE_VM_MODE=ok \
      "$REPO_ROOTDIR/runner.sh" -v -r 1 \
        > "$TEST_TMP/stdout" 2> "$TEST_TMP/stderr" \
          || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_eq "$PAT" "$(cat "$TEST_TMP/podman.envfile")"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.environ")" "podman should not inherit secrets"
}
