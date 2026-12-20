package finance

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5"
)

// WebhookSigner uses independently provisioned per-destination keys.
func WebhookSigner(key []byte, issued int64, eventID string, body []byte) (string, error) {
	if len(key) < 32 || !uuidPattern.MatchString(eventID) || issued <= 0 || !json.Valid(body) {
		return "", ErrInvalid
	}
	mac := hmac.New(sha256.New, key)
	mac.Write([]byte(strconv.FormatInt(issued, 10) + "." + eventID + "."))
	mac.Write(body)
	return hex.EncodeToString(mac.Sum(nil)), nil
}

type ProductionWebhookLease struct {
	Lease       string          `json:"lease"`
	Destination string          `json:"destination"`
	KeyVersion  int             `json:"keyVersion"`
	Event       json.RawMessage `json:"event"`
	Dead        bool            `json:"dead"`
}

// Lease and finish use a dedicated worker connection with no runtime role membership.
func LeaseProductionWebhook(ctx context.Context, db queryer) (*ProductionWebhookLease, error) {
	var raw []byte
	if err := db.QueryRow(ctx, "SELECT public.lease_production_merchant_delivery()", pgx.QueryExecModeExec).Scan(&raw); err != nil {
		return nil, err
	}
	if raw == nil {
		return nil, nil
	}
	var lease ProductionWebhookLease
	if err := json.Unmarshal(raw, &lease); err != nil {
		return nil, err
	}
	if !lease.Dead && (!uuidPattern.MatchString(lease.Lease) || lease.KeyVersion < 1 || !json.Valid(lease.Event)) {
		return nil, errors.New("invalid delivery lease")
	}
	return &lease, nil
}

func FinishProductionWebhook(ctx context.Context, db queryer, lease string, delivered bool) (bool, error) {
	if !uuidPattern.MatchString(lease) {
		return false, ErrInvalid
	}
	var ok bool
	err := db.QueryRow(ctx, "SELECT public.finish_production_merchant_delivery($1::uuid,$2::boolean)",
		pgx.QueryExecModeExec, lease, delivered).Scan(&ok)
	return ok, err
}

func WebhookTimestamp(now time.Time) int64 {
	return now.UTC().Unix()
}
