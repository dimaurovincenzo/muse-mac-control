package main

import (
	"database/sql"
	"fmt"
	"os"
	"path/filepath"
	"time"

	_ "modernc.org/sqlite"
)

const archiveSchema = `
PRAGMA journal_mode=WAL;
PRAGMA busy_timeout=30000;
CREATE TABLE IF NOT EXISTS messages(
  id INTEGER PRIMARY KEY, msg_id TEXT NOT NULL, chat_id TEXT NOT NULL, chat_name TEXT,
  sender_id TEXT, sender_name TEXT, outgoing INTEGER NOT NULL DEFAULT 0,
  text TEXT, media TEXT, date TEXT NOT NULL, reviewed INTEGER NOT NULL DEFAULT 0,
  UNIQUE(chat_id, msg_id));
CREATE INDEX IF NOT EXISTS idx_msg_date ON messages(date);
CREATE TABLE IF NOT EXISTS contacts(jid TEXT PRIMARY KEY, name TEXT);
CREATE TABLE IF NOT EXISTS sends(id INTEGER PRIMARY KEY, chat_id TEXT, text TEXT, date TEXT, result TEXT);
CREATE TABLE IF NOT EXISTS raw_messages(chat_id TEXT NOT NULL, msg_id TEXT NOT NULL, raw TEXT NOT NULL,
  push_name TEXT, updated TEXT NOT NULL, PRIMARY KEY(chat_id, msg_id));
CREATE TABLE IF NOT EXISTS media_files(chat_id TEXT NOT NULL, msg_id TEXT NOT NULL, kind TEXT, mime TEXT,
  seconds INTEGER, size INTEGER, path TEXT, status TEXT NOT NULL, error TEXT, updated TEXT NOT NULL,
  PRIMARY KEY(chat_id, msg_id));
CREATE TABLE IF NOT EXISTS chat_list(jid TEXT PRIMARY KEY, name TEXT, is_group INTEGER NOT NULL DEFAULT 0,
  archived INTEGER, pinned INTEGER, mute_end INTEGER, unread INTEGER, last_ts INTEGER, participants INTEGER,
  sources TEXT, updated TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS address_book(jid TEXT PRIMARY KEY, name TEXT, notify TEXT, phone TEXT, lid TEXT,
  sources TEXT, updated TEXT NOT NULL);
`

type Archive struct {
	db *sql.DB
}

type storedMessage struct {
	MsgID      string
	ChatID     string
	ChatName   string
	SenderID   string
	SenderName string
	Outgoing   int
	Text       string
	Media      string
	Date       string
	Reviewed   int
}

type mediaRow struct {
	ChatID  string
	MsgID   string
	Kind    string
	Mime    string
	Seconds sql.NullInt64
	Size    sql.NullInt64
	Path    sql.NullString
	Status  string
}

func openArchive(path string) (*Archive, error) {
	db, err := sql.Open("sqlite", path+"?_pragma=busy_timeout(30000)&_pragma=foreign_keys(1)")
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	if _, err := db.Exec(archiveSchema); err != nil {
		_ = db.Close()
		return nil, err
	}
	_ = os.Chmod(path, 0o600)
	return &Archive{db: db}, nil
}

func (a *Archive) Close() error {
	if a == nil || a.db == nil {
		return nil
	}
	return a.db.Close()
}

func nowISO() string {
	return time.Now().UTC().Format(time.RFC3339Nano)
}

func (a *Archive) insertMessage(m storedMessage) (bool, error) {
	res, err := a.db.Exec(`INSERT OR IGNORE INTO messages(msg_id,chat_id,chat_name,sender_id,sender_name,outgoing,text,media,date,reviewed)
		VALUES(?,?,?,?,?,?,?,?,?,?)`,
		m.MsgID, m.ChatID, nullIfEmpty(m.ChatName), nullIfEmpty(m.SenderID), nullIfEmpty(m.SenderName),
		m.Outgoing, m.Text, nullIfEmpty(m.Media), m.Date, m.Reviewed)
	if err != nil {
		return false, err
	}
	n, _ := res.RowsAffected()
	return n == 1, nil
}

func (a *Archive) upsertContact(jid, name string) error {
	if jid == "" || name == "" {
		return nil
	}
	_, err := a.db.Exec(`INSERT INTO contacts(jid,name) VALUES(?,?) ON CONFLICT(jid) DO UPDATE SET name=excluded.name`, jid, name)
	return err
}

func (a *Archive) contactName(jid string) string {
	var name sql.NullString
	_ = a.db.QueryRow(`SELECT name FROM contacts WHERE jid=?`, jid).Scan(&name)
	return name.String
}

func (a *Archive) logSend(chatID, text, result string) {
	_, _ = a.db.Exec(`INSERT INTO sends(chat_id,text,date,result) VALUES(?,?,?,?)`, chatID, text, nowISO(), result)
}

func (a *Archive) upsertRaw(chatID, msgID, raw, pushName string) error {
	_, err := a.db.Exec(`INSERT INTO raw_messages(chat_id,msg_id,raw,push_name,updated) VALUES(?,?,?,?,?)
		ON CONFLICT(chat_id,msg_id) DO UPDATE SET raw=excluded.raw, push_name=COALESCE(excluded.push_name,push_name), updated=excluded.updated`,
		chatID, msgID, raw, nullIfEmpty(pushName), nowISO())
	return err
}

func (a *Archive) rawMessage(chatID, msgID string) (string, string, error) {
	var raw, chat string
	if chatID != "" {
		err := a.db.QueryRow(`SELECT chat_id, raw FROM raw_messages WHERE chat_id=? AND msg_id=?`, chatID, msgID).Scan(&chat, &raw)
		return chat, raw, err
	}
	err := a.db.QueryRow(`SELECT chat_id, raw FROM raw_messages WHERE msg_id=?`, msgID).Scan(&chat, &raw)
	return chat, raw, err
}

func (a *Archive) messageChat(msgID string) (string, string, error) {
	var chat, date string
	err := a.db.QueryRow(`SELECT chat_id, date FROM messages WHERE msg_id=?`, msgID).Scan(&chat, &date)
	return chat, date, err
}

func (a *Archive) upsertMedia(chatID, msgID, kind, mime string, seconds, size any, path, status, errText string) error {
	_, err := a.db.Exec(`INSERT INTO media_files(chat_id,msg_id,kind,mime,seconds,size,path,status,error,updated)
		VALUES(?,?,?,?,?,?,?,?,?,?)
		ON CONFLICT(chat_id,msg_id) DO UPDATE SET kind=excluded.kind, mime=excluded.mime, seconds=excluded.seconds,
		size=excluded.size, path=excluded.path, status=excluded.status, error=excluded.error, updated=excluded.updated`,
		chatID, msgID, kind, mime, seconds, size, nullIfEmpty(path), status, nullIfEmpty(errText), nowISO())
	return err
}

func (a *Archive) mediaStatus(chatID, msgID string) string {
	var status string
	_ = a.db.QueryRow(`SELECT status FROM media_files WHERE chat_id=? AND msg_id=?`, chatID, msgID).Scan(&status)
	return status
}

func (a *Archive) mediaByMsg(msgID string) (mediaRow, error) {
	var row mediaRow
	err := a.db.QueryRow(`SELECT chat_id, msg_id, kind, mime, seconds, size, path, status FROM media_files WHERE msg_id=?`, msgID).
		Scan(&row.ChatID, &row.MsgID, &row.Kind, &row.Mime, &row.Seconds, &row.Size, &row.Path, &row.Status)
	return row, err
}

func (a *Archive) upsertChat(jid, name string, isGroup int, lastTS int64, unread, participants any, source string) error {
	if jid == "" || jid == "status@broadcast" || hasSuffix(jid, "@newsletter") {
		return nil
	}
	_, err := a.db.Exec(`INSERT INTO chat_list(jid,name,is_group,archived,pinned,mute_end,unread,last_ts,participants,sources,updated)
		VALUES(?,?,?,?,?,?,?,?,?,?,?)
		ON CONFLICT(jid) DO UPDATE SET name=COALESCE(excluded.name,name),
		unread=COALESCE(excluded.unread,unread), last_ts=MAX(COALESCE(excluded.last_ts,0),COALESCE(last_ts,0)),
		participants=COALESCE(excluded.participants,participants),
		sources=CASE WHEN instr(COALESCE(sources,''),excluded.sources)>0 THEN sources ELSE COALESCE(sources||',','')||excluded.sources END,
		updated=excluded.updated`,
		jid, nullIfEmpty(name), isGroup, nil, nil, nil, unread, lastTS, participants, source, nowISO())
	return err
}

func (a *Archive) upsertBook(jid, name, notify, phone, lid, source string) error {
	if jid == "" {
		return nil
	}
	_, err := a.db.Exec(`INSERT INTO address_book(jid,name,notify,phone,lid,sources,updated) VALUES(?,?,?,?,?,?,?)
		ON CONFLICT(jid) DO UPDATE SET name=COALESCE(excluded.name,name), notify=COALESCE(excluded.notify,notify),
		phone=COALESCE(excluded.phone,phone), lid=COALESCE(excluded.lid,lid),
		sources=CASE WHEN instr(COALESCE(sources,''),excluded.sources)>0 THEN sources ELSE COALESCE(sources||',','')||excluded.sources END,
		updated=excluded.updated`,
		jid, nullIfEmpty(name), nullIfEmpty(notify), nullIfEmpty(phone), nullIfEmpty(lid), source, nowISO())
	if err != nil {
		return err
	}
	if name != "" {
		return a.upsertContact(jid, name)
	}
	return nil
}

func (a *Archive) tableNames() ([]string, error) {
	rows, err := a.db.Query(`SELECT name FROM sqlite_master WHERE type='table' ORDER BY name`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var names []string
	for rows.Next() {
		var n string
		if err := rows.Scan(&n); err != nil {
			return nil, err
		}
		names = append(names, n)
	}
	return names, rows.Err()
}

func nullIfEmpty(s string) any {
	if s == "" {
		return nil
	}
	return s
}

func hasSuffix(s, suf string) bool {
	return len(s) >= len(suf) && s[len(s)-len(suf):] == suf
}

func chatNameFallback(jid, stored string) string {
	if stored != "" {
		return stored
	}
	if i := indexByte(jid, '@'); i > 0 {
		return jid[:i]
	}
	return jid
}

func indexByte(s string, c byte) int {
	for i := 0; i < len(s); i++ {
		if s[i] == c {
			return i
		}
	}
	return -1
}

func ensureDir(path string) error {
	if err := os.MkdirAll(path, 0o700); err != nil {
		return err
	}
	return os.Chmod(path, 0o700)
}

func writeState(path string, obj map[string]any) {
	obj["updated"] = nowISO()
	raw := []byte(fmt.Sprintf("%s\n", mustJSON(obj)))
	_ = os.WriteFile(path, raw, 0o600)
}

func pairedMarker(dataDir string) string {
	return filepath.Join(dataDir, "paired")
}

func markPaired(dataDir string, paired bool) {
	path := pairedMarker(dataDir)
	if paired {
		_ = os.WriteFile(path, []byte("1\n"), 0o600)
		return
	}
	_ = os.Remove(path)
}
