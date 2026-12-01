#!/bin/sh

# Run the tests in a macOS-like container, on Alpine. Usage:
#   tests/macos.sh               # the tests of the scripts that run on the host
#   tests/macos.sh unit [...]    # suites or files, as for tests/run.sh
#
# Arguments are relative to the root of the repository, which is mounted
# read-only in the container. As on macOS, /bin/sh is bash 3.2, which runs in
# POSIX mode when called as sh. The tools are those of chimerautils, Chimera
# Linux's port of the FreeBSD userland, which the macOS tools derive from. This
# is not macOS: the FreeBSD tools are more recent than the macOS ones, ps is
# the one of procps-ng, since chimerautils has none, and the kernel is Linux.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Container runtime to use: docker or podman. Empty for the first available.
MACOS_RUNTIME=${MACOS_RUNTIME:-""}

# Image to run, Alpine-based, with bash 3.2 at /usr/local/bin/bash.
MACOS_IMAGE=${MACOS_IMAGE:-"docker.io/library/bash:3.2"}

# Alpine edge repositories: chimerautils is only in edge/testing.
MACOS_EDGE=${MACOS_EDGE:-"https://dl-cdn.alpinelinux.org/alpine/edge"}

TESTS_ROOTDIR=$( cd -P -- "$(dirname -- "$0")" && pwd -P )
REPO_ROOTDIR=$( dirname -- "$TESTS_ROOTDIR" )

if [ -z "$MACOS_RUNTIME" ]; then
  for _rt in docker podman; do
    if command -v "$_rt" >/dev/null 2>&1; then
      MACOS_RUNTIME=$_rt
      break
    fi
  done
fi
if [ -z "$MACOS_RUNTIME" ]; then
  printf 'Neither docker nor podman found\n' >&2
  exit 1
fi

# Relabel the repository for SELinux with podman, as in CONTRIBUTING.md.
case "$MACOS_RUNTIME" in
  podman) _mount=Z,ro;;
  *) _mount=ro;;
esac

[ "$#" = 0 ] && set -- tests/unit/common.sh tests/unit/microvm.sh smoke

# Run in the container. chimerautils installs in its own directory, put first
# in the PATH, so busybox remains for what it lacks. Remove its sh, FreeBSD's,
# so sh is bash, as /bin/sh. procps-ng provides a ps that supports -p, as on
# macOS, so the scripts do not take their busybox fallbacks.
# shellcheck disable=SC2016 # Expanded in the container
exec "$MACOS_RUNTIME" run --rm \
  -v "${REPO_ROOTDIR}:/src:${_mount}" \
  -w /src \
  -e MACOS_EDGE="$MACOS_EDGE" \
  "$MACOS_IMAGE" \
  sh -c '
    set -eu
    apk add --no-cache \
      -X "$MACOS_EDGE/main" -X "$MACOS_EDGE/community" -X "$MACOS_EDGE/testing" \
      chimerautils procps-ng jq >/dev/null
    rm -f /usr/lib/chimerautils/bin/sh
    ln -sf /usr/local/bin/bash /bin/sh
    PATH=/usr/lib/chimerautils/bin:$PATH
    export PATH
    printf "# %s\n" "$(sh --version | head -n 1)"
    exec sh tests/run.sh "$@"
  ' sh "$@"
