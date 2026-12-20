-- Real bank evidence and independent operator approval. No simulated
-- observations, seed rates or externally funded opening balances.
BEGIN;
CREATE TABLE public.production_irr_route_policies (
    environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,version integer NOT NULL CHECK(version>0),
    enabled boolean NOT NULL,destination_card text NOT NULL CHECK(destination_card ~ '^[0-9]{16}$'),
    custody_account uuid NOT NULL,clearing_account uuid NOT NULL CHECK(clearing_account<>custody_account),
    rial_per_usd bigint NOT NULL CHECK(rial_per_usd>0),quote_starts timestamptz NOT NULL,quote_until timestamptz NOT NULL CHECK(quote_until>quote_starts),
    max_order_usd bigint NOT NULL CHECK(max_order_usd>0),approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 1 AND 100),
    PRIMARY KEY(environment,brand_id,version),
    FOREIGN KEY(environment,brand_id,custody_account) REFERENCES public.treasury_native_accounts,
    FOREIGN KEY(environment,brand_id,clearing_account) REFERENCES public.treasury_native_accounts
);
CREATE TRIGGER production_irr_policy_immutable BEFORE UPDATE OR DELETE ON public.production_irr_route_policies FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
GRANT SELECT ON public.production_irr_route_policies,public.sessions,public.users,public.wallets,public.treasury_treasury_roles,
  public.treasury_deposit_orders,public.treasury_bank_statement,public.treasury_deposit_reviews,
  public.ledger_accounts,public.journals,public.ledger_entries,public.public_financial_references TO fwd_treasury_executor;
GRANT SELECT (environment,brand_id,order_id,bank_reference) ON public.treasury_manual_card_receipts TO fwd_treasury_executor;
GRANT UPDATE (id) ON public.users TO fwd_treasury_executor;
GRANT UPDATE (enabled) ON public.wallets TO fwd_treasury_executor;
-- The order is immutable; UPDATE privilege is needed only to row lock it.
GRANT UPDATE (id) ON public.treasury_deposit_orders TO fwd_treasury_executor;
GRANT UPDATE (reserved) ON public.ledger_accounts TO fwd_treasury_executor;
GRANT INSERT ON public.treasury_bank_statement,public.treasury_deposit_reviews,public.public_financial_references,
  public.ledger_entries,public.financial_outbox TO fwd_treasury_executor;
GRANT INSERT (environment,brand_id,kind,reference) ON public.journals TO fwd_treasury_executor;
GRANT UPDATE (posted) ON public.journals TO fwd_treasury_executor;

CREATE FUNCTION public.match_production_irr_receipt(
    p_token text,p_order uuid,p_reference text,p_rial bigint,p_destination text,p_bank_time timestamptz,p_reason text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp
AS $$
DECLARE observer uuid; d public.treasury_deposit_orders%ROWTYPE; previous public.treasury_bank_statement%ROWTYPE;
BEGIN
    IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF p_order IS NULL OR p_reference IS NULL OR p_reference !~ '^[A-Z0-9._-]{1,100}$' OR p_rial IS NULL OR p_rial<=0
      OR p_destination IS NULL OR p_destination !~ '^[0-9]{16}$' OR p_bank_time IS NULL OR p_reason IS NULL
      OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300 THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='22023'; END IF;
    SELECT user_id INTO observer FROM public.sessions WHERE environment='production' AND brand_id='fwd'
      AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',observer,'evidence'))
    THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
    SELECT * INTO d FROM public.treasury_deposit_orders WHERE (environment,brand_id,id)=('production','fwd',p_order) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd'
      AND user_id=observer AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp())
    THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',observer,'evidence'))
    THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
    IF observer=d.buyer_id OR p_rial<>d.rial OR p_destination IS DISTINCT FROM d.destination_card
       OR p_bank_time>=d.expires_at
       OR p_bank_time<d.expires_at-interval '15 minutes' OR p_bank_time>clock_timestamp()
       OR NOT EXISTS (SELECT 1 FROM public.treasury_manual_card_receipts c WHERE (c.environment,c.brand_id,c.order_id,c.bank_reference)=('production','fwd',d.id,p_reference))
    THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='P0001'; END IF;
    SELECT * INTO previous FROM public.treasury_bank_statement WHERE (environment,brand_id,evidence_id)=('production','fwd',d.evidence_id);
    IF FOUND THEN
        IF (previous.rial,previous.bank_reference,previous.destination_card,previous.observed_at,previous.observer_id,previous.observation_reason)
          IS DISTINCT FROM (p_rial,p_reference,p_destination,p_bank_time,observer,p_reason)
        THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
        RETURN d.evidence_id;
    END IF;
    IF EXISTS (SELECT 1 FROM public.treasury_deposit_reviews WHERE (environment,brand_id,order_id)=('production','fwd',d.id))
    THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
    INSERT INTO public.treasury_bank_statement (environment,brand_id,evidence_id,rial,observed_at,bank_reference,destination_card,observer_id,observation_reason)
    VALUES ('production','fwd',d.evidence_id,p_rial,p_bank_time,p_reference,p_destination,observer,p_reason);
    RETURN d.evidence_id;
END;
$$;
REVOKE ALL ON FUNCTION public.match_production_irr_receipt(text,uuid,text,bigint,text,timestamptz,text) FROM PUBLIC,fwd_runtime;

CREATE FUNCTION public.decide_production_irr_deposit(
    p_token text,p_order uuid,p_approve boolean,p_reason text,p_reference text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp
AS $$
DECLARE
    reviewer uuid; d public.treasury_deposit_orders%ROWTYPE; b public.treasury_bank_statement%ROWTYPE;
    previous public.treasury_deposit_reviews%ROWTYPE; policy public.production_irr_route_policies%ROWTYPE;
    custody public.treasury_native_accounts%ROWTYPE; clearing public.treasury_native_accounts%ROWTYPE;
    wallet_acct uuid; usd_clearing uuid; liability_journal uuid; native_journal uuid;
    whole numeric; remainder numeric; result jsonb; now_at timestamptz;
BEGIN
    IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF p_order IS NULL OR p_approve IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300
      OR p_reference IS NULL OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
    THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='22023'; END IF;
    SELECT user_id INTO reviewer FROM public.sessions WHERE environment='production' AND brand_id='fwd'
      AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',reviewer,'reviewer'))
    THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
    SELECT * INTO d FROM public.treasury_deposit_orders WHERE (environment,brand_id,id)=('production','fwd',p_order);
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    IF reviewer=d.buyer_id THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
    PERFORM id FROM public.users WHERE environment='production' AND brand_id='fwd' AND id IN (reviewer,d.buyer_id) ORDER BY id FOR UPDATE;
    PERFORM user_id FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',d.buyer_id) FOR SHARE;
    SELECT * INTO d FROM public.treasury_deposit_orders WHERE (environment,brand_id,id)=('production','fwd',p_order) FOR UPDATE;
    now_at:=clock_timestamp();
    IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd'
      AND user_id=reviewer AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>now_at)
    THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',reviewer,'reviewer'))
    THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
    SELECT * INTO previous FROM public.treasury_deposit_reviews WHERE (environment,brand_id,order_id)=('production','fwd',d.id);
    IF FOUND THEN
        IF (previous.journal_id IS NOT NULL)<>p_approve OR previous.reviewer_id<>reviewer OR previous.reason<>p_reason
        THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
        SELECT reference INTO p_reference FROM public.journals WHERE (environment,brand_id,id)=('production','fwd',previous.journal_id);
        RETURN jsonb_build_object('orderId',d.id,'status',CASE WHEN p_approve THEN 'credited' ELSE 'rejected' END,'reference',p_reference);
    END IF;
    IF p_approve THEN
        SELECT * INTO b FROM public.treasury_bank_statement WHERE (environment,brand_id,evidence_id)=('production','fwd',d.evidence_id);
        IF NOT FOUND OR b.observer_id IS NULL OR b.observer_id IN (reviewer,d.buyer_id) OR b.rial<>d.rial OR b.destination_card<>d.destination_card
          OR b.observed_at>=d.expires_at OR b.observed_at<d.expires_at-interval '15 minutes'
          OR NOT EXISTS (SELECT 1 FROM public.treasury_manual_card_receipts WHERE (environment,brand_id,order_id,bank_reference)=('production','fwd',d.id,b.bank_reference))
        THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='P0001'; END IF;
        SELECT * INTO policy FROM public.production_irr_route_policies WHERE (environment,brand_id,version)=('production','fwd',d.policy_version);
        IF NOT FOUND OR NOT policy.enabled OR policy.destination_card<>d.destination_card OR policy.rial_per_usd<>d.rate
          OR d.expires_at-interval '15 minutes'<policy.quote_starts OR d.expires_at>policy.quote_until
          OR d.usd>policy.max_order_usd THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
        whole:=div(d.rial::numeric*1000000,d.rate); remainder:=mod(d.rial::numeric*1000000,d.rate);
        IF d.usd<>(whole+CASE WHEN 2*remainder>d.rate OR (2*remainder=d.rate AND mod(whole,2)=1) THEN 1 ELSE 0 END)::bigint
        THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='P0001'; END IF;
        SELECT * INTO custody FROM public.treasury_native_accounts WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)=('production','fwd',policy.custody_account,'IRR','bank',0,'custody');
        IF NOT FOUND THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
        SELECT * INTO clearing FROM public.treasury_native_accounts WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)=('production','fwd',policy.clearing_account,'IRR','bank',0,'fx_clearing');
        IF NOT FOUND THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
        IF NOT EXISTS (SELECT 1 FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',d.buyer_id) AND enabled AND NOT admin_risk_blocked)
        THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
        PERFORM id FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd' AND currency='USD' AND service_id IS NULL
          AND ((purpose='wallet' AND owner_id=d.buyer_id) OR (purpose='fx_clearing' AND owner_id IS NULL)) ORDER BY id FOR UPDATE;
        SELECT id INTO wallet_acct FROM public.ledger_accounts WHERE (environment,brand_id,currency,purpose,owner_id)=('production','fwd','USD','wallet',d.buyer_id) AND service_id IS NULL;
        SELECT id INTO usd_clearing FROM public.ledger_accounts WHERE (environment,brand_id,currency,purpose)=('production','fwd','USD','fx_clearing') AND owner_id IS NULL AND service_id IS NULL;
        IF wallet_acct IS NULL OR usd_clearing IS NULL THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
        INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'journal') ON CONFLICT DO NOTHING;
        IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
        INSERT INTO public.journals (environment,brand_id,kind,reference) VALUES ('production','fwd','treasury_deposit',p_reference) RETURNING id INTO liability_journal;
        INSERT INTO public.ledger_entries VALUES ('production','fwd',liability_journal,1,usd_clearing,'USD','debit',d.usd),
          ('production','fwd',liability_journal,2,wallet_acct,'USD','credit',d.usd);
        UPDATE public.journals SET posted=true WHERE (environment,brand_id,id)=('production','fwd',liability_journal);
        INSERT INTO public.treasury_native_journals (environment,brand_id,source,external_reference,liability_journal)
          VALUES ('production','fwd','irr_bank',b.bank_reference,liability_journal) RETURNING id INTO native_journal;
        INSERT INTO public.treasury_native_entries VALUES ('production','fwd',native_journal,1,custody.id,'IRR','bank',0,'debit',d.rial),
          ('production','fwd',native_journal,2,clearing.id,'IRR','bank',0,'credit',d.rial);
    ELSE
        p_reference:=NULL;
    END IF;
    INSERT INTO public.treasury_deposit_reviews VALUES ('production','fwd',d.id,reviewer,p_reason,liability_journal,now_at);
    result:=jsonb_build_object('orderId',d.id,'status',CASE WHEN p_approve THEN 'credited' ELSE 'rejected' END,'reference',p_reference);
    IF p_approve THEN
        INSERT INTO public.financial_outbox (environment,brand_id,journal_id,event_type,payload)
          VALUES ('production','fwd',liability_journal,'deposit.credited',result);
    END IF;
    SET CONSTRAINTS public.treasury_native_journal_balanced,public.treasury_native_entry_balanced,public.journal_commit_guard IMMEDIATE;
    SET CONSTRAINTS public.treasury_native_journal_balanced,public.treasury_native_entry_balanced,public.journal_commit_guard DEFERRED;
    RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.decide_production_irr_deposit(text,uuid,boolean,text,text) FROM PUBLIC,fwd_runtime;
GRANT CREATE ON SCHEMA public TO fwd_treasury_executor;
ALTER FUNCTION public.match_production_irr_receipt(text,uuid,text,bigint,text,timestamptz,text) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.decide_production_irr_deposit(text,uuid,boolean,text,text) OWNER TO fwd_treasury_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_treasury_executor;
GRANT EXECUTE ON FUNCTION public.match_production_irr_receipt(text,uuid,text,bigint,text,timestamptz,text),
 public.decide_production_irr_deposit(text,uuid,boolean,text,text) TO fwd_treasury_review_runtime;
COMMIT;
