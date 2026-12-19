-- Derived from 013_sandbox_reconciliation.sql.
-- Production treasury schema candidate.
-- Fixture seeds excluded.
-- Financial runtime activation prohibited.

CREATE TABLE treasury_reconciliation_runs (
    environment text NOT NULL CHECK (environment='production'),
    brand_id text NOT NULL,
    id uuid NOT NULL DEFAULT gen_random_uuid(),
    scheduled_day date,
    requested_by uuid,
    checked_at timestamptz NOT NULL,
    findings jsonb NOT NULL CHECK (jsonb_typeof(findings)='array'),
    PRIMARY KEY (environment,brand_id,id),
    UNIQUE (environment,brand_id,scheduled_day),
    FOREIGN KEY (environment,brand_id) REFERENCES brands,
    FOREIGN KEY (environment,brand_id,requested_by) REFERENCES users,
    CHECK ((scheduled_day IS NULL) <> (requested_by IS NULL))
);
CREATE TRIGGER treasury_reconciliation_runs_immutable BEFORE UPDATE OR DELETE ON treasury_reconciliation_runs
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
