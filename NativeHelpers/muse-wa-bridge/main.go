package main

import (
	"os"
	"syscall"
)

func main() {
	syscall.Umask(0o077)
	args, err := parseCLI(os.Args[1:])
	if err != nil {
		emitJSON(map[string]any{"type": "error", "message": err.Error()})
		os.Exit(2)
	}
	cfg, err := loadConfig()
	if err != nil {
		emitJSON(map[string]any{"type": "error", "message": err.Error()})
		os.Exit(2)
	}
	switch args.Mode {
	case "listen":
		os.Exit(runListen(cfg))
	case "pair-qr", "pair-code":
		os.Exit(runPair(cfg, args))
	default:
		os.Exit(2)
	}
}
