[![MIT license](http://img.shields.io/badge/license-MIT-brightgreen.svg)](http://opensource.org/licenses/MIT)
[![Maintenance level: Love](https://img.shields.io/badge/maintenance-%E2%99%A1%E2%99%A1%E2%99%A1-ff69b4.svg)](https://www.flownative.com/en/products/open-source.html)
![Build Docker Image daily](https://github.com/flownative/docker-nginx/actions/workflows/docker.build.yaml/badge.svg)
![Build Docker Image on tag](https://github.com/flownative/docker-nginx/actions/workflows/docker.build.onpush.yaml/badge.svg)
# Flownative Nginx Image

A Docker image providing [Nginx](https://nginx.org)
for [Beach](https://www.flownative.com/beach),
[Local Beach](https://www.flownative.com/localbeach) and other purposes.
Compared to other
Nginx images, this one provides specific features which come in handy for
running a
[Neos CMS](https://www.neos.io) instance or Neos Flow application.

## tl;dr

```bash
$ docker run flownative/nginx
```

## Hosting a Neos website or Flow application

tbd.

## Hosting a static website

Set the environment variable "BEACH_NGINX_MODE" to "Static" and
optionally set the variable "NGINX_STATIC_ROOT" to the path leading to
the root of your static site.

HTTP Basic Authentication works in this mode, too: set the
`NGINX_AUTH_BASIC_*` variables just like for a Flow application.

The BEACH_NGINX_MODE variable follows legacy naming and will be renamed
/ replaced by another concept in the future.

## Configuration

### Logging

Nginx writes the access log to STDOUT and the error log to STDERR. That way,
you can follow logs by watching container logs with `docker logs` or using a
similar mechanism in Kubernetes or your actual platform. The lines are
written as they are, without any prefix, so every line of the JSON access log
is a JSON document of its own.

If another container needs the logs as files, for example because it reads
them from a shared volume, set `NGINX_LOG_FILES_ENABLE` to "true". Nginx then
writes the same lines to /opt/flownative/log/nginx-error.log and
/opt/flownative/log/nginx-access.log as well. If the log format is "json", the
access log file is /opt/flownative/log/nginx-access.json.log.

This image does not rotate these files: whoever reads them is responsible for
that. Nginx is never told to reopen its files, so rotate them with
logrotate's `copytruncate`:

```
/opt/flownative/log/nginx-*.log {
    rotate 1
    daily
    missingok
    notifempty
    minsize 100k
    maxsize 50M
    copytruncate
}
```

Without rotation, the files keep growing until the volume is full.

Note that the error log only contains errors related to the webserver itself.
Requests resulting in status codes like 404 (not found) or 503 (internal
server error) are logged to the access log, if it is enabled.

The log level for the error log can be defined via the `NGINX_LOG_LEVEL`
environment variable. See the
[Nginx documentation](https://docs.nginx.com/nginx/admin-guide/monitoring/logging/)
for possible values. The default value is `warn`.

The access log is disabled by default, it can be enabled by setting
`NGINX_ACCESS_LOG_ENABLE` to "true".

The access log's default format is similar to the standard Nginx
"combined" format with a few additions, so that the IP address of
the original request is shown since this Nginx is usually operated
behind a reverse proxy.

Instead of the default format, a JSON format can be used by setting
`NGINX_ACCESS_LOG_FORMAT` to "json".

The access log may contain a lot of entries, if enabled. If you are only
interested in requests resulting in certain status codes (for example
internal server errors), you can define a regular expression which filters out
other log entries. Setting `NGINX_ACCESS_LOG_IGNORED_STATUS_CODES_REGEX` to
"^[234]" will ignore all responses whose status code starts with "2", "3" or
"4" respectively. Therefore, only 5xx errors will then end up in the access
log.

By default, connection-related status (1xx) and redirects (3xx) will be ignored.

NOTE: Be careful when specifying the regular expression, because syntax
errors might keep Nginx from starting.

### Environment variables

| Variable Name                               | Type    | Default                               | Description                                                                                                                                                                                                       |
|:--------------------------------------------|:--------|:--------------------------------------|:------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| NGINX_BASE_PATH                             | string  | /opt/flownative/nginx                 | Base path for Nginx                                                                                                                                                                                               |
| NGINX_WORKER_PROCESSES                      | string  | auto                                  | Number of Nginx worker processes (see [documentation](https://nginx.org/en/docs/ngx_core_module.html#worker_processes))                                                                                           |
| NGINX_ERROR_LOG_LEVEL                       | string  | warn                                  | Nginx log level (see [documentation](https://docs.nginx.com/nginx/admin-guide/monitoring/logging/))                                                                                                               |
| NGINX_ACCESS_LOG_ENABLE                     | boolean | no                                    | If the access log should be enabled; only has an effect when BEACH_NGINX_MODE is "Flow"                                                                                                                           |
| NGINX_ACCESS_LOG_FORMAT                     | string  | default                               | Format of the access log; possible values are "default" and "json"                                                                                                                                                |
| NGINX_ACCESS_LOG_MODE                       | string  | dynamic                               | Defines which requests should be logged: "dynamic" only logs dynamic requests to PHP, "all" also includes requests to static files                                                                                |
| NGINX_ACCESS_LOG_IGNORED_STATUS_CODES_REGEX | string  | ^[13]                                 | Regular expression which defines which status codes should NOT be logged into the access log                                                                                                                      |
| NGINX_LOG_FILES_ENABLE                      | boolean | no                                    | If Nginx should write its logs to files in /opt/flownative/log in addition to stdout / stderr; see section about logging                                                                                          |
| NGINX_CACHE_ENABLE                          | boolean | no                                    | If the FastCGI cache should be enabled; see section about caching                                                                                                                                                 |
| NGINX_CACHE_NAME                            | string  | application                           | Name of the memory zone Nginx should use for caching                                                                                                                                                              |
| NGINX_CACHE_DEFAULT_LIFETIME                | string  | 5s                                    | Cache lifetime, applied *only* when the upstream sends no cache headers; see section about caching                                                                                                                |
| NGINX_CACHE_MAX_SIZE                        | string  | 1024m                                 | Maximum memory size for the FastCGI cache                                                                                                                                                                         |
| NGINX_CACHE_INACTIVE                        | string  | 1h                                    | Time after which cache entries are removed if they were not accessed                                                                                                                                              |
| NGINX_CACHE_USE_STALE_OPTIONS               | string  | updating error timeout invalid_header | Options to pass to the `fastcgi_cache_use_stale` directive                                                                                                                                                        |
| NGINX_CACHE_BACKGROUND_UPDATE               | boolean | off                                   | If background updates should be enabled                                                                                                                                                                           |
| NGINX_CACHE_RESOURCES_MAX_SIZE              | string  | 2g                                    | Maximum disk size for the persistent resources proxy cache                                                                                                                                                        |
| NGINX_CACHE_RESOURCES_VALID                 | string  | 1h                                    | Lifetime of persistent resources in the proxy cache, overriding the cache headers of the storage; see section about the asset proxy                                                                               |
| NGINX_CUSTOM_ERROR_PAGE_CODES               | string  | 500 501 502 503                       | FastCGI error codes which should redirect to the custom error page; codes are separated by spaces                                                                                                                 |
| NGINX_CUSTOM_ERROR_PAGE_TARGET              | string  |                                       | Upstream URL to use for custom FastCGI error pages, for example https://example.com/maintenance.html                                                                                                              |
| NGINX_CUSTOM_LOCATION_BLOCK_BASE64          | string  |                                       | Base64-encoded Nginx location block to include in the server configuration. The block will be included in the server configuration before the default location block. Be careful!                                 |
| NGINX_WELL_KNOWN_PHP_PATHS                  | string  |                                       | Space-separated path prefixes below /.well-known/ which are passed to PHP if no matching file exists, for example "oauth-protected-resource oauth-authorization-server"; see section about .well-known |
| NGINX_PHP_ENTRY_POINTS                      | string  |                                       | Space-separated PHP scripts which are passed to PHP-FPM, for example "/index.php /backend/api.php"; every other PHP file is answered with a 404. Empty: every existing PHP file outside /_Resources/ is run. Once set, list every script which must be reachable, including /index.php; see section about PHP entry points |
| NGINX_STATIC_ROOT                           | string  | /var/www/html                         | Document root path for when BEACH_NGINX_MODE is "Static"                                                                                                                                                          |
| NGINX_STATIC_FILES_LIFETIME                 | string  | 6M                                    | Expiration time for static files and persistent resources; examples: "3600s" or "7d" or "max"                                                                                                                     |
| NGINX_STRICT_TRANSPORT_SECURITY_ENABLE      | boolean | no                                    | If Strict-Transport-Security headers should be sent (HSTS)                                                                                                                                                        |
| NGINX_STRICT_TRANSPORT_SECURITY_PRELOAD     | boolean | no                                    | If site should be added to list of HTTPS-only sites by Google and others                                                                                                                                          |
| NGINX_STRICT_TRANSPORT_SECURITY_MAX_AGE     | boolean | 31536000                              | Maxmimum age for Strict-Transport-Security header, if enabled                                                                                                                                                     |
| NGINX_AUTH_BASIC_REALM                      | string  | off                                   | Realm for HTTP Basic Authentication; if "off", authentication is disabled                                                                                                                                         |
| NGINX_AUTH_BASIC_USERNAME                   | string  |                                       | Username for HTTP Basic Authentication                                                                                                                                                                            |
| NGINX_AUTH_BASIC_ENCODED_HASHED_PASSWORD    | string  |                                       | Base64-encoded hashed password (using httpasswd) for HTTP Basic Authentication                                                                                                                                    |
| NGINX_ENABLE_UNDERSCORES_IN_HEADERS         | boolean | no                                    | Enables or disables the use of underscores in client request header fields.                                                                                                                                       |
| BEACH_NGINX_CUSTOM_METRICS_ENABLE           | boolean | no                                    | If support for a custom metrics endpoint should be enabled                                                                                                                                                        |
| BEACH_NGINX_CUSTOM_METRICS_SOURCE_PATH      | string  | /metrics                              | Path where metrics are located                                                                                                                                                                                    |
| BEACH_NGINX_CUSTOM_METRICS_TARGET_PORT      | integer | 8082                                  | Port at which Nginx should listen to provide the metrics for scraping                                                                                                                                             |
| BEACH_NGINX_MODE                            | string  | Flow                                  | Either "Flow" or "Static"; this variable is going to be renamed in the future                                                                                                                                     |
| BEACH_PHP_FPM_HOST                          | string  | 127.0.0.1                             | Host PHP-FPM is reached at. Prefer an address over a name which resolves to several addresses (such as "localhost"), see the note below                                                                           |
| BEACH_PHP_FPM_PORT                          | integer | 9000                                  | Port PHP-FPM is reached at                                                                                                                                                                                        |
| BEACH_ASSET_PROXY_ENDPOINT                  | string  |                                       | Endpoint of a cloud storage frontend to use for proxying requests to Flow persistent resources. Requires BEACH_PERSISTENT_RESOURCES_BASE_PATH to be set. Example: "https://assets.flownative.com/example-bucket/" |
| BEACH_ASSET_PROXY_RESOLVER                  | string  | 8.8.8.8                               | IP address of a DNS server to use for resolving domains when proxying assets. Set this to 127.0.0.11 when using Local Beach.                                                                                      |
| BEACH_PERSISTENT_RESOURCES_BASE_PATH        | string  |                                       | Base path of URLs pointing to Flow persistent resources; example: "https://www.flownative.com/assets/"                                                                                                            |
| FLOW_HTTP_TRUSTED_PROXIES                   | string  | 10.0.0.0/8,127.0.0.1/32,172.16.0.0/12 | Nginx passes FLOW_HTTP_TRUSTED_PROXIES to the virtual host using the value of this variable                                                                                                                       |

## Dynamic .well-known resources

By default, Nginx serves `/.well-known/` only from files in the `Web/.well-known/`
directory and responds with a 404 for everything else. Requests for paths below
`/.well-known/` never reach PHP, so scanners probing for `security.txt` and
similar files don't keep PHP workers busy.

Some protocols expect the application to answer below `/.well-known/`, for example
OAuth 2.0 metadata (RFC 8414 and RFC 9728) for an MCP server. List the path
prefixes in `NGINX_WELL_KNOWN_PHP_PATHS` to pass these requests to `index.php`,
just like any other URL:

```
NGINX_WELL_KNOWN_PHP_PATHS="oauth-protected-resource oauth-authorization-server"
```

A matching static file still takes precedence. Each entry is a prefix:
`oauth-protected-resource` also covers `/.well-known/oauth-protected-resource/mcp`.
Entries may only contain letters, digits, ".", "_", "-" and "/". Invalid entries are
skipped with a warning.

## PHP entry points

By default, Nginx passes every request for an existing `*.php` file to PHP-FPM,
except below `/_Resources/`. A Flow application only needs its front controller
`index.php`, though. Any other PHP file in the document root, be it a leftover, a
sample script of a package or a file which got there by mistake, can be run by
anyone who knows its URL.

List the scripts which may be run in `NGINX_PHP_ENTRY_POINTS` to close that:

```
NGINX_PHP_ENTRY_POINTS="/index.php"
```

Only the listed scripts are passed to PHP, every other request for a `*.php` file
is answered with a 404. Nothing is added implicitly: the routes of a Flow
application are passed to `/index.php`, so it has to be in the list, otherwise
they are answered with a 404 as well. An application which has more entry points
lists them all:

```
NGINX_PHP_ENTRY_POINTS="/index.php /backend/api.php /backend/webhook.php"
```

Entries are absolute paths below the document root, ending in `.php`. They may only
contain letters, digits, ".", "_", "-" and "/", and they must not point below
`/_Resources/`. Invalid entries are skipped with a warning. If the variable is set
but contains no valid entry, no PHP file is run at all.

The list only applies to the site on port 8080. The custom metrics server
(`BEACH_NGINX_CUSTOM_METRICS_ENABLE`) is meant for scraping from within the cluster
and is not restricted; keeping its port unreachable from outside is up to the
infrastructure.

A `.php` location in `NGINX_CUSTOM_LOCATION_BLOCK_BASE64` comes first and is not
restricted by this list.

## FastCGI Cache

When `NGINX_CACHE_ENABLE` is set, Nginx caches FastCGI responses in a
pod-local cache. This takes load off PHP, but it also means that each replica
of a deployment keeps its own independent copy of a page.

### Upstream headers take precedence over NGINX_CACHE_DEFAULT_LIFETIME

`NGINX_CACHE_DEFAULT_LIFETIME` is a *fallback*, not an upper bound. It is
rendered into a `fastcgi_cache_valid` directive, and Nginx only applies that
directive if the upstream response contains none of the following headers:

- `X-Accel-Expires`
- `Cache-Control`
- `Expires`
- `Set-Cookie`

If the application sends `Cache-Control: public, max-age=3600`, Nginx caches
the response for one hour, regardless of `NGINX_CACHE_DEFAULT_LIFETIME`. This
is intentional: the application, not the webserver, decides how long a
response may be cached by a shared cache. Note that Nginx does not subtract an
existing `Age` header when calculating the lifetime — it applies the full
`max-age` from the moment it received the response.

Because each replica fills its cache at a different point in time, a long
`max-age` combined with multiple replicas leads to replicas serving different
versions of a page for the duration of that lifetime.

### Neos projects using Flowpack.FullPageCache

The `Flowpack.FullPageCache` package sends the `Cache-Control` header
described above. Its `maxPublicCacheTime` setting controls that header
independently of how long entries are kept in the package's own (taggable)
cache backend, so a long application-side cache lifetime can be combined with
a short lifetime for downstream caches such as this one:

```yaml
Flowpack:
  FullPageCache:
    # upper bound for the max-age sent to Nginx, CDNs and browsers
    maxPublicCacheTime: 5
```

Setting `maxPublicCacheTime: 0` disables the header entirely, but also
disables the `ETag` the package would otherwise send, because both are set
together.

### Debugging

Responses carry an `X-Nginx-Cache` header reflecting `$upstream_cache_status`
(`MISS`, `HIT`, `EXPIRED`, `STALE`, `UPDATING`, `BYPASS`). To find out which
lifetime Nginx actually applied to an entry, inspect the cache file: it starts
with a binary header in which the second and sixth 64-bit values are the
expiry and response timestamps, followed by the cache key and the upstream
response headers.

```bash
od -A d -t u8 -N 48 <cache-file>
```

Requests carrying a `Neos_Session` cookie bypass the cache, so a logged-in
editor never sees cached output — reproduce caching issues in a private
browser window.

## Connecting to PHP-FPM

`BEACH_PHP_FPM_HOST` defaults to the address `127.0.0.1` rather than the name
`localhost` on purpose. `localhost` resolves to both `::1` and `127.0.0.1`,
and Nginx then treats those two addresses as an upstream group. Groups are
subject to passive health checks: a single refused connection — a probe
during startup, before PHP-FPM is listening, is enough — marks the addresses
as unavailable for `fail_timeout`, and every request in that window fails
with "no live upstreams" even though PHP-FPM is up again. With a single
address, Nginx ignores `max_fails` / `fail_timeout` and never considers the
upstream unavailable.

So if you point this variable at a name, prefer one that resolves to exactly
one address.

## Asset Proxy

By default, the direct URL of an asset stored in the cloud storage is used as
part of the Flow or Neos frontend output. In order to make URLs more
user-friendly or hide the fact that assets are stored in a cloud storage,
Nginx can act as a reverse proxy and make assets available through a
sub-path of the website's main domain.

For example, if the website is reachable via "https://www.example.com", the
proxy can be configured to map the path "https://www.example.com/assets/" to
assets stored in a cloud storage bucket which is accessible at
"https://some.cloud.storage/some-bucket/".

The environment variables to set for the above example are as follows:

```
BEACH_PERSISTENT_RESOURCES_BASE_PATH=/assets/
BEACH_ASSET_PROXY_ENDPOINT=https://some.cloud.storage/some-bucket
```

> Note: Make sure that both values are formatted exactly like in the given
> examples, for example don't forget the trailing "/" in
> `BEACH_PERSISTENT_RESOURCES_BASE_PATH` and don't add a trailing "/" in
> "BEACH_ASSET_PROXY_ENDPOINT".

### Cache for persistent resources

Persistent resources fetched through the asset proxy are stored in a pod-local
proxy cache. Once an entry has expired, Nginx revalidates it with a conditional
request (`If-None-Match` / `If-Modified-Since`). An unchanged resource is
answered with a cheap `304` and served from the cache again, while a resource
that was deleted in the storage returns a `404`, which is passed on to the
client and not cached.

How long an entry is considered valid is taken from the `Cache-Control` and
`Expires` headers of the storage by default. Google Cloud Storage uses the
`Cache-Control` metadata of the object, which may well be a lifetime of weeks,
so a deleted resource keeps being served for just as long. Set
`NGINX_CACHE_RESOURCES_VALID` (it defaults to "1h") to ignore those headers and
cache successful responses for that period only. This bounds the time a deleted
resource remains available through Nginx.

> Note: `NGINX_STATIC_FILES_LIFETIME` controls the lifetime announced to
> browsers and CDNs independently of this. Resources they already cached are
> not affected by the Nginx cache.

## How the configuration is rendered

When the container starts, the entrypoint renders the Nginx configuration
from the environment variables and then starts Nginx:

- `root-files/opt/flownative/nginx/etc/nginx.conf.template` becomes
  `nginx.conf`. It is a plain file in the image; `${VARIABLE}` is replaced by
  the variable's value, and `$$` stands for Nginx' own `$`.
- The server blocks in `sites-enabled/` come from the templates in
  `entrypoint/templates/`, one file per server block, written as
  [Go templates](https://pkg.go.dev/text/template). They are compiled into
  the entrypoint. The values, and the decisions which parts are enabled, are
  made in `entrypoint/sites.go`.

To change a server block, edit its template, and run the tests in `tests/`
to see how the change affects the rendered configuration.

## Security aspects

This image is designed to run as a non-root container. Using an
unprivileged user generally improves the security of an image, but may
have a few side effects when you try to debug something.

When you are running this image with Docker or in a Kubernetes context,
you can take advantage of the non-root approach by disallowing privilege
escalation:

```yaml
$ docker run flownative/nginx:latest --security-opt=no-new-privileges
```

Because Nginx runs as a non-root user, it cannot bind to port 80 and
users port 8080 instead. Since you can map that port to any other port
by telling Docker or Kubernetes, this won't be a problem in practice.
However, be aware that you need to specify 8080 as the container port –
otherwise you won't get a connection.

Nginx is the only process in the container: the entrypoint, a small static
Go program, renders the configuration and then replaces itself with the Nginx
master process, which receives the container's stop signal directly.

The image is built from scratch. It contains Nginx, the libraries it loads,
CA certificates, time zone data and the entrypoint, taken from the Debian
packages of `debian:trixie-slim`, and nothing else: no shell, no package
manager, no core utilities and no interpreter. An attacker who gets Nginx to
run code finds no tools in the container. No file has the setuid or setgid
bit set. The dpkg database lists exactly the packages the files come from,
so security scanners still see what is inside.

As there is no shell, `docker exec` can only run Nginx itself, for example
to print the active configuration:

```bash
$ docker exec <container> /opt/flownative/nginx/sbin/nginx -T -c /opt/flownative/nginx/etc/nginx.conf -p /opt/flownative/nginx/etc
```

For anything else, attach a debug container which shares the process
namespace, for example with `kubectl debug -it <pod> --image=busybox
--target=<nginx container>`.
