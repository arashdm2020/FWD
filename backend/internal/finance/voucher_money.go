package finance

import (
	"context"
	"errors"
	"math/big"
	"sort"
	"time"

	"github.com/jackc/pgx/v5"
)

type voucherPolicy struct {
	Version, SplitBPS int
	Promo             bool
	EURNum, EURDen    int64
	QuoteUntil        time.Time
}

func (s VoucherStore) voucherPolicy(ctx context.Context, tx pgx.Tx, currency string, now time.Time) (voucherPolicy, error) {
	var p voucherPolicy
	err := tx.QueryRow(ctx, `SELECT version,split_bps,first_promo,eur_per_usd_num,eur_per_usd_den,quote_until
        FROM voucher_policies WHERE (environment,brand_id)=($1,$2) ORDER BY version DESC LIMIT 1`, s.Environment, s.Brand).
		Scan(&p.Version, &p.SplitBPS, &p.Promo, &p.EURNum, &p.EURDen, &p.QuoteUntil)
	if errors.Is(err, pgx.ErrNoRows) || (err == nil && currency == "EUR" && !now.Before(p.QuoteUntil)) {
		return p, ErrPolicy
	}
	return p, err
}

func roundUnits(r *big.Rat) int64 {
	number, remainder := new(big.Int), new(big.Int)
	number.QuoRem(r.Num(), r.Denom(), remainder)
	comparison := remainder.Lsh(remainder, 1).Cmp(r.Denom())
	if comparison > 0 || (comparison == 0 && number.Bit(0) == 1) {
		number.Add(number, big.NewInt(1))
	}
	return number.Int64()
}

func transferFee(amount int64, tier, currency string, p voucherPolicy, first bool) (int64, int64) {
	normal, promotional := int64(1000), int64(30)
	if tier == "vip" {
		normal, promotional = 100, 3
	}
	rate := big.NewRat(normal, 100000)
	floor, threshold := big.NewRat(50000, 1), big.NewRat(100*units, 1)
	if currency == "EUR" {
		fx := big.NewRat(p.EURNum, p.EURDen)
		floor.Mul(floor, fx)
		threshold.Mul(threshold, fx)
	}
	value := big.NewRat(amount, 1)
	ordinary := new(big.Rat).Mul(value, rate)
	if ordinary.Cmp(floor) < 0 {
		ordinary = floor
	}
	baseline := roundUnits(ordinary)
	if !first || !p.Promo {
		return baseline, baseline
	}
	if value.Cmp(threshold) < 0 {
		threshold.Set(value)
	}
	excess := new(big.Rat).Sub(value, threshold)
	fee := new(big.Rat).Mul(threshold, big.NewRat(promotional, 100000))
	fee.Add(fee, excess.Mul(excess, rate))
	return roundUnits(fee), baseline
}

func usdBasis(amount int64, currency string, p voucherPolicy) (int64, error) {
	if currency == "USD" {
		return amount, nil
	}
	r := new(big.Int).Mul(big.NewInt(amount), big.NewInt(p.EURDen))
	quotient, remainder := new(big.Int), new(big.Int)
	quotient.QuoRem(r, big.NewInt(p.EURNum), remainder)
	if remainder.Sign() > 0 {
		quotient.Add(quotient, big.NewInt(1))
	}
	if !quotient.IsInt64() {
		return 0, ErrInvalid
	}
	return quotient.Int64(), nil
}

func splitAmounts(amount int64, depth, base int, weights []int) ([]int64, int64, error) {
	if len(weights) < 2 || len(weights) > 10 || depth >= 10 {
		return nil, 0, ErrInvalid
	}
	var sum int64
	for _, weight := range weights {
		if weight <= 0 || weight > 1_000_000 {
			return nil, 0, ErrInvalid
		}
		sum += int64(weight)
	}
	rate := big.NewRat(int64(base), 10000)
	for range depth {
		rate.Mul(rate, big.NewRat(5, 4))
	}
	if cap := big.NewRat(5, 100); rate.Cmp(cap) > 0 {
		rate = cap
	}
	fee := roundUnits(rate.Mul(rate, big.NewRat(amount, 1)))
	net := amount - fee
	values, remainder, order := make([]int64, len(weights)), make([]int64, len(weights)), make([]int, len(weights))
	residual := net
	for i, weight := range weights {
		q, r := new(big.Int), new(big.Int)
		q.QuoRem(new(big.Int).Mul(big.NewInt(net), big.NewInt(int64(weight))), big.NewInt(sum), r)
		values[i], remainder[i], order[i] = q.Int64(), r.Int64(), i
		residual -= values[i]
	}
	sort.SliceStable(order, func(i, j int) bool { return remainder[order[i]] > remainder[order[j]] })
	for _, i := range order[:int(residual)] {
		values[i]++
	}
	for _, value := range values {
		if value < 5*units {
			return nil, 0, ErrInvalid
		}
	}
	return values, fee, nil
}
