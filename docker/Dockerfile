# syntax=docker/dockerfile:1
# Registry and namespace of the base image, so forks can build on their own.
ARG BASE_REGISTRY=ghcr.io
ARG BASE_NAMESPACE=efrecon
ARG VERSION=main
ARG DISTRO=fedora
FROM ${BASE_REGISTRY}/${BASE_NAMESPACE}/runner-krunvm-base-${DISTRO}:${VERSION}

ARG INSTALL_VERSION=latest
ARG INSTALL_NAMESPACE=/opt/gh-runner-krunvm

COPY docker/runner/*.sh ${INSTALL_NAMESPACE}/bin/
# The modules loaded by docker/runner/*.sh, keep in sync with the paths in
# images.yml. Redundant with the base image, but more standalone.
COPY lib/common.sh lib/env.sh ${INSTALL_NAMESPACE}/lib/
RUN chmod a+x ${INSTALL_NAMESPACE}/bin/*.sh \
    && "${INSTALL_NAMESPACE}/bin/install.sh" -v

# Exec form does not substitute variables, so the path is written out. It must
# match the default of INSTALL_NAMESPACE, as used by runner.sh.
ENTRYPOINT ["/opt/gh-runner-krunvm/bin/entrypoint.sh"]
CMD ["./bin/Runner.Listener", "run", "--startuptype", "service"]