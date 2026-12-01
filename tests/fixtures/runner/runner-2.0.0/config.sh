#!/bin/sh

# Fake config.sh of the GitHub runner, used by the entrypoint tests. Records its
# arguments in $TEST_TMP/config.log, one line per call, and exits with
# $FAKE_CONFIG_STATUS (default 0).

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

printf '%s\n' "$*" >> "${TEST_TMP:?"TEST_TMP must be set"}/config.log"
exit "${FAKE_CONFIG_STATUS:-0}"
