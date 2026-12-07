#!/usr/bin/env bash
#
# The core test: renders the Nginx configuration of both images across the
# whole environment variable matrix and compares it line by line.
#
# The contract of this image is "the documented variables keep their effect",
# and that is exactly what this checks: the rendered configuration has to be
# identical, except for the lines which were changed deliberately (see
# ACCEPTED_DIFF).

set -o nounset
set -o pipefail

cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
# shellcheck source=lib.sh
. ./lib.sh

OUTDIR="${OUTDIR:-./out}"

# Lines which are allowed to differ from the reference image, as an extended
# regular expression matched against the diff lines ("< ..." / "> ...").
# Written against the released 5.1.0:
#   try_files -404 -> =404 for local persistent resources (typo)
#   _Resources    -> added: nothing below /_Resources/ is passed to PHP
#   try_files     -> added: only existing scripts are passed to PHP
#   deny all      -> added: dot files are denied in static mode as well
#   .well-known   -> added: exempt from the dot file rule in static mode
#   error_log     -> stderr instead of the log file
#   access_log    -> stdout instead of the log file, without buffer
DEFAULT_ACCEPTED_DIFF='^< +try_files \$uri -404;$|^> +try_files \$uri =404;$'
DEFAULT_ACCEPTED_DIFF+='|^> +location ~ \^/_Resources/\.\*\\\.php\$ \{$|^> +return 404;$|^> +\}$'
DEFAULT_ACCEPTED_DIFF+='|^> +deny all;$'
DEFAULT_ACCEPTED_DIFF+='|^> +location ~ \^/\\\.well-known/\.\+ \{$|^> +allow all;$'
DEFAULT_ACCEPTED_DIFF+='|^< error_log /opt/flownative/log/nginx-error\.log [a-z]+;$|^> error_log stderr [a-z]+;$'
DEFAULT_ACCEPTED_DIFF+='|^< +access_log /opt/flownative/log/nginx-access(\.json)?\.log main_(ext|json) buffer=256k flush=5s if=\$status_is_enabled_for_access_log;$'
DEFAULT_ACCEPTED_DIFF+='|^> +access_log /dev/stdout main_(ext|json) if=\$status_is_enabled_for_access_log;$'
ACCEPTED_DIFF="${ACCEPTED_DIFF-${DEFAULT_ACCEPTED_DIFF}}"

# Matrix entries for variables the reference image does not know yet, as an
# extended regular expression matched against their names. Comparing them would
# only show the new feature; they are checked for rendering here, for syntax by
# 2-nginx-t.sh and for their effect by 7-php-resources.sh.
#   entrypoints      -> NGINX_PHP_ENTRY_POINTS, added in 5.2.0
#   basicauth-static -> HTTP Basic Auth in static mode, added in 5.2.0
#   logfiles         -> NGINX_LOG_FILES_ENABLE, added in 6.0.0
DEFAULT_NEW_CASES='^entrypoints|^basicauth-static$|^logfiles'
NEW_CASES="${NEW_CASES-${DEFAULT_NEW_CASES}}"

# ---------------------------------------------------------------------------
# render() - Renders all configurations of an image into a directory
#
render() { # image, outdir
    local image="$1" outdir="$2" name envspec
    mkdir -p "${outdir}"
    while IFS='|' read -r name envspec; do
        [ -z "${name}" ] && continue
        env_to_docker_args "${envspec}"
        # Any argument other than "run" is executed by the entrypoint after
        # initialization -- the configurations have been rendered by then.
        # "nginx -T" prints them with every include resolved; it works the
        # same in both images, which do not necessarily contain a shell.
        docker run --rm "${DOCKER_ARGS[@]}" "${image}" \
            /opt/flownative/nginx/sbin/nginx -T \
                -c /opt/flownative/nginx/etc/nginx.conf -p /opt/flownative/nginx/etc \
            >"${outdir}/${name}.conf" 2>"${outdir}/${name}.stderr"
        printf '.'
    done <<<"${MATRIX}"
    printf '\n'
}

# ---------------------------------------------------------------------------
# clean() - Removes everything from the stream which is not configuration
#
# The entrypoint logs to /dev/stdout via info(), and so does its banner; both
# end up in the same stream as the configuration. Comments are removed as well,
# so that changing a comment does not add noise to the comparison, and so is
# the indentation, which carries no meaning for Nginx.
#
clean() {
    grep -v '^\[info\]' "$1" \
        | sed -e 's/\x1b\[[0-9;]*m//g' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' \
        | grep -vE '^#' \
        | grep -v '^$' \
        | grep -vE 'Flownative|handcrafted|www\.flownative\.com|^NGINX$'
}

heading "Rendering configurations: ${REFERENCE_IMAGE}"
require_image "${REFERENCE_IMAGE}" || exit 1
render "${REFERENCE_IMAGE}" "${OUTDIR}/reference"

heading "Rendering configurations: ${CANDIDATE_IMAGE}"
require_image "${CANDIDATE_IMAGE}" || exit 1
render "${CANDIDATE_IMAGE}" "${OUTDIR}/candidate"

heading "Comparison"

unexpected=0
while IFS='|' read -r name _; do
    [ -z "${name}" ] && continue
    ref="${OUTDIR}/reference/${name}.conf"
    cand="${OUTDIR}/candidate/${name}.conf"

    # Did rendering succeed at all? Check the filtered content: if the
    # entrypoint aborts, the file still holds the banner and the [info] lines,
    # but no configuration.
    if [ ! -s "${cand}" ] || [ -z "$(clean "${cand}")" ]; then
        fail "${name}" "candidate does not render: $(tail -1 "${OUTDIR}/candidate/${name}.stderr")"
        continue
    fi
    if [ -n "${NEW_CASES}" ] && [[ "${name}" =~ ${NEW_CASES} ]]; then
        pass "${name}" "renders (not known to the reference)"
        continue
    fi
    if [ ! -s "${ref}" ] || [ -z "$(clean "${ref}")" ]; then
        # The reference may be broken -- up to 5.0.1 it aborts in static mode
        # with "underScoresInHeadersDirective: unbound variable".
        pass "${name}" "only the candidate renders (reference aborts)"
        continue
    fi

    diff_out=$(diff <(clean "${ref}") <(clean "${cand}") | grep -E '^[<>]' || true)
    if [ -n "${ACCEPTED_DIFF}" ]; then
        unexpected_lines=$(grep -vE "${ACCEPTED_DIFF}" <<<"${diff_out}" | grep -E '^[<>]' || true)
    else
        unexpected_lines="${diff_out}"
    fi

    if [ -z "${diff_out}" ]; then
        pass "${name}" "identical"
    elif [ -z "${unexpected_lines}" ]; then
        pass "${name}" "$(grep -c '^[<>]' <<<"${diff_out}") expected difference(s)"
    else
        fail "${name}" "unexpected difference:"
        sed 's/^/         /' <<<"${unexpected_lines}"
        unexpected=$((unexpected + 1))
    fi
done <<<"${MATRIX}"

heading "Result"
echo "  Unexpected differences: ${unexpected}"
echo "  Raw data below: ${OUTDIR}/"
exit "${FAILS}"
