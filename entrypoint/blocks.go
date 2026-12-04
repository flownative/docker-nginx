package main

const flowServerStart = `
server {
    listen *:8080 default_server;

    root {{APPLICATION_PATH}}/Web;

    client_max_body_size 500M;

    if ($http_user_agent ~* (citrixreceiver)) {
        return 403;
    }

    # Never pass anything below /_Resources/ to PHP: uploaded files end up there,
    # and a request like /_Resources/Persistent/<sha1>/upload.phar/x.php would
    # otherwise make PHP-FPM run them. This mirrors the condition of the PHP
    # location below and must stay in front of it (and of the custom location
    # block), because Nginx uses the first matching regular expression.
    location ~ ^/_Resources/.*\.php$ {
        return 404;
    }

`

const flowWellKnownLocation = `    # "^~" takes precedence over the regular expression locations, including the dot file rule below
    location ^~ /.well-known/{{PATH}} {
        add_header Via '$hostname' always;
        try_files $uri /index.php?$args;
    }

`

const flowFixedLocations = `    # allow .well-known/... in root
    location ~ ^/\.well-known/.+ {
        allow all;
        add_header Via '$hostname' always;
    }

    # deny files starting with a dot (having "/." in the path)
    location ~ /\. {
        deny all;
        access_log off;
        log_not_found off;
    }

    location = /site.webmanifest {
        log_not_found off;
        access_log off;
        expires {{STATIC_FILES_LIFETIME}};
    }

    location ~ ^/(android-chrome-.+|apple-touch-icon|favicon.*|mstile-.+|safari-pinned-tab).(png|svg|jpg|ico)$ {
        log_not_found off;
        access_log off;
        expires {{STATIC_FILES_LIFETIME}};
    }

`

const phpLocationStart = `    location {{MATCH}} {
           # Only pass requests to PHP which point to an existing script, so that
           # PHP-FPM never has to guess the script from a longer path.
           try_files $uri =404;

           include fastcgi_params;

           client_max_body_size 500M;

           add_header Via '$hostname' always;
           {{HSTS}}

           fastcgi_pass {{PHP_FPM_HOST}}:{{PHP_FPM_PORT}};
           fastcgi_index index.php;

           {{DYNAMIC_ACCESS_LOG}}
`

const phpLocationErrorPage = `           fastcgi_intercept_errors on;
           error_page {{ERROR_PAGE_CODES}} {{ERROR_PAGE_TARGET}};
`

const phpLocationParameters = `           fastcgi_param FLOW_CONTEXT {{FLOW_CONTEXT}};
           fastcgi_param FLOW_REWRITEURLS 1;
           fastcgi_param FLOW_ROOTPATH {{APPLICATION_PATH}};
           fastcgi_param FLOW_HTTP_TRUSTED_PROXIES {{TRUSTED_PROXIES}};

           fastcgi_split_path_info ^(.+\.php)(.*)$;
           fastcgi_param SCRIPT_FILENAME $document_root$fastcgi_script_name;
           fastcgi_param PATH_INFO $fastcgi_path_info;

`

const phpLocationCache = `           fastcgi_cache {{CACHE_NAME}};
           fastcgi_cache_methods GET HEAD;
           fastcgi_cache_key $request_method$scheme$host$request_uri;
           fastcgi_cache_valid 200 301 302 {{CACHE_DEFAULT_LIFETIME}};
           fastcgi_cache_valid 404 410 30s;
           fastcgi_cache_use_stale {{CACHE_USE_STALE_OPTIONS}};
           fastcgi_cache_background_update {{CACHE_BACKGROUND_UPDATE}};
           fastcgi_cache_lock on;

           set $skipCache 0;
           if ($http_cookie ~* "Neos_Session=([\w-]+)" ) {
             set $skipCache 1;
           }

           fastcgi_no_cache $skipCache;
           fastcgi_cache_bypass $skipCache;

           add_header X-Nginx-Cache $upstream_cache_status;
`

const phpDenyLocation = `
    # Only the entry points in NGINX_PHP_ENTRY_POINTS are passed to PHP, their exact
    # locations take precedence over this one. Every other PHP file is neither run
    # nor delivered as source.
    location ~ \.php$ {
        return 404;
    }
`

const assetProxyLocations = `    # redirect "subdivided" persistent resource requests to remove the subdivision parts
    # e.g. _Resources/Persistent/1/2/3/4/123456789… to _Resources/Persistent/123456789…
    location ~* "^{{BASE_PATH}}(?:[0-9a-f]/){4}([0-9a-f]{40}/.*)" {
        return 301 $scheme://$host{{BASE_PATH}}$1;
    }
    # {{COMMENT}}
    location ~* "^{{BASE_PATH}}([a-f0-9]{40})/" {
        resolver {{RESOLVER}} ipv6=off;
        proxy_set_header Authorization "";
        add_header Via 'Beach Asset Proxy';
        {{HSTS}}
        proxy_pass {{TARGET}}/$1$is_args$args?reqid=$request_id;
        expires {{STATIC_FILES_LIFETIME}};
        proxy_cache persistent_res;
        # we care only about the resource hash as it's the only thing passed on, host is irrelevant
        proxy_cache_key $1;
        # revalidate expired entries with a conditional request, so that deleted resources are noticed
        proxy_cache_revalidate on;
        proxy_cache_lock on;
        proxy_cache_use_stale error timeout updating;
        {{CACHE_VALID}}
        add_header X-Nginx-Cache-Resources $upstream_cache_status;
    }
`

const fallbackLocations = `    location ~* "^{{BASE_PATH}}(.*)$" {
        {{STATIC_ACCESS_LOG}}
        expires {{STATIC_FILES_LIFETIME}};
        add_header Via '$hostname' always;
        {{HSTS}}
        try_files $uri @fallback;
    }

    location @fallback {
        set $assetUri {{FALLBACK_BASE_URI}}$1;
        add_header Via 'Beach Asset Fallback';
        {{HSTS}}
        resolver {{RESOLVER}} ipv6=off;
        proxy_pass $assetUri;
    }
`

const localResourcesLocation = `    location ~* ^/_Resources/Persistent/(.*)$ {
        {{STATIC_ACCESS_LOG}}
        expires {{STATIC_FILES_LIFETIME}};
        add_header Via '$hostname' always;
        {{HSTS}}
        try_files $uri =404;
    }
`

const flowServerEnd = `    # everything is tried as file first, then passed on to index.php (i.e. Flow)
    location / {
        add_header Via '$hostname' always;
        try_files $uri /index.php?$args;
    }

    # for all static resources
    location ~ ^/_Resources/Static/ {
        add_header X-Static-Resource '$hostname' always;
        {{STATIC_ACCESS_LOG}}
        expires {{STATIC_FILES_LIFETIME}};
    }
}
`

const staticServer = `server {
    listen *:8080 default_server;

    root {{STATIC_ROOT}};

    {{AUTH_BASIC}}

    # allow .well-known/... in root; must stay in front of the dot file rule below
    location ~ ^/\.well-known/.+ {
        allow all;
    }

    # deny files starting with a dot (having "/." in the path)
    location ~ /\. {
        deny all;
        access_log off;
        log_not_found off;
    }

    {{UNDERSCORES_IN_HEADERS}}
}
`

const statusServer = `server {

    listen *:{{PORT}};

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
`

const customMetricsServer = `server {
    listen *:{{PORT}};

    root /application/Web;

    location ~ /\. {
        deny all;
        access_log off;
        log_not_found off;
    }

    # see the Flow site configuration
    location ~ ^/_Resources/.*\.php$ {
        return 404;
    }

    location {{SOURCE_PATH}} {
      try_files $uri /index.php?$args;
    }

    location ~ \.php$ {
        try_files $uri =404;

        include fastcgi_params;

        fastcgi_pass {{PHP_FPM_HOST}}:{{PHP_FPM_PORT}};
        fastcgi_index index.php;

        fastcgi_param FLOW_CONTEXT {{FLOW_CONTEXT}};
        fastcgi_param FLOW_REWRITEURLS 1;
        fastcgi_param FLOW_ROOTPATH {{APPLICATION_PATH}};
        fastcgi_param FLOW_HTTP_TRUSTED_PROXIES {{TRUSTED_PROXIES}};

        fastcgi_param FLOWNATIVE_PROMETHEUS_ENABLE true;

        fastcgi_split_path_info ^(.+\.php)(.*)$;
        fastcgi_param SCRIPT_FILENAME $document_root$fastcgi_script_name;
        fastcgi_param PATH_INFO $fastcgi_path_info;
    }
}
`
