package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

const (
	mediaMaxBytes = 20 * 1024 * 1024
	pairTimeoutS  = 600
)

type Config struct {
	DataDir       string
	WhatsmeowDB   string
	MessagesDB    string
	CtlSock       string
	MediaDir      string
	StateFile     string
	AllowDirs     []string
	WebhookURL    string
	WebhookKey    string
	WebhookHeader string
	DebounceS     int
}

func loadConfig() (Config, error) {
	data := strings.TrimSpace(os.Getenv("WA_DATA_DIR"))
	if data == "" {
		return Config{}, fmt.Errorf("WA_DATA_DIR is required")
	}
	abs, err := filepath.Abs(data)
	if err != nil {
		return Config{}, err
	}
	cfg := Config{
		DataDir:       abs,
		WhatsmeowDB:   filepath.Join(abs, "whatsmeow.db"),
		MessagesDB:    filepath.Join(abs, "messages.db"),
		CtlSock:       filepath.Join(abs, "ctl.sock"),
		MediaDir:      filepath.Join(abs, "media"),
		StateFile:     filepath.Join(abs, "listener_state.json"),
		WebhookURL:    firstEnv("MSG_WEBHOOK_URL"),
		WebhookKey:    firstEnv("MSG_WEBHOOK_KEY"),
		WebhookHeader: firstEnv("MSG_WEBHOOK_KEY_HEADER"),
		DebounceS:     20,
	}
	if cfg.WebhookHeader == "" {
		cfg.WebhookHeader = "Authorization: Bearer <key>"
	}
	if v := firstEnv("MSG_WEBHOOK_DEBOUNCE_S"); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 {
			cfg.DebounceS = n
		}
	}
	cfg.AllowDirs = mediaAllowDirs(abs, os.Getenv("WA_MEDIA_ALLOW_DIR"))
	loadWebhookFile(&cfg)
	return cfg, nil
}

func mediaAllowDirs(dataDir, extra string) []string {
	seen := map[string]struct{}{dataDir: {}}
	out := []string{dataDir}
	for _, part := range strings.Split(extra, ":") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		abs, err := filepath.Abs(part)
		if err != nil {
			continue
		}
		if _, ok := seen[abs]; ok {
			continue
		}
		seen[abs] = struct{}{}
		out = append(out, abs)
	}
	return out
}

func allowedMediaPath(cfg Config, file string) bool {
	resolved, err := filepath.Abs(file)
	if err != nil {
		return false
	}
	sep := string(os.PathSeparator)
	if strings.Contains(resolved, sep+"auth"+sep) || strings.HasSuffix(resolved, sep+"auth") {
		return false
	}
	for _, dir := range cfg.AllowDirs {
		if resolved == dir || strings.HasPrefix(resolved, dir+sep) {
			return true
		}
	}
	return false
}

func firstEnv(key string) string {
	return strings.TrimSpace(os.Getenv(key))
}

func loadWebhookFile(cfg *Config) {
	raw, err := os.ReadFile(filepath.Join(cfg.DataDir, ".webhook.env"))
	if err != nil {
		return
	}
	vals := map[string]string{}
	for _, line := range strings.Split(string(raw), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		line = strings.TrimPrefix(line, "export ")
		k, v, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		k = strings.TrimSpace(k)
		v = strings.TrimSpace(v)
		v = strings.Trim(v, `"'`)
		vals[k] = v
	}
	if cfg.WebhookURL == "" {
		cfg.WebhookURL = vals["MSG_WEBHOOK_URL"]
	}
	if cfg.WebhookKey == "" {
		cfg.WebhookKey = vals["MSG_WEBHOOK_KEY"]
	}
	if h := vals["MSG_WEBHOOK_KEY_HEADER"]; h != "" && os.Getenv("MSG_WEBHOOK_KEY_HEADER") == "" {
		cfg.WebhookHeader = h
	}
	if n, err := strconv.Atoi(vals["MSG_WEBHOOK_DEBOUNCE_S"]); err == nil && n > 0 && os.Getenv("MSG_WEBHOOK_DEBOUNCE_S") == "" {
		cfg.DebounceS = n
	}
}

type cliArgs struct {
	Mode    string
	Phone   string
	Timeout int
}

func parseCLI(args []string) (cliArgs, error) {
	out := cliArgs{Timeout: pairTimeoutS}
	if len(args) == 0 {
		return out, fmt.Errorf("usage: muse-wa-bridge listen | pair-qr | pair-code --phone <digits>")
	}
	out.Mode = args[0]
	rest := args[1:]
	for i := 0; i < len(rest); i++ {
		switch rest[i] {
		case "--phone":
			if i+1 >= len(rest) {
				return out, fmt.Errorf("--phone requires digits")
			}
			out.Phone = digitsOnly(rest[i+1])
			i++
		case "--timeout":
			if i+1 >= len(rest) {
				return out, fmt.Errorf("--timeout requires seconds")
			}
			n, err := strconv.Atoi(rest[i+1])
			if err != nil || n <= 0 {
				return out, fmt.Errorf("invalid --timeout")
			}
			out.Timeout = n
			i++
		default:
			return out, fmt.Errorf("unknown argument: %s", rest[i])
		}
	}
	switch out.Mode {
	case "listen", "pair-qr":
		return out, nil
	case "pair-code":
		if len(out.Phone) < 8 {
			return out, fmt.Errorf("pair-code requires --phone with international digits")
		}
		return out, nil
	default:
		return out, fmt.Errorf("unknown mode: %s", out.Mode)
	}
}

func digitsOnly(s string) string {
	var b strings.Builder
	for _, r := range s {
		if r >= '0' && r <= '9' {
			b.WriteRune(r)
		}
	}
	return b.String()
}
