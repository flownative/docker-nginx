package main

import (
	"errors"
	"fmt"
	"io/fs"
	"os"

	"github.com/a8m/envsubst"
)

// initializeNginx renders nginx.conf from its template.
func initializeNginx() error {
	logInfo("Nginx: Initializing ...")
	confPath := os.Getenv("NGINX_CONF_PATH")

	// Nginx always logs to stdout / stderr. The files are for setups which
	// read the logs from a volume shared with another container; that one is
	// responsible for rotating them, for example with logrotate's
	// "copytruncate", as Nginx is never told to reopen them.
	os.Setenv("NGINX_ERROR_LOG_FILE_DIRECTIVE", "")
	if isBooleanYes(os.Getenv("NGINX_LOG_FILES_ENABLE")) {
		logInfo("Nginx: Writing log files to " + os.Getenv("FLOWNATIVE_LOG_PATH") + " in addition to stdout / stderr ...")
		os.Setenv("NGINX_ERROR_LOG_FILE_DIRECTIVE", "error_log "+os.Getenv("FLOWNATIVE_LOG_PATH")+"/nginx-error.log "+os.Getenv("NGINX_ERROR_LOG_LEVEL")+";")
	}

	// The template escapes Nginx' own variables as "$$var", which envsubst
	// turns into "$var".
	config, err := envsubst.ReadFile(confPath + "/nginx.conf.template")
	if err != nil {
		return fmt.Errorf("Nginx: Could not render nginx.conf: %w", err)
	}
	if err := os.WriteFile(confPath+"/nginx.conf", config, 0o644); err != nil {
		return err
	}

	err = os.Rename(confPath+"/mime.types.template", confPath+"/mime.types")
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return nil
}
