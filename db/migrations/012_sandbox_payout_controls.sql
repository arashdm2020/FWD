CREATE TABLE sandbox_payout_policy (
 environment text NOT NULL CHECK(environment='sandbox'), brand_id text NOT NULL,
 version int NOT NULL CHECK(version>0), stopped boolean NOT NULL, actor_id uuid,
 reason text NOT NULL CHECK(length(btrim(reason))>0), effective_at timestamptz NOT NULL,
 PRIMARY KEY(environment,brand_id,version),
 FOREIGN KEY(environment,brand_id) REFERENCES brands,
 FOREIGN KEY(environment,brand_id,actor_id) REFERENCES users
);
INSERT INTO sandbox_payout_policy VALUES ('sandbox','fwd',1,false,NULL,'Initial sandbox route',clock_timestamp());
CREATE TRIGGER sandbox_payout_policy_immutable BEFORE UPDATE OR DELETE ON sandbox_payout_policy
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
ALTER TABLE sandbox_payouts ADD COLUMN route_version int NOT NULL DEFAULT 1;
ALTER TABLE sandbox_payouts ADD COLUMN dispatch_intent uuid;
UPDATE sandbox_payouts SET dispatch_intent=id WHERE executor IS NOT NULL;
ALTER TABLE sandbox_payouts ADD CONSTRAINT sandbox_payout_dispatch_unique UNIQUE(environment,brand_id,dispatch_intent);
ALTER TABLE sandbox_payout_evidence ADD COLUMN provider_reference text;
ALTER TABLE sandbox_payout_evidence ADD CONSTRAINT sandbox_payout_evidence_external_unique UNIQUE(environment,brand_id,provider_reference);
