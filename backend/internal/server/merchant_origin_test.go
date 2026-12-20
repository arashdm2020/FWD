package server

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestMerchantCredentialOriginRequired(t *testing.T) {
	h := HandlerWithPasskeys(Config{Environment: "production", Origin: "https://fwd.example"}, nil, nil)
	for _, tc := range []struct {
		path string
		want int
	}{
		{"/v1/merchant/services/123/credentials", http.StatusForbidden},
		{"/v1/merchant/orders", http.StatusNotFound},
	} {
		r := httptest.NewRequest(http.MethodPost, tc.path, strings.NewReader("{}"))
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != tc.want {
			t.Errorf("%s: got %d want %d", tc.path, w.Code, tc.want)
		}
	}
}
