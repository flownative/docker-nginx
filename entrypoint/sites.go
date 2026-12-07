package main

import (
	"embed"
	"encoding/base64"
	"fmt"
	"os"
	"strings"
	"text/template"
)

// The server blocks live in templates/, one file per configuration file in
// sites-enabled. They are compiled into the binary, so that the image needs
// nothing but the entrypoint to render them.
//
//go:embed templates/*.conf
var templateFiles embed.FS

var templates = template.Must(template.New("").Option("missingkey=error").ParseFS(templateFiles, "templates/*.conf"))

type authBasic struct {
	Realm    string
	UserFile string
}

type errorPage struct {
	Codes  string
	Target string
}

type fastCGICache struct {
	Name             string
	DefaultLifetime  string
	UseStaleOptions  string
	BackgroundUpdate string
}

type assetProxy struct {
	Description string
	Target      string
}

// flowSite holds the values of templates/flow-site.conf. Optional parts are
// nil or empty when they are disabled.
type flowSite struct {
	ApplicationPath     string
	CustomLocationBlock string
	WellKnownPHPPaths   []string
	StaticFilesLifetime string
	AuthBasic           *authBasic
	HSTS                string
	DynamicAccessLog    string
	StaticAccessLog     string

	PHPLocationMatches       []string
	PHPEntryPointsRestricted bool
	PHPFPMHost               string
	PHPFPMPort               string
	FlowContext              string
	TrustedProxies           string
	ErrorPage                *errorPage
	Cache                    *fastCGICache

	PersistentResourcesBasePath string
	Resolver                    string
	ResourcesCacheValid         string
	AssetProxy                  *assetProxy
	FallbackBaseURI             string
}

type staticSite struct {
	StaticRoot           string
	AuthBasic            *authBasic
	UnderscoresInHeaders bool
}

type statusSite struct {
	Port string
}

type customMetricsSite struct {
	Port            string
	SourcePath      string
	PHPFPMHost      string
	PHPFPMPort      string
	FlowContext     string
	ApplicationPath string
	TrustedProxies  string
}

// initializeSites writes the server blocks to sites-enabled.
func initializeSites() error {
	logInfo("Nginx: Setting up site configuration ...")
	logInfo("Nginx: Mode is " + os.Getenv("BEACH_NGINX_MODE"))
	confPath := os.Getenv("NGINX_CONF_PATH")

	underscoresInHeaders := isBooleanYes(os.Getenv("NGINX_ENABLE_UNDERSCORES_IN_HEADERS"))
	if underscoresInHeaders {
		logInfo("Nginx: Enabling underscores in headers ...")
	}

	// Parsed in both modes, so that invalid entries are reported in static
	// mode as well
	entryPoints, restricted := phpEntryPoints(os.Getenv("NGINX_PHP_ENTRY_POINTS"))

	auth, err := initializeAuthBasic(confPath)
	if err != nil {
		return err
	}

	if os.Getenv("BEACH_NGINX_MODE") == "Flow" {
		site, err := newFlowSite(auth, entryPoints, restricted)
		if err != nil {
			return err
		}
		err = writeSite(confPath, "site.conf", "flow-site.conf", site)
		if err != nil {
			return err
		}
	} else {
		logInfo("Nginx: Enabling static site configuration with root at " + os.Getenv("NGINX_STATIC_ROOT") + " ...")
		err := writeSite(confPath, "default.conf", "static-site.conf", staticSite{
			StaticRoot:           os.Getenv("NGINX_STATIC_ROOT"),
			AuthBasic:            auth,
			UnderscoresInHeaders: underscoresInHeaders,
		})
		if err != nil {
			return err
		}
	}

	if os.Getenv("BEACH_NGINX_STATUS_ENABLE") == "true" {
		return writeStatusSites(confPath)
	}
	return nil
}

// writeSite renders a template into a file in sites-enabled.
func writeSite(confPath, filename, templateName string, data any) error {
	var content strings.Builder
	if err := templates.ExecuteTemplate(&content, templateName, data); err != nil {
		return fmt.Errorf("Nginx: Could not render %s: %w", filename, err)
	}
	return os.WriteFile(confPath+"/sites-enabled/"+filename, []byte(content.String()), 0o644)
}

// initializeAuthBasic writes the user file for HTTP Basic Auth, unless
// NGINX_AUTH_BASIC_REALM is "off".
func initializeAuthBasic(confPath string) (*authBasic, error) {
	realm := os.Getenv("NGINX_AUTH_BASIC_REALM")
	if realm == "off" {
		return nil, nil
	}

	logInfo("Nginx: Enabling HTTP Basic Auth with realm " + realm + " ...")
	hashedPassword, err := decodeBase64(os.Getenv("NGINX_AUTH_BASIC_ENCODED_HASHED_PASSWORD"))
	if err != nil {
		return nil, fmt.Errorf("Nginx: NGINX_AUTH_BASIC_ENCODED_HASHED_PASSWORD is not valid base64: %w", err)
	}
	userFile := confPath + "/.htpasswd"
	content := os.Getenv("NGINX_AUTH_BASIC_USERNAME") + ":" + strings.TrimRight(string(hashedPassword), "\n") + "\n"
	if err := os.WriteFile(userFile, []byte(content), 0o644); err != nil {
		return nil, err
	}
	return &authBasic{Realm: realm, UserFile: userFile}, nil
}

// decodeBase64 decodes standard base64 and ignores line breaks.
func decodeBase64(value string) ([]byte, error) {
	return base64.StdEncoding.DecodeString(strings.NewReplacer("\n", "", "\r", "").Replace(value))
}

// newFlowSite collects the values of the Flow site and logs what is enabled.
func newFlowSite(auth *authBasic, entryPoints []string, restricted bool) (flowSite, error) {
	logInfo("Nginx: Enabling Flow site configuration ...")

	site := flowSite{
		ApplicationPath:             os.Getenv("BEACH_APPLICATION_PATH"),
		StaticFilesLifetime:         os.Getenv("NGINX_STATIC_FILES_LIFETIME"),
		AuthBasic:                   auth,
		PHPEntryPointsRestricted:    restricted,
		PHPFPMHost:                  os.Getenv("BEACH_PHP_FPM_HOST"),
		PHPFPMPort:                  os.Getenv("BEACH_PHP_FPM_PORT"),
		FlowContext:                 os.Getenv("FLOW_CONTEXT"),
		TrustedProxies:              os.Getenv("FLOW_HTTP_TRUSTED_PROXIES"),
		PersistentResourcesBasePath: os.Getenv("BEACH_PERSISTENT_RESOURCES_BASE_PATH"),
		Resolver:                    os.Getenv("BEACH_ASSET_PROXY_RESOLVER"),
		FallbackBaseURI:             os.Getenv("BEACH_PERSISTENT_RESOURCES_FALLBACK_BASE_URI"),
	}

	if isBooleanYes(os.Getenv("NGINX_STRICT_TRANSPORT_SECURITY_ENABLE")) {
		maxAge := os.Getenv("NGINX_STRICT_TRANSPORT_SECURITY_MAX_AGE")
		if isBooleanYes(os.Getenv("NGINX_STRICT_TRANSPORT_SECURITY_PRELOAD")) {
			logInfo("Nginx: Enabling Strict Transport Security with preloading, max-age=" + maxAge + " ...")
			site.HSTS = `add_header Strict-Transport-Security "max-age=` + maxAge + `; preload" always;`
		} else {
			logInfo("Nginx: Enabling Strict Transport Security without preloading, max-age=" + maxAge + " ...")
			site.HSTS = `add_header Strict-Transport-Security "max-age=` + maxAge + `" always;`
		}
	}

	if encoded := os.Getenv("NGINX_CUSTOM_LOCATION_BLOCK_BASE64"); encoded != "" {
		logInfo("Nginx: Enabling custom location block ...")
		block, err := decodeBase64(encoded)
		if err != nil {
			return site, fmt.Errorf("Nginx: NGINX_CUSTOM_LOCATION_BLOCK_BASE64 is not valid base64: %w", err)
		}
		site.CustomLocationBlock = string(block)
	}

	site.WellKnownPHPPaths = wellKnownPhpPaths(os.Getenv("NGINX_WELL_KNOWN_PHP_PATHS"))

	site.DynamicAccessLog, site.StaticAccessLog = accessLogDirectives()

	if target := os.Getenv("NGINX_CUSTOM_ERROR_PAGE_TARGET"); target != "" {
		logInfo("Nginx: Enabling custom error page pointing to " + target + " ...")
		site.ErrorPage = &errorPage{Codes: os.Getenv("NGINX_CUSTOM_ERROR_PAGE_CODES"), Target: target}
	}
	if isBooleanYes(os.Getenv("NGINX_CACHE_ENABLE")) {
		logInfo("Nginx: Enabling FastCGI cache ...")
		site.Cache = &fastCGICache{
			Name:             os.Getenv("NGINX_CACHE_NAME"),
			DefaultLifetime:  os.Getenv("NGINX_CACHE_DEFAULT_LIFETIME"),
			UseStaleOptions:  os.Getenv("NGINX_CACHE_USE_STALE_OPTIONS"),
			BackgroundUpdate: os.Getenv("NGINX_CACHE_BACKGROUND_UPDATE"),
		}
	}

	if restricted {
		for _, entryPoint := range entryPoints {
			site.PHPLocationMatches = append(site.PHPLocationMatches, "= "+entryPoint)
		}
	} else {
		site.PHPLocationMatches = []string{`~ \.php$`}
	}

	if valid := os.Getenv("NGINX_CACHE_RESOURCES_VALID"); valid != "" {
		logInfo("Nginx: Caching persistent resources for " + valid + ", ignoring upstream cache headers ...")
		site.ResourcesCacheValid = "proxy_ignore_headers Cache-Control Expires; proxy_cache_valid 200 " + valid + ";"
	}
	if endpoint := os.Getenv("BEACH_ASSET_PROXY_ENDPOINT"); endpoint != "" {
		site.AssetProxy = &assetProxy{
			Description: "pass persistent resource requests to the custom endpoint (S3, Minio, GCS ...)",
			Target:      endpoint,
		}
	} else if bucket := os.Getenv("BEACH_GOOGLE_CLOUD_STORAGE_PUBLIC_BUCKET"); bucket != "" {
		site.AssetProxy = &assetProxy{
			Description: "pass persistent resource requests to GCS",
			Target:      "https://storage.googleapis.com/" + bucket,
		}
	}

	return site, nil
}

// accessLogDirectives returns the access_log directives for the PHP
// locations and, with NGINX_ACCESS_LOG_MODE "all", for static files.
func accessLogDirectives() (dynamic, static string) {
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
		dynamic = "access_log /dev/stdout " + format + " if=$status_is_enabled_for_access_log;"
		if isBooleanYes(os.Getenv("NGINX_LOG_FILES_ENABLE")) {
			dynamic += " access_log " + os.Getenv("FLOWNATIVE_LOG_PATH") + "/" + filename + " " + format + " buffer=256k flush=5s if=$status_is_enabled_for_access_log;"
		}
	}

	if os.Getenv("NGINX_ACCESS_LOG_MODE") == "all" {
		logInfo("Nginx: Enabling access log for all types of requests ...")
		static = dynamic
	}
	return dynamic, static
}

// writeStatusSites writes the server with the status endpoint and, if
// enabled, the one with the custom metrics endpoint.
func writeStatusSites(confPath string) error {
	port := os.Getenv("BEACH_NGINX_STATUS_PORT")
	logInfo("Nginx: Enabling status endpoint / status on port " + port + " ...")
	if err := writeSite(confPath, "status.conf", "status.conf", statusSite{Port: port}); err != nil {
		return err
	}

	if os.Getenv("BEACH_NGINX_CUSTOM_METRICS_ENABLE") != "true" {
		return nil
	}
	targetPort := os.Getenv("BEACH_NGINX_CUSTOM_METRICS_TARGET_PORT")
	logInfo("Nginx: Enabling custom metrics endpoint on port " + targetPort + " ...")
	return writeSite(confPath, "custom_metrics.conf", "custom-metrics.conf", customMetricsSite{
		Port:            targetPort,
		SourcePath:      os.Getenv("BEACH_NGINX_CUSTOM_METRICS_SOURCE_PATH"),
		PHPFPMHost:      os.Getenv("BEACH_PHP_FPM_HOST"),
		PHPFPMPort:      os.Getenv("BEACH_PHP_FPM_PORT"),
		FlowContext:     os.Getenv("FLOW_CONTEXT"),
		ApplicationPath: os.Getenv("BEACH_APPLICATION_PATH"),
		TrustedProxies:  os.Getenv("FLOW_HTTP_TRUSTED_PROXIES"),
	})
}
