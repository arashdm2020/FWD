-- Production transfer policy enforcement.
-- Candidate contract; not activated in production.

BEGIN;

CREATE FUNCTION public.enforce_transfer_policy()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
    p public.transfer_previews%ROWTYPE;
    active_version integer;
    standard_rate integer;
    vip_rate integer;
    current_tier text;
    rate integer;
    raw_fee numeric;
    expected_fee numeric;
    fractional numeric;
    enabled_count bigint;
BEGIN
    IF NEW.environment <> 'production' THEN
        RETURN NEW;
    END IF;

    SELECT *
    INTO STRICT p
    FROM public.transfer_previews
    WHERE (environment,brand_id,id)
        = (NEW.environment,NEW.brand_id,NEW.preview_id);

    IF p.expires_at <= clock_timestamp()
       OR p.actor_id = p.recipient_id
       OR p.principal <= 0
       OR p.currency NOT IN ('USD','EUR')
    THEN
        RAISE EXCEPTION 'Invalid or expired transfer preview'
            USING ERRCODE='23514';
    END IF;

    SELECT fp.version,fp.standard_bps,fp.vip_bps
    INTO STRICT active_version,standard_rate,vip_rate
    FROM public.active_financial_policies ap
    JOIN public.financial_policies fp
      USING (environment,brand_id,version)
    WHERE (ap.environment,ap.brand_id)
        = (NEW.environment,NEW.brand_id)
    FOR SHARE OF ap;

    IF p.policy_version <> active_version THEN
        RAISE EXCEPTION 'Inactive transfer policy'
            USING ERRCODE='23514';
    END IF;

    PERFORM user_id
    FROM public.wallets
    WHERE (environment,brand_id)
        = (NEW.environment,NEW.brand_id)
      AND user_id IN (p.actor_id,p.recipient_id)
    ORDER BY user_id
    FOR SHARE;

    SELECT count(*)
    INTO enabled_count
    FROM public.wallets
    WHERE (environment,brand_id)
        = (NEW.environment,NEW.brand_id)
      AND user_id IN (p.actor_id,p.recipient_id)
      AND enabled AND NOT admin_risk_blocked;

    IF enabled_count <> 2 THEN
        RAISE EXCEPTION 'Transfer wallet unavailable'
            USING ERRCODE='23514';
    END IF;

    current_tier := public.fwd_tier(
        NEW.environment,
        NEW.brand_id,
        p.actor_id,
        clock_timestamp()
    );

    IF current_tier IS NULL
       OR current_tier NOT IN ('standard','vip')
       OR p.tier IS DISTINCT FROM current_tier
    THEN
        RAISE EXCEPTION 'Transfer tier mismatch'
            USING ERRCODE='23514';
    END IF;

    rate := CASE
        WHEN current_tier='vip' THEN vip_rate
        ELSE standard_rate
    END;

    IF rate IS NULL OR rate NOT BETWEEN 0 AND 10000 THEN
        RAISE EXCEPTION 'Invalid transfer fee rate'
            USING ERRCODE='23514';
    END IF;

    -- Exact integer micro-unit arithmetic.
    -- Match Go charge() half-even rounding.

    raw_fee := p.principal::numeric * rate / 10000;
    expected_fee := trunc(raw_fee);
    fractional := raw_fee - expected_fee;

    IF fractional > 0.5
       OR (
           fractional = 0.5
           AND mod(expected_fee,2) = 1
       )
    THEN
        expected_fee := expected_fee + 1;
    END IF;

    IF p.fee::numeric <> expected_fee
       OR p.net <> p.principal
       OR p.total::numeric <>
          p.principal::numeric + expected_fee
    THEN
        RAISE EXCEPTION 'Transfer fee policy violation'
            USING ERRCODE='23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.journals j
        WHERE (j.environment,j.brand_id,j.id)
            = (NEW.environment,NEW.brand_id,NEW.journal_id)
          AND j.kind='transfer'
          AND j.posted
    ) THEN
        RAISE EXCEPTION 'Invalid transfer journal binding'
            USING ERRCODE='23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER enforce_production_transfer_policy
BEFORE INSERT ON public.transfers
FOR EACH ROW
EXECUTE FUNCTION public.enforce_transfer_policy();

COMMIT;
