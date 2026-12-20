package server

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
)

// Keep the public merchant contract aligned with the actual route registration.
func TestProductionMerchantOpenAPIPaths(t *testing.T) {
	raw, err := os.ReadFile("../../../api/production/merchant.openapi.json")
	if err != nil {
		t.Fatal(err)
	}
	var spec struct {
		Paths map[string]map[string]json.RawMessage `json:"paths"`
	}
	if err = json.Unmarshal(raw, &spec); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	(API{}).productionMerchantRoutes(mux, nil)
	for _, path := range []string{"/v1/merchant/orders", "/v1/merchant/redemptions", "/v1/merchant/refunds",
		"/v1/merchant/withdrawals", "/v1/merchant/withdrawal-cancel", "/v1/merchant/authorization",
		"/v1/merchant/transactions/{reference}", "/v1/merchant/operations/{operation}"} {
		method := "post"
		if strings.Contains(path, "authorization") || strings.Contains(path, "transactions/") || strings.Contains(path, "operations/") {
			method = "get"
		}
		if _, ok := spec.Paths[path][method]; !ok {
			t.Errorf("missing OpenAPI operation %s %s", method, path)
		}
		actual := strings.NewReplacer("{reference}", "test-reference", "{operation}", "test-operation").Replace(path)
		req := httptest.NewRequest(strings.ToUpper(method), actual, nil)
		_, pattern := mux.Handler(req)
		if pattern != strings.ToUpper(method)+" "+path {
			t.Errorf("route mismatch %s %s: %s", method, path, pattern)
		}
	}
}
