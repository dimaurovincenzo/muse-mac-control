package main

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/store/sqlstore"
	"go.mau.fi/whatsmeow/types"
	waLog "go.mau.fi/whatsmeow/util/log"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"
	_ "modernc.org/sqlite"
)

type session struct {
	cfg     Config
	archive *Archive
	client  *whatsmeow.Client
	hooks   *webhook
}

func openSession(cfg Config) (*session, *sqlstore.Container, error) {
	if err := ensureDir(cfg.DataDir); err != nil {
		return nil, nil, err
	}
	if err := ensureDir(cfg.MediaDir); err != nil {
		return nil, nil, err
	}
	dsn := "file:" + cfg.WhatsmeowDB + "?_pragma=foreign_keys(1)&_pragma=busy_timeout(30000)"
	container, err := sqlstore.New(context.Background(), "sqlite", dsn, waLog.Noop)
	if err != nil {
		return nil, nil, err
	}
	_ = os.Chmod(cfg.WhatsmeowDB, 0o600)
	device, err := container.GetFirstDevice(context.Background())
	if err != nil {
		_ = container.Close()
		return nil, nil, err
	}
	archive, err := openArchive(cfg.MessagesDB)
	if err != nil {
		_ = container.Close()
		return nil, nil, err
	}
	cli := whatsmeow.NewClient(device, waLog.Noop)
	cli.EnableAutoReconnect = true
	return &session{cfg: cfg, archive: archive, client: cli, hooks: newWebhook(cfg)}, container, nil
}

func (s *session) connected() bool {
	return s.client != nil && s.client.IsLoggedIn()
}

func parseChatJID(jid string) (types.JID, error) {
	if jid == "" {
		return types.JID{}, fmt.Errorf("empty jid")
	}
	if !containsAt(jid) {
		jid = digitsOnly(jid) + "@s.whatsapp.net"
	}
	return types.ParseJID(jid)
}

func containsAt(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] == '@' {
			return true
		}
	}
	return false
}

func (s *session) sendText(ctx context.Context, jid, text string) (string, error) {
	to, err := parseChatJID(jid)
	if err != nil {
		return "", err
	}
	resp, err := s.client.SendMessage(ctx, to, &waE2E.Message{Conversation: proto.String(text)})
	if err != nil {
		return "", err
	}
	return resp.ID, nil
}

func (s *session) sendMedia(ctx context.Context, jid, kind, path, mime, filename, caption string, ptt bool) (string, error) {
	to, err := parseChatJID(jid)
	if err != nil {
		return "", err
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	if len(data) == 0 || len(data) > mediaMaxBytes {
		return "", fmt.Errorf("media size must be 1 byte to 20 MB")
	}
	if filename == "" {
		filename = filepath.Base(path)
	}
	var msg *waE2E.Message
	switch kind {
	case "audio":
		up, err := s.client.Upload(ctx, data, whatsmeow.MediaAudio)
		if err != nil {
			return "", err
		}
		if mime == "" {
			mime = "audio/ogg"
		}
		msg = &waE2E.Message{AudioMessage: &waE2E.AudioMessage{
			URL: &up.URL, DirectPath: &up.DirectPath, MediaKey: up.MediaKey,
			Mimetype: proto.String(mime), FileEncSHA256: up.FileEncSHA256, FileSHA256: up.FileSHA256,
			FileLength: &up.FileLength, PTT: proto.Bool(ptt),
		}}
	case "document":
		up, err := s.client.Upload(ctx, data, whatsmeow.MediaDocument)
		if err != nil {
			return "", err
		}
		if mime == "" {
			mime = "application/octet-stream"
		}
		msg = &waE2E.Message{DocumentMessage: &waE2E.DocumentMessage{
			URL: &up.URL, DirectPath: &up.DirectPath, MediaKey: up.MediaKey,
			Mimetype: proto.String(mime), FileName: proto.String(filename),
			FileEncSHA256: up.FileEncSHA256, FileSHA256: up.FileSHA256, FileLength: &up.FileLength,
			Caption: proto.String(caption),
		}}
	default:
		up, err := s.client.Upload(ctx, data, whatsmeow.MediaImage)
		if err != nil {
			return "", err
		}
		if mime == "" {
			mime = "image/jpeg"
		}
		msg = &waE2E.Message{ImageMessage: &waE2E.ImageMessage{
			URL: &up.URL, DirectPath: &up.DirectPath, MediaKey: up.MediaKey,
			Mimetype: proto.String(mime), FileEncSHA256: up.FileEncSHA256, FileSHA256: up.FileSHA256,
			FileLength: &up.FileLength, Caption: proto.String(caption),
		}}
	}
	resp, err := s.client.SendMessage(ctx, to, msg)
	if err != nil {
		return "", err
	}
	return resp.ID, nil
}

func (s *session) editText(ctx context.Context, jid, msgID, text string) (string, error) {
	to, err := parseChatJID(jid)
	if err != nil {
		return "", err
	}
	resp, err := s.client.SendMessage(ctx, to, s.client.BuildEdit(to, msgID, &waE2E.Message{Conversation: proto.String(text)}))
	if err != nil {
		return "", err
	}
	return resp.ID, nil
}

func (s *session) deleteMsg(ctx context.Context, jid, msgID string) (string, error) {
	to, err := parseChatJID(jid)
	if err != nil {
		return "", err
	}
	resp, err := s.client.RevokeMessage(ctx, to, msgID)
	if err != nil {
		return "", err
	}
	return resp.ID, nil
}

func (s *session) downloadMedia(ctx context.Context, chatID, msgID string, force bool) (map[string]any, error) {
	if !force && s.archive.mediaStatus(chatID, msgID) == "ok" {
		row, err := s.archive.mediaByMsg(msgID)
		if err == nil && row.Path.Valid {
			return map[string]any{"status": "ok", "path": row.Path.String}, nil
		}
	}
	_, raw, err := s.archive.rawMessage(chatID, msgID)
	if err != nil {
		return map[string]any{"status": "error", "error": "raw message not stored"}, nil
	}
	msg := &waE2E.Message{}
	if err := protojson.Unmarshal([]byte(raw), msg); err != nil {
		if err2 := proto.Unmarshal([]byte(raw), msg); err2 != nil {
			return nil, err
		}
	}
	return s.cacheMedia(ctx, chatID, msgID, msg, force)
}

func (s *session) cacheMedia(ctx context.Context, chatID, msgID string, msg *waE2E.Message, force bool) (map[string]any, error) {
	mi := mediaInfo(msg)
	if mi == nil {
		return map[string]any{"status": "no-media"}, nil
	}
	if !force && s.archive.mediaStatus(chatID, msgID) == "ok" {
		return map[string]any{"status": "ok"}, nil
	}
	if mi.Size > mediaMaxBytes {
		_ = s.archive.upsertMedia(chatID, msgID, mi.Kind, mi.Mime, mi.Seconds, mi.Size, "", "skipped", "over 20 MB")
		return map[string]any{"status": "skipped"}, nil
	}
	data, err := s.client.DownloadAny(ctx, unwrapMessage(msg))
	if err != nil {
		_ = s.archive.upsertMedia(chatID, msgID, mi.Kind, mi.Mime, mi.Seconds, mi.Size, "", "error", trimErr(err))
		return map[string]any{"status": "error", "error": err.Error()}, nil
	}
	if len(data) > mediaMaxBytes {
		_ = s.archive.upsertMedia(chatID, msgID, mi.Kind, mi.Mime, mi.Seconds, len(data), "", "skipped", "over 20 MB")
		return map[string]any{"status": "skipped"}, nil
	}
	ext := mediaExt(mi.Mime, mi.FileName)
	chatUser := chatID
	if i := indexByte(chatID, '@'); i > 0 {
		chatUser = chatID[:i]
	}
	file := filepath.Join(s.cfg.MediaDir, safeName(chatUser)+"_"+safeName(msgID)+"."+ext)
	if err := os.WriteFile(file, data, 0o600); err != nil {
		return nil, err
	}
	_ = os.Chmod(file, 0o600)
	_ = s.archive.upsertMedia(chatID, msgID, mi.Kind, mi.Mime, mi.Seconds, len(data), file, "ok", "")
	return map[string]any{"status": "ok", "path": file}, nil
}

func trimErr(err error) string {
	s := err.Error()
	if len(s) > 300 {
		return s[:300]
	}
	return s
}

func marshalMessage(msg *waE2E.Message) string {
	b, err := protojson.Marshal(msg)
	if err != nil {
		return "{}"
	}
	return string(b)
}
