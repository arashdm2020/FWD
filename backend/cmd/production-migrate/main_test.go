package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestMigrationSecretFile(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "dsn")
	if err := os.WriteFile(path, []byte("test-only"), 0600); err != nil {
		t.Fatal(err)
	}
	if value, ok := readDSN(path); !ok || value != "test-only" {
		t.Fatal("valid file rejected")
	}
	link := filepath.Join(dir, "link")
	if err := os.Symlink(path, link); err != nil {
		t.Fatal(err)
	}
	if _, ok := readDSN(link); ok {
		t.Fatal("symlink accepted")
	}
	if err := os.Chmod(path, 0644); err != nil {
		t.Fatal(err)
	}
	if _, ok := readDSN(path); ok {
		t.Fatal("public file accepted")
	}
	if err := os.Chmod(path, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(strings.Repeat("x", 4097)), 0600); err != nil {
		t.Fatal(err)
	}
	if _, ok := readDSN(path); ok {
		t.Fatal("oversized file accepted")
	}
}
