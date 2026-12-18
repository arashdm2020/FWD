package finance

import (
	"context"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

type SandboxPayout struct {
	ID                 string     `json:"id"`
	State              string     `json:"state"`
	Gross              string     `json:"gross"`
	Fee                string     `json:"fee"`
	Net                string     `json:"net"`
	Destination        string     `json:"destination"`
	Expires            time.Time  `json:"expiresAt"`
	PayoutContract     *string    `json:"payoutContract,omitempty"`
	SourceWallet       *string    `json:"sourceWallet,omitempty"`
	QuoteAt            *time.Time `json:"quoteAt,omitempty"`
	QuoteExpiresAt     *time.Time `json:"quoteExpiresAt,omitempty"`
	NetworkFeeEstimate *string    `json:"networkFeeEstimate,omitempty"`
	NetworkFeeActual   *string    `json:"networkFeeActual,omitempty"`
	NetworkFeeAsset    string     `json:"networkFeeAsset,omitempty"`
	Asset              string     `json:"asset,omitempty"`
	Network            string     `json:"network,omitempty"`
	Rate               string     `json:"rate,omitempty"`
	RateSource         string     `json:"rateSource,omitempty"`
	PolicyVersion      int        `json:"policyVersion"`
	LiquidityReason    *string    `json:"liquidityReason,omitempty"`
	TxHash             *string    `json:"txHash,omitempty"`
	Reference          *string    `json:"reference,omitempty"`
}

const payoutSelect = `SELECT id::text,status,gross,fee,destination,expires_at,reference,source_wallet,quote_at,network_fee_estimate,network_fee_actual,tx_hash,liquidity_reason,policy_version,quote_expires_at,COALESCE(payout_asset,''),COALESCE(payout_network,''),COALESCE(fee_asset,''),COALESCE(quote_rate,''),COALESCE(quote_rate_source,''),payout_contract FROM sandbox_payouts`

const payoutRead = payoutSelect + ` WHERE (environment,brand_id,id)=($1,$2,$3)`

func readPayout(row pgx.Row) (SandboxPayout, error) {
	var p SandboxPayout
	var gross, fee int64
	var estimate, actual *int64
	err := row.Scan(&p.ID, &p.State, &gross, &fee, &p.Destination, &p.Expires, &p.Reference, &p.SourceWallet, &p.QuoteAt, &estimate, &actual, &p.TxHash, &p.LiquidityReason, &p.PolicyVersion, &p.QuoteExpiresAt, &p.Asset, &p.Network, &p.NetworkFeeAsset, &p.Rate, &p.RateSource, &p.PayoutContract)
	p.Gross, p.Fee, p.Net = decimal(gross), decimal(fee), decimal(gross-fee)
	if p.SourceWallet != nil {
		p.NetworkFeeEstimate = payoutAmountPointer(estimate)
		p.NetworkFeeActual = payoutAmountPointer(actual)
	}
	return p, err
}

func payoutAmountPointer(amount *int64) *string {
	if amount == nil {
		return nil
	}
	value := decimal(*amount)
	return &value
}

func (s VoucherStore) PreviewPayout(ctx context.Context, actor, key, value, destination string) (SandboxPayout, error) {
	gross, err := parseAmount(value)
	if err != nil || !keyPattern.MatchString(key) || !strings.HasPrefix(destination, "SIM-") || !keyPattern.MatchString(destination) {
		return SandboxPayout{}, ErrInvalid
	}
	fee, _, err := charge(gross, 175)
	if err != nil {
		return SandboxPayout{}, err
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return SandboxPayout{}, err
	}
	defer tx.Rollback(ctx)
	var existingID string
	err = tx.QueryRow(ctx, `SELECT id::text FROM sandbox_payouts WHERE (environment,brand_id,buyer_id,request_key)=($1,$2,$3,$4)`,
		s.Environment, s.Brand, actor, key).Scan(&existingID)
	if err == nil {
		p, err := readPayout(tx.QueryRow(ctx, payoutRead, s.Environment, s.Brand, existingID))
		if err != nil {
			return p, err
		}
		if p.Gross != decimal(gross) || p.Destination != destination {
			return p, ErrConflict
		}
		return p, tx.Commit(ctx)
	}
	if err != pgx.ErrNoRows {
		return SandboxPayout{}, err
	}
	if _, _, err = s.tier(ctx, tx, actor, s.now()); err != nil {
		return SandboxPayout{}, err
	}
	policy, err := s.activePolicy(ctx, tx)
	if err != nil {
		return SandboxPayout{}, err
	}
	route, err := s.payoutPolicy(ctx, tx)
	if err != nil {
		return SandboxPayout{}, err
	}
	if route.Stopped {
		return SandboxPayout{}, ErrRestricted
	}
	now := s.now()
	var source, rate, rateSource, contract, asset *string
	var estimated *int64
	var quotedAt *time.Time
	if s.DirectPayout != nil {
		assetCode := s.DirectPayout.asset()
		asset = &assetCode
		quotedRate, quotedSource, err := s.DirectPayout.rates.Rate(ctx, assetCode, "USD")
		if err != nil {
			return SandboxPayout{}, err
		}
		// This fixture route settles matching six-place units at parity.
		if quotedRate != "1:1" || quotedSource == "" {
			return SandboxPayout{}, ErrPolicy
		}
		rate, rateSource = &quotedRate, &quotedSource
		if s.DirectPayout.tron != nil {
			if value := s.DirectPayout.contract(); value != "" {
				contract = &value
			}
			if _, err := parseSandboxTronAddress(strings.TrimPrefix(destination, "SIM-")); err != nil {
				return SandboxPayout{}, err
			}
		}

		source = &s.DirectPayout.wallet
		value := sandboxNetworkFeeEstimate
		estimated, quotedAt = &value, &now
	}

	var id string
	err = tx.QueryRow(ctx, `INSERT INTO sandbox_payouts(environment,brand_id,buyer_id,request_key,destination,gross,fee,status,expires_at,policy_version,route_version,source_wallet,quote_at,network_fee_estimate,quote_expires_at,payout_asset,payout_network,fee_asset,quote_rate,quote_rate_source,payout_contract)
 VALUES ($1,$2,$3,$4,$5,$6,$7,'preview',$8,$9,$10,$11,$12,$13,
 CASE WHEN $11::text IS NOT NULL THEN $8::timestamptz END, $17::text,CASE WHEN $11::text IS NOT NULL THEN 'TRON' END,
 CASE WHEN $11::text IS NOT NULL THEN 'SIM-TRX' END,$14,$15,$16) RETURNING id::text`,
		s.Environment, s.Brand, actor, key, destination, gross, fee, now.Add(5*time.Minute), policy.version, route.Version, source, quotedAt, estimated, rate, rateSource, contract, asset).Scan(&id)
	if err != nil {
		return SandboxPayout{}, err
	}
	p, err := readPayout(tx.QueryRow(ctx, payoutRead, s.Environment, s.Brand, id))
	if err != nil {
		return p, err
	}
	return p, tx.Commit(ctx)
}

func (s VoucherStore) ProgressPayout(ctx context.Context, actor, id, action string) (SandboxPayout, error) {
	if action == "expire" || strings.HasPrefix(action, "node-") {
		return SandboxPayout{}, ErrInvalid
	}
	p, err := s.progressPayout(ctx, &actor, id, action)
	if err != nil || action != "dispatch" || p.SourceWallet == nil {
		return p, err
	}
	net, err := parseAmount(p.Net)
	if err != nil {
		return p, err
	}
	hash, message, signature, err := s.DirectPayout.sign(id, p.Destination, net)
	if err != nil {
		return p, err
	}
	if p.TxHash == nil || *p.TxHash != hash {
		return p, ErrPolicy
	}
	action = "node-submitted"
	if s.DirectPayout.node.Broadcast(ctx, hash, message, signature) != nil {
		action = "node-unknown"
	}
	return s.progressPayout(ctx, &actor, id, action)
}

func (s VoucherStore) progressPayout(ctx context.Context, operator *string, id, action string) (SandboxPayout, error) {
	var actor string
	if operator != nil {
		actor = *operator
	}

	if !uuidPattern.MatchString(id) {
		return SandboxPayout{}, ErrMissing
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return SandboxPayout{}, err
	}
	defer tx.Rollback(ctx)
	now := s.now()
	p, err := readPayout(tx.QueryRow(ctx, payoutRead+" FOR UPDATE", s.Environment, s.Brand, id))
	if err == pgx.ErrNoRows {
		return p, ErrMissing
	}
	if err != nil {
		return p, err
	}
	var buyer string
	var hold, executor *string
	var gross, fee int64
	var version, routeVersion int
	var intent *string
	var estimate, actual *int64
	err = tx.QueryRow(ctx, `SELECT buyer_id::text,hold_id::text,executor::text,gross,fee,policy_version,route_version,dispatch_intent::text,network_fee_estimate,network_fee_actual FROM sandbox_payouts
 WHERE (environment,brand_id,id)=($1,$2,$3)`, s.Environment, s.Brand, id).Scan(&buyer, &hold, &executor, &gross, &fee, &version, &routeVersion, &intent, &estimate, &actual)
	if err != nil {
		return p, err
	}
	status, deadline := p.State, p.Expires
	net := gross - fee
	asset := p.Asset
	if asset == "" {
		asset = "SIM-USDT"
	}
	switch action {
	case "reserve":
		if actor != buyer {
			return p, ErrMissing
		}
		if p.State == "reserved" || p.State == "pending_liquidity" {
			return p, nil
		}
		if p.State != "preview" || !now.Before(p.Expires) {
			return p, ErrStale
		}
		policy, err := s.activePolicy(ctx, tx)
		if err != nil {
			return p, err
		}
		route, err := s.payoutPolicy(ctx, tx)
		if err != nil {
			return p, err
		}
		if route.Stopped {
			return p, ErrRestricted
		}
		if version != policy.version || routeVersion != route.Version {
			return p, ErrStale
		}
		tag, err := tx.Exec(ctx, `UPDATE sandbox_payout_inventory SET available=available-$3,held=held+$3
  WHERE (environment,brand_id,asset,network)=($1,$2,$4,'TRON') AND available >= $3`, s.Environment, s.Brand, net, asset)
		if err != nil {
			return p, err
		}
		if tag.RowsAffected() == 0 {
			reason := "payout_asset"
			p.LiquidityReason = &reason
			status, deadline = "pending_liquidity", now.Add(24*time.Hour)
		} else {
			if estimate != nil {
				ok, err := s.reserveSandboxNetworkFee(ctx, tx, *estimate)
				if err != nil {
					return p, err
				}
				if !ok {
					if err = s.finishPayoutInventory(ctx, tx, asset, net, false); err != nil {
						return p, err
					}
					reason := "network_fee"
					p.LiquidityReason = &reason
					status, deadline = "pending_liquidity", now.Add(24*time.Hour)
					break
				}
			}

			holdID, err := s.reserveInTx(ctx, tx, buyer, "USD", gross, &quota{"withdrawal", gross})
			if err != nil {
				return p, err
			}
			hold = &holdID
			status, deadline = "reserved", now.Add(15*time.Minute)
		}
	case "cancel", "expire":
		if action == "cancel" && actor != buyer {
			return p, ErrMissing
		}
		if status == "cancelled" {
			return p, nil
		}
		if status != "preview" && status != "pending_liquidity" && status != "reserved" {
			return p, ErrConsumed
		}
		if action == "expire" && (operator != nil || intent != nil || executor != nil || now.Before(deadline)) {
			return p, ErrStale
		}
		if hold != nil {
			if _, err = s.resolveHoldInTx(ctx, tx, buyer, *hold, ""); err != nil {
				return p, err
			}
			if err = s.finishPayoutInventory(ctx, tx, asset, net, false); err != nil {
				return p, err
			}
		}
		if hold != nil && estimate != nil {
			if err = s.settleSandboxNetworkFee(ctx, tx, *estimate, 0); err != nil {
				return p, err
			}
		}

		status = "cancelled"
		if action == "expire" {
			status = "expired"
		}
	case "dispatch", "submitted", "unknown", "node-submitted", "node-unknown":
		if err = s.treasuryRole(ctx, tx, actor, "executor"); err != nil {
			return p, err
		}
		if action == "dispatch" {
			if s.DispatchDisabled {
				return p, ErrRestricted
			}
			route, err := s.payoutPolicy(ctx, tx)
			if err != nil {
				return p, err
			}
			if route.Stopped {
				return p, ErrRestricted
			}
			intent = &id
			if status != "reserved" || !now.Before(deadline) {
				return p, ErrStale
			}
			if estimate != nil {
				if s.DirectPayout == nil || !s.DirectPayout.matches(p) {
					return p, ErrPolicy
				}
				var backed bool
				if asset == "SIM-TRX" {
					err = tx.QueryRow(ctx, `SELECT EXISTS(SELECT FROM sandbox_payout_inventory WHERE (environment,brand_id,asset,network)=($1,$2,'SIM-TRX','TRON') AND held::numeric >= $3::bigint::numeric + $4::bigint::numeric)`, s.Environment, s.Brand, net, *estimate).Scan(&backed)
				} else {
					err = tx.QueryRow(ctx, `SELECT count(*)=2 FROM sandbox_payout_inventory WHERE (environment,brand_id,network)=($1,$2,'TRON')
 AND ((asset=$5 AND held >= $3) OR (asset='SIM-TRX' AND held >= $4))`, s.Environment, s.Brand, net, *estimate, asset).Scan(&backed)
				}

				if err != nil {
					return p, err
				}
				if !backed {
					return p, ErrFunds
				}
				hash, _, _, err := s.DirectPayout.sign(id, p.Destination, net)
				if err != nil {
					return p, err
				}
				p.TxHash = &hash
			}

			status, executor = "submitting", &actor
		} else {
			if executor == nil || *executor != actor || status != "submitting" && !(action == "unknown" && status == "submitted") {
				return p, ErrConsumed
			}
			internal := strings.HasPrefix(action, "node-")
			if (estimate != nil) != internal {
				return p, ErrInvalid
			}
			status = strings.TrimPrefix(action, "node-")
		}
	case "evidence-confirmed", "evidence-failed":
		if err = s.treasuryRole(ctx, tx, actor, "reviewer"); err != nil {
			return p, err
		}
		if executor == nil || *executor == actor {
			return p, ErrRestricted
		}
		result := "confirmed"
		if action == "evidence-failed" {
			result = "failed_final"
		}
		if status == result {
			return p, nil
		}
		if status != "unknown" && status != "submitted" && !(estimate != nil && status == "submitting") {
			return p, ErrRestricted
		}
		status = result
		if intent == nil || hold == nil {
			return p, ErrStale
		}
		providerRef := "SIM-DISPATCH-" + *intent
		if estimate != nil {
			if s.DirectPayout == nil || !s.DirectPayout.matches(p) || p.TxHash == nil {
				return p, ErrPolicy
			}
			confirmed, fee, err := s.DirectPayout.node.Receipt(ctx, *p.TxHash)
			if err != nil {
				return p, err
			}
			if confirmed != (result == "confirmed") || fee < 0 || fee > *estimate {
				return p, ErrConflict
			}
			if err = s.settleSandboxNetworkFee(ctx, tx, *estimate, fee); err != nil {
				return p, err
			}
			actual = &fee
			p.NetworkFeeActual = payoutAmountPointer(actual)
			providerRef = *p.TxHash
		}

		_, err = tx.Exec(ctx, `INSERT INTO sandbox_payout_evidence(environment,brand_id,payout_id,observer_id,result,observed_at,provider_reference)
 VALUES ($1,$2,$3,$4,$5,$6,$7)`, s.Environment, s.Brand, id, actor, status, now, providerRef)
		if err != nil {
			return p, err
		}
		var target string
		if status == "confirmed" {
			// Capture principal through the existing hold boundary, then reclassify the fee in the same transaction.
			err = tx.QueryRow(ctx, `SELECT id::text FROM ledger_accounts WHERE (environment,brand_id,currency,purpose)=($1,$2,'USD','funding')`, s.Environment, s.Brand).Scan(&target)
			if err != nil {
				return p, err
			}
		}
		ref, err := s.resolveHoldInTx(ctx, tx, buyer, *hold, target)
		if err != nil {
			return p, err
		}
		if target != "" {
			p.Reference = &ref
			if fee > 0 {
				var feeAccount string
				err = tx.QueryRow(ctx, `SELECT id::text FROM ledger_accounts WHERE (environment,brand_id,currency,purpose)=($1,$2,'USD','fee')`, s.Environment, s.Brand).Scan(&feeAccount)
				if err != nil {
					return p, err
				}
				if _, err = s.post(ctx, tx, "capture", nil, []posting{{target, "USD", "debit", fee}, {feeAccount, "USD", "credit", fee}}); err != nil {
					return p, err
				}
			}
		}
		if err = s.finishPayoutInventory(ctx, tx, asset, net, target != ""); err != nil {
			return p, err
		}
	default:
		return p, ErrInvalid
	}
	_, err = tx.Exec(ctx, `UPDATE sandbox_payouts SET status=$4,expires_at=$5,hold_id=$6,executor=$7,reference=$8,dispatch_intent=$9,tx_hash=$10,network_fee_actual=$11,liquidity_reason=$12 WHERE (environment,brand_id,id)=($1,$2,$3)`,
		s.Environment, s.Brand, id, status, deadline, hold, executor, p.Reference, intent, p.TxHash, actual, p.LiquidityReason)
	if err != nil {
		return p, err
	}
	_, err = tx.Exec(ctx, `INSERT INTO sandbox_payout_audit(environment,brand_id,payout_id,actor_id,action,at) VALUES ($1,$2,$3,$4,$5,$6)`, s.Environment, s.Brand, id, operator, action, now)
	if err != nil {
		return p, err
	}
	p.State, p.Expires = status, deadline
	return p, tx.Commit(ctx)
}

func (s VoucherStore) finishPayoutInventory(ctx context.Context, tx pgx.Tx, asset string, net int64, delivered bool) error {
	tag, err := tx.Exec(ctx, `UPDATE sandbox_payout_inventory SET held=held-$3,
 available=available+CASE WHEN $4 THEN 0 ELSE $3 END, delivered=delivered+CASE WHEN $4 THEN $3 ELSE 0 END
 WHERE (environment,brand_id,asset,network)=($1,$2,$5,'TRON') AND held >= $3`, s.Environment, s.Brand, net, delivered, asset)
	if err == nil && tag.RowsAffected() != 1 {
		return ErrStale
	}
	return err
}
