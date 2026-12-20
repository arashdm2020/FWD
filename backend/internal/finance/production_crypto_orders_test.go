package finance

import "testing"

func TestTronAddress(t *testing.T) {
	got, err := tronAddress("410000000000000000000000000000000000000000")
	if err != nil || got != "T9yD14Nj9j7xAB4dbGeiX9h8unkKHxuWwb" {
		t.Fatalf("address conversion failed")
	}
	for _, bad := range []string{"", "4100", "420000000000000000000000000000000000000000", "not-hex"} {
		if _, err := tronAddress(bad); err == nil {
			t.Fatal("invalid address accepted")
		}
	}
}

func TestDecodeTronAddress(t *testing.T) {
	got, err := decodeTronAddress("T9yD14Nj9j7xAB4dbGeiX9h8unkKHxuWwb")
	if err != nil || got != "410000000000000000000000000000000000000000" {
		t.Fatal("valid address rejected")
	}
	for _, v := range []string{"", "T9yD14Nj9j7xAB4dbGeiX9h8unkKHxuWwa", "410000000000000000000000000000000000000000"} {
		if _, err := decodeTronAddress(v); err == nil {
			t.Fatal("invalid address accepted")
		}
	}
}
