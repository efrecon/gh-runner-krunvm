#!/bin/sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Resolve the root directory hosting this script to an absolute path, symbolic
# links resolved.
MACOS_ROOTDIR=$(dirname -- "$(readlink -f "$0")")

# Level of verbosity, the higher the more verbose. All messages are sent to the
# stderr.
: "${MACOS_VERBOSE:=0}"

# Where to send logs
: "${MACOS_LOG:=2}"

# Alpine repository with chimerautils, and libxo it depends on. They are only
# in edge/testing, not in the stable releases.
: "${MACOS_TESTING:="https://dl-cdn.alpinelinux.org/alpine/edge/testing"}"

# Location of bash 3.2, as in the docker.io/library/bash:3.2 image.
: "${MACOS_BASH:="/usr/local/bin/bash"}"

# shellcheck disable=SC1090 # modules are checked on their own
for module in common; do
  . "$MACOS_ROOTDIR/../../../lib/$module.sh"
done

# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_DESCR="Turn an Alpine container into a macOS-like environment, and run the tests in it"

while getopts ":b:l:t:vh" opt; do
  case "$opt" in
    b) # Location of bash 3.2
      MACOS_BASH="$OPTARG";;
    l) # Where to send logs
      MACOS_LOG="$OPTARG";;
    t) # Alpine repository with chimerautils
      MACOS_TESTING="$OPTARG";;
    v) # Increase verbosity, will otherwise log on errors/warnings only
      MACOS_VERBOSE=$((MACOS_VERBOSE+1));;
    h) # Print help and exit
      usage 0 "MACOS";;
    ?)
      usage 1;;
  esac
done
shift $((OPTIND-1))

# Pass logging configuration and level to imported scripts
# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_LOG=$MACOS_LOG KRUNVM_RUNNER_VERBOSE=$MACOS_VERBOSE

# Suites or files to test, as for tests/run.sh. Default to the tests of the
# scripts that run on the host, which might be macOS.
[ "$#" = 0 ] && set -- tests/unit/common.sh tests/unit/env.sh tests/unit/microvm.sh tests/unit/install.sh smoke

# This replaces /bin/sh: only in a container, e.g. not on a development host.
[ -f /etc/alpine-release ] || error "Only run this in an Alpine container"
[ -f /.dockerenv ] || [ -f /run/.containerenv ] || error "Only run this in a container"
check_command apk
[ -x "$MACOS_BASH" ] || error "No bash at $MACOS_BASH"
# The symlink to it is relative to /bin otherwise.
MACOS_BASH=$(readlink -f "$MACOS_BASH")

# chimerautils is Chimera Linux's port of the FreeBSD userland, which the macOS
# tools derive from. It has no ps: procps-ng provides one that supports -p, as
# on macOS, so the scripts do not take their busybox fallbacks.
verbose "Installing procps-ng and jq"
apk add --no-cache procps-ng jq >/dev/null
# Only add the testing repository, not the rest of edge: the other dependencies
# of chimerautils come from the release of the container, which edge packages
# would otherwise replace.
verbose "Installing chimerautils from $MACOS_TESTING"
apk add --no-cache -X "$MACOS_TESTING" chimerautils >/dev/null

# As on macOS, sh is bash 3.2, in POSIX mode when called as sh. Remove the sh
# of chimerautils, FreeBSD's.
verbose "Making $MACOS_BASH the shell"
rm -f /usr/lib/chimerautils/bin/sh
ln -sf "$MACOS_BASH" /bin/sh

# chimerautils installs in its own directory: put it first, so busybox remains
# for what it lacks.
PATH=/usr/lib/chimerautils/bin:$PATH
export PATH

printf '# %s\n' "$(sh --version | sed -n 1p)"
cd "$MACOS_ROOTDIR/../../.."
exec sh tests/run.sh "$@"
