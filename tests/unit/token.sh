#!/bin/sh

# Unit tests for docker/runner/token.sh, against the fake curl in tests/fixtures/curl.
# Sourced by tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Run token.sh with the fake curl, output in $TEST_TMP/out. token.sh requires
# jq: pass the test when it is not installed, e.g. in Alpine.
run_token() {
  if ! command -v jq >/dev/null 2>&1; then
    printf 'jq not installed, skipping\n' >&2
    exit 0
  fi
  PATH="$TESTS_ROOTDIR/fixtures/curl:$PATH" \
    "$REPO_ROOTDIR/docker/runner/token.sh" -T ghp_secret "$@" > "$TEST_TMP/out"
}

test_token_registration_by_default() {
  run_token -p o/r
  assert_eq "faketoken" "$(cat "$TEST_TMP/out")"
  assert_contains "$TEST_TMP/curl.log" "https://api.github.com/repos/o/r/actions/runners/registration-token"
  assert_contains "$TEST_TMP/curl.log" "Authorization: token ghp_secret"
}

test_token_remove() {
  run_token -k remove -p o/r
  assert_eq "faketoken" "$(cat "$TEST_TMP/out")"
  assert_contains "$TEST_TMP/curl.log" "https://api.github.com/repos/o/r/actions/runners/remove-token"
}

test_token_remove_for_org_and_enterprise() {
  run_token -k remove -s org -p myorg
  assert_contains "$TEST_TMP/curl.log" "https://api.github.com/orgs/myorg/actions/runners/remove-token"
  run_token -k remove -s enterprise -p myent
  assert_contains "$TEST_TMP/curl.log" "https://api.github.com/enterprises/myent/actions/runners/remove-token"
}

test_token_rejects_unknown_kind() {
  if run_token -k other -p o/r 2> "$TEST_TMP/err"; then
    fail "token.sh should reject unknown kinds of tokens"
  fi
  assert_contains "$TEST_TMP/err" "Invalid kind of token"
}

# An answer without a token, e.g. an error, must not print null.
test_token_fails_without_token_in_answer() {
  FAKE_CURL_TOKEN_FIELDS=access_token
  export FAKE_CURL_TOKEN_FIELDS
  if run_token -p o/r; then
    fail "token.sh should fail when the answer has no token"
  fi
  assert_not_contains "$TEST_TMP/out" "null"
}

test_token_fails_on_curl_errors() {
  FAKE_CURL_MODE=fail
  export FAKE_CURL_MODE
  if run_token -p o/r 2>/dev/null; then
    fail "token.sh should fail when curl fails"
  fi
}
