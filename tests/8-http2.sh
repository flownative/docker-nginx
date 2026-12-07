#!/usr/bin/env bash
#
# HTTP/2 without TLS (h2c) through NGINX_HTTP2_ENABLE, against the real Beach
# PHP image.
#
# Without TLS there is no ALPN, so Nginx serves HTTP/2 only to clients which
# start with the HTTP/2 preface (prior knowledge), as a gateway with
# appProtocol kubernetes.io/h2c does. Everything else -- the kubelet probes,
# monitoring, a gateway still speaking HTTP/1.1 -- has to keep working on the
# same port. The status server on 8081 stays HTTP/1.x only.

set -o nounset
set -o pipefail

cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
# shellcheck source=lib.sh
. ./lib.sh

CN=h2-nginx
CP=h2-php
CD=h2-default
CS=h2-static
VOL=h2-application
PORT=18095
SPORT=18096
DPORT=18097
STPORT=18098

cleanup() {
    docker rm -f "${CN}" "${CP}" "${CD}" "${CS}" >/dev/null 2>&1 || true
    docker volume rm "${VOL}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

require_image "${CANDIDATE_IMAGE}" || exit 1
require_image "${PHP_IMAGE}" || exit 1

# version_and_code() - Prints "<HTTP version> <status code>" of a request, as
# curl reports them. A connection Nginx closes without an answer is "0 000".
version_and_code() { # curl arguments...
    curl -s -o /dev/null -w '%{http_version} %{http_code}' "$@"
}

heading "HTTP/2 enabled, Flow mode with PHP-FPM (${PHP_IMAGE})"
cleanup
create_application_volume "${VOL}"
docker run --rm -v "${VOL}:/application" --entrypoint sh "${PHP_IMAGE}" \
    -c 'mkdir -p /application/Web && cat > /application/Web/probe.php <<"PHP"
<?php
echo $_SERVER["SERVER_PROTOCOL"], " ", strlen(file_get_contents("php://input"));
PHP'

docker run -d --name "${CN}" -p "${PORT}:8080" -p "${SPORT}:8081" -v "${VOL}:/application" \
    -e NGINX_HTTP2_ENABLE=true "${CANDIDATE_IMAGE}" >/dev/null
docker run -d --name "${CP}" --network "container:${CN}" -v "${VOL}:/application" "${PHP_IMAGE}" >/dev/null 2>&1
wait_for_http "http://localhost:${SPORT}/status" 30 || fail "status port did not come up"
for _ in $(seq 1 30); do
    docker exec "${CN}" bash -c ': </dev/tcp/127.0.0.1/9000' 2>/dev/null && break
    sleep 2
done

URL="http://localhost:${PORT}/probe.php"

echo "  HTTP/1.x clients on 8080:"
check_equals "HTTP/1.1" "$(version_and_code --http1.1 "${URL}")" "1.1 200"
check_equals "HTTP/1.1 reaches PHP as HTTP/1.1" "$(curl -s --http1.1 "${URL}")" "HTTP/1.1 0"
check_equals "HTTP/1.0" "$(version_and_code --http1.0 "${URL}")" "1.1 200"
# The kubelet's httpGet probe: Go's HTTP/1.1 client, one request per connection.
check_equals "probe like the kubelet" \
    "$(version_and_code --http1.1 -A 'kube-probe/1.36' -H 'Connection: close' "${URL}")" "1.1 200"
# Nginx does not implement the upgrade to h2c and answers in HTTP/1.1.
check_equals "HTTP/1.1 with Upgrade: h2c" "$(version_and_code --http2 "${URL}")" "1.1 200"
check_equals "HTTP/1.1 keepalive, two requests" \
    "$(curl -s --http1.1 -o /dev/null -o /dev/null -w '%{num_connects}' "${URL}" "${URL}")" "10"
check_equals "HTTP/1.1 POST body reaches PHP" \
    "$(head -c 2000000 /dev/zero | curl -s --http1.1 --data-binary @- "${URL}")" "HTTP/1.1 2000000"

echo "  HTTP/2 with prior knowledge on 8080:"
check_equals "HTTP/2" "$(version_and_code --http2-prior-knowledge "${URL}")" "2 200"
check_equals "HTTP/2 reaches PHP as HTTP/2.0" "$(curl -s --http2-prior-knowledge "${URL}")" "HTTP/2.0 0"
check_equals "HTTP/2 POST body reaches PHP" \
    "$(head -c 2000000 /dev/zero | curl -s --http2-prior-knowledge --data-binary @- "${URL}")" "HTTP/2.0 2000000"
# Several streams over one connection, as a gateway multiplexes its requests.
streams=$(curl -s --http2-prior-knowledge --parallel --parallel-immediate --parallel-max 10 \
    -w '%{http_version} %{http_code}\n' $(for _ in $(seq 1 10); do printf -- '-o /dev/null %s ' "${URL}"; done))
check_equals "10 parallel HTTP/2 requests" "$(grep -c '^2 200$' <<<"${streams}")" "10"

echo "  Status server on 8081:"
check_equals "status via HTTP/1.1" "$(version_and_code --http1.1 "http://localhost:${SPORT}/status")" "1.1 200"
check_equals "status via HTTP/1.0" "$(version_and_code --http1.0 "http://localhost:${SPORT}/status")" "1.1 200"
check_equals "status does not speak HTTP/2" \
    "$(version_and_code --http2-prior-knowledge "http://localhost:${SPORT}/status")" "0 000"

check_equals "no errors in the Nginx log" \
    "$(docker logs "${CN}" 2>&1 | grep -c -E '\[(error|crit|alert|emerg)\]')" "0"

heading "HTTP/2 enabled, Static mode"
docker run -d --name "${CS}" -p "${STPORT}:8080" -e BEACH_NGINX_MODE=Static \
    -e NGINX_STATIC_ROOT=/usr/share/nginx/html -e NGINX_HTTP2_ENABLE=true "${CANDIDATE_IMAGE}" >/dev/null
# Written before the first request: open_file_cache_errors would make Nginx
# remember a missing file.
docker exec -u 0 "${CS}" sh -c 'mkdir -p /usr/share/nginx/html && echo STATIC-OK > /usr/share/nginx/html/index.html'
wait_for_http "http://localhost:${STPORT}/index.html" 30 || fail "port did not come up"
check_equals "HTTP/1.1" "$(curl -s --http1.1 "http://localhost:${STPORT}/index.html")" "STATIC-OK"
check_equals "HTTP/2" "$(version_and_code --http2-prior-knowledge "http://localhost:${STPORT}/index.html")" "2 200"

heading "HTTP/2 disabled (default)"
docker run -d --name "${CD}" -p "${DPORT}:8080" -e BEACH_NGINX_MODE=Static "${CANDIDATE_IMAGE}" >/dev/null
wait_for_port "http://localhost:${DPORT}/" 30 || fail "port did not come up"
check_equals "HTTP/1.1" "$(version_and_code --http1.1 "http://localhost:${DPORT}/")" "1.1 403"
check_equals "no HTTP/2 without the variable" \
    "$(version_and_code --http2-prior-knowledge "http://localhost:${DPORT}/")" "0 000"

heading "Result"
echo "  Failed: ${FAILS}"
exit "${FAILS}"
