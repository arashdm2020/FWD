// Package productionworker binds background financial work to the signed release.
package productionworker

import (
	"context"
	"errors"
	"os"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/releasegate"
	"github.com/arashdm2020/FWD/db/migrations"
)

func Authorize(parent context.Context) (context.Context, context.CancelFunc, error) {
	if os.Getenv("FWD_PRODUCTION_RELEASE_ENABLED") != "true" {
		return nil, nil, releasegate.ErrDenied
	}
	manifest, err := migrations.ProductionManifestDigest()
	if err != nil {
		return nil, nil, err
	}
	approval, err := releasegate.LoadForExecutable(manifest, time.Now().UTC(), "/usr/local/bin/fwd-production-api")
	if err != nil {
		return nil, nil, err
	}
	if !time.Now().UTC().Before(approval.ExpiresAt) {
		return nil, nil, errors.New("release authorization expired")
	}
	ctx, cancel := context.WithDeadline(parent, approval.ExpiresAt)
	return ctx, cancel, nil
}
