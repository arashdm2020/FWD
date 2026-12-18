ALTER TABLE sandbox_payouts DROP CONSTRAINT sandbox_payouts_status_check;
ALTER TABLE sandbox_payouts ADD CHECK (status IN
 ('preview','pending_liquidity','reserved','submitting','submitted','unknown','confirmed','failed_final','cancelled','expired'));
ALTER TABLE sandbox_payout_audit ALTER COLUMN actor_id DROP NOT NULL;
ALTER TABLE sandbox_payout_audit ADD CHECK ((action='expire') = (actor_id IS NULL));
CREATE INDEX sandbox_payout_expiry ON sandbox_payouts (environment,brand_id,expires_at,id)
 WHERE status IN ('preview','pending_liquidity','reserved') AND dispatch_intent IS NULL AND executor IS NULL;
