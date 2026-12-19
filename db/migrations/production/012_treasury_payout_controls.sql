-- Derived from 012_sandbox_payout_controls.sql.
-- Production treasury schema candidate.
-- Fixture seeds excluded.
-- Financial runtime activation prohibited.

CREATE TABLE treasury_payout_policy (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL,
 version int NOT NULL CHECK(version>0), stopped boolean NOT NULL, actor_id uuid,
 reason text NOT NULL CHECK(length(btrim(reason))>0), effective_at timestamptz NOT NULL,
 PRIMARY KEY(environment,brand_id,version),
 FOREIGN KEY(environment,brand_id) REFERENCES brands,
 FOREIGN KEY(environment,brand_id,actor_id) REFERENCES users
);

CREATE TRIGGER treasury_payout_policy_immutable BEFORE UPDATE OR DELETE ON treasury_payout_policy
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
ALTER TABLE treasury_payouts ADD COLUMN route_version int NOT NULL DEFAULT 1;
ALTER TABLE treasury_payouts ADD COLUMN dispatch_intent uuid;
UPDATE treasury_payouts SET dispatch_intent=id WHERE executor IS NOT NULL;
ALTER TABLE treasury_payouts ADD CONSTRAINT treasury_payout_dispatch_unique UNIQUE(environment,brand_id,dispatch_intent);
ALTER TABLE treasury_payout_evidence ADD COLUMN provider_reference text;
ALTER TABLE treasury_payout_evidence ADD CONSTRAINT treasury_payout_evidence_external_unique UNIQUE(environment,brand_id,provider_reference);
