package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestIncomingMessageEventShape(t *testing.T) {
	got := incomingMessageEvent("wa-1", "chat-a", "Ada", "Ada", "hello", "m1", 1700000000)
	if got["type"] != "incoming_message" {
		t.Fatalf("type: %v", got["type"])
	}
	if got["account_id"] != "wa-1" || got["chat_id"] != "chat-a" || got["text"] != "hello" {
		t.Fatalf("payload: %v", got)
	}
	if got["msg_id"] != "m1" || got["timestamp"] != int64(1700000000) {
		t.Fatalf("ids: %v", got)
	}
}

func TestParseCLI(t *testing.T) {
	got, err := parseCLI([]string{"listen"})
	if err != nil || got.Mode != "listen" {
		t.Fatalf("listen: %+v %v", got, err)
	}
	got, err = parseCLI([]string{"pair-qr", "--timeout", "30"})
	if err != nil || got.Mode != "pair-qr" || got.Timeout != 30 {
		t.Fatalf("pair-qr: %+v %v", got, err)
	}
	got, err = parseCLI([]string{"pair-code", "--phone", "12 345 678"})
	if err != nil || got.Phone != "12345678" {
		t.Fatalf("pair-code: %+v %v", got, err)
	}
	if _, err := parseCLI([]string{"pair-code"}); err == nil {
		t.Fatal("expected phone error")
	}
	if _, err := parseCLI(nil); err == nil {
		t.Fatal("expected usage error")
	}
}

func TestLoadConfigRequiresDataDir(t *testing.T) {
	t.Setenv("WA_DATA_DIR", "")
	if _, err := loadConfig(); err == nil {
		t.Fatal("expected WA_DATA_DIR error")
	}
	dir := t.TempDir()
	t.Setenv("WA_DATA_DIR", dir)
	t.Setenv("WA_MEDIA_ALLOW_DIR", dir)
	cfg, err := loadConfig()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.MessagesDB != filepath.Join(dir, "messages.db") {
		t.Fatalf("messages db path: %s", cfg.MessagesDB)
	}
	if cfg.WhatsmeowDB != filepath.Join(dir, "whatsmeow.db") {
		t.Fatalf("whatsmeow db path: %s", cfg.WhatsmeowDB)
	}
	if !allowedMediaPath(cfg, filepath.Join(dir, "tmp", "a.bin")) {
		t.Fatal("data dir should be allowed")
	}
	if allowedMediaPath(cfg, filepath.Join(dir, "auth", "creds.json")) {
		t.Fatal("auth dir must be blocked")
	}
}

func TestArchiveSchemaAndWrites(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "messages.db")
	archive, err := openArchive(path)
	if err != nil {
		t.Fatal(err)
	}
	defer archive.Close()
	names, err := archive.tableNames()
	if err != nil {
		t.Fatal(err)
	}
	want := map[string]bool{"messages": false, "contacts": false, "media_files": false, "chat_list": false, "address_book": false, "raw_messages": false, "sends": false}
	for _, n := range names {
		if _, ok := want[n]; ok {
			want[n] = true
		}
	}
	for n, ok := range want {
		if !ok {
			t.Fatalf("missing table %s in %v", n, names)
		}
	}
	inserted, err := archive.insertMessage(storedMessage{
		MsgID: "m1", ChatID: "chat-a", ChatName: "Ada", SenderID: "chat-a", SenderName: "Ada",
		Text: "hello", Date: "2026-01-01T10:00:00Z",
	})
	if err != nil || !inserted {
		t.Fatalf("insert: %v %v", inserted, err)
	}
	inserted, err = archive.insertMessage(storedMessage{
		MsgID: "m1", ChatID: "chat-a", ChatName: "Ada", Text: "dup", Date: "2026-01-01T10:00:00Z",
	})
	if err != nil || inserted {
		t.Fatalf("duplicate should be ignored: %v %v", inserted, err)
	}
	if err := archive.upsertContact("chat-a", "Ada"); err != nil {
		t.Fatal(err)
	}
	if archive.contactName("chat-a") != "Ada" {
		t.Fatal("contact name")
	}
	if err := archive.upsertChat("chat-a", "Ada", 0, 100, 1, nil, "test"); err != nil {
		t.Fatal(err)
	}
	if err := archive.upsertMedia("chat-a", "m1", "image", "image/jpeg", 0, 12, filepath.Join(dir, "x.jpg"), "ok", ""); err != nil {
		t.Fatal(err)
	}
	row, err := archive.mediaByMsg("m1")
	if err != nil || row.Status != "ok" || row.Kind != "image" {
		t.Fatalf("media row: %+v %v", row, err)
	}
	if err := archive.upsertRaw("chat-a", "m1", `{"conversation":"hello"}`, "Ada"); err != nil {
		t.Fatal(err)
	}
	chat, raw, err := archive.rawMessage("chat-a", "m1")
	if err != nil || chat != "chat-a" || raw == "" {
		t.Fatalf("raw: %s %s %v", chat, raw, err)
	}
}

type stubBackend struct {
	open bool
}

func (s stubBackend) connected() bool { return s.open }
func (s stubBackend) sendText(ctx context.Context, jid, text string) (string, error) {
	return "out-1", nil
}
func (s stubBackend) sendMedia(ctx context.Context, jid, kind, path, mime, filename, caption string, ptt bool) (string, error) {
	return "media-1", nil
}
func (s stubBackend) editText(ctx context.Context, jid, msgID, text string) (string, error) {
	return "edit-1", nil
}
func (s stubBackend) deleteMsg(ctx context.Context, jid, msgID string) (string, error) {
	return "del-1", nil
}
func (s stubBackend) downloadMedia(ctx context.Context, chatID, msgID string, force bool) (map[string]any, error) {
	return map[string]any{"status": "ok", "path": "cached"}, nil
}

func TestCtlHandlers(t *testing.T) {
	dir := t.TempDir()
	cfg := Config{
		DataDir:     dir,
		MessagesDB:  filepath.Join(dir, "messages.db"),
		CtlSock:     filepath.Join(dir, "ctl.sock"),
		MediaDir:    filepath.Join(dir, "media"),
		AllowDirs:   []string{dir},
		DebounceS:   1,
		StateFile:   filepath.Join(dir, "listener_state.json"),
		WhatsmeowDB: filepath.Join(dir, "whatsmeow.db"),
	}
	archive, err := openArchive(cfg.MessagesDB)
	if err != nil {
		t.Fatal(err)
	}
	defer archive.Close()
	_, _ = archive.insertMessage(storedMessage{MsgID: "m9", ChatID: "chat-a", Date: "2026-01-01T00:00:00Z"})
	stop := make(chan struct{})
	srv, err := startCtl(cfg, archive, stubBackend{open: true}, stop)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.Close()

	client := unixClient(cfg.CtlSock)
	status := doJSON(t, client, http.MethodGet, "/status", nil)
	if status["open"] != true {
		t.Fatalf("status: %v", status)
	}
	health := doJSON(t, client, http.MethodGet, "/health", nil)
	if health["ok"] != true {
		t.Fatalf("health: %v", health)
	}
	refused := doStatus(t, client, http.MethodPost, "/send", map[string]any{"jid": "chat-a", "text": "hi"})
	if refused != 403 {
		t.Fatalf("send without confirm: %d", refused)
	}
	sent := doJSON(t, client, http.MethodPost, "/send", map[string]any{"jid": "chat-a", "text": "hi", "confirm": true})
	if sent["ok"] != true || sent["id"] != "out-1" {
		t.Fatalf("send: %v", sent)
	}
	mediaPath := filepath.Join(dir, "pic.jpg")
	if err := os.WriteFile(mediaPath, []byte("jpeg"), 0o600); err != nil {
		t.Fatal(err)
	}
	media := doJSON(t, client, http.MethodPost, "/send-media", map[string]any{
		"jid": "chat-a", "kind": "image", "path": mediaPath, "confirm": true,
	})
	if media["id"] != "media-1" {
		t.Fatalf("send-media: %v", media)
	}
	voice := doJSON(t, client, http.MethodPost, "/send-voice", map[string]any{
		"jid": "chat-a", "path": mediaPath, "confirm": true,
	})
	if voice["id"] != "media-1" {
		t.Fatalf("send-voice: %v", voice)
	}
	edit := doJSON(t, client, http.MethodPost, "/edit", map[string]any{
		"jid": "chat-a", "msg_id": "m9", "text": "edited", "confirm": true,
	})
	if edit["id"] != "edit-1" {
		t.Fatalf("edit: %v", edit)
	}
	del := doJSON(t, client, http.MethodPost, "/delete", map[string]any{
		"jid": "chat-a", "msg_id": "m9", "confirm": true,
	})
	if del["id"] != "del-1" {
		t.Fatalf("delete: %v", del)
	}
	got := doJSON(t, client, http.MethodPost, "/get-media", map[string]any{"msg_id": "m9", "chat_id": "chat-a", "force": true})
	if got["status"] != "ok" {
		t.Fatalf("get-media: %v", got)
	}
	dl := doJSON(t, client, http.MethodPost, "/download", map[string]any{"msg_id": "m9", "force": true})
	if dl["status"] != "ok" {
		t.Fatalf("download: %v", dl)
	}
}

func unixClient(sock string) *http.Client {
	return &http.Client{
		Timeout: 5 * time.Second,
		Transport: &http.Transport{
			DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
				var d net.Dialer
				return d.DialContext(ctx, "unix", sock)
			},
		},
	}
}

func doJSON(t *testing.T, client *http.Client, method, path string, body map[string]any) map[string]any {
	t.Helper()
	code, parsed := doReq(t, client, method, path, body)
	if code >= 400 {
		t.Fatalf("%s %s -> %d %v", method, path, code, parsed)
	}
	return parsed
}

func doStatus(t *testing.T, client *http.Client, method, path string, body map[string]any) int {
	t.Helper()
	code, _ := doReq(t, client, method, path, body)
	return code
}

func doReq(t *testing.T, client *http.Client, method, path string, body map[string]any) (int, map[string]any) {
	t.Helper()
	var rdr io.Reader
	if body != nil {
		raw, _ := json.Marshal(body)
		rdr = bytes.NewReader(raw)
	}
	req, err := http.NewRequest(method, "http://localhost"+path, rdr)
	if err != nil {
		t.Fatal(err)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(resp.Body)
	parsed := map[string]any{}
	_ = json.Unmarshal(raw, &parsed)
	return resp.StatusCode, parsed
}
