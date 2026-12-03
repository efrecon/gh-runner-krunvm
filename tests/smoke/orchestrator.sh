#!/bin/sh

# Smoke tests for orchestrator.sh: start several runner loops end-to-end
# against the fake podman/krun in tests/fixtures/bin. Sourced by tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Run orchestrator.sh, capturing output in $TEST_TMP/stdout and stderr. TMPDIR
# is redirected so we can check that the isolation directory is cleaned up.
run_orchestrator() {
  mkdir -p "$TEST_TMP/tmp"
  with_timeout 60 env \
    TMPDIR="$TEST_TMP/tmp" \
    RUNNER_PAT=ghp_smokesecret123 \
    RUNNER_PRINCIPAL=o/r \
    ORCHESTRATOR_RUNTIME=podman \
      "$REPO_ROOTDIR/orchestrator.sh" -v "$@" \
        > "$TEST_TMP/stdout" 2> "$TEST_TMP/stderr"
}

test_two_loops_isolated() {
  run_orchestrator -n 2 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_eq 2 "$(count_lines "$TEST_TMP/podman.runs")"
  assert_eq 1 "$(grep -c '^GH-runner-1-' "$TEST_TMP/podman.runs")" "one runner from loop 1"
  assert_eq 1 "$(grep -c '^GH-runner-2-' "$TEST_TMP/podman.runs")" "one runner from loop 2"
  assert_contains "$(grep '^run ' "$TEST_TMP/podman.log")" "/_environment"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.state")" "all microVMs should be removed"
  assert_eq "" "$(ls -A "$TEST_TMP/tmp")" "isolation directory should be removed"
}

test_no_isolation() {
  run_orchestrator -I -s 0 -n 2 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_eq 2 "$(count_lines "$TEST_TMP/podman.runs")"
  assert_not_contains "$TEST_TMP/podman.log" "/_environment"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.state")" "all microVMs should be removed"
}

test_custom_prefix() {
  run_orchestrator -p Smoke -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_match "$(cat "$TEST_TMP/podman.runs")" '^Smoke-1-[a-zA-Z0-9]+$'
}

test_rejects_long_options() {
  if run_orchestrator -n 1 --dry-run -r 1; then fail "orchestrator.sh should reject --dry-run"; fi
  assert_contains "$TEST_TMP/stderr" "Long options are not supported"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.runs")"
}

test_names_bad_options() {
  if run_orchestrator -z; then fail "orchestrator.sh should reject -z"; fi
  assert_contains "$TEST_TMP/stderr" "Unknown option -z"
  if run_orchestrator -n; then fail "orchestrator.sh should reject -n without argument"; fi
  assert_contains "$TEST_TMP/stderr" "Option -n requires an argument"
}

test_invalid_runner_count() {
  if run_orchestrator -n 0; then fail "orchestrator.sh should reject 0 runners"; fi
  assert_contains "$TEST_TMP/stderr" "must be a positive number"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.runs")"
}

# Stopping the orchestrator while microVMs run: every loop terminates its
# runner, and everything is cleaned up. Termination is requested through the
# .trm file while the token file exists, but the orchestrator removes it for
# all loops but the last: the microVM is then stopped.
test_term_terminates_all_runners() {
  mkdir -p "$TEST_TMP/tmp"
  env \
    TMPDIR="$TEST_TMP/tmp" \
    RUNNER_PAT=ghp_smokesecret123 \
    RUNNER_PRINCIPAL=o/r \
    ORCHESTRATOR_RUNTIME=podman \
    FAKE_VM_MODE=long \
      "$REPO_ROOTDIR/orchestrator.sh" -v -n 2 \
        > "$TEST_TMP/stdout" 2> "$TEST_TMP/stderr" &
  pid=$!
  trap 'kill -KILL "$pid" 2>/dev/null || true' EXIT
  ticks=200
  until [ "$(count_lines "$TEST_TMP/podman.running")" = 2 ]; do
    ticks=$((ticks-1))
    [ "$ticks" -gt 0 ] || { cat "$TEST_TMP/stderr" >&2; fail "both microVMs should run"; }
    sleep 0.1
  done
  kill -TERM "$pid"
  ticks=200
  while kill -0 "$pid" 2>/dev/null; do
    ticks=$((ticks-1))
    [ "$ticks" -gt 0 ] || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh should end"; }
    sleep 0.1
  done
  while IFS= read -r vm; do
    assert_match "$(cat "$TEST_TMP/podman.log")" "(wait|stop) $vm" "$vm should be terminated, not only removed"
  done < "$TEST_TMP/podman.runs"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.state")" "all microVMs should be removed"
  assert_eq "" "$(ls -A "$TEST_TMP/tmp")" "isolation directory should be removed"
}

test_version_from_repository() {
  run_orchestrator -V || fail "orchestrator.sh -V failed"
  assert_eq "dev" "$(cat "$TEST_TMP/stdout")"
}
