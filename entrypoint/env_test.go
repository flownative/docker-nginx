package main

import (
	"regexp"
	"slices"
	"strings"
	"testing"
)

func TestPhpEntryPoints(t *testing.T) {
	tests := []struct {
		value          string
		wantEntries    []string
		wantRestricted bool
	}{
		{"", nil, false},
		{"/index.php", []string{"/index.php"}, true},
		{"/backend/api.php  /mail.php /index.php /mail.php", []string{"/backend/api.php", "/mail.php", "/index.php"}, true},
		{"/Index.php /index.php", []string{"/Index.php"}, true},
		{"/index.php ../x.php /a/../x.php /foo.txt /bad{x}.php relative.php /_Resources/Static/x.php /_resources/x.php //x.php", []string{"/index.php"}, true},
		{"../x.php /foo.txt", nil, true},
		{"/index.php\n/second-line.php", []string{"/index.php"}, true},
	}
	for _, test := range tests {
		entries, restricted := phpEntryPoints(test.value)
		if !slices.Equal(entries, test.wantEntries) || restricted != test.wantRestricted {
			t.Errorf("phpEntryPoints(%q) = %q, %v; want %q, %v", test.value, entries, restricted, test.wantEntries, test.wantRestricted)
		}
	}
}

func TestWellKnownPhpPaths(t *testing.T) {
	got := wellKnownPhpPaths("../secret valid/path.json bad{path} oauth-protected-resource .hidden")
	want := []string{"valid/path.json", "oauth-protected-resource"}
	if !slices.Equal(got, want) {
		t.Errorf("wellKnownPhpPaths() = %q, want %q", got, want)
	}
}

func TestIsBooleanYes(t *testing.T) {
	for _, value := range []string{"1", "yes", "YES", "true", "True", "on"} {
		if !isBooleanYes(value) {
			t.Errorf("isBooleanYes(%q) = false, want true", value)
		}
	}
	for _, value := range []string{"", "0", "no", "false", "off", "y"} {
		if isBooleanYes(value) {
			t.Errorf("isBooleanYes(%q) = true, want false", value)
		}
	}
}

func TestFillPanicsOnMissingValue(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Error("fill() did not panic on a placeholder without value")
		}
	}()
	fill("{{MISSING}}", map[string]string{})
}

func TestFillReplacesEveryPlaceholder(t *testing.T) {
	blocks := []string{flowServerStart, flowWellKnownLocation, flowFixedLocations, phpLocationStart,
		phpLocationErrorPage, phpLocationParameters, phpLocationCache, phpDenyLocation, assetProxyLocations,
		fallbackLocations, localResourcesLocation, flowServerEnd, staticServer, statusServer, customMetricsServer}
	values := map[string]string{}
	for _, block := range blocks {
		for _, name := range regexp.MustCompile(`\{\{([A-Z_]+)\}\}`).FindAllStringSubmatch(block, -1) {
			values[name[1]] = "value"
		}
	}
	for _, block := range blocks {
		if rendered := fill(block, values); strings.Contains(rendered, "{{") {
			t.Errorf("placeholder left in rendered block:\n%s", rendered)
		}
	}
}
