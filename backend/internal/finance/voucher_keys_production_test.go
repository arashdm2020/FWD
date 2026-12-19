package finance

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestProductionVoucherKeys(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "voucher.key")

	if _, err := LoadProductionVoucherKeys(path); err == nil {
		t.Fatal("missing key accepted")
	}

	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("loader created missing key")
	}

	material := append(
		bytes.Repeat([]byte{0x41}, 32),
		bytes.Repeat([]byte{0x42}, 32)...,
	)

	cases := []struct {
		name  string
		data  []byte
		mode  os.FileMode
		valid bool
	}{
		{"valid", material, 0600, true},
		{"short", material[:63], 0600, false},
		{"oversized", append(append([]byte{}, material...), 1), 0600, false},
		{"zero", make([]byte, 64), 0600, false},
		{"identical", bytes.Repeat([]byte{1}, 64), 0600, false},
		{"public", material, 0644, false},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			p := filepath.Join(dir, tc.name)

			if err := os.WriteFile(p, tc.data, tc.mode); err != nil {
				t.Fatal(err)
			}

			if err := os.Chmod(p, tc.mode); err != nil {
				t.Fatal(err)
			}

			keys, err := LoadProductionVoucherKeys(p)

			if !tc.valid {
				if err == nil {
					t.Fatal("unsafe key accepted")
				}
				return
			}

			if err != nil {
				t.Fatal(err)
			}

			code := voucherCode("standard")
			digest := keys.digest("production/fwd", code)

			envelope, err := keys.encrypt(code, digest)
			if err != nil {
				t.Fatal(err)
			}

			restored, err := keys.decrypt(envelope, digest)
			if err != nil || restored != code {
				t.Fatal("encryption round trip failed")
			}

			if _, err := keys.decrypt(
				envelope,
				keys.digest("sandbox/fwd", code),
			); err == nil {
				t.Fatal("cross-environment AAD accepted")
			}
		})
	}

	link := filepath.Join(dir, "symlink")

	if err := os.Symlink(filepath.Join(dir, "valid"), link); err != nil {
		t.Fatal(err)
	}

	if _, err := LoadProductionVoucherKeys(link); err == nil {
		t.Fatal("symlink accepted")
	}
}
