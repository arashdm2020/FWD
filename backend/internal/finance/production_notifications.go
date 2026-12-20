package finance

import (
	"context"
	"encoding/json"

	"github.com/jackc/pgx/v5"
)

func (s *ProductionVoucherStore) Notifications(ctx context.Context, token string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.read_production_notifications($1::text)`, pgx.QueryExecModeExec, token).Scan(&raw)
	return json.RawMessage(raw), productionTransferError(err)
}
func (s *ProductionVoucherStore) ReadNotification(ctx context.Context, token, id string) error {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(id) {
		return ErrInvalid
	}
	_, err := s.DB.Exec(ctx, `SELECT public.mark_production_notification_read($1::text,$2::uuid)`, pgx.QueryExecModeExec, token, id)
	return productionTransferError(err)
}

func (s *ProductionVoucherStore) TelegramNotificationPreference(ctx context.Context, token string, enabled *bool) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil {
		return nil, ErrPolicy
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.production_telegram_preference($1::text,$2::boolean)`, pgx.QueryExecModeExec, token, enabled).Scan(&raw)
	return json.RawMessage(raw), productionTransferError(err)
}
