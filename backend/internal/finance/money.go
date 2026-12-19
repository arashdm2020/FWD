package finance

import (
	"fmt"
	"math"
	"math/big"
	"strconv"
	"strings"
)

const units = 1_000_000

func parseAmount(value string) (int64, error) {
	whole, frac, hasPoint := strings.Cut(value, ".")
	if len(whole) == 0 || len(whole) > 13 || len(frac) > 6 || (hasPoint && frac == "") {
		return 0, ErrInvalid
	}
	for _, digit := range whole + frac {
		if digit < '0' || digit > '9' {
			return 0, ErrInvalid
		}
	}
	padded := whole + frac + strings.Repeat("0", 6-len(frac))
	amount, err := strconv.ParseInt(padded, 10, 64)
	if err != nil || amount <= 0 {
		return 0, ErrInvalid
	}
	return amount, nil
}

func decimal(value int64) string {
	whole, fraction := value/units, value%units
	if value < 0 {
		return fmt.Sprintf("-%d.%06d", -whole, -fraction)
	}
	return fmt.Sprintf("%d.%06d", whole, fraction)
}

func charge(amount int64, basisPoints int) (int64, int64, error) {
	if amount <= 0 || basisPoints < 0 || basisPoints > 10000 {
		return 0, 0, ErrInvalid
	}
	n := new(big.Int).Mul(big.NewInt(amount), big.NewInt(int64(basisPoints)))
	fee, remainder := new(big.Int), new(big.Int)
	fee.QuoRem(n, big.NewInt(10000), remainder)
	if remainder.Int64() > 5000 || (remainder.Int64() == 5000 && fee.Bit(0) == 1) {
		fee.Add(fee, big.NewInt(1))
	}
	if !fee.IsInt64() || amount > math.MaxInt64-fee.Int64() {
		return 0, 0, ErrInvalid
	}
	return fee.Int64(), amount + fee.Int64(), nil
}
