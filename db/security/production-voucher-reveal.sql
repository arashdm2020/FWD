-- Only a separately verified, session-bound strong-factor grant permits
-- disclosure. The runtime cannot create grants or read encrypted vouchers.
BEGIN;
GRANT SELECT ON public.voucher_stepups TO fwd_voucher_executor;
CREATE FUNCTION public.production_voucher_disclosure_allowed(p_token text,p_actor uuid)
RETURNS boolean LANGUAGE sql STABLE SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT EXISTS (SELECT 1 FROM public.voucher_stepups u JOIN public.sessions s
  ON (u.environment,u.brand_id,u.session_digest,u.user_id)=(s.environment,s.brand_id,s.digest,s.user_id)
  WHERE u.environment='production' AND u.brand_id='fwd' AND u.user_id=p_actor
   AND u.session_digest=sha256(convert_to(p_token,'UTF8'))
   AND u.expires_at>statement_timestamp() AND s.expires_at>statement_timestamp())
$$;
REVOKE ALL ON FUNCTION public.production_voucher_disclosure_allowed(text,uuid) FROM PUBLIC;
CREATE FUNCTION public.reveal_production_wallet_voucher(p_token text,p_voucher uuid,p_reference text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; v public.vouchers%ROWTYPE; now_at timestamptz;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF p_voucher IS NULL OR p_reference IS NULL OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
 THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
  AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
 PERFORM user_id FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',actor)
  AND enabled AND NOT admin_risk_blocked FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001'; END IF;
 SELECT * INTO v FROM public.vouchers WHERE (environment,brand_id,id,owner_id)=('production','fwd',p_voucher,actor) FOR UPDATE;
 now_at:=clock_timestamp();
 IF NOT FOUND OR v.state<>'active' OR v.expires_at<=now_at OR v.owner_locked OR v.admin_blocked
 THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 IF NOT public.production_voucher_disclosure_allowed(p_token,actor) THEN RAISE EXCEPTION 'voucher_stepup_required' USING ERRCODE='P0001'; END IF;
 IF (SELECT count(*) FROM public.voucher_events WHERE (environment,brand_id,actor_id,action)=('production','fwd',actor,'reveal')
   AND occurred_at>now_at-interval '1 minute')>=10 THEN RAISE EXCEPTION 'voucher_rate_limited' USING ERRCODE='P0001'; END IF;
 INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'voucher_event') ON CONFLICT DO NOTHING;
 IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
 INSERT INTO public.voucher_events VALUES ('production','fwd',p_reference,v.id,actor,NULL,'reveal',NULL,now_at,'{}');
 RETURN jsonb_build_object('version',v.key_version,'digest',encode(v.digest,'base64'),'envelope',encode(v.envelope,'base64'));
END;
$$;
REVOKE ALL ON FUNCTION public.reveal_production_wallet_voucher(text,uuid,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.production_voucher_disclosure_allowed(text,uuid) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.reveal_production_wallet_voucher(text,uuid,text) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.reveal_production_wallet_voucher(text,uuid,text) TO fwd_runtime;
COMMIT;
