CREATE TABLE sandbox_payout_inventory (
 environment text NOT NULL CHECK (environment='sandbox'), brand_id text NOT NULL,
 asset text NOT NULL, network text NOT NULL, precision int NOT NULL CHECK (precision BETWEEN 0 AND 18),
 available bigint NOT NULL CHECK (available>=0), held bigint NOT NULL DEFAULT 0 CHECK (held>=0),
 delivered bigint NOT NULL DEFAULT 0 CHECK (delivered>=0),
 PRIMARY KEY (environment,brand_id,asset,network),
 FOREIGN KEY (environment,brand_id) REFERENCES brands
);
INSERT INTO sandbox_payout_inventory VALUES
 ('sandbox','fwd','SIM-USDT','TRON',6,100000000,0,0),
 ('sandbox','fwd','SIM-USDT','BSC',18,0,0,0),
 ('sandbox','fwd','SIM-USDT','ETH',6,0,0,0),
 ('sandbox','fwd','SIM-TRX','TRON',6,0,0,0),
 ('sandbox','fwd','SIM-BNB','BSC',18,0,0,0),
 ('sandbox','fwd','SIM-ETH','ETH',18,0,0,0);

CREATE TABLE sandbox_payouts (
 environment text NOT NULL, brand_id text NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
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
CREATE TABLE sandbox_payout_evidence (
 environment text NOT NULL, brand_id text NOT NULL, payout_id uuid NOT NULL,
 observer_id uuid NOT NULL, result text NOT NULL CHECK (result IN ('confirmed','failed_final')),
 observed_at timestamptz NOT NULL,
 PRIMARY KEY (environment,brand_id,payout_id),
 FOREIGN KEY (environment,brand_id,payout_id) REFERENCES sandbox_payouts,
 FOREIGN KEY (environment,brand_id,observer_id) REFERENCES users
);
CREATE TRIGGER sandbox_payout_evidence_immutable BEFORE UPDATE OR DELETE ON sandbox_payout_evidence
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
CREATE TABLE sandbox_payout_audit (
 environment text NOT NULL, brand_id text NOT NULL, payout_id uuid NOT NULL,
 id uuid NOT NULL DEFAULT gen_random_uuid(), actor_id uuid NOT NULL, action text NOT NULL, at timestamptz NOT NULL,
 PRIMARY KEY (environment,brand_id,payout_id,id),
 FOREIGN KEY (environment,brand_id,payout_id) REFERENCES sandbox_payouts,
 FOREIGN KEY (environment,brand_id,actor_id) REFERENCES users
);
CREATE TRIGGER sandbox_payout_audit_immutable BEFORE UPDATE OR DELETE ON sandbox_payout_audit
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
ALTER TABLE sandbox_treasury_roles DROP CONSTRAINT sandbox_treasury_roles_role_check;
ALTER TABLE sandbox_treasury_roles ADD CHECK (role IN ('reviewer','evidence','executor'));
INSERT INTO sandbox_treasury_roles VALUES ('sandbox','fwd','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f6','executor');
