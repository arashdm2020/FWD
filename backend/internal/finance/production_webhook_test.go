package finance

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"testing"
)

func TestProductionWebhookSignature(t *testing.T) {
	key := make([]byte, 32)
	event := "11111111-1111-4111-8111-111111111111"
	body := []byte(`{"state":"settled"}`)
	signature, err := WebhookSigner(key, 123, event, body)
	if err != nil {
		t.Fatal(err)
	}
	mac := hmac.New(sha256.New, key)
	mac.Write([]byte("123." + event + "."))
	mac.Write(body)
	if signature != hex.EncodeToString(mac.Sum(nil)) {
		t.Fatal("signature mismatch")
	}
	if _, err := WebhookSigner(key[:8], 123, event, body); err == nil {
		t.Fatal("short key accepted")
	}
	if _, err := WebhookSigner(key, 123, event, []byte("{")); err == nil {
		t.Fatal("invalid payload accepted")
	}
}
