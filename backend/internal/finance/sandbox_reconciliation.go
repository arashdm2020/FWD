package finance

import (
	"context"
	"encoding/json"
	"time"
)

type SandboxReconciliation struct {
	ID        string                  `json:"id"`
	CheckedAt time.Time               `json:"checkedAt"`
	Findings  []ReconciliationFinding `json:"findings"`
}

type ReconciliationFinding struct {
	Kind      string `json:"kind"`
	Reference string `json:"reference"`
}

func (s VoucherStore) RunDueReconciliation(ctx context.Context) error {
	_, err := s.reconcileSandbox(ctx, nil)
	return err
}

func (s VoucherStore) ReconcileSandbox(ctx context.Context, actor string) (SandboxReconciliation, error) {
	return s.reconcileSandbox(ctx, &actor)
}

func (s VoucherStore) reconcileSandbox(ctx context.Context, actor *string) (SandboxReconciliation, error) {
	var report SandboxReconciliation
	tx, err := s.begin(ctx)
	if err != nil {
		return report, err
	}
	defer tx.Rollback(ctx)
	now := s.now()
	var day *string
	if actor == nil {
		localDate := now.In(financialZone).Format(time.DateOnly)
		day = &localDate
		var exists bool
		err = tx.QueryRow(ctx, `SELECT EXISTS (SELECT FROM sandbox_reconciliation_runs
 WHERE (environment,brand_id,scheduled_day)=($1,$2,$3::text::date))`, s.Environment, s.Brand, day).Scan(&exists)
		if err != nil || exists {
			return report, err
		}
	} else if err = s.treasuryRole(ctx, tx, *actor, "reviewer"); err != nil {
		return report, err
	}

	var encoded []byte
	err = tx.QueryRow(ctx, `
WITH payout_movements AS (
 SELECT COALESCE(payout_asset,'SIM-USDT') AS asset,
        CASE WHEN status IN ('reserved','submitting','submitted','unknown') THEN gross-fee ELSE 0 END AS held,
        CASE WHEN status='confirmed' THEN gross-fee ELSE 0 END AS delivered
 FROM sandbox_payouts WHERE (environment,brand_id)=($1,$2)
 UNION ALL
 SELECT fee_asset,
        CASE WHEN status IN ('reserved','submitting','submitted','unknown') THEN network_fee_estimate ELSE 0 END,
        COALESCE(network_fee_actual,0)
 FROM sandbox_payouts WHERE (environment,brand_id)=($1,$2) AND network_fee_estimate IS NOT NULL
), payout_totals AS (
 SELECT supported.asset, COALESCE(sum(m.held),0) AS held, COALESCE(sum(m.delivered),0) AS delivered
 FROM (VALUES ('SIM-USDT'),('SIM-TRX')) supported(asset)
 LEFT JOIN payout_movements m USING(asset) GROUP BY supported.asset
), findings AS (
 SELECT 'ledger_balance_drift' AS kind, a.id::text AS reference
 FROM ledger_accounts a
 LEFT JOIN ledger_entries e ON (e.environment,e.brand_id,e.account_id)=(a.environment,a.brand_id,a.id)
 LEFT JOIN journals j ON (j.environment,j.brand_id,j.id)=(e.environment,e.brand_id,e.journal_id)
 WHERE (a.environment,a.brand_id)=($1,$2)
 GROUP BY a.id,a.balance
 HAVING a.balance<>coalesce(sum(CASE e.side WHEN 'credit' THEN e.amount ELSE -e.amount END) FILTER (WHERE j.posted),0)
 UNION ALL
 SELECT 'payout_inventory_drift', t.asset || '/TRON'
 FROM payout_totals t LEFT JOIN sandbox_payout_inventory i
   ON (i.environment,i.brand_id,i.asset,i.network)=($1,$2,t.asset,'TRON')
 WHERE i.held IS DISTINCT FROM t.held OR i.delivered IS DISTINCT FROM t.delivered
 UNION ALL
 SELECT 'expired_payout_reservation', id::text
 FROM sandbox_payouts WHERE (environment,brand_id)=($1,$2) AND status='reserved' AND expires_at <= $3
 UNION ALL
 SELECT 'unresolved_payout', id::text
 FROM sandbox_payouts WHERE (environment,brand_id)=($1,$2) AND status='unknown'
 UNION ALL
 SELECT 'unallocated_rial_receipt', b.evidence_id::text
 FROM sandbox_bank_statement b JOIN sandbox_deposit_orders d USING(environment,brand_id,evidence_id)
 LEFT JOIN sandbox_deposit_reviews r ON (r.environment,r.brand_id,r.order_id)=(d.environment,d.brand_id,d.id)
 WHERE (b.environment,b.brand_id)=($1,$2) AND d.expires_at <= $3 AND r.journal_id IS NULL
 UNION ALL
 SELECT 'missing_deposit_outbox', r.order_id::text
 FROM sandbox_deposit_reviews r LEFT JOIN financial_outbox o
 ON (o.environment,o.brand_id,o.journal_id,o.event_type)=(r.environment,r.brand_id,r.journal_id,'deposit.credited')
 WHERE (r.environment,r.brand_id)=($1,$2) AND r.journal_id IS NOT NULL AND o.id IS NULL
)
INSERT INTO sandbox_reconciliation_runs (environment,brand_id,scheduled_day,requested_by,checked_at,findings)
SELECT $1,$2,$4::text::date,$5,$3,
 coalesce(jsonb_agg(jsonb_build_object('kind',kind,'reference',reference) ORDER BY kind,reference),'[]')
FROM findings
RETURNING id::text,checked_at,findings`, s.Environment, s.Brand, now, day, actor).
		Scan(&report.ID, &report.CheckedAt, &encoded)
	if err != nil {
		return report, err
	}
	if err = json.Unmarshal(encoded, &report.Findings); err != nil {
		return report, err
	}
	return report, tx.Commit(ctx)
}
