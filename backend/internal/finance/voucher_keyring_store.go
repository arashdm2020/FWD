package finance

import (
	"context"
	"errors"
	"sort"

	"github.com/jackc/pgx/v5"
)

func (s VoucherStore) activeVoucherKeys() (int, *VoucherKeys, error) {
	if s.Keyring != nil {
		return s.Keyring.Active()
	}
	if s.Environment == "sandbox" && s.Keys != nil {
		return 1, s.Keys, nil
	}
	return 0, nil, ErrPolicy
}

func (s VoucherStore) voucherKeysForVersion(version int) (*VoucherKeys, error) {
	if s.Keyring != nil {
		return s.Keyring.Version(version)
	}
	if s.Environment == "sandbox" && version == 1 && s.Keys != nil {
		return s.Keys, nil
	}
	return nil, ErrPolicy
}

func (s VoucherStore) lookupVoucherCode(
	ctx context.Context,
	tx pgx.Tx,
	code string,
	id *string,
) error {
	versions := []int{1}

	if s.Keyring != nil {
		versions = make([]int, 0, len(s.Keyring.versions))
		for version := range s.Keyring.versions {
			versions = append(versions, version)
		}
		sort.Ints(versions)
	}

	scope := s.Environment + "/" + s.Brand
	found := ""

	for _, version := range versions {
		keys, err := s.voucherKeysForVersion(version)
		if err != nil {
			return err
		}

		var candidate string

		err = tx.QueryRow(ctx, `
            SELECT id::text FROM vouchers
            WHERE (environment,brand_id,key_version,digest)
                =($1,$2,$3,$4)
        `, s.Environment, s.Brand, version,
			keys.digest(scope, code)).Scan(&candidate)

		if errors.Is(err, pgx.ErrNoRows) {
			continue
		}
		if err != nil {
			return err
		}
		if found != "" {
			return ErrPolicy
		}
		found = candidate
	}

	if found == "" {
		return pgx.ErrNoRows
	}

	*id = found
	return nil
}
