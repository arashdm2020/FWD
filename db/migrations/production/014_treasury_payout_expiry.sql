-- Derived from 014_sandbox_payout_expiry.sql.
-- Production treasury schema candidate.
-- Fixture seeds excluded.
-- Financial runtime activation prohibited.

ALTER TABLE treasury_payouts DROP CONSTRAINT treasury_payouts_status_check;
ALTER TABLE treasury_payouts ADD CHECK (status IN
 ('preview','pending_liquidity','reserved','submitting','submitted','unknown','confirmed','failed_final','cancelled','expired'));
ALTER TABLE treasury_payout_audit ALTER COLUMN actor_id DROP NOT NULL;
ALTER TABLE treasury_payout_audit ADD CHECK ((action='expire') = (actor_id IS NULL));
CREATE INDEX treasury_payout_expiry ON treasury_payouts (environment,brand_id,expires_at,id)
 WHERE status IN ('preview','pending_liquidity','reserved') AND dispatch_intent IS NULL AND executor IS NULL;
