#!/bin/sh

# Test harness helpers. Sourced by tests/run.sh into the subshell of every test,
# before the test file itself. Assertions print a message to stderr and exit the
# (test) subshell with a non-zero status on failure.

# Same readlink -f implementation as in the main scripts. lib/common.sh
# (find_exec) depends on it being defined.
abspath() {
  is_abspath() {
    case "$1" in
      /* | ~*) true;;
      *) false;;
    esac
  }

  if [ -d "$1" ]; then
    ( cd -P -- "$1" && pwd -P )
  elif [ -L "$1" ]; then
    if is_abspath "$(readlink "$1")"; then
      abspath "$(readlink "$1")"
    else
      abspath "$(dirname "$1")/$(readlink "$1")"
    fi
  else
    printf %s\\n "$(abspath "$(dirname "$1")")/$(basename "$1")"
  fi
}

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

# assert_eq <expected> <actual> [message]
assert_eq() {
  [ "$1" = "$2" ] || fail "${3:-values differ}: expected '$1', got '$2'"
}

# assert_ne <unexpected> <actual> [message]
assert_ne() {
  [ "$1" != "$2" ] || fail "${3:-values are equal}: '$2'"
}

# assert_contains <haystack> <needle> [message]. When <haystack> is an existing
# file, its content is searched instead.
assert_contains() {
  if [ -f "$1" ]; then
    grep -qF -- "$2" "$1" || fail "${3:-missing content}: '$2' not found in file $1"
  else
    case "$1" in
      *"$2"*) ;;
      *) fail "${3:-missing content}: '$2' not found in '$1'";;
    esac
  fi
}

# assert_not_contains <haystack> <needle> [message]. Same file logic as above.
assert_not_contains() {
  if [ -f "$1" ]; then
    ! grep -qF -- "$2" "$1" || fail "${3:-unexpected content}: '$2' found in file $1"
  else
    case "$1" in
      *"$2"*) fail "${3:-unexpected content}: '$2' found in '$1'";;
      *) ;;
    esac
  fi
}

# assert_match <string> <extended regex> [message]
assert_match() {
  printf %s\\n "$1" | grep -qE -- "$2" || fail "${3:-no match}: '$1' does not match /$2/"
}

assert_file() {
  [ -f "$1" ] || fail "${2:-file missing}: $1"
}

assert_no_file() {
  [ ! -e "$1" ] || fail "${2:-file should not exist}: $1"
}

# assert_succeeds <cmd> [args...]: run in a subshell, output in $TEST_TMP/out
assert_succeeds() {
  if ! ( "$@" ) >"$TEST_TMP/out" 2>&1; then
    cat "$TEST_TMP/out" >&2
    fail "command failed: $*"
  fi
}

# assert_fails <cmd> [args...]: run in a subshell (error() calls exit), output
# is kept in $TEST_TMP/out for further inspection.
assert_fails() {
  if ( "$@" ) >"$TEST_TMP/out" 2>&1; then
    cat "$TEST_TMP/out" >&2
    fail "command should have failed: $*"
  fi
}

# Print a process and all its descendants, parents first. Same as ps_tree in
# lib/common.sh, but kept here so the harness does not depend on lib/.
proc_tree() {
  printf %s\\n "$1"
  for _child in $(ps -A -o pid,ppid | awk -v pid="$1" '$2 == pid { print $1 }'); do
    proc_tree "$_child"
  done
}

# with_timeout <seconds> <cmd> [args...]: portable replacement for coreutils
# timeout. Run the command in the background and, if it is still running after
# <seconds>, kill it with its whole process tree (e.g. runner loops started by
# the orchestrator, fake podman calls). Returns the status of the command.
with_timeout() {
  _wt_secs=$1; shift
  "$@" &
  _wt_pid=$!
  # Created by the watchdog when the timeout cleanup starts.
  _wt_flag=${TEST_TMP:-${TMPDIR:-/tmp}}/.with_timeout.$$.$_wt_pid
  (
    _wt_elapsed=0
    while [ "$_wt_elapsed" -lt "$_wt_secs" ]; do
      sleep 1
      kill -0 "$_wt_pid" 2>/dev/null || exit 0
      _wt_elapsed=$((_wt_elapsed+1))
    done
    : > "$_wt_flag"
    printf 'TIMEOUT after %ss: %s\n' "$_wt_secs" "$*" >&2
    # Collect the whole tree first, since killing parents re-parents children.
    _wt_tree=$(proc_tree "$_wt_pid")
    # shellcheck disable=SC2086 # We want to expand the list of pids
    kill -TERM $_wt_tree 2>/dev/null || true
    sleep 2
    # shellcheck disable=SC2086 # We want to expand the list of pids
    kill -KILL $_wt_tree 2>/dev/null || true
  ) &
  _wt_watchdog=$!
  _wt_status=0
  wait "$_wt_pid" || _wt_status=$?
  if [ -e "$_wt_flag" ]; then
    # Timeout cleanup has started: the command may have died on TERM while
    # some of its descendants ignore it. Let the watchdog escalate to KILL.
    wait "$_wt_watchdog" 2>/dev/null || true
    rm -f "$_wt_flag"
  else
    # The command ended on its own: cancel the watchdog.
    kill "$_wt_watchdog" 2>/dev/null || true
    wait "$_wt_watchdog" 2>/dev/null || true
  fi
  return "$_wt_status"
}

# Number of lines in a file, 0 when the file does not exist.
count_lines() {
  if [ -f "$1" ]; then
    wc -l < "$1" | tr -d ' '
  else
    echo 0
  fi
}
