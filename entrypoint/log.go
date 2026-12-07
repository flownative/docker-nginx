package main

import (
	"fmt"
	"os"
	"strings"
)

func logInfo(message string)  { fmt.Println("[info] " + message) }
func logWarn(message string)  { fmt.Println("[warn] " + message) }
func logError(message string) { fmt.Println("[error] " + message) }

// printBanner prints the Flownative banner, unless BANNER_FLOWNATIVE_SKIP is set.
func printBanner(imageName string) {
	if os.Getenv("BANNER_FLOWNATIVE_SKIP") != "" {
		return
	}
	const (
		white = "\x1b[38;5;255;255;255m"
		red   = "\x1b[38;5;196;48;5;196m"
		grey  = "\x1b[38;5;7m"
		reset = "\x1b[0m"
	)
	empty := strings.Repeat(" ", 45)
	fmt.Println(white + "        " + reset + grey + empty + reset)
	fmt.Println(red + "       " + reset + white + fmt.Sprintf("   %-41s ", imageName) + reset)
	fmt.Println(red + "       " + reset + grey + "   This Docker image was handcrafted for you " + reset)
	fmt.Println(red + "       " + reset + grey + "   by Flownative.         www.flownative.com " + reset)
	fmt.Println(white + "        " + reset + grey + empty + reset)
}
