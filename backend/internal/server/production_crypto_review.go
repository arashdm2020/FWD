package server

import (
	"net/http"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/finance"
)

func (api API) productionCryptoReviewRoutes(mux *http.ServeMux, store *finance.ProductionVoucherStore) {
	mux.HandleFunc("GET /v1/treasury/review/crypto", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		result, err := store.TreasuryReview.Queue(r.Context(), session.Value)
		voucherResponse(w, result, err)
	})
	mux.HandleFunc("POST /v1/treasury/review/crypto/attest", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			TXID        string    `json:"txid"`
			Index       *int      `json:"eventIndex"`
			Contract    string    `json:"contractHex"`
			Destination string    `json:"destinationHex"`
			Amount      string    `json:"nativeAmount"`
			BlockTime   time.Time `json:"blockTime"`
			Proof       string    `json:"proof"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		if in.Index == nil {
			failure(w, 422, "invalid_evidence")
			return
		}
		err = store.TreasuryReview.Attest(r.Context(), session.Value, in.TXID, *in.Index, in.Contract, in.Destination, in.Amount, in.BlockTime, in.Proof)
		voucherResponse(w, map[string]string{"status": "attested"}, err)
	})
	mux.HandleFunc("POST /v1/treasury/review/crypto/{order}/decision", func(w http.ResponseWriter, r *http.Request) {
		session, err := r.Cookie(cookieName)
		if err != nil {
			failure(w, 401, "unauthenticated")
			return
		}
		var in struct {
			Approved   *bool  `json:"approved"`
			EventIndex *int   `json:"eventIndex"`
			Reason     string `json:"reason"`
		}
		if !decodeFinancial(w, r, &in) {
			return
		}
		if in.Approved == nil {
			failure(w, 422, "invalid_evidence")
			return
		}
		result, err := store.TreasuryReview.Decide(r.Context(), session.Value, r.PathValue("order"), *in.Approved, in.EventIndex, in.Reason)
		voucherResponse(w, result, err)
	})
}
