package finance

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

func supportError(err error) error {
	var e *pgconn.PgError
	if errors.As(err, &e) {
		switch e.Message {
		case "admin_forbidden":
			return ErrRestricted
		case "support_limit":
			return ErrRate
		}
	}
	return productionTransferError(err)
}

func (s *ProductionVoucherStore) SupportRead(ctx context.Context, token string, staff bool, ticket string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || (ticket != "" && !uuidPattern.MatchString(ticket)) {
		return nil, ErrInvalid
	}
	var id any
	if ticket != "" {
		id = ticket
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.read_production_support($1::text,$2::boolean,$3::uuid)`, pgx.QueryExecModeExec, token, staff, id).Scan(&raw)
	return json.RawMessage(raw), supportError(err)
}
func (s *ProductionVoucherStore) SupportWrite(ctx context.Context, token, id, ticket, action, body string) (json.RawMessage, error) {
	if s == nil || s.Environment != "production" || s.Brand != "fwd" || s.DB == nil || !uuidPattern.MatchString(id) || !uuidPattern.MatchString(ticket) ||
		!utf8.ValidString(body) || utf8.RuneCountInString(body) > 2000 || (action != "create" && action != "reply" && action != "staff_reply" && action != "close") ||
		(action == "close" && body != "") || (action != "close" && strings.TrimSpace(body) == "") {
		return nil, ErrInvalid
	}
	var raw []byte
	err := s.DB.QueryRow(ctx, `SELECT public.write_production_support($1::text,$2::uuid,$3::uuid,$4::text,$5::text)`,
		pgx.QueryExecModeExec, token, id, ticket, action, body).Scan(&raw)
	return json.RawMessage(raw), supportError(err)
}
