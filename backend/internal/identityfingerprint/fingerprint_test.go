package identityfingerprint

import (
	"bytes"
	"testing"
)

func TestDerive(t *testing.T) {
	key := bytes.Repeat([]byte{1}, 32)
	a, err := Derive(key, []byte("verified-person-1"))
	if err != nil || len(a) != 64 {
		t.Fatal("invalid result")
	}
	b, _ := Derive(key, []byte("verified-person-1"))
	if a != b {
		t.Fatal("unstable fingerprint")
	}
	c, _ := Derive(key, []byte("verified-person-2"))
	if a == c {
		t.Fatal("subject collision")
	}
	d, _ := Derive(bytes.Repeat([]byte{2}, 32), []byte("verified-person-1"))
	if a == d {
		t.Fatal("key separation failed")
	}
	for _, test := range []struct{ k, s []byte }{{nil, []byte("x")}, {make([]byte, 32), []byte("x")}, {key, nil}, {key, make([]byte, 257)}} {
		if _, err := Derive(test.k, test.s); err == nil {
			t.Fatal("invalid input accepted")
		}
	}
}
