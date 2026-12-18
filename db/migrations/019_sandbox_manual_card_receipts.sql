ALTER TABLE sandbox_deposit_orders ADD COLUMN destination_card text CHECK(destination_card ~ '^[0-9]{16}$');
ALTER TABLE sandbox_deposit_orders ADD COLUMN policy_version integer CHECK(policy_version > 0);
ALTER TABLE sandbox_deposit_orders ADD CHECK ((destination_card IS NULL) = (policy_version IS NULL));

CREATE TABLE sandbox_manual_card_receipts (
 environment text NOT NULL, brand_id text NOT NULL, order_id uuid NOT NULL,
 bank_reference text NOT NULL CHECK(bank_reference ~ '^[A-Z0-9._-]{1,100}$'),
 media_type text NOT NULL CHECK(media_type IN ('image/png','image/jpeg')),
 body bytea NOT NULL CHECK(octet_length(body) BETWEEN 1 AND 524288),
 submitted_at timestamptz NOT NULL,
 PRIMARY KEY(environment,brand_id,order_id),
 FOREIGN KEY(environment,brand_id,order_id) REFERENCES sandbox_deposit_orders
);
ALTER TABLE sandbox_bank_statement ADD COLUMN bank_reference text CHECK(bank_reference ~ '^[A-Z0-9._-]{1,100}$');
ALTER TABLE sandbox_bank_statement ADD COLUMN destination_card text CHECK(destination_card ~ '^[0-9]{16}$');
ALTER TABLE sandbox_bank_statement ADD COLUMN observer_id uuid;
ALTER TABLE sandbox_bank_statement ADD COLUMN observation_reason text CHECK(length(btrim(observation_reason)) > 0);
ALTER TABLE sandbox_bank_statement ADD CHECK (
 (bank_reference IS NULL AND destination_card IS NULL AND observer_id IS NULL AND observation_reason IS NULL) OR
 (bank_reference IS NOT NULL AND destination_card IS NOT NULL AND observer_id IS NOT NULL AND observation_reason IS NOT NULL));
ALTER TABLE sandbox_bank_statement ADD FOREIGN KEY(environment,brand_id,observer_id) REFERENCES users;
CREATE UNIQUE INDEX sandbox_unique_manual_bank_reference ON sandbox_bank_statement(environment,brand_id,bank_reference)
 WHERE bank_reference IS NOT NULL;
CREATE TRIGGER sandbox_manual_card_receipts_immutable BEFORE UPDATE OR DELETE ON sandbox_manual_card_receipts
 FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
