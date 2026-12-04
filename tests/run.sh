#!/bin/sh

# Run the test suites. Usage:
#   tests/run.sh                 # all suites (unit, then smoke)
#   tests/run.sh unit            # one suite (a directory under tests/)
#   tests/run.sh tests/unit      # same, as a path
#   tests/run.sh tests/smoke/runner.sh [...]   # specific files
#
# TESTS_SKIP is a space-separated list of patterns, matched against the
# file:test of every test, e.g. unit/common.sh:test_random_* or *:test_foo,
# to skip, e.g. when they cannot work in an environment. The file is relative to
# tests/, or absolute for files elsewhere.
#
# Every test file defines functions named test_*. Each function is run in its
# own subshell, with a fresh temporary directory in $TEST_TMP and the fake
# microVM runtime (tests/fixtures/bin) first in the PATH.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

set -u

: "${TESTS_SKIP:=""}"

TESTS_ROOTDIR=$( cd -P -- "$(dirname -- "$0")" && pwd -P )
REPO_ROOTDIR=$( dirname -- "$TESTS_ROOTDIR" )
export TESTS_ROOTDIR REPO_ROOTDIR

[ "$#" = 0 ] && set -- unit smoke

# Replace the arguments with the absolute paths of the test files. Positional
# parameters keep paths with spaces intact. The list of the for loop is
# expanded once, so it is safe to modify "$@" while iterating.
for arg; do
  shift
  if [ -d "$TESTS_ROOTDIR/$arg" ]; then
    dir=$TESTS_ROOTDIR/$arg
  elif [ -d "$arg" ]; then
    dir=$(cd -P -- "$arg" && pwd -P)
  elif [ -f "$arg" ]; then
    set -- "$@" "$(cd -P -- "$(dirname -- "$arg")" && pwd -P)/$(basename -- "$arg")"
    continue
  else
    printf 'Unknown suite or file: %s\n' "$arg" >&2
    exit 2
  fi
  for f in "$dir"/*.sh; do
    if [ -f "$f" ]; then set -- "$@" "$f"; fi
  done
done

total=0
failed=0
skipped=0
for file; do
  name=${file#"$TESTS_ROOTDIR"/}
  for t in $(grep -oE '^test_[A-Za-z0-9_]+\(\)' "$file" | tr -d '()'); do
    total=$((total+1))
    skip=0
    set -f; # Patterns are matched below, not expanded against files
    for pattern in $TESTS_SKIP; do
      # shellcheck disable=SC2254 # Pattern on purpose
      case "$name:$t" in
        $pattern) skip=1;;
      esac
    done
    set +f
    if [ "$skip" = 1 ]; then
      skipped=$((skipped+1))
      printf 'ok %d - %s:%s # SKIP\n' "$total" "$name" "$t"
      continue
    fi
    tmpdir=$(cd -P -- "$(mktemp -d)" && pwd -P)
    # Collect the status of the test without stopping. Do not use `if` or `||`
    # for this: they would also disable set -e within the test subshell.
    set +e
    (
      TEST_TMP=$tmpdir
      PATH="$TESTS_ROOTDIR/fixtures/bin:$PATH"
      KRUNVM_RUNNER_LOG=2
      KRUNVM_RUNNER_VERBOSE=0
      # The tests of podman and krunvm also run on macOS, see microvm.sh.
      KRUNVM_RUNNER_OS=Linux
      export TEST_TMP PATH KRUNVM_RUNNER_LOG KRUNVM_RUNNER_VERBOSE KRUNVM_RUNNER_OS
      unset RUNNER_PAT RUNNER_ENVIRONMENT RUNNER_RUNTIME RUNNER_EPHEMERAL FAKE_VM_MODE \
        ORCHESTRATOR_RUNTIME KRUNVM_RUNNER_RUNTIME KRUNVM_RUNNER_MSB_NET \
        KRUNVM_RUNNER_MSB_STOP_TIMEOUT FAKE_MSB_STOP_HANGS FAKE_MSB_EXEC_STATUS FAKE_MSB_ENTRYPOINT_IGNORES_TERM FAKE_MSB_LOGS_STATUS FAKE_MSB_JOB_LAGS FAKE_MSB_JOBS_FAILS FAKE_MSB_LIST_FAILS FAKE_VM_STOP_DELAY FAKE_PODMAN_STOP_STATUS \
        RUNNER_REFRESH RUNNER_KEEP RUNNER_IMAGE FAKE_CURL_MODE FAKE_CURL_DIGEST FAKE_CURL_PROXY FAKE_CURL_TOKEN_FIELDS \
        FAKE_CURL_FAIL_URL FAKE_RUNNER_MODE FAKE_RUNNER_TERM_DELAY FAKE_RUNNER_JOB_FOR FAKE_CONFIG_STATUS \
        FAKE_GITHUB_LATEST FAKE_GITHUB_RELEASES FAKE_GITHUB_FAIL FAKE_REGISTRY_ERROR FAKE_DOCKER_NO_IMAGETOOLS \
        FAKE_GITHUB_DOWNLOADS FAKE_SUDO_UNLOCK \
        INSTALL_VERSION INSTALL_PROJECT INSTALL_GITHUB INSTALL_RETRIES INSTALL_DRYRUN INSTALL_VERBOSE \
        GITHUB_OUTPUT GITHUB_REPOSITORY_OWNER GITHUB_STEP_SUMMARY GITHUB_ACTIONS GITHUB_WORKSPACE
      cd "$TEST_TMP" || exit 1
      # shellcheck source=SCRIPTDIR/lib.sh
      . "$TESTS_ROOTDIR/lib.sh"
      # shellcheck disable=SC1090 # Test file discovered dynamically
      . "$file"
      # Any failing command, not only assertions, fails the test.
      set -e
      "$t"
    ) < /dev/null > "$tmpdir.log" 2>&1
    status=$?
    set -e
    if [ "$status" = 0 ]; then
      printf 'ok %d - %s:%s\n' "$total" "$name" "$t"
    else
      failed=$((failed+1))
      printf 'not ok %d - %s:%s\n' "$total" "$name" "$t"
      sed 's/^/#   /' "$tmpdir.log"
    fi
    rm -rf "$tmpdir" "$tmpdir.log"
  done
done

printf '1..%d\n' "$total"
if [ "$failed" -gt 0 ]; then
  if [ "$skipped" -gt 0 ]; then
    printf '# %d of %d test(s) failed, %d skipped\n' "$failed" "$((total-skipped))" "$skipped"
  else
    printf '# %d of %d test(s) failed\n' "$failed" "$total"
  fi
  exit 1
fi
if [ "$skipped" -gt 0 ]; then
  printf '# all %d test(s) passed, %d skipped\n' "$((total-skipped))" "$skipped"
else
  printf '# all %d test(s) passed\n' "$total"
fi
