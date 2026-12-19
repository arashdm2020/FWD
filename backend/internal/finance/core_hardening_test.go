package finance

import (
	"math"
	"testing"
)

func TestSignedDecimal(t *testing.T) {
	cases := []struct {
		value int64
		want  string
	}{
		{0, "0.000000"},
		{1, "0.000001"},
		{-1, "-0.000001"},
		{1500000, "1.500000"},
		{-1500000, "-1.500000"},
		{math.MaxInt64, "9223372036854.775807"},
		{math.MinInt64, "-9223372036854.775808"},
	}

	for _, tc := range cases {
		if got := decimal(tc.value); got != tc.want {
			t.Errorf("decimal(%d) = %q; want %q",
				tc.value, got, tc.want)
		}
	}
}

func TestCoreChargeBoundaries(t *testing.T) {
	for _, tc := range []struct {
		amount int64
		bps    int
	}{
		{0, 100},
		{-1, 100},
		{1000000, -1},
		{1000000, 10001},
		{math.MaxInt64, 10000},
	} {
		if _, _, err := charge(tc.amount, tc.bps); err == nil {
			t.Errorf("invalid charge accepted: %+v", tc)
		}
	}

	fee, total, err := charge(100000000, 100)
	if err != nil || fee != 1000000 || total != 101000000 {
		t.Fatal("standard fee invariant failed")
	}

	fee, total, err = charge(100000000, 10)
	if err != nil || fee != 100000 || total != 100100000 {
		t.Fatal("VIP fee invariant failed")
	}
}
