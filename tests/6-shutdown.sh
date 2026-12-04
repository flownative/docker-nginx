#!/usr/bin/env bash
#
# Checks that "docker stop" shuts Nginx down gracefully.
#
# STOPSIGNAL is SIGQUIT, and it is delivered to PID 1. The entrypoint replaces
# itself with Nginx, so that is the Nginx master process. If anything else ends
# up as PID 1, it may ignore the signal, and Docker kills the container after
# its timeout; on SIGTERM, Nginx only does a "fast" shutdown and drops open
# connections immediately.
#
# The test therefore keeps a throttled download open during the stop: only a
# graceful shutdown lets it finish.

set -o nounset
set -o pipefail

cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
# shellcheck source=lib.sh
. ./lib.sh

C=sd-test
PORT=18096
SIZE=1500000
DOWNLOAD="${TMPDIR:-/tmp}/nginx-shutdown-test.$$"

cleanup() { docker rm -f "${C}" >/dev/null 2>&1 || true; rm -f "${DOWNLOAD}"; }
trap cleanup EXIT

require_image "${CANDIDATE_IMAGE}" || exit 1

heading "Shutdown: docker stop ends Nginx gracefully"
cleanup

# At 200 KB/s the download takes several seconds, considerably longer than the
# signal needs to reach Nginx. Otherwise the download is done before Nginx
# could drop anything at all.
BLOCK=$(printf 'location = /slow { alias /tmp/slow.bin; limit_rate 200k; }\n' | base64)
docker run -d --name "${C}" -p "${PORT}:8080" \
    -e NGINX_CUSTOM_LOCATION_BLOCK_BASE64="${BLOCK}" \
    "${CANDIDATE_IMAGE}" >/dev/null
slow=$(mktemp -d)
head -c "${SIZE}" /dev/zero >"${slow}/slow.bin"
chmod a+r "${slow}/slow.bin"
docker cp -q "${slow}/slow.bin" "${C}:/tmp/"
rm -rf "${slow}"
wait_for_port "http://localhost:${PORT}/" || fail "port did not come up"

check_equals "Nginx master is PID 1" \
    "$(pid1_name "${C}")" "nginx"

curl -s -o "${DOWNLOAD}" "http://localhost:${PORT}/slow" &
curl_pid=$!
sleep 1

# A generous timeout, so that it does not cut a graceful shutdown short.
# Whether the signal arrived is then shown by the exit code: 137 means Docker
# killed the container.
start=$(date +%s)
docker stop -t 30 "${C}" >/dev/null
elapsed=$(( $(date +%s) - start ))

wait "${curl_pid}"
curl_rc=$?

check_equals "container exits regularly (not killed)" \
    "$(docker inspect -f '{{.State.ExitCode}}' "${C}")" "0"
check_equals "running download is served to the end" \
    "${curl_rc}/$(wc -c < "${DOWNLOAD}" | tr -d ' ')" "0/${SIZE}"
echo "  (docker stop took ${elapsed}s)"

heading "Result"
echo "  Failed: ${FAILS}"
exit "${FAILS}"
