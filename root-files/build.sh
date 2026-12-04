#!/bin/bash
#
# Installs Nginx and assembles the root file system of the image in /rootfs.
#
# This runs in a Debian build stage. The image itself only receives /rootfs:
# the files of the packages Nginx needs at runtime, the dpkg database entries
# of exactly these packages, so that security scanners see what is inside,
# and the entrypoint. It contains no shell, no package manager and no other
# tools.

set -o errexit
set -o nounset
set -o pipefail

export DEBIAN_FRONTEND=noninteractive

# Keep maintainer scripts from starting Nginx during the build:
printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
chmod 0755 /usr/sbin/policy-rc.d

# Nightly builds must contain the latest security fixes, even when the
# upstream Debian image is lagging behind:
apt-get update -qq
apt-get dist-upgrade -y -qq >/dev/null

# Packages are needed for the following reasons:
#
# nginx             Nginx web server (includes core modules: SSL, HTTP/2, HTTP/3, realip, etc.)
# nginx-common      Nginx configuration files and common resources
# libnginx-mod-http-headers-more-filter  Add, set, and clear headers in responses
# ca-certificates   Up to date CA certificates for validation
# tzdata            Time zone data, for TZ
apt-get install -y -qq --no-install-recommends \
    "nginx=${NGINX_VERSION}" \
    "nginx-common=${NGINX_VERSION}" \
    libnginx-mod-http-headers-more-filter \
    ca-certificates \
    tzdata \
    >/dev/null

# -----------------------------------------------------------------------------
# Lay out Nginx below NGINX_BASE_PATH

useradd --home-dir "${NGINX_BASE_PATH}" --no-create-home --no-user-group --uid 1000 nginx
groupadd --gid 1000 nginx

rm /etc/nginx/sites-available/default
rm /etc/nginx/sites-enabled/default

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

# Nginx writes its log files here only if NGINX_LOG_FILES_ENABLE is set:
mkdir -p "${FLOWNATIVE_LOG_PATH}"
chown nginx:nginx "${FLOWNATIVE_LOG_PATH}"

# Nginx will try to access /var/log/nginx once, before even reading its
# configuration file. This results in a "permission denied" error, if
# Nginx does not have access to the default directory. Therefore we
# create it, but don't use it:
mkdir -p /var/log/nginx
chown -R nginx:nginx /var/log/nginx
chmod -R g+rwX /var/log/nginx
chown -R nginx:nginx /usr/share/nginx

# For backwards-compatibility, create the /application/Web directory:
mkdir -p /application/Web
chmod -R g+rwX /application/Web

# -----------------------------------------------------------------------------
# Assemble /rootfs

# The packages whose files end up in the image: Nginx, its data, and every
# package providing a library Nginx or its modules load. glibc loads
# libgcc_s at runtime, which ldd does not show.
packages="nginx nginx-common libnginx-mod-http-headers-more-filter ca-certificates tzdata base-files libgcc-s1"
for library in $(ldd "${NGINX_BASE_PATH}/sbin/nginx" "${NGINX_BASE_PATH}"/modules/*.so | awk '$2 == "=>" && $3 ~ /^\// { print $3 } $1 ~ /^\/.*ld-linux/ { print $1 }' | sort -u); do
    package=$(dpkg -S "$(readlink -f "${library}")" 2>/dev/null || dpkg -S "${library}")
    packages+=" ${package%%:*}"
done
packages=$(tr ' ' '\n' <<<"${packages}" | sort -u | tr '\n' ' ')
echo "Packages in the image: ${packages}"

mkdir -p /rootfs/tmp /rootfs/var/lib/dpkg/info
chmod 1777 /rootfs/tmp

# Debian merges /bin, /lib and /sbin into /usr; the dynamic loader is found
# through these links:
for link in /bin /lib /lib64 /sbin; do
    [ -L "${link}" ] && cp -a "${link}" /rootfs/
done

for package in ${packages}; do
    dpkg -L "${package}" | while read -r file; do
        [ -d "${file}" ] && [ ! -L "${file}" ] && continue
        [ -e "${file}" ] || [ -L "${file}" ] || continue
        [[ "${file}" =~ ^/usr/share/(doc|man|info|lintian|locale)/ && ! "${file}" =~ /copyright$ ]] && continue
        cp -a --parents "${file}" /rootfs/
    done
    cp -a /var/lib/dpkg/info/"${package}".* /var/lib/dpkg/info/"${package}":*.* /rootfs/var/lib/dpkg/info/ 2>/dev/null || true
done

# The status database lists exactly the packages copied above:
awk -v packages=" ${packages} " '
    BEGIN { RS = ""; ORS = "\n\n" }
    { split($0, lines, "\n"); sub(/^Package: /, "", lines[1]) }
    index(packages, " " lines[1] " ") { print }
' /var/lib/dpkg/status >/rootfs/var/lib/dpkg/status

cp -a --parents \
    /etc/passwd /etc/group /etc/nsswitch.conf \
    /etc/ssl/certs \
    /opt/flownative \
    /var/log/nginx \
    /application \
    /rootfs/

cp -a /entrypoint /rootfs/entrypoint

# Nothing running in this container may escalate privileges:
find /rootfs -xdev -perm /6000 -type f -exec chmod ug-s {} +

# Fail the build if Nginx cannot start in the assembled file system:
chroot /rootfs "${NGINX_BASE_PATH}/sbin/nginx" -V
