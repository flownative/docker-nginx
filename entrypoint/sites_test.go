package main

import (
	"strings"
	"testing"
)

// Every template has to render with all optional parts switched on and with
// all of them switched off, without leaving an action or "<no value>" behind.
func TestTemplatesRender(t *testing.T) {
	full := flowSite{
		ApplicationPath:          "/application",
		CustomLocationBlock:      "location /custom { return 204; }",
		WellKnownPHPPaths:        []string{"oauth-protected-resource"},
		StaticFilesLifetime:      "6M",
		AuthBasic:                &authBasic{Realm: "Staging", UserFile: "/etc/.htpasswd"},
		HSTS:                     `add_header Strict-Transport-Security "max-age=1" always;`,
		DynamicAccessLog:         "access_log /dev/stdout main_ext;",
		StaticAccessLog:          "access_log /dev/stdout main_ext;",
		PHPLocationMatches:       []string{"= /index.php", "= /api.php"},
		PHPEntryPointsRestricted: true,
		PHPFPMHost:               "127.0.0.1",
		PHPFPMPort:               "9000",
		FlowContext:              "Production",
		TrustedProxies:           "10.0.0.0/8",
		ErrorPage:                &errorPage{Codes: "502 503", Target: "https://example.com/error.html"},
		Cache:                    &fastCGICache{Name: "application", DefaultLifetime: "5s", UseStaleOptions: "updating", BackgroundUpdate: "off"},

		PersistentResourcesBasePath: "/_Resources/Persistent/",
		Resolver:                    "8.8.8.8",
		ResourcesCacheValid:         "proxy_cache_valid 200 1h;",
		AssetProxy:                  &assetProxy{Description: "pass to the asset proxy", Target: "https://assets.example.com"},
	}
	fallback := full
	fallback.AssetProxy = nil
	fallback.FallbackBaseURI = "https://old.example.com/"

	tests := []struct {
		template string
		data     any
		want     []string
	}{
		{"flow-site.conf", full, []string{"location /custom", "auth_basic \"Staging\";", "location = /api.php", "error_page 502 503", "fastcgi_cache application;", "proxy_pass https://assets.example.com/"}},
		{"flow-site.conf", fallback, []string{"location @fallback", "set $assetUri https://old.example.com/$1;"}},
		{"flow-site.conf", flowSite{PHPLocationMatches: []string{`~ \.php$`}}, []string{`location ~ \.php$ {`, "try_files $uri =404;"}},
		{"static-site.conf", staticSite{StaticRoot: "/srv", AuthBasic: full.AuthBasic, UnderscoresInHeaders: true}, []string{"root /srv;", "auth_basic", "underscores_in_headers on;"}},
		{"static-site.conf", staticSite{StaticRoot: "/srv"}, []string{"underscores_in_headers off;"}},
		{"status.conf", statusSite{Port: "8081"}, []string{"listen *:8081;"}},
		{"custom-metrics.conf", customMetricsSite{Port: "8082", SourcePath: "/metrics"}, []string{"listen *:8082;", "location /metrics {"}},
	}
	for _, test := range tests {
		var rendered strings.Builder
		if err := templates.ExecuteTemplate(&rendered, test.template, test.data); err != nil {
			t.Fatalf("%s: %v", test.template, err)
		}
		output := rendered.String()
		for _, leftover := range []string{"{{", "}}", "<no value>"} {
			if strings.Contains(output, leftover) {
				t.Errorf("%s: %q left in the output:\n%s", test.template, leftover, output)
			}
		}
		for _, want := range test.want {
			if !strings.Contains(output, want) {
				t.Errorf("%s: %q missing in the output:\n%s", test.template, want, output)
			}
		}
	}
}
