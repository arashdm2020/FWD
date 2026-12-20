package server

import (
	"crypto/subtle"
	"encoding/json"
	"io"
	"net/http"
	"regexp"
	"strings"
)

var telegramWebhookSecretPattern = regexp.MustCompile(`^[A-Za-z0-9_-]{32,256}$`)

// telegramWebhook only serves navigation commands. Financial actions always
// require a separately verified Mini App session.
func telegramWebhook(secret, origin string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		provided := r.Header.Get("X-Telegram-Bot-Api-Secret-Token")
		if !telegramWebhookSecretPattern.MatchString(secret) || subtle.ConstantTimeCompare([]byte(provided), []byte(secret)) != 1 {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		var update struct {
			Message *struct {
				Text string `json:"text"`
				Chat struct {
					ID   int64  `json:"id"`
					Type string `json:"type"`
				} `json:"chat"`
				From struct {
					ID    int64 `json:"id"`
					IsBot bool  `json:"is_bot"`
				} `json:"from"`
			} `json:"message"`
		}
		decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 65536))
		if decoder.Decode(&update) != nil || decoder.Decode(&struct{}{}) != io.EOF {
			http.Error(w, "invalid update", http.StatusBadRequest)
			return
		}
		m := update.Message
		if m == nil || m.Chat.Type != "private" || m.Chat.ID <= 0 || m.Chat.ID != m.From.ID || m.From.IsBot {
			w.WriteHeader(http.StatusOK)
			return
		}
		command := strings.Fields(m.Text)
		if len(command) == 0 || (command[0] != "/start" && command[0] != "/help" && command[0] != "/start@vchapp") {
			w.WriteHeader(http.StatusOK)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"method": "sendMessage", "chat_id": m.Chat.ID,
			"text":         "Open your FWD wallet to manage balances and vouchers. Financial confirmations take place inside the Mini App.",
			"reply_markup": map[string]any{"inline_keyboard": [][]any{{map[string]any{"text": "Open FWD Wallet", "web_app": map[string]string{"url": origin + "/production/"}}}}},
		})
	}
}
