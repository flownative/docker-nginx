# -----------------------------------------------------------------------------
# Latest versions: https://packages.debian.org/trixie/nginx

ARG NGINX_VERSION=1.26.3-3+deb13u12

# -----------------------------------------------------------------------------
# Build the entrypoint for the target architecture.
#
# The stage runs on the build platform and cross-compiles, so no emulation is
# involved.

FROM --platform=$BUILDPLATFORM golang:1-alpine AS entrypoint-builder

ARG TARGETOS
ARG TARGETARCH

WORKDIR /src
COPY entrypoint/go.mod entrypoint/go.sum ./
RUN go mod download
COPY entrypoint/ ./
RUN go test ./... \
    && CGO_ENABLED=0 GOOS=${TARGETOS} GOARCH=${TARGETARCH} \
       go build -trimpath -ldflags="-s -w" -o /out/entrypoint .

# -----------------------------------------------------------------------------
# Install Nginx on Debian and assemble the root file system of the image in
# /rootfs: only the files of the packages Nginx needs at runtime, no shell, no
# package manager and no other tools.

FROM debian:trixie-slim AS rootfs-builder

ARG NGINX_VERSION

ENV FLOWNATIVE_LOG_PATH=/opt/flownative/log \
    NGINX_BASE_PATH=/opt/flownative/nginx

COPY root-files /
COPY --from=entrypoint-builder /out/entrypoint /entrypoint
RUN /build.sh

# -----------------------------------------------------------------------------
# The actual image

FROM scratch

LABEL org.opencontainers.image.authors="Robert Lemke <robert@flownative.com>"

ARG NGINX_VERSION

ENV NGINX_VERSION=${NGINX_VERSION} \
    FLOWNATIVE_LOG_PATH=/opt/flownative/log \
    NGINX_BASE_PATH=/opt/flownative/nginx \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

COPY --from=rootfs-builder /rootfs /

EXPOSE 8080

# terminate with SIGQUIT which is handled gracefully by nginx
# contrary to SIGTERM which terminates nginx immediately.
STOPSIGNAL SIGQUIT

USER nginx
ENTRYPOINT ["/entrypoint"]
CMD [ "run" ]
