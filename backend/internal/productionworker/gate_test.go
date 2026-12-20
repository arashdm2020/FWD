package productionworker

import (
	"context"
	"testing"
)

func TestAuthorizationFailsClosed(t *testing.T) {
	t.Setenv("FWD_PRODUCTION_RELEASE_ENABLED", "false")
	if _, _, err := Authorize(context.Background()); err == nil {
		t.Fatal("disabled worker authorized")
	}
	t.Setenv("FWD_PRODUCTION_RELEASE_ENABLED", "true")
	t.Setenv("FWD_RELEASE_AUTHORIZATION_FILE", "")
	if _, _, err := Authorize(context.Background()); err == nil {
		t.Fatal("unsigned worker authorized")
	}
}
