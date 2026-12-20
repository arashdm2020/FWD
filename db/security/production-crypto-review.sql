-- Manual chain attestations require an independent evidence operator and reviewer.
-- No RPC observation is fabricated. Provision the evidence role only to operators
-- who independently verify finalized TRON transfer events against a trusted node.
BEGIN;
CREATE TABLE public.production_crypto_attestations (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,network text NOT NULL,
 txid text NOT NULL,event_index integer NOT NULL,proof_ref text NOT NULL CHECK(proof_ref ~ '^[A-Za-z0-9._:-]{1,100}$'),
 PRIMARY KEY(environment,brand_id,network,txid,event_index),
 FOREIGN KEY(environment,brand_id,network,txid,event_index) REFERENCES public.treasury_chain_events
);
CREATE TRIGGER crypto_attestation_immutable BEFORE UPDATE OR DELETE ON public.production_crypto_attestations
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
GRANT SELECT,INSERT ON public.production_crypto_attestations,public.treasury_chain_events,public.treasury_crypto_reviews TO fwd_treasury_executor;
GRANT SELECT ON public.treasury_treasury_roles TO fwd_treasury_executor;

CREATE TABLE public.production_crypto_decision_audit (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,order_id uuid NOT NULL,attempt integer NOT NULL,
 reviewer uuid NOT NULL,approved boolean NOT NULL,reason text NOT NULL,recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,order_id,attempt),
 FOREIGN KEY(environment,brand_id,order_id,attempt) REFERENCES public.treasury_crypto_reviews,
 FOREIGN KEY(environment,brand_id,reviewer) REFERENCES public.users
);
CREATE TRIGGER crypto_decision_audit_immutable BEFORE UPDATE OR DELETE ON public.production_crypto_decision_audit
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
GRANT SELECT,INSERT ON public.production_crypto_decision_audit TO fwd_treasury_executor;
CREATE FUNCTION public.attest_production_crypto_event(p_token text,p_txid text,p_index integer,p_contract text,
 p_destination text,p_amount numeric,p_block_time timestamptz,p_proof text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; e public.treasury_chain_events%ROWTYPE; proof text;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',actor,'evidence'))
 THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 IF p_txid IS NULL OR p_txid !~ '^[0-9a-f]{64}$' OR p_index IS NULL OR p_index<0
 OR p_contract IS NULL OR p_contract !~ '^41[0-9a-f]{40}$' OR p_destination IS NULL OR p_destination !~ '^41[0-9a-f]{40}$'
 OR p_amount IS NULL OR p_amount<=0 OR p_amount<>trunc(p_amount) OR p_amount>=1e30
 OR p_block_time IS NULL OR p_block_time>clock_timestamp() OR p_proof IS NULL OR p_proof !~ '^[A-Za-z0-9._:-]{1,100}$'
 THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:tron:event:'||p_txid||':'||p_index,0));
 SELECT * INTO e FROM public.treasury_chain_events WHERE (environment,brand_id,network,txid,event_index)=('production','fwd','TRON',p_txid,p_index);
 IF FOUND THEN
  SELECT proof_ref INTO proof FROM public.production_crypto_attestations WHERE (environment,brand_id,network,txid,event_index)=('production','fwd','TRON',p_txid,p_index);
  IF (e.asset_contract,e.beneficiary,e.native_amount,e.observed_at,e.observer_id,proof)
  IS DISTINCT FROM (p_contract,p_destination,p_amount,p_block_time,actor,p_proof)
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN;
 END IF;
 INSERT INTO public.treasury_chain_events VALUES ('production','fwd','TRON',p_txid,p_index,p_contract,p_destination,p_amount,true,true,actor,p_block_time);
 INSERT INTO public.production_crypto_attestations VALUES ('production','fwd','TRON',p_txid,p_index,p_proof);
END;
$$;

CREATE FUNCTION public.decide_production_crypto_deposit(p_token text,p_order uuid,p_approve boolean,p_index integer,p_reason text,p_reference text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; o public.treasury_crypto_orders%ROWTYPE; c public.treasury_crypto_claims%ROWTYPE;
 e public.treasury_chain_events%ROWTYPE; p public.production_crypto_route_policies%ROWTYPE;
 prior public.treasury_crypto_reviews%ROWTYPE; custody uuid; clearing uuid; wallet uuid; usd_clear uuid;
 lj uuid; nj uuid; whole numeric; rem numeric;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF p_order IS NULL OR p_approve IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300
 OR p_reference IS NULL OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
 OR (p_approve AND (p_index IS NULL OR p_index<0)) OR (NOT p_approve AND p_index IS NOT NULL)
 THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='22023'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',actor,'reviewer'))
 THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 SELECT * INTO o FROM public.treasury_crypto_orders WHERE (environment,brand_id,id)=('production','fwd',p_order);
 IF NOT FOUND OR o.buyer_id=actor THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 PERFORM id FROM public.users WHERE environment='production' AND brand_id='fwd' AND id IN (actor,o.buyer_id) ORDER BY id FOR UPDATE;
 PERFORM user_id FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',o.buyer_id) FOR SHARE;
 IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND user_id=actor
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp())
 THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',actor,'reviewer'))
 THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 SELECT * INTO c FROM public.treasury_crypto_claims WHERE (environment,brand_id,order_id)=('production','fwd',p_order) ORDER BY attempt DESC LIMIT 1;
 IF NOT FOUND THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='P0001'; END IF;
 SELECT * INTO prior FROM public.treasury_crypto_reviews WHERE (environment,brand_id,order_id,attempt)=('production','fwd',p_order,c.attempt);
 IF FOUND THEN
  IF prior.reviewer_id<>actor OR (prior.journal_id IS NOT NULL)<>p_approve
   OR NOT EXISTS (SELECT 1 FROM public.production_crypto_decision_audit WHERE
    (environment,brand_id,order_id,attempt,reviewer,approved,reason)=('production','fwd',p_order,c.attempt,actor,p_approve,btrim(p_reason)))
   OR (p_approve AND prior.event_index IS DISTINCT FROM p_index)
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN jsonb_build_object('orderId',p_order,'status',CASE WHEN p_approve THEN 'credited' ELSE 'rejected' END,'journalId',prior.journal_id);
 END IF;
 IF NOT p_approve THEN
  INSERT INTO public.treasury_crypto_reviews(environment,brand_id,order_id,reviewer_id,reviewed_at,reason,attempt)
  VALUES ('production','fwd',p_order,actor,clock_timestamp(),btrim(p_reason),c.attempt);
  INSERT INTO public.production_crypto_decision_audit(environment,brand_id,order_id,attempt,reviewer,approved,reason)
  VALUES ('production','fwd',p_order,c.attempt,actor,false,btrim(p_reason));
  RETURN jsonb_build_object('orderId',p_order,'status','rejected');
 END IF;
 SELECT * INTO e FROM public.treasury_chain_events WHERE (environment,brand_id,network,txid,event_index)=('production','fwd','TRON',c.txid,p_index);
 IF NOT FOUND OR e.observer_id IN (actor,o.buyer_id) OR NOT e.executed OR NOT e.finalized OR e.asset_contract<>o.asset_contract
 OR e.beneficiary<>o.destination OR e.native_amount<>o.native_amount OR e.observed_at<o.quoted_at OR e.observed_at>=o.expires_at
 OR NOT EXISTS (SELECT 1 FROM public.production_crypto_attestations WHERE (environment,brand_id,network,txid,event_index)=('production','fwd','TRON',c.txid,p_index))
 THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='P0001'; END IF;
 SELECT * INTO p FROM public.production_crypto_route_policies WHERE (environment,brand_id,version)=('production','fwd',o.quote_version);
 IF NOT FOUND OR NOT p.enabled OR p.contract<>o.asset_contract OR o.quoted_at<p.starts_at OR o.expires_at>p.expires_at OR o.usd>p.max_usd
 THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
 whole:=div(o.native_amount*p.usd_numerator::numeric,p.native_denominator);rem:=mod(o.native_amount*p.usd_numerator::numeric,p.native_denominator);
 IF o.usd<>(whole+CASE WHEN 2*rem>p.native_denominator OR (2*rem=p.native_denominator AND mod(whole,2)=1) THEN 1 ELSE 0 END)
 THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='P0001'; END IF;
 SELECT id INTO custody FROM public.treasury_native_accounts WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)
 =('production','fwd',p.custody_account,o.asset_contract,'TRON',6,'custody');
 SELECT id INTO clearing FROM public.treasury_native_accounts WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)
 =('production','fwd',p.clearing_account,o.asset_contract,'TRON',6,'fx_clearing');
 IF custody IS NULL OR clearing IS NULL OR NOT EXISTS (SELECT 1 FROM public.wallets WHERE
 (environment,brand_id,user_id)=('production','fwd',o.buyer_id) AND enabled AND NOT admin_risk_blocked)
 THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 PERFORM id FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd' AND currency='USD' AND service_id IS NULL
 AND ((purpose='wallet' AND owner_id=o.buyer_id) OR (purpose='fx_clearing' AND owner_id IS NULL)) ORDER BY id FOR UPDATE;
 SELECT id INTO wallet FROM public.ledger_accounts WHERE (environment,brand_id,currency,purpose,owner_id)=('production','fwd','USD','wallet',o.buyer_id) AND service_id IS NULL;
 SELECT id INTO usd_clear FROM public.ledger_accounts WHERE (environment,brand_id,currency,purpose)=('production','fwd','USD','fx_clearing') AND owner_id IS NULL AND service_id IS NULL;
 IF wallet IS NULL OR usd_clear IS NULL THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
 INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'journal') ON CONFLICT DO NOTHING;
 IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
 INSERT INTO public.journals(environment,brand_id,kind,reference) VALUES ('production','fwd','treasury_deposit',p_reference) RETURNING id INTO lj;
 INSERT INTO public.ledger_entries VALUES ('production','fwd',lj,1,usd_clear,'USD','debit',o.usd),('production','fwd',lj,2,wallet,'USD','credit',o.usd);
 UPDATE public.journals SET posted=true WHERE (environment,brand_id,id)=('production','fwd',lj);
 INSERT INTO public.treasury_native_journals(environment,brand_id,source,external_reference,liability_journal)
 VALUES ('production','fwd','crypto',c.txid||':'||p_index,lj) RETURNING id INTO nj;
 INSERT INTO public.treasury_native_entries VALUES
 ('production','fwd',nj,1,custody,o.asset_contract,'TRON',6,'debit',o.native_amount),
 ('production','fwd',nj,2,clearing,o.asset_contract,'TRON',6,'credit',o.native_amount);
 INSERT INTO public.treasury_crypto_reviews(environment,brand_id,order_id,reviewer_id,reviewed_at,network,txid,event_index,journal_id,attempt)
 VALUES ('production','fwd',p_order,actor,clock_timestamp(),'TRON',c.txid,p_index,lj,c.attempt);
 INSERT INTO public.production_crypto_decision_audit(environment,brand_id,order_id,attempt,reviewer,approved,reason)
 VALUES ('production','fwd',p_order,c.attempt,actor,true,btrim(p_reason));
 INSERT INTO public.financial_outbox(environment,brand_id,journal_id,event_type,payload)
 VALUES ('production','fwd',lj,'deposit.credited',jsonb_build_object('orderId',p_order,'reference',p_reference));
 SET CONSTRAINTS public.treasury_native_journal_balanced,public.treasury_native_entry_balanced,public.journal_commit_guard IMMEDIATE;
 SET CONSTRAINTS public.treasury_native_journal_balanced,public.treasury_native_entry_balanced,public.journal_commit_guard DEFERRED;
 RETURN jsonb_build_object('orderId',p_order,'status','credited','journalId',lj);
END;
$$;
CREATE FUNCTION public.read_production_crypto_review_queue(p_token text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id)=('production','fwd',actor)
 AND role IN ('evidence','reviewer')) THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 RETURN jsonb_build_object('canAttest',EXISTS(SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',actor,'evidence')),
 'canReview',EXISTS(SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',actor,'reviewer')),
 'items',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.quoted_at DESC),'[]'::jsonb) FROM
 (SELECT o.id,o.native_amount::text,o.usd::text,o.asset_contract,o.destination,o.quoted_at,o.expires_at,c.txid,c.attempt,
   r.reviewed_at,r.reason,r.journal_id FROM public.treasury_crypto_orders o
 JOIN public.treasury_crypto_claims c ON (c.environment,c.brand_id,c.order_id)=(o.environment,o.brand_id,o.id)
 LEFT JOIN public.treasury_crypto_reviews r ON (r.environment,r.brand_id,r.order_id,r.attempt)=(c.environment,c.brand_id,c.order_id,c.attempt)
 WHERE o.environment='production' AND o.brand_id='fwd' ORDER BY o.quoted_at DESC LIMIT 100) x));
END;
$$;
REVOKE ALL ON FUNCTION public.read_production_crypto_review_queue(text) FROM PUBLIC,fwd_runtime;
REVOKE ALL ON FUNCTION public.attest_production_crypto_event(text,text,integer,text,text,numeric,timestamptz,text),
 public.decide_production_crypto_deposit(text,uuid,boolean,integer,text,text) FROM PUBLIC,fwd_runtime;
GRANT CREATE ON SCHEMA public TO fwd_treasury_executor;
ALTER FUNCTION public.read_production_crypto_review_queue(text) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.attest_production_crypto_event(text,text,integer,text,text,numeric,timestamptz,text) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.decide_production_crypto_deposit(text,uuid,boolean,integer,text,text) OWNER TO fwd_treasury_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_treasury_executor;
GRANT EXECUTE ON FUNCTION public.read_production_crypto_review_queue(text),public.attest_production_crypto_event(text,text,integer,text,text,numeric,timestamptz,text),
 public.decide_production_crypto_deposit(text,uuid,boolean,integer,text,text) TO fwd_treasury_review_runtime;
COMMIT;
