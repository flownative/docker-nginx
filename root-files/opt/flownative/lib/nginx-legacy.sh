#!/bin/bash
# shellcheck disable=SC1090

# =======================================================================================
# LIBRARY: NGINX LEGACY
# =======================================================================================

# This library provides full backwards-compatibility to the earlier nginx images
# based on BEACH_* environment variables. In the long run, the functionality found in
# here should be refactored into a cleaner, more universal approach.

# Load helper lib

. "${FLOWNATIVE_LIB_PATH}/validation.sh"
. "${FLOWNATIVE_LIB_PATH}/log.sh"
. "${FLOWNATIVE_LIB_PATH}/nginx.sh"

# ---------------------------------------------------------------------------------------
# nginx_legacy_env() - Load global environment variables for configuring Nginx
#
# @global NGINX_* The NGINX_ environment variables
# @return "export" statements which can be passed to eval()
#
nginx_legacy_env() {
    cat <<"EOF"
export BEACH_APPLICATION_PATH=${BEACH_APPLICATION_PATH:-/application}
export BEACH_APPLICATION_PATH=${BEACH_APPLICATION_PATH%/}
export BEACH_FLOW_BASE_CONTEXT=${BEACH_FLOW_BASE_CONTEXT:-Production}
export BEACH_FLOW_SUB_CONTEXT=${BEACH_FLOW_SUB_CONTEXT:-Instance}
export BEACH_FLOW_CONTEXT=${BEACH_FLOW_BASE_CONTEXT}/Beach/${BEACH_FLOW_SUB_CONTEXT}
if [[ -v FLOW_CONTEXT && ! -z "$FLOW_CONTEXT" ]]; then
    export FLOW_CONTEXT
else
    export FLOW_CONTEXT=${BEACH_FLOW_CONTEXT}
fi

export FLOW_HTTP_TRUSTED_PROXIES=${FLOW_HTTP_TRUSTED_PROXIES:-}
if [ -z "${FLOW_HTTP_TRUSTED_PROXIES}" ]; then
    export FLOW_HTTP_TRUSTED_PROXIES=${BEACH_FLOW_HTTP_TRUSTED_PROXIES:-10.0.0.0/8,127.0.0.1/32,172.16.0.0/12}
fi

export BEACH_GOOGLE_CLOUD_STORAGE_TARGET_BUCKET=${BEACH_GOOGLE_CLOUD_STORAGE_TARGET_BUCKET:-}
if [ -z "${BEACH_GOOGLE_CLOUD_STORAGE_TARGET_BUCKET}" ]; then
    export BEACH_GOOGLE_CLOUD_STORAGE_PUBLIC_BUCKET=${BEACH_GOOGLE_CLOUD_STORAGE_PUBLIC_BUCKET:-}
else
    export BEACH_GOOGLE_CLOUD_STORAGE_PUBLIC_BUCKET=${BEACH_GOOGLE_CLOUD_STORAGE_TARGET_BUCKET}
fi
export BEACH_PERSISTENT_RESOURCES_FALLBACK_BASE_URI=${BEACH_PERSISTENT_RESOURCES_FALLBACK_BASE_URI:-}
export BEACH_PERSISTENT_RESOURCES_BASE_PATH=${BEACH_PERSISTENT_RESOURCES_BASE_PATH:-/_Resources/Persistent/}
export BEACH_ASSET_PROXY_ENDPOINT=${BEACH_ASSET_PROXY_ENDPOINT:-}
export BEACH_ASSET_PROXY_RESOLVER=${BEACH_ASSET_PROXY_RESOLVER:-8.8.8.8}
export BEACH_ASSET_PROXY_ACCESS_KEY=${BEACH_ASSET_PROXY_ACCESS_KEY:-}
export BEACH_PHP_FPM_HOST=${BEACH_PHP_FPM_HOST:-127.0.0.1}
export BEACH_PHP_FPM_PORT=${BEACH_PHP_FPM_PORT:-9000}
export BEACH_NGINX_MODE=${BEACH_NGINX_MODE:-Flow}
export BEACH_NGINX_STATUS_ENABLE=${BEACH_NGINX_STATUS_ENABLE:-true}
export BEACH_NGINX_STATUS_PORT=${BEACH_NGINX_STATUS_PORT:-8081}

export BEACH_NGINX_CUSTOM_METRICS_ENABLE=${BEACH_NGINX_CUSTOM_METRICS_ENABLE:-false}
export BEACH_NGINX_CUSTOM_METRICS_SOURCE_PATH=${BEACH_NGINX_CUSTOM_METRICS_SOURCE_PATH:-/metrics}
export BEACH_NGINX_CUSTOM_METRICS_TARGET_PORT=${BEACH_NGINX_CUSTOM_METRICS_TARGET_PORT:-8082}

export NGINX_CUSTOM_LOCATION_BLOCK_BASE64="${NGINX_CUSTOM_LOCATION_BLOCK_BASE64:-}"
export NGINX_WELL_KNOWN_PHP_PATHS="${NGINX_WELL_KNOWN_PHP_PATHS:-}"
export NGINX_PHP_ENTRY_POINTS="${NGINX_PHP_ENTRY_POINTS:-}"

export BEACH_NGINX_CUSTOM_ERROR_PAGE_TARGET="${BEACH_NGINX_CUSTOM_ERROR_PAGE_TARGET:-}"
export NGINX_CUSTOM_ERROR_PAGE_TARGET=${NGINX_CUSTOM_ERROR_PAGE_TARGET:-${BEACH_NGINX_CUSTOM_ERROR_PAGE_TARGET:-}}

export NGINX_STRICT_TRANSPORT_SECURITY_ENABLE=${NGINX_STRICT_TRANSPORT_SECURITY_ENABLE:-no}
export NGINX_STRICT_TRANSPORT_SECURITY_PRELOAD=${NGINX_STRICT_TRANSPORT_SECURITY_PRELOAD:-no}
export NGINX_STRICT_TRANSPORT_SECURITY_MAX_AGE=${NGINX_STRICT_TRANSPORT_SECURITY_MAX_AGE:-31536000}

export NGINX_AUTH_BASIC_REALM=${NGINX_AUTH_BASIC_REALM:-off}
export NGINX_AUTH_BASIC_USERNAME=${NGINX_AUTH_BASIC_USERNAME:-}
export NGINX_AUTH_BASIC_ENCODED_HASHED_PASSWORD=${NGINX_AUTH_BASIC_ENCODED_HASHED_PASSWORD:-}

export NGINX_ENABLE_UNDERSCORES_IN_HEADERS=${NGINX_ENABLE_UNDERSCORES_IN_HEADERS:-no}

export NGINX_HTTP2_ENABLE=${NGINX_HTTP2_ENABLE:-no}

export NGINX_STATIC_ROOT=${NGINX_STATIC_ROOT:-/var/www/html}
EOF
}

# ---------------------------------------------------------------------------------------
# nginx_legacy_php_location() - Render a location block which passes requests to PHP-FPM
#
# @global addHeaderStrictTransportSecurity, dynamicAccessLogDirective Set by nginx_legacy_initialize_flow()
# @arg $1 The location match, for example "~ \.php$" or "= /index.php"
# @return The location block
#
nginx_legacy_php_location() {
    cat <<-EOM
    location ${1} {
           # Only pass requests to PHP which point to an existing script, so that
           # PHP-FPM never has to guess the script from a longer path.
           try_files \$uri =404;

           include fastcgi_params;

           client_max_body_size 500M;

           add_header Via '\$hostname' always;
           ${addHeaderStrictTransportSecurity}

           fastcgi_pass ${BEACH_PHP_FPM_HOST}:${BEACH_PHP_FPM_PORT};
           fastcgi_index index.php;

           $dynamicAccessLogDirective
EOM

    if [ -n "${NGINX_CUSTOM_ERROR_PAGE_TARGET}" ]; then
        nginx_config_fastcgi_custom_error_page
    fi
    cat <<-EOM
           fastcgi_param FLOW_CONTEXT ${FLOW_CONTEXT};
           fastcgi_param FLOW_REWRITEURLS 1;
           fastcgi_param FLOW_ROOTPATH ${BEACH_APPLICATION_PATH};
           fastcgi_param FLOW_HTTP_TRUSTED_PROXIES ${FLOW_HTTP_TRUSTED_PROXIES};

           fastcgi_split_path_info ^(.+\\.php)(.*)\$;
           fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
           fastcgi_param PATH_INFO \$fastcgi_path_info;

EOM
    if is_boolean_yes "${NGINX_CACHE_ENABLE}"; then
        nginx_config_fastcgi_cache
    fi

    cat <<-EOM
    }
EOM
}

# ---------------------------------------------------------------------------------------
# nginx_legacy_php_deny_location() - Render the location block which answers every PHP
# file that is not an entry point with 404
#
# @return The location block
#
nginx_legacy_php_deny_location() {
    cat <<-EOM

    # Only the entry points in NGINX_PHP_ENTRY_POINTS are passed to PHP, their exact
    # locations take precedence over this one. Every other PHP file is neither run
    # nor delivered as source.
    location ~ \\.php\$ {
        return 404;
    }
EOM
}

# ---------------------------------------------------------------------------------------
# nginx_legacy_php_entry_points() - Parse NGINX_PHP_ENTRY_POINTS into phpEntryPoints
#
# @global NGINX_PHP_ENTRY_POINTS
# @global phpEntryPointsRestricted "true" if only the entry points may be run, "false" for every PHP file
# @global phpEntryPoints The validated entry points
# @return void
#
nginx_legacy_php_entry_points() {
    phpEntryPoints=()
    phpEntryPointsRestricted=false
    [ -z "${NGINX_PHP_ENTRY_POINTS}" ] && return
    # Once the list is set, nothing else is run, even if no entry is valid: failing closed
    # is safer than falling back to running every PHP file.
    phpEntryPointsRestricted=true

    local entryPoint knownEntryPoint
    local -a configuredEntryPoints
    read -r -a configuredEntryPoints <<<"${NGINX_PHP_ENTRY_POINTS}"
    for entryPoint in "${configuredEntryPoints[@]}"; do
        # The path is rendered verbatim into the configuration, so only plain path characters
        # are accepted. Entry points below /_Resources/ would take precedence over the rule
        # which keeps uploaded files from being run, so they are refused as well.
        if [[ ! "${entryPoint}" =~ ^/[A-Za-z0-9_][A-Za-z0-9._/-]*\.php$ || "${entryPoint}" == *..* || "${entryPoint}" == *//* || "${entryPoint}" == /_Resources/* ]]; then
            warn "Nginx: Ignoring invalid PHP entry point '${entryPoint}'"
            continue
        fi
        for knownEntryPoint in "${phpEntryPoints[@]}"; do
            [ "${knownEntryPoint}" == "${entryPoint}" ] && continue 2
        done
        phpEntryPoints+=("${entryPoint}")
    done
    if [ ${#phpEntryPoints[@]} -eq 0 ]; then
        warn "Nginx: NGINX_PHP_ENTRY_POINTS contains no valid entry point, no PHP file is passed to PHP"
    else
        info "Nginx: Passing only these PHP entry points to PHP: ${phpEntryPoints[*]}"
    fi
}

# ---------------------------------------------------------------------------------------
# nginx_legacy_initialize_flow() - Set up Nginx configuration for a Flow application
#
# @global NGINX_* The NGINX_* environment variables
# @return void
#
nginx_legacy_initialize_flow() {
    info "Nginx: Enabling Flow site configuration ..."

    addHeaderStrictTransportSecurity=""
    if is_boolean_yes "${NGINX_STRICT_TRANSPORT_SECURITY_ENABLE}"; then
        if is_boolean_yes "${NGINX_STRICT_TRANSPORT_SECURITY_PRELOAD}"; then
            info "Nginx: Enabling Strict Transport Security with preloading, max-age=${NGINX_STRICT_TRANSPORT_SECURITY_MAX_AGE} ..."
            addHeaderStrictTransportSecurity="add_header Strict-Transport-Security \"max-age=${NGINX_STRICT_TRANSPORT_SECURITY_MAX_AGE}; preload\" always;"
        else
            info "Nginx: Enabling Strict Transport Security without preloading, max-age=${NGINX_STRICT_TRANSPORT_SECURITY_MAX_AGE} ..."
            addHeaderStrictTransportSecurity="add_header Strict-Transport-Security \"max-age=${NGINX_STRICT_TRANSPORT_SECURITY_MAX_AGE}\" always;"
        fi
    fi

    cat >"${NGINX_CONF_PATH}/sites-enabled/site.conf" <<-EOM

server {
    listen *:8080 default_server;
    ${http2Directive}

    root ${BEACH_APPLICATION_PATH}/Web;

    client_max_body_size 500M;

    if (\$http_user_agent ~* (citrixreceiver)) {
        return 403;
    }

    # Never pass anything below /_Resources/ to PHP: uploaded files end up there,
    # and a request like /_Resources/Persistent/<sha1>/upload.phar/x.php would
    # otherwise make PHP-FPM run them. This mirrors the condition of the PHP
    # location below and must stay in front of it (and of the custom location
    # block), because Nginx uses the first matching regular expression.
    location ~ ^/_Resources/.*\\.php\$ {
        return 404;
    }

EOM

    if [ -n "${NGINX_CUSTOM_LOCATION_BLOCK_BASE64}" ]; then
        info "Nginx: Enabling custom location block ..."
        base64 -d <<<"${NGINX_CUSTOM_LOCATION_BLOCK_BASE64}" >>"${NGINX_CONF_PATH}/sites-enabled/site.conf"
    fi

    read -r -a wellKnownPhpPaths <<<"${NGINX_WELL_KNOWN_PHP_PATHS}"
    for wellKnownPhpPath in "${wellKnownPhpPaths[@]}"; do
        # The path is rendered verbatim into the configuration, so only plain path characters are accepted
        if [[ ! "${wellKnownPhpPath}" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ || "${wellKnownPhpPath}" == *..* ]]; then
            warn "Nginx: Ignoring invalid .well-known path '${wellKnownPhpPath}'"
            continue
        fi
        info "Nginx: Passing requests to /.well-known/${wellKnownPhpPath} to PHP ..."
        cat >>"${NGINX_CONF_PATH}/sites-enabled/site.conf" <<-EOM
    # "^~" takes precedence over the regular expression locations, including the dot file rule below
    location ^~ /.well-known/${wellKnownPhpPath} {
        add_header Via '\$hostname' always;
        try_files \$uri /index.php?\$args;
    }

EOM
    done

    cat >>"${NGINX_CONF_PATH}/sites-enabled/site.conf" <<-EOM
    # allow .well-known/... in root
    location ~ ^/\\.well-known/.+ {
        allow all;
        add_header Via '\$hostname' always;
    }

    # deny files starting with a dot (having "/." in the path)
    location ~ /\\. {
        deny all;
        access_log off;
        log_not_found off;
    }

    location = /site.webmanifest {
        log_not_found off;
        access_log off;
        expires ${NGINX_STATIC_FILES_LIFETIME};
    }

    location ~ ^/(android-chrome-.+|apple-touch-icon|favicon.*|mstile-.+|safari-pinned-tab).(png|svg|jpg|ico)$ {
        log_not_found off;
        access_log off;
        expires ${NGINX_STATIC_FILES_LIFETIME};
    }

EOM

    if [ -n "${authBasicDirectives}" ]; then
        # Indented like the other directives of this server block, which keeps the rendered
        # configuration of the Flow mode identical to earlier versions
        sed 's/^ */            /' <<<"${authBasicDirectives}" >>"${NGINX_CONF_PATH}/sites-enabled/site.conf"
    fi

    dynamicAccessLogDirective=""
    staticAccessLogDirective=""

    if is_boolean_yes "${NGINX_ACCESS_LOG_ENABLE}"; then
        if [ "${NGINX_ACCESS_LOG_FORMAT}" == "json" ]; then
            info "Nginx: Enabling access log using format 'json' ..."
            dynamicAccessLogDirective="    access_log ${FLOWNATIVE_LOG_PATH}/nginx-access.json.log main_json buffer=256k flush=5s if=\$status_is_enabled_for_access_log;"
        else
            info "Nginx: Enabling access log using format 'default' ..."
            dynamicAccessLogDirective="    access_log ${FLOWNATIVE_LOG_PATH}/nginx-access.log main_ext buffer=256k flush=5s if=\$status_is_enabled_for_access_log;"
        fi
    else
        info "Nginx: Access log is disabled"
    fi

    if [ "${NGINX_ACCESS_LOG_MODE}" == "all" ]; then
            info "Nginx: Enabling access log for all types of requests ..."
        staticAccessLogDirective=${dynamicAccessLogDirective}
    fi

    cat >>"${NGINX_CONF_PATH}/sites-enabled/site.conf" <<-EOM

    $staticAccessLogDirective

EOM

    if [ -n "${NGINX_CUSTOM_ERROR_PAGE_TARGET}" ]; then
        info "Nginx: Enabling custom error page pointing to ${BEACH_NGINX_CUSTOM_ERROR_PAGE_TARGET} ..."
    fi
    if is_boolean_yes "${NGINX_CACHE_ENABLE}"; then
        info "Nginx: Enabling FastCGI cache ..."
    fi

    if [ "${phpEntryPointsRestricted}" != "true" ]; then
        nginx_legacy_php_location "~ \\.php\$" >>"${NGINX_CONF_PATH}/sites-enabled/site.conf"
    else
        for phpEntryPoint in "${phpEntryPoints[@]}"; do
            nginx_legacy_php_location "= ${phpEntryPoint}" >>"${NGINX_CONF_PATH}/sites-enabled/site.conf"
        done
        nginx_legacy_php_deny_location >>"${NGINX_CONF_PATH}/sites-enabled/site.conf"
    fi

    persistentResourcesCacheValidDirectives=""
    if [ -n "${NGINX_CACHE_RESOURCES_VALID}" ]; then
        info "Nginx: Caching persistent resources for ${NGINX_CACHE_RESOURCES_VALID}, ignoring upstream cache headers ..."
        persistentResourcesCacheValidDirectives="proxy_ignore_headers Cache-Control Expires; proxy_cache_valid 200 ${NGINX_CACHE_RESOURCES_VALID};"
    fi

    if [ -n "${BEACH_ASSET_PROXY_ENDPOINT}" ]; then
        assetProxyAccessKeyDirective=""
        if [ -n "${BEACH_ASSET_PROXY_ACCESS_KEY}" ]; then
            # The key ends up in the configuration file, where quotes or "$" would break or change the directive
            if [[ ! "${BEACH_ASSET_PROXY_ACCESS_KEY}" =~ ^[A-Za-z0-9_-]+$ ]]; then
                error "Nginx: BEACH_ASSET_PROXY_ACCESS_KEY may only contain letters, digits, dashes and underscores"
                exit 1
            fi
            info "Nginx: Authenticating at the asset proxy endpoint with an access key"
            assetProxyAccessKeyDirective="proxy_set_header AccessKey \"${BEACH_ASSET_PROXY_ACCESS_KEY}\";"

            # The Bunny Storage API answers every file with application/octet-stream. The content type is
            # therefore derived from the file name in the resource URL, using the extensions of mime.types.
            mimeTypesPathAndFilename="${NGINX_CONF_PATH}/mime.types"
            [ -f "${mimeTypesPathAndFilename}" ] || mimeTypesPathAndFilename="${NGINX_CONF_PATH}/mime.types.template"
            {
                echo 'map $uri $beach_asset_proxy_content_type {'
                echo '    default application/octet-stream;'
                awk '$1 ~ /\// { gsub(";", ""); extensions = $2; for (i = 3; i <= NF; i++) extensions = extensions "|" $i; printf "    \"~*\\.(%s)$\" %s;\n", extensions, $1 }' "${mimeTypesPathAndFilename}"
                echo '}'
            } >"${NGINX_CONF_PATH}/sites-enabled/asset-proxy-content-types.conf"
            assetProxyAccessKeyDirective="${assetProxyAccessKeyDirective} proxy_hide_header Content-Type; add_header Content-Type \$beach_asset_proxy_content_type;"
        fi
        cat >>"${NGINX_CONF_PATH}/sites-enabled/site.conf" <<-EOM
    # redirect "subdivided" persistent resource requests to remove the subdivision parts
    # e.g. _Resources/Persistent/1/2/3/4/123456789… to _Resources/Persistent/123456789…
    location ~* "^${BEACH_PERSISTENT_RESOURCES_BASE_PATH}(?:[0-9a-f]/){4}([0-9a-f]{40}/.*)" {
        return 301 \$scheme://\$host${BEACH_PERSISTENT_RESOURCES_BASE_PATH}\$1;
    }
    # pass persistent resource requests to the custom endpoint (S3, Minio, GCS ...)
    location ~* "^${BEACH_PERSISTENT_RESOURCES_BASE_PATH}([a-f0-9]{40})/" {
        resolver ${BEACH_ASSET_PROXY_RESOLVER} ipv6=off;
        proxy_set_header Authorization "";
        ${assetProxyAccessKeyDirective}
        # endpoints like the Bunny Storage API need the host name in the TLS handshake
        proxy_ssl_server_name on;
        add_header Via 'Beach Asset Proxy';
        ${addHeaderStrictTransportSecurity}
        proxy_pass ${BEACH_ASSET_PROXY_ENDPOINT}/\$1\$is_args\$args?reqid=\$request_id;
        expires ${NGINX_STATIC_FILES_LIFETIME};
        proxy_cache persistent_res;
        # we care only about the resource hash as it's the only thing passed on, host is irrelevant
        proxy_cache_key \$1;
        # revalidate expired entries with a conditional request, so that deleted resources are noticed
        proxy_cache_revalidate on;
        proxy_cache_lock on;
        proxy_cache_use_stale error timeout updating;
        ${persistentResourcesCacheValidDirectives}
        add_header X-Nginx-Cache-Resources \$upstream_cache_status;
    }
EOM
    elif [ -n "${BEACH_GOOGLE_CLOUD_STORAGE_PUBLIC_BUCKET}" ]; then
        cat >>"${NGINX_CONF_PATH}/sites-enabled/site.conf" <<-EOM
    # redirect "subdivided" persistent resource requests to remove the subdivision parts
    # e.g. _Resources/Persistent/1/2/3/4/123456789… to _Resources/Persistent/123456789…
    location ~* "^${BEACH_PERSISTENT_RESOURCES_BASE_PATH}(?:[0-9a-f]/){4}([0-9a-f]{40}/.*)" {
        return 301 \$scheme://\$host${BEACH_PERSISTENT_RESOURCES_BASE_PATH}\$1;
    }
    # pass persistent resource requests to GCS
    location ~* "^${BEACH_PERSISTENT_RESOURCES_BASE_PATH}([a-f0-9]{40})/" {
        resolver ${BEACH_ASSET_PROXY_RESOLVER} ipv6=off;
        proxy_set_header Authorization "";
        add_header Via 'Beach Asset Proxy';
        ${addHeaderStrictTransportSecurity}
        proxy_pass https://storage.googleapis.com/${BEACH_GOOGLE_CLOUD_STORAGE_PUBLIC_BUCKET}/\$1\$is_args\$args?reqid=\$request_id;
        expires ${NGINX_STATIC_FILES_LIFETIME};
        proxy_cache persistent_res;
        # we care only about the resource hash as it's the only thing passed on, host is irrelevant
        proxy_cache_key \$1;
        # revalidate expired entries with a conditional request, so that deleted resources are noticed
        proxy_cache_revalidate on;
        proxy_cache_lock on;
        proxy_cache_use_stale error timeout updating;
        ${persistentResourcesCacheValidDirectives}
        add_header X-Nginx-Cache-Resources \$upstream_cache_status;
    }
EOM
    elif [ -n "${BEACH_PERSISTENT_RESOURCES_FALLBACK_BASE_URI}" ]; then
        cat >>"${NGINX_CONF_PATH}/sites-enabled/site.conf" <<-EOM
    location ~* "^${BEACH_PERSISTENT_RESOURCES_BASE_PATH}(.*)$" {
        ${staticAccessLogDirective}
        expires ${NGINX_STATIC_FILES_LIFETIME};
        add_header Via '\$hostname' always;
        ${addHeaderStrictTransportSecurity}
        try_files \$uri @fallback;
    }

    location @fallback {
        set \$assetUri ${BEACH_PERSISTENT_RESOURCES_FALLBACK_BASE_URI}\$1;
        add_header Via 'Beach Asset Fallback';
        ${addHeaderStrictTransportSecurity}
        resolver ${BEACH_ASSET_PROXY_RESOLVER} ipv6=off;
        proxy_pass \$assetUri;
    }
EOM
    else
        cat >>"${NGINX_CONF_PATH}/sites-enabled/site.conf" <<-EOM
    location ~* ^/_Resources/Persistent/(.*)$ {
        ${staticAccessLogDirective}
        expires ${NGINX_STATIC_FILES_LIFETIME};
        add_header Via '\$hostname' always;
        ${addHeaderStrictTransportSecurity}
        try_files \$uri =404;
    }
EOM
    fi

    cat >>"${NGINX_CONF_PATH}/sites-enabled/site.conf" <<-EOM
    # everything is tried as file first, then passed on to index.php (i.e. Flow)
    location / {
        add_header Via '\$hostname' always;
        try_files \$uri /index.php?\$args;
    }

    # for all static resources
    location ~ ^/_Resources/Static/ {
        add_header X-Static-Resource '\$hostname' always;
        ${staticAccessLogDirective}
        expires ${NGINX_STATIC_FILES_LIFETIME};
    }
}
EOM
}

# ---------------------------------------------------------------------------------------
# nginx_legacy_initialize_static() - Set up Nginx configuration for a static site
#
# @global NGINX_* The NGINX_* environment variables
# @return void
#
nginx_legacy_initialize_static() {
    info "Nginx: Enabling static site configuration with root at ${NGINX_STATIC_ROOT} ..."
    cat >"${NGINX_CONF_PATH}/sites-enabled/default.conf" <<-EOM
server {
    listen *:8080 default_server;
    ${http2Directive}

    root ${NGINX_STATIC_ROOT};

    ${authBasicDirectives}

    # allow .well-known/... in root; must stay in front of the dot file rule below
    location ~ ^/\\.well-known/.+ {
        allow all;
    }

    # deny files starting with a dot (having "/." in the path)
    location ~ /\\. {
        deny all;
        access_log off;
        log_not_found off;
    }

    ${underScoresInHeadersDirective}
}
EOM
}

# ---------------------------------------------------------------------------------------
# nginx_legacy_initialize_status() - Set up Nginx configuration an server block / site
#
# @global NGINX_* The NGINX_* environment variables
# @global BEACH_* The BEACH_* environment variables
# @return void
#
nginx_legacy_initialize_status() {
        info "Nginx: Enabling status endpoint / status on port ${BEACH_NGINX_STATUS_PORT} ..."
        cat >"${NGINX_CONF_PATH}/sites-enabled/status.conf" <<-EOM
server {

    listen *:${BEACH_NGINX_STATUS_PORT};

    location = /status {
        stub_status;
        allow all;
    }

    location / {
        deny all;
        access_log off;
        log_not_found off;
    }
}
EOM

        if [ "${BEACH_NGINX_CUSTOM_METRICS_ENABLE}" == "true" ]; then
            info "Nginx: Enabling custom metrics endpoint on port ${BEACH_NGINX_CUSTOM_METRICS_TARGET_PORT} ..."

            cat >"${NGINX_CONF_PATH}/sites-enabled/custom_metrics.conf" <<-EOM
server {
    listen *:${BEACH_NGINX_CUSTOM_METRICS_TARGET_PORT};

    root /application/Web;

    location ~ /\. {
        deny all;
        access_log off;
        log_not_found off;
    }

    # see nginx_legacy_initialize_flow()
    location ~ ^/_Resources/.*\\.php\$ {
        return 404;
    }

    location ${BEACH_NGINX_CUSTOM_METRICS_SOURCE_PATH} {
      try_files \$uri /index.php?\$args;
    }

    location ~ \\.php\$ {
        try_files \$uri =404;

        include fastcgi_params;

        fastcgi_pass ${BEACH_PHP_FPM_HOST}:${BEACH_PHP_FPM_PORT};
        fastcgi_index index.php;

        fastcgi_param FLOW_CONTEXT ${FLOW_CONTEXT};
        fastcgi_param FLOW_REWRITEURLS 1;
        fastcgi_param FLOW_ROOTPATH ${BEACH_APPLICATION_PATH};
        fastcgi_param FLOW_HTTP_TRUSTED_PROXIES ${FLOW_HTTP_TRUSTED_PROXIES};

        fastcgi_param FLOWNATIVE_PROMETHEUS_ENABLE true;

        fastcgi_split_path_info ^(.+\\.php)(.*)\$;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        fastcgi_param PATH_INFO \$fastcgi_path_info;
    }
}
EOM

        fi
}

# ---------------------------------------------------------------------------------------
# nginx_legacy_initialize_auth_basic() - Write the user file for HTTP Basic Auth
#
# Sets authBasicDirectives to the directives which enable the authentication in a
# server block, or to an empty string if NGINX_AUTH_BASIC_REALM is "off".
#
# @global NGINX_* The NGINX_* environment variables
# @return void
#
nginx_legacy_initialize_auth_basic() {
    authBasicDirectives=""
    if [ "${NGINX_AUTH_BASIC_REALM}" == "off" ]; then
        return
    fi

    info "Nginx: Enabling HTTP Basic Auth with realm ${NGINX_AUTH_BASIC_REALM} ..."
    NGINX_AUTH_BASIC_HASHED_PASSWORD=$(echo "${NGINX_AUTH_BASIC_ENCODED_HASHED_PASSWORD}" | base64 -d)

    cat >"${NGINX_CONF_PATH}/.htpasswd" <<-EOM
${NGINX_AUTH_BASIC_USERNAME}:${NGINX_AUTH_BASIC_HASHED_PASSWORD}
EOM

    authBasicDirectives="auth_basic \"${NGINX_AUTH_BASIC_REALM}\";
    auth_basic_user_file \"${NGINX_CONF_PATH}/.htpasswd\";"
}

# ---------------------------------------------------------------------------------------
# nginx_legacy_initialize() - Set up Nginx configuration an server block / site
#
# @global NGINX_* The NGINX_* environment variables
# @return void
#
nginx_legacy_initialize() {
    info "Nginx: Setting up site configuration ..."

    info "Nginx: Mode is ${BEACH_NGINX_MODE}"

    # Consumed by nginx_legacy_initialize_static(), therefore it must be set
    # regardless of the mode:
    if is_boolean_yes "${NGINX_ENABLE_UNDERSCORES_IN_HEADERS}"; then
        info "Nginx: Enabling underscores in headers ..."
        underScoresInHeadersDirective="underscores_in_headers on;"
    else
        underScoresInHeadersDirective="underscores_in_headers off;"
    fi

    # Only the site on port 8080 speaks HTTP/2, the status and metrics servers
    # stay on HTTP/1.x. Without TLS there is no ALPN: clients have to start with
    # the HTTP/2 preface (prior knowledge), everything else is served as HTTP/1.x
    # on the same port.
    http2Directive=""
    if is_boolean_yes "${NGINX_HTTP2_ENABLE}"; then
        info "Nginx: Enabling HTTP/2 (h2c) on port 8080 ..."
        http2Directive="http2 on;"
    fi

    # Consumed by the Flow site; the custom metrics server is not exposed and stays unrestricted
    nginx_legacy_php_entry_points

    nginx_legacy_initialize_auth_basic

    if [ "$BEACH_NGINX_MODE" == "Flow" ]; then
        nginx_legacy_initialize_flow
    else
        nginx_legacy_initialize_static
    fi

    if [ "${BEACH_NGINX_STATUS_ENABLE}" == "true" ]; then
        nginx_legacy_initialize_status
    fi
}
