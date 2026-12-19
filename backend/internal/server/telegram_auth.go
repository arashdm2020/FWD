package server

import (
	"errors"
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/identity"
)

type telegramAuthRequest struct {
	InitData string `json:"initData"`
	Username string `json:"username"`
}

func (api API) telegramAuth(
	botToken string,
) http.HandlerFunc {

	return func(w http.ResponseWriter, r *http.Request) {

		if api.config.Environment != "production" ||
			api.config.FixtureAuth ||
			botToken == "" {

			failure(w, 503, "authentication_unavailable")
			return
		}

		if r.Header.Get("Origin") != api.config.Origin {
			failure(w, 403, "invalid_origin")
			return
		}

		var input telegramAuthRequest

		if !decodeJSONLimit(
			w, r, &input, 65536,
		) {
			return
		}

		if len(input.InitData) > 16384 ||
			len(input.Username) > 128 {

			failure(w, 400, "invalid_authentication")
			return
		}

		token, err := api.store.SignInTelegram(
			r.Context(),
			input.InitData,
			botToken,
			input.Username,
		)

		switch {
		case errors.Is(err, identity.ErrTelegramAuth):
			failure(w, 401, "invalid_telegram_identity")
			return

		case errors.Is(err, identity.ErrTelegramReplay):
			failure(w, 409, "telegram_auth_consumed")
			return

		case errors.Is(err, identity.ErrRegistrationRequired):
			failure(w, 409, "registration_required")
			return

		case errors.Is(err, identity.ErrInvalidUsername):
			failure(w, 422, "invalid_username")
			return

		case errors.Is(err, identity.ErrUsernameUnavailable):
			failure(w, 409, "username_unavailable")
			return

		case err != nil:
			failure(w, 503, "authentication_unavailable")
			return
		}

		http.SetCookie(w, &http.Cookie{
			Name:     cookieName,
			Value:    token,
			Path:     "/v1/",
			HttpOnly: true,
			Secure:   true,
			SameSite: http.SameSiteStrictMode,
			MaxAge:   int(identity.SessionTTL.Seconds()),
		})

		w.Header().Set("Cache-Control", "no-store")
		w.WriteHeader(http.StatusNoContent)
	}
}
