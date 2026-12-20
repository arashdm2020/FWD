package passkey

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"net/http/httptest"
	"os"
	"testing"

	"github.com/fxamacker/cbor/v2"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestProductionPasskeyCeremonies(t *testing.T) {
	dsn := os.Getenv("FWD_PRODUCTION_VOUCHER_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("isolated production acceptance database required")
	}
	ctx := context.Background()
	admin, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	var db string
	if err = admin.QueryRow(ctx, "SELECT current_database()").Scan(&db); err != nil || db != "fwd_voucher_http_test" {
		t.Fatal("unexpected database")
	}
	var passwordBytes [32]byte
	if _, err = rand.Read(passwordBytes[:]); err != nil {
		t.Fatal(err)
	}
	password := hex.EncodeToString(passwordBytes[:])
	if _, err = admin.Exec(ctx, "CREATE ROLE fwd_passkey_test LOGIN NOINHERIT PASSWORD '"+password+"'; GRANT fwd_passkey_service TO fwd_passkey_test"); err != nil {
		t.Fatal(err)
	}
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.User = "fwd_passkey_test"
	cfg.ConnConfig.Password = password
	cfg.AfterConnect = func(ctx context.Context, c *pgx.Conn) error {
		_, err := c.Exec(ctx, "SET ROLE fwd_passkey_service")
		return err
	}
	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	svc, err := New(ctx, pool, "https://fwd.example")
	if err != nil {
		t.Fatal(err)
	}
	var raw [32]byte
	if _, err = rand.Read(raw[:]); err != nil {
		t.Fatal(err)
	}
	token := base64.RawURLEncoding.EncodeToString(raw[:])
	digest := sha256.Sum256([]byte(token))
	var actor string
	err = admin.QueryRow(ctx, `INSERT INTO users(environment,brand_id,id,username,display_name) VALUES ('production','fwd',gen_random_uuid(),'passkeytest','Passkey test') RETURNING id::text`).Scan(&actor)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = admin.Exec(ctx, `INSERT INTO wallets(environment,brand_id,user_id) VALUES ('production','fwd',$1)`, actor); err != nil {
		t.Fatal(err)
	}
	if _, err = admin.Exec(ctx, `INSERT INTO sessions VALUES ('production','fwd',$1,$2,now()+interval '10 minutes')`, digest[:], actor); err != nil {
		t.Fatal(err)
	}
	if _, _, err = svc.Begin(ctx, token, "register"); err == nil {
		t.Fatal("enrollment without approval")
	}
	if _, err = admin.Exec(ctx, `INSERT INTO production_passkey_enrollments VALUES ('production','fwd',$1,$2,'test-offline-approval',now()+interval '5 minutes',NULL)`, digest[:], actor); err != nil {
		t.Fatal(err)
	}
	private, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	credID := make([]byte, 32)
	if _, err = rand.Read(credID); err != nil {
		t.Fatal(err)
	}
	cose, err := cbor.Marshal(map[int]any{1: 2, 3: -7, -1: 1, -2: private.X.FillBytes(make([]byte, 32)), -3: private.Y.FillBytes(make([]byte, 32))})
	if err != nil {
		t.Fatal(err)
	}
	b64 := base64.RawURLEncoding.EncodeToString
	rp := sha256.Sum256([]byte("fwd.example"))
	begin := func(kind string) (string, string) {
		t.Helper()
		id, opts, err := svc.Begin(ctx, token, kind)
		if err != nil {
			t.Fatal("begin", kind, err)
		}
		b, _ := json.Marshal(opts)
		var v struct {
			PublicKey struct {
				Challenge string `json:"challenge"`
			} `json:"publicKey"`
		}
		if json.Unmarshal(b, &v) != nil || v.PublicKey.Challenge == "" {
			t.Fatalf("invalid options %s", b)
		}
		return id, v.PublicKey.Challenge
	}
	ceremony := func(challenge string, register bool, origin string, uv bool) []byte {
		typ := "webauthn.get"
		if register {
			typ = "webauthn.create"
		}
		client, _ := json.Marshal(map[string]string{"type": typ, "challenge": challenge, "origin": origin})
		flags := byte(1)
		if uv {
			flags |= 4
		}
		if register {
			flags |= 64
		}
		auth := append(append([]byte{}, rp[:]...), flags, 0, 0, 0, 1)
		response := map[string]any{"clientDataJSON": b64(client)}
		if register {
			auth = append(auth, make([]byte, 16)...)
			auth = binary.BigEndian.AppendUint16(auth, uint16(len(credID)))
			auth = append(auth, credID...)
			auth = append(auth, cose...)
			att, _ := cbor.Marshal(map[string]any{"fmt": "none", "authData": auth, "attStmt": map[string]any{}})
			response["attestationObject"] = b64(att)
		} else {
			auth[len(auth)-1] = 2
			hash := sha256.Sum256(client)
			signed := append(append([]byte{}, auth...), hash[:]...)
			h := sha256.Sum256(signed)
			sig, err := ecdsa.SignASN1(rand.Reader, private, h[:])
			if err != nil {
				t.Fatal(err)
			}
			response["authenticatorData"] = b64(auth)
			response["signature"] = b64(sig)
		}
		out, _ := json.Marshal(map[string]any{"id": b64(credID), "rawId": b64(credID), "type": "public-key", "response": response})
		return out
	}
	finish := func(id, kind string, body []byte) error {
		req := httptest.NewRequest("POST", "https://fwd.example/", bytes.NewReader(body))
		return svc.Finish(ctx, token, id, kind, req)
	}
	id, ch := begin("register")
	if err = finish(id, "register", ceremony(ch, true, "https://fwd.example", true)); err != nil {
		t.Fatal("registration", err)
	}
	if err = finish(id, "register", ceremony(ch, true, "https://fwd.example", true)); err == nil {
		t.Fatal("registration replay")
	}
	id, ch = begin("verify")
	if err = finish(id, "verify", ceremony(ch, false, "https://evil.example", true)); err == nil {
		t.Fatal("foreign origin accepted")
	}
	if err = finish(id, "verify", ceremony(ch, false, "https://fwd.example", true)); err == nil {
		t.Fatal("failed challenge replay")
	}
	id, ch = begin("verify")
	if err = finish(id, "verify", ceremony(ch, false, "https://fwd.example", false)); err == nil {
		t.Fatal("missing user verification accepted")
	}
	id, ch = begin("verify")
	if err = finish(id, "verify", ceremony(ch, false, "https://fwd.example", true)); err != nil {
		t.Fatal("verification", err)
	}
	var granted bool
	if err = admin.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM voucher_stepups WHERE session_digest=$1 AND user_id=$2 AND expires_at>now())`, digest[:], actor).Scan(&granted); err != nil || !granted {
		t.Fatal("missing session grant", err)
	}
}
