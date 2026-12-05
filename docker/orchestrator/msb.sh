#!/bin/sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Resolve the root directory hosting this script to an absolute path, symbolic
# links resolved.
MSB_ROOTDIR=$(dirname -- "$(readlink -f "$0")")

# shellcheck disable=SC1090 # modules are checked on their own
for module in common; do
  . "$MSB_ROOTDIR/../lib/$module.sh"
done

# Level of verbosity, the higher the more verbose. All messages are sent to the
# stderr.
: "${MSB_VERBOSE:=0}"

# Where to send logs
: "${MSB_LOG:=2}"

# Release of msb (microsandbox) to install, 0.7.9 or later. Avoid 0.8.2 and
# 0.8.3: they cannot pull images pinned to the digest of a multi-platform index,
# as runners are.
: "${MSB_VERSION:="v0.8.4"}"

# Architecture to install, TARGETARCH is set by BuildKit, e.g. amd64 or arm64.
: "${MSB_ARCH:="${TARGETARCH:-$(uname -m)}"}"

# Directory to install to: msb under bin/, libkrunfw under lib/
: "${MSB_PREFIX:="/opt/microsandbox"}"

# Name of the msb project at GitHub
: "${MSB_PROJECT:="superradcompany/microsandbox"}"

# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_DESCR="Install msb and its libkrunfw, checked against the release checksums"

while getopts ":a:l:p:r:vh" opt; do
  case "$opt" in
    a) # Architecture to install, e.g. amd64, x86_64, arm64 or aarch64
      MSB_ARCH="$OPTARG";;
    l) # Where to send logs
      MSB_LOG="$OPTARG";;
    p) # Directory to install to
      MSB_PREFIX="$OPTARG";;
    r) # Release of msb to install, e.g. v0.8.4
      MSB_VERSION="$OPTARG";;
    v) # Increase verbosity, will otherwise log on errors/warnings only
      MSB_VERBOSE=$((MSB_VERBOSE+1));;
    h) # Print help and exit
      usage 0 "MSB";;
    ?)
      usage 1;;
  esac
done
shift $((OPTIND-1))

# Pass logging configuration and level to imported scripts
# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_LOG=$MSB_LOG KRUNVM_RUNNER_VERBOSE=$MSB_VERBOSE


cleanup() { rm -rf "${MSB_TMPDIR:-}"; }


for cmd in curl sha256sum tar install; do
  check_command "$cmd"
done

# Release bundles are named after the kernel architecture.
case "$MSB_ARCH" in
  amd64|x86_64) MSB_ARCH=x86_64;;
  arm64|aarch64) MSB_ARCH=aarch64;;
  *) error "Unsupported architecture: %s" "$MSB_ARCH";;
esac

MSB_TMPDIR=$(mktemp -d)
trap cleanup EXIT

bundle=microsandbox-linux-$MSB_ARCH.tar.gz
url=https://github.com/$MSB_PROJECT/releases/download/$MSB_VERSION
verbose "Downloading %s from %s" "$bundle" "$url"
curl -fsSL -o "$MSB_TMPDIR/$bundle" "$url/$bundle"
curl -fsSL -o "$MSB_TMPDIR/checksums.sha256" "$url/checksums.sha256"
# Only the line of the bundle, not e.g. of a signature named after it.
( cd "$MSB_TMPDIR" && grep -E "^[0-9a-f]{64} [ *]$(printf %s "$bundle" | sed 's/\./\\./g')\$" checksums.sha256 \
    | sha256sum -c - ) >&"$MSB_LOG" \
  || error "Checksum mismatch, or no checksum, for %s" "$bundle"
tar -C "$MSB_TMPDIR" -xzf "$MSB_TMPDIR/$bundle"

# msb loads libkrunfw.so, which the bundle has under its full version only.
set -- "$MSB_TMPDIR"/libkrunfw.so.*.*.*
if [ "$#" != 1 ] || ! [ -f "$1" ]; then
  error "Expected one libkrunfw in %s" "$bundle"
fi
lib=$(basename "$1")
verbose "Installing msb and %s to %s" "$lib" "$MSB_PREFIX"
install -D -m 755 "$MSB_TMPDIR/msb" "$MSB_PREFIX/bin/msb"
install -D -m 644 "$1" "$MSB_PREFIX/lib/$lib"
ln -sf "$lib" "$MSB_PREFIX/lib/libkrunfw.so"
