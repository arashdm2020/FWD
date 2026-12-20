-- Settle a timely accepted expiry request only after restrictions are cleared.
-- No runtime EXECUTE grant. Protective external holds must be integrated
-- before production withdrawal routes or this worker are activated.
BEGIN;
CREATE FUNCTION public.settle_next_wallet_voucher_refund()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp
AS $$
DECLARE
    candidate record; v public.vouchers%ROWTYPE; r public.voucher_refunds%ROWTYPE;
    now_at timestamptz; wallet_acct uuid; liability_acct uuid; new_journal uuid;
    ref text; raw text; outcome jsonb;
BEGIN
    SELECT x.voucher_id,x.beneficiary_id INTO candidate
    FROM public.voucher_refunds x JOIN public.vouchers a ON (x.environment,x.brand_id,x.voucher_id)=(a.environment,a.brand_id,a.id)
    JOIN public.wallets w ON (x.environment,x.brand_id,x.beneficiary_id)=(w.environment,w.brand_id,w.user_id)
    WHERE x.environment='production' AND x.brand_id='fwd' AND x.journal_id IS NULL AND a.state='expired'
      AND w.enabled AND NOT w.admin_risk_blocked AND NOT a.admin_blocked AND NOT a.owner_locked
      AND NOT EXISTS (SELECT 1 FROM public.voucher_offers o WHERE (o.environment,o.brand_id,o.voucher_id)=(a.environment,a.brand_id,a.id)
         AND o.status='open' AND o.deadline>clock_timestamp())
    ORDER BY x.requested_at,x.voucher_id LIMIT 1;
    IF NOT FOUND THEN RETURN NULL; END IF;
    -- Same order as consumer commands, with non-blocking actor acquisition.
    PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',candidate.beneficiary_id) FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN RETURN NULL; END IF;
    PERFORM user_id FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',candidate.beneficiary_id)
      AND enabled AND NOT admin_risk_blocked FOR SHARE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT * INTO v FROM public.vouchers WHERE (environment,brand_id,id)=('production','fwd',candidate.voucher_id) FOR UPDATE;
    IF NOT FOUND OR v.state<>'expired' OR v.owner_locked OR v.admin_blocked OR v.beneficiary_id<>candidate.beneficiary_id
      OR EXISTS (SELECT 1 FROM public.voucher_offers o WHERE (o.environment,o.brand_id,o.voucher_id)=('production','fwd',v.id)
        AND o.status='open' AND o.deadline>clock_timestamp())
    THEN RETURN NULL; END IF;
    SELECT * INTO r FROM public.voucher_refunds WHERE (environment,brand_id,voucher_id)=('production','fwd',v.id) FOR UPDATE;
    IF NOT FOUND OR r.journal_id IS NOT NULL OR r.beneficiary_id<>v.beneficiary_id
       OR r.requested_at<v.expires_at OR r.requested_at>=v.expires_at+interval '168 hours'
    THEN RETURN NULL; END IF;
    now_at:=clock_timestamp();
    PERFORM id FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd' AND currency=v.currency AND service_id IS NULL
      AND ((purpose='wallet' AND owner_id=r.beneficiary_id) OR (purpose='voucher' AND owner_id IS NULL)) ORDER BY id FOR UPDATE;
    SELECT id INTO wallet_acct FROM public.ledger_accounts WHERE (environment,brand_id,currency,purpose,owner_id)=('production','fwd',v.currency,'wallet',r.beneficiary_id) AND service_id IS NULL;
    SELECT id INTO liability_acct FROM public.ledger_accounts WHERE (environment,brand_id,currency,purpose)=('production','fwd',v.currency,'voucher') AND owner_id IS NULL AND service_id IS NULL AND balance>=v.amount;
    IF wallet_acct IS NULL OR liability_acct IS NULL THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
    raw:=upper(replace(gen_random_uuid()::text,'-',''));
    ref:='TR-'||substr(raw,1,8)||'-'||substr(raw,9,3)||'-'||substr(raw,12,2)||'-'||substr(raw,14,5);
    INSERT INTO public.public_financial_references VALUES ('production','fwd',ref,'journal') ON CONFLICT DO NOTHING;
    IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
    UPDATE public.vouchers SET state='refunded',version=version+1 WHERE (environment,brand_id,id)=('production','fwd',v.id);
    INSERT INTO public.journals (environment,brand_id,kind,reference) VALUES ('production','fwd','voucher',ref) RETURNING id INTO new_journal;
    INSERT INTO public.ledger_entries VALUES ('production','fwd',new_journal,1,liability_acct,v.currency,'debit',v.amount),
       ('production','fwd',new_journal,2,wallet_acct,v.currency,'credit',v.amount);
    UPDATE public.journals SET posted=true WHERE (environment,brand_id,id)=('production','fwd',new_journal);
    UPDATE public.voucher_refunds SET journal_id=new_journal
      WHERE (environment,brand_id,voucher_id)=('production','fwd',v.id);
    outcome:=jsonb_build_object('reference',ref,'voucherId',v.id,'status','refunded','fee','0.000000',
      'net',(v.amount::numeric/1000000)::numeric(25,6)::text);
    INSERT INTO public.voucher_events VALUES ('production','fwd',ref,v.id,r.beneficiary_id,NULL,'refund',new_journal,now_at,
      outcome||jsonb_build_object('requestedAt',r.requested_at));
    INSERT INTO public.financial_outbox (environment,brand_id,journal_id,event_type,payload)
      VALUES ('production','fwd',new_journal,'voucher.refund',outcome);
    SET CONSTRAINTS public.voucher_liability_on_voucher,public.voucher_liability_on_control,public.journal_commit_guard IMMEDIATE;
    SET CONSTRAINTS public.voucher_liability_on_voucher,public.voucher_liability_on_control,public.journal_commit_guard DEFERRED;
    RETURN outcome;
END;
$$;
REVOKE ALL ON FUNCTION public.settle_next_wallet_voucher_refund() FROM PUBLIC,fwd_runtime;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.settle_next_wallet_voucher_refund() OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.settle_next_wallet_voucher_refund() TO fwd_voucher_expiry_worker;
COMMIT;
