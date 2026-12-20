-- Merchant withdrawals reserve funds until independently verified settlement.
BEGIN;
GRANT EXECUTE ON FUNCTION public.round_production_ratio(numeric,numeric) TO fwd_merchant_executor;
GRANT INSERT,SELECT ON public.merchant_settlements TO fwd_merchant_executor;
GRANT UPDATE(status) ON public.merchant_settlements TO fwd_merchant_executor;
GRANT SELECT ON public.merchant_policy,public.merchant_services,public.merchant_operations TO fwd_merchant_executor;

CREATE TABLE public.production_merchant_settlement_intents (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,service_id uuid NOT NULL,settlement_id uuid NOT NULL,
 actor uuid NOT NULL,created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,service_id,settlement_id),
 FOREIGN KEY(environment,brand_id,service_id,settlement_id) REFERENCES public.merchant_settlements,
 FOREIGN KEY(environment,brand_id,actor) REFERENCES public.users
);
CREATE TRIGGER merchant_settlement_intent_immutable BEFORE UPDATE OR DELETE ON public.production_merchant_settlement_intents
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
GRANT SELECT ON public.production_merchant_settlement_intents TO fwd_merchant_executor;
CREATE FUNCTION public.request_production_merchant_settlement(
 p_token text,p_key text,p_operation text,p_currency text,p_amount bigint,p_cancel uuid,p_reference text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE c public.merchant_credentials%ROWTYPE; prior public.merchant_operations%ROWTYPE;
 s public.merchant_settlements%ROWTYPE; a public.ledger_accounts%ROWTYPE; policy public.merchant_policy%ROWTYPE;
 fingerprint bytea; fee bigint; result jsonb; v_route text; now_at timestamptz;
BEGIN
 IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._-]{1,100}$' OR p_operation IS NULL OR p_operation !~ '^[A-Za-z0-9._-]{1,100}$'
 OR p_reference IS NULL OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
 OR (p_cancel IS NULL AND (p_currency IS NULL OR p_currency NOT IN ('USD','EUR') OR p_amount IS NULL OR p_amount<=0))
 OR (p_cancel IS NOT NULL AND (p_currency IS NOT NULL OR p_amount IS NOT NULL))
 THEN RAISE EXCEPTION 'invalid_settlement' USING ERRCODE='22023'; END IF;
 c:=public.production_merchant_principal(p_token,'withdraw');
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:'||c.service_id::text,0));
 v_route:=CASE WHEN p_cancel IS NULL THEN 'withdrawals' ELSE 'withdrawal-cancel' END;
 fingerprint:=sha256(convert_to(jsonb_build_array(p_operation,p_currency,p_amount,p_cancel)::text,'UTF8'));
 SELECT * INTO prior FROM public.merchant_operations WHERE (environment,brand_id,service_id,merchant_operations.route,key)=
 ('production','fwd',c.service_id,v_route,p_key);
 IF FOUND THEN
  IF prior.fingerprint<>fingerprint THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN prior.result;
 END IF;
 IF EXISTS (SELECT 1 FROM public.merchant_operations WHERE (environment,brand_id,service_id,operation)=('production','fwd',c.service_id,p_operation))
 THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 now_at:=clock_timestamp();
 IF p_cancel IS NULL THEN
  IF NOT EXISTS (SELECT 1 FROM public.merchant_services WHERE (environment,brand_id,id)=('production','fwd',c.service_id)
    AND enabled AND settlement_route='manual_treasury') THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  SELECT * INTO policy FROM public.merchant_policy WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1;
  IF NOT FOUND OR policy.exit_bps<>370 THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  fee:=public.round_production_ratio(p_amount::numeric*policy.exit_bps,10000)::bigint;
  IF fee>=p_amount THEN RAISE EXCEPTION 'invalid_settlement' USING ERRCODE='22023'; END IF;
  SELECT * INTO a FROM public.ledger_accounts WHERE (environment,brand_id,service_id,purpose,currency)=
   ('production','fwd',c.service_id,'merchant',p_currency) FOR UPDATE;
  IF NOT FOUND OR a.balance-a.reserved<p_amount THEN RAISE EXCEPTION 'insufficient_funds' USING ERRCODE='P0001'; END IF;
  INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'voucher_event') ON CONFLICT DO NOTHING;
  IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
  UPDATE public.ledger_accounts SET reserved=reserved+p_amount WHERE (environment,brand_id,id)=('production','fwd',a.id);
  INSERT INTO public.merchant_settlements(environment,brand_id,service_id,reference,currency,gross,fee,status,policy_version,created_at)
  VALUES ('production','fwd',c.service_id,p_reference,p_currency,p_amount,fee,'held',policy.version,now_at) RETURNING * INTO s;
 ELSE
  SELECT * INTO s FROM public.merchant_settlements WHERE (environment,brand_id,service_id,id)=('production','fwd',c.service_id,p_cancel) FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
  IF s.status<>'held' OR EXISTS (SELECT 1 FROM public.production_merchant_settlement_intents
    WHERE (environment,brand_id,service_id,settlement_id)=('production','fwd',c.service_id,s.id))
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  SELECT * INTO a FROM public.ledger_accounts WHERE (environment,brand_id,service_id,purpose,currency)=
   ('production','fwd',c.service_id,'merchant',s.currency) FOR UPDATE;
  UPDATE public.ledger_accounts SET reserved=reserved-s.gross WHERE (environment,brand_id,id)=('production','fwd',a.id) AND reserved>=s.gross;
  IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
  UPDATE public.merchant_settlements SET status='cancelled' WHERE (environment,brand_id,service_id,id)=('production','fwd',c.service_id,s.id) RETURNING * INTO s;
  INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'voucher_event') ON CONFLICT DO NOTHING;
  IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
 END IF;
 result:=jsonb_build_object('operationId',p_operation,'version',1,'settlementId',s.id,'reference',p_reference,'state',s.status,'currency',s.currency,
 'grossUnits',s.gross::text,'feeUnits',s.fee::text,'netUnits',(s.gross-s.fee)::text,'policyVersion',s.policy_version);
 INSERT INTO public.merchant_operations VALUES ('production','fwd',c.service_id,p_operation,v_route,p_key,fingerprint,p_reference,result,now_at);
 INSERT INTO public.merchant_audit(environment,brand_id,service_id,actor,action,subject)
 VALUES ('production','fwd',c.service_id,c.id::text,'settlement.'||s.status,s.id::text);
 INSERT INTO public.merchant_events(environment,brand_id,service_id,aggregate_id,state_version,event_type,reference,payload,occurred_at,causation_id)
 VALUES ('production','fwd',c.service_id,'settlement/'||s.id::text,CASE WHEN p_cancel IS NULL THEN 1 ELSE 2 END,
 'settlement.'||s.status,p_reference,result,now_at,p_operation);
 SET CONSTRAINTS public.merchant_account_reserve,public.merchant_settlement_reserve IMMEDIATE;
 SET CONSTRAINTS public.merchant_account_reserve,public.merchant_settlement_reserve DEFERRED;
 RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.request_production_merchant_settlement(text,text,text,text,bigint,uuid,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_merchant_executor;
ALTER FUNCTION public.request_production_merchant_settlement(text,text,text,text,bigint,uuid,text) OWNER TO fwd_merchant_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_merchant_executor;
GRANT EXECUTE ON FUNCTION public.request_production_merchant_settlement(text,text,text,text,bigint,uuid,text) TO fwd_runtime;
COMMIT;
