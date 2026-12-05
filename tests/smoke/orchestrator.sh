#!/bin/sh

# Smoke tests for orchestrator.sh: start several runner loops end-to-end
# against the fake podman/krun in tests/fixtures/bin. Sourced by tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Run orchestrator.sh, capturing output in $TEST_TMP/stdout and stderr. TMPDIR
# is redirected so we can check that the isolation directory is cleaned up. Env
# files are only read from $TEST_TMP/etc, unless ORCHESTRATOR_PATH is set.
run_orchestrator() {
  mkdir -p "$TEST_TMP/tmp"
  with_timeout 60 env \
    TMPDIR="$TEST_TMP/tmp" \
    ORCHESTRATOR_PATH="${ORCHESTRATOR_PATH:-"$TEST_TMP/etc"}" \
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

test_reads_env_files() {
  mkdir -p "$TEST_TMP/etc"
  printf 'ORCHESTRATOR_PREFIX=FromFile\nRUNNER_IMAGE=example.com/from/file:1\n' \
    > "$TEST_TMP/etc/gh-runner-krunvm.env"
  # Options are parsed after the files are read: only the environment sets verbosity.
  ORCHESTRATOR_VERBOSE=1 \
    run_orchestrator -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_contains "$TEST_TMP/stderr" "Reading env file: $TEST_TMP/etc/gh-runner-krunvm.env"
  assert_match "$(cat "$TEST_TMP/podman.runs")" '^FromFile-1-[a-zA-Z0-9]+$'
  assert_contains "$TEST_TMP/podman.log" "example.com/from/file:1"
}

test_env_files_precedence() {
  mkdir -p "$TEST_TMP/etc" "$TEST_TMP/home"
  printf 'ORCHESTRATOR_PREFIX=First\nRUNNER_IMAGE=example.com/first:1\n' \
    > "$TEST_TMP/etc/gh-runner-krunvm.env"
  printf 'ORCHESTRATOR_PREFIX=Second\n' > "$TEST_TMP/home/gh-runner-krunvm.env"
  printf 'ORCHESTRATOR_PREFIX=Hidden\nORCHESTRATOR_PATH=/nowhere\n' > "$TEST_TMP/home/.gh-runner-krunvm.env"
  ORCHESTRATOR_PATH="$TEST_TMP/etc:$TEST_TMP/missing:$TEST_TMP/home" \
    run_orchestrator -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_match "$(cat "$TEST_TMP/podman.runs")" '^Hidden-1-[a-zA-Z0-9]+$'
  assert_contains "$TEST_TMP/podman.log" "example.com/first:1"
}

test_environment_and_options_win_over_env_files() {
  mkdir -p "$TEST_TMP/etc"
  printf 'ORCHESTRATOR_PREFIX=FromFile\nRUNNER_IMAGE=example.com/from/file:1\n' \
    > "$TEST_TMP/etc/gh-runner-krunvm.env"
  RUNNER_IMAGE=example.com/from/env:1 \
    run_orchestrator -p FromOption -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_match "$(cat "$TEST_TMP/podman.runs")" '^FromOption-1-[a-zA-Z0-9]+$'
  assert_contains "$TEST_TMP/podman.log" "example.com/from/env:1"
  assert_not_contains "$TEST_TMP/podman.log" "example.com/from/file:1"
}

test_env_files_cannot_set_internal_variables() {
  mkdir -p "$TEST_TMP/etc" "$TEST_TMP/evil"
  printf '#!/bin/sh\ntouch "%s/evil/ran"\n' "$TEST_TMP" > "$TEST_TMP/evil/runner.sh"
  chmod +x "$TEST_TMP/evil/runner.sh"
  printf 'ORCHESTRATOR_ROOTDIR=%s/evil\nORCHESTRATOR_ENVIRONMENT=%s/evilenv\n' "$TEST_TMP" "$TEST_TMP" \
    > "$TEST_TMP/etc/gh-runner-krunvm.env"
  run_orchestrator -I -s 0 -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_no_file "$TEST_TMP/evil/ran"
  assert_no_file "$TEST_TMP/evilenv"
  assert_eq 1 "$(count_lines "$TEST_TMP/podman.runs")"
}

test_runs_without_home() {
  with_timeout 60 env -u HOME -u XDG_CONFIG_HOME -u ORCHESTRATOR_PATH \
    "$REPO_ROOTDIR/orchestrator.sh" -V > "$TEST_TMP/stdout" 2> "$TEST_TMP/stderr" \
      || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh -V failed without HOME"; }
  assert_eq "dev" "$(cat "$TEST_TMP/stdout")"
}

test_warns_on_readable_token_file() {
  mkdir -p "$TEST_TMP/etc"
  printf 'RUNNER_PAT=ghp_fromfile\n' > "$TEST_TMP/etc/gh-runner-krunvm.env"
  chmod 644 "$TEST_TMP/etc/gh-runner-krunvm.env"
  run_orchestrator -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_contains "$TEST_TMP/stderr" "gh-runner-krunvm.env sets RUNNER_PAT and can be read by other users"
}

test_env_files_path_is_not_globbed() {
  mkdir -p "$TEST_TMP/etc"
  printf 'ORCHESTRATOR_PREFIX=FromGlob\n' > "$TEST_TMP/etc/gh-runner-krunvm.env"
  ORCHESTRATOR_PATH="$TEST_TMP/e*" \
    run_orchestrator -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_match "$(cat "$TEST_TMP/podman.runs")" '^GH-runner-1-[a-zA-Z0-9]+$'
}

test_secrets_from_environment_stay_away_from_podman() {
  run_orchestrator -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_eq "ghp_smokesecret123" "$(cat "$TEST_TMP/podman.envfile")"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.environ")" "podman should not inherit secrets"
}

# Runs orchestrator.sh by hand, as run_orchestrator sets RUNNER_PAT in the environment.
test_secrets_from_env_files_stay_away_from_podman() {
  mkdir -p "$TEST_TMP/etc" "$TEST_TMP/tmp"
  printf 'RUNNER_PAT=ghp_fromfile\nRUNNER_SECRET=fromfile\n' > "$TEST_TMP/etc/gh-runner-krunvm.env"
  chmod 600 "$TEST_TMP/etc/gh-runner-krunvm.env"
  with_timeout 60 env \
    TMPDIR="$TEST_TMP/tmp" \
    ORCHESTRATOR_PATH="$TEST_TMP/etc" \
    RUNNER_PRINCIPAL=o/r \
    ORCHESTRATOR_RUNTIME=podman \
      "$REPO_ROOTDIR/orchestrator.sh" -v -n 1 -- -r 1 \
        > "$TEST_TMP/stdout" 2> "$TEST_TMP/stderr" \
          || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_eq "ghp_fromfile" "$(cat "$TEST_TMP/podman.envfile")"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.environ")" "podman should not inherit secrets"
}

test_secrets_from_environment_win_over_env_files() {
  mkdir -p "$TEST_TMP/etc"
  printf 'RUNNER_PAT=ghp_fromfile\n' > "$TEST_TMP/etc/gh-runner-krunvm.env"
  chmod 600 "$TEST_TMP/etc/gh-runner-krunvm.env"
  run_orchestrator -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_eq "ghp_smokesecret123" "$(cat "$TEST_TMP/podman.envfile")"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.environ")" "podman should not inherit secrets"
}

# Docker secrets: the PAT comes from a file named in the environment, or in an
# env file, and never reaches podman's environment.
test_secrets_from_file_variables_stay_away_from_podman() {
  mkdir -p "$TEST_TMP/etc" "$TEST_TMP/tmp"
  printf 'ghp_fromsecret\n' > "$TEST_TMP/pat"
  with_timeout 60 env \
    TMPDIR="$TEST_TMP/tmp" \
    ORCHESTRATOR_PATH="$TEST_TMP/etc" \
    RUNNER_PAT_FILE="$TEST_TMP/pat" \
    RUNNER_PRINCIPAL=o/r \
    ORCHESTRATOR_RUNTIME=podman \
      "$REPO_ROOTDIR/orchestrator.sh" -v -n 1 -- -r 1 \
        > "$TEST_TMP/stdout" 2> "$TEST_TMP/stderr" \
          || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_eq "ghp_fromsecret" "$(cat "$TEST_TMP/podman.envfile")"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.environ")" "podman should not inherit secrets"
}

test_secrets_from_file_variables_in_env_files() {
  mkdir -p "$TEST_TMP/etc" "$TEST_TMP/tmp"
  printf 'ghp_fromsecret\n' > "$TEST_TMP/etc/pat"
  printf 'RUNNER_PAT_FILE=pat\n' > "$TEST_TMP/etc/gh-runner-krunvm.env"
  with_timeout 60 env \
    TMPDIR="$TEST_TMP/tmp" \
    ORCHESTRATOR_PATH="$TEST_TMP/etc" \
    RUNNER_PRINCIPAL=o/r \
    ORCHESTRATOR_RUNTIME=podman \
      "$REPO_ROOTDIR/orchestrator.sh" -v -n 1 -- -r 1 \
        > "$TEST_TMP/stdout" 2> "$TEST_TMP/stderr" \
          || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_eq "ghp_fromsecret" "$(cat "$TEST_TMP/podman.envfile")"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.environ")" "podman should not inherit secrets"
  assert_not_contains "$TEST_TMP/stderr" "can be read by other users"
}
