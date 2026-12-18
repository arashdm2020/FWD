CREATE TABLE sandbox_reconciliation_runs (
    environment text NOT NULL CHECK (environment='sandbox'),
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
CREATE TRIGGER sandbox_reconciliation_runs_immutable BEFORE UPDATE OR DELETE ON sandbox_reconciliation_runs
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();
