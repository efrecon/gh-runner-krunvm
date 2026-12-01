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
  assert_eq 3 "$(sort -u "$TEST_TMP/podman.runs" | grep -c '^GH-runner-0-')" "names should be unique"
  assert_contains "$TEST_TMP/stderr" "Reached maximum number of iterations (3)"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.state")" "all microVMs should be removed"
}

test_loop_id_used_in_names() {
  setup_envdir
  run_runner -r 1 -- 7 || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  assert_match "$(cat "$TEST_TMP/podman.runs")" '^GH-runner-7-[a-zA-Z0-9]+$'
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
}

test_vm_resources() {
  setup_envdir
  run_runner -r 1 -c 4 -m 2048 -d 8.8.8.8 -i my/image:tag || { cat "$TEST_TMP/stderr" >&2; fail "runner.sh failed"; }
  line=$(run_lines)
  assert_contains "$line" "--cpus 4 --memory 2048m --dns 8.8.8.8"
  assert_contains "$line" " my/image:tag "
  assert_contains "$TEST_TMP/podman.log" "pull my/image:tag"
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
