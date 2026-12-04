package main

import (
	"encoding/base64"
	"fmt"
	"os"
	"regexp"
	"strings"
)

// The configuration blocks below use {{NAME}} for values filled in by fill().
// Their whitespace is kept exactly as earlier versions rendered it, including
// the indentation left behind by empty values.

var placeholder = regexp.MustCompile(`\{\{[A-Z_]+\}\}`)

// fill replaces the {{NAME}} placeholders of a block. A placeholder without a
// value is a programming error.
func fill(block string, values map[string]string) string {
	return placeholder.ReplaceAllStringFunc(block, func(match string) string {
		value, ok := values[strings.Trim(match, "{}")]
		if !ok {
			panic("no value for placeholder " + match)
		}
		return value
	})
}

// siteSettings holds what the configuration blocks share.
type siteSettings struct {
	confPath                  string
	hsts                      string
	authBasicDirectives       string
	underscoresInHeaders      string
	dynamicAccessLogDirective string
	staticAccessLogDirective  string
	phpEntryPoints            []string
	phpEntryPointsRestricted  bool
}

// initializeSites writes the server blocks to sites-enabled.
func initializeSites() error {
	logInfo("Nginx: Setting up site configuration ...")
	logInfo("Nginx: Mode is " + os.Getenv("BEACH_NGINX_MODE"))

	settings := siteSettings{confPath: os.Getenv("NGINX_CONF_PATH")}

	if isBooleanYes(os.Getenv("NGINX_ENABLE_UNDERSCORES_IN_HEADERS")) {
		logInfo("Nginx: Enabling underscores in headers ...")
		settings.underscoresInHeaders = "underscores_in_headers on;"
	} else {
		settings.underscoresInHeaders = "underscores_in_headers off;"
	}

	// Parsed in both modes, so that invalid entries are reported in static
	// mode as well; the custom metrics server stays unrestricted
	settings.phpEntryPoints, settings.phpEntryPointsRestricted = phpEntryPoints(os.Getenv("NGINX_PHP_ENTRY_POINTS"))

	if err := settings.initializeAuthBasic(); err != nil {
		return err
	}

	var err error
	if os.Getenv("BEACH_NGINX_MODE") == "Flow" {
		err = settings.writeFlowSite()
	} else {
		err = settings.writeStaticSite()
	}
	if err != nil {
		return err
	}

	if os.Getenv("BEACH_NGINX_STATUS_ENABLE") == "true" {
		return settings.writeStatusSites()
	}
	return nil
}

func (s *siteSettings) write(filename, content string) error {
	return os.WriteFile(s.confPath+"/sites-enabled/"+filename, []byte(content), 0o644)
}

// initializeAuthBasic writes the user file for HTTP Basic Auth and sets the
// directives which enable it, unless NGINX_AUTH_BASIC_REALM is "off".
func (s *siteSettings) initializeAuthBasic() error {
	realm := os.Getenv("NGINX_AUTH_BASIC_REALM")
	if realm == "off" {
		return nil
	}

	logInfo("Nginx: Enabling HTTP Basic Auth with realm " + realm + " ...")
	hashedPassword, err := decodeBase64(os.Getenv("NGINX_AUTH_BASIC_ENCODED_HASHED_PASSWORD"))
	if err != nil {
		return fmt.Errorf("Nginx: NGINX_AUTH_BASIC_ENCODED_HASHED_PASSWORD is not valid base64: %w", err)
	}
	userFile := s.confPath + "/.htpasswd"
	content := os.Getenv("NGINX_AUTH_BASIC_USERNAME") + ":" + strings.TrimRight(string(hashedPassword), "\n") + "\n"
	if err := os.WriteFile(userFile, []byte(content), 0o644); err != nil {
		return err
	}

	s.authBasicDirectives = "auth_basic \"" + realm + "\";\n    auth_basic_user_file \"" + userFile + "\";"
	return nil
}

// decodeBase64 decodes standard base64 and ignores line breaks.
func decodeBase64(value string) ([]byte, error) {
	return base64.StdEncoding.DecodeString(strings.NewReplacer("\n", "", "\r", "").Replace(value))
}

func (s *siteSettings) writeFlowSite() error {
	logInfo("Nginx: Enabling Flow site configuration ...")

	if isBooleanYes(os.Getenv("NGINX_STRICT_TRANSPORT_SECURITY_ENABLE")) {
		maxAge := os.Getenv("NGINX_STRICT_TRANSPORT_SECURITY_MAX_AGE")
		if isBooleanYes(os.Getenv("NGINX_STRICT_TRANSPORT_SECURITY_PRELOAD")) {
			logInfo("Nginx: Enabling Strict Transport Security with preloading, max-age=" + maxAge + " ...")
			s.hsts = `add_header Strict-Transport-Security "max-age=` + maxAge + `; preload" always;`
		} else {
			logInfo("Nginx: Enabling Strict Transport Security without preloading, max-age=" + maxAge + " ...")
			s.hsts = `add_header Strict-Transport-Security "max-age=` + maxAge + `" always;`
		}
	}

	var site strings.Builder
	site.WriteString(fill(flowServerStart, map[string]string{
		"APPLICATION_PATH": os.Getenv("BEACH_APPLICATION_PATH"),
	}))

	if encoded := os.Getenv("NGINX_CUSTOM_LOCATION_BLOCK_BASE64"); encoded != "" {
		logInfo("Nginx: Enabling custom location block ...")
		block, err := decodeBase64(encoded)
		if err != nil {
			return fmt.Errorf("Nginx: NGINX_CUSTOM_LOCATION_BLOCK_BASE64 is not valid base64: %w", err)
		}
		site.Write(block)
	}

	for _, path := range wellKnownPhpPaths(os.Getenv("NGINX_WELL_KNOWN_PHP_PATHS")) {
		site.WriteString(fill(flowWellKnownLocation, map[string]string{"PATH": path}))
	}

	site.WriteString(fill(flowFixedLocations, map[string]string{
		"STATIC_FILES_LIFETIME": os.Getenv("NGINX_STATIC_FILES_LIFETIME"),
	}))

	if s.authBasicDirectives != "" {
		// Indented like the other directives of this server block
		for _, line := range strings.Split(s.authBasicDirectives, "\n") {
			site.WriteString("            " + strings.TrimLeft(line, " ") + "\n")
		}
	}

	s.initializeAccessLog()
	site.WriteString("\n    " + s.staticAccessLogDirective + "\n\n")

	if os.Getenv("NGINX_CUSTOM_ERROR_PAGE_TARGET") != "" {
		logInfo("Nginx: Enabling custom error page pointing to " + os.Getenv("NGINX_CUSTOM_ERROR_PAGE_TARGET") + " ...")
	}
	if isBooleanYes(os.Getenv("NGINX_CACHE_ENABLE")) {
		logInfo("Nginx: Enabling FastCGI cache ...")
	}

	if !s.phpEntryPointsRestricted {
		site.WriteString(s.phpLocation(`~ \.php$`))
	} else {
		for _, entryPoint := range s.phpEntryPoints {
			site.WriteString(s.phpLocation("= " + entryPoint))
		}
		site.WriteString(phpDenyLocation)
	}

	site.WriteString(s.persistentResourcesLocations())

	site.WriteString(fill(flowServerEnd, map[string]string{
		"STATIC_ACCESS_LOG":     s.staticAccessLogDirective,
		"STATIC_FILES_LIFETIME": os.Getenv("NGINX_STATIC_FILES_LIFETIME"),
	}))

	return s.write("site.conf", site.String())
}

// initializeAccessLog sets the access_log directives of the Flow site.
func (s *siteSettings) initializeAccessLog() {
	if !isBooleanYes(os.Getenv("NGINX_ACCESS_LOG_ENABLE")) {
		logInfo("Nginx: Access log is disabled")
	} else {
		format, filename := "main_ext", "nginx-access.log"
		if os.Getenv("NGINX_ACCESS_LOG_FORMAT") == "json" {
			logInfo("Nginx: Enabling access log using format 'json' ...")
			format, filename = "main_json", "nginx-access.json.log"
		} else {
			logInfo("Nginx: Enabling access log using format 'default' ...")
		}
		// No buffer for stdout: all workers share the pipe, and only writes up
		// to 4 KB are atomic there, so buffered chunks would tear lines apart.
		s.dynamicAccessLogDirective = "    access_log /dev/stdout " + format + " if=$status_is_enabled_for_access_log;"
		if isBooleanYes(os.Getenv("NGINX_LOG_FILES_ENABLE")) {
			s.dynamicAccessLogDirective += " access_log " + os.Getenv("FLOWNATIVE_LOG_PATH") + "/" + filename + " " + format + " buffer=256k flush=5s if=$status_is_enabled_for_access_log;"
		}
	}

	if os.Getenv("NGINX_ACCESS_LOG_MODE") == "all" {
		logInfo("Nginx: Enabling access log for all types of requests ...")
		s.staticAccessLogDirective = s.dynamicAccessLogDirective
	}
}

// phpLocation renders a location block which passes requests to PHP-FPM.
func (s *siteSettings) phpLocation(match string) string {
	values := map[string]string{
		"MATCH":                   match,
		"HSTS":                    s.hsts,
		"PHP_FPM_HOST":            os.Getenv("BEACH_PHP_FPM_HOST"),
		"PHP_FPM_PORT":            os.Getenv("BEACH_PHP_FPM_PORT"),
		"DYNAMIC_ACCESS_LOG":      s.dynamicAccessLogDirective,
		"ERROR_PAGE_CODES":        os.Getenv("NGINX_CUSTOM_ERROR_PAGE_CODES"),
		"ERROR_PAGE_TARGET":       os.Getenv("NGINX_CUSTOM_ERROR_PAGE_TARGET"),
		"FLOW_CONTEXT":            os.Getenv("FLOW_CONTEXT"),
		"APPLICATION_PATH":        os.Getenv("BEACH_APPLICATION_PATH"),
		"TRUSTED_PROXIES":         os.Getenv("FLOW_HTTP_TRUSTED_PROXIES"),
		"CACHE_NAME":              os.Getenv("NGINX_CACHE_NAME"),
		"CACHE_DEFAULT_LIFETIME":  os.Getenv("NGINX_CACHE_DEFAULT_LIFETIME"),
		"CACHE_USE_STALE_OPTIONS": os.Getenv("NGINX_CACHE_USE_STALE_OPTIONS"),
		"CACHE_BACKGROUND_UPDATE": os.Getenv("NGINX_CACHE_BACKGROUND_UPDATE"),
	}

	location := fill(phpLocationStart, values)
	if os.Getenv("NGINX_CUSTOM_ERROR_PAGE_TARGET") != "" {
		location += fill(phpLocationErrorPage, values)
	}
	location += fill(phpLocationParameters, values)
	if isBooleanYes(os.Getenv("NGINX_CACHE_ENABLE")) {
		location += fill(phpLocationCache, values)
	}
	return location + "    }\n"
}

// persistentResourcesLocations renders the locations for persistent
// resources: passed to an asset proxy or GCS, with a fallback URI, or
// served from the local file system.
func (s *siteSettings) persistentResourcesLocations() string {
	cacheValidDirectives := ""
	if valid := os.Getenv("NGINX_CACHE_RESOURCES_VALID"); valid != "" {
		logInfo("Nginx: Caching persistent resources for " + valid + ", ignoring upstream cache headers ...")
		cacheValidDirectives = "proxy_ignore_headers Cache-Control Expires; proxy_cache_valid 200 " + valid + ";"
	}

	values := map[string]string{
		"BASE_PATH":             os.Getenv("BEACH_PERSISTENT_RESOURCES_BASE_PATH"),
		"RESOLVER":              os.Getenv("BEACH_ASSET_PROXY_RESOLVER"),
		"HSTS":                  s.hsts,
		"STATIC_FILES_LIFETIME": os.Getenv("NGINX_STATIC_FILES_LIFETIME"),
		"CACHE_VALID":           cacheValidDirectives,
		"STATIC_ACCESS_LOG":     s.staticAccessLogDirective,
		"FALLBACK_BASE_URI":     os.Getenv("BEACH_PERSISTENT_RESOURCES_FALLBACK_BASE_URI"),
	}

	switch {
	case os.Getenv("BEACH_ASSET_PROXY_ENDPOINT") != "":
		values["COMMENT"] = "pass persistent resource requests to the custom endpoint (S3, Minio, GCS ...)"
		values["TARGET"] = os.Getenv("BEACH_ASSET_PROXY_ENDPOINT")
		return fill(assetProxyLocations, values)
	case os.Getenv("BEACH_GOOGLE_CLOUD_STORAGE_PUBLIC_BUCKET") != "":
		values["COMMENT"] = "pass persistent resource requests to GCS"
		values["TARGET"] = "https://storage.googleapis.com/" + os.Getenv("BEACH_GOOGLE_CLOUD_STORAGE_PUBLIC_BUCKET")
		return fill(assetProxyLocations, values)
	case os.Getenv("BEACH_PERSISTENT_RESOURCES_FALLBACK_BASE_URI") != "":
		return fill(fallbackLocations, values)
	default:
		return fill(localResourcesLocation, values)
	}
}

func (s *siteSettings) writeStaticSite() error {
	logInfo("Nginx: Enabling static site configuration with root at " + os.Getenv("NGINX_STATIC_ROOT") + " ...")
	return s.write("default.conf", fill(staticServer, map[string]string{
		"STATIC_ROOT":            os.Getenv("NGINX_STATIC_ROOT"),
		"AUTH_BASIC":             s.authBasicDirectives,
		"UNDERSCORES_IN_HEADERS": s.underscoresInHeaders,
	}))
}

// writeStatusSites writes the server with the status endpoint and, if
// enabled, the one with the custom metrics endpoint.
func (s *siteSettings) writeStatusSites() error {
	port := os.Getenv("BEACH_NGINX_STATUS_PORT")
	logInfo("Nginx: Enabling status endpoint / status on port " + port + " ...")
	if err := s.write("status.conf", fill(statusServer, map[string]string{"PORT": port})); err != nil {
		return err
	}

	if os.Getenv("BEACH_NGINX_CUSTOM_METRICS_ENABLE") != "true" {
		return nil
	}
	targetPort := os.Getenv("BEACH_NGINX_CUSTOM_METRICS_TARGET_PORT")
	logInfo("Nginx: Enabling custom metrics endpoint on port " + targetPort + " ...")
	return s.write("custom_metrics.conf", fill(customMetricsServer, map[string]string{
		"PORT":             targetPort,
		"SOURCE_PATH":      os.Getenv("BEACH_NGINX_CUSTOM_METRICS_SOURCE_PATH"),
		"PHP_FPM_HOST":     os.Getenv("BEACH_PHP_FPM_HOST"),
		"PHP_FPM_PORT":     os.Getenv("BEACH_PHP_FPM_PORT"),
		"FLOW_CONTEXT":     os.Getenv("FLOW_CONTEXT"),
		"APPLICATION_PATH": os.Getenv("BEACH_APPLICATION_PATH"),
		"TRUSTED_PROXIES":  os.Getenv("FLOW_HTTP_TRUSTED_PROXIES"),
	}))
}
