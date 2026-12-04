#!/bin/sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Resolve the root directory hosting this script to an absolute path, symbolic
# links resolved.
BUILD_ROOTDIR=$(dirname -- "$(readlink -f "$0")")

# Level of verbosity, the higher the more verbose. All messages are sent to the
# stderr.
: "${BUILD_VERBOSE:=0}"

# Where to send logs
: "${BUILD_LOG:=2}"

# Registry hosting the images
: "${BUILD_REGISTRY:="ghcr.io"}"

# Namespace of the images at the registry, defaults to the owner of the
# repository when running in a GitHub workflow.
: "${BUILD_NAMESPACE:="${GITHUB_REPOSITORY_OWNER:-}"}"

# Prefix of the image names. Main images are called <prefix>-<distro> and base
# images <prefix>-base-<distro>.
: "${BUILD_PREFIX:="runner-krunvm"}"

# Space separated list of distributions that images are built for
: "${BUILD_DISTROS:="ubuntu fedora"}"

# Build even if all images already exist
: "${BUILD_FORCE:=0}"

# shellcheck disable=SC1090 # modules are checked on their own
for module in common; do
  . "$BUILD_ROOTDIR/../../../lib/$module.sh"
done

# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_DESCR="Decide if images for a version need to be built, i.e. when a base or main image is missing"

while getopts ":d:fl:n:p:r:vh" opt; do
  case "$opt" in
    d) # Space separated list of distributions to check images for
      BUILD_DISTROS="$OPTARG";;
    f) # Force building, even if all images exist
      BUILD_FORCE=1;;
    l) # Where to send logs
      BUILD_LOG="$OPTARG";;
    n) # Namespace of the images at the registry, e.g. owner of the repository
      BUILD_NAMESPACE="$OPTARG";;
    p) # Prefix of the image names, base images have -base- after the prefix
      BUILD_PREFIX="$OPTARG";;
    r) # Registry hosting the images
      BUILD_REGISTRY="$OPTARG";;
    v) # Increase verbosity, will otherwise log on errors/warnings only
      BUILD_VERBOSE=$((BUILD_VERBOSE+1));;
    h) # Print help and exit
      usage 0 "BUILD";;
    ?)
      usage 1;;
  esac
done
shift $((OPTIND-1))

# Pass logging configuration and level to imported scripts
# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_LOG=$BUILD_LOG KRUNVM_RUNNER_VERBOSE=$BUILD_VERBOSE

# Version of the images to check, i.e. their tag, e.g. v2.338.2
BUILD_VERSION=${1:-}

# Output a variable: as a step output when running in a GitHub workflow, on the
# stdout otherwise, e.g. when run locally.
output() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"
  fi
  printf '%s=%s\n' "$1" "$2"
}

# Succeed when the image passed as an argument exists at the registry, fail
# when it is missing. Exit on other errors (network, rate limiting, server
# errors, etc.), so these do not trigger (and tag) a rebuild. Prefer buildx, and
# fall back to manifest inspect, which also works with podman emulating the
# docker CLI (podman has buildx, but not imagetools), e.g. when run locally.
image_exists() {
  if _err=$(docker buildx imagetools inspect "$1" 2>&1 >/dev/null); then
    return 0
  fi
  case "$_err" in
    *"unrecognized command"* | *"not a docker command"* | *"unknown command"*)
      if _err=$(docker manifest inspect "$1" 2>&1 >/dev/null); then
        return 0
      fi
      ;;
  esac
  # Missing tags are reported as not found or manifest unknown. GHCR answers
  # 403/denied for packages that do not exist (yet), e.g. on the first run in a
  # fork.
  case "$(to_lower "$_err")" in
    *"not found"* | *"manifest unknown"* | *"name unknown"*)
      return 1;;
    *denied* | *403*)
      # Also what a token that cannot read the package gets. Make it visible,
      # as it would otherwise trigger a rebuild at every run.
      warn "Access denied to $1, considering it missing. Check package visibility and token permissions if it exists."
      return 1;;
  esac
  error "Cannot check if $1 exists: $_err"
}

build=false
if is_true "$BUILD_FORCE"; then
  info "Forced build"
  build=true
else
  if [ -z "$BUILD_VERSION" ]; then
    error "No version specified"
  fi
  if [ -z "$BUILD_NAMESPACE" ]; then
    error "No namespace specified, use -n"
  fi
  # Image references must be lowercase, while GitHub logins need not be.
  BUILD_NAMESPACE=$(to_lower "$BUILD_NAMESPACE")
  check_command docker

  # Build as soon as one of the images, base or main, is missing.
  for distro in $BUILD_DISTROS; do
    for name in "${BUILD_PREFIX}-base-${distro}" "${BUILD_PREFIX}-${distro}"; do
      image=${BUILD_REGISTRY}/${BUILD_NAMESPACE}/${name}:${BUILD_VERSION}
      if image_exists "$image"; then
        info "$image already exists"
      else
        info "$image is missing"
        build=true
      fi
    done
  done
fi

output build "$build"
