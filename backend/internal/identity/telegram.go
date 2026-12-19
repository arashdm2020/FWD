package identity

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/url"
	"sort"
	"strconv"
	"strings"
	"time"
)

var ErrTelegramAuth = errors.New("invalid telegram authentication")

const TelegramAuthTTL = 5 * time.Minute

type TelegramUser struct {
	ID           int64  `json:"id"`
	FirstName    string `json:"first_name"`
	LastName     string `json:"last_name"`
	Username     string `json:"username"`
	LanguageCode string `json:"language_code"`
}

type TelegramIdentity struct {
	User      TelegramUser
	AuthDate  time.Time
	ReplayKey [32]byte
}

func VerifyTelegramInitData(
	raw string,
	botToken string,
	now time.Time,
) (TelegramIdentity, error) {
	var result TelegramIdentity

	if raw == "" || len(raw) > 16384 || botToken == "" {
		return result, ErrTelegramAuth
	}

	values, err := url.ParseQuery(raw)
	if err != nil {
		return result, ErrTelegramAuth
	}

	for _, entries := range values {
		if len(entries) != 1 {
			return result, ErrTelegramAuth
		}
	}

	received, err := hex.DecodeString(values.Get("hash"))
	if err != nil || len(received) != sha256.Size {
		return result, ErrTelegramAuth
	}

	fields := make([]string, 0, len(values))

	for key, entries := range values {
		if key == "hash" {
			continue
		}

		fields = append(fields, key+"="+entries[0])
	}

	sort.Strings(fields)

	secret := hmac.New(
		sha256.New,
		[]byte("WebAppData"),
	)
	secret.Write([]byte(botToken))

	mac := hmac.New(sha256.New, secret.Sum(nil))
	mac.Write([]byte(strings.Join(fields, "\n")))

	if !hmac.Equal(received, mac.Sum(nil)) {
		return result, ErrTelegramAuth
	}

	timestamp, err := strconv.ParseInt(
		values.Get("auth_date"), 10, 64,
	)
	if err != nil {
		return result, ErrTelegramAuth
	}

	authDate := time.Unix(timestamp, 0).UTC()

	if authDate.After(now.Add(30*time.Second)) ||
		now.Sub(authDate) > TelegramAuthTTL {
		return result, ErrTelegramAuth
	}

	if err := json.Unmarshal(
		[]byte(values.Get("user")),
		&result.User,
	); err != nil || result.User.ID <= 0 {
		return TelegramIdentity{}, ErrTelegramAuth
	}

	result.AuthDate = authDate
	copy(result.ReplayKey[:], received)

	return result, nil
}
