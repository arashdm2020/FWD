BEGIN;
GRANT SELECT ON public.treasury_manual_card_receipts TO fwd_treasury_executor;
GRANT INSERT ON public.treasury_deposit_orders,public.treasury_manual_card_receipts TO fwd_treasury_executor;
CREATE FUNCTION public.create_production_irr_order(p_token text,p_key text,p_rial bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; p public.production_irr_route_policies%ROWTYPE; d public.treasury_deposit_orders%ROWTYPE;
 now_at timestamptz; whole numeric; rem numeric; usd bigint;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._-]{1,100}$' OR p_rial IS NULL OR p_rial<=0 OR p_rial>999999999999
 THEN RAISE EXCEPTION 'invalid_order' USING ERRCODE='22023'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
 now_at:=clock_timestamp();
 IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND user_id=actor
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>now_at)
 THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT * INTO d FROM public.treasury_deposit_orders WHERE (environment,brand_id,buyer_id,request_key)=('production','fwd',actor,p_key);
 IF FOUND THEN
  IF d.rial<>p_rial THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 ELSE
  IF NOT EXISTS (SELECT 1 FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',actor) AND enabled AND NOT admin_risk_blocked FOR SHARE)
  THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
  SELECT * INTO p FROM public.production_irr_route_policies WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1;
  IF NOT FOUND OR NOT p.enabled OR now_at<p.quote_starts OR now_at+interval '15 minutes'>p.quote_until
  THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  whole:=div(p_rial::numeric*1000000,p.rial_per_usd); rem:=mod(p_rial::numeric*1000000,p.rial_per_usd);
  usd:=(whole+CASE WHEN 2*rem>p.rial_per_usd OR (2*rem=p.rial_per_usd AND mod(whole,2)=1) THEN 1 ELSE 0 END)::bigint;
  IF usd<=0 OR usd>p.max_order_usd THEN RAISE EXCEPTION 'treasury_limit' USING ERRCODE='P0001'; END IF;
  INSERT INTO public.treasury_deposit_orders (environment,brand_id,buyer_id,request_key,rial,usd,rate,expires_at,destination_card,policy_version)
  VALUES ('production','fwd',actor,p_key,p_rial,usd,p.rial_per_usd,now_at+interval '15 minutes',p.destination_card,p.version) RETURNING * INTO d;
 END IF;
 RETURN jsonb_build_object('id',d.id,'rial',d.rial::text,'usd',(d.usd::numeric/1000000)::numeric(25,6)::text,
 'rate',d.rate::text,'destinationCard',d.destination_card,'expiresAt',d.expires_at);
END;
$$;
REVOKE ALL ON FUNCTION public.create_production_irr_order(text,text,bigint) FROM PUBLIC;
CREATE FUNCTION public.submit_production_irr_receipt(p_token text,p_order uuid,p_reference text,p_media text,p_body bytea)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; d public.treasury_deposit_orders%ROWTYPE; existing public.treasury_manual_card_receipts%ROWTYPE;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF p_reference IS NULL OR p_reference !~ '^[A-Z0-9._-]{1,100}$' OR p_media IS NULL OR p_media NOT IN ('image/png','image/jpeg')
 OR p_body IS NULL OR octet_length(p_body) NOT BETWEEN 8 AND 524288
 OR (p_media='image/png' AND substring(p_body from 1 for 8)<>decode('89504e470d0a1a0a','hex'))
 OR (p_media='image/jpeg' AND substring(p_body from 1 for 3)<>decode('ffd8ff','hex'))
 THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='22023'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
 SELECT * INTO d FROM public.treasury_deposit_orders WHERE (environment,brand_id,id,buyer_id)=('production','fwd',p_order,actor) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND user_id=actor
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp())
 THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT * INTO existing FROM public.treasury_manual_card_receipts WHERE (environment,brand_id,order_id)=('production','fwd',p_order);
 IF FOUND THEN
  IF (existing.bank_reference,existing.media_type,existing.body) IS DISTINCT FROM (p_reference,p_media,p_body)
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN;
 END IF;
 IF d.expires_at<=clock_timestamp() OR EXISTS (SELECT 1 FROM public.treasury_deposit_reviews WHERE (environment,brand_id,order_id)=('production','fwd',p_order))
 THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
 INSERT INTO public.treasury_manual_card_receipts VALUES ('production','fwd',p_order,p_reference,p_media,p_body,clock_timestamp());
END;
$$;
REVOKE ALL ON FUNCTION public.submit_production_irr_receipt(text,uuid,text,text,bytea) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_treasury_executor;
ALTER FUNCTION public.create_production_irr_order(text,text,bigint) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.submit_production_irr_receipt(text,uuid,text,text,bytea) OWNER TO fwd_treasury_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_treasury_executor;
GRANT EXECUTE ON FUNCTION public.create_production_irr_order(text,text,bigint),public.submit_production_irr_receipt(text,uuid,text,text,bytea) TO fwd_runtime;
COMMIT;
