-- Production-only transfer journal authorization.
-- Candidate security contract; not activated in production.

BEGIN;

CREATE FUNCTION public.authorize_transfer_journal()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
    debit_count bigint;
    recipient_count bigint;
    fee_count bigint;
    invalid_count bigint;
    currency_count bigint;
    wallet_count bigint;
BEGIN
    IF NEW.environment <> 'production'
       OR NEW.kind <> 'transfer'
       OR NOT NEW.posted
    THEN
        RETURN NEW;
    END IF;

    SELECT
        count(*) FILTER (
            WHERE e.side='debit'
              AND a.purpose='wallet'
              AND a.owner_id IS NOT NULL
              AND a.service_id IS NULL
        ),
        count(*) FILTER (
            WHERE e.side='credit'
              AND a.purpose='wallet'
              AND a.owner_id IS NOT NULL
              AND a.service_id IS NULL
        ),
        count(*) FILTER (
            WHERE e.side='credit'
              AND a.purpose='fee'
              AND a.owner_id IS NULL
              AND a.service_id IS NULL
        ),
        count(*) FILTER (
            WHERE NOT (
                a.service_id IS NULL AND (
                    (a.purpose='wallet'
                     AND a.owner_id IS NOT NULL)
                    OR
                    (a.purpose='fee'
                     AND a.owner_id IS NULL
                     AND e.side='credit')
                )
            )
        ),
        count(DISTINCT e.currency),
        count(DISTINCT a.owner_id)
            FILTER (WHERE a.purpose='wallet')
    INTO
        debit_count,
        recipient_count,
        fee_count,
        invalid_count,
        currency_count,
        wallet_count
    FROM public.ledger_entries e
    JOIN public.ledger_accounts a
      ON (e.environment,e.brand_id,e.account_id)
       = (a.environment,a.brand_id,a.id)
    WHERE (e.environment,e.brand_id,e.journal_id)
        = (NEW.environment,NEW.brand_id,NEW.id);

    IF debit_count <> 1
       OR recipient_count <> 1
       OR fee_count > 1
       OR invalid_count <> 0
       OR currency_count <> 1
       OR wallet_count <> 2
    THEN
        RAISE EXCEPTION
            'Unauthorized transfer journal structure'
            USING ERRCODE='23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER authorize_transfer_before_seal
BEFORE UPDATE OF posted ON public.journals
FOR EACH ROW
EXECUTE FUNCTION public.authorize_transfer_journal();


-- Validate the economic binding after the transfer record exists.

CREATE FUNCTION public.validate_transfer_binding()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
    valid boolean;
BEGIN
    IF NEW.environment <> 'production'
       OR NEW.kind <> 'transfer'
       OR NOT NEW.posted
    THEN
        RETURN NULL;
    END IF;

    SELECT
        p.actor_id <> p.recipient_id
        AND p.principal > 0
        AND p.net = p.principal
        AND p.fee >= 0
        AND p.total::numeric =
            p.principal::numeric + p.fee::numeric
        AND j.occurred_at < p.expires_at
        AND (
            SELECT count(*)
            FROM public.ledger_entries e
            WHERE (e.environment,e.brand_id,e.journal_id)
                = (j.environment,j.brand_id,j.id)
        ) = CASE WHEN p.fee > 0 THEN 3 ELSE 2 END
        AND NOT EXISTS (
            SELECT 1
            FROM public.ledger_entries e
            JOIN public.ledger_accounts a
              ON (e.environment,e.brand_id,e.account_id)
               = (a.environment,a.brand_id,a.id)
            WHERE (e.environment,e.brand_id,e.journal_id)
                = (j.environment,j.brand_id,j.id)
              AND NOT (
                e.currency = p.currency
                AND a.currency = p.currency
                AND a.service_id IS NULL
                AND (
                    (
                        e.side = 'debit'
                        AND a.purpose = 'wallet'
                        AND a.owner_id = p.actor_id
                        AND e.amount = p.total
                    )
                    OR
                    (
                        e.side = 'credit'
                        AND a.purpose = 'wallet'
                        AND a.owner_id = p.recipient_id
                        AND e.amount = p.net
                    )
                    OR
                    (
                        e.side = 'credit'
                        AND a.purpose = 'fee'
                        AND a.owner_id IS NULL
                        AND p.fee > 0
                        AND e.amount = p.fee
                    )
                ) IS TRUE
              )
        )
    INTO valid
    FROM public.journals j
    JOIN public.transfers t
      ON (j.environment,j.brand_id,j.id)
       = (t.environment,t.brand_id,t.journal_id)
    JOIN public.transfer_previews p
      ON (t.environment,t.brand_id,t.preview_id)
       = (p.environment,p.brand_id,p.id)
    WHERE (j.environment,j.brand_id,j.id)
        = (NEW.environment,NEW.brand_id,NEW.id)
      AND j.posted;

    IF valid IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION
            'Transfer journal does not match its preview'
            USING ERRCODE='23514';
    END IF;

    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER validate_transfer_before_commit
AFTER UPDATE OF posted ON public.journals
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW
WHEN (NEW.posted)
EXECUTE FUNCTION public.validate_transfer_binding();

COMMIT;
