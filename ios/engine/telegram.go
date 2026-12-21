package engine

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/gotd/td/session"
	"github.com/gotd/td/telegram"
	"github.com/gotd/td/telegram/auth"
	"github.com/gotd/td/telegram/downloader"
	"github.com/gotd/td/tg"
)

// ChannelIPA represents an .ipa document discovered in a Telegram channel.
type ChannelIPA struct {
	ID       int    `json:"id"`
	Filename string `json:"filename"`
	Size     int64  `json:"size"`
	Date     int    `json:"date"`
	Caption  string `json:"caption"`
	AppName  string `json:"appName"`
	Version  string `json:"version"`
}

// MeInfo represents the authenticated Telegram user.
type MeInfo struct {
	ID        int64  `json:"id"`
	FirstName string `json:"firstName"`
	LastName  string `json:"lastName"`
	Username  string `json:"username"`
	Phone     string `json:"phone"`
}

// DownloadProgress holds live download progress state.
type DownloadProgress struct {
	Active     bool   `json:"active"`
	MsgID      int    `json:"msgId"`
	Filename   string `json:"filename"`
	Downloaded int64  `json:"downloaded"`
	Total      int64  `json:"total"`
	Done       bool   `json:"done"`
	Error      string `json:"error"`
	DestPath   string `json:"destPath"`
}

var (
	mu           sync.Mutex
	cfgAPIID     int
	cfgAPIHash   string
	cfgSession   string
	authMu       sync.Mutex
	authClient   *telegram.Client
	authCancel   context.CancelFunc
	authReadyCh  chan struct{}
	authDoneCh   chan struct{}
	authRunErr   error
	dlCancelMu   sync.Mutex
	dlCancel     context.CancelFunc
	dlActive     atomic.Bool
	dlDone       atomic.Bool
	dlBytes      atomic.Int64
	dlTotal      atomic.Int64
	dlMsgID      atomic.Int64
	dlFilename   atomic.Value
	dlDestPath   atomic.Value
	dlErrMsg     atomic.Value
	versionRe    = regexp.MustCompile(`(?i)(?:^|[\s_\-v])(\d+(?:\.\d+){1,3})(?:$|[\s_\-\.\(])`)
	cleanExtRe   = regexp.MustCompile(`(?i)\.ipa$`)
	cleanSepRe   = regexp.MustCompile(`[_\-\.]+`)
	multiSpcRe   = regexp.MustCompile(`\s+`)
)

func init() {
	dlFilename.Store("")
	dlDestPath.Store("")
	dlErrMsg.Store("")
}

// Configure sets Telegram API credentials and session file path.
func Configure(apiID int, apiHash string, sessionPath string) error {
	if apiID <= 0 {
		return errors.New("API ID must be a positive integer")
	}
	apiHash = strings.TrimSpace(apiHash)
	if apiHash == "" {
		return errors.New("API Hash is required")
	}
	if sessionPath == "" {
		return errors.New("session path is required")
	}
	if err := os.MkdirAll(filepath.Dir(sessionPath), 0o755); err != nil {
		return fmt.Errorf("create session dir: %w", err)
	}
	mu.Lock()
	cfgAPIID = apiID
	cfgAPIHash = apiHash
	cfgSession = sessionPath
	mu.Unlock()
	return nil
}

func newClient() (*telegram.Client, error) {
	mu.Lock()
	apiID := cfgAPIID
	apiHash := cfgAPIHash
	sessPath := cfgSession
	mu.Unlock()
	if apiID <= 0 || apiHash == "" || sessPath == "" {
		return nil, errors.New("telegram engine not configured")
	}
	storage := &session.FileStorage{Path: sessPath}
	client := telegram.NewClient(apiID, apiHash, telegram.Options{
		SessionStorage: storage,
	})
	return client, nil
}

func withClient(timeout time.Duration, fn func(ctx context.Context, client *telegram.Client) error) error {
	client, err := newClient()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	return client.Run(ctx, func(runCtx context.Context) error {
		return fn(runCtx, client)
	})
}

// IsAuthorized checks whether the saved session is currently signed in.
func IsAuthorized() bool {
	mu.Lock()
	sessPath := cfgSession
	mu.Unlock()
	if sessPath == "" {
		return false
	}
	if _, err := os.Stat(sessPath); err != nil {
		return false
	}
	var authorized bool
	_ = withClient(20*time.Second, func(ctx context.Context, client *telegram.Client) error {
		status, err := client.Auth().Status(ctx)
		if err != nil {
			return err
		}
		authorized = status.Authorized
		return nil
	})
	return authorized
}

func stopAuthClientLocked() {
	if authCancel != nil {
		authCancel()
		authCancel = nil
	}
	if authDoneCh != nil {
		done := authDoneCh
		authDoneCh = nil
		authClient = nil
		authReadyCh = nil
		<-done
	}
}

func ensureAuthClient() (*telegram.Client, error) {
	authMu.Lock()
	defer authMu.Unlock()
	if authClient != nil && authReadyCh != nil {
		select {
		case <-authDoneCh:
			// Previous client exited, restart below.
			authClient = nil
			authCancel = nil
			authReadyCh = nil
			authDoneCh = nil
		default:
			return authClient, nil
		}
	}

	client, err := newClient()
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithCancel(context.Background())
	ready := make(chan struct{})
	done := make(chan struct{})
	authClient = client
	authCancel = cancel
	authReadyCh = ready
	authDoneCh = done
	authRunErr = nil

	go func() {
		defer close(done)
		err := client.Run(ctx, func(runCtx context.Context) error {
			close(ready)
			<-runCtx.Done()
			return nil
		})
		if err != nil && !errors.Is(err, context.Canceled) {
			authMu.Lock()
			authRunErr = err
			authMu.Unlock()
		}
	}()

	select {
	case <-ready:
		return client, nil
	case <-done:
		authMu.Lock()
		runErr := authRunErr
		authClient = nil
		authCancel = nil
		authReadyCh = nil
		authDoneCh = nil
		authMu.Unlock()
		if runErr != nil {
			return nil, runErr
		}
		return nil, errors.New("telegram connection closed during initialization")
	case <-time.After(30 * time.Second):
		stopAuthClientLocked()
		return nil, errors.New("timed out connecting to Telegram")
	}
}

func closeAuthClient() {
	authMu.Lock()
	defer authMu.Unlock()
	stopAuthClientLocked()
}

// SendCode sends a Telegram login OTP to the given phone number (E.164 format, e.g. +447554466650).
// Keeps the MTProto connection alive so SignIn uses the exact same auth session & auth_key.
func SendCode(phone string) (string, error) {
	phone = strings.TrimSpace(phone)
	if phone == "" {
		return "", errors.New("phone number is required")
	}
	client, err := ensureAuthClient()
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	sent, err := client.Auth().SendCode(ctx, phone, auth.SendCodeOptions{})
	if err != nil {
		return "", err
	}
	switch s := sent.(type) {
	case *tg.AuthSentCode:
		return s.PhoneCodeHash, nil
	default:
		return "", fmt.Errorf("unexpected SendCode response: %T", sent)
	}
}

// SignIn completes login using the OTP code and phoneCodeHash from SendCode on the same live MTProto session.
// Returns "OK" on success or "NEED_2FA" if a cloud password is required.
func SignIn(phone string, code string, phoneCodeHash string) (string, error) {
	phone = strings.TrimSpace(phone)
	code = strings.TrimSpace(code)
	phoneCodeHash = strings.TrimSpace(phoneCodeHash)
	if phone == "" || code == "" || phoneCodeHash == "" {
		return "", errors.New("phone, code, and phoneCodeHash are required")
	}
	client, err := ensureAuthClient()
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	_, err = client.Auth().SignIn(ctx, phone, code, phoneCodeHash)
	if err != nil {
		if errors.Is(err, auth.ErrPasswordAuthNeeded) {
			return "NEED_2FA", nil
		}
		return "", err
	}
	// Close auth client so session storage flushes cleanly to disk.
	closeAuthClient()
	return "OK", nil
}

// CheckPassword verifies the Telegram 2FA cloud password.
func CheckPassword(password string) (string, error) {
	if password == "" {
		return "", errors.New("password is required")
	}
	client, err := ensureAuthClient()
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	_, err = client.Auth().Password(ctx, password)
	if err != nil {
		return "", err
	}
	closeAuthClient()
	return "OK", nil
}

// GetMe returns JSON describing the currently signed-in Telegram account.
func GetMe() (string, error) {
	var info MeInfo
	err := withClient(25*time.Second, func(ctx context.Context, client *telegram.Client) error {
		self, err := client.Self(ctx)
		if err != nil {
			return err
		}
		info = MeInfo{
			ID:        self.ID,
			FirstName: self.FirstName,
			LastName:  self.LastName,
			Username:  self.Username,
			Phone:     self.Phone,
		}
		return nil
	})
	if err != nil {
		return "", err
	}
	data, err := json.Marshal(info)
	if err != nil {
		return "", err
	}
	return string(data), nil
}

// Logout logs out of Telegram and removes the local session file.
func Logout() error {
	closeAuthClient()
	mu.Lock()
	sessPath := cfgSession
	mu.Unlock()
	_ = withClient(20*time.Second, func(ctx context.Context, client *telegram.Client) error {
		_, err := client.API().AuthLogOut(ctx)
		return err
	})
	if sessPath != "" {
		_ = os.Remove(sessPath)
	}
	return nil
}

func resolveChannel(ctx context.Context, api *tg.Client, username string) (*tg.Channel, error) {
	username = strings.TrimSpace(username)
	username = strings.TrimPrefix(username, "https://t.me/s/")
	username = strings.TrimPrefix(username, "https://t.me/")
	username = strings.TrimPrefix(username, "http://t.me/")
	username = strings.TrimPrefix(username, "@")
	if idx := strings.Index(username, "/"); idx > 0 {
		username = username[:idx]
	}
	if username == "" {
		return nil, errors.New("channel username is empty")
	}
	res, err := api.ContactsResolveUsername(ctx, &tg.ContactsResolveUsernameRequest{
		Username: username,
	})
	if err != nil {
		return nil, fmt.Errorf("resolve @%s: %w", username, err)
	}
	for _, chat := range res.Chats {
		if ch, ok := chat.(*tg.Channel); ok {
			return ch, nil
		}
	}
	return nil, fmt.Errorf("channel @%s not found", username)
}

func extractFilename(doc *tg.Document) string {
	for _, attr := range doc.Attributes {
		if fn, ok := attr.(*tg.DocumentAttributeFilename); ok {
			return fn.FileName
		}
	}
	return ""
}

func parseAppNameAndVersion(filename string, caption string) (string, string) {
	base := cleanExtRe.ReplaceAllString(strings.TrimSpace(filename), "")
	version := ""
	if m := versionRe.FindStringSubmatch(base); len(m) >= 2 {
		version = m[1]
	} else if m := versionRe.FindStringSubmatch(caption); len(m) >= 2 {
		version = m[1]
	}

	appName := base
	if version != "" {
		if idx := strings.Index(appName, version); idx > 0 {
			appName = appName[:idx]
		}
	}
	// Strip trailing 'v' / 'V' left over from e.g. "YouTube_v19.45.2"
	appName = cleanSepRe.ReplaceAllString(appName, " ")
	appName = multiSpcRe.ReplaceAllString(appName, " ")
	appName = strings.TrimSpace(appName)
	appName = strings.TrimRight(appName, "vV ")
	if appName == "" {
		appName = base
	}
	return appName, version
}

// ListChannelIPAs scans recent messages in the Telegram channel and returns a JSON array of .ipa files.
func ListChannelIPAs(channelUsername string, limit int) (string, error) {
	if limit <= 0 {
		limit = 200
	}
	if limit > 1000 {
		limit = 1000
	}
	results := make([]ChannelIPA, 0, 64)
	err := withClient(90*time.Second, func(ctx context.Context, client *telegram.Client) error {
		api := client.API()
		ch, err := resolveChannel(ctx, api, channelUsername)
		if err != nil {
			return err
		}
		peer := &tg.InputPeerChannel{
			ChannelID:  ch.ID,
			AccessHash: ch.AccessHash,
		}
		offsetID := 0
		scanned := 0
		for scanned < limit {
			batch := limit - scanned
			if batch > 100 {
				batch = 100
			}
			hist, err := api.MessagesGetHistory(ctx, &tg.MessagesGetHistoryRequest{
				Peer:     peer,
				OffsetID: offsetID,
				Limit:    batch,
			})
			if err != nil {
				return fmt.Errorf("get history: %w", err)
			}
			var msgs []tg.MessageClass
			switch h := hist.(type) {
			case *tg.MessagesChannelMessages:
				msgs = h.Messages
			case *tg.MessagesMessagesSlice:
				msgs = h.Messages
			case *tg.MessagesMessages:
				msgs = h.Messages
			default:
				return fmt.Errorf("unexpected history type: %T", hist)
			}
			if len(msgs) == 0 {
				break
			}
			for _, mc := range msgs {
				if svc, ok := mc.(*tg.MessageService); ok {
					if offsetID == 0 || svc.ID < offsetID {
						offsetID = svc.ID
					}
					continue
				}
				m, ok := mc.(*tg.Message)
				if !ok {
					continue
				}
				if offsetID == 0 || m.ID < offsetID {
					offsetID = m.ID
				}
				media, ok := m.Media.(*tg.MessageMediaDocument)
				if !ok || media.Document == nil {
					continue
				}
				doc, ok := media.Document.(*tg.Document)
				if !ok {
					continue
				}
				fn := extractFilename(doc)
				if !strings.HasSuffix(strings.ToLower(fn), ".ipa") {
					continue
				}
				appName, version := parseAppNameAndVersion(fn, m.Message)
				results = append(results, ChannelIPA{
					ID:       m.ID,
					Filename: fn,
					Size:     doc.Size,
					Date:     m.Date,
					Caption:  m.Message,
					AppName:  appName,
					Version:  version,
				})
			}
			scanned += len(msgs)
			if len(msgs) < batch {
				break
			}
		}
		return nil
	})
	if err != nil {
		return "", err
	}
	data, err := json.Marshal(results)
	if err != nil {
		return "", err
	}
	return string(data), nil
}

type progressWriter struct {
	w io.Writer
}

func (p *progressWriter) Write(b []byte) (int, error) {
	n, err := p.w.Write(b)
	if n > 0 {
		dlBytes.Add(int64(n))
	}
	return n, err
}

// StartDownloadIPA downloads the .ipa from the given channel message ID to destPath in a background goroutine.
func StartDownloadIPA(channelUsername string, msgID int, destPath string) error {
	if dlActive.Load() {
		return errors.New("another download is already in progress")
	}
	if err := os.MkdirAll(filepath.Dir(destPath), 0o755); err != nil {
		return fmt.Errorf("create download dir: %w", err)
	}
	dlActive.Store(true)
	dlDone.Store(false)
	dlBytes.Store(0)
	dlTotal.Store(0)
	dlMsgID.Store(int64(msgID))
	dlFilename.Store(filepath.Base(destPath))
	dlDestPath.Store(destPath)
	dlErrMsg.Store("")

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Minute)
	dlCancelMu.Lock()
	dlCancel = cancel
	dlCancelMu.Unlock()

	go func() {
		defer func() {
			cancel()
			dlCancelMu.Lock()
			dlCancel = nil
			dlCancelMu.Unlock()
			dlActive.Store(false)
		}()

		client, err := newClient()
		if err != nil {
			dlErrMsg.Store(err.Error())
			return
		}
		tmpPath := destPath + ".part"
		err = client.Run(ctx, func(runCtx context.Context) error {
			api := client.API()
			ch, err := resolveChannel(runCtx, api, channelUsername)
			if err != nil {
				return err
			}
			res, err := api.ChannelsGetMessages(runCtx, &tg.ChannelsGetMessagesRequest{
				Channel: &tg.InputChannel{
					ChannelID:  ch.ID,
					AccessHash: ch.AccessHash,
				},
				ID: []tg.InputMessageClass{
					&tg.InputMessageID{ID: msgID},
				},
			})
			if err != nil {
				return fmt.Errorf("get message: %w", err)
			}
			var msgs []tg.MessageClass
			switch r := res.(type) {
			case *tg.MessagesChannelMessages:
				msgs = r.Messages
			default:
				return fmt.Errorf("unexpected messages response: %T", res)
			}
			if len(msgs) == 0 {
				return errors.New("message not found")
			}
			m, ok := msgs[0].(*tg.Message)
			if !ok {
				return errors.New("message is empty or deleted")
			}
			media, ok := m.Media.(*tg.MessageMediaDocument)
			if !ok || media.Document == nil {
				return errors.New("message has no document attachment")
			}
			doc, ok := media.Document.(*tg.Document)
			if !ok {
				return errors.New("invalid document")
			}
			dlTotal.Store(doc.Size)
			if fn := extractFilename(doc); fn != "" {
				dlFilename.Store(fn)
			}

			out, err := os.Create(tmpPath)
			if err != nil {
				return fmt.Errorf("create file: %w", err)
			}
			pw := &progressWriter{w: out}
			d := downloader.NewDownloader().WithPartSize(512 * 1024)
			_, dlErr := d.Download(api, doc.AsInputDocumentFileLocation()).WithThreads(4).Stream(runCtx, pw)
			closeErr := out.Close()
			if dlErr != nil {
				_ = os.Remove(tmpPath)
				return fmt.Errorf("download failed: %w", dlErr)
			}
			if closeErr != nil {
				_ = os.Remove(tmpPath)
				return fmt.Errorf("close file: %w", closeErr)
			}
			if err := os.Rename(tmpPath, destPath); err != nil {
				return fmt.Errorf("finalize file: %w", err)
			}
			return nil
		})
		if err != nil {
			_ = os.Remove(tmpPath)
			dlErrMsg.Store(err.Error())
			return
		}
		dlDone.Store(true)
	}()
	return nil
}

// GetDownloadProgress returns JSON describing the current/last download.
func GetDownloadProgress() string {
	fn, _ := dlFilename.Load().(string)
	dp, _ := dlDestPath.Load().(string)
	er, _ := dlErrMsg.Load().(string)
	p := DownloadProgress{
		Active:     dlActive.Load(),
		MsgID:      int(dlMsgID.Load()),
		Filename:   fn,
		Downloaded: dlBytes.Load(),
		Total:      dlTotal.Load(),
		Done:       dlDone.Load(),
		Error:      er,
		DestPath:   dp,
	}
	b, _ := json.Marshal(p)
	return string(b)
}

// CancelDownload aborts any active download.
func CancelDownload() {
	dlCancelMu.Lock()
	if dlCancel != nil {
		dlCancel()
	}
	dlCancelMu.Unlock()
}
