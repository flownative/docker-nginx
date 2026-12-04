# -----------------------------------------------------------------------------
# Build envsubst for the target architecture.
#
# This image needs the Go implementation of envsubst, not the GNU one from
# gettext: our templates escape Nginx' own variables as "$$var", which is
# a8m/envsubst syntax that GNU envsubst does not understand.
#
# The stage runs on the build platform and cross-compiles, so no emulation is
# involved.

FROM --platform=$BUILDPLATFORM golang:1-alpine AS envsubst-builder

ARG ENVSUBST_VERSION=v1.4.2
ARG TARGETOS
ARG TARGETARCH

WORKDIR /src
RUN go mod init envsubst-build \
    && go get github.com/a8m/envsubst/cmd/envsubst@${ENVSUBST_VERSION} \
    && CGO_ENABLED=0 GOOS=${TARGETOS} GOARCH=${TARGETARCH} \
       go build -o /out/envsubst github.com/a8m/envsubst/cmd/envsubst

# -----------------------------------------------------------------------------
# The actual image
#
# Built directly on Debian instead of the Flownative base image: that one ships
# Supervisor, syslog-ng and logrotate, and Supervisor pulls in Python. This
# image runs Nginx as the only process and logs to stdout / stderr, so it needs
# none of them. The hardening steps of the base image are repeated in build.sh.

FROM debian:trixie-slim

LABEL org.opencontainers.image.authors="Robert Lemke <robert@flownative.com>"
LABEL org.opencontainers.image.base.name="docker.io/library/debian:trixie-slim"

# -----------------------------------------------------------------------------
# Nginx
# Latest versions: https://packages.debian.org/trixie/nginx

ENV NGINX_VERSION=1.26.3-3+deb13u12

ENV FLOWNATIVE_LIB_PATH=/opt/flownative/lib \
    FLOWNATIVE_LOG_PATH=/opt/flownative/log \
    FLOWNATIVE_LOG_PATH_AND_FILENAME=/dev/stdout \
    NGINX_BASE_PATH=/opt/flownative/nginx \
    LOG_DEBUG=false

COPY --from=harbor.flownative.io/docker/bash-library:1.13.5 /lib $FLOWNATIVE_LIB_PATH
COPY --from=envsubst-builder /out/envsubst /usr/local/bin/envsubst

COPY root-files /
RUN /build.sh && rm /build.sh

EXPOSE 8080

# terminate with SIGQUIT which is handled gracefully by nginx
# contrary to SIGTERM which terminates nginx immediately.
STOPSIGNAL SIGQUIT

USER nginx
ENTRYPOINT ["/entrypoint.sh"]
CMD [ "run" ]
