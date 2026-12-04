#!/bin/bash
# shellcheck disable=SC1090
# shellcheck disable=SC2046

. "${FLOWNATIVE_LIB_PATH}/log.sh"
. "${FLOWNATIVE_LIB_PATH}/packages.sh"

set -o errexit
set -o nounset
set -o pipefail

export DEBIAN_FRONTEND=noninteractive

# Keep maintainer scripts from starting Nginx during the build:
cat >/usr/sbin/policy-rc.d <<-EOM
	#!/bin/sh
	exit 101
EOM
chmod 0755 /usr/sbin/policy-rc.d

# Nightly builds must contain the latest security fixes, even when the
# upstream Debian image is lagging behind:
apt-get update -qq 1>$(debug_device)
apt-get dist-upgrade -y 1>$(debug_device)

# Packages are needed for the following reasons:
#
# nginx             Nginx web server (includes core modules: SSL, HTTP/2, HTTP/3, realip, etc.)
# nginx-common      Nginx configuration files and common resources
# libnginx-mod-http-headers-more-filter  Add, set, and clear headers in responses
# ca-certificates   Up to date CA certificates for validation
packages_install \
    "nginx=${NGINX_VERSION}" \
    "nginx-common=${NGINX_VERSION}" \
    libnginx-mod-http-headers-more-filter \
    ca-certificates

rm /etc/nginx/sites-available/default
rm /etc/nginx/sites-enabled/default

# The user has to exist before passwd is removed below:
useradd --home-dir "${NGINX_BASE_PATH}" --no-create-home --no-user-group --uid 1000 nginx
groupadd --gid 1000 nginx

# Remove the setuid/setgid bits from all binaries; nothing running as an
# unprivileged user in this container may escalate privileges:
find / -xdev -perm /6000 -type f -exec chmod ug-s {} +

# Remove every package Nginx and the entrypoint do not need at runtime, which
# leaves fewer packages for security scanners to report and for an attacker
# to use. diffutils must stay because dpkg requires diff.
#
# These go through apt first, while Perl is still there, because the
# maintainer scripts of some of them need it:
apt-get purge -y --allow-remove-essential \
    mount login ncurses-bin hostname \
    util-linux bsdutils sysvinit-utils \
    passwd login.defs libpam-modules libpam-modules-bin libpam-runtime libpam0g \
    1>$(debug_device)
apt-get autoremove -y 1>$(debug_device)

# Perl comes next, because the maintainer scripts above need it:
apt-get purge -y --allow-remove-essential perl-base 1>$(debug_device)

# apt would remove Nginx along with these: Debian's nginx package depends on
# iproute2 for its systemd unit, nginx-common and iproute2 depend on debconf,
# and ca-certificates depends on openssl for updating the certificates, which
# never happens at runtime. dpkg removes them without their dependents, and
# apt itself goes the same way. Of coreutils, only who, users and pinky need
# libsystemd0. The libraries at the end are left without any package using
# them. No more packages can be installed after this.
dpkg --purge --force-depends --force-remove-essential \
    iproute2 libbpf1 libelf1t64 libmnl0 libxtables12 libcap2-bin libtirpc3t64 libtirpc-common \
    libgssapi-krb5-2 libkrb5-3 libk5crypto3 libkrb5support0 libkeyutils1 libcom-err2 libdb5.3t64 \
    openssl openssl-provider-legacy \
    debconf libdebconfclient0 \
    apt libapt-pkg7.0 sqv debian-archive-keyring init-system-helpers \
    libsystemd0 libudev1 libseccomp2 liblz4-1 libxxhash0 libstdc++6 libhogweed6t64 libnettle8t64 \
    libaudit-common libsemanage-common \
    1>$(debug_device)
rm -f /usr/sbin/policy-rc.d

packages_remove_docs_and_caches 1>$(debug_device)
rm -rf \
    /var/cache/* \
    /var/log/*

mkdir -p \
    "${NGINX_BASE_PATH}/cache/application" \
    "${NGINX_BASE_PATH}/cache/resources" \
    "${NGINX_BASE_PATH}/etc" \
    "${NGINX_BASE_PATH}/modules" \
    "${NGINX_BASE_PATH}/sbin" \
    "${NGINX_BASE_PATH}/tmp"

mv /etc/nginx/* "${NGINX_BASE_PATH}/etc/"
mv /usr/sbin/nginx "${NGINX_BASE_PATH}/sbin/"
mv /usr/lib/nginx/modules/* "${NGINX_BASE_PATH}/modules/"

chown -R nginx:nginx "${NGINX_BASE_PATH}"
chmod -R g+rwX "${NGINX_BASE_PATH}"
chmod 664 "${NGINX_BASE_PATH}"/etc/*.conf

chmod -R g+rwX "${NGINX_BASE_PATH}"

chown -R nginx:nginx \
    "${NGINX_BASE_PATH}/cache" \
    "${NGINX_BASE_PATH}/tmp"

# Nginx writes its log files here only if NGINX_LOG_FILES_ENABLE is set:
mkdir -p "${FLOWNATIVE_LOG_PATH}"
chown nginx:nginx "${FLOWNATIVE_LOG_PATH}"

# Nginx will try to access /var/log/nginx once, before even reading its
# configuration file. This results in a "permission denied" error, if
# Nginx does not have access to the default directory. Therefore we
# create it, but don't use it:
mkdir  -p /var/log/nginx
chown -R nginx:nginx /var/log/nginx
chmod -R g+rwX /var/log/nginx
chown -R nginx:nginx /usr/share/nginx

# For backwards-compatibility, create the /application/Web directory:
mkdir  -p /application/Web
chown -R root:root /application/Web
chmod -R g+rwX /application/Web
