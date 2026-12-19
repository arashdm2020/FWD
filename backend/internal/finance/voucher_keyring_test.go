package finance

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestProductionVoucherKeyring(t *testing.T) {
	dir := t.TempDir()

	write := func(name string, a, b byte) {
		t.Helper()
		data := append(
			bytes.Repeat([]byte{a}, 32),
			bytes.Repeat([]byte{b}, 32)...,
		)

		if err := os.WriteFile(
			filepath.Join(dir, name), data, 0600,
		); err != nil {
			t.Fatal(err)
		}
	}

	write("voucher-v1.key", 1, 2)
	write("voucher-v2.key", 3, 4)

	ring, err := LoadProductionVoucherKeyring(
		dir, 2, []int{1, 2},
	)
	if err != nil {
		t.Fatal(err)
	}

	version, current, err := ring.Active()
	if err != nil || version != 2 || current == nil {
		t.Fatal("incorrect active version")
	}

	old, err := ring.Version(1)
	if err != nil {
		t.Fatal(err)
	}

	code := voucherCode("standard")
	digest := old.digest("production/fwd", code)

	envelope, err := old.encrypt(code, digest)
	if err != nil {
		t.Fatal(err)
	}

	restored, err := old.decrypt(envelope, digest)
	if err != nil || restored != code {
		t.Fatal("historical voucher unavailable")
	}

	if _, err := current.decrypt(envelope, digest); err == nil {
		t.Fatal("wrong key version accepted")
	}

	if _, err := ring.Version(99); err == nil {
		t.Fatal("unknown version accepted")
	}

	if _, err := LoadProductionVoucherKeyring(
		dir, 3, []int{1, 2},
	); err == nil {
		t.Fatal("missing active version accepted")
	}

	if _, err := LoadProductionVoucherKeyring(
		dir, 1, []int{1, 1},
	); err == nil {
		t.Fatal("duplicate version accepted")
	}

	write("voucher-v3.key", 1, 5)

	if _, err := LoadProductionVoucherKeyring(
		dir, 3, []int{1, 3},
	); err == nil {
		t.Fatal("reused key material accepted")
	}
}
