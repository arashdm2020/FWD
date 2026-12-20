package finance

import (
	"context"
	"encoding/json"
	"strings"

	"github.com/jackc/pgx/v5"
)

func (s Store) ProductionRead(ctx context.Context, token, view, value string, dest any) error {
	if s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return ErrPolicy
	}
	if view == "resolve" {
		value = strings.TrimPrefix(strings.TrimSpace(value), "@")
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.read_production_wallet($1::text,$2::text,$3::text)`, pgx.QueryExecModeExec, token, view, value).Scan(&raw)
	if err != nil {
		return productionTransferError(err)
	}
	return json.Unmarshal(raw, dest)
}
