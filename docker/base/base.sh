#!/bin/sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi


# Resolve the root directory hosting this script to an absolute path, symbolic
# links resolved.
BASE_ROOTDIR=$(dirname -- "$(readlink -f "$0")")

# shellcheck disable=SC1090 # modules are checked on their own
for module in common env; do
  . "$BASE_ROOTDIR/../lib/$module.sh"
done

# Level of verbosity, the higher the more verbose. All messages are sent to the
# stderr.
: "${BASE_VERBOSE:=0}"

# Should we install the docker CLI?
: "${BASE_DOCKER:=0}"

# Where to send logs
: "${BASE_LOG:=2}"

: "${BASE_USER:=runner}"
: "${BASE_UID:=1001}"
: "${BASE_GROUP:=runner}"
: "${BASE_GID:=121}"


: "${BASE_DOCKER_WRAPPER:="$BASE_ROOTDIR/docker.sh"}"

# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_DESCR="Install a base GitHub runner environment in Fedora"
while getopts ":dl:vh" opt; do
  case "$opt" in
    d) # Install docker
      BASE_DOCKER=1;;
    l) # Where to send logs
      BASE_LOG="$OPTARG";;
    v) # Increase verbosity, will otherwise log on errors/warnings only
      BASE_VERBOSE=$((BASE_VERBOSE+1));;
    h) # Print help and exit
      usage 0 "BASE";;
    ?)
      usage 1;;
  esac
done
shift $((OPTIND-1))

# Pass logging configuration and level to imported scripts
# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_LOG=$BASE_LOG KRUNVM_RUNNER_VERBOSE=$BASE_VERBOSE

BASE_DISTRO=$(get_env /etc/os-release ID | to_lower)

# Update the apt cache and install the packages passed as arguments. This is a
# convenience function to avoid repeating those lines over and over and to
# provide additional logging over those operations.
apt_install() {
  debug "Installing apt packages: $*"
  apt-get update
  apt-get install -y "$@"
}

# Add the dnf repository whose .repo file is at the URL passed as an argument.
# dnf5 (Fedora 41+) has a different config-manager syntax than dnf4.
dnf_add_repo() {
  debug "Adding dnf repository from $1"
  if command -v dnf5 >/dev/null 2>&1; then
    dnf -y install dnf5-plugins
    dnf -y config-manager addrepo --from-repofile="$1"
  else
    dnf -y install 'dnf-command(config-manager)'
    dnf -y config-manager --add-repo "$1"
  fi
}

# TODO: locales?
install_base() {
  verbose "Installing base packages"
  case "$BASE_DISTRO" in
    fedora)
      dnf -y install \
              lsb-release \
              curl \
              tar \
              unzip \
              zip \
              sudo \
              ca-certificates \
              @development-tools \
              git-lfs \
              zlib-devel \
              zstd \
              gettext \
              libcurl-devel \
              iputils \
              jq \
              wget \
              dirmngr \
              openssh-clients \
              python3-pip \
              python3-setuptools \
              python3-virtualenv \
              python3 \
              dumb-init \
              procps \
              nodejs \
              rsync \
              libpq-devel \
              pkg-config \
              podman \
              buildah \
              skopeo
      ;;
    ubuntu)
      apt_install \
              lsb-release \
              curl \
              tar \
              unzip \
              zip \
              sudo \
              ca-certificates \
              build-essential \
              git-lfs \
              zlib1g-dev \
              zstd \
              gettext \
              libcurl4-openssl-dev \
              iputils-ping \
              jq \
              wget \
              dirmngr \
              openssh-client \
              python3-pip \
              python3-setuptools \
              python3-venv \
              python3 \
              dumb-init \
              procps \
              nodejs \
              rsync \
              libpq-dev \
              pkg-config \
              podman \
              buildah \
              skopeo
      ;;
    *)
      error "Unsupported distribution: $BASE_DISTRO";;
  esac
}

install_docker() {
  verbose "Installing docker"
  case "$BASE_DISTRO" in
    fedora)
      dnf_add_repo https://download.docker.com/linux/fedora/docker-ce.repo
      dnf -y install docker-ce-cli docker-buildx-plugin docker-compose-plugin
      ;;
    ubuntu)
      install -m 755 -d /etc/apt/keyrings
      wget -qO- https://download.docker.com/linux/ubuntu/gpg | tee /etc/apt/keyrings/docker.asc > /dev/null
      chmod a+r /etc/apt/keyrings/docker.asc
      # shellcheck disable=SC1091 # os-release of the target system
      echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | tee /etc/apt/sources.list.d/docker.list > /dev/null
      apt_install docker-ce docker-ce-cli containerd.io
      ;;
    *)
      error "Unsupported distribution: $BASE_DISTRO";;
  esac

  # Replace the real docker binary with our wrapper so we will be able to force
  # running containers on the host network.
  docker=$(find_exec docker)
  if [ -z "${docker:-}" ]; then
    error "No docker binary found in PATH"
  fi
  mv -f "$docker" "${docker}.orig"
  verbose "Moved regular docker client to ${docker}.orig, installing wrapper from $BASE_DOCKER_WRAPPER instead"
  mv -f "$BASE_DOCKER_WRAPPER" "$docker"
}

install_gh() {
  verbose "Installing GitHub CLI"
  case "$BASE_DISTRO" in
    fedora)
      dnf_add_repo https://cli.github.com/packages/rpm/gh-cli.repo
      dnf -y install gh
      ;;
    ubuntu)
      install -m 755 -d /etc/apt/keyrings
      wget -qO- https://cli.github.com/packages/githubcli-archive-keyring.gpg | tee /etc/apt/keyrings/githubcli-archive-keyring.gpg > /dev/null
      chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
      echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | tee /etc/apt/sources.list.d/github-cli.list > /dev/null
      apt_install gh
      ;;
    *)
      error "Unsupported distribution: $BASE_DISTRO";;
  esac
}

# Print the tag of the latest release of the GitHub repository $1, read from
# the redirect of its latest release page to avoid API rate limits.
latest_release() {
  _lr_url=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest") || true
  _lr_tag=${_lr_url##*/tag/}
  [ -n "$_lr_tag" ] && [ "$_lr_tag" != "$_lr_url" ] || error "Cannot resolve latest release of $1 from '$_lr_url'"
  printf %s\\n "$_lr_tag"
  unset _lr_url _lr_tag
}

# Fail unless file $1 has SHA-256 $2.
check_sha256() {
  [ -n "$2" ] || error "No SHA-256 to check $1 against"
  printf '%s  %s\n' "$2" "$1" | sha256sum -c - >/dev/null || error "SHA-256 mismatch for $1"
  debug "Verified SHA-256 of $1"
}

install_yq() {
  verbose "Installing yq"
  # Pick the binary for the architecture of the image being built.
  case "$(uname -m)" in
    x86_64) _iy_arch=amd64;;
    aarch64 | arm64) _iy_arch=arm64;;
    armv7l) _iy_arch=arm;;
    *) error "Unsupported architecture for yq: $(uname -m)";;
  esac
  _iy_tag=$(latest_release mikefarah/yq)
  _iy_url=https://github.com/mikefarah/yq/releases/download/$_iy_tag
  _iy_tmp=$(mktemp -d)
  wget -qO "$_iy_tmp/yq" "$_iy_url/yq_linux_${_iy_arch}"
  wget -qO "$_iy_tmp/checksums" "$_iy_url/checksums"
  wget -qO "$_iy_tmp/order" "$_iy_url/checksums_hashes_order"

  # checksums has one column per algorithm, in the order of
  # checksums_hashes_order, after the file name.
  _iy_col=$(grep -nx 'SHA-256' "$_iy_tmp/order" | cut -d: -f1) || true
  [ -n "$_iy_col" ] || error "No SHA-256 in yq checksums"
  _iy_sum=$(grep "^yq_linux_${_iy_arch} " "$_iy_tmp/checksums" | tr -s ' ' | cut -d' ' -f$((_iy_col + 1))) || true
  check_sha256 "$_iy_tmp/yq" "$_iy_sum"

  install -m 755 "$_iy_tmp/yq" /usr/local/bin/yq
  rm -rf "$_iy_tmp"
  unset _iy_arch _iy_tag _iy_url _iy_tmp _iy_col _iy_sum
}

# Install the latest PowerShell from its release tarball: Microsoft's apt and
# rpm repositories only carry x64 packages, while images are also built for arm64.
install_pwsh() {
  verbose "Installing PowerShell"
  case "$(uname -m)" in
    x86_64) _ip_arch=x64;;
    aarch64 | arm64) _ip_arch=arm64;;
    armv7l) _ip_arch=arm32;;
    *) error "Unsupported architecture for PowerShell: $(uname -m)";;
  esac

  # .NET needs ICU, whose Ubuntu package name carries the ICU version.
  case "$BASE_DISTRO" in
    fedora)
      dnf -y install libicu
      ;;
    ubuntu)
      _ip_icu=$(apt-cache pkgnames libicu | grep -E '^libicu[0-9]+$' | sort -V | tail -n 1) || true
      [ -n "$_ip_icu" ] || error "No libicu package found"
      apt_install "$_ip_icu"
      ;;
    *)
      error "Unsupported distribution: $BASE_DISTRO";;
  esac

  _ip_tag=$(latest_release PowerShell/PowerShell)
  _ip_version=${_ip_tag#v}
  _ip_file=powershell-${_ip_version}-linux-${_ip_arch}.tar.gz
  _ip_url=https://github.com/PowerShell/PowerShell/releases/download/$_ip_tag
  debug "Installing PowerShell $_ip_version for $_ip_arch"
  _ip_tmp=$(mktemp -d)
  wget -qO "$_ip_tmp/$_ip_file" "$_ip_url/$_ip_file"
  wget -qO "$_ip_tmp/hashes.sha256" "$_ip_url/hashes.sha256"

  # Lines are "<sha256> *<file>", in UTF-16 with a BOM and CRLF endings: keep
  # the ASCII characters only.
  _ip_sum=$(tr -cd '0-9A-Za-z *._\n-' < "$_ip_tmp/hashes.sha256" | grep -F " *$_ip_file" | cut -d' ' -f1) || true
  check_sha256 "$_ip_tmp/$_ip_file" "$_ip_sum"

  _ip_dir=/opt/microsoft/powershell/${_ip_version%%.*}
  mkdir -p "$_ip_dir"
  tar -xzf "$_ip_tmp/$_ip_file" -C "$_ip_dir"
  chmod a+x "$_ip_dir/pwsh"
  ln -sf "$_ip_dir/pwsh" /usr/bin/pwsh
  rm -rf "$_ip_tmp"
  unset _ip_arch _ip_icu _ip_tag _ip_version _ip_file _ip_url _ip_tmp _ip_sum _ip_dir
}

create_user() {
  verbose "Creating user (${BASE_USER}:${BASE_UID}) and group (${BASE_GROUP}:${BASE_GID})"

  # Name of the "sudo" group - wheel on Fedora, sudo on Ubuntu
  case "$BASE_DISTRO" in
    fedora)
      BASE_SUDO=${BASE_SUDO:-"wheel"}
      ;;
    ubuntu)
      BASE_SUDO=${BASE_SUDO:-"sudo"}
      ;;
    *)
      error "Unsupported distribution: $BASE_DISTRO";;
  esac

  groupadd --gid "$BASE_GID" "$BASE_GROUP"
  useradd \
    --system \
    --create-home \
    --home-dir "/home/$BASE_USER" \
    --uid "$BASE_UID" \
    --gid "$BASE_GID" \
    "$BASE_USER"
  usermod --append --groups "$BASE_SUDO" "$BASE_USER"
  if [ "$BASE_DOCKER" = "1" ]; then
    usermod --append --groups docker "$BASE_USER"
  fi
  printf '%%%s ALL=(ALL) NOPASSWD: ALL\n' "$BASE_SUDO">> /etc/sudoers
}

install_base
[ "$BASE_DOCKER" = "1" ] && install_docker
install_gh
install_yq
install_pwsh
clean_packages

create_user
