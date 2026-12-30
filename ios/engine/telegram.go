package engine

import (
	"archive/zip"
	"context"
	"encoding/base64"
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

// DownloadProgress holds live download progress state for a queued/active/finished download.
type DownloadProgress struct {
	Active     bool   `json:"active"`
	Queued     bool   `json:"queued"`
	MsgID      int    `json:"msgId"`
	Filename   string `json:"filename"`
	Downloaded int64  `json:"downloaded"`
	Total      int64  `json:"total"`
	Done       bool   `json:"done"`
	Error      string `json:"error"`
	DestPath   string `json:"destPath"`
}

type downloadJob struct {
	channel    string
	msgID      int
	destPath   string
	filename   string
	active     atomic.Bool
	queued     atomic.Bool
	done       atomic.Bool
	downloaded atomic.Int64
	total      atomic.Int64
	errMsg     atomic.Value
	cancelMu   sync.Mutex
	cancel     context.CancelFunc
	order      int64
}

var (
	mu            sync.Mutex
	cfgAPIID      int
	cfgAPIHash    string
	cfgSession    string
	authMu        sync.Mutex
	authClient    *telegram.Client
	authCancel    context.CancelFunc
	authReadyCh   chan struct{}
	authDoneCh    chan struct{}
	authRunErr    error
	dlMu          sync.Mutex
	dlJobs        = make(map[int]*downloadJob)
	dlOrderSeq    int64
	dlSem         = make(chan struct{}, 2) // Up to 2 concurrent Telegram downloads
	versionRe     = regexp.MustCompile(`(?i)(?:^|[\s_\-v])(\d+(?:\.\d+){1,3})(?:$|[\s_\-\.\(])`)
	cleanExtRe    = regexp.MustCompile(`(?i)\.ipa$`)
	cleanSepRe    = regexp.MustCompile(`[_\-\.]+`)
	multiSpcRe    = regexp.MustCompile(`\s+`)
)

func init() {}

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

// SendCodeResult describes the exact delivery channel returned by Telegram.
type SendCodeResult struct {
	PhoneCodeHash string `json:"phoneCodeHash"`
	Delivery      string `json:"delivery"`
	NextType      string `json:"nextType"`
	Timeout       int    `json:"timeout"`
}

func describeSentCodeType(t tg.AuthSentCodeTypeClass) string {
	switch t.(type) {
	case *tg.AuthSentCodeTypeApp:
		return "Telegram app chat (from 'Telegram' / 777000)"
	case *tg.AuthSentCodeTypeSMS:
		return "SMS text message"
	case *tg.AuthSentCodeTypeCall:
		return "phone call"
	case *tg.AuthSentCodeTypeFlashCall:
		return "flash call"
	case *tg.AuthSentCodeTypeMissedCall:
		return "missed call"
	case *tg.AuthSentCodeTypeEmailCode:
		return "email"
	case *tg.AuthSentCodeTypeFragmentSMS:
		return "Fragment SMS"
	default:
		return fmt.Sprintf("Telegram (%T)", t)
	}
}

func describeNextCodeType(t tg.AuthCodeTypeClass) string {
	switch t.(type) {
	case *tg.AuthCodeTypeSMS:
		return "SMS"
	case *tg.AuthCodeTypeCall:
		return "call"
	case *tg.AuthCodeTypeFlashCall:
		return "flash call"
	case *tg.AuthCodeTypeMissedCall:
		return "missed call"
	case *tg.AuthCodeTypeFragmentSMS:
		return "Fragment SMS"
	default:
		return ""
	}
}

func marshalSentCode(sent tg.AuthSentCodeClass) (string, error) {
	switch s := sent.(type) {
	case *tg.AuthSentCode:
		res := SendCodeResult{
			PhoneCodeHash: s.PhoneCodeHash,
			Delivery:      describeSentCodeType(s.Type),
			NextType:      describeNextCodeType(s.NextType),
			Timeout:       s.Timeout,
		}
		b, err := json.Marshal(res)
		if err != nil {
			return "", err
		}
		return string(b), nil
	default:
		return "", fmt.Errorf("unexpected SendCode response: %T", sent)
	}
}

// SendCode sends a Telegram login OTP to the given phone number (E.164 format, e.g. +447554466650).
// Starts a fresh live MTProto connection so ResendCode/SignIn use the exact same auth session & auth_key.
func SendCode(phone string) (string, error) {
	phone = strings.TrimSpace(phone)
	if phone == "" {
		return "", errors.New("phone number is required")
	}
	closeAuthClient()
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

// SendCodeDetailed sends a login OTP on a fresh live connection and returns JSON with exact delivery method.
func SendCodeDetailed(phone string) (string, error) {
	phone = strings.TrimSpace(phone)
	if phone == "" {
		return "", errors.New("phone number is required")
	}
	closeAuthClient()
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
	return marshalSentCode(sent)
}

// ResendCode invokes Telegram's auth.resendCode to escalate delivery (e.g. from in-app chat to SMS).
func ResendCode(phone string, phoneCodeHash string) (string, error) {
	phone = strings.TrimSpace(phone)
	phoneCodeHash = strings.TrimSpace(phoneCodeHash)
	if phone == "" || phoneCodeHash == "" {
		return "", errors.New("phone and phoneCodeHash are required")
	}
	client, err := ensureAuthClient()
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	sent, err := client.API().AuthResendCode(ctx, &tg.AuthResendCodeRequest{
		PhoneNumber:   phone,
		PhoneCodeHash: phoneCodeHash,
	})
	if err != nil {
		return "", err
	}
	return marshalSentCode(sent)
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

// QRLoginStatus holds live QR code login state.
type QRLoginStatus struct {
	Active bool   `json:"active"`
	Status string `json:"status"` // "", "WAITING", "OK", "NEED_2FA", "ERROR"
	URL    string `json:"url"`
	Error  string `json:"error"`
}

var (
	qrMu     sync.Mutex
	qrCancel context.CancelFunc
	qrActive bool
	qrStatus string
	qrURL    string
	qrErrMsg string
)

func setQRState(active bool, status, url, errMsg string) {
	qrMu.Lock()
	qrActive = active
	qrStatus = status
	qrURL = url
	qrErrMsg = errMsg
	qrMu.Unlock()
}

// StartQRLogin starts Telegram QR code login (auth.exportLoginToken) without needing SMS/OTP.
func StartQRLogin() error {
	CancelQRLogin()
	closeAuthClient()

	mu.Lock()
	apiID := cfgAPIID
	apiHash := cfgAPIHash
	mu.Unlock()
	if apiID <= 0 || apiHash == "" {
		return errors.New("configure API ID and API Hash first")
	}

	client, err := ensureAuthClient()
	if err != nil {
		return err
	}

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	qrMu.Lock()
	qrCancel = cancel
	qrActive = true
	qrStatus = "STARTING"
	qrURL = ""
	qrErrMsg = ""
	qrMu.Unlock()

	go func() {
		defer func() {
			cancel()
			qrMu.Lock()
			qrCancel = nil
			qrActive = false
			qrMu.Unlock()
		}()

		for {
			select {
			case <-ctx.Done():
				qrMu.Lock()
				if qrStatus != "OK" && qrStatus != "NEED_2FA" {
					qrStatus = "ERROR"
					qrErrMsg = "QR login expired. Tap again for a new code."
				}
				qrMu.Unlock()
				return
			default:
			}

			res, err := client.API().AuthExportLoginToken(ctx, &tg.AuthExportLoginTokenRequest{
				APIID:   apiID,
				APIHash: apiHash,
			})
			if err != nil {
				if strings.Contains(err.Error(), "SESSION_PASSWORD_NEEDED") {
					setQRState(false, "NEED_2FA", "", "")
					return
				}
				if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
					return
				}
				setQRState(false, "ERROR", "", err.Error())
				return
			}

			switch r := res.(type) {
			case *tg.AuthLoginToken:
				encoded := base64.RawURLEncoding.EncodeToString(r.Token)
				setQRState(true, "WAITING", "tg://login?token="+encoded, "")
				select {
				case <-ctx.Done():
					return
				case <-time.After(2 * time.Second):
				}
			case *tg.AuthLoginTokenMigrateTo:
				if err := client.MigrateTo(ctx, r.DCID); err != nil {
					setQRState(false, "ERROR", "", fmt.Sprintf("DC migrate failed: %v", err))
					return
				}
				imp, err := client.API().AuthImportLoginToken(ctx, r.Token)
				if err != nil {
					if strings.Contains(err.Error(), "SESSION_PASSWORD_NEEDED") {
						setQRState(false, "NEED_2FA", "", "")
						return
					}
					setQRState(false, "ERROR", "", err.Error())
					return
				}
				if _, ok := imp.(*tg.AuthLoginTokenSuccess); ok {
					setQRState(false, "OK", "", "")
					closeAuthClient()
					return
				}
			case *tg.AuthLoginTokenSuccess:
				setQRState(false, "OK", "", "")
				closeAuthClient()
				return
			default:
				setQRState(false, "ERROR", "", fmt.Sprintf("unexpected QR response: %T", res))
				return
			}
		}
	}()
	return nil
}

// GetQRLoginStatus returns JSON describing the active/last QR login attempt.
func GetQRLoginStatus() string {
	qrMu.Lock()
	s := QRLoginStatus{
		Active: qrActive,
		Status: qrStatus,
		URL:    qrURL,
		Error:  qrErrMsg,
	}
	qrMu.Unlock()
	b, _ := json.Marshal(s)
	return string(b)
}

// CancelQRLogin stops any active QR login polling loop.
func CancelQRLogin() {
	qrMu.Lock()
	if qrCancel != nil {
		qrCancel()
		qrCancel = nil
	}
	qrActive = false
	qrMu.Unlock()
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

type progressWriterAt struct {
	w   io.WriterAt
	job *downloadJob
}

func (p *progressWriterAt) WriteAt(b []byte, off int64) (int, error) {
	n, err := p.w.WriteAt(b, off)
	if n > 0 && p.job != nil {
		p.job.downloaded.Add(int64(n))
	}
	return n, err
}

// EnqueueDownload queues an .ipa download from channelUsername/msgID into destPath.
// Multiple downloads can be queued simultaneously; up to 2 run concurrently.
func EnqueueDownload(channelUsername string, msgID int, destPath string) error {
	if err := os.MkdirAll(filepath.Dir(destPath), 0o755); err != nil {
		return fmt.Errorf("create download dir: %w", err)
	}
	dlMu.Lock()
	if existing, ok := dlJobs[msgID]; ok && (existing.active.Load() || existing.queued.Load()) {
		dlMu.Unlock()
		return nil // Already queued or downloading
	}
	dlOrderSeq++
	job := &downloadJob{
		channel:  channelUsername,
		msgID:    msgID,
		destPath: destPath,
		filename: filepath.Base(destPath),
		order:    dlOrderSeq,
	}
	job.queued.Store(true)
	job.errMsg.Store("")
	dlJobs[msgID] = job
	dlMu.Unlock()

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Minute)
	job.cancelMu.Lock()
	job.cancel = cancel
	job.cancelMu.Unlock()

	go func() {
		defer func() {
			cancel()
			job.cancelMu.Lock()
			job.cancel = nil
			job.cancelMu.Unlock()
			job.active.Store(false)
			job.queued.Store(false)
		}()

		select {
		case dlSem <- struct{}{}:
			defer func() { <-dlSem }()
		case <-ctx.Done():
			job.errMsg.Store("cancelled")
			return
		}

		job.queued.Store(false)
		job.active.Store(true)

		client, err := newClient()
		if err != nil {
			job.errMsg.Store(err.Error())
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
			job.total.Store(doc.Size)
			if fn := extractFilename(doc); fn != "" {
				job.filename = fn
			}

			out, err := os.Create(tmpPath)
			if err != nil {
				return fmt.Errorf("create file: %w", err)
			}
			// Pre-allocate target file size for fast parallel random-access pwrite calls.
			if doc.Size > 0 {
				_ = out.Truncate(doc.Size)
			}
			pw := &progressWriterAt{w: out, job: job}
			d := downloader.NewDownloader().WithPartSize(512 * 1024)
			_, dlErr := d.Download(api, doc.AsInputDocumentFileLocation()).WithThreads(16).Parallel(runCtx, pw)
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
			job.errMsg.Store(err.Error())
			return
		}
		job.done.Store(true)
	}()
	return nil
}

// StartDownloadIPA queues a download (kept for compatibility).
func StartDownloadIPA(channelUsername string, msgID int, destPath string) error {
	return EnqueueDownload(channelUsername, msgID, destPath)
}

func snapshotJob(j *downloadJob) DownloadProgress {
	er, _ := j.errMsg.Load().(string)
	return DownloadProgress{
		Active:     j.active.Load(),
		Queued:     j.queued.Load(),
		MsgID:      j.msgID,
		Filename:   j.filename,
		Downloaded: j.downloaded.Load(),
		Total:      j.total.Load(),
		Done:       j.done.Load(),
		Error:      er,
		DestPath:   j.destPath,
	}
}

// GetAllDownloads returns a JSON array of all queued, active, and finished downloads.
func GetAllDownloads() string {
	dlMu.Lock()
	jobs := make([]*downloadJob, 0, len(dlJobs))
	for _, j := range dlJobs {
		jobs = append(jobs, j)
	}
	dlMu.Unlock()
	out := make([]DownloadProgress, 0, len(jobs))
	for _, j := range jobs {
		out = append(out, snapshotJob(j))
	}
	b, _ := json.Marshal(out)
	return string(b)
}

// GetDownloadProgress returns JSON describing the most recent download.
func GetDownloadProgress() string {
	dlMu.Lock()
	var latest *downloadJob
	for _, j := range dlJobs {
		if latest == nil || j.order > latest.order {
			latest = j
		}
	}
	dlMu.Unlock()
	if latest == nil {
		b, _ := json.Marshal(DownloadProgress{})
		return string(b)
	}
	b, _ := json.Marshal(snapshotJob(latest))
	return string(b)
}

// CancelDownloadByID aborts a specific queued/active download.
func CancelDownloadByID(msgID int) {
	dlMu.Lock()
	j, ok := dlJobs[msgID]
	dlMu.Unlock()
	if !ok {
		return
	}
	j.cancelMu.Lock()
	if j.cancel != nil {
		j.cancel()
	}
	j.cancelMu.Unlock()
}

// CancelDownload aborts all active/queued downloads.
func CancelDownload() {
	dlMu.Lock()
	jobs := make([]*downloadJob, 0, len(dlJobs))
	for _, j := range dlJobs {
		jobs = append(jobs, j)
	}
	dlMu.Unlock()
	for _, j := range jobs {
		j.cancelMu.Lock()
		if j.cancel != nil {
			j.cancel()
		}
		j.cancelMu.Unlock()
	}
}

// ExtractIPAInfoPlist opens an .ipa archive and returns the raw bytes of Payload/<App>.app/Info.plist.
func ExtractIPAInfoPlist(ipaPath string) ([]byte, error) {
	zr, err := zip.OpenReader(ipaPath)
	if err != nil {
		return nil, err
	}
	defer zr.Close()

	for _, f := range zr.File {
		name := strings.ReplaceAll(f.Name, "\\", "/")
		parts := strings.Split(name, "/")
		if len(parts) == 3 &&
			strings.EqualFold(parts[0], "Payload") &&
			strings.HasSuffix(strings.ToLower(parts[1]), ".app") &&
			parts[2] == "Info.plist" {
			rc, err := f.Open()
			if err != nil {
				return nil, err
			}
			data, err := io.ReadAll(io.LimitReader(rc, 4*1024*1024))
			rc.Close()
			if err != nil {
				return nil, err
			}
			return data, nil
		}
	}
	return nil, errors.New("Info.plist not found in IPA")
}

// ClearFinishedDownloads removes completed/failed jobs from memory.
func ClearFinishedDownloads() {
	dlMu.Lock()
	for id, j := range dlJobs {
		if !j.active.Load() && !j.queued.Load() {
			delete(dlJobs, id)
		}
	}
	dlMu.Unlock()
}
