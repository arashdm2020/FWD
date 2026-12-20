package server

import "testing"

func TestPrivateReadOnlyAllowsOnlyProbes(t *testing.T) {
	for _, tc := range []struct {
		method, path string
		want         bool
	}{
		{"GET", "/healthz", true}, {"GET", "/readyz", true},
		{"GET", "/v1/meta", true}, {"POST", "/v1/transfers/confirm", false},
		{"POST", "/v1/vouchers/command", false}, {"POST", "/telegram/webhook", false},
		{"GET", "/v1/wallet", false}, {"POST", "/healthz", false},
	} {
		if got := privateReadOnlyAllows(tc.method, tc.path); got != tc.want {
			t.Errorf("%s %s: got %v, want %v", tc.method, tc.path, got, tc.want)
		}
	}
	if err := (Config{Environment: "production", PrivateReadOnly: true}).validate(); err == nil {
		t.Fatal("private mode accepted in production")
	}
}
