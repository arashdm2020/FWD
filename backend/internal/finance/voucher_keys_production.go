package finance

import (
	"errors"
	"io"
	"os"
)

// LoadProductionVoucherKeys never creates or replaces key material.
func LoadProductionVoucherKeys(path string) (*VoucherKeys, error) {
	if path == "" {
		return nil, errors.New("production voucher key path required")
	}

	info, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}

	if !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 {
		return nil, errors.New("unsafe production voucher key file")
	}

	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	opened, err := f.Stat()
	if err != nil {
		return nil, err
	}

	if !os.SameFile(info, opened) ||
		!opened.Mode().IsRegular() ||
		opened.Mode().Perm()&0077 != 0 {
		return nil, errors.New("unsafe production voucher key file")
	}

	data, err := io.ReadAll(io.LimitReader(f, 65))
	if err != nil {
		return nil, err
	}
	defer clear(data)

	if len(data) != 64 {
		return nil, errors.New("invalid production voucher key length")
	}

	keys := new(VoucherKeys)
	copy(keys.lookup[:], data[:32])
	copy(keys.wrapping[:], data[32:])

	if keys.lookup == keys.wrapping ||
		keys.lookup == [32]byte{} ||
		keys.wrapping == [32]byte{} {
		return nil, errors.New("invalid production voucher key material")
	}

	return keys, nil
}
