package finance

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"
)

// Destinations are provisioned by operators. Merchant-supplied URLs never
// become network targets. Keys are mounted separately from the configuration.
type WebhookDestination struct {
	ServiceID   string `json:"serviceId"`
	Destination string `json:"destination"`
	KeyVersion  int    `json:"keyVersion"`
	URL         string `json:"url"`
	KeyFile     string `json:"keyFile"`
}
type webhookTarget struct {
	url string
	key []byte
}
type ProductionWebhookWorker struct {
	targets map[string]webhookTarget
	client  *http.Client
}

// readWebhookKey rejects symlinks, broad permissions and oversized files.
func readWebhookKey(path string) ([]byte, error) {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 {
		return nil, ErrPolicy
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, ErrPolicy
	}
	defer f.Close()
	opened, err := f.Stat()
	if err != nil || !os.SameFile(info, opened) || !opened.Mode().IsRegular() || opened.Mode().Perm()&0077 != 0 {
		return nil, ErrPolicy
	}
	key, err := io.ReadAll(io.LimitReader(f, 129))
	if err != nil || len(key) < 32 || len(key) > 128 {
		clear(key)
		return nil, ErrPolicy
	}
	var nonzero byte
	for _, b := range key {
		nonzero |= b
	}
	if nonzero == 0 {
		clear(key)
		return nil, ErrPolicy
	}
	return key, nil
}

func LoadProductionWebhookWorker(path string) (*ProductionWebhookWorker, error) {
	raw, err := os.ReadFile(path)
	if err != nil || len(raw) > 1<<20 {
		return nil, ErrPolicy
	}
	var config []WebhookDestination
	if json.Unmarshal(raw, &config) != nil || len(config) == 0 {
		return nil, ErrPolicy
	}
	worker := &ProductionWebhookWorker{targets: make(map[string]webhookTarget)}
	for _, d := range config {
		u, err := url.Parse(d.URL)
		if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.Fragment != "" || (u.Port() != "" && u.Port() != "443") ||
			!uuidPattern.MatchString(d.ServiceID) || !strings.HasPrefix(d.Destination, "endpoint:") || len(d.Destination) > 89 || d.KeyVersion < 1 {
			return nil, ErrPolicy
		}
		key, err := readWebhookKey(d.KeyFile)
		if err != nil {
			return nil, ErrPolicy
		}
		id := webhookTargetID(d.ServiceID, d.Destination, d.KeyVersion)
		if _, ok := worker.targets[id]; ok {
			return nil, ErrPolicy
		}
		worker.targets[id] = webhookTarget{url: d.URL, key: key}
	}
	transport := &http.Transport{Proxy: nil, DialContext: publicWebhookDial, ForceAttemptHTTP2: true,
		MaxIdleConns: 16, IdleConnTimeout: 30 * time.Second, TLSHandshakeTimeout: 5 * time.Second, ResponseHeaderTimeout: 8 * time.Second}
	worker.client = &http.Client{Transport: transport, Timeout: 12 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	return worker, nil
}

var blockedWebhookRanges = []netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"), netip.MustParsePrefix("100.64.0.0/10"), netip.MustParsePrefix("192.0.0.0/24"),
	netip.MustParsePrefix("192.0.2.0/24"), netip.MustParsePrefix("198.18.0.0/15"), netip.MustParsePrefix("198.51.100.0/24"),
	netip.MustParsePrefix("203.0.113.0/24"), netip.MustParsePrefix("240.0.0.0/4"), netip.MustParsePrefix("2001:db8::/32"),
	netip.MustParsePrefix("64:ff9b::/96"), netip.MustParsePrefix("2002::/16"), netip.MustParsePrefix("2001::/32"),
}

func publicWebhookIP(ip netip.Addr) bool {
	ip = ip.Unmap()
	if !ip.IsGlobalUnicast() || ip.IsPrivate() || ip.IsLoopback() || ip.IsLinkLocalUnicast() {
		return false
	}
	for _, p := range blockedWebhookRanges {
		if p.Contains(ip) {
			return false
		}
	}
	return true
}
func publicWebhookDial(ctx context.Context, network, address string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(address)
	if err != nil || port != "443" {
		return nil, ErrPolicy
	}
	ips, err := net.DefaultResolver.LookupNetIP(ctx, "ip", host)
	if err != nil || len(ips) == 0 {
		return nil, ErrPolicy
	}
	for _, ip := range ips {
		if !publicWebhookIP(ip) {
			return nil, ErrPolicy
		}
	}
	dialer := net.Dialer{Timeout: 5 * time.Second}
	for _, ip := range ips {
		if conn, err := dialer.DialContext(ctx, network, net.JoinHostPort(ip.String(), port)); err == nil {
			return conn, nil
		}
	}
	return nil, ErrPolicy
}
func webhookTargetID(service, destination string, version int) string {
	return service + "|" + destination + "|" + strconv.Itoa(version)
}

// RunOnce leases at most one event. Failed deliveries are retried by the
// database with the same event ID. A lost acknowledgement can cause replay.
func (w *ProductionWebhookWorker) RunOnce(ctx context.Context, db queryer) (bool, error) {
	if w == nil || w.client == nil {
		return false, ErrPolicy
	}
	lease, err := LeaseProductionWebhook(ctx, db)
	if err != nil || lease == nil {
		return false, err
	}
	if lease.Dead {
		return true, nil
	}
	var event struct {
		ID        string `json:"id"`
		ServiceID string `json:"serviceId"`
	}
	if json.Unmarshal(lease.Event, &event) != nil || !uuidPattern.MatchString(event.ID) || !uuidPattern.MatchString(event.ServiceID) {
		return true, errors.New("invalid webhook event")
	}
	target, ok := w.targets[webhookTargetID(event.ServiceID, lease.Destination, lease.KeyVersion)]
	delivered := false
	if ok {
		issued := WebhookTimestamp(time.Now())
		signature, err := WebhookSigner(target.key, issued, event.ID, lease.Event)
		if err == nil {
			req, err := http.NewRequestWithContext(ctx, http.MethodPost, target.url, strings.NewReader(string(lease.Event)))
			if err == nil {
				req.Header.Set("Content-Type", "application/json")
				req.Header.Set("X-FWD-Event-ID", event.ID)
				req.Header.Set("X-FWD-Timestamp", strconv.FormatInt(issued, 10))
				req.Header.Set("X-FWD-Signature", fmt.Sprintf("v1=%s", signature))
				req.Header.Set("X-FWD-Key-Version", strconv.Itoa(lease.KeyVersion))
				response, err := w.client.Do(req)
				if err == nil {
					delivered = response.StatusCode >= 200 && response.StatusCode < 300
					_, _ = io.Copy(io.Discard, io.LimitReader(response.Body, 4096))
					response.Body.Close()
				}
			}
		}
	}
	finished, err := FinishProductionWebhook(ctx, db, lease.Lease, delivered)
	if err != nil {
		return true, err
	}
	if !finished {
		return true, errors.New("webhook lease expired")
	}
	return true, nil
}
