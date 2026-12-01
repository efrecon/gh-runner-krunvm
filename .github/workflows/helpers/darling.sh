#!/bin/sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Resolve the root directory hosting this script to an absolute path, symbolic
# links resolved.
DARLING_ROOTDIR=$(dirname -- "$(readlink -f "$0")")

# Level of verbosity, the higher the more verbose. All messages are sent to the
# stderr.
DARLING_VERBOSE=${DARLING_VERBOSE:-0}

# Where to send logs
DARLING_LOG=${DARLING_LOG:-2}

# Project hosting the releases of Darling, owner/repo at github.com
DARLING_PROJECT=${DARLING_PROJECT:-"darlinghq/darling"}

# Packages to install, without the darling- prefix. Only the command line, not
# the GUI.
DARLING_PACKAGES=${DARLING_PACKAGES:-"core system cli cli-gui-common cli-python2-common"}

# Directory where to download and extract the packages. Empty for a temporary
# directory, removed once done.
DARLING_DIR=${DARLING_DIR:-""}

# shellcheck source=SCRIPTDIR/../../../lib/common.sh
. "$DARLING_ROOTDIR/../../../lib/common.sh"

# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_DESCR="Install the command line of Darling, which runs the macOS userland on Linux"

while getopts "d:l:P:p:vh-" opt; do
  case "$opt" in
    d) # Directory where to download and extract the packages
      DARLING_DIR="$OPTARG";;
    l) # Where to send logs
      DARLING_LOG="$OPTARG";;
    P) # Space separated packages to install, without the darling- prefix
      DARLING_PACKAGES="$OPTARG";;
    p) # Project hosting the releases of Darling, owner/repo
      DARLING_PROJECT="$OPTARG";;
    v) # Increase verbosity, will otherwise log on errors/warnings only
      DARLING_VERBOSE=$((DARLING_VERBOSE+1));;
    h) # Print help and exit
      usage 0 "DARLING";;
    ?)
      usage 1;;
  esac
done
shift $((OPTIND-1))

# Pass logging configuration and level to imported scripts
KRUNVM_RUNNER_LOG=$DARLING_LOG
KRUNVM_RUNNER_VERBOSE=$DARLING_VERBOSE

# Release to install, as the first argument, e.g. v0.1.20260608
DARLING_VERSION=${1:-}
[ -z "$DARLING_VERSION" ] && error "No version specified"

check_command gh
check_command unzip
check_command apt-get

# Run the command passed as arguments as root, through sudo when needed.
as_root() {
  if [ "$(id -u)" = 0 ]; then
    "$@"
  else
    sudo "$@"
  fi
}

if [ -z "$DARLING_DIR" ]; then
  DARLING_DIR=$(mktemp -d)
  trap 'rm -rf "$DARLING_DIR"' EXIT
else
  mkdir -p "$DARLING_DIR"
fi

# Darling uses user namespaces, which AppArmor restricts on recent Ubuntu.
if [ -f /proc/sys/kernel/apparmor_restrict_unprivileged_userns ]; then
  verbose "Allowing unprivileged user namespaces"
  as_root sysctl -qw kernel.apparmor_restrict_unprivileged_userns=0
fi

# The packages are in a zip, which name changes between releases.
verbose "Downloading packages of Darling $DARLING_VERSION"
gh release download "$DARLING_VERSION" -R "$DARLING_PROJECT" -p '*debs_*.zip' -D "$DARLING_DIR"
for zip in "$DARLING_DIR"/*debs_*.zip; do
  unzip -q -o -d "$DARLING_DIR" "$zip"
done

# Positional parameters, so paths with spaces stay intact.
set --
for pkg in $DARLING_PACKAGES; do
  deb=$(find "$DARLING_DIR" -name "darling-${pkg}_*.deb" | sed -n 1p)
  [ -z "$deb" ] && error "No package darling-$pkg in Darling $DARLING_VERSION"
  set -- "$@" "$deb"
done
verbose "Installing $*"
as_root apt-get install -y --no-install-recommends "$@"
