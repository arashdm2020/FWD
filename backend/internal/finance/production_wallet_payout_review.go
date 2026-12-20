package finance

import (
	"context"
	"encoding/json"
	"errors"
	"math/big"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

func (s *ProductionVoucherStore) WalletPayoutReview(ctx context.Context, token, action, id string, confirmed *bool, hash, fee, evidence string) (json.RawMessage, error) {
	if s == nil || s.DB == nil || s.Environment != "production" || s.Brand != "fwd" {
		return nil, ErrPolicy
	}
	if action != "queue" && !uuidPattern.MatchString(id) {
		return nil, ErrInvalid
	}
	var raw []byte
	var err error
	switch action {
	case "queue":
		err = s.DB.QueryRow(ctx, `SELECT public.read_production_wallet_payout_queue($1::text)`, pgx.QueryExecModeExec, token).Scan(&raw)
	case "begin":
		err = s.DB.QueryRow(ctx, `SELECT public.begin_production_wallet_payout($1::text,$2::uuid)`, pgx.QueryExecModeExec, token, id).Scan(&raw)
	case "decide":
		n, ok := new(big.Int).SetString(fee, 10)
		if confirmed == nil || !ok || n.Sign() < 0 || n.BitLen() > 100 || n.String() != fee {
			return nil, ErrInvalid
		}
		var txhash any
		if hash != "" {
			txhash = hash
		}
		for range 4 {
			err = s.DB.QueryRow(ctx, `SELECT public.decide_production_wallet_payout($1::text,$2::uuid,$3::boolean,$4::text,$5::text::numeric,$6::text,$7::text)`,
				pgx.QueryExecModeExec, token, id, *confirmed, txhash, fee, evidence, reference()).Scan(&raw)
			var e *pgconn.PgError
			if !errors.As(err, &e) || e.Message != "reference_collision" {
				break
			}
		}
	default:
		return nil, ErrInvalid
	}
	if err != nil {
		return nil, treasuryReviewError(err)
	}
	if action == "queue" || action == "begin" {
		var data map[string]any
		if json.Unmarshal(raw, &data) != nil {
			return nil, ErrPolicy
		}
		convert := func(item map[string]any) bool {
			for _, key := range []string{"destination", "source", "contract"} {
				if v, ok := item[key].(string); ok {
					addr, e := tronAddress(v)
					if e != nil {
						return false
					}
					item[key] = addr
				}
			}
			return true
		}
		if action == "queue" {
			if items, ok := data["items"].([]any); ok {
				for _, v := range items {
					if item, ok := v.(map[string]any); !ok || !convert(item) {
						return nil, ErrPolicy
					}
				}
			}
		} else if !convert(data) {
			return nil, ErrPolicy
		}
		return json.Marshal(data)
	}
	return json.RawMessage(raw), nil
}
