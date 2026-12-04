#!/bin/sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Resolve the root directory hosting this script to an absolute path, symbolic
# links resolved.
VERSION_ROOTDIR=$(dirname -- "$(readlink -f "$0")")

# Level of verbosity, the higher the more verbose. All messages are sent to the
# stderr.
: "${VERSION_VERBOSE:=0}"

# Where to send logs
: "${VERSION_LOG:=2}"

# GitHub host, e.g. github.com or github.example.com
: "${VERSION_GITHUB:="github.com"}"

# Project to resolve the version of, owner/repo at the GitHub host
: "${VERSION_PROJECT:="actions/runner"}"

# shellcheck disable=SC1090 # modules are checked on their own
for module in common; do
  . "$VERSION_ROOTDIR/../../../lib/$module.sh"
done

# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_DESCR="Resolve the version of a GitHub project to build, and whether it is the latest release"

while getopts ":g:l:p:vh" opt; do
  case "$opt" in
    g) # GitHub host
      VERSION_GITHUB="$OPTARG";;
    l) # Where to send logs
      VERSION_LOG="$OPTARG";;
    p) # Project to resolve the version of, owner/repo
      VERSION_PROJECT="$OPTARG";;
    v) # Increase verbosity, will otherwise log on errors/warnings only
      VERSION_VERBOSE=$((VERSION_VERBOSE+1));;
    h) # Print help and exit
      usage 0 "VERSION";;
    ?)
      usage 1;;
  esac
done
shift $((OPTIND-1))

# Pass logging configuration and level to imported scripts
# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_LOG=$VERSION_LOG KRUNVM_RUNNER_VERBOSE=$VERSION_VERBOSE

# Version requested as the first argument, e.g. v2.338.2 or 2.338.2. Empty for
# the latest release.
VERSION_REQUESTED=${1:-}

# Output a variable: as a step output when running in a GitHub workflow, on the
# stdout otherwise, e.g. when run locally.
output() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"
  fi
  printf '%s=%s\n' "$1" "$2"
}

check_command curl

# Resolve the latest release. Follow the redirect of the releases/latest page to
# the tag page, as in docker/runner/install.sh, instead of using the rate-limited API.
url=$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://${VERSION_GITHUB}/${VERSION_PROJECT}/releases/latest")
newest=${url##*/}
case "$newest" in
  v[0-9]*) ;;
  *) error "Could not resolve latest version of ${VERSION_PROJECT}, got: '$newest'";;
esac
info "Latest version of ${VERSION_PROJECT}: $newest"

# Use the requested version, when one, once it is known to exist.
if [ -n "$VERSION_REQUESTED" ]; then
  version=v${VERSION_REQUESTED#v}
  # In globs, * matches anything, so first reject anything else than digits
  # and dots after the v, then require three dot-separated numbers.
  case "${version#v}" in
    *[!0-9.]* | *..* | .* | *. | *.*.*.*) error "Invalid version: '$VERSION_REQUESTED', expected e.g. v2.338.2";;
  esac
  case "$version" in
    v[0-9]*.[0-9]*.[0-9]*) ;;
    *) error "Invalid version: '$VERSION_REQUESTED', expected e.g. v2.338.2";;
  esac
  if ! curl -fsSL -o /dev/null "https://${VERSION_GITHUB}/${VERSION_PROJECT}/releases/tag/${version}"; then
    error "No release ${version} in ${VERSION_PROJECT}"
  fi
  info "Requested version: $version"
else
  version=$newest
fi

# Whatever version is built, latest is only set when it is the latest release.
latest=false
if [ "$version" = "$newest" ]; then
  latest=true
fi

output version "$version"
output latest "$latest"
