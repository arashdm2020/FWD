-- Manual TRON dispatch and independently verified outcome. No node broadcast is performed.
BEGIN;
CREATE TABLE public.production_payout_account_routes (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,route_version integer NOT NULL,
 asset_custody uuid NOT NULL,asset_clearing uuid NOT NULL,gas_custody uuid NOT NULL,gas_expense uuid NOT NULL,
 approval_ref text NOT NULL CHECK(approval_ref ~ '^[A-Za-z0-9._:-]{1,100}$'),
 PRIMARY KEY(environment,brand_id,route_version),
 FOREIGN KEY(environment,brand_id,route_version) REFERENCES public.production_payout_routes(environment,brand_id,version),
 FOREIGN KEY(environment,brand_id,asset_custody) REFERENCES public.treasury_native_accounts,
 FOREIGN KEY(environment,brand_id,asset_clearing) REFERENCES public.treasury_native_accounts,
 FOREIGN KEY(environment,brand_id,gas_custody) REFERENCES public.treasury_native_accounts,
 FOREIGN KEY(environment,brand_id,gas_expense) REFERENCES public.treasury_native_accounts
);
CREATE TRIGGER payout_account_route_immutable BEFORE UPDATE OR DELETE ON public.production_payout_account_routes
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TABLE public.production_wallet_payout_results (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,payout_id uuid NOT NULL,
 observer uuid NOT NULL,confirmed boolean NOT NULL,tx_hash text CHECK(tx_hash ~ '^[0-9a-f]{64}$'),
 native_fee numeric(78,0) NOT NULL CHECK(native_fee>=0),evidence_ref text NOT NULL CHECK(evidence_ref ~ '^[A-Za-z0-9._:-]{1,100}$'),
 journal_id uuid,recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,payout_id),UNIQUE(environment,brand_id,evidence_ref),
 FOREIGN KEY(environment,brand_id,payout_id) REFERENCES public.treasury_payouts,
 FOREIGN KEY(environment,brand_id,observer) REFERENCES public.users,
 FOREIGN KEY(environment,brand_id,journal_id) REFERENCES public.journals,
 CHECK(confirmed=(journal_id IS NOT NULL)),CHECK(NOT confirmed OR tx_hash IS NOT NULL),CHECK(native_fee=0 OR tx_hash IS NOT NULL)
);
CREATE TRIGGER payout_result_immutable BEFORE UPDATE OR DELETE ON public.production_wallet_payout_results
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
GRANT SELECT ON public.production_payout_account_routes,public.production_wallet_payout_results TO fwd_treasury_executor;
GRANT INSERT ON public.production_wallet_payout_results TO fwd_treasury_executor;
GRANT UPDATE(status,executor,dispatch_intent,tx_hash,network_fee_actual,reference) ON public.treasury_payouts TO fwd_treasury_executor;
GRANT UPDATE(status,captured_journal) ON public.financial_holds TO fwd_treasury_executor;
GRANT UPDATE(consumed) ON public.usage_buckets TO fwd_treasury_executor;
GRANT UPDATE(delivered) ON public.treasury_payout_inventory TO fwd_treasury_executor;

CREATE FUNCTION public.begin_production_wallet_payout(p_token text,p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; o public.treasury_payouts%ROWTYPE; p public.production_payout_routes%ROWTYPE;
 r public.production_payout_account_routes%ROWTYPE; fresh boolean:=false; bal numeric; needed numeric;
BEGIN
 actor:=public.production_settlement_actor(p_token,'executor');
 IF p_id IS NULL THEN RAISE EXCEPTION 'invalid_payout' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:production:payout-policy',0));
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:bank-liquidity',0));
 SELECT * INTO o FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',p_id) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 IF o.status IN ('submitting','submitted','unknown') AND o.executor=actor THEN
  RETURN jsonb_build_object('id',p_id,'status',o.status,'newIntent',false,'retryExternal',false);
 END IF;
 IF o.status<>'reserved' OR o.expires_at<=clock_timestamp() OR o.dispatch_intent IS NOT NULL OR o.executor IS NOT NULL
 THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 SELECT * INTO p FROM public.production_payout_routes WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1;
 IF NOT FOUND OR NOT p.enabled OR p.version<>o.route_version OR clock_timestamp()>=p.expires_at
 OR coalesce((SELECT stopped FROM public.treasury_payout_policy WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1),true)
 THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
 SELECT * INTO r FROM public.production_payout_account_routes WHERE (environment,brand_id,route_version)=('production','fwd',o.route_version);
 IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM public.treasury_native_accounts WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)=
 ('production','fwd',r.asset_custody,o.payout_contract,'TRON',6,'custody'))
 OR NOT EXISTS (SELECT 1 FROM public.treasury_native_accounts WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)=
 ('production','fwd',r.asset_clearing,o.payout_contract,'TRON',6,'fx_clearing'))
 OR NOT EXISTS (SELECT 1 FROM public.treasury_native_accounts WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)=
 ('production','fwd',r.gas_custody,'TRX','TRON',6,'custody'))
 OR NOT EXISTS (SELECT 1 FROM public.treasury_native_accounts WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)=
 ('production','fwd',r.gas_expense,'TRX','TRON',6,'expense'))
 THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
 SELECT balance INTO bal FROM public.treasury_native_balances WHERE (environment,brand_id,id)=('production','fwd',r.asset_custody);
 SELECT coalesce(sum(t.payout_native),0) INTO needed FROM public.treasury_payouts t JOIN public.production_payout_account_routes m
 ON (m.environment,m.brand_id,m.route_version)=(t.environment,t.brand_id,t.route_version)
 WHERE t.environment='production' AND t.brand_id='fwd' AND m.asset_custody=r.asset_custody
 AND t.status IN ('reserved','submitting','submitted','unknown');
 IF bal IS NULL OR bal<needed THEN RAISE EXCEPTION 'insufficient_liquidity' USING ERRCODE='P0001'; END IF;
 SELECT balance INTO bal FROM public.treasury_native_balances WHERE (environment,brand_id,id)=('production','fwd',r.gas_custody);
 SELECT coalesce(sum(t.network_fee_estimate),0) INTO needed FROM public.treasury_payouts t JOIN public.production_payout_account_routes m
 ON (m.environment,m.brand_id,m.route_version)=(t.environment,t.brand_id,t.route_version)
 WHERE t.environment='production' AND t.brand_id='fwd' AND m.gas_custody=r.gas_custody
 AND t.status IN ('reserved','submitting','submitted','unknown');
 IF bal IS NULL OR bal<needed THEN RAISE EXCEPTION 'insufficient_liquidity' USING ERRCODE='P0001'; END IF;
 PERFORM public.production_settlement_actor(p_token,'executor');
 UPDATE public.treasury_payouts SET status='submitting',executor=actor,dispatch_intent=id
 WHERE (environment,brand_id,id)=('production','fwd',p_id);
 INSERT INTO public.treasury_payout_audit(environment,brand_id,payout_id,actor_id,action,at)
 VALUES ('production','fwd',p_id,actor,'dispatch_intent',clock_timestamp());
 RETURN jsonb_build_object('id',p_id,'status','submitting','newIntent',true,'retryExternal',false,
 'source',o.source_wallet,'destination',o.destination,'contract',o.payout_contract,'nativeAmount',o.payout_native::text,
 'maxNativeFee',o.network_fee_estimate::text);
END;
$$;
CREATE FUNCTION public.decide_production_wallet_payout(
 p_token text,p_id uuid,p_confirm boolean,p_hash text,p_fee numeric,p_evidence text,p_reference text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; o public.treasury_payouts%ROWTYPE; h public.financial_holds%ROWTYPE;
 r public.production_payout_account_routes%ROWTYPE; prior public.production_wallet_payout_results%ROWTYPE;
 fee_acct uuid; clearing uuid; j uuid; n uuid; line_no integer:=1; refund_usd bigint:=0;
BEGIN
 actor:=public.production_settlement_actor(p_token,'evidence');
 IF p_id IS NULL OR p_confirm IS NULL OR p_fee IS NULL OR p_fee<0 OR p_fee<>trunc(p_fee) OR p_fee>=1e30
 OR p_evidence IS NULL OR p_evidence !~ '^[A-Za-z0-9._:-]{1,100}$'
 OR (p_hash IS NOT NULL AND p_hash !~ '^[0-9a-f]{64}$') OR ((p_confirm OR p_fee>0) AND p_hash IS NULL)
 OR p_reference IS NULL OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
 THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:production:payout-policy',0));
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:bank-liquidity',0));
 SELECT * INTO o FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',p_id) FOR UPDATE;
 IF NOT FOUND OR o.executor IS NULL OR o.executor=actor THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 SELECT * INTO prior FROM public.production_wallet_payout_results WHERE (environment,brand_id,payout_id)=('production','fwd',p_id);
 IF FOUND THEN
  IF (prior.observer,prior.confirmed,prior.tx_hash,prior.native_fee,prior.evidence_ref)
   IS DISTINCT FROM (actor,p_confirm,p_hash,p_fee,p_evidence) THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN jsonb_build_object('id',p_id,'status',o.status,'journal',prior.journal_id);
 END IF;
 IF o.status NOT IN ('submitting','submitted','unknown') OR o.dispatch_intent IS NULL OR p_fee>o.network_fee_estimate
 THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 SELECT * INTO r FROM public.production_payout_account_routes WHERE (environment,brand_id,route_version)=('production','fwd',o.route_version);
 IF NOT FOUND THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
 SELECT * INTO h FROM public.financial_holds WHERE (environment,brand_id,id)=('production','fwd',o.hold_id) FOR UPDATE;
 IF NOT FOUND OR h.status<>'reserved' THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
 -- The quoted network amount is a cap. Return its unused portion at the
 -- immutable quote rate using the same integer rounding as the quote.
 IF p_confirm THEN
  refund_usd:=o.network_fee_usd-public.round_production_ratio(o.network_fee_usd::numeric*p_fee,o.network_fee_estimate)::bigint;
 END IF;
 PERFORM id FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd' AND currency='USD'
 AND (id=h.account_id OR (purpose IN ('fee','fx_clearing') AND owner_id IS NULL AND service_id IS NULL)) ORDER BY id FOR UPDATE;
 UPDATE public.ledger_accounts SET reserved=reserved-h.amount WHERE (environment,brand_id,id)=('production','fwd',h.account_id) AND reserved>=h.amount;
 IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
 UPDATE public.usage_buckets SET reserved=reserved-h.quota_usd_amount,consumed=consumed+CASE WHEN p_confirm THEN h.quota_usd_amount-refund_usd ELSE 0 END
 WHERE (environment,brand_id,user_id,kind,month)=('production','fwd',h.user_id,h.quota_kind,h.quota_month) AND reserved>=h.quota_usd_amount;
 IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
 PERFORM asset FROM public.treasury_payout_inventory WHERE environment='production' AND brand_id='fwd' AND network='TRON'
 AND asset IN (o.payout_contract,'TRX') ORDER BY asset FOR UPDATE;
 UPDATE public.treasury_payout_inventory SET held=held-o.payout_native,
  available=available+CASE WHEN p_confirm THEN 0 ELSE o.payout_native END,
  delivered=delivered+CASE WHEN p_confirm THEN o.payout_native ELSE 0 END
 WHERE (environment,brand_id,asset,network)=('production','fwd',o.payout_contract,'TRON') AND held>=o.payout_native;
 IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
 UPDATE public.treasury_payout_inventory SET held=held-o.network_fee_estimate,available=available+o.network_fee_estimate-p_fee,delivered=delivered+p_fee
 WHERE (environment,brand_id,asset,network)=('production','fwd','TRX','TRON') AND held>=o.network_fee_estimate;
 IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
 IF p_confirm THEN
  SELECT id INTO fee_acct FROM public.ledger_accounts WHERE (environment,brand_id,purpose,currency)=('production','fwd','fee','USD') AND owner_id IS NULL AND service_id IS NULL;
  SELECT id INTO clearing FROM public.ledger_accounts WHERE (environment,brand_id,purpose,currency)=('production','fwd','fx_clearing','USD') AND owner_id IS NULL AND service_id IS NULL;
  IF fee_acct IS NULL OR clearing IS NULL THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'journal') ON CONFLICT DO NOTHING;
  IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
  INSERT INTO public.journals(environment,brand_id,kind,reference) VALUES ('production','fwd','treasury_withdrawal',p_reference) RETURNING id INTO j;
  INSERT INTO public.ledger_entries VALUES ('production','fwd',j,1,h.account_id,'USD','debit',o.gross-refund_usd),
   ('production','fwd',j,2,clearing,'USD','credit',o.gross-o.fee-refund_usd);
  IF o.fee>0 THEN INSERT INTO public.ledger_entries VALUES ('production','fwd',j,3,fee_acct,'USD','credit',o.fee); END IF;
  UPDATE public.journals SET posted=true WHERE (environment,brand_id,id)=('production','fwd',j);
 END IF;
 IF p_confirm OR p_fee>0 THEN
  INSERT INTO public.treasury_native_journals(environment,brand_id,source,external_reference,liability_journal)
  VALUES ('production','fwd','crypto','tron-payout:'||p_hash,j) RETURNING id INTO n;
  IF p_confirm THEN
   INSERT INTO public.treasury_native_entries VALUES
    ('production','fwd',n,line_no,r.asset_clearing,o.payout_contract,'TRON',6,'debit',o.payout_native),
    ('production','fwd',n,line_no+1,r.asset_custody,o.payout_contract,'TRON',6,'credit',o.payout_native);
   line_no:=line_no+2;
  END IF;
  IF p_fee>0 THEN
   INSERT INTO public.treasury_native_entries VALUES
    ('production','fwd',n,line_no,r.gas_expense,'TRX','TRON',6,'debit',p_fee),
    ('production','fwd',n,line_no+1,r.gas_custody,'TRX','TRON',6,'credit',p_fee);
  END IF;
 END IF;
 UPDATE public.financial_holds SET status=CASE WHEN p_confirm THEN 'captured' ELSE 'released' END,captured_journal=j
 WHERE (environment,brand_id,id)=('production','fwd',h.id);
 UPDATE public.treasury_payouts SET status=CASE WHEN p_confirm THEN 'confirmed' ELSE 'failed_final' END,
 tx_hash=p_hash,network_fee_actual=p_fee,reference=CASE WHEN p_confirm THEN p_reference ELSE NULL END
 WHERE (environment,brand_id,id)=('production','fwd',p_id);
 INSERT INTO public.production_wallet_payout_results(environment,brand_id,payout_id,observer,confirmed,tx_hash,native_fee,evidence_ref,journal_id)
 VALUES ('production','fwd',p_id,actor,p_confirm,p_hash,p_fee,p_evidence,j);
 INSERT INTO public.treasury_payout_audit(environment,brand_id,payout_id,actor_id,action,at)
 VALUES ('production','fwd',p_id,actor,CASE WHEN p_confirm THEN 'confirmed' ELSE 'failed_final' END,clock_timestamp());
 IF j IS NOT NULL THEN
  INSERT INTO public.financial_outbox(environment,brand_id,journal_id,event_type,payload)
  VALUES ('production','fwd',j,'withdrawal.confirmed',jsonb_build_object('id',p_id,'reference',p_reference));
 END IF;
 SET CONSTRAINTS public.journal_commit_guard,public.treasury_native_journal_balanced,public.treasury_native_entry_balanced IMMEDIATE;
 SET CONSTRAINTS public.journal_commit_guard,public.treasury_native_journal_balanced,public.treasury_native_entry_balanced DEFERRED;
 RETURN jsonb_build_object('id',p_id,'status',CASE WHEN p_confirm THEN 'confirmed' ELSE 'failed_final' END,'journal',j);
END;
$$;
CREATE FUNCTION public.read_production_wallet_payout_queue(p_token text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE v_actor uuid; can_begin boolean; can_decide boolean; items jsonb;
BEGIN
 BEGIN
  v_actor:=public.production_settlement_actor(p_token,'executor');
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM<>'treasury_restricted' THEN RAISE; END IF;
  v_actor:=public.production_settlement_actor(p_token,'evidence');
 END;
 SELECT EXISTS(SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',v_actor,'executor')),
 EXISTS(SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',v_actor,'evidence'))
 INTO can_begin,can_decide;
 SELECT coalesce(jsonb_agg(q.item ORDER BY q.at),'[]'::jsonb) INTO items FROM (
  SELECT o.quote_at at,jsonb_build_object('id',o.id,'status',o.status,'destination',o.destination,
   'source',o.source_wallet,'contract',o.payout_contract,'nativeAmount',o.payout_native::text,
   'maxNativeFee',o.network_fee_estimate::text,'canBegin',can_begin AND o.status='reserved',
   'canDecide',can_decide AND o.executor IS NOT NULL AND o.executor<>v_actor) item
  FROM public.treasury_payouts o WHERE o.environment='production' AND o.brand_id='fwd'
   AND o.status IN ('reserved','submitting','submitted','unknown') AND o.payout_native IS NOT NULL
  ORDER BY o.quote_at LIMIT 100
 ) q;
 RETURN jsonb_build_object('items',items);
END;
$$;
REVOKE ALL ON FUNCTION public.read_production_wallet_payout_queue(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.begin_production_wallet_payout(text,uuid),
 public.decide_production_wallet_payout(text,uuid,boolean,text,numeric,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.production_settlement_actor(text,text) TO fwd_treasury_executor;
GRANT CREATE ON SCHEMA public TO fwd_treasury_executor;
ALTER FUNCTION public.read_production_wallet_payout_queue(text) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.begin_production_wallet_payout(text,uuid) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.decide_production_wallet_payout(text,uuid,boolean,text,numeric,text,text) OWNER TO fwd_treasury_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_treasury_executor;
GRANT EXECUTE ON FUNCTION public.read_production_wallet_payout_queue(text),public.begin_production_wallet_payout(text,uuid),
 public.decide_production_wallet_payout(text,uuid,boolean,text,numeric,text,text) TO fwd_treasury_review_runtime;
COMMIT;
