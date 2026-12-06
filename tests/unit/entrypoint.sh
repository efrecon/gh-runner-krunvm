#!/bin/sh

# Unit tests for docker/runner/entrypoint.sh, i.e. what runs inside the
# microVMs. The entrypoint runs as the current user, against a fake runner
# installation in tests/fixtures/runner, and the fake curl. Sourced by
# tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Skip the test when jq is not installed, e.g. in Alpine: token.sh requires it.
# Kill whatever the entrypoint leaves behind, e.g. log relays, at the end.
setup_entrypoint() {
  if ! command -v jq >/dev/null 2>&1; then
    printf 'jq not installed, skipping\n' >&2
    exit 0
  fi
  EP_PID=
  trap 'cleanup_entrypoint' EXIT
}

cleanup_entrypoint() {
  if [ -n "${EP_PID:-}" ]; then
    kill -KILL "-$EP_PID" 2>/dev/null || true
  fi
  # No --, which busybox pkill might not accept: the pattern starts with /.
  pkill -KILL -f "$TEST_TMP/" 2>/dev/null || true
}

# Run the entrypoint with a clean environment, against the fake installation.
# EP_PREFIX is put in front of the shell, e.g. setsid. This replaces the
# calling shell, so the PID of a background call is the one of the entrypoint:
# only call it in the background.
entrypoint() {
  exec env -i \
    PATH="$TESTS_ROOTDIR/fixtures/curl:$PATH" \
    HOME="$TEST_TMP" \
    TEST_TMP="$TEST_TMP" \
    RUNNER_INSTALL="$TESTS_ROOTDIR/fixtures/runner" \
    RUNNER_LOGDIR="$TEST_TMP/log" \
    RUNNER_WORKDIR="$TEST_TMP/work" \
    RUNNER_DOCKER=0 \
    RUNNER_USER="$(id -un)" \
    RUNNER_DISTRO=testos \
    FAKE_RUNNER_MODE="${FAKE_RUNNER_MODE:-exit}" \
    FAKE_RUNNER_TERM_DELAY="${FAKE_RUNNER_TERM_DELAY:-0}" \
    FAKE_RUNNER_JOB_FOR="${FAKE_RUNNER_JOB_FOR:-}" \
    FAKE_CURL_FAIL_URL="${FAKE_CURL_FAIL_URL:-}" \
      ${EP_PREFIX:+"$EP_PREFIX"} sh "$REPO_ROOTDIR/docker/runner/entrypoint.sh" -v "$@"
}

# Run the entrypoint until it ends, output in $TEST_TMP/stdout and stderr.
run_entrypoint() {
  setup_entrypoint
  with_timeout 30 entrypoint "$@" > "$TEST_TMP/stdout" 2> "$TEST_TMP/stderr"
}

# Start the entrypoint in the background, in its own process group, as with
# dumb-init in the image. Its PID, also the group, is in EP_PID.
start_entrypoint() {
  setup_entrypoint
  ( EP_PREFIX='setsid'; entrypoint "$@" ) > "$TEST_TMP/stdout" 2> "$TEST_TMP/stderr" &
  EP_PID=$!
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

entrypoint_ended() { ! kill -0 "$EP_PID" 2>/dev/null; }
runner_started() { grep -q '^started' "$TEST_TMP/listener.log" 2>/dev/null; }

test_entrypoint_registers_and_unregisters() {
  run_entrypoint -e -p o/r -T ghp_secret -i id1 || { cat "$TEST_TMP/stderr" >&2; fail "entrypoint failed"; }
  assert_eq "--url https://github.com/o/r --token faketoken --name testos-krun-id1 --work $TEST_TMP/work/work --labels krun,testos --runnergroup Default --unattended --replace --ephemeral --disableupdate
remove --token faketoken" "$(cat "$TEST_TMP/config.log")"
  assert_eq "started run --startuptype service" "$(cat "$TEST_TMP/listener.log")"
  # A registration token, then a fresh remove token.
  assert_contains "$(sed -n 1p "$TEST_TMP/curl.log")" "/repos/o/r/actions/runners/registration-token"
  assert_contains "$(sed -n 2p "$TEST_TMP/curl.log")" "/repos/o/r/actions/runners/remove-token"
  assert_not_contains "$TEST_TMP/stderr" "ghp_secret" "PAT must not be logged"
}

test_entrypoint_org_and_enterprise_urls() {
  run_entrypoint -s org -p myorg -T ghp_x -i id1 || fail "entrypoint failed"
  assert_contains "$(sed -n 1p "$TEST_TMP/config.log")" "--url https://github.com/myorg "
  : > "$TEST_TMP/config.log"
  run_entrypoint -s enterprise -p myent -T ghp_x -i id1 || fail "entrypoint failed"
  assert_contains "$(sed -n 1p "$TEST_TMP/config.log")" "--url https://github.com/enterprises/myent "
}

test_entrypoint_uses_runner_token_without_pat() {
  run_entrypoint -p o/r -t mytoken -i id1 -n myrunner -L a,b || { cat "$TEST_TMP/stderr" >&2; fail "entrypoint failed"; }
  assert_contains "$(sed -n 1p "$TEST_TMP/config.log")" "--token mytoken --name myrunner"
  assert_contains "$(sed -n 1p "$TEST_TMP/config.log")" "--labels a,b "
  assert_not_contains "$(sed -n 1p "$TEST_TMP/config.log")" "--ephemeral"
  assert_eq "remove --token mytoken" "$(sed -n 2p "$TEST_TMP/config.log")"
  assert_no_file "$TEST_TMP/curl.log"
}

# Runners of a pool carry its name as a label, after the default labels or
# those given, once.
test_entrypoint_adds_pool_label() {
  run_entrypoint -p o/r -t mytoken -i id1 -P big || { cat "$TEST_TMP/stderr" >&2; fail "entrypoint failed"; }
  assert_contains "$(sed -n 1p "$TEST_TMP/config.log")" "--labels krun,testos,big "
  : > "$TEST_TMP/config.log"
  run_entrypoint -p o/r -t mytoken -i id1 -P big -L a,b || { cat "$TEST_TMP/stderr" >&2; fail "entrypoint failed"; }
  assert_contains "$(sed -n 1p "$TEST_TMP/config.log")" "--labels a,b,big "
  : > "$TEST_TMP/config.log"
  run_entrypoint -p o/r -t mytoken -i id1 -P big -L a,big || { cat "$TEST_TMP/stderr" >&2; fail "entrypoint failed"; }
  assert_contains "$(sed -n 1p "$TEST_TMP/config.log")" "--labels a,big "
}

test_entrypoint_falls_back_to_registration_token() {
  FAKE_CURL_FAIL_URL=remove-token run_entrypoint -p o/r -T ghp_x -i id1 || fail "entrypoint failed"
  assert_contains "$TEST_TMP/stderr" "Could not acquire a runner remove token"
  assert_eq "remove --token faketoken" "$(sed -n 2p "$TEST_TMP/config.log")"
}

test_entrypoint_fails_without_registration_token() {
  if FAKE_CURL_FAIL_URL=registration-token run_entrypoint -p o/r -T ghp_x -i id1; then
    fail "entrypoint should fail without a registration token"
  fi
  assert_no_file "$TEST_TMP/listener.log"
}

test_entrypoint_reads_and_removes_env_file() {
  mkdir -p "$TEST_TMP/env"
  cat > "$TEST_TMP/env/id1.env" <<EOF
RUNNER_PRINCIPAL='o/fromenv'
RUNNER_PAT='ghp_x'
RUNNER_ID='envid'
EOF
  run_entrypoint -E "$TEST_TMP/env/id1.env" || { cat "$TEST_TMP/stderr" >&2; fail "entrypoint failed"; }
  assert_no_file "$TEST_TMP/env/id1.env" "env file contains secrets, must be removed"
  assert_contains "$(sed -n 1p "$TEST_TMP/config.log")" "--url https://github.com/o/fromenv --token faketoken --name testos-krun-envid "
}

test_entrypoint_requires_principal() {
  if run_entrypoint -T ghp_x -i id1; then fail "entrypoint should require a principal"; fi
  assert_contains "$TEST_TMP/stderr" "Principal must be set"
  assert_no_file "$TEST_TMP/config.log"
}

# Termination request from runner.sh: kill the runner, unregister it, and ask
# the loop to stop through the .brk file.
test_entrypoint_trm_stops_runner_and_breaks_loop() {
  mkdir -p "$TEST_TMP/env"
  FAKE_RUNNER_MODE='wait' start_entrypoint -p o/r -T ghp_x -i id2 -k "$TEST_TMP/env/id2.tkn" -S s3cret
  wait_for 20 runner_started
  assert_eq "faketoken" "$(cat "$TEST_TMP/env/id2.tkn")" "token file for the loop"
  printf 's3cret\n' > "$TEST_TMP/env/id2.trm"
  wait_for 20 entrypoint_ended
  assert_contains "$TEST_TMP/listener.log" "got TERM"
  assert_eq 1 "$(grep -c '^remove ' "$TEST_TMP/config.log")" "unregistered once"
  assert_eq "s3cret" "$(cat "$TEST_TMP/env/id2.brk")"
  assert_no_file "$TEST_TMP/env/id2.tkn" "token file removed on unregistration"
}

# A runner busy with a job takes time to stop: unregister only once anyway.
test_entrypoint_trm_unregisters_once_when_runner_is_slow() {
  mkdir -p "$TEST_TMP/env"
  FAKE_RUNNER_MODE='wait' FAKE_RUNNER_TERM_DELAY=3 \
    start_entrypoint -p o/r -T ghp_x -i id2 -k "$TEST_TMP/env/id2.tkn" -S s3cret
  wait_for 20 runner_started
  printf 's3cret\n' > "$TEST_TMP/env/id2.trm"
  wait_for 20 entrypoint_ended
  assert_eq 1 "$(grep -c '^remove ' "$TEST_TMP/config.log")" "unregistered once"
}

test_entrypoint_trm_wrong_secret_is_ignored() {
  mkdir -p "$TEST_TMP/env"
  FAKE_RUNNER_MODE='wait' start_entrypoint -p o/r -T ghp_x -i id2 -k "$TEST_TMP/env/id2.tkn" -S s3cret
  wait_for 20 runner_started
  printf 'guess\n' > "$TEST_TMP/env/id2.trm"
  sleep 2
  kill -0 "$EP_PID" 2>/dev/null || fail "entrypoint should still run"
  assert_contains "$TEST_TMP/stderr" "does not match the secret"
  assert_eq 0 "$(grep -c '^remove ' "$TEST_TMP/config.log" || true)" "not unregistered"
}

# Stopping the microVM: TERM to the process group, as dumb-init forwards it.
test_entrypoint_term_unregisters_and_breaks_loop() {
  mkdir -p "$TEST_TMP/env"
  FAKE_RUNNER_MODE='wait' start_entrypoint -p o/r -T ghp_x -i id2 -k "$TEST_TMP/env/id2.tkn" -S s3cret
  wait_for 20 runner_started
  kill -TERM "-$EP_PID"
  wait_for 20 entrypoint_ended
  assert_contains "$TEST_TMP/listener.log" "got TERM"
  assert_eq 1 "$(grep -c '^remove ' "$TEST_TMP/config.log")" "unregistered once"
  assert_eq "s3cret" "$(cat "$TEST_TMP/env/id2.brk")"
}

# Lifetime reached (runner.sh -k): stop the idle runner, and unregister it,
# without asking the loop to stop.
test_entrypoint_xpr_stops_idle_runner() {
  mkdir -p "$TEST_TMP/env"
  FAKE_RUNNER_MODE='wait' start_entrypoint -p o/r -T ghp_x -i id2 -k "$TEST_TMP/env/id2.tkn" -S s3cret
  wait_for 20 runner_started
  printf 's3cret\n' > "$TEST_TMP/env/id2.xpr"
  wait_for 20 entrypoint_ended
  assert_contains "$TEST_TMP/listener.log" "got TERM"
  assert_eq 1 "$(grep -c '^remove ' "$TEST_TMP/config.log")" "unregistered once"
  assert_no_file "$TEST_TMP/env/id2.brk" "the loop must go on"
  assert_no_file "$TEST_TMP/env/id2.xpr" "request handled"
}

# A busy runner is stopped once its job is done, not cancelled.
test_entrypoint_xpr_waits_for_job() {
  mkdir -p "$TEST_TMP/env"
  FAKE_RUNNER_MODE='wait' FAKE_RUNNER_JOB_FOR=3 \
    start_entrypoint -p o/r -T ghp_x -i id2 -k "$TEST_TMP/env/id2.tkn" -S s3cret
  wait_for 20 runner_started
  wait_for 20 grep -q 'job started' "$TEST_TMP/listener.log"
  printf 's3cret\n' > "$TEST_TMP/env/id2.xpr"
  sleep 1.5
  kill -0 "$EP_PID" 2>/dev/null || fail "entrypoint should wait for the job"
  assert_not_contains "$TEST_TMP/listener.log" "got TERM" "job must not be cancelled"
  assert_contains "$TEST_TMP/stderr" "stopping it once its job is done"
  wait_for 20 entrypoint_ended
  assert_eq "job done" "$(grep -E '^(job done|got TERM)' "$TEST_TMP/listener.log" | head -n 1)" "TERM only after the job"
  assert_eq 1 "$(grep -c '^remove ' "$TEST_TMP/config.log")" "unregistered once"
  assert_no_file "$TEST_TMP/env/id2.brk" "the loop must go on"
}

test_entrypoint_xpr_wrong_secret_is_ignored() {
  mkdir -p "$TEST_TMP/env"
  FAKE_RUNNER_MODE='wait' start_entrypoint -p o/r -T ghp_x -i id2 -k "$TEST_TMP/env/id2.tkn" -S s3cret
  wait_for 20 runner_started
  printf 'guess\n' > "$TEST_TMP/env/id2.xpr"
  sleep 2
  kill -0 "$EP_PID" 2>/dev/null || fail "entrypoint should still run"
  assert_contains "$TEST_TMP/stderr" "does not match the secret"
  assert_no_file "$TEST_TMP/env/id2.xpr" "request discarded"
}

# TERM to the entrypoint alone, e.g. without dumb-init forwarding it to the
# process group: the entrypoint stops the runner itself.
test_entrypoint_term_stops_runner() {
  mkdir -p "$TEST_TMP/env"
  FAKE_RUNNER_MODE='wait' start_entrypoint -p o/r -T ghp_x -i id2 -k "$TEST_TMP/env/id2.tkn" -S s3cret
  wait_for 20 runner_started
  kill -TERM "$EP_PID"
  wait_for 10 entrypoint_ended
  assert_contains "$TEST_TMP/listener.log" "got TERM"
  assert_eq 1 "$(grep -c '^remove ' "$TEST_TMP/config.log")" "unregistered once"
  assert_eq "s3cret" "$(cat "$TEST_TMP/env/id2.brk")"
}
