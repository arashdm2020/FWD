package finance

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

// Reveal requires a session-bound strong-factor grant at the database boundary.
func (s *ProductionVoucherStore) Reveal(ctx context.Context, token, id string) (string, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || s.Keyring == nil || !uuidPattern.MatchString(id) {
		return "", ErrInvalid
	}
	for range 4 {
		var raw []byte
		err := s.DB.QueryRow(ctx, `SELECT public.reveal_production_wallet_voucher($1::text,$2::uuid,$3::text)`,
			pgx.QueryExecModeExec, token, id, reference()).Scan(&raw)
		if err != nil {
			var dbErr *pgconn.PgError
			if errors.As(err, &dbErr) {
				if dbErr.Code == "23505" {
					continue
				}
				switch dbErr.Message {
				case "voucher_stepup_required":
					return "", ErrStepUp
				case "voucher_rate_limited":
					return "", ErrRate
				case "voucher_restricted":
					return "", ErrRestricted
				}
			}
			return "", productionTransferError(err)
		}
		var material productionVoucherMaterial
		if err := json.Unmarshal(raw, &material); err != nil {
			return "", err
		}
		keys, err := s.Keyring.Version(material.Version)
		if err != nil {
			return "", err
		}
		return keys.decrypt(material.Envelope, material.Digest)
	}
	return "", errors.New("voucher reference allocation failed")
}
