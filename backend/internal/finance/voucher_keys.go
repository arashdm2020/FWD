package finance

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
)

type VoucherKeys struct {
	lookup   [32]byte
	wrapping [32]byte
}

func NewVoucherKeys() *VoucherKeys {
	keys := new(VoucherKeys)
	rand.Read(keys.lookup[:])
	rand.Read(keys.wrapping[:])
	return keys
}

func LoadSandboxVoucherKeys(path string) (*VoucherKeys, error) {
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return nil, err
	}
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		keys := NewVoucherKeys()
		file, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
		if err != nil {
			return nil, err
		}
		_, writeErr := file.Write(append(keys.lookup[:], keys.wrapping[:]...))
		if writeErr == nil {
			writeErr = file.Sync()
		}
		closeErr := file.Close()
		if writeErr != nil || closeErr != nil {
			os.Remove(path)
			return nil, errors.Join(writeErr, closeErr)
		}
		return keys, nil
	}
	if err != nil {
		return nil, err
	}
	if len(data) != 64 {
		return nil, errors.New("invalid Sandbox voucher key file")
	}
	keys := new(VoucherKeys)
	copy(keys.lookup[:], data[:32])
	copy(keys.wrapping[:], data[32:])
	return keys, nil
}

func voucherCode(kind string) string {
	var entropy [12]byte
	rand.Read(entropy[:])
	value := referenceEncoding.EncodeToString(entropy[:])[:19]
	if kind == "vip" {
		return "FWD-" + value[:8] + "-VIP-" + value[8:15] + "-" + value[15:]
	}
	return "FWD-" + value[:15] + "-" + value[15:]
}

func (k *VoucherKeys) digest(scope, code string) []byte {
	return k.hmac("voucher:v1", scope, strings.ToUpper(strings.TrimSpace(code)))
}

func (k *VoucherKeys) hmac(purpose, scope, value string) []byte {
	mac := hmac.New(sha256.New, k.lookup[:])
	io.WriteString(mac, purpose+"\x00"+scope+"\x00"+value)
	return mac.Sum(nil)
}

func gcm(key []byte) (cipher.AEAD, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCMWithRandomNonce(block)
}

func (k *VoucherKeys) encrypt(code string, aad []byte) ([]byte, error) {
	var key [32]byte
	rand.Read(key[:])
	wrap, err := gcm(k.wrapping[:])
	if err != nil {
		return nil, err
	}
	data, err := gcm(key[:])
	if err != nil {
		return nil, err
	}
	wrapped := wrap.Seal(nil, nil, key[:], aad)
	return data.Seal(wrapped, nil, []byte(code), aad), nil
}

func (k *VoucherKeys) decrypt(envelope, aad []byte) (string, error) {
	wrap, err := gcm(k.wrapping[:])
	if err != nil {
		return "", err
	}
	size := 32 + wrap.Overhead()
	if len(envelope) <= size {
		return "", errors.New("invalid voucher envelope")
	}
	key, err := wrap.Open(nil, nil, envelope[:size], aad)
	if err != nil {
		return "", err
	}
	data, err := gcm(key)
	if err != nil {
		return "", err
	}
	clear, err := data.Open(nil, nil, envelope[size:], aad)
	return string(clear), err
}
