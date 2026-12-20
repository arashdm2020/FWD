package releasegate

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func TestReleaseAuthorization(t *testing.T) {
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	now := time.Now().UTC()
	digest := strings.Repeat("a", 64)
	a := Authorization{BuildSHA256: digest, ManifestSHA256: digest, Origin: "https://fwd.foxwd.tech",
		NotBefore: now.Add(-time.Minute), ExpiresAt: now.Add(time.Minute), Evidence: map[string]string{}}
	a.Evidence["readiness"] = digest
	doc, _ := json.Marshal(a)
	sig := ed25519.Sign(priv, doc)
	if _, err = Verify(doc, sig, pub, digest, digest, now); err != nil {
		t.Fatal("valid authorization rejected")
	}
	for _, tc := range []struct {
		name            string
		doc, sig, key   []byte
		build, manifest string
		at              time.Time
	}{
		{"tampered", append(append([]byte{}, doc...), ' '), sig, pub, digest, digest, now},
		{"wrong signature", doc, make([]byte, 64), pub, digest, digest, now},
		{"wrong key", doc, sig, make([]byte, 32), digest, digest, now},
		{"wrong build", doc, sig, pub, strings.Repeat("b", 64), digest, now},
		{"wrong manifest", doc, sig, pub, digest, strings.Repeat("b", 64), now},
		{"expired", doc, sig, pub, digest, digest, a.ExpiresAt},
		{"early", doc, sig, pub, digest, digest, a.NotBefore.Add(-time.Second)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if _, e := Verify(tc.doc, tc.sig, tc.key, tc.build, tc.manifest, tc.at); e == nil {
				t.Fatal("authorization accepted")
			}
		})
	}
	delete(a.Evidence, "readiness")
	doc, _ = json.Marshal(a)
	if _, err = Verify(doc, ed25519.Sign(priv, doc), pub, digest, digest, now); err == nil {
		t.Fatal("missing evidence accepted")
	}
	a.Evidence["readiness"] = "not-a-digest"
	doc, _ = json.Marshal(a)
	if _, err = Verify(doc, ed25519.Sign(priv, doc), pub, digest, digest, now); err == nil {
		t.Fatal("invalid checklist digest accepted")
	}
	a.Evidence["readiness"] = digest
	a.Evidence["extra"] = digest
	doc, _ = json.Marshal(a)
	if _, err = Verify(doc, ed25519.Sign(priv, doc), pub, digest, digest, now); err == nil {
		t.Fatal("unexpected evidence accepted")
	}
}
