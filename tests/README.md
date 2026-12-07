# Tests

CI builds this image without ever starting it. These tests close that gap: they
really start the built image and compare it against a **baseline image** rather
than against hardcoded expectations.

The contract they protect: *the environment variables documented in README.md
keep their names, defaults and effect.* Anyone touching the configuration
generation should run them before and after the change.

## Requirements

- Docker
- Bash 4+ (on macOS: `brew install bash`, the bundled 3.2 is not enough)
- Network access to Harbor and Docker Hub for the reference and PHP images

## Running

```bash
# Build the image under test (from this directory)
docker build -t flownative/nginx:local ..

# Run everything (takes a few minutes, starts a lot of containers)
./run-all.sh

# Or one at a time
./1-render.sh
```

Configuration through environment variables:

| Variable | Default | Meaning |
|---|---|---|
| `CANDIDATE_IMAGE` | `flownative/nginx:local` | The image under test |
| `REFERENCE_IMAGE` | `harbor.flownative.io/docker/nginx:5.1.0` | The baseline it is compared against (`1-render.sh` only) |
| `PHP_IMAGE` | `flownative/beach-php:8.4` | PHP-FPM for the end-to-end test (`4-php-fpm.sh` only) |
| `ACCEPTED_DIFF` | see below | Differences `1-render.sh` tolerates; set it empty to tolerate none |
| `NEW_CASES` | `^entrypoints\|^basicauth-static$\|^logfiles` | Matrix entries for variables the reference does not know yet; `1-render.sh` only checks that they render. Set it empty once the reference knows them |

Every script exits with the number of failures as its exit code, `run-all.sh`
with 0 or 1.

## Creating a baseline from scratch

Only `1-render.sh` needs a baseline; the other scripts test the candidate on its
own. By default the baseline is a released image, pulled from Harbor — for that,
nothing needs to be done.

Build it yourself when you have no registry access, when you want to compare
against an unreleased state, or when you are about to change the configuration
generation and want to know what *your own* change does to the rendered output:

```bash
# Baseline: the state you are starting from, built before your changes
docker build -t flownative/nginx:baseline .

# ... now change the configuration generation ...

docker build -t flownative/nginx:local .
REFERENCE_IMAGE=flownative/nginx:baseline ACCEPTED_DIFF= ./1-render.sh
```

`ACCEPTED_DIFF=` is what makes this strict: the list is written against a 
released version, and a baseline built from this branch already contains those
fixes. Leaving the list in place would hide changes to exactly those lines.
Every line of the rendered configuration which differs is then a failure, and
the ones you changed on purpose are listed in the output for review.

To build the baseline from a released state instead of from the working tree,
check that state out into a worktree, so your own is left alone:

```bash
git worktree add /tmp/nginx-baseline v5.1.0+1
docker build -t flownative/nginx:baseline /tmp/nginx-baseline
git worktree remove /tmp/nginx-baseline
```

## The tests

| Script | What it checks |
|---|---|
| `1-render.sh` | **The core test.** Renders the configuration of both images across the whole variable matrix and compares it line by line. Everything except the deliberately changed lines has to be identical. |
| `2-nginx-t.sh` | `nginx -t` across the same matrix. Catches syntax errors and a `headers_more` module which cannot be loaded. |
| `3-runtime.sh` | Real requests: serving files, status endpoint, `more_set_headers`, local persistent resources, logging to stdout / stderr, and to files with `NGINX_LOG_FILES_ENABLE`. |
| `4-php-fpm.sh` | End-to-end against the real `beach-php` image, including the startup race. |
| `6-shutdown.sh` | That `docker stop` arrives and Nginx serves a running download to the end. |
| `7-php-resources.sh` | That uploaded files below `/_Resources/` are never run by PHP, also not through path info (`upload.phar/x.php`), against the real `beach-php` image. With `NGINX_PHP_ENTRY_POINTS`, that only the listed entry points are run. |

`lib.sh` holds the variable matrix and the shared helpers. Anyone introducing a
new environment variable adds it there — `1-render.sh` and `2-nginx-t.sh` then
cover it automatically.

## Expected differences in `1-render.sh`

These lines may differ from the reference image, nothing else (the list lives
in the script as `ACCEPTED_DIFF`, as an extended regular expression):

- `try_files $uri -404;` → `try_files $uri =404;` — typo in the location for local persistent resources
- `location ~ ^/_Resources/.*\.php$ { return 404; }` — added, nothing below `/_Resources/` is passed to PHP
- `try_files $uri =404;` — added to the PHP locations, only existing scripts are passed to PHP
- `deny all;` — added to the dot file location in static mode, dot files are denied there as well
- `location ~ ^/\.well-known/.+ { allow all; }` — added in static mode, `.well-known` stays reachable despite the dot file rule
- `error_log stderr` — instead of the log file; the file only with `NGINX_LOG_FILES_ENABLE`
- `access_log /dev/stdout` — instead of the log file, without `buffer`; the file only with `NGINX_LOG_FILES_ENABLE`

**This list is written against 5.1.0.** A change which deliberately alters the
rendered configuration enters exactly those lines there and lists them here.
Once a version containing the change is released, `REFERENCE_IMAGE` points at
exactly that one — the differences are gone then, and the list should be
emptied again. If it stays as it is, the test no longer covers those lines at
all.

## When tests fail

`1-render.sh` writes the rendered configurations to `out/reference/` and
`out/candidate/`. Compare them directly:

```bash
diff out/reference/cache.conf out/candidate/cache.conf
```

## Pitfalls

While these tests were written, several failures turned out to be bugs *in the
test*, not in the image. Whoever works on them next saves time by knowing:

- **The access log goes to stdout, the error log to stderr.** `docker logs`
  keeps the two streams apart, so `3-runtime.sh` checks each of them on its
  own: `2>/dev/null` for the access log, `2>&1 >/dev/null` for the error log.
- **The log files are flushed every five seconds.** Unlike stdout, the files
  are written with `buffer=256k flush=5s`, so the test waits before it reads
  them.
- **Do not request too early.** Nginx needs a moment before it listens. Fixed
  `sleep`s were too tight, hence `wait_for_http` and `wait_for_port` (which
  accepts a 502 as well).
- **The shutdown download has to run long enough.** A download which is done
  before SIGQUIT reaches Nginx lets the test pass even on a "fast shutdown".
- **Access log lines show up more than once.** The error log contains the
  request line as well, and Nginx retries failed upstreams. That is why
  `check_present` checks for "at least once", not for "exactly once".
- **`NGINX_ACCESS_LOG_ENABLE` only has an effect in Flow mode.** In static mode
  the code does not emit an `access_log` directive at all. Testing logging there
  would test something that never existed.
- **The image contains no shell.** `docker exec` can only run Nginx itself.
  The helpers in `lib.sh` work around that: `put_file` and `read_file` use
  `docker cp`, `pid1_name` uses `docker top`. Raw requests from inside the pod
  network, and waiting for PHP-FPM, go through the PHP container, which shares
  the network namespace.
- **`docker cp` resets existing directories.** Copying a tree onto an existing
  directory applies the owner and mode of the copied directories to it.
  `put_file` therefore copies only the new top-level entry.
- **`1-render.sh` uses `nginx -T`.** It prints the configuration with every
  include resolved, and works without a shell in both images. The output
  contains `mime.types` and `fastcgi_params` as well, which are identical.
- **`1-render.sh` ignores indentation and blank lines.** They carry no
  meaning for Nginx, and the templates in `entrypoint/templates/` lay out the
  server blocks differently than the shell scripts of earlier versions did.
- **The entrypoint logs to `/dev/stdout`.** When rendering the configuration,
  `[info]` lines and the banner end up in the same stream — `clean()` in
  `1-render.sh` filters them out.
- **Nginx only passes existing scripts to PHP-FPM** (`try_files $uri =404`).
  A request for `/index.php` reaches PHP-FPM only if Nginx itself sees the file,
  so the tests share `/application` between the containers or create an empty
  `index.php`. And they do so before the first request: `open_file_cache_errors`
  makes Nginx remember a missing file for up to 30 seconds.
- **The first container decides the owner of a shared volume.** Docker fills an
  empty volume from the image of the first container mounting it. In the Nginx
  image `/application` belongs to root, and PHP-FPM then fails on startup;
  `create_application_volume` lets PHP go first.
- **A fake FastCGI listener is useless.** Nginx then waits for
  `fastcgi_read_timeout` (240s). The end-to-end test needs real PHP-FPM.
- **The reference is broken in static mode.** Up to `5.0.1` it aborts with
  `underScoresInHeadersDirective: unbound variable`; `1-render.sh` reports that
  as "only the candidate renders" instead of as a failure. That check has to
  look at the *filtered* content — despite the crash the output file is not
  empty, because the banner and the `[info]` lines are in it.

## Counter-check

Green tests prove little unless it is clear that they can fail. Against 5.0.1
they find the bugs which have been fixed since:

```bash
CANDIDATE_IMAGE=harbor.flownative.io/docker/nginx:5.0.1 ./2-nginx-t.sh    # 4 failures
CANDIDATE_IMAGE=harbor.flownative.io/docker/nginx:5.0.1 ./4-php-fpm.sh    # "no live upstreams"
CANDIDATE_IMAGE=harbor.flownative.io/docker/nginx:5.0.1 ./6-shutdown.sh   # killed after 30s
```
