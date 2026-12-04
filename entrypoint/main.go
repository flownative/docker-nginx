// Command entrypoint renders the Nginx configuration from environment
// variables and then replaces itself with the Nginx master process.
//
// The image contains no shell, so this is the only code which runs before
// Nginx. Any command other than "run" is executed after the configuration
// has been rendered, for example "nginx -t" or "nginx -T".
package main

import (
	"fmt"
	"os"
	"os/exec"
	"strings"
	"syscall"
)

func main() {
	printBanner("NGINX")

	if err := run(os.Args[1:]); err != nil {
		logError(err.Error())
		os.Exit(1)
	}
}

func run(args []string) error {
	setNginxEnvironment()
	setLegacyEnvironment()

	if err := initializeNginx(); err != nil {
		return err
	}
	if err := initializeSites(); err != nil {
		return err
	}

	// Earlier versions checked for "run" anywhere in the arguments, case
	// insensitively, so "docker run flownative/nginx run" keeps working.
	if strings.Contains(strings.ToLower(strings.Join(args, " ")), "run") {
		return startNginx()
	}
	return execCommand(args)
}

// startNginx replaces this process with the Nginx master process, which
// becomes PID 1 and receives the container's stop signal directly. SIGQUIT
// makes it finish open requests before exiting.
func startNginx() error {
	logInfo("Nginx: Starting ...")
	confPath := os.Getenv("NGINX_CONF_PATH")
	binary := os.Getenv("NGINX_BASE_PATH") + "/sbin/nginx"
	args := []string{binary, "-e", "stderr", "-c", confPath + "/nginx.conf", "-p", confPath}
	return syscall.Exec(binary, args, os.Environ())
}

func execCommand(args []string) error {
	if len(args) == 0 {
		return nil
	}
	binary, err := exec.LookPath(args[0])
	if err != nil {
		fmt.Fprintf(os.Stderr, "%s: command not found\n", args[0])
		os.Exit(127)
	}
	return syscall.Exec(binary, args, os.Environ())
}
