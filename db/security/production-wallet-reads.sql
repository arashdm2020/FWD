-- Session-scoped read projections. Runtime has no direct financial table access.
BEGIN;
GRANT SELECT ON public.transfer_previews,public.transfers,public.journals,public.ledger_accounts,
 public.sessions,public.users,public.wallets TO fwd_voucher_executor;
CREATE FUNCTION public.read_production_wallet(p_token text,p_view text,p_value text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; result jsonb;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
  AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF p_view='wallet' THEN
  SELECT coalesce(jsonb_agg(jsonb_build_object('currency',currency,
    'available',((balance-reserved)::numeric/1000000)::numeric(25,6)::text,
    'reserved',(reserved::numeric/1000000)::numeric(25,6)::text) ORDER BY currency DESC),'[]'::jsonb)
  INTO result FROM public.ledger_accounts WHERE (environment,brand_id,owner_id,purpose)=('production','fwd',actor,'wallet') AND service_id IS NULL;
 ELSIF p_view='resolve' THEN
  IF p_value IS NULL OR length(p_value)>36 THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
  SELECT jsonb_build_object('id',u.id,'username',u.username,'displayName',u.display_name) INTO result
  FROM public.users u JOIN public.wallets w ON (u.environment,u.brand_id,u.id)=(w.environment,w.brand_id,w.user_id)
  WHERE (u.environment,u.brand_id)=('production','fwd') AND u.id<>actor AND w.enabled AND NOT w.admin_risk_blocked
    AND (u.username_key=lower(p_value) OR u.id::text=lower(p_value));
  IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 ELSIF p_view IN ('activity','receipt') THEN
  IF p_value IS NULL OR length(p_value)>24 THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
  SELECT coalesce(jsonb_agg(item ORDER BY occurred_at DESC,journal_id DESC),'[]'::jsonb) INTO result FROM (
   SELECT j.id AS journal_id,j.occurred_at,jsonb_build_object(
    'reference',j.reference,'sender',jsonb_build_object('id',s.id,'username',s.username,'displayName',s.display_name),
    'recipient',jsonb_build_object('id',r.id,'username',r.username,'displayName',r.display_name),
    'currency',p.currency,'tier',p.tier,'principal',(p.principal::numeric/1000000)::numeric(25,6)::text,
    'fee',(p.fee::numeric/1000000)::numeric(25,6)::text,'total',(p.total::numeric/1000000)::numeric(25,6)::text,
    'net',(p.net::numeric/1000000)::numeric(25,6)::text,'policyVersion',p.policy_version,'occurredAt',j.occurred_at) AS item
   FROM public.transfers t JOIN public.journals j ON (t.environment,t.brand_id,t.journal_id)=(j.environment,j.brand_id,j.id)
   JOIN public.transfer_previews p ON (t.environment,t.brand_id,t.preview_id)=(p.environment,p.brand_id,p.id)
   JOIN public.users s ON (p.environment,p.brand_id,p.actor_id)=(s.environment,s.brand_id,s.id)
   JOIN public.users r ON (p.environment,p.brand_id,p.recipient_id)=(r.environment,r.brand_id,r.id)
   WHERE (t.environment,t.brand_id)=('production','fwd') AND actor IN (p.actor_id,p.recipient_id) AND j.posted
    AND ((p_view='receipt' AND j.reference=upper(p_value)) OR (p_view='activity' AND strpos(j.reference,upper(btrim(p_value)))>0))
   ORDER BY j.occurred_at DESC,j.id DESC LIMIT 50
  ) entries;
  IF p_view='receipt' THEN
   IF jsonb_array_length(result)<>1 THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
   result:=result->0;
  END IF;
 ELSE RAISE EXCEPTION 'invalid_wallet_view' USING ERRCODE='22023'; END IF;
 RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.read_production_wallet(text,text,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.read_production_wallet(text,text,text) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.read_production_wallet(text,text,text) TO fwd_runtime;
COMMIT;
