BEGIN;

SELECT pg_advisory_xact_lock(743996528);

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.brands
        WHERE environment = 'production'
          AND id = 'fwd'
    ) THEN
        RAISE EXCEPTION 'production brand unavailable';
    END IF;
END;
$$;

INSERT INTO public.ledger_accounts (
    environment,
    brand_id,
    owner_id,
    purpose,
    currency,
    service_id
)
VALUES
    ('production','fwd',NULL,'voucher','USD',NULL),
    ('production','fwd',NULL,'voucher','EUR',NULL)
ON CONFLICT DO NOTHING;

DO $$
BEGIN
    IF (
        SELECT count(*)
        FROM public.ledger_accounts
        WHERE environment = 'production'
          AND brand_id = 'fwd'
          AND purpose = 'voucher'
          AND owner_id IS NULL
          AND service_id IS NULL
          AND currency IN ('USD','EUR')
    ) <> 2 THEN
        RAISE EXCEPTION 'invalid voucher control accounts';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.ledger_accounts a
        WHERE a.environment = 'production'
          AND a.brand_id = 'fwd'
          AND a.purpose = 'voucher'
          AND (
              a.owner_id IS NOT NULL
              OR a.service_id IS NOT NULL
              OR a.currency NOT IN ('USD','EUR')
              OR a.reserved <> 0
              OR a.balance::numeric <> (
                  SELECT COALESCE(sum(v.amount),0)
                  FROM public.vouchers v
                  WHERE v.environment = a.environment
                    AND v.brand_id = a.brand_id
                    AND v.currency = a.currency
                    AND v.state IN (
                        'active','expired','unclaimed'
                    )
              )
          )
    ) THEN
        RAISE EXCEPTION 'voucher liability mismatch';
    END IF;
END;
$$;

COMMIT;
