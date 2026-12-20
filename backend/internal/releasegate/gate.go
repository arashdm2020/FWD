// Package releasegate verifies an offline release authorization for an exact build.
package releasegate

import (
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/dbrole"
)

var ErrDenied = errors.New("production release authorization rejected")

type Authorization struct {
	BuildSHA256    string            `json:"buildSha256"`
	ManifestSHA256 string            `json:"manifestSha256"`
	Origin         string            `json:"origin"`
	NotBefore      time.Time         `json:"notBefore"`
	ExpiresAt      time.Time         `json:"expiresAt"`
	Evidence       map[string]string `json:"evidence"`
}

func digestValid(s string) bool {
	b, e := hex.DecodeString(s)
	return e == nil && len(b) == sha256.Size && hex.EncodeToString(b) == s
}

// Verify authenticates the exact document bytes, build and installed manifest.
// Evidence digests identify independently retained acceptance records.
func Verify(document, signature, publicKey []byte, build, manifest string, now time.Time) (Authorization, error) {
	var a Authorization
	if len(publicKey) != ed25519.PublicKeySize || !ed25519.Verify(publicKey, document, signature) {
		return a, ErrDenied
	}
	dec := json.NewDecoder(bytes.NewReader(document))
	dec.DisallowUnknownFields()
	if dec.Decode(&a) != nil || dec.Decode(new(any)) != io.EOF {
		return Authorization{}, ErrDenied
	}
	if !digestValid(build) || !digestValid(manifest) || a.BuildSHA256 != build || a.ManifestSHA256 != manifest ||
		a.Origin != "https://fwd.foxwd.tech" || a.NotBefore.IsZero() || a.ExpiresAt.IsZero() ||
		now.Before(a.NotBefore) || !now.Before(a.ExpiresAt) {
		return Authorization{}, ErrDenied
	}
	if len(a.Evidence) != 6 {
		return Authorization{}, ErrDenied
	}
	for _, gate := range []string{"product", "engineering", "finance", "security", "operations", "market"} {
		if !digestValid(a.Evidence[gate]) {
			return Authorization{}, ErrDenied
		}
	}
	return a, nil
}

func Load(manifest string, now time.Time) (Authorization, error) {
	exe, err := os.Executable()
	if err != nil {
		return Authorization{}, ErrDenied
	}
	return LoadForExecutable(manifest, now, exe)
}

// LoadForExecutable verifies the authorization against the specified release binary.
// Workers use the API binary shipped in the same pinned image.
func LoadForExecutable(manifest string, now time.Time, exe string) (Authorization, error) {
	document, e := dbrole.ReadPrivateFile(os.Getenv("FWD_RELEASE_AUTHORIZATION_FILE"))
	if e != nil {
		return Authorization{}, ErrDenied
	}
	signature, e := dbrole.ReadSecret(os.Getenv("FWD_RELEASE_SIGNATURE_FILE"))
	if e != nil {
		return Authorization{}, ErrDenied
	}
	key, e := dbrole.ReadSecret(os.Getenv("FWD_RELEASE_PUBLIC_KEY_FILE"))
	if e != nil {
		return Authorization{}, ErrDenied
	}
	sig, e := base64.StdEncoding.DecodeString(signature)
	if e != nil {
		return Authorization{}, ErrDenied
	}
	pub, e := base64.StdEncoding.DecodeString(key)
	if e != nil {
		return Authorization{}, ErrDenied
	}
	f, e := os.Open(exe)
	if e != nil {
		return Authorization{}, ErrDenied
	}
	defer f.Close()
	h := sha256.New()
	if _, e = io.Copy(h, f); e != nil {
		return Authorization{}, ErrDenied
	}
	return Verify(document, sig, pub, hex.EncodeToString(h.Sum(nil)), manifest, now)
}
