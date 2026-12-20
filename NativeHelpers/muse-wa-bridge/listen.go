package main

import (
	"context"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"

	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
)

func runListen(cfg Config) int {
	sess, container, err := openSession(cfg)
	if err != nil {
		emitJSON(map[string]any{"type": "error", "message": err.Error()})
		return 1
	}
	defer container.Close()
	defer sess.archive.Close()

	if sess.client.Store.ID == nil {
		markPaired(cfg.DataDir, false)
		writeState(cfg.StateFile, map[string]any{"connection": "needs_reauth", "reason": "not paired"})
		emitJSON(map[string]any{"type": "status", "connection": "needs_reauth"})
		return 3
	}
	markPaired(cfg.DataDir, true)

	stop := make(chan struct{})
	sess.client.AddEventHandler(func(evt any) { sess.handleEvent(evt, stop) })

	ctl, err := startCtl(cfg, sess.archive, sess, stop)
	if err != nil {
		emitJSON(map[string]any{"type": "error", "message": err.Error()})
		return 1
	}
	defer ctl.Close()

	if err := sess.client.Connect(); err != nil {
		emitJSON(map[string]any{"type": "error", "message": err.Error()})
		return 1
	}

	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGINT, syscall.SIGTERM)
	select {
	case <-sig:
	case <-stop:
	}
	sess.client.Disconnect()
	writeState(cfg.StateFile, map[string]any{"connection": "closed"})
	emitJSON(map[string]any{"type": "status", "connection": "closed"})
	return 0
}

func (s *session) handleEvent(evt any, stop chan struct{}) {
	switch v := evt.(type) {
	case *events.Connected:
		writeState(s.cfg.StateFile, map[string]any{"connection": "open", "pid": os.Getpid()})
		emitJSON(map[string]any{"type": "status", "connection": "open"})
	case *events.Disconnected:
		writeState(s.cfg.StateFile, map[string]any{"connection": "reconnecting"})
		emitJSON(map[string]any{"type": "status", "connection": "reconnecting"})
	case *events.LoggedOut:
		markPaired(s.cfg.DataDir, false)
		writeState(s.cfg.StateFile, map[string]any{"connection": "needs_reauth", "reason": "loggedOut"})
		emitJSON(map[string]any{"type": "status", "connection": "needs_reauth"})
		os.Exit(3)
	case *events.Message:
		s.storeEvent(v, true, false)
	case *events.HistorySync:
		s.storeHistory(v)
	case *events.PushName:
		_ = s.archive.upsertContact(v.JID.String(), v.NewPushName)
	case *events.Contact:
		if v.Action == nil {
			return
		}
		name := v.Action.GetFullName()
		if name == "" {
			name = v.Action.GetFirstName()
		}
		_ = s.archive.upsertBook(v.JID.String(), name, "", "", "", "contact")
	case *events.JoinedGroup:
		_ = s.archive.upsertChat(v.JID.String(), v.GroupName.Name, 1, time.Now().Unix(), nil, nil, "groups")
		_ = s.archive.upsertContact(v.JID.String(), v.GroupName.Name)
	}
	_ = stop
}

func (s *session) storeHistory(hs *events.HistorySync) {
	if hs == nil || hs.Data == nil {
		return
	}
	for _, conv := range hs.Data.GetConversations() {
		jid := conv.GetID()
		if jid == "" {
			continue
		}
		isGroup := 0
		if hasSuffix(jid, "@g.us") {
			isGroup = 1
		}
		_ = s.archive.upsertChat(jid, conv.GetName(), isGroup, int64(conv.GetConversationTimestamp()), conv.GetUnreadCount(), len(conv.GetParticipant()), "history")
		chatJID, err := types.ParseJID(jid)
		if err != nil {
			continue
		}
		for _, item := range conv.GetMessages() {
			web := item.GetMessage()
			if web == nil {
				continue
			}
			parsed, err := s.client.ParseWebMessage(chatJID, web)
			if err != nil || parsed == nil {
				continue
			}
			s.storeEvent(parsed, false, true)
		}
	}
}

func (s *session) storeEvent(m *events.Message, live, seen bool) {
	if m == nil || m.Message == nil {
		return
	}
	chat := m.Info.Chat.String()
	if chat == "" || chat == "status@broadcast" || hasSuffix(chat, "@newsletter") {
		return
	}
	_ = s.archive.upsertRaw(chat, m.Info.ID, marshalMessage(m.Message), m.Info.PushName)
	x := extractMessage(m.Message)
	if x == nil {
		return
	}
	out := 0
	if m.Info.IsFromMe {
		out = 1
	}
	sender := ""
	if out == 0 {
		sender = m.Info.Sender.String()
		if sender == "" {
			sender = chat
		}
		if m.Info.PushName != "" && s.archive.contactName(sender) == "" {
			_ = s.archive.upsertContact(sender, m.Info.PushName)
		}
	}
	cname := s.archive.contactName(chat)
	if cname == "" {
		cname = chatNameFallback(chat, "")
	}
	_ = s.archive.upsertChat(chat, cname, boolToInt(m.Info.IsGroup), m.Info.Timestamp.Unix(), nil, nil, "message")
	reviewed := 0
	if out == 1 || seen {
		reviewed = 1
	}
	inserted, err := s.archive.insertMessage(storedMessage{
		MsgID: m.Info.ID, ChatID: chat, ChatName: cname, SenderID: sender,
		SenderName: firstNonEmpty(s.archive.contactName(sender), m.Info.PushName),
		Outgoing: out, Text: x.Text, Media: x.Media,
		Date: m.Info.Timestamp.UTC().Format(time.RFC3339Nano), Reviewed: reviewed,
	})
	if err != nil {
		return
	}
	if live && out == 0 && inserted && s.hooks.watched(chat) {
		s.hooks.notify(map[string]any{
			"platform": "whatsapp", "chat_id": chat, "chat_name": cname, "msg_id": m.Info.ID,
			"ts": m.Info.Timestamp.UTC().Format(time.RFC3339Nano), "type": msgType(x),
		})
	}
	if live && out == 0 && inserted {
		text := firstNonEmpty(x.Text, x.Media)
		if text != "" {
			emitJSON(incomingMessageEvent(
				filepath.Base(s.cfg.DataDir),
				chat,
				cname,
				firstNonEmpty(s.archive.contactName(sender), m.Info.PushName, sender),
				text,
				m.Info.ID,
				m.Info.Timestamp.Unix(),
			))
		}
	}
	if out == 0 && mediaInfo(m.Message) != nil {
		go func() {
			_, _ = s.cacheMedia(context.Background(), chat, m.Info.ID, m.Message, false)
		}()
	}
}

func incomingMessageEvent(accountID, chatID, chatName, sender, text, msgID string, timestamp int64) map[string]any {
	return map[string]any{
		"type":       "incoming_message",
		"account_id": accountID,
		"chat_id":    chatID,
		"chat_name":  chatName,
		"sender":     sender,
		"text":       text,
		"msg_id":     msgID,
		"timestamp":  timestamp,
	}
}

func boolToInt(v bool) int {
	if v {
		return 1
	}
	return 0
}

func firstNonEmpty(vals ...string) string {
	for _, v := range vals {
		if v != "" {
			return v
		}
	}
	return ""
}

func pairedPhone(jid *types.JID) (string, string) {
	if jid == nil {
		return "", ""
	}
	return jid.String(), jid.User
}

func formatPairCode(code string) string {
	if len(code) == 8 && code[4] != '-' {
		return code[:4] + "-" + code[4:]
	}
	return code
}

