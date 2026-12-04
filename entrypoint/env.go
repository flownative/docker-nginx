package main

import (
	"os"
	"regexp"
	"strings"
)

// envDefault returns the variable, or the fallback if it is unset or empty,
// like ${NAME:-fallback} in a shell.
func envDefault(name, fallback string) string {
	if value := os.Getenv(name); value != "" {
		return value
	}
	return fallback
}

// setDefault exports the variable with its value or the fallback, so that
// Nginx and commands run instead of it see the same environment.
func setDefault(name, fallback string) {
	os.Setenv(name, envDefault(name, fallback))
}

// isBooleanYes accepts "1", "yes", "true" and "on" in any case.
func isBooleanYes(value string) bool {
	switch strings.ToLower(value) {
	case "1", "yes", "true", "on":
		return true
	}
	return false
}

// words splits a list on whitespace. Only its first line counts, as with
// "read -a" in the earlier shell implementation.
func words(value string) []string {
	firstLine, _, _ := strings.Cut(value, "\n")
	return strings.Fields(firstLine)
}

func setNginxEnvironment() {
	base := os.Getenv("NGINX_BASE_PATH")
	os.Setenv("NGINX_CONF_PATH", base+"/etc")
	os.Setenv("NGINX_TMP_PATH", base+"/tmp")
	os.Setenv("NGINX_LOG_PATH", base+"/log")
	setDefault("NGINX_WORKER_PROCESSES", "auto")
	setDefault("NGINX_ERROR_LOG_LEVEL", envDefault("NGINX_LOG_LEVEL", "warn"))
	setDefault("NGINX_ACCESS_LOG_ENABLE", "false")
	setDefault("NGINX_ACCESS_LOG_MODE", "dynamic")
	setDefault("NGINX_ACCESS_LOG_FORMAT", "default")
	setDefault("NGINX_ACCESS_LOG_IGNORED_STATUS_CODES_REGEX", "^[13]")
	setDefault("NGINX_LOG_FILES_ENABLE", "false")

	setDefault("NGINX_CACHE_PATH", base+"/cache/application")
	setDefault("NGINX_CACHE_ENABLE", "no")
	setDefault("NGINX_CACHE_NAME", "application")
	setDefault("NGINX_CACHE_DEFAULT_LIFETIME", "5s")
	setDefault("NGINX_CACHE_MAX_SIZE", "1024m")
	setDefault("NGINX_CACHE_INACTIVE", "1h")
	setDefault("NGINX_CACHE_USE_STALE_OPTIONS", "updating error timeout invalid_header")
	setDefault("NGINX_CACHE_BACKGROUND_UPDATE", "off")

	setDefault("NGINX_CACHE_RESOURCES_PATH", base+"/cache/resources")
	setDefault("NGINX_CACHE_RESOURCES_MAX_SIZE", "2g")
	setDefault("NGINX_CACHE_RESOURCES_VALID", "1h")

	setDefault("NGINX_CUSTOM_ERROR_PAGE_CODES", "500 501 502 503")

	setDefault("NGINX_STATIC_FILES_LIFETIME", "6M")

	os.Setenv("PATH", os.Getenv("PATH")+":"+base+"/bin")
}

// setLegacyEnvironment sets the defaults of the BEACH_* variables and of
// those which are only used by the site configuration.
func setLegacyEnvironment() {
	setDefault("BEACH_APPLICATION_PATH", "/application")
	os.Setenv("BEACH_APPLICATION_PATH", strings.TrimSuffix(os.Getenv("BEACH_APPLICATION_PATH"), "/"))
	setDefault("BEACH_FLOW_BASE_CONTEXT", "Production")
	setDefault("BEACH_FLOW_SUB_CONTEXT", "Instance")
	os.Setenv("BEACH_FLOW_CONTEXT", os.Getenv("BEACH_FLOW_BASE_CONTEXT")+"/Beach/"+os.Getenv("BEACH_FLOW_SUB_CONTEXT"))
	setDefault("FLOW_CONTEXT", os.Getenv("BEACH_FLOW_CONTEXT"))

	setDefault("FLOW_HTTP_TRUSTED_PROXIES", envDefault("BEACH_FLOW_HTTP_TRUSTED_PROXIES", "10.0.0.0/8,127.0.0.1/32,172.16.0.0/12"))

	if bucket := os.Getenv("BEACH_GOOGLE_CLOUD_STORAGE_TARGET_BUCKET"); bucket != "" {
		os.Setenv("BEACH_GOOGLE_CLOUD_STORAGE_PUBLIC_BUCKET", bucket)
	}
	setDefault("BEACH_PERSISTENT_RESOURCES_BASE_PATH", "/_Resources/Persistent/")
	setDefault("BEACH_ASSET_PROXY_RESOLVER", "8.8.8.8")
	setDefault("BEACH_PHP_FPM_HOST", "127.0.0.1")
	setDefault("BEACH_PHP_FPM_PORT", "9000")
	setDefault("BEACH_NGINX_MODE", "Flow")
	setDefault("BEACH_NGINX_STATUS_ENABLE", "true")
	setDefault("BEACH_NGINX_STATUS_PORT", "8081")

	setDefault("BEACH_NGINX_CUSTOM_METRICS_ENABLE", "false")
	setDefault("BEACH_NGINX_CUSTOM_METRICS_SOURCE_PATH", "/metrics")
	setDefault("BEACH_NGINX_CUSTOM_METRICS_TARGET_PORT", "8082")

	setDefault("NGINX_CUSTOM_ERROR_PAGE_TARGET", os.Getenv("BEACH_NGINX_CUSTOM_ERROR_PAGE_TARGET"))

	setDefault("NGINX_STRICT_TRANSPORT_SECURITY_ENABLE", "no")
	setDefault("NGINX_STRICT_TRANSPORT_SECURITY_PRELOAD", "no")
	setDefault("NGINX_STRICT_TRANSPORT_SECURITY_MAX_AGE", "31536000")

	setDefault("NGINX_AUTH_BASIC_REALM", "off")
	setDefault("NGINX_ENABLE_UNDERSCORES_IN_HEADERS", "no")
	setDefault("NGINX_STATIC_ROOT", "/var/www/html")
}

var (
	// Entry points and .well-known paths are rendered verbatim into the
	// configuration, so only plain path characters are accepted. The checks
	// ignore case, as the earlier shell implementation did.
	validEntryPoint    = regexp.MustCompile(`(?i)^/[A-Za-z0-9_][A-Za-z0-9._/-]*\.php$`)
	validWellKnownPath = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._/-]*$`)
)

// phpEntryPoints parses NGINX_PHP_ENTRY_POINTS. restricted is true once the
// list is set, even if no entry is valid: failing closed is safer than
// falling back to running every PHP file.
func phpEntryPoints(value string) (entryPoints []string, restricted bool) {
	if value == "" {
		return nil, false
	}
	for _, entryPoint := range words(value) {
		// Entry points below /_Resources/ would take precedence over the rule
		// which keeps uploaded files from being run, so they are refused as well.
		if !validEntryPoint.MatchString(entryPoint) ||
			strings.Contains(entryPoint, "..") ||
			strings.Contains(entryPoint, "//") ||
			strings.HasPrefix(strings.ToLower(entryPoint), "/_resources/") {
			logWarn("Nginx: Ignoring invalid PHP entry point '" + entryPoint + "'")
			continue
		}
		if containsFold(entryPoints, entryPoint) {
			continue
		}
		entryPoints = append(entryPoints, entryPoint)
	}
	if len(entryPoints) == 0 {
		logWarn("Nginx: NGINX_PHP_ENTRY_POINTS contains no valid entry point, no PHP file is passed to PHP")
	} else {
		logInfo("Nginx: Passing only these PHP entry points to PHP: " + strings.Join(entryPoints, " "))
	}
	return entryPoints, true
}

// wellKnownPhpPaths parses NGINX_WELL_KNOWN_PHP_PATHS and drops invalid paths.
func wellKnownPhpPaths(value string) []string {
	var paths []string
	for _, path := range words(value) {
		if !validWellKnownPath.MatchString(path) || strings.Contains(path, "..") {
			logWarn("Nginx: Ignoring invalid .well-known path '" + path + "'")
			continue
		}
		logInfo("Nginx: Passing requests to /.well-known/" + path + " to PHP ...")
		paths = append(paths, path)
	}
	return paths
}

func containsFold(list []string, value string) bool {
	for _, item := range list {
		if strings.EqualFold(item, value) {
			return true
		}
	}
	return false
}
