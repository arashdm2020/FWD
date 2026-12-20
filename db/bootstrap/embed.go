// Package bootstrap contains production bootstrap SQL.
package bootstrap

import "embed"

//go:embed production-*.sql
var Scripts embed.FS
