// Package security contains the reviewed production SQL contracts.
package security

import "embed"

//go:embed *.sql
var Contracts embed.FS
