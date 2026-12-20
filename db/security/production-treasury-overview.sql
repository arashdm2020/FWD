-- Read-only operational projection. No provider or dispatch is activated here.
BEGIN;
GRANT SELECT ON public.sessions,public.treasury_treasury_roles,
 public.treasury_native_balances,public.treasury_payout_inventory,
 public.treasury_payouts,public.treasury_payout_policy TO fwd_treasury_executor;
CREATE FUNCTION public.read_production_treasury_overview(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; result jsonb;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN
  RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000';
 END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
  AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.treasury_treasury_roles
  WHERE (environment,brand_id,user_id)=('production','fwd',actor)
  AND role IN ('reviewer','evidence','executor')) THEN
  RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001';
 END IF;
 -- One statement gives a consistent snapshot. Never combine unlike asset units.
 SELECT jsonb_build_object(
  'asOf',statement_timestamp(),
  'externalVerification','unavailable',
  'dispatch','disabled',
  'payoutStopped',coalesce((SELECT stopped FROM public.treasury_payout_policy
    WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1),true),
  'nativeBalances',coalesce((SELECT jsonb_agg(jsonb_build_object(
    'asset',asset,'network',network,'precision',precision_digits,'purpose',purpose,
    'amount',amount::text) ORDER BY asset,network,precision_digits,purpose)
    FROM (SELECT asset,network,precision_digits,purpose,sum(balance) AS amount
      FROM public.treasury_native_balances WHERE environment='production' AND brand_id='fwd'
      GROUP BY asset,network,precision_digits,purpose) n),'[]'::jsonb),
  'inventory',coalesce((SELECT jsonb_agg(jsonb_build_object(
    'asset',asset,'network',network,'precision',precision,'available',available::text,
    'held',held::text,'delivered',delivered::text) ORDER BY asset,network)
    FROM public.treasury_payout_inventory WHERE environment='production' AND brand_id='fwd'),'[]'::jsonb),
  'payoutCounts',coalesce((SELECT jsonb_agg(jsonb_build_object('status',status,'count',n)
    ORDER BY status) FROM (SELECT status,count(*) AS n FROM public.treasury_payouts
      WHERE environment='production' AND brand_id='fwd' GROUP BY status) p),'[]'::jsonb)
 ) INTO result;
 RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.read_production_treasury_overview(text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_treasury_executor;
ALTER FUNCTION public.read_production_treasury_overview(text) OWNER TO fwd_treasury_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_treasury_executor;
GRANT EXECUTE ON FUNCTION public.read_production_treasury_overview(text) TO fwd_runtime;
COMMIT;
