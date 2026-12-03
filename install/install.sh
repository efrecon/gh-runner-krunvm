#!/bin/sh

# Download, verify and extract a release of gh-runner-krunvm into a directory.

set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Release to install, e.g. v1.2.0. Empty for the latest stable release
: "${INSTALL_VERSION=""}"

# GitHub project to install from, owner/repo
: "${INSTALL_PROJECT:="efrecon/gh-runner-krunvm"}"

# GitHub host, e.g. github.com or github.example.com
: "${INSTALL_GITHUB:="github.com"}"

# Number of retries of each download on transient errors, 0 to not retry
: "${INSTALL_RETRIES:=3}"

# 1 to download and verify the release, but only log what would change on disk
: "${INSTALL_DRYRUN:=0}"

# 1 to also link the scripts as <prefix>-orchestrator and <prefix>-runner into
# a bin directory, TARGET then defaulting to a data directory
: "${INSTALL_LINK:=0}"

# Prefix of the linked commands, ghr gives ghr-orchestrator and ghr-runner
: "${INSTALL_CMD_PREFIX:="ghr"}"

# Prefix of the data and bin directories when run as root
: "${INSTALL_PREFIX:="/usr/local"}"

# Log level: 0=error, 1=warn, 2=info, 3=debug, 4=trace
: "${INSTALL_VERBOSE:=1}"

# Per-user data directory, from the XDG Base Directory specification
: "${XDG_DATA_HOME:="${HOME}/.local/share"}"

# Per-user executables, the ~/.local/bin of the XDG specification
: "${XDG_BIN_HOME:="${HOME}/.local/bin"}"


# Inline rather than grepped from $0, which is only "sh" when piped from curl.
usage() {
  cat <<EOF
Download, verify and extract a release of $INSTALL_PROJECT into TARGET.
TARGET is created when it does not exist.

Usage: install.sh [-r VERSION] [-i] [-n] [-v] [-h] [--] [TARGET]
  -r VERSION  Release to install, e.g. v1.2.0, the latest stable one by default
  -i          Link the scripts as $INSTALL_CMD_PREFIX-orchestrator and $INSTALL_CMD_PREFIX-runner into
              \$XDG_BIN_HOME, or into \$INSTALL_PREFIX/bin as root. TARGET
              defaults to \$XDG_DATA_HOME/${INSTALL_PROJECT##*/}, or to
              \$INSTALL_PREFIX/share/${INSTALL_PROJECT##*/} as root
  -n          Dry run: download and verify, only log what would change on disk
  -v          Increase verbosity each time repeated
  -h          Show this help
  TARGET      Directory to install into, created when missing, required without -i

From curl: curl -fsSL <url>/install.sh | sh -s -- [OPTIONS] [TARGET]

Environment:
    INSTALL_VERSION=$INSTALL_VERSION
    INSTALL_PROJECT=$INSTALL_PROJECT
    INSTALL_GITHUB=$INSTALL_GITHUB
    INSTALL_RETRIES=$INSTALL_RETRIES
    INSTALL_DRYRUN=$INSTALL_DRYRUN
    INSTALL_LINK=$INSTALL_LINK
    INSTALL_CMD_PREFIX=$INSTALL_CMD_PREFIX
    INSTALL_PREFIX=$INSTALL_PREFIX
    INSTALL_VERBOSE=$INSTALL_VERBOSE
    XDG_DATA_HOME=$XDG_DATA_HOME
    XDG_BIN_HOME=$XDG_BIN_HOME
EOF
  exit "${1:-0}"
}

# No "-" option: getopts ends at a bare "--", and "--foo" must reach usage.
while getopts ":r:invh" opt; do
  case "$opt" in
    r) # Release to install, e.g. v1.2.0, the latest stable one by default
      INSTALL_VERSION=$OPTARG;;
    i) # Link the scripts into a bin directory, TARGET defaults to a data directory
      INSTALL_LINK=1;;
    n) # Dry run: download and verify, only log what would change on disk
      INSTALL_DRYRUN=1;;
    v) # Increase verbosity each time repeated
      INSTALL_VERBOSE=$(( INSTALL_VERBOSE + 1 ));;
    h) # Show this help
      usage 0;;
    *)
      usage 1;;
  esac
done
shift $((OPTIND -1))

# A dry run is only useful when it shows what it would do.
if [ "$INSTALL_DRYRUN" = 1 ] && [ "$INSTALL_VERBOSE" -lt 2 ]; then
  INSTALL_VERBOSE=2
fi


# Poor man's logging on stderr: _log TAG FORMAT [ARG...]
_log() {
  printf '[%s] [%s] [%s] ' \
    "install.sh" \
    "${1:-LOG}" \
    "$(date +'%Y%m%d-%H%M%S')" \
    >&2
  shift
  _log_fmt="$1"
  shift
  # shellcheck disable=SC2059 # the format string comes from the caller
  printf "${_log_fmt}\n" "$@" >&2
  unset _log_fmt
}
trace() { [ "$INSTALL_VERBOSE" -ge 4 ] && _log TRC "$@" || true; }
debug() { [ "$INSTALL_VERBOSE" -ge 3 ] && _log DBG "$@" || true; }
info()  { [ "$INSTALL_VERBOSE" -ge 2 ] && _log NFO "$@" || true; }
warn()  { [ "$INSTALL_VERBOSE" -ge 1 ] && _log WRN "$@" || true; }
error() { _log ERR "$@"; exit 1; }


silent() { "$@" >/dev/null 2>&1 </dev/null; }


# curl retries timeouts, refused connections, 408, 429 and 5xx, not a 404.
run_curl() {
  curl \
    --fail \
    --silent \
    --show-error \
    --location \
    --retry "$INSTALL_RETRIES" \
    --retry-connrefused \
      "$@"
}


cleanup() { rm -rf "${TMPDIR_DL:-}"; }


# Print the tag of the latest stable release. The releases/latest page skips
# drafts and pre-releases, and redirects to the tag page, without the
# rate-limited API.
latest_version() {
  _lv_url=$(run_curl \
              -o /dev/null \
              -w '%{url_effective}' \
              "https://${INSTALL_GITHUB}/${INSTALL_PROJECT}/releases/latest") ||
    error "Cannot reach the releases of %s" "$INSTALL_PROJECT"
  _lv_tag=${_lv_url##*/}
  case "$_lv_tag" in
    v[0-9]*) ;;
    *) error "No release found for %s" "$INSTALL_PROJECT";;
  esac
  printf '%s\n' "$_lv_tag"
  unset _lv_url _lv_tag
}


# Check archive $1 against its line in the SHA256SUMS of the current directory.
# Other lines are ignored, since their files were not downloaded.
checksums_check() {
  _cc_re=$(printf '%s\n' "$1" | sed 's/\./\\./g')

  # Bail out if no sum
  _cc_line=$(grep -E "^[0-9a-f]{64} [ *]${_cc_re}\$" SHA256SUMS) || {
    warn "No checksum for %s in SHA256SUMS" "$1"
    unset _cc_re _cc_line
    return 1
  }

  # Compute sum, compatible with Linux and MacOS runtimes
  if silent command -v sha256sum; then
    printf '%s\n' "$_cc_line" | sha256sum -c - >/dev/null 2>&1
  else
    printf '%s\n' "$_cc_line" | shasum -a 256 -c - >/dev/null 2>&1
  fi || {
    unset _cc_re _cc_line
    return 1
  }
  unset _cc_re _cc_line
}


# Run a command, through sudo when directory $1 is not writable by the user.
# In dry-run mode, only log the command, and warn when it would fail for lack of sudo.
as_root() {
  _ar_dir=$1
  shift
  if ! [ -w "$_ar_dir" ] && ! [ "$(id -u)" = 0 ]; then
    if silent command -v sudo; then
      info "Using sudo to write to %s" "$_ar_dir"
      set -- sudo "$@"
    elif [ "$INSTALL_DRYRUN" = 1 ]; then
      warn "Cannot write to %s, and sudo command not found" "$_ar_dir"
    else
      error "Cannot write to %s, and sudo command not found" "$_ar_dir"
    fi
  fi
  unset _ar_dir
  if [ "$INSTALL_DRYRUN" = 1 ]; then
    info "Dry run, would run: %s" "$*"
  else
    "$@"
  fi
}


# Print the nearest existing ancestor of path $1.
existing_ancestor() {
  _ea_dir=$1
  while [ ! -e "$_ea_dir" ]; do
    case "$_ea_dir" in
      */*)
        _ea_dir=${_ea_dir%/*}
        [ -n "$_ea_dir" ] || _ea_dir=/
        ;;
      *)
        _ea_dir=.;;
    esac
  done
  printf '%s\n' "$_ea_dir"
  unset _ea_dir
}


# Link the scripts of directory $1 as <prefix>-orchestrator and <prefix>-runner
# into bin directory $2.
link_scripts() {
  as_root "$(existing_ancestor "$2")" mkdir -p "$2"
  for _ls_name in orchestrator runner; do
    as_root "$(existing_ancestor "$2")" ln -sf "$1/${_ls_name}.sh" "$2/${INSTALL_CMD_PREFIX}-${_ls_name}"
  done
  [ "$INSTALL_DRYRUN" = 1 ] ||
    info "Linked %s-orchestrator and %s-runner into %s" "$INSTALL_CMD_PREFIX" "$INSTALL_CMD_PREFIX" "$2"
  unset _ls_name
}


# Print the version of the orchestrator linked into bin directory $1. Warn when
# the PATH cannot run it, or finds another command of the same name first.
linked_version() {
  _lnv_cmd=${INSTALL_CMD_PREFIX}-orchestrator
  if ! silent "$_lnv_cmd" -V; then
    warn "Cannot run %s from the PATH, add %s to it" "$_lnv_cmd" "$1"
  elif ! [ "$(command -v "$_lnv_cmd")" = "$1/$_lnv_cmd" ]; then
    warn "%s in the PATH is %s, not %s" "$_lnv_cmd" "$(command -v "$_lnv_cmd")" "$1/$_lnv_cmd"
  fi
  "$1/$_lnv_cmd" -V || error "Cannot run %s" "$1/$_lnv_cmd"
  unset _lnv_cmd
}


main() {
  # When install is on, pick locations. Otherwise, make sure a target directory
  # is provided
  if [ "$INSTALL_LINK" = 1 ]; then
    if [ "$(id -u)" = 0 ]; then
      _m_bindir=$INSTALL_PREFIX/bin
      _m_target=${1:-"$INSTALL_PREFIX/share/${INSTALL_PROJECT##*/}"}
    else
      _m_bindir=$XDG_BIN_HOME
      _m_target=${1:-"$XDG_DATA_HOME/${INSTALL_PROJECT##*/}"}
    fi
  else
    [ "$#" -ge 1 ] || error "No target directory given, e.g. ... | sh -s -- \"\$HOME/gh-runner-krunvm\", or -i"
    _m_target=$1
  fi

  # Relative symlinks would point at the bin directory, and mkdir would take a
  # leading "-" for an option.
  case "$_m_target" in
    /*) ;;
    *) _m_target=$(pwd)/$_m_target;;
  esac

  # Check prerequisites
  [ "$INSTALL_RETRIES" -ge 0 ] 2>/dev/null ||
    error "Invalid number of retries: %s" "$INSTALL_RETRIES"
  silent command -v curl || error "curl command not found"
  silent command -v tar || error "tar command not found"
  silent command -v sha256sum || silent command -v shasum ||
    error "Neither sha256sum nor shasum command found"

  # Determine the version to install, if not specified by the user.
  if [ -z "$INSTALL_VERSION" ]; then
    _m_version=$(latest_version)
    info "Latest release of %s: %s" "$INSTALL_PROJECT" "$_m_version"
  else
    _m_version=v${INSTALL_VERSION#v}
    printf '%s\n' "$_m_version" | grep -qE '^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$' ||
      error "Invalid version: %s, should be vX.Y.Z or vX.Y.Z-suffix" "$INSTALL_VERSION"
  fi

  # Download to a temporary directory and verify the checksum.
  _m_archive=gh-runner-krunvm-${_m_version}.tar.gz
  _m_url=https://${INSTALL_GITHUB}/${INSTALL_PROJECT}/releases/download/${_m_version}
  TMPDIR_DL=$(mktemp -d)
  trap cleanup EXIT
  info "Downloading %s" "$_m_url/$_m_archive"
  run_curl -o "$TMPDIR_DL/$_m_archive" "$_m_url/$_m_archive" ||
    error "Cannot download release %s of %s" "$_m_version" "$INSTALL_PROJECT"
  run_curl -o "$TMPDIR_DL/SHA256SUMS" "$_m_url/SHA256SUMS" ||
    error "Cannot download the checksums of release %s" "$_m_version"
  ( cd "$TMPDIR_DL" && checksums_check "$_m_archive" ) ||
    error "Checksum mismatch for %s, nothing installed" "$_m_archive"
  debug "Checksum verified for %s" "$_m_archive"

  # Create the target directory if it does not exist.
  if [ -e "$_m_target" ]; then
    [ -d "$_m_target" ] || error "%s exists and is not a directory" "$_m_target"
  else
    as_root "$(existing_ancestor "$_m_target")" mkdir -p "$_m_target"
    [ "$INSTALL_DRYRUN" = 1 ] || info "Created directory %s" "$_m_target"
  fi

  # Without --no-same-owner, tar run as root keeps the uid of the CI build. The
  # ancestor stands for a target that a dry run did not create.
  as_root "$(existing_ancestor "$_m_target")" tar \
    -xzf "$TMPDIR_DL/$_m_archive" \
    --strip-components=1 \
    --no-same-owner \
    -C "$_m_target"
  [ "$INSTALL_LINK" = 1 ] && link_scripts "$_m_target" "$_m_bindir"
  if [ "$INSTALL_DRYRUN" = 1 ]; then
    printf '%s\n' "$_m_version"
    unset _m_target _m_version _m_archive _m_url _m_bindir
    return 0
  fi
  info "Installed %s in %s" "$_m_version" "$_m_target"

  # Verify the installation by running the orchestrator script and checking its
  # version. When install mode is on, this will attempt to run it from the PATH.
  if [ "$INSTALL_LINK" = 1 ]; then
    _m_installed=$(linked_version "$_m_bindir")
  else
    _m_installed=$("$_m_target/orchestrator.sh" -V) ||
      error "Cannot run %s/orchestrator.sh" "$_m_target"
  fi
  [ "$_m_installed" = "$_m_version" ] ||
    warn "Installed scripts report version %s, expected %s" "$_m_installed" "$_m_version"

  # Print the installed version for confirmation.
  printf '%s\n' "$_m_installed"
  unset _m_target _m_version _m_archive _m_url _m_bindir _m_installed
}


main "$@"
