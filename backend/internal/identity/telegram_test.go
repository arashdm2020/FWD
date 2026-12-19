package identity

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"net/url"
	"sort"
	"strconv"
	"strings"
	"testing"
	"time"
)

func signedTelegramData(token string, at time.Time) string {
	values := url.Values{
		"auth_date": {strconv.FormatInt(at.Unix(), 10)},
		"query_id":  {"test-query"},
		"user":      {`{"id":123456789,"first_name":"Test"}`},
	}

	var fields []string
	for key, entries := range values {
		fields = append(fields, key+"="+entries[0])
	}
	sort.Strings(fields)

	secret := hmac.New(sha256.New, []byte("WebAppData"))
	secret.Write([]byte(token))

	mac := hmac.New(sha256.New, secret.Sum(nil))
	mac.Write([]byte(strings.Join(fields, "\n")))

	values.Set("hash", hex.EncodeToString(mac.Sum(nil)))
	return values.Encode()
}

func TestTelegramInitData(t *testing.T) {
	now := time.Now().UTC()
	token := "123456:synthetic-test-token"
	valid := signedTelegramData(token, now)

	tests := []struct {
		name  string
		raw   string
		token string
		valid bool
	}{
		{"valid", valid, token, true},
		{"wrong-token", valid, "wrong", false},
		{"expired", signedTelegramData(
			token, now.Add(-6*time.Minute),
		), token, false},
		{"future", signedTelegramData(
			token, now.Add(time.Minute),
		), token, false},
		{"duplicate", valid + "&auth_date=1", token, false},
		{"tampered", strings.Replace(
			valid, "123456789", "987654321", 1,
		), token, false},
		{"empty", "", token, false},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			result, err := VerifyTelegramInitData(
				tc.raw, tc.token, now,
			)

			if (err == nil) != tc.valid {
				t.Fatalf("unexpected result: %v", err)
			}

			if tc.valid && result.User.ID != 123456789 {
				t.Fatal("incorrect Telegram identity")
			}
		})
	}
}
