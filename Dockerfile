# syntax=docker/dockerfile:1

# Image to run the orchestrator, i.e. the scripts that run on the host, with msb
# to create the microVMs of the runners. It needs the KVM device of the host,
# e.g. docker run --device /dev/kvm, see compose.yaml. The images under docker/
# are the ones that the microVMs boot, not this one.

# Debian release to base the image on. msb needs glibc 2.28 or later.
ARG DEBIAN_VERSION=bookworm-slim


# Download msb and its libkrunfw, checked against the checksums of the release.
FROM debian:${DEBIAN_VERSION} AS msb

# Release of msb (microsandbox) to install, 0.7.9 or later. Avoid 0.8.2 and
# 0.8.3: they cannot pull images pinned to the digest of a multi-platform index,
# as runners are.
ARG MSB_VERSION=v0.8.4
# Set by BuildKit, e.g. amd64 or arm64.
ARG TARGETARCH

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /tmp/msb
RUN set -eu; \
    case "${TARGETARCH:-$(uname -m)}" in \
      amd64|x86_64) arch=x86_64;; \
      arm64|aarch64) arch=aarch64;; \
      *) echo "Unsupported architecture: ${TARGETARCH:-$(uname -m)}" >&2; exit 1;; \
    esac; \
    bundle=microsandbox-linux-$arch.tar.gz; \
    url=https://github.com/superradcompany/microsandbox/releases/download/$MSB_VERSION; \
    curl -fsSLO "$url/$bundle"; \
    curl -fsSLO "$url/checksums.sha256"; \
    grep -F "  $bundle" checksums.sha256 | sha256sum -c -; \
    tar -xzf "$bundle"; \
    set -- libkrunfw.so.*.*.*; \
    [ "$#" = 1 ] && [ -f "$1" ] || { echo "Expected one libkrunfw in $bundle" >&2; exit 1; }; \
    install -D -m 755 msb /opt/microsandbox/bin/msb; \
    install -D -m 644 "$1" "/opt/microsandbox/lib/$1"; \
    ln -s "$1" /opt/microsandbox/lib/libkrunfw.so


FROM debian:${DEBIAN_VERSION}

# curl and jq are needed by the scripts, ps by the orchestrator, and tini
# forwards signals to it, so that it unregisters the runners when stopped.
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl jq procps tini \
    && rm -rf /var/lib/apt/lists/*

COPY --from=msb /opt/microsandbox /opt/microsandbox
COPY lib/ /opt/gh-runner-krunvm/lib/
COPY orchestrator.sh runner.sh /opt/gh-runner-krunvm/

# Version printed by -V, e.g. v1.2.0, as stamped in releases.
ARG VERSION=dev
RUN sed -i "s/^KRUNVM_RUNNER_VERSION=.*/KRUNVM_RUNNER_VERSION=\"$VERSION\"/" \
      /opt/gh-runner-krunvm/lib/common.sh \
    && grep -qxF "KRUNVM_RUNNER_VERSION=\"$VERSION\"" /opt/gh-runner-krunvm/lib/common.sh

# msb keeps its images, sandboxes and logs in MSB_HOME, apart from its binaries,
# so a volume there keeps the cache of runner images across restarts. msb wants
# this directory private.
RUN mkdir -m 700 /var/lib/microsandbox
ENV PATH=/opt/gh-runner-krunvm:/opt/microsandbox/bin:$PATH \
    MSB_LIBKRUNFW_PATH=/opt/microsandbox/lib/libkrunfw.so \
    MSB_HOME=/var/lib/microsandbox \
    ORCHESTRATOR_RUNTIME=msb
VOLUME /var/lib/microsandbox

# Arguments are options to the orchestrator, then -- and options to the runners.
# Configuration also comes from ORCHESTRATOR_ and RUNNER_ variables, and from
# /etc/gh-runner-krunvm.env. Secrets can come from files, e.g. Docker secrets,
# through RUNNER_PAT_FILE.
ENTRYPOINT ["tini", "--", "orchestrator.sh"]
