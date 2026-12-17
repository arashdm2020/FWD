package finance

import (
	"context"
	"crypto/rand"
	"encoding/base32"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

var referenceEncoding = base32.NewEncoding("0123456789ABCDEFGHJKMNPQRSTVWXYZ").WithPadding(base32.NoPadding)

func reference() string {
	var entropy [12]byte
	rand.Read(entropy[:])
	encoded := referenceEncoding.EncodeToString(entropy[:])
	return "TR-" + encoded[:8] + "-" + encoded[8:11] + "-" + encoded[11:13] + "-" + encoded[13:18]
}

type posting struct {
	account  string
	currency string
	side     string
	amount   int64
}

type journal struct {
	id        string
	reference string
}

// post seals a journal and applies its projections through the database boundary.
func (s Store) post(ctx context.Context, tx pgx.Tx, kind string, corrects *string, entries []posting) (journal, error) {
	var result journal
	for range 4 {
		result.reference = reference()
		err := tx.QueryRow(ctx, `INSERT INTO journals (environment,brand_id,kind,reference,corrects)
            VALUES ($1,$2,$3,$4,$5) ON CONFLICT (environment,brand_id,reference) DO NOTHING RETURNING id::text`,
			s.Environment, s.Brand, kind, result.reference, corrects).Scan(&result.id)
		if err == nil {
			break
		}
		if !errors.Is(err, pgx.ErrNoRows) {
			return journal{}, err
		}
	}
	if result.id == "" {
		return journal{}, errors.New("reference allocation failed")
	}
	for index, line := range entries {
		if _, err := tx.Exec(ctx, `INSERT INTO ledger_entries VALUES ($1,$2,$3,$4,$5,$6,$7,$8)`,
			s.Environment, s.Brand, result.id, index+1, line.account, line.currency, line.side, line.amount); err != nil {
			return journal{}, err
		}
	}
	_, err := tx.Exec(ctx, `UPDATE journals SET posted=true WHERE (environment,brand_id,id)=($1,$2,$3)`,
		s.Environment, s.Brand, result.id)
	var dbErr *pgconn.PgError
	if errors.As(err, &dbErr) && dbErr.Code == "22003" {
		return journal{}, ErrInvalid
	}
	return result, err
}
