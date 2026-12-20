package server

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestTelegramWebhook(t *testing.T) {
	secret := strings.Repeat("x", 32)
	handler := telegramWebhook(secret, "https://fwd.example")
	payload := `{"update_id":1,"message":{"text":"/start","chat":{"id":42,"type":"private"},"from":{"id":42}}}`
	for _, tc := range []struct {
		name, secret, body string
		status             int
		button             bool
	}{
		{"missing secret", "", payload, 403, false},
		{"private start", secret, payload, 200, true},
		{"foreign chat", secret, strings.Replace(payload, `"id":42,"type":"private"`, `"id":43,"type":"private"`, 1), 200, false},
		{"malformed", secret, "{", 400, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodPost, "/telegram/webhook", strings.NewReader(tc.body))
			req.Header.Set("X-Telegram-Bot-Api-Secret-Token", tc.secret)
			res := httptest.NewRecorder()
			handler(res, req)
			if res.Code != tc.status || strings.Contains(res.Body.String(), `"web_app"`) != tc.button {
				t.Fatal("unexpected webhook response")
			}
		})
	}
}
