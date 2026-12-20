package main

import (
	"strings"

	"go.mau.fi/whatsmeow/proto/waE2E"
)

type extracted struct {
	Text  string
	Media string
}

func unwrapMessage(msg *waE2E.Message) *waE2E.Message {
	m := msg
	for i := 0; i < 5 && m != nil; i++ {
		switch {
		case m.GetEphemeralMessage().GetMessage() != nil:
			m = m.GetEphemeralMessage().GetMessage()
		case m.GetViewOnceMessage().GetMessage() != nil:
			m = m.GetViewOnceMessage().GetMessage()
		case m.GetViewOnceMessageV2().GetMessage() != nil:
			m = m.GetViewOnceMessageV2().GetMessage()
		case m.GetViewOnceMessageV2Extension().GetMessage() != nil:
			m = m.GetViewOnceMessageV2Extension().GetMessage()
		case m.GetDocumentWithCaptionMessage().GetMessage() != nil:
			m = m.GetDocumentWithCaptionMessage().GetMessage()
		case m.GetEditedMessage().GetMessage() != nil:
			m = m.GetEditedMessage().GetMessage()
		default:
			return m
		}
	}
	return m
}

func extractMessage(msg *waE2E.Message) *extracted {
	m := unwrapMessage(msg)
	if m == nil {
		return nil
	}
	if m.GetProtocolMessage() != nil {
		return nil
	}
	if m.GetSenderKeyDistributionMessage() != nil && m.GetConversation() == "" && m.GetExtendedTextMessage() == nil {
		if m.GetImageMessage() == nil && m.GetAudioMessage() == nil && m.GetDocumentMessage() == nil {
			return nil
		}
	}
	if r := m.GetReactionMessage(); r != nil {
		return &extracted{Text: r.GetText(), Media: "[reaction]"}
	}
	text := m.GetConversation()
	if text == "" {
		text = m.GetExtendedTextMessage().GetText()
	}
	if text == "" {
		text = m.GetImageMessage().GetCaption()
	}
	if text == "" {
		text = m.GetVideoMessage().GetCaption()
	}
	if text == "" {
		text = m.GetDocumentMessage().GetCaption()
	}
	media := mediaLabel(m)
	if text == "" && media == "" {
		return nil
	}
	return &extracted{Text: text, Media: media}
}

func mediaLabel(m *waE2E.Message) string {
	switch {
	case m.GetImageMessage() != nil:
		return "[photo]"
	case m.GetVideoMessage() != nil:
		return "[video]"
	case m.GetAudioMessage() != nil:
		if m.GetAudioMessage().GetPTT() {
			return "[voice]"
		}
		return "[audio]"
	case m.GetDocumentMessage() != nil:
		if name := m.GetDocumentMessage().GetFileName(); name != "" {
			return "[document: " + name + "]"
		}
		return "[document]"
	case m.GetStickerMessage() != nil:
		return "[sticker]"
	case m.GetLocationMessage() != nil:
		return "[location]"
	case m.GetLiveLocationMessage() != nil:
		return "[live location]"
	case m.GetContactMessage() != nil:
		return "[contact]"
	case m.GetContactsArrayMessage() != nil:
		return "[contacts]"
	case m.GetPollCreationMessage() != nil || m.GetPollCreationMessageV3() != nil:
		return "[poll]"
	default:
		return ""
	}
}

func msgType(x *extracted) string {
	if x == nil || x.Media == "" {
		return "text"
	}
	k := strings.TrimSuffix(strings.TrimPrefix(x.Media, "["), "]")
	if i := strings.IndexByte(k, ':'); i >= 0 {
		k = strings.TrimSpace(k[:i])
	}
	switch k {
	case "photo":
		return "image"
	case "live location":
		return "location"
	case "contacts":
		return "contact"
	default:
		return k
	}
}

type mediaMeta struct {
	Kind     string
	Mime     string
	Size     uint64
	Seconds  uint32
	FileName string
}

func mediaInfo(msg *waE2E.Message) *mediaMeta {
	m := unwrapMessage(msg)
	if m == nil {
		return nil
	}
	if a := m.GetAudioMessage(); a != nil {
		kind := "audio"
		if a.GetPTT() {
			kind = "voice"
		}
		return &mediaMeta{Kind: kind, Mime: mimeBase(a.GetMimetype()), Size: a.GetFileLength(), Seconds: a.GetSeconds()}
	}
	if im := m.GetImageMessage(); im != nil {
		return &mediaMeta{Kind: "image", Mime: mimeBase(im.GetMimetype()), Size: im.GetFileLength()}
	}
	if d := m.GetDocumentMessage(); d != nil {
		return &mediaMeta{Kind: "document", Mime: mimeBase(d.GetMimetype()), Size: d.GetFileLength(), FileName: d.GetFileName()}
	}
	return nil
}

func mimeBase(m string) string {
	m, _, _ = strings.Cut(m, ";")
	return strings.TrimSpace(m)
}

func mediaExt(mime, fileName string) string {
	switch mime {
	case "audio/ogg":
		return "ogg"
	case "audio/mpeg":
		return "mp3"
	case "audio/mp4":
		return "m4a"
	case "audio/aac":
		return "aac"
	case "image/jpeg":
		return "jpg"
	case "image/png":
		return "png"
	case "image/webp":
		return "webp"
	case "application/pdf":
		return "pdf"
	}
	if i := strings.LastIndexByte(fileName, '.'); i >= 0 && i+1 < len(fileName) {
		return safeName(fileName[i+1:])
	}
	return "bin"
}

func safeName(s string) string {
	var b strings.Builder
	for _, r := range s {
		if (r >= 'A' && r <= 'Z') || (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '.' || r == '_' || r == '-' {
			b.WriteRune(r)
		} else {
			b.WriteByte('_')
		}
	}
	if b.Len() == 0 {
		return "x"
	}
	return b.String()
}
