package main

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

type ctlBackend interface {
	connected() bool
	sendText(ctx context.Context, jid, text string) (string, error)
	sendMedia(ctx context.Context, jid, kind, path, mime, filename, caption string, ptt bool) (string, error)
	editText(ctx context.Context, jid, msgID, text string) (string, error)
	deleteMsg(ctx context.Context, jid, msgID string) (string, error)
	downloadMedia(ctx context.Context, chatID, msgID string, force bool) (map[string]any, error)
}

type ctlServer struct {
	cfg     Config
	archive *Archive
	backend ctlBackend
	http    *http.Server
	ln      net.Listener
	stop    chan struct{}
	once    sync.Once
}

func startCtl(cfg Config, archive *Archive, backend ctlBackend, stop chan struct{}) (*ctlServer, error) {
	_ = os.Remove(cfg.CtlSock)
	ln, err := net.Listen("unix", cfg.CtlSock)
	if err != nil {
		return nil, err
	}
	_ = os.Chmod(cfg.CtlSock, 0o600)
	s := &ctlServer{cfg: cfg, archive: archive, backend: backend, ln: ln, stop: stop}
	mux := http.NewServeMux()
	mux.HandleFunc("/health", s.handleHealth)
	mux.HandleFunc("/status", s.handleStatus)
	mux.HandleFunc("/send", s.handleSend)
	mux.HandleFunc("/send-media", s.handleSendMedia)
	mux.HandleFunc("/send-voice", s.handleSendVoice)
	mux.HandleFunc("/edit", s.handleEdit)
	mux.HandleFunc("/delete", s.handleDelete)
	mux.HandleFunc("/download", s.handleGetMedia)
	mux.HandleFunc("/get-media", s.handleGetMedia)
	mux.HandleFunc("/stop", s.handleStop)
	s.http = &http.Server{Handler: mux, ReadHeaderTimeout: 10 * time.Second}
	go func() { _ = s.http.Serve(ln) }()
	return s, nil
}

func (s *ctlServer) Close() {
	s.once.Do(func() {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		_ = s.http.Shutdown(ctx)
		_ = s.ln.Close()
		_ = os.Remove(s.cfg.CtlSock)
	})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func readBody(r *http.Request) ([]byte, error) {
	defer r.Body.Close()
	return io.ReadAll(io.LimitReader(r.Body, 1<<20))
}

func (s *ctlServer) handleHealth(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, 200, map[string]any{"ok": true, "connected": s.backend.connected()})
}

func (s *ctlServer) handleStatus(w http.ResponseWriter, r *http.Request) {
	open := s.backend.connected()
	writeJSON(w, 200, map[string]any{"open": open, "user": open})
}

func decodeMap(body []byte) (map[string]any, error) {
	var p map[string]any
	if err := json.Unmarshal(body, &p); err != nil {
		return nil, err
	}
	return p, nil
}

func strField(p map[string]any, key string) string {
	v, _ := p[key].(string)
	return v
}

func boolField(p map[string]any, key string) bool {
	v, _ := p[key].(bool)
	return v
}

func (s *ctlServer) handleSend(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, map[string]any{"error": "method"})
		return
	}
	body, err := readBody(r)
	if err != nil {
		writeJSON(w, 400, map[string]any{"error": "bad json"})
		return
	}
	p, err := decodeMap(body)
	if err != nil {
		writeJSON(w, 400, map[string]any{"error": "bad json"})
		return
	}
	jid, text := strField(p, "jid"), strField(p, "text")
	if !boolField(p, "confirm") || jid == "" || strings.TrimSpace(text) == "" {
		writeJSON(w, 403, map[string]any{"error": "send refused: explicit confirm, one recipient, and non-empty text are required"})
		return
	}
	id, err := s.backend.sendText(r.Context(), jid, text)
	if err != nil {
		s.archive.logSend(jid, text, "error "+err.Error())
		writeJSON(w, 500, map[string]any{"error": err.Error()})
		return
	}
	s.archive.logSend(jid, text, "ok "+id)
	writeJSON(w, 200, map[string]any{"ok": true, "id": id})
}

func (s *ctlServer) handleSendMedia(w http.ResponseWriter, r *http.Request) {
	s.sendMediaLike(w, r, false)
}

func (s *ctlServer) handleSendVoice(w http.ResponseWriter, r *http.Request) {
	s.sendMediaLike(w, r, true)
}

func (s *ctlServer) sendMediaLike(w http.ResponseWriter, r *http.Request, voice bool) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, map[string]any{"error": "method"})
		return
	}
	body, err := readBody(r)
	if err != nil {
		writeJSON(w, 400, map[string]any{"error": "bad json"})
		return
	}
	p, err := decodeMap(body)
	if err != nil {
		writeJSON(w, 400, map[string]any{"error": "bad json"})
		return
	}
	jid := strField(p, "jid")
	if !boolField(p, "confirm") || jid == "" || !s.backend.connected() {
		writeJSON(w, 403, map[string]any{"error": "refused: explicit confirm and an active connection are required"})
		return
	}
	file := filepath.Clean(strField(p, "path"))
	if !allowedMediaPath(s.cfg, file) {
		writeJSON(w, 400, map[string]any{"error": "invalid media path"})
		return
	}
	st, err := os.Stat(file)
	if err != nil || st.IsDir() {
		writeJSON(w, 400, map[string]any{"error": "invalid media path"})
		return
	}
	kind := strField(p, "kind")
	if voice {
		kind = "audio"
	}
	if kind == "" {
		kind = "image"
	}
	id, err := s.backend.sendMedia(r.Context(), jid, kind, file, strField(p, "mime"), strField(p, "filename"), strField(p, "caption"), voice || boolField(p, "ptt"))
	if err != nil {
		writeJSON(w, 500, map[string]any{"error": err.Error()})
		return
	}
	s.archive.logSend(jid, strField(p, "caption")+" [media:"+kind+"]", "ok "+id)
	writeJSON(w, 200, map[string]any{"ok": true, "id": id})
}

func (s *ctlServer) handleEdit(w http.ResponseWriter, r *http.Request) {
	s.mutate(w, r, true)
}

func (s *ctlServer) handleDelete(w http.ResponseWriter, r *http.Request) {
	s.mutate(w, r, false)
}

func (s *ctlServer) mutate(w http.ResponseWriter, r *http.Request, edit bool) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, map[string]any{"error": "method"})
		return
	}
	body, err := readBody(r)
	if err != nil {
		writeJSON(w, 400, map[string]any{"error": "bad json"})
		return
	}
	p, err := decodeMap(body)
	if err != nil {
		writeJSON(w, 400, map[string]any{"error": "bad json"})
		return
	}
	jid, msgID := strField(p, "jid"), strField(p, "msg_id")
	if !boolField(p, "confirm") || jid == "" || !s.backend.connected() {
		writeJSON(w, 403, map[string]any{"error": "refused: explicit confirm and an active connection are required"})
		return
	}
	var id string
	if edit {
		text := strField(p, "text")
		if strings.TrimSpace(text) == "" {
			writeJSON(w, 400, map[string]any{"error": "empty text"})
			return
		}
		id, err = s.backend.editText(r.Context(), jid, msgID, text)
	} else {
		id, err = s.backend.deleteMsg(r.Context(), jid, msgID)
	}
	if err != nil {
		writeJSON(w, 500, map[string]any{"error": err.Error()})
		return
	}
	writeJSON(w, 200, map[string]any{"ok": true, "id": id})
}

func (s *ctlServer) handleGetMedia(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, map[string]any{"error": "method"})
		return
	}
	body, err := readBody(r)
	if err != nil {
		writeJSON(w, 400, map[string]any{"error": "bad json"})
		return
	}
	p, err := decodeMap(body)
	if err != nil {
		writeJSON(w, 400, map[string]any{"error": "bad json"})
		return
	}
	msgID := strField(p, "msg_id")
	chatID := strField(p, "chat_id")
	if msgID == "" {
		writeJSON(w, 400, map[string]any{"error": "unknown msg_id"})
		return
	}
	if chatID == "" {
		chatID, _, _ = s.archive.messageChat(msgID)
	}
	if chatID == "" {
		writeJSON(w, 400, map[string]any{"error": "unknown msg_id"})
		return
	}
	if !s.backend.connected() {
		writeJSON(w, 503, map[string]any{"error": "not connected"})
		return
	}
	out, err := s.backend.downloadMedia(r.Context(), chatID, msgID, boolField(p, "force"))
	if err != nil {
		writeJSON(w, 500, map[string]any{"error": err.Error()})
		return
	}
	writeJSON(w, 200, out)
}

func (s *ctlServer) handleStop(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, 200, map[string]any{"ok": true})
	go func() {
		time.Sleep(50 * time.Millisecond)
		select {
		case <-s.stop:
		default:
			close(s.stop)
		}
	}()
}
