-- Payout dispatch remains disabled until a separately verified provider is
-- installed. A stop can be issued immediately; resumption needs another actor.
BEGIN;
GRANT SELECT,INSERT ON public.treasury_payout_policy TO fwd_treasury_executor;
CREATE FUNCTION public.change_production_payout_policy(p_token text,p_expected integer,p_stopped boolean,p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; previous public.treasury_payout_policy%ROWTYPE; next_version integer; at_time timestamptz;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF p_expected IS NULL OR p_expected<0 OR p_stopped IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300
 THEN RAISE EXCEPTION 'invalid_policy' USING ERRCODE='22023'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
  AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:production:payout-policy',0));
 IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND user_id=actor
  AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp())
 THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=
   ('production','fwd',actor,CASE WHEN p_stopped THEN 'executor' ELSE 'reviewer' END))
 THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 SELECT * INTO previous FROM public.treasury_payout_policy WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1;
 IF FOUND AND previous.version=p_expected+1 AND previous.actor_id=actor AND previous.stopped=p_stopped AND previous.reason=btrim(p_reason) THEN
  RETURN jsonb_build_object('version',previous.version,'stopped',previous.stopped,'effectiveAt',previous.effective_at);
 END IF;
 IF coalesce(previous.version,0)<>p_expected THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 IF NOT p_stopped AND (previous.version IS NULL OR NOT previous.stopped OR previous.actor_id IS NULL OR previous.actor_id=actor)
 THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 IF p_stopped AND previous.version IS NOT NULL AND previous.stopped THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 next_version:=p_expected+1; at_time:=clock_timestamp();
 INSERT INTO public.treasury_payout_policy VALUES ('production','fwd',next_version,p_stopped,actor,btrim(p_reason),at_time);
 RETURN jsonb_build_object('version',next_version,'stopped',p_stopped,'effectiveAt',at_time);
END;
$$;
REVOKE ALL ON FUNCTION public.change_production_payout_policy(text,integer,boolean,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_treasury_executor;
ALTER FUNCTION public.change_production_payout_policy(text,integer,boolean,text) OWNER TO fwd_treasury_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_treasury_executor;
GRANT EXECUTE ON FUNCTION public.change_production_payout_policy(text,integer,boolean,text) TO fwd_runtime;
COMMIT;
