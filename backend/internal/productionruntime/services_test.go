package productionruntime

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/finance"
	"github.com/arashdm2020/FWD/backend/internal/server"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestIsolatedProductionServices(t *testing.T) {
	dsn := os.Getenv("FWD_RUNTIME_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("isolated runtime database required")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	admin, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	var name string
	if err = admin.QueryRow(ctx, "SELECT current_database()").Scan(&name); err != nil || name != "fwd_production_runtime_test" {
		t.Fatal("unexpected database")
	}
	var random [12]byte
	if _, err = rand.Read(random[:]); err != nil {
		t.Fatal(err)
	}
	password := hex.EncodeToString(random[:])
	dir := t.TempDir()
	roles := map[string]string{
		"FWD_CONSUMER_DATABASE_URL_FILE": "fwd_runtime", "FWD_IDENTITY_DATABASE_URL_FILE": "fwd_identity_runtime",
		"FWD_PASSKEY_DATABASE_URL_FILE": "fwd_passkey_service", "FWD_MERCHANT_MANAGEMENT_DATABASE_URL_FILE": "fwd_merchant_management_runtime",
		"FWD_TREASURY_REVIEW_DATABASE_URL_FILE": "fwd_treasury_review_runtime", "FWD_VOUCHER_REVIEW_DATABASE_URL_FILE": "fwd_voucher_review_runtime",
	}
	for env, role := range roles {
		login := role + "_" + password
		if _, err = admin.Exec(ctx, "CREATE ROLE "+login+" LOGIN NOINHERIT PASSWORD '"+password+"'; GRANT "+role+" TO "+login); err != nil {
			t.Fatal(err)
		}
		defer func() {
			if _, e := admin.Exec(ctx, "DROP ROLE "+login); e != nil {
				t.Error("role cleanup failed")
			}
		}()
		u, e := url.Parse(dsn)
		if e != nil {
			t.Fatal(e)
		}
		u.User = url.UserPassword(login, password)
		path := filepath.Join(dir, env)
		if e = os.WriteFile(path, []byte(u.String()), 0600); e != nil {
			t.Fatal(e)
		}
		t.Setenv(env, path)
	}
	var key [64]byte
	if _, err = rand.Read(key[:]); err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(filepath.Join(dir, "voucher-v1.key"), key[:], 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FWD_VOUCHER_KEY_DIRECTORY", dir)
	t.Setenv("FWD_VOUCHER_KEY_VERSIONS", "1")
	t.Setenv("FWD_VOUCHER_KEY_ACTIVE", "1")
	cfg := server.Config{Environment: "production", ProductionIdentityOnly: true, Origin: "https://fwd.foxwd.tech",
		TelegramBotToken: "synthetic-test", TelegramWebhookSecret: "synthetic-test"}
	services, err := Open(ctx, cfg)
	if err != nil {
		t.Fatal("service setup failed", err)
	}
	defer services.Close()
	for _, tc := range []struct {
		method, path string
		status       int
	}{
		{"GET", "/healthz", 200}, {"GET", "/readyz", 200}, {"GET", "/v1/wallet", 401},
		{"POST", "/v1/merchant/withdrawals", 401}, {"POST", "/v1/merchant/withdrawal-cancel", 401},
		{"POST", "/v1/sandbox/sign-in/merchant", 403},
	} {
		req := httptest.NewRequest(tc.method, tc.path, nil)
		rec := httptest.NewRecorder()
		services.Handler.ServeHTTP(rec, req)
		if rec.Code != tc.status {
			t.Errorf("%s %s: %d", tc.method, tc.path, rec.Code)
		}
	}
	// Exercise the same restricted HTTP and database services with synthetic
	// Telegram identities in this disposable database only.
	request := func(method, path, body string, cookie *http.Cookie, key string) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		if method == "POST" {
			req.Header.Set("Origin", cfg.Origin)
			req.Header.Set("Content-Type", "application/json")
		}
		if cookie != nil {
			req.AddCookie(cookie)
		}
		if key != "" {
			req.Header.Set("Idempotency-Key", key)
		}
		rec := httptest.NewRecorder()
		services.Handler.ServeHTTP(rec, req)
		return rec
	}
	login := func(id int, username string) *http.Cookie {
		t.Helper()
		values := url.Values{"auth_date": {strconv.FormatInt(time.Now().Unix(), 10)}, "query_id": {fmt.Sprintf("test-%d", id)}, "user": {fmt.Sprintf(`{"id":%d,"first_name":"Test"}`, id)}}
		fields := []string{}
		for k, v := range values {
			fields = append(fields, k+"="+v[0])
		}
		sort.Strings(fields)
		secret := hmac.New(sha256.New, []byte("WebAppData"))
		secret.Write([]byte(cfg.TelegramBotToken))
		mac := hmac.New(sha256.New, secret.Sum(nil))
		mac.Write([]byte(strings.Join(fields, "\n")))
		values.Set("hash", hex.EncodeToString(mac.Sum(nil)))
		body, _ := json.Marshal(map[string]string{"initData": values.Encode(), "username": username})
		rec := request("POST", "/v1/auth/telegram", string(body), nil, "")
		if rec.Code != 204 || len(rec.Result().Cookies()) != 1 {
			t.Fatalf("login status %d", rec.Code)
		}
		if replay := request("POST", "/v1/auth/telegram", string(body), nil, ""); replay.Code != 409 {
			t.Fatalf("replay status %d", replay.Code)
		}
		return rec.Result().Cookies()[0]
	}
	sender := login(987654321, "runtime_sender")
	receiver := login(987654322, "runtime_receiver")
	_ = receiver
	var senderID, receiverID string
	if err = admin.QueryRow(ctx, `SELECT u.id::text FROM users u WHERE environment='production' AND brand_id='fwd' AND username='runtime_sender'`).Scan(&senderID); err != nil {
		t.Fatal("sender lookup", err)
	}
	if err = admin.QueryRow(ctx, `SELECT u.id::text FROM users u WHERE environment='production' AND brand_id='fwd' AND username='runtime_receiver'`).Scan(&receiverID); err != nil {
		t.Fatal("recipient lookup", err)
	}
	// Test-only opening balance mirrors the isolated SQL acceptance fixtures.
	if _, err = admin.Exec(ctx, `UPDATE ledger_accounts SET balance=100000000 WHERE environment='production' AND brand_id='fwd' AND owner_id=$1 AND purpose='wallet' AND currency='USD'`, senderID); err != nil {
		t.Fatal("fixture funding", err)
	}
	previewBody, _ := json.Marshal(map[string]string{"recipientId": receiverID, "currency": "USD", "amount": "10"})
	rec := request("POST", "/v1/transfers/preview", string(previewBody), sender, "")
	if rec.Code != 201 {
		t.Fatalf("preview status %d", rec.Code)
	}
	var quote finance.Quote
	if err = json.NewDecoder(bytes.NewReader(rec.Body.Bytes())).Decode(&quote); err != nil || quote.ID == "" {
		t.Fatal("invalid preview")
	}
	confirmBody, _ := json.Marshal(map[string]string{"previewId": quote.ID})
	first := request("POST", "/v1/transfers/confirm", string(confirmBody), sender, "runtime-test-transfer")
	if first.Code != 200 {
		t.Fatalf("confirm status %d", first.Code)
	}
	retry := request("POST", "/v1/transfers/confirm", string(confirmBody), sender, "runtime-test-transfer")
	if retry.Code != 200 || !bytes.Equal(first.Body.Bytes(), retry.Body.Bytes()) {
		t.Fatalf("retry status %d", retry.Code)
	}
	var debit, credit, fee int64
	if err = admin.QueryRow(ctx, `SELECT
  (SELECT balance FROM ledger_accounts WHERE environment='production' AND brand_id='fwd' AND owner_id=$1 AND purpose='wallet' AND currency='USD'),
  (SELECT balance FROM ledger_accounts WHERE environment='production' AND brand_id='fwd' AND owner_id=$2 AND purpose='wallet' AND currency='USD'),
  (SELECT balance FROM ledger_accounts WHERE environment='production' AND brand_id='fwd' AND owner_id IS NULL AND purpose='fee' AND currency='USD')`, senderID, receiverID).Scan(&debit, &credit, &fee); err != nil || debit != 89900000 || credit != 10000000 || fee != 100000 {
		t.Fatalf("conservation failed: %d %d %d %v", debit, credit, fee, err)
	}

}
