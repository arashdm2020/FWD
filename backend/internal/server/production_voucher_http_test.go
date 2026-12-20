package server

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/finance"
	"github.com/arashdm2020/FWD/backend/internal/identity"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// This test is enabled only by the acceptance harness after creating a fresh
// copy of the disposable production schema and installing restricted contracts.
func TestProductionVoucherHTTP(t *testing.T) {
	dsn := os.Getenv("FWD_PRODUCTION_VOUCHER_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("disposable production voucher database required")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	admin, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal("test database unavailable")
	}
	defer admin.Close()
	var database string
	if err := admin.QueryRow(ctx, "SELECT current_database()").Scan(&database); err != nil || database != "fwd_voucher_http_test" {
		t.Fatal("unexpected test database")
	}
	var randomToken [32]byte
	rand.Read(randomToken[:])
	token := base64.RawURLEncoding.EncodeToString(randomToken[:])
	digest := sha256.Sum256([]byte(token))
	const actor = "20000000-0000-4000-8000-000000000021"
	for _, query := range []string{
		`INSERT INTO users (environment,brand_id,id,username,display_name) VALUES ('production','fwd','20000000-0000-4000-8000-000000000021','httptestissuer','HTTP Test')`,
		`INSERT INTO wallets (environment,brand_id,user_id) VALUES ('production','fwd','20000000-0000-4000-8000-000000000021')`,
		`INSERT INTO ledger_accounts (environment,brand_id,owner_id,purpose,currency,balance) VALUES ('production','fwd','20000000-0000-4000-8000-000000000021','wallet','USD',100000000)`,
		`INSERT INTO voucher_policies VALUES ('production','fwd',1,100,false,9,10,now()+interval '1 hour')`,
	} {
		if _, err := admin.Exec(ctx, query); err != nil {
			t.Fatal("disposable fixture setup failed", err)
		}
	}
	if _, err := admin.Exec(ctx, `INSERT INTO sessions (environment,brand_id,digest,user_id,expires_at)
		VALUES ('production','fwd',$1,$2,now()+interval '10 minutes')`, digest[:], actor); err != nil {
		t.Fatal("session fixture setup failed")
	}
	config, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		t.Fatal("invalid test database configuration")
	}
	config.AfterConnect = func(ctx context.Context, conn *pgx.Conn) error {
		_, err := conn.Exec(ctx, "SET ROLE fwd_runtime")
		return err
	}
	pool, err := pgxpool.NewWithConfig(ctx, config)
	if err != nil {
		t.Fatal("restricted test database unavailable")
	}
	defer pool.Close()
	var role string
	if err := pool.QueryRow(ctx, "SELECT current_user").Scan(&role); err != nil || role != "fwd_runtime" {
		t.Fatal("restricted role must be active")
	}
	dir := t.TempDir()
	keyData := make([]byte, 64)
	rand.Read(keyData)
	if err := os.WriteFile(filepath.Join(dir, "voucher-v1.key"), keyData, 0600); err != nil {
		t.Fatal("test key provisioning failed")
	}
	clear(keyData)
	keyring, err := finance.LoadProductionVoucherKeyring(dir, 1, []int{1})
	if err != nil {
		t.Fatal("test keyring unavailable")
	}
	store, err := finance.NewProductionVoucherStore(finance.Store{
		DB: pool, Scope: identity.Scope{Environment: "production", Brand: "fwd"},
	}, keyring)
	if err != nil {
		t.Fatal("production voucher store unavailable")
	}
	cfg := Config{Environment: "production", Origin: "https://fwd.example",
		ProductionIdentityOnly: true, TelegramBotToken: "test-only-token"}
	handler := buildHandlerWithProductionVouchers(cfg, pool, finance.VoucherStore{}, true, store)
	call := func(method, path, key string, input any) (int, []byte) {
		payload, _ := json.Marshal(input)
		req := httptest.NewRequest(method, path, bytes.NewReader(payload))
		req.Header.Set("Origin", cfg.Origin)
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Idempotency-Key", key)
		req.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		res := httptest.NewRecorder()
		handler.ServeHTTP(res, req)
		return res.Code, res.Body.Bytes()
	}
	issue := finance.VoucherCommand{Action: "issue", Currency: "USD", Kind: "standard", Amount: "10"}
	status, first := call("POST", "/v1/vouchers/command", "http-issue", issue)
	if status != 200 {
		t.Fatalf("issuance status=%d", status)
	}
	status, repeated := call("POST", "/v1/vouchers/command", "http-issue", issue)
	var issued, replay finance.VoucherResult
	if status != 200 || json.Unmarshal(repeated, &replay) != nil || bytes.Contains(repeated, []byte(`"code":`)) {
		t.Fatal("issuance replay exposed code")
	}

	if err := json.Unmarshal(first, &issued); err != nil || issued.VoucherID == "" || bytes.Contains(first, []byte(`"code":`)) || replay.VoucherID != issued.VoucherID || replay.Reference != issued.Reference {
		t.Fatal("invalid issuance receipt")
	}
	status, listed := call("GET", "/v1/vouchers", "", finance.VoucherCommand{})
	status, _ = call("POST", "/v1/vouchers/reveal", "", map[string]string{"voucherId": issued.VoucherID})
	if status != 403 {
		t.Fatalf("unverified disclosure: %d", status)
	}
	if _, err := admin.Exec(ctx, `INSERT INTO voucher_stepups VALUES ('production','fwd',$1,$2,now()+interval '2 minutes')`, digest[:], actor); err != nil {
		t.Fatal("strong-factor fixture failed", err)
	}
	status, revealed := call("POST", "/v1/vouchers/reveal", "", map[string]string{"voucherId": issued.VoucherID})
	var secret struct {
		Code string `json:"code"`
	}
	if status != 200 || json.Unmarshal(revealed, &secret) != nil || secret.Code == "" {
		t.Fatalf("authorized disclosure: %d", status)
	}

	var inventory []finance.Voucher
	if status != 200 || json.Unmarshal(listed, &inventory) != nil || len(inventory) != 1 ||
		inventory[0].ID != issued.VoucherID || inventory[0].Amount != "10.000000" {
		t.Fatal("owner inventory mismatch")
	}
	redeem := finance.VoucherCommand{Action: "redeem", VoucherID: issued.VoucherID}
	var wg sync.WaitGroup
	statuses := make(chan int, 2)
	for _, key := range []string{"http-redeem-a", "http-redeem-b"} {
		wg.Go(func() {
			status, _ := call("POST", "/v1/vouchers/command", key, redeem)
			statuses <- status
		})
	}
	wg.Wait()
	close(statuses)
	var accepted, rejected int
	for status := range statuses {
		switch status {
		case 200:
			accepted++
		case 409:
			rejected++
		}
	}
	if accepted != 1 || rejected != 1 {
		t.Fatalf("concurrent redemption: accepted=%d rejected=%d", accepted, rejected)
	}
	var wallet, liability int64
	if err := admin.QueryRow(ctx, `SELECT
		(SELECT balance FROM ledger_accounts WHERE purpose='wallet' AND currency='USD'),
		(SELECT balance FROM ledger_accounts WHERE purpose='voucher' AND currency='USD')`).Scan(&wallet, &liability); err != nil ||
		wallet != 100000000 || liability != 0 {
		t.Fatal("financial conservation failed")
	}
	issue.Amount = "20"
	status, first = call("POST", "/v1/vouchers/command", "http-split-issue", issue)
	if status != 200 || json.Unmarshal(first, &issued) != nil {
		t.Fatal("split parent issuance failed")
	}
	split := finance.VoucherCommand{Action: "split", VoucherID: issued.VoucherID, Weights: []int{1, 1}}
	status, first = call("POST", "/v1/vouchers/command", "http-split", split)
	var children finance.VoucherResult
	if status != 200 || json.Unmarshal(first, &children) != nil || len(children.Children) != 2 ||
		children.Fee != "0.200000" || children.Net != "19.800000" {
		t.Fatalf("split allocation failed: status=%d", status)
	}
	status, repeated = call("POST", "/v1/vouchers/command", "http-split", split)
	var splitReplay finance.VoucherResult
	if status != 200 || json.Unmarshal(repeated, &splitReplay) != nil || bytes.Contains(repeated, []byte(`"codes":`)) || splitReplay.Reference != children.Reference {
		t.Fatal("split replay exposed codes")
	}

	for i, id := range children.Children {
		status, _ := call("POST", "/v1/vouchers/command", "child-"+id,
			finance.VoucherCommand{Action: "redeem", VoucherID: id})
		if status != 200 {
			t.Fatalf("child %d redemption failed: %d", i, status)
		}
	}
	var fee int64
	if err := admin.QueryRow(ctx, `SELECT
		(SELECT balance FROM ledger_accounts WHERE purpose='wallet' AND currency='USD'),
		(SELECT balance FROM ledger_accounts WHERE purpose='voucher' AND currency='USD'),
		(SELECT balance FROM ledger_accounts WHERE purpose='fee' AND currency='USD')`).Scan(&wallet, &liability, &fee); err != nil ||
		wallet != 99800000 || liability != 0 || fee != 200000 {
		t.Fatal("split financial conservation failed")
	}
	if _, err := admin.Exec(ctx, `INSERT INTO users (environment,brand_id,id,username,display_name)
		VALUES ('production','fwd','20000000-0000-4000-8000-000000000022','httptestreceiver','Receiver')`); err != nil {
		t.Fatal("recipient setup failed")
	}
	if _, err := admin.Exec(ctx, `INSERT INTO wallets (environment,brand_id,user_id)
		VALUES ('production','fwd','20000000-0000-4000-8000-000000000022')`); err != nil {
		t.Fatal("recipient wallet setup failed")
	}
	issue.Amount = "10"
	status, first = call("POST", "/v1/vouchers/command", "http-transfer-issue", issue)
	if status != 200 || json.Unmarshal(first, &issued) != nil {
		t.Fatal("transfer parent issuance failed")
	}
	status, first = call("POST", "/v1/vouchers/preview", "", finance.VoucherPreviewInput{
		VoucherID: issued.VoucherID, Recipient: "httptestreceiver", Source: "code",
	})
	var quote finance.VoucherPreview
	if status != 200 || json.Unmarshal(first, &quote) != nil || quote.Fee != "0.100000" || quote.Net != "9.900000" {
		t.Fatalf("transfer quote failed: status=%d", status)
	}
	send := finance.VoucherCommand{Action: "send", RelatedID: quote.ID}
	status, first = call("POST", "/v1/vouchers/command", "http-send", send)
	var sent finance.VoucherResult
	if status != 200 || json.Unmarshal(first, &sent) != nil || sent.Status != "transferred" || sent.Net != quote.Net {
		t.Fatalf("transfer failed: status=%d", status)
	}
	status, repeated = call("POST", "/v1/vouchers/command", "http-send", send)
	if status != 200 || !bytes.Equal(first, repeated) {
		t.Fatal("transfer replay differed")
	}
	status, first = call("GET", "/v1/vouchers/history?reference="+sent.Reference, "", nil)
	var history []finance.VoucherHistory
	if status != 200 || json.Unmarshal(first, &history) != nil || len(history) != 1 || history[0].Reference != sent.Reference {
		t.Fatal("transfer history receipt unavailable")
	}
	if err := admin.QueryRow(ctx, `SELECT
		(SELECT balance FROM ledger_accounts WHERE purpose='wallet' AND currency='USD'),
		(SELECT balance FROM ledger_accounts WHERE purpose='voucher' AND currency='USD'),
		(SELECT balance FROM ledger_accounts WHERE purpose='fee' AND currency='USD')`).Scan(&wallet, &liability, &fee); err != nil ||
		wallet != 89800000 || liability != 9900000 || fee != 300000 {
		t.Fatal("voucher transfer financial conservation failed")
	}
	// A01: competing dispositions must retire the same parent exactly once.
	issue.Amount = "20"
	status, first = call("POST", "/v1/vouchers/command", "http-race-issue", issue)
	if status != 200 || json.Unmarshal(first, &issued) != nil {
		t.Fatal("race issuance failed")
	}
	status, first = call("POST", "/v1/vouchers/preview", "", finance.VoucherPreviewInput{
		VoucherID: issued.VoucherID, Recipient: "httptestreceiver", Source: "code",
	})
	if status != 200 || json.Unmarshal(first, &quote) != nil {
		t.Fatal("race preview failed")
	}
	commands := []finance.VoucherCommand{
		{Action: "redeem", VoucherID: issued.VoucherID},
		{Action: "split", VoucherID: issued.VoucherID, Weights: []int{1, 1}},
		{Action: "send", RelatedID: quote.ID},
	}
	start := make(chan struct{})
	results := make(chan int, 100)
	for i := range 100 {
		wg.Go(func() {
			<-start
			status, _ := call("POST", "/v1/vouchers/command", fmt.Sprintf("race-disposition-%d", i), commands[i%len(commands)])
			results <- status
		})
	}
	close(start)
	wg.Wait()
	close(results)
	accepted, rejected = 0, 0
	for status := range results {
		switch status {
		case 200:
			accepted++
		case 409:
			rejected++
		default:
			t.Errorf("unexpected race status %d", status)
		}
	}
	if accepted != 1 || rejected != 99 {
		t.Fatalf("mixed disposition race: accepted=%d rejected=%d", accepted, rejected)
	}

}
