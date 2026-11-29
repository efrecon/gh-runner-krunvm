#!/bin/sh

# Run the test suites. Usage:
#   tests/run.sh                 # all suites (unit, then smoke)
#   tests/run.sh unit            # one suite (a directory under tests/)
#   tests/run.sh tests/smoke/runner.sh [...]   # specific files
#
# Every test file defines functions named test_*. Each function is run in its
# own subshell, with a fresh temporary directory in $TEST_TMP and the fake
# microVM runtime (tests/fixtures/bin) first in the PATH.

set -u

TESTS_ROOTDIR=$( cd -P -- "$(dirname -- "$0")" && pwd -P )
REPO_ROOTDIR=$( dirname -- "$TESTS_ROOTDIR" )
export TESTS_ROOTDIR REPO_ROOTDIR

[ "$#" = 0 ] && set -- unit smoke

files=
for arg; do
  if [ -d "$TESTS_ROOTDIR/$arg" ]; then
    for f in "$TESTS_ROOTDIR/$arg"/*.sh; do
      [ -f "$f" ] && files="$files $f"
    done
  elif [ -f "$arg" ]; then
    files="$files $(cd -P -- "$(dirname -- "$arg")" && pwd -P)/$(basename -- "$arg")"
  else
    printf 'Unknown suite or file: %s\n' "$arg" >&2
    exit 2
  fi
done

total=0
failed=0
for file in $files; do
  name=${file#"$TESTS_ROOTDIR"/}
  for t in $(grep -oE '^test_[A-Za-z0-9_]+\(\)' "$file" | tr -d '()'); do
    total=$((total+1))
    tmpdir=$(cd -P -- "$(mktemp -d)" && pwd -P)
    (
      TEST_TMP=$tmpdir
      PATH="$TESTS_ROOTDIR/fixtures/bin:$PATH"
      KRUNVM_RUNNER_LOG=2
      KRUNVM_RUNNER_VERBOSE=0
      export TEST_TMP PATH KRUNVM_RUNNER_LOG KRUNVM_RUNNER_VERBOSE
      unset RUNNER_PAT RUNNER_ENVIRONMENT RUNNER_RUNTIME FAKE_VM_MODE
      cd "$TEST_TMP" || exit 1
      # shellcheck source=tests/lib.sh
      . "$TESTS_ROOTDIR/lib.sh"
      # shellcheck disable=SC1090 # Test file discovered dynamically
      . "$file"
      "$t"
    ) > "$tmpdir.log" 2>&1
    status=$?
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
  printf '# %d of %d test(s) failed\n' "$failed" "$total"
  exit 1
fi
printf '# all %d test(s) passed\n' "$total"
