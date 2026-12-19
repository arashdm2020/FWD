package migrations

import (
	"context"
	"errors"
	"testing"
)

func TestProductionMigrationFailClosed(t *testing.T) {
	ctx := context.Background()

	err := ApplyForEnvironment(ctx, nil, "production")
	if !errors.Is(err, ErrProductionSchemaPending) {
		t.Fatalf("unexpected production migration result: %v", err)
	}

	if ReadyForEnvironment(ctx, nil, "production") {
		t.Fatal("unapproved production schema reported ready")
	}
}

func TestUnknownMigrationEnvironment(t *testing.T) {
	ctx := context.Background()

	for _, environment := range []string{
		"",
		"prod",
		"development",
		"staging",
		"Production",
	} {
		err := ApplyForEnvironment(ctx, nil, environment)

		if !errors.Is(err, ErrInvalidEnvironment) {
			t.Fatalf("environment %q: unexpected result: %v",
				environment, err)
		}

		if ReadyForEnvironment(ctx, nil, environment) {
			t.Fatalf("environment %q reported ready", environment)
		}
	}
}
