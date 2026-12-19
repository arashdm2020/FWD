-- Derived from 010_sandbox_payouts.sql.
-- Production treasury schema candidate.
-- Fixture seeds excluded.
-- Financial runtime activation prohibited.

CREATE TABLE treasury_payout_inventory (
 environment text NOT NULL CHECK (environment='production'), brand_id text NOT NULL,
 asset text NOT NULL, network text NOT NULL, precision int NOT NULL CHECK (precision BETWEEN 0 AND 18),
 available numeric(78,0) NOT NULL CHECK (available>=0), held numeric(78,0) NOT NULL DEFAULT 0 CHECK (held>=0),
 delivered numeric(78,0) NOT NULL DEFAULT 0 CHECK (delivered>=0),
 PRIMARY KEY (environment,brand_id,asset,network),
 FOREIGN KEY (environment,brand_id) REFERENCES brands
);


CREATE TABLE treasury_payouts (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
 buyer_id uuid NOT NULL, request_key text NOT NULL, destination text NOT NULL,
 gross bigint NOT NULL CHECK (gross>0), fee bigint NOT NULL CHECK (fee>=0 AND fee<gross),
 status text NOT NULL CHECK (status IN ('preview','pending_liquidity','reserved','submitting','submitted','unknown','confirmed','failed_final','cancelled')),
 expires_at timestamptz NOT NULL, hold_id uuid, executor uuid, reference text,
 policy_version int NOT NULL,
 PRIMARY KEY (environment,brand_id,id),
 UNIQUE (environment,brand_id,buyer_id,request_key),
 FOREIGN KEY (environment,brand_id,buyer_id) REFERENCES wallets,
 FOREIGN KEY (environment,brand_id,hold_id) REFERENCES financial_holds,
 FOREIGN KEY (environment,brand_id,executor) REFERENCES users
);
CREATE TABLE treasury_payout_evidence (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, payout_id uuid NOT NULL,
 observer_id uuid NOT NULL, result text NOT NULL CHECK (result IN ('confirmed','failed_final')),
 observed_at timestamptz NOT NULL,
 PRIMARY KEY (environment,brand_id,payout_id),
 FOREIGN KEY (environment,brand_id,payout_id) REFERENCES treasury_payouts,
 FOREIGN KEY (environment,brand_id,observer_id) REFERENCES users
);
CREATE TRIGGER treasury_payout_evidence_immutable BEFORE UPDATE OR DELETE ON treasury_payout_evidence
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE TABLE treasury_payout_audit (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, payout_id uuid NOT NULL,
 id uuid NOT NULL DEFAULT gen_random_uuid(), actor_id uuid NOT NULL, action text NOT NULL, at timestamptz NOT NULL,
 PRIMARY KEY (environment,brand_id,payout_id,id),
 FOREIGN KEY (environment,brand_id,payout_id) REFERENCES treasury_payouts,
 FOREIGN KEY (environment,brand_id,actor_id) REFERENCES users
);
CREATE TRIGGER treasury_payout_audit_immutable BEFORE UPDATE OR DELETE ON treasury_payout_audit
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
ALTER TABLE treasury_treasury_roles DROP CONSTRAINT treasury_treasury_roles_role_check;
ALTER TABLE treasury_treasury_roles ADD CHECK (role IN ('reviewer','evidence','executor'));
