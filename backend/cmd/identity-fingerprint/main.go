// Offline evidence-authority utility. Run only on a trusted operator host.
package main

import (
	"flag"
	"fmt"
	"os"

	"github.com/arashdm2020/FWD/backend/internal/dbrole"
	"github.com/arashdm2020/FWD/backend/internal/identityfingerprint"
)

func run() error {
	keyPath := flag.String("key-file", "", "private 32-byte evidence authority key file")
	subjectPath := flag.String("subject-file", "", "private canonical verified person identifier file")
	outputPath := flag.String("output-file", "", "new private fingerprint file")
	flag.Parse()
	if flag.NArg() != 0 || *keyPath == "" || *subjectPath == "" || *outputPath == "" {
		return identityfingerprint.ErrInvalid
	}
	key, err := dbrole.ReadPrivateFile(*keyPath)
	if err != nil {
		return err
	}
	defer clear(key)
	subject, err := dbrole.ReadPrivateFile(*subjectPath)
	if err != nil {
		return err
	}
	defer clear(subject)
	digest, err := identityfingerprint.Derive(key, subject)
	if err != nil {
		return err
	}
	f, err := os.OpenFile(*outputPath, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	if _, err = f.WriteString(digest); err != nil {
		f.Close()
		os.Remove(*outputPath)
		return err
	}
	if err = f.Sync(); err != nil {
		f.Close()
		os.Remove(*outputPath)
		return err
	}
	if err = f.Close(); err != nil {
		os.Remove(*outputPath)
		return err
	}
	return nil
}
func main() {
	if run() != nil {
		fmt.Fprintln(os.Stderr, "fingerprint generation failed")
		os.Exit(1)
	}
}
