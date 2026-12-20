package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

type webhook struct {
	cfg     Config
	mu      sync.Mutex
	pending map[string]*pendingNote
	client  *http.Client
}

type pendingNote struct {
	meta  map[string]any
	count int
}

func newWebhook(cfg Config) *webhook {
	return &webhook{
		cfg:     cfg,
		pending: map[string]*pendingNote{},
		client:  &http.Client{Timeout: 10 * time.Second},
	}
}

func (w *webhook) watched(chatID string) bool {
	raw, err := os.ReadFile(filepath.Join(w.cfg.DataDir, "watched_chats.json"))
	if err != nil {
		return false
	}
	var data map[string]any
	if json.Unmarshal(raw, &data) != nil {
		return false
	}
	list, _ := data["whatsapp"].([]any)
	for _, item := range list {
		if s, ok := item.(string); ok && s == chatID {
			return true
		}
	}
	return false
}

func (w *webhook) notify(meta map[string]any) {
	chat, _ := meta["chat_id"].(string)
	key := "whatsapp:" + chat
	w.mu.Lock()
	if p, ok := w.pending[key]; ok {
		p.meta = meta
		p.count++
		w.mu.Unlock()
		return
	}
	w.pending[key] = &pendingNote{meta: meta, count: 1}
	w.mu.Unlock()
	delay := time.Duration(w.cfg.DebounceS) * time.Second
	time.AfterFunc(delay, func() {
		w.mu.Lock()
		p := w.pending[key]
		delete(w.pending, key)
		w.mu.Unlock()
		if p == nil {
			return
		}
		payload := map[string]any{}
		for k, v := range p.meta {
			payload[k] = v
		}
		payload["count"] = p.count
		_ = w.post(payload)
	})
}

func (w *webhook) post(payload map[string]any) error {
	if w.cfg.WebhookURL == "" || w.cfg.WebhookKey == "" {
		return nil
	}
	body, err := json.Marshal(payload)
	if err != nil {
		return err
	}
	headerName, headerVal := authHeader(w.cfg.WebhookHeader, w.cfg.WebhookKey)
	var last error
	for attempt := 1; attempt <= 2; attempt++ {
		req, err := http.NewRequest(http.MethodPost, w.cfg.WebhookURL, bytes.NewReader(body))
		if err != nil {
			return err
		}
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set(headerName, headerVal)
		resp, err := w.client.Do(req)
		if err == nil {
			_ = resp.Body.Close()
			if resp.StatusCode < 300 {
				return nil
			}
			if resp.StatusCode < 500 && resp.StatusCode != 429 {
				return nil
			}
		} else {
			last = err
		}
		if attempt == 1 {
			time.Sleep(2 * time.Second)
		}
	}
	return last
}

func authHeader(tpl, key string) (string, string) {
	i := strings.IndexByte(tpl, ':')
	if i < 0 {
		return strings.TrimSpace(tpl), key
	}
	name := strings.TrimSpace(tpl[:i])
	v := strings.TrimSpace(tpl[i+1:])
	if strings.Contains(v, "<key>") {
		return name, strings.ReplaceAll(v, "<key>", key)
	}
	if v == "" {
		return name, key
	}
	return name, v + " " + key
}
