-- Service-scoped refund requests and resumable settlement.
BEGIN;
GRANT SELECT,INSERT ON public.merchant_refunds TO fwd_merchant_executor;
GRANT UPDATE (reserved,status,journal_id) ON public.merchant_refunds TO fwd_merchant_executor;
CREATE FUNCTION public.refund_production_merchant_order(
 p_token text,p_key text,p_operation text,p_order uuid,p_amount bigint,p_currency text,p_refund uuid,p_reference text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE credential public.merchant_credentials%ROWTYPE; prior public.merchant_operations%ROWTYPE;
 purchase public.merchant_purchases%ROWTYPE; o public.merchant_orders%ROWTYPE;
 r public.merchant_refunds%ROWTYPE; merchant public.ledger_accounts%ROWTYPE;
 wallet_id uuid; merchant_id uuid; buyer_enabled boolean; used numeric; partial boolean;
 fingerprint bytea; now_at timestamptz; extra bigint; held bigint; j uuid; result jsonb;
 event_version integer; ref_source text;
BEGIN
 IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._-]{1,100}$' OR p_operation IS NULL OR p_operation !~ '^[A-Za-z0-9._-]{1,100}$'
 OR p_order IS NULL OR p_amount IS NULL OR p_amount<=0 OR p_currency IS NULL OR p_currency NOT IN ('USD','EUR')
 OR p_reference IS NULL OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
 THEN RAISE EXCEPTION 'invalid_merchant_refund' USING ERRCODE='22023'; END IF;
 credential:=public.production_merchant_principal(p_token,'refund');
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:'||credential.service_id::text,0));
 now_at:=clock_timestamp();
 fingerprint:=sha256(convert_to(jsonb_build_array(p_operation,p_order,p_amount,p_currency,p_refund)::text,'UTF8'));
 SELECT * INTO prior FROM public.merchant_operations WHERE (environment,brand_id,service_id,route,key)=('production','fwd',credential.service_id,'refunds',p_key);
 IF FOUND THEN
  IF prior.fingerprint IS DISTINCT FROM fingerprint THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN prior.result;
 END IF;
 IF EXISTS (SELECT 1 FROM public.merchant_operations WHERE (environment,brand_id,service_id,operation)=('production','fwd',credential.service_id,p_operation))
 THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 SELECT * INTO o FROM public.merchant_orders WHERE (environment,brand_id,service_id,id)=('production','fwd',credential.service_id,p_order);
 SELECT * INTO purchase FROM public.merchant_purchases WHERE (environment,brand_id,service_id,order_id)=('production','fwd',credential.service_id,p_order);
 IF o.id IS NULL OR purchase.order_id IS NULL OR o.currency<>p_currency THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 SELECT partial_refunds INTO partial FROM public.merchant_services WHERE (environment,brand_id,id)=('production','fwd',credential.service_id);
 PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',purchase.buyer_id) FOR UPDATE;
 SELECT enabled AND NOT admin_risk_blocked INTO buyer_enabled FROM public.wallets
  WHERE (environment,brand_id,user_id)=('production','fwd',purchase.buyer_id) FOR SHARE;
 IF p_refund IS NULL THEN
  SELECT coalesce(sum(amount),0) INTO used FROM public.merchant_refunds WHERE (environment,brand_id,service_id,order_id)=('production','fwd',credential.service_id,p_order);
  IF used+p_amount>o.amount OR (NOT partial AND (used<>0 OR p_amount<>o.amount))
  THEN RAISE EXCEPTION 'refund_capacity' USING ERRCODE='P0001'; END IF;
  r.id:=gen_random_uuid(); r.reference:=p_reference; r.reserved:=0;
 ELSE
  SELECT * INTO r FROM public.merchant_refunds WHERE (environment,brand_id,service_id,id,order_id)=('production','fwd',credential.service_id,p_refund,p_order) FOR UPDATE;
  IF NOT FOUND OR r.amount<>p_amount OR r.status='completed' THEN RAISE EXCEPTION 'refund_unavailable' USING ERRCODE='P0001'; END IF;
 END IF;
 PERFORM id FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd' AND currency=p_currency
  AND ((purpose='merchant' AND service_id=credential.service_id) OR (purpose='wallet' AND owner_id=purchase.buyer_id AND service_id IS NULL))
  ORDER BY id FOR UPDATE;
 SELECT * INTO merchant FROM public.ledger_accounts WHERE (environment,brand_id,service_id,purpose,currency)=('production','fwd',credential.service_id,'merchant',p_currency);
 SELECT id INTO wallet_id FROM public.ledger_accounts WHERE (environment,brand_id,owner_id,purpose,currency)=('production','fwd',purchase.buyer_id,'wallet',p_currency) AND service_id IS NULL;
 IF merchant.id IS NULL THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
 extra:=least(p_amount-r.reserved,greatest(merchant.balance-merchant.reserved,0));
 held:=r.reserved+extra;
 IF buyer_enabled AND wallet_id IS NOT NULL AND held=p_amount THEN ref_source:='journal'; ELSE ref_source:='voucher_event'; END IF;
 INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,ref_source) ON CONFLICT DO NOTHING;
 IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
 IF p_refund IS NULL THEN
  INSERT INTO public.merchant_refunds(environment,brand_id,service_id,id,order_id,amount,reserved,reference,status,created_at)
   VALUES ('production','fwd',credential.service_id,r.id,p_order,p_amount,0,p_reference,'pending_funds',now_at);
 END IF;
 IF ref_source='journal' THEN
  UPDATE public.ledger_accounts SET reserved=reserved-r.reserved WHERE (environment,brand_id,id)=('production','fwd',merchant.id);
  INSERT INTO public.journals(environment,brand_id,kind,reference) VALUES ('production','fwd','voucher',p_reference) RETURNING id INTO j;
  INSERT INTO public.ledger_entries VALUES ('production','fwd',j,1,merchant.id,p_currency,'debit',p_amount),
   ('production','fwd',j,2,wallet_id,p_currency,'credit',p_amount);
  UPDATE public.journals SET posted=true WHERE (environment,brand_id,id)=('production','fwd',j);
  UPDATE public.merchant_refunds SET status='completed',reserved=0,journal_id=j
   WHERE (environment,brand_id,service_id,id)=('production','fwd',credential.service_id,r.id);
 ELSE
  UPDATE public.ledger_accounts SET reserved=reserved+extra WHERE (environment,brand_id,id)=('production','fwd',merchant.id);
  UPDATE public.merchant_refunds SET status=CASE WHEN NOT coalesce(buyer_enabled,false) OR wallet_id IS NULL THEN 'pending_review' ELSE 'pending_funds' END,
   reserved=held WHERE (environment,brand_id,service_id,id)=('production','fwd',credential.service_id,r.id);
 END IF;
 SELECT jsonb_build_object('operationId',p_operation,'reference',p_reference,'orderId',p_order,'refundId',r.id,'state',status,
  'version',1,'currency',p_currency,'gross',(p_amount::numeric/1000000)::numeric(25,6)::text,
  'reserved',(reserved::numeric/1000000)::numeric(25,6)::text,
  'net',(CASE WHEN status='completed' THEN p_amount ELSE 0 END::numeric/1000000)::numeric(25,6)::text,
  'missing',(CASE WHEN status='completed' THEN 0 ELSE p_amount-reserved END::numeric/1000000)::numeric(25,6)::text)
 INTO result FROM public.merchant_refunds WHERE (environment,brand_id,service_id,id)=('production','fwd',credential.service_id,r.id);
 SELECT coalesce(max(state_version),0)+1 INTO event_version FROM public.merchant_events
 WHERE (environment,brand_id,service_id,aggregate_id)=('production','fwd',credential.service_id,'refund/'||r.id::text);
 INSERT INTO public.merchant_events(environment,brand_id,service_id,aggregate_id,state_version,event_type,reference,payload,occurred_at,causation_id)
 VALUES ('production','fwd',credential.service_id,'refund/'||r.id::text,event_version,'refund.'||(result->>'state'),p_reference,result,now_at,p_operation);
 INSERT INTO public.merchant_operations VALUES ('production','fwd',credential.service_id,p_operation,'refunds',p_key,fingerprint,p_reference,result,now_at);
 INSERT INTO public.merchant_audit(environment,brand_id,service_id,actor,action,subject)
 VALUES ('production','fwd',credential.service_id,credential.id::text,'refund.'||(result->>'state'),r.id::text);
 IF j IS NOT NULL THEN
  INSERT INTO public.financial_outbox(environment,brand_id,journal_id,event_type,payload) VALUES ('production','fwd',j,'refund.completed',result);
 END IF;
 SET CONSTRAINTS public.merchant_account_reserve,public.merchant_refund_reserve,public.journal_commit_guard IMMEDIATE;
 SET CONSTRAINTS public.merchant_account_reserve,public.merchant_refund_reserve,public.journal_commit_guard DEFERRED;
 RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.refund_production_merchant_order(text,text,text,uuid,bigint,text,uuid,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_merchant_executor;
ALTER FUNCTION public.refund_production_merchant_order(text,text,text,uuid,bigint,text,uuid,text) OWNER TO fwd_merchant_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_merchant_executor;
GRANT EXECUTE ON FUNCTION public.refund_production_merchant_order(text,text,text,uuid,bigint,text,uuid,text) TO fwd_runtime;
COMMIT;
