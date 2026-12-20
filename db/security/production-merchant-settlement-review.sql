-- Manual bank settlement. A recorded intent permits one external attempt.
-- An unknown outcome remains held until independently evidenced.
BEGIN;
ALTER TABLE public.merchant_settlements DROP CONSTRAINT merchant_settlements_status_check;
ALTER TABLE public.merchant_settlements ADD CHECK(status IN ('held','cancelled','completed','failed_final'));
CREATE TABLE public.production_merchant_bank_routes (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,service_id uuid NOT NULL,
 currency text NOT NULL CHECK(currency IN ('USD','EUR')),version integer NOT NULL CHECK(version>0),
 destination_ref text NOT NULL CHECK(destination_ref ~ '^[A-Za-z0-9._:-]{1,100}$'),
 custody_account uuid NOT NULL,clearing_account uuid NOT NULL,
 enabled boolean NOT NULL,approval_ref text NOT NULL CHECK(approval_ref ~ '^[A-Za-z0-9._:-]{1,100}$'),
 PRIMARY KEY(environment,brand_id,service_id,currency,version),
 FOREIGN KEY(environment,brand_id,service_id) REFERENCES public.merchant_services,
 FOREIGN KEY(environment,brand_id,custody_account) REFERENCES public.treasury_native_accounts,
 FOREIGN KEY(environment,brand_id,clearing_account) REFERENCES public.treasury_native_accounts
);
CREATE TRIGGER merchant_bank_route_immutable BEFORE UPDATE OR DELETE ON public.production_merchant_bank_routes
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TRIGGER merchant_intent_immutable BEFORE UPDATE OR DELETE ON public.production_merchant_settlement_intents
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
ALTER TABLE public.production_merchant_settlement_intents ADD COLUMN route_version integer NOT NULL DEFAULT 1;
CREATE TABLE public.production_merchant_settlement_results (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,service_id uuid NOT NULL,settlement_id uuid NOT NULL,
 observer uuid NOT NULL,result text NOT NULL CHECK(result IN ('confirmed','failed_final')),
 evidence_ref text NOT NULL CHECK(evidence_ref ~ '^[A-Za-z0-9._:-]{1,100}$'),journal_id uuid,
 recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,service_id,settlement_id),UNIQUE(environment,brand_id,evidence_ref),
 FOREIGN KEY(environment,brand_id,service_id,settlement_id) REFERENCES public.production_merchant_settlement_intents,
 FOREIGN KEY(environment,brand_id,observer) REFERENCES public.users,
 FOREIGN KEY(environment,brand_id,journal_id) REFERENCES public.journals,
 CHECK((result='confirmed')=(journal_id IS NOT NULL))
);
CREATE TRIGGER merchant_result_immutable BEFORE UPDATE OR DELETE ON public.production_merchant_settlement_results
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
REVOKE ALL ON public.production_merchant_bank_routes,public.production_merchant_settlement_results FROM PUBLIC,fwd_runtime;
GRANT SELECT ON public.production_merchant_bank_routes,public.production_merchant_settlement_results,public.treasury_treasury_roles,
 public.sessions,public.treasury_native_accounts,public.treasury_native_balances,public.ledger_accounts TO fwd_merchant_executor;
GRANT INSERT ON public.production_merchant_settlement_intents,public.production_merchant_settlement_results,
 public.treasury_native_journals,public.treasury_native_entries,public.financial_outbox TO fwd_merchant_executor;
GRANT SELECT ON public.treasury_native_journals,public.treasury_native_entries TO fwd_merchant_executor;
-- PostgreSQL requires column privileges to be granted separately.
GRANT INSERT(environment,brand_id,kind,reference) ON public.journals TO fwd_merchant_executor;
GRANT UPDATE(posted) ON public.journals TO fwd_merchant_executor;
CREATE FUNCTION public.production_settlement_actor(p_token text,p_role text) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',actor,p_role))
 THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 RETURN actor;
END;
$$;
REVOKE ALL ON FUNCTION public.production_settlement_actor(text,text) FROM PUBLIC;
CREATE FUNCTION public.begin_production_merchant_settlement(p_token text,p_service uuid,p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; s public.merchant_settlements%ROWTYPE; r public.production_merchant_bank_routes%ROWTYPE;
 i public.production_merchant_settlement_intents%ROWTYPE; custody numeric; outstanding numeric; fresh boolean:=false;
BEGIN
 actor:=public.production_settlement_actor(p_token,'executor');
 IF p_service IS NULL OR p_id IS NULL THEN RAISE EXCEPTION 'invalid_settlement' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:'||p_service::text,0));
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:bank-liquidity',0));
 SELECT * INTO s FROM public.merchant_settlements WHERE (environment,brand_id,service_id,id)=('production','fwd',p_service,p_id) FOR UPDATE;
 IF NOT FOUND OR s.status<>'held' THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 SELECT * INTO i FROM public.production_merchant_settlement_intents WHERE (environment,brand_id,service_id,settlement_id)=('production','fwd',p_service,p_id);
 IF FOUND THEN
  IF i.actor<>actor THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
  SELECT * INTO r FROM public.production_merchant_bank_routes WHERE (environment,brand_id,service_id,currency,version)=
   ('production','fwd',p_service,s.currency,i.route_version);
 ELSE
  IF NOT EXISTS (SELECT 1 FROM public.merchant_services WHERE (environment,brand_id,id)=('production','fwd',p_service)
    AND enabled AND settlement_route='manual_treasury')
  THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  SELECT * INTO r FROM public.production_merchant_bank_routes WHERE (environment,brand_id,service_id,currency)=
   ('production','fwd',p_service,s.currency) ORDER BY version DESC LIMIT 1;
  IF NOT FOUND OR NOT r.enabled OR NOT EXISTS (SELECT 1 FROM public.treasury_native_accounts
    WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)=('production','fwd',r.custody_account,s.currency,'bank',6,'custody'))
   OR NOT EXISTS (SELECT 1 FROM public.treasury_native_accounts WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)=
    ('production','fwd',r.clearing_account,s.currency,'bank',6,'fx_clearing'))
  THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  SELECT balance INTO custody FROM public.treasury_native_balances WHERE (environment,brand_id,id)=('production','fwd',r.custody_account);
  SELECT coalesce(sum(t.gross-t.fee),0) INTO outstanding
  FROM public.production_merchant_settlement_intents x JOIN public.merchant_settlements t
   ON (t.environment,t.brand_id,t.service_id,t.id)=(x.environment,x.brand_id,x.service_id,x.settlement_id)
   JOIN public.production_merchant_bank_routes b ON (b.environment,b.brand_id,b.service_id,b.currency,b.version)=
    (x.environment,x.brand_id,x.service_id,t.currency,x.route_version)
  WHERE x.environment='production' AND x.brand_id='fwd' AND b.custody_account=r.custody_account AND t.status='held';
  IF custody IS NULL OR custody<outstanding+(s.gross-s.fee) THEN RAISE EXCEPTION 'insufficient_liquidity' USING ERRCODE='P0001'; END IF;
  fresh:=true;
  INSERT INTO public.production_merchant_settlement_intents(environment,brand_id,service_id,settlement_id,actor,route_version)
   VALUES ('production','fwd',p_service,p_id,actor,r.version);
  INSERT INTO public.merchant_audit(environment,brand_id,service_id,actor,action,subject)
   VALUES ('production','fwd',p_service,actor::text,'settlement.intent',p_id::text);
 END IF;
 RETURN jsonb_build_object('id',p_id,'status','awaiting_evidence','destinationRef',r.destination_ref,'currency',s.currency,
 'netUnits',(s.gross-s.fee)::text,'newIntent',fresh,'retryExternal',false);
END;
$$;
CREATE FUNCTION public.decide_production_merchant_settlement(p_token text,p_service uuid,p_id uuid,p_confirm boolean,p_evidence text,p_reference text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; s public.merchant_settlements%ROWTYPE; i public.production_merchant_settlement_intents%ROWTYPE;
 r public.production_merchant_bank_routes%ROWTYPE; prior public.production_merchant_settlement_results%ROWTYPE;
 a uuid; fee_acct uuid; clearing uuid; j uuid; n uuid; outcome text;
BEGIN
 actor:=public.production_settlement_actor(p_token,'evidence');
 IF p_service IS NULL OR p_id IS NULL OR p_confirm IS NULL OR p_evidence IS NULL OR p_evidence !~ '^[A-Za-z0-9._:-]{1,100}$'
 OR p_reference IS NULL OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
 THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:'||p_service::text,0));
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:bank-liquidity',0));
 SELECT * INTO s FROM public.merchant_settlements WHERE (environment,brand_id,service_id,id)=('production','fwd',p_service,p_id) FOR UPDATE;
 SELECT * INTO i FROM public.production_merchant_settlement_intents WHERE (environment,brand_id,service_id,settlement_id)=('production','fwd',p_service,p_id);
 IF s.id IS NULL OR i.actor IS NULL OR i.actor=actor THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 outcome:=CASE WHEN p_confirm THEN 'confirmed' ELSE 'failed_final' END;
 SELECT * INTO prior FROM public.production_merchant_settlement_results WHERE (environment,brand_id,service_id,settlement_id)=('production','fwd',p_service,p_id);
 IF FOUND THEN
  IF (prior.observer,prior.result,prior.evidence_ref) IS DISTINCT FROM (actor,outcome,p_evidence) THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN jsonb_build_object('id',p_id,'status',prior.result,'journal',prior.journal_id);
 END IF;
 IF s.status<>'held' THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 SELECT * INTO r FROM public.production_merchant_bank_routes WHERE (environment,brand_id,service_id,currency,version)=
  ('production','fwd',p_service,s.currency,i.route_version);
 PERFORM id FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd' AND currency=s.currency
 AND ((purpose='merchant' AND service_id=p_service) OR (purpose IN ('fee','fx_clearing') AND service_id IS NULL AND owner_id IS NULL))
 ORDER BY id FOR UPDATE;
 SELECT id INTO a FROM public.ledger_accounts WHERE (environment,brand_id,service_id,purpose,currency)=('production','fwd',p_service,'merchant',s.currency);
 UPDATE public.ledger_accounts SET reserved=reserved-s.gross WHERE (environment,brand_id,id)=('production','fwd',a) AND reserved>=s.gross;
 IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
 IF p_confirm THEN
  SELECT id INTO fee_acct FROM public.ledger_accounts WHERE (environment,brand_id,purpose,currency)=('production','fwd','fee',s.currency) AND owner_id IS NULL AND service_id IS NULL;
  SELECT id INTO clearing FROM public.ledger_accounts WHERE (environment,brand_id,purpose,currency)=('production','fwd','fx_clearing',s.currency) AND owner_id IS NULL AND service_id IS NULL;
  IF fee_acct IS NULL OR clearing IS NULL OR r.custody_account IS NULL THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'journal') ON CONFLICT DO NOTHING;
  IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
  INSERT INTO public.journals(environment,brand_id,kind,reference) VALUES ('production','fwd','treasury_withdrawal',p_reference) RETURNING id INTO j;
  INSERT INTO public.ledger_entries VALUES ('production','fwd',j,1,a,s.currency,'debit',s.gross),
   ('production','fwd',j,2,clearing,s.currency,'credit',s.gross-s.fee);
  IF s.fee>0 THEN INSERT INTO public.ledger_entries VALUES ('production','fwd',j,3,fee_acct,s.currency,'credit',s.fee); END IF;
  UPDATE public.journals SET posted=true WHERE (environment,brand_id,id)=('production','fwd',j);
  INSERT INTO public.treasury_native_journals(environment,brand_id,source,external_reference,liability_journal)
   VALUES ('production','fwd','processor','merchant-bank:'||p_evidence,j) RETURNING id INTO n;
  INSERT INTO public.treasury_native_entries VALUES
   ('production','fwd',n,1,r.clearing_account,s.currency,'bank',6,'debit',s.gross-s.fee),
   ('production','fwd',n,2,r.custody_account,s.currency,'bank',6,'credit',s.gross-s.fee);
  INSERT INTO public.financial_outbox(environment,brand_id,journal_id,event_type,payload)
   VALUES ('production','fwd',j,'merchant.settlement.completed',jsonb_build_object('id',p_id));
 END IF;
 UPDATE public.merchant_settlements SET status=CASE WHEN p_confirm THEN 'completed' ELSE 'failed_final' END
 WHERE (environment,brand_id,service_id,id)=('production','fwd',p_service,p_id);
 INSERT INTO public.production_merchant_settlement_results(environment,brand_id,service_id,settlement_id,observer,result,evidence_ref,journal_id)
 VALUES ('production','fwd',p_service,p_id,actor,outcome,p_evidence,j);
 IF NOT p_confirm THEN
  INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'voucher_event') ON CONFLICT DO NOTHING;
  IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
 END IF;
 INSERT INTO public.merchant_events(environment,brand_id,service_id,aggregate_id,state_version,event_type,reference,payload,occurred_at,causation_id)
 VALUES ('production','fwd',p_service,'settlement/'||p_id::text,2,'settlement.'||outcome,p_reference,
 jsonb_build_object('settlementId',p_id,'status',outcome,'reference',p_reference),clock_timestamp(),p_id::text);
 INSERT INTO public.merchant_audit(environment,brand_id,service_id,actor,action,subject)
 VALUES ('production','fwd',p_service,actor::text,'settlement.'||outcome,p_id::text);
 SET CONSTRAINTS public.merchant_account_reserve,public.merchant_settlement_reserve,public.journal_commit_guard,
  public.treasury_native_journal_balanced,public.treasury_native_entry_balanced IMMEDIATE;
 SET CONSTRAINTS public.merchant_account_reserve,public.merchant_settlement_reserve,public.journal_commit_guard,
  public.treasury_native_journal_balanced,public.treasury_native_entry_balanced DEFERRED;
 RETURN jsonb_build_object('id',p_id,'status',outcome,'journal',j);
END;
$$;
CREATE FUNCTION public.read_production_merchant_settlement_queue(p_token text) RETURNS jsonb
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
 SELECT coalesce(jsonb_agg(q.item ORDER BY q.created_at),'[]'::jsonb) INTO items FROM (
  SELECT s.created_at,jsonb_build_object('id',s.id,'serviceId',s.service_id,'currency',s.currency,
   'grossUnits',s.gross::text,'netUnits',(s.gross-s.fee)::text,'intent',i.actor IS NOT NULL,
   'canDecide',can_decide AND i.actor IS NOT NULL AND i.actor<>v_actor) item
  FROM public.merchant_settlements s LEFT JOIN public.production_merchant_settlement_intents i
   ON (s.environment,s.brand_id,s.service_id,s.id)=(i.environment,i.brand_id,i.service_id,i.settlement_id)
  WHERE s.environment='production' AND s.brand_id='fwd' AND s.status='held'
  ORDER BY s.created_at LIMIT 100
 ) q;
 RETURN jsonb_build_object('canBegin',can_begin,'items',items);
END;
$$;
REVOKE ALL ON FUNCTION public.read_production_merchant_settlement_queue(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.begin_production_merchant_settlement(text,uuid,uuid),
 public.decide_production_merchant_settlement(text,uuid,uuid,boolean,text,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_merchant_executor;
ALTER FUNCTION public.production_settlement_actor(text,text) OWNER TO fwd_merchant_executor;
ALTER FUNCTION public.read_production_merchant_settlement_queue(text) OWNER TO fwd_merchant_executor;
ALTER FUNCTION public.begin_production_merchant_settlement(text,uuid,uuid) OWNER TO fwd_merchant_executor;
ALTER FUNCTION public.decide_production_merchant_settlement(text,uuid,uuid,boolean,text,text) OWNER TO fwd_merchant_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_merchant_executor;
GRANT EXECUTE ON FUNCTION public.read_production_merchant_settlement_queue(text),public.begin_production_merchant_settlement(text,uuid,uuid),
 public.decide_production_merchant_settlement(text,uuid,uuid,boolean,text,text) TO fwd_treasury_review_runtime;
COMMIT;
