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
  assert_eq 1 "$(grep -c '^krumiru-1-' "$TEST_TMP/podman.runs")" "one runner from loop 1"
  assert_eq 1 "$(grep -c '^krumiru-2-' "$TEST_TMP/podman.runs")" "one runner from loop 2"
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
    > "$TEST_TMP/etc/krumiru.env"
  # Options are parsed after the files are read: only the environment sets verbosity.
  ORCHESTRATOR_VERBOSE=1 \
    run_orchestrator -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_contains "$TEST_TMP/stderr" "Reading env file: $TEST_TMP/etc/krumiru.env"
  assert_match "$(cat "$TEST_TMP/podman.runs")" '^FromFile-1-[a-zA-Z0-9]+$'
  assert_contains "$TEST_TMP/podman.log" "example.com/from/file:1"
}

test_env_files_precedence() {
  mkdir -p "$TEST_TMP/etc" "$TEST_TMP/home"
  printf 'ORCHESTRATOR_PREFIX=First\nRUNNER_IMAGE=example.com/first:1\n' \
    > "$TEST_TMP/etc/krumiru.env"
  printf 'ORCHESTRATOR_PREFIX=Second\n' > "$TEST_TMP/home/krumiru.env"
  printf 'ORCHESTRATOR_PREFIX=Hidden\nORCHESTRATOR_PATH=/nowhere\n' > "$TEST_TMP/home/.krumiru.env"
  ORCHESTRATOR_PATH="$TEST_TMP/etc:$TEST_TMP/missing:$TEST_TMP/home" \
    run_orchestrator -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_match "$(cat "$TEST_TMP/podman.runs")" '^Hidden-1-[a-zA-Z0-9]+$'
  assert_contains "$TEST_TMP/podman.log" "example.com/first:1"
}

test_environment_and_options_win_over_env_files() {
  mkdir -p "$TEST_TMP/etc"
  printf 'ORCHESTRATOR_PREFIX=FromFile\nRUNNER_IMAGE=example.com/from/file:1\n' \
    > "$TEST_TMP/etc/krumiru.env"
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
    > "$TEST_TMP/etc/krumiru.env"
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
  printf 'RUNNER_PAT=ghp_fromfile\n' > "$TEST_TMP/etc/krumiru.env"
  chmod 644 "$TEST_TMP/etc/krumiru.env"
  run_orchestrator -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_contains "$TEST_TMP/stderr" "krumiru.env sets RUNNER_PAT and can be read by other users"
}

test_env_files_path_is_not_globbed() {
  mkdir -p "$TEST_TMP/etc"
  printf 'ORCHESTRATOR_PREFIX=FromGlob\n' > "$TEST_TMP/etc/krumiru.env"
  ORCHESTRATOR_PATH="$TEST_TMP/e*" \
    run_orchestrator -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_match "$(cat "$TEST_TMP/podman.runs")" '^krumiru-1-[a-zA-Z0-9]+$'
}

test_secrets_from_environment_stay_away_from_podman() {
  run_orchestrator -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_eq "ghp_smokesecret123" "$(cat "$TEST_TMP/podman.envfile")"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.environ")" "podman should not inherit secrets"
}

# Runs orchestrator.sh by hand, as run_orchestrator sets RUNNER_PAT in the environment.
test_secrets_from_env_files_stay_away_from_podman() {
  mkdir -p "$TEST_TMP/etc" "$TEST_TMP/tmp"
  printf 'RUNNER_PAT=ghp_fromfile\nRUNNER_SECRET=fromfile\n' > "$TEST_TMP/etc/krumiru.env"
  chmod 600 "$TEST_TMP/etc/krumiru.env"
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
  printf 'RUNNER_PAT=ghp_fromfile\n' > "$TEST_TMP/etc/krumiru.env"
  chmod 600 "$TEST_TMP/etc/krumiru.env"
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
  printf 'RUNNER_PAT_FILE=pat\n' > "$TEST_TMP/etc/krumiru.env"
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

# Write the env file of the pool $1 in $TEST_TMP/etc/krumiru.d, with the lines
# passed as the remaining arguments.
pool_file() {
  mkdir -p "$TEST_TMP/etc/krumiru.d"
  _pool=$1; shift
  printf '%s\n' "$@" > "$TEST_TMP/etc/krumiru.d/$_pool.env"
}

# Print the arguments of the podman run of the microVM whose name starts with $1.
run_of() {
  grep -E "^run .*--name $1" "$TEST_TMP/podman.log"
}

test_pools_from_env_files() {
  mkdir -p "$TEST_TMP/etc"
  printf 'ORCHESTRATOR_POOLS="small large"\nRUNNER_MEMORY=2048\n' > "$TEST_TMP/etc/krumiru.env"
  pool_file small ORCHESTRATOR_RUNNERS=2 RUNNER_CPUS=1
  pool_file large RUNNER_CPUS=8 RUNNER_MEMORY=4096 RUNNER_IMAGE=example.com/large:1
  run_orchestrator -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_eq 3 "$(count_lines "$TEST_TMP/podman.runs")"
  assert_eq 1 "$(grep -c '^krumiru-small-1-' "$TEST_TMP/podman.runs")" "one runner from small-1"
  assert_eq 1 "$(grep -c '^krumiru-small-2-' "$TEST_TMP/podman.runs")" "one runner from small-2"
  assert_eq 1 "$(grep -c '^krumiru-large-1-' "$TEST_TMP/podman.runs")" "one runner from large-1"
  # Pools override the env files of the orchestrator, and keep what they do
  # not set from them.
  assert_match "$(run_of krumiru-small-1-)" '--cpus 1 --memory 2048m '
  assert_match "$(run_of krumiru-large-1-)" '--cpus 8 --memory 4096m .* example.com/large:1 '
  assert_match "$(run_of krumiru-small-2-)" ' ghcr.io/efrecon/krumiru-runner-ubuntu:latest '
  # The pool reaches the microVM, for the labels of its runner.
  assert_match "$(cat "$TEST_TMP/podman.pools")" '^krumiru-large-1-[a-zA-Z0-9]+ large$'
  assert_match "$(cat "$TEST_TMP/podman.pools")" '^krumiru-small-2-[a-zA-Z0-9]+ small$'
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.state")" "all microVMs should be removed"
  assert_eq "" "$(ls -A "$TEST_TMP/tmp")" "isolation directory should be removed"
}

test_single_pool_has_no_name() {
  run_orchestrator -n 1 -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_match "$(cat "$TEST_TMP/podman.pools")" '^krumiru-1-[a-zA-Z0-9]+ $'
}

# Options win over the files: -P replaces the pools of the files, -n sets the
# number of runners of every pool.
test_pools_options_win() {
  mkdir -p "$TEST_TMP/etc"
  printf 'ORCHESTRATOR_POOLS=other\n' > "$TEST_TMP/etc/krumiru.env"
  pool_file a ORCHESTRATOR_RUNNERS=3
  pool_file b ORCHESTRATOR_RUNNERS=2
  run_orchestrator -n 1 -P a -P b -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_eq "2" "$(count_lines "$TEST_TMP/podman.runs")"
  assert_eq 1 "$(grep -c '^krumiru-a-1-' "$TEST_TMP/podman.runs")"
  assert_eq 1 "$(grep -c '^krumiru-b-1-' "$TEST_TMP/podman.runs")"
}

# The environment wins over the files of the pools, and runner options win over
# everything.
test_pools_environment_and_runner_options_win() {
  pool_file a RUNNER_MEMORY=4096 RUNNER_CPUS=8
  pool_file b RUNNER_MEMORY=8192
  RUNNER_MEMORY=512 \
    run_orchestrator -P a -P b -- -r 1 -c 3 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_match "$(run_of krumiru-a-1-)" '--cpus 3 --memory 512m '
  assert_match "$(run_of krumiru-b-1-)" '--cpus 3 --memory 512m '
}

test_pool_from_path() {
  printf 'RUNNER_CPUS=6\n' > "$TEST_TMP/gpu.env"
  run_orchestrator -P "$TEST_TMP/gpu.env" -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_match "$(run_of krumiru-gpu-1-)" '--cpus 6 '
}

# A path given with -P is one pool, even when it holds spaces.
test_pool_from_path_with_spaces() {
  mkdir -p "$TEST_TMP/pool configs"
  printf 'RUNNER_CPUS=7\n' > "$TEST_TMP/pool configs/gpu.env"
  run_orchestrator -P "$TEST_TMP/pool configs/gpu.env" -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_match "$(run_of krumiru-gpu-1-)" '--cpus 7 '
  # A leading space is kept too, e.g. in a relative path.
  mkdir -p "$TEST_TMP/ confs"
  printf 'RUNNER_CPUS=5\n' > "$TEST_TMP/ confs/tpu.env"
  ( cd "$TEST_TMP" && run_orchestrator -P " confs/tpu.env" -- -r 1 ) || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_match "$(run_of krumiru-tpu-1-)" '--cpus 5 '
}

# Later directories of ORCHESTRATOR_PATH override earlier ones, as for the env
# files of the orchestrator.
test_pool_files_precedence() {
  mkdir -p "$TEST_TMP/etc2/krumiru.d"
  pool_file a RUNNER_CPUS=4 RUNNER_MEMORY=4096
  printf 'RUNNER_CPUS=5\n' > "$TEST_TMP/etc2/krumiru.d/a.env"
  ORCHESTRATOR_PATH="$TEST_TMP/etc:$TEST_TMP/etc2" \
    run_orchestrator -P a -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_match "$(run_of krumiru-a-1-)" '--cpus 5 --memory 4096m '
}

# The files of the pools set the number of runners, the runtime and RUNNER_
# variables only, not those that the orchestrator sets for the loops.
test_pool_files_cannot_set_orchestrator_variables() {
  pool_file a ORCHESTRATOR_PREFIX=Nope RUNNER_PREFIX=Nope RUNNER_POOL=nope
  run_orchestrator -P a -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_match "$(cat "$TEST_TMP/podman.pools")" '^krumiru-a-1-[a-zA-Z0-9]+ a$'
  assert_contains "$TEST_TMP/stderr" "ORCHESTRATOR_PREFIX does not start with any of"
  # Problems are reported once, not once per loop.
  assert_eq 1 "$(grep -c 'ORCHESTRATOR_PREFIX does not start' "$TEST_TMP/stderr")"
}

test_pool_errors() {
  if run_orchestrator -P missing; then fail "orchestrator.sh should reject a pool without file"; fi
  assert_contains "$TEST_TMP/stderr" "No env file for pool missing"
  if run_orchestrator -P "$TEST_TMP/nofile.env"; then fail "orchestrator.sh should reject a missing pool file"; fi
  assert_contains "$TEST_TMP/stderr" "No env file for pool nofile"
  pool_file Big RUNNER_CPUS=1
  if run_orchestrator -P Big; then fail "orchestrator.sh should reject an invalid pool name"; fi
  assert_contains "$TEST_TMP/stderr" "Invalid pool name 'Big'"
  pool_file a RUNNER_CPUS=1
  if run_orchestrator -P a -P a; then fail "orchestrator.sh should reject a pool given twice"; fi
  assert_contains "$TEST_TMP/stderr" "Pool a is given more than once"
  pool_file zero ORCHESTRATOR_RUNNERS=0
  if run_orchestrator -P a -P zero; then fail "orchestrator.sh should reject a pool without runners"; fi
  assert_contains "$TEST_TMP/stderr" "Number of runners in pool zero must be a positive number"
  if run_orchestrator -P ""; then fail "orchestrator.sh should reject an empty pool"; fi
  assert_contains "$TEST_TMP/stderr" "Invalid pool '' given with -P"
  if run_orchestrator -P "a
b"; then fail "orchestrator.sh should reject a pool spanning lines"; fi
  assert_contains "$TEST_TMP/stderr" "it must not be empty nor span lines"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.runs")" "no loop should start"
}

# A pool can register its runners elsewhere, with a token of its own, which
# never reaches podman.
test_pool_secrets_stay_away_from_podman() {
  mkdir -p "$TEST_TMP/etc" "$TEST_TMP/tmp"
  printf 'RUNNER_PAT=ghp_fromfile\n' > "$TEST_TMP/etc/krumiru.env"
  chmod 600 "$TEST_TMP/etc/krumiru.env"
  pool_file a RUNNER_CPUS=1
  pool_file b RUNNER_PAT=ghp_frompool
  chmod 600 "$TEST_TMP/etc/krumiru.d/b.env"
  with_timeout 60 env \
    TMPDIR="$TEST_TMP/tmp" \
    ORCHESTRATOR_PATH="$TEST_TMP/etc" \
    RUNNER_PRINCIPAL=o/r \
    ORCHESTRATOR_RUNTIME=podman \
      "$REPO_ROOTDIR/orchestrator.sh" -v -P a -P b -- -r 1 \
        > "$TEST_TMP/stdout" 2> "$TEST_TMP/stderr" \
          || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_eq "ghp_fromfile
ghp_frompool" "$(cat "$TEST_TMP/podman.envfile")"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.environ")" "podman should not inherit secrets"
  assert_not_contains "$TEST_TMP/stderr" "can be read by other users"
}

test_warns_on_readable_pool_token_file() {
  pool_file a RUNNER_PAT=ghp_frompool
  chmod 644 "$TEST_TMP/etc/krumiru.d/a.env"
  run_orchestrator -P a -- -r 1 || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_contains "$TEST_TMP/stderr" "a.env sets RUNNER_PAT and can be read by other users"
}

# Pools with different runtimes: each loop uses the runtime of its pool, and
# the microVMs of all runtimes are removed at the end. The msb pool comes last:
# the fake msb writes no token file, which the orchestrator would wait for
# before starting the next loop.
test_pools_with_different_runtimes() {
  mkdir -p "$TEST_TMP/tmp"
  pool_file pod ORCHESTRATOR_RUNTIME=podman
  pool_file vm ORCHESTRATOR_RUNTIME=msb RUNNER_IMAGE=example.com/img:1
  # Left over by an earlier run: removed at the end.
  printf 'krumiru-stale\n' > "$TEST_TMP/msb.state"
  with_timeout 60 env \
    PATH="$TESTS_ROOTDIR/fixtures/msb:$PATH" \
    TMPDIR="$TEST_TMP/tmp" \
    ORCHESTRATOR_PATH="$TEST_TMP/etc" \
    RUNNER_PAT=ghp_smokesecret123 \
    RUNNER_PRINCIPAL=o/r \
    KRUMIRU_RESOLVE_TIMEOUT=1 \
      "$REPO_ROOTDIR/orchestrator.sh" -v -P pod -P vm -- -r 1 \
        > "$TEST_TMP/stdout" 2> "$TEST_TMP/stderr" \
          || { cat "$TEST_TMP/stderr" >&2; fail "orchestrator.sh failed"; }
  assert_match "$(cat "$TEST_TMP/podman.runs")" '^krumiru-pod-1-[a-zA-Z0-9]+$'
  assert_match "$(cat "$TEST_TMP/msb.log")" '^create --name krumiru-vm-1-'
  assert_contains "$TEST_TMP/msb.log" "remove -f krumiru-stale"
  assert_eq 0 "$(count_lines "$TEST_TMP/msb.state")" "all sandboxes should be removed"
  assert_eq 0 "$(count_lines "$TEST_TMP/podman.state")" "all microVMs should be removed"
}
