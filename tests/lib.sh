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

# Number of lines in a file, 0 when the file does not exist.
count_lines() {
  if [ -f "$1" ]; then
    wc -l < "$1" | tr -d ' '
  else
    echo 0
  fi
}
