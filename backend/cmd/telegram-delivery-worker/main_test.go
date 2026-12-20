package main

import (
	"context"
	"io"
	"net/http"
	"strings"
	"testing"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
func TestTelegramOutcome(t *testing.T) {
	for _, tc := range []struct {
		status          int
		body            string
		sent, permanent bool
		delay           int
	}{
		{200, `{"ok":true}`, true, false, 30},
		{403, `{"ok":false}`, false, true, 30},
		{429, `{"ok":false,"parameters":{"retry_after":90}}`, false, false, 90},
		{500, `{"ok":false}`, false, false, 30},
	} {
		client := &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			if r.URL.Host != "api.telegram.org" || !strings.HasSuffix(r.URL.Path, "/sendMessage") {
				t.Fatal("unexpected target")
			}
			body, _ := io.ReadAll(r.Body)
			if strings.Contains(string(body), "voucher") || !strings.Contains(string(body), "notification") {
				t.Fatal("unexpected message")
			}
			return &http.Response{StatusCode: tc.status, Body: io.NopCloser(strings.NewReader(tc.body)), Header: make(http.Header)}, nil
		})}
		got := send(context.Background(), client, "test", "123", "https://fwd.foxwd.tech")
		if got.sent != tc.sent || got.permanent != tc.permanent || got.delay != tc.delay {
			t.Fatal("unexpected outcome", tc.status)
		}
	}
}
