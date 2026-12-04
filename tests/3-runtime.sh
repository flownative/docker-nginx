#!/usr/bin/env bash
#
# Really starts the image and fires real requests at it: serving files, the
# status endpoint, headers_more, local persistent resources, logging.

set -o nounset
set -o pipefail

cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
# shellcheck source=lib.sh
. ./lib.sh

C=rt-test
PORT=18080
SPORT=18081

cleanup() { docker rm -f "${C}" >/dev/null 2>&1 || true; }
trap cleanup EXIT

require_image "${CANDIDATE_IMAGE}" || exit 1

# -------------------------------------------------------------- Static mode
heading "Static mode: serves files"
cleanup
docker run -d --name "${C}" -p "${PORT}:8080" -p "${SPORT}:8081" \
    -e BEACH_NGINX_MODE=Static \
    -e NGINX_STATIC_ROOT=/usr/share/nginx/html \
    "${CANDIDATE_IMAGE}" >/dev/null
wait_for_http "http://localhost:${PORT}/" || fail "port did not come up"

check_equals "GET / returns 200" \
    "$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:${PORT}/")" "200"
check_equals "Nginx welcome page is served" \
    "$(curl -s "http://localhost:${PORT}/" | grep -qc 'Welcome to nginx' && echo yes)" "yes"
check_equals "status endpoint on 8081" \
    "$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:${SPORT}/status")" "200"
check_equals "status endpoint: everything else denied" \
    "$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:${SPORT}/foo")" "403"
check_equals "missing dot file is denied" \
    "$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:${PORT}/.env")" "403"
# Up to 5.1.x, the dot file location in static mode had no "deny all", so
# existing files like .env or .git/config were served
docker exec -u 0 "${C}" sh -c 'echo SECRET=1 > /usr/share/nginx/html/.env && mkdir -p /usr/share/nginx/html/.git && echo "[core]" > /usr/share/nginx/html/.git/config'
check_equals "existing dot file is denied" \
    "$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:${PORT}/.env")" "403"
check_equals "file below a dot directory is denied" \
    "$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:${PORT}/.git/config")" "403"
docker exec -u 0 "${C}" sh -c 'mkdir -p /usr/share/nginx/html/.well-known && echo "Contact: mailto:security@example.com" > /usr/share/nginx/html/.well-known/security.txt'
check_equals "file below .well-known is served" \
    "$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:${PORT}/.well-known/security.txt")" "200"
check_equals "missing file below .well-known is not found" \
    "$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:${PORT}/.well-known/missing")" "404"

# ------------------------------------------------------------- headers_more
# None of the shipped configurations uses the module, but customers inject it
# through NGINX_CUSTOM_LOCATION_BLOCK_BASE64. Without this test, a missing or
# unloadable module would only show up at the customer.
heading "headers_more: module works at runtime"
cleanup
BLOCK=$(printf 'location /hm { more_set_headers "X-Test: ok"; return 204; }\n' | base64)
docker run -d --name "${C}" -p "${PORT}:8080" \
    -e NGINX_CUSTOM_LOCATION_BLOCK_BASE64="${BLOCK}" \
    "${CANDIDATE_IMAGE}" >/dev/null
wait_for_http "http://localhost:${PORT}/hm" || fail "port did not come up"
check_equals "more_set_headers sets the header" \
    "$(curl -s -D - -o /dev/null "http://localhost:${PORT}/hm" | grep -ci '^X-Test: ok')" "1"

# ------------------------------------------- Local persistent resources
# Without an asset proxy, GCS bucket or fallback URI, persistent resources are
# served from Web/_Resources/Persistent/. A missing one has to be a plain 404:
# up to 5.1.0, "try_files $uri -404" made Nginx look for a file named
# "Web-404" and log a failed open() for every missing resource.
heading "Local persistent resources"
cleanup
docker run -d --name "${C}" -p "${PORT}:8080" "${CANDIDATE_IMAGE}" >/dev/null
resource=/_Resources/Persistent/0123456789abcdef0123456789abcdef01234567
docker exec -u root "${C}" sh -c "mkdir -p /application/Web${resource} && echo image > /application/Web${resource}/existing.jpg"
wait_for_port "http://localhost:${PORT}/" || fail "port did not come up"

check_equals "existing resource is served" \
    "$(curl -s "http://localhost:${PORT}${resource}/existing.jpg")" "image"
check_equals "missing resource returns 404" \
    "$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:${PORT}${resource}/missing.jpg")" "404"
sleep 1
check_equals "missing resource is not logged as error" \
    "$(docker logs "${C}" 2>&1 | grep -c 'missing.jpg')" "0"

# ------------------------------------------------------------------ Logging
# The access_log directive is only rendered in Flow mode (in static mode,
# NGINX_ACCESS_LOG_ENABLE has never had any effect), and there inside the PHP
# location block. Without PHP-FPM behind it, the request ends in a 502 -- which
# is enough for logging, because the default filter only hides 1xx and 3xx.
#
# Nginx writes the access log to stdout and the error log to stderr, without
# any prefix, so that every JSON line is valid JSON on its own. With
# NGINX_LOG_FILES_ENABLE, it writes the same lines to files as well.
for files in false true; do
    heading "Logging: stream, files ${files}"
    for fmt in default json; do
        cleanup
        docker run -d --name "${C}" -p "${PORT}:8080" \
            -e NGINX_ACCESS_LOG_ENABLE=true \
            -e NGINX_ACCESS_LOG_FORMAT="${fmt}" \
            -e NGINX_LOG_FILES_ENABLE="${files}" \
            "${CANDIDATE_IMAGE}" >/dev/null
        # Nginx only passes existing scripts on, so that the request reaches the
        # missing PHP-FPM. Before the first request, because Nginx caches a
        # missing file (open_file_cache_errors).
        docker exec -u root "${C}" touch /application/Web/index.php
        wait_for_port "http://localhost:${PORT}/" || fail "port did not come up"
        curl -s -o /dev/null "http://localhost:${PORT}/index.php"
        sleep 6  # wait for flush=5s of the file log

        if [ "${fmt}" = "json" ]; then
            logfile=/opt/flownative/log/nginx-access.json.log
            pattern='^\{"msec": .*"request_method": "GET"'
        else
            logfile=/opt/flownative/log/nginx-access.log
            pattern='"GET /index.php HTTP/1.1" 502'
        fi

        check_present "access log (${fmt}) in the stream" \
            "$(docker logs "${C}" 2>/dev/null | grep -cE "${pattern}")"
        check_present "error log in the stream" \
            "$(docker logs "${C}" 2>&1 >/dev/null | grep -c 'connect() failed')"

        if [ "${files}" = "true" ]; then
            # The file a container sharing the log volume reads:
            check_present "access log (${fmt}) in the file" \
                "$(docker exec "${C}" sh -c "grep -cE '${pattern}' ${logfile} 2>/dev/null" || echo 0)"
            check_present "error log in the file" \
                "$(docker exec "${C}" sh -c "grep -c 'connect() failed' /opt/flownative/log/nginx-error.log 2>/dev/null" || echo 0)"
        else
            check_equals "no log files written" \
                "$(docker exec "${C}" sh -c 'ls -A /opt/flownative/log | wc -l')" "0"
        fi
    done
done

heading "Result"
echo "  Failed: ${FAILS}"
exit "${FAILS}"
