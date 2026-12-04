#!/bin/bash
# shellcheck disable=SC1090

set -o errexit
set -o nounset
set -o pipefail

. "${FLOWNATIVE_LIB_PATH}/banner.sh"
. "${FLOWNATIVE_LIB_PATH}/nginx.sh"
. "${FLOWNATIVE_LIB_PATH}/nginx-legacy.sh"

banner_flownative NGINX

eval "$(nginx_env)"
eval "$(nginx_legacy_env)"

nginx_initialize
nginx_legacy_initialize

if [[ "$*" = *"run"* ]]; then
    nginx_start
else
    "$@"
fi
