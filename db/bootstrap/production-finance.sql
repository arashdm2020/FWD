-- Production financial policy bootstrap.
-- No synthetic funding or opening balances.
-- Execute only through an authorized migration principal.

BEGIN;

SELECT pg_advisory_xact_lock(743996528);

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.brands
        WHERE environment='production' AND id='fwd'
    ) THEN
        RAISE EXCEPTION 'Production brand is missing';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.brands
        WHERE environment <> 'production'
    ) THEN
        RAISE EXCEPTION 'Mixed environment database';
    END IF;
END;
$$;

INSERT INTO public.financial_policies (
    environment,
    brand_id,
    version,
    standard_bps,
    vip_bps,
    issuance_unverified,
    withdrawal_unverified,
    withdrawal_verified
)
VALUES (
    'production',
    'fwd',
    1,
    100,
    10,
    500000000,
    200000000,
    15000000000
)
ON CONFLICT DO NOTHING;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.financial_policies
        WHERE environment='production'
          AND brand_id='fwd'
          AND version=1
          AND standard_bps=100
          AND vip_bps=10
          AND issuance_unverified=500000000
          AND withdrawal_unverified=200000000
          AND withdrawal_verified=15000000000
    ) THEN
        RAISE EXCEPTION 'Financial policy conflict';
    END IF;
END;
$$;

INSERT INTO public.active_financial_policies (
    environment, brand_id, version
)
VALUES ('production','fwd',1)
ON CONFLICT DO NOTHING;

INSERT INTO public.ledger_accounts (
    environment,
    brand_id,
    currency,
    purpose
)
VALUES
    ('production','fwd','USD','fee'),
    ('production','fwd','EUR','fee')
ON CONFLICT (
    environment,
    brand_id,
    owner_id,
    purpose,
    currency,
    service_id
) DO NOTHING;

COMMIT;
