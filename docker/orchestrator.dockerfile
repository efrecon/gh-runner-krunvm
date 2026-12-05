# syntax=docker/dockerfile:1

# Image to run the orchestrator, i.e. the scripts that run on the host, with msb
# to create the microVMs of the runners. It needs the KVM device of the host,
# e.g. docker run --device /dev/kvm, see compose.yml. The base and runner
# dockerfiles build the images that the microVMs boot, not this one.

# Ubuntu release to base the image on, as the runner images. msb needs glibc
# 2.28 or later.
ARG UBUNTU_VERSION=26.04


# Download msb and its libkrunfw, checked against the checksums of the release.
FROM ubuntu:${UBUNTU_VERSION} AS msb

ARG INSTALL_NAMESPACE=/opt/gh-runner-krunvm
# Release of msb to install, see msb.sh. Both reach msb.sh as environment.
ARG MSB_VERSION=v0.8.4
# Set by BuildKit, e.g. amd64 or arm64.
ARG TARGETARCH

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/*

COPY docker/orchestrator/*.sh ${INSTALL_NAMESPACE}/bin/
# The modules loaded by docker/orchestrator/*.sh
COPY lib/common.sh ${INSTALL_NAMESPACE}/lib/
RUN chmod a+x "${INSTALL_NAMESPACE}/bin/msb.sh" \
    && "${INSTALL_NAMESPACE}/bin/msb.sh" -v -p /opt/microsandbox


FROM ubuntu:${UBUNTU_VERSION}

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
