package server

import (
	"net/http"

	"github.com/arashdm2020/FWD/backend/internal/passkey"
)

func passkeyRoutes(mux *http.ServeMux, service *passkey.Service) {
	mux.HandleFunc("GET /v1/passkeys/status", func(w http.ResponseWriter, r *http.Request) {
		cookie, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		registered, enrollable, err := service.Status(r.Context(), cookie.Value)
		if err != nil {
			failure(w, 403, "passkey_denied")
			return
		}
		write(w, 200, map[string]bool{"registered": registered, "enrollable": enrollable})
	})
	for _, ceremony := range []string{"register", "verify"} {
		mux.HandleFunc("POST /v1/passkeys/"+ceremony+"/begin", func(w http.ResponseWriter, r *http.Request) {
			cookie, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			id, options, err := service.Begin(r.Context(), cookie.Value, ceremony)
			if err != nil {
				failure(w, 403, "passkey_denied")
				return
			}
			write(w, 200, map[string]any{"id": id, "options": options})
		})
		mux.HandleFunc("POST /v1/passkeys/"+ceremony+"/finish", func(w http.ResponseWriter, r *http.Request) {
			cookie, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
			if err = service.Finish(r.Context(), cookie.Value, r.Header.Get("X-Passkey-Ceremony"), ceremony, r); err != nil {
				failure(w, 403, "passkey_denied")
				return
			}
			write(w, 200, map[string]bool{"verified": true})
		})
	}
}

func payoutPasskeyRoutes(mux *http.ServeMux, service *passkey.Service) {
	for _, action := range []string{"begin", "finish"} {
		mux.HandleFunc("POST /v1/passkeys/payout/{id}/"+action, func(w http.ResponseWriter, r *http.Request) {
			cookie, err := r.Cookie(cookieName)
			if err != nil {
				failure(w, 401, "unauthenticated")
				return
			}
			ceremony := "payout:" + r.PathValue("id")
			if action == "begin" {
				id, options, err := service.Begin(r.Context(), cookie.Value, ceremony)
				if err != nil {
					failure(w, 403, "passkey_denied")
					return
				}
				write(w, 200, map[string]any{"id": id, "options": options})
				return
			}
			r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
			if err = service.Finish(r.Context(), cookie.Value, r.Header.Get("X-Passkey-Ceremony"), ceremony, r); err != nil {
				failure(w, 403, "passkey_denied")
				return
			}
			write(w, 200, map[string]bool{"verified": true})
		})
	}
}
