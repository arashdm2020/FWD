package finance

import (
	"errors"
	"fmt"
	"path/filepath"
)

type VoucherKeyring struct {
	active   int
	versions map[int]*VoucherKeys
}

func LoadProductionVoucherKeyring(
	directory string,
	active int,
	versions []int,
) (*VoucherKeyring, error) {
	if directory == "" || active < 1 ||
		len(versions) == 0 || len(versions) > 32 {
		return nil, errors.New("invalid voucher keyring configuration")
	}

	ring := &VoucherKeyring{
		active:   active,
		versions: make(map[int]*VoucherKeys),
	}

	for _, version := range versions {
		if version < 1 {
			return nil, errors.New("invalid voucher key version")
		}

		if _, exists := ring.versions[version]; exists {
			return nil, errors.New("duplicate voucher key version")
		}

		path := filepath.Join(
			directory,
			fmt.Sprintf("voucher-v%d.key", version),
		)

		keys, err := LoadProductionVoucherKeys(path)
		if err != nil {
			return nil, fmt.Errorf(
				"voucher key version %d unavailable: %w",
				version, err,
			)
		}

		for _, previous := range ring.versions {
			if keys.lookup == previous.lookup ||
				keys.lookup == previous.wrapping ||
				keys.wrapping == previous.lookup ||
				keys.wrapping == previous.wrapping {
				return nil, errors.New("reused voucher key material")
			}
		}

		ring.versions[version] = keys
	}

	if ring.versions[1] == nil {
		return nil, errors.New("stable intent key version unavailable")
	}
	if ring.versions[active] == nil {
		return nil, errors.New("active voucher key unavailable")
	}

	return ring, nil
}

func (r *VoucherKeyring) Active() (int, *VoucherKeys, error) {
	if r == nil {
		return 0, nil, ErrPolicy
	}

	keys, err := r.Version(r.active)
	return r.active, keys, err
}

func (r *VoucherKeyring) Version(version int) (*VoucherKeys, error) {
	if r == nil || r.versions[version] == nil {
		return nil, ErrPolicy
	}

	return r.versions[version], nil
}
