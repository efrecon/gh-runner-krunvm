#!/bin/sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Resolve the root directory hosting this script to an absolute path, symbolic
# links resolved.
RELEASE_ROOTDIR=$(dirname -- "$(readlink -f "$0")")

# Level of verbosity, the higher the more verbose. All messages are sent to the
# stderr.
: "${RELEASE_VERBOSE:=0}"

# Where to send logs
: "${RELEASE_LOG:=2}"

# Directory where to write the archive and its checksums
: "${RELEASE_DIR:="."}"

# Name of the project, prefix of the archive and of its top directory
: "${RELEASE_NAME:="gh-runner-krunvm"}"

# shellcheck disable=SC1090 # modules are checked on their own
for module in common; do
  . "$RELEASE_ROOTDIR/../../../lib/$module.sh"
done

# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_DESCR="Create the release archive of a version, and its SHA256SUMS"

while getopts ":d:l:vh" opt; do
  case "$opt" in
    d) # Directory where to write the archive and its checksums
      RELEASE_DIR="$OPTARG";;
    l) # Where to send logs
      RELEASE_LOG="$OPTARG";;
    v) # Increase verbosity, will otherwise log on errors/warnings only
      RELEASE_VERBOSE=$((RELEASE_VERBOSE+1));;
    h) # Print help and exit
      usage 0 "RELEASE";;
    ?)
      usage 1;;
  esac
done
shift $((OPTIND-1))

# Pass logging configuration and level to imported scripts
# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_LOG=$RELEASE_LOG KRUNVM_RUNNER_VERBOSE=$RELEASE_VERBOSE

# Version to release, i.e. the tag, e.g. v1.2.0
RELEASE_VERSION=${1:-}

# Root of the repository, where the released files are taken from
REPO_ROOTDIR=$(cd -P -- "$RELEASE_ROOTDIR/../../.." && pwd -P)

# Output a variable: as a step output when running in a GitHub workflow, on the
# stdout otherwise, e.g. when run locally.
output() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"
  fi
  printf '%s=%s\n' "$1" "$2"
}

# Print the SHA256 checksums of the files passed as arguments, in the format
# that sha256sum -c and shasum -a 256 -c both check.
checksums() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$@"
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$@"
  else
    error "Neither sha256sum nor shasum found"
  fi
}

cleanup() { rm -rf "${STAGING:-}"; }

[ -z "$RELEASE_VERSION" ] && error "No version specified"
if ! printf %s\\n "$RELEASE_VERSION" |
    grep -qE '^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$'; then
  error "Invalid version: $RELEASE_VERSION, should be vX.Y.Z or vX.Y.Z-suffix"
fi
[ -d "$RELEASE_DIR" ] || error "$RELEASE_DIR is not a directory"
check_command tar

STAGING=$(mktemp -d)
trap cleanup EXIT

top=${RELEASE_NAME}-${RELEASE_VERSION}
mkdir "$STAGING/$top"
cp -p "$REPO_ROOTDIR/LICENSE" "$REPO_ROOTDIR/README.md" \
      "$REPO_ROOTDIR/orchestrator.sh" "$REPO_ROOTDIR/runner.sh" \
      "$STAGING/$top"
cp -Rp "$REPO_ROOTDIR/lib" "$STAGING/$top"

# Stamp the version. Check it was, so a renamed variable cannot ship "dev".
common=$STAGING/$top/lib/common.sh
sed "s/^KRUNVM_RUNNER_VERSION=.*/KRUNVM_RUNNER_VERSION=\"$RELEASE_VERSION\"/" \
  "$common" > "$STAGING/common.sh"
grep -qxF "KRUNVM_RUNNER_VERSION=\"$RELEASE_VERSION\"" "$STAGING/common.sh" ||
  error "Could not stamp version $RELEASE_VERSION in lib/common.sh"
cat "$STAGING/common.sh" > "$common"
debug "Stamped $RELEASE_VERSION in lib/common.sh"

RELEASE_DIR=$(cd -P -- "$RELEASE_DIR" && pwd -P)
archive=${top}.tar.gz
tar -czf "$RELEASE_DIR/$archive" -C "$STAGING" "$top"
info "Created $RELEASE_DIR/$archive"

# From the directory, so SHA256SUMS holds the bare file name.
( cd "$RELEASE_DIR" && checksums "$archive" > SHA256SUMS )
info "Created $RELEASE_DIR/SHA256SUMS"

output archive "$RELEASE_DIR/$archive"
output checksums "$RELEASE_DIR/SHA256SUMS"
