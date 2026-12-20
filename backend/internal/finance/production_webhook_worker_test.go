package finance

import (
	"net/netip"
	"testing"
)

func TestWebhookPublicAddresses(t *testing.T) {
	for _, ip := range []string{"127.0.0.1", "10.0.0.1", "169.254.169.254", "100.64.0.1", "::1", "fc00::1", "::ffff:127.0.0.1", "2001:db8::1", "64:ff9b::a00:1"} {
		if publicWebhookIP(netip.MustParseAddr(ip)) {
			t.Errorf("accepted non-public address %s", ip)
		}
	}
	if !publicWebhookIP(netip.MustParseAddr("8.8.8.8")) {
		t.Fatal("public address rejected")
	}
}
