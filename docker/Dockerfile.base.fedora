# syntax=docker/dockerfile:1
ARG FEDORA_VERSION=45
FROM fedora:${FEDORA_VERSION}

ARG INSTALL_NAMESPACE=/opt/gh-runner-krunvm

COPY docker/base/*.sh ${INSTALL_NAMESPACE}/bin/
# The modules loaded by docker/base/*.sh, also the paths of images.yml and dev.yml.
COPY lib/common.sh lib/env.sh ${INSTALL_NAMESPACE}/lib/
RUN chmod a+x "${INSTALL_NAMESPACE}/bin/base.sh" \
    && "${INSTALL_NAMESPACE}/bin/base.sh" -dv -l /dev/stdout
COPY docker/base/root/ /
