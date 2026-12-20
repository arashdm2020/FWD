package finance

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestWebhookKeyFiles(t *testing.T) {
	dir := t.TempDir()
	key := filepath.Join(dir, "key")
	if err := os.WriteFile(key, bytes.Repeat([]byte{1}, 32), 0600); err != nil {
		t.Fatal(err)
	}
	b, err := readWebhookKey(key)
	if err != nil || len(b) != 32 {
		t.Fatal("valid key rejected", err)
	}
	clear(b)
	link := filepath.Join(dir, "link")
	if err = os.Symlink(key, link); err != nil {
		t.Fatal(err)
	}
	if _, err = readWebhookKey(link); err == nil {
		t.Fatal("symlink accepted")
	}
	if err = os.Chmod(key, 0644); err != nil {
		t.Fatal(err)
	}
	if _, err = readWebhookKey(key); err == nil {
		t.Fatal("public key file accepted")
	}
	if err = os.Chmod(key, 0600); err != nil {
		t.Fatal(err)
	}
	for _, value := range [][]byte{make([]byte, 32), make([]byte, 31), bytes.Repeat([]byte{1}, 129)} {
		if err = os.WriteFile(key, value, 0600); err != nil {
			t.Fatal(err)
		}
		if _, err = readWebhookKey(key); err == nil {
			t.Fatal("invalid key accepted")
		}
	}
}
