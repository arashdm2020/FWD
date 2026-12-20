-- Preview-bound voucher transfers; scoped execution only.
BEGIN;
GRANT SELECT,INSERT ON public.voucher_previews,public.voucher_offers,public.voucher_first_use TO fwd_voucher_executor;
GRANT UPDATE (used) ON public.voucher_previews TO fwd_voucher_executor;
GRANT UPDATE (status) ON public.voucher_offers,public.voucher_claims TO fwd_voucher_executor;

-- Internal helper uses rational numerators and denominators. No binary floats
-- or rounded intermediate FX values. It is not executable by runtime.
CREATE FUNCTION public.production_voucher_terms(
    v public.vouchers,p_recipient uuid,p_claim uuid,p_source text,p_now timestamptz
) RETURNS jsonb LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp
AS $$
DECLARE
    prices public.voucher_policies%ROWTYPE;
    tier text;
    verified boolean;
    first_use boolean;
    recipient jsonb;
    normal integer;
    promotional integer;
    fxnum numeric := 1;
    fxden numeric := 1;
    denominator numeric;
    threshold numeric;
    ordinary_num numeric;
    fee_num numeric;
    whole numeric;
    remainder numeric;
    fee bigint;
    ordinary bigint;
    net bigint;
BEGIN
    SELECT jsonb_build_object('id',u.id,'username',u.username,'displayName',u.display_name) INTO recipient
      FROM public.users u JOIN public.wallets w ON (u.environment,u.brand_id,u.id)=(w.environment,w.brand_id,w.user_id)
      WHERE (u.environment,u.brand_id,u.id)=('production','fwd',p_recipient) AND w.enabled AND NOT w.admin_risk_blocked;
    IF NOT FOUND OR p_recipient=v.owner_id THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    IF p_claim IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.voucher_claims c
      WHERE (c.environment,c.brand_id,c.voucher_id,c.id,c.claimant_id)=('production','fwd',v.id,p_claim,p_recipient)
        AND c.status='pending') THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
    SELECT w.verified,public.fwd_tier('production','fwd',v.owner_id,p_now) INTO verified,tier
      FROM public.wallets w WHERE (w.environment,w.brand_id,w.user_id)=('production','fwd',v.owner_id) AND w.enabled AND NOT w.admin_risk_blocked;
    IF NOT FOUND THEN RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001'; END IF;
    SELECT * INTO prices FROM public.voucher_policies WHERE environment='production' AND brand_id='fwd'
       ORDER BY version DESC LIMIT 1;
    IF NOT FOUND OR (v.currency='EUR' AND prices.quote_until<=p_now) THEN
        RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001';
    END IF;
    first_use := verified AND NOT EXISTS (SELECT 1 FROM public.voucher_first_use
        WHERE (environment,brand_id,identity_id)=('production','fwd',v.owner_id));
    normal := CASE WHEN tier='vip' THEN 100 ELSE 1000 END;
    promotional := CASE WHEN tier='vip' THEN 3 ELSE 30 END;
    IF v.currency='EUR' THEN fxnum:=prices.eur_per_usd_num; fxden:=prices.eur_per_usd_den; END IF;
    denominator := fxden*100000;
    ordinary_num := greatest(v.amount::numeric*normal*fxden,50000*fxnum*100000);
    whole:=div(ordinary_num,denominator); remainder:=mod(ordinary_num,denominator);
    ordinary := (whole+CASE WHEN 2*remainder>denominator OR (2*remainder=denominator AND mod(whole,2)=1) THEN 1 ELSE 0 END)::bigint;
    fee_num:=ordinary_num;
    IF first_use AND prices.first_promo THEN
        threshold:=least(v.amount::numeric*fxden,100000000*fxnum);
        fee_num:=threshold*promotional+(v.amount::numeric*fxden-threshold)*normal;
    END IF;
    whole:=div(fee_num,denominator); remainder:=mod(fee_num,denominator);
    fee := (whole+CASE WHEN 2*remainder>denominator OR (2*remainder=denominator AND mod(whole,2)=1) THEN 1 ELSE 0 END)::bigint;
    net:=v.amount-CASE WHEN p_source='code' THEN fee ELSE 0 END;
    IF net<5000000 THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;
    RETURN jsonb_build_object('voucherId',v.id,'recipient',recipient,'claimId',coalesce(p_claim::text,''),
      'source',p_source,'currency',v.currency,'value',(v.amount::numeric/1000000)::numeric(25,6)::text,
      'fee',(fee::numeric/1000000)::numeric(25,6)::text,'savings',((ordinary-fee)::numeric/1000000)::numeric(25,6)::text,
      'walletDebit',((CASE WHEN p_source='wallet' THEN fee ELSE 0 END)::numeric/1000000)::numeric(25,6)::text,
      'net',(net::numeric/1000000)::numeric(25,6)::text,'tier',tier,'first',first_use,'policyVersion',prices.version,
      'voucherVersion',v.version,'voucherExpiry',v.expires_at);
END;
$$;
REVOKE ALL ON FUNCTION public.production_voucher_terms(public.vouchers,uuid,uuid,text,timestamptz) FROM PUBLIC;

CREATE FUNCTION public.preview_wallet_voucher_transfer(p_token text,p_voucher uuid,p_recipient text,p_claim uuid,p_source text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp
AS $$
DECLARE
    actor uuid; recipient uuid; v public.vouchers%ROWTYPE; terms jsonb; qid uuid; deadline timestamptz;
    available boolean; now_at timestamptz;
BEGIN
    IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF p_voucher IS NULL OR p_source IS NULL OR p_source NOT IN ('wallet','code') OR
        (p_claim IS NULL AND (p_recipient IS NULL OR length(p_recipient) NOT BETWEEN 1 AND 36)) OR
        (p_claim IS NOT NULL AND coalesce(p_recipient,'')<>'') THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;
    SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
      AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
    now_at:=clock_timestamp();
    IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd'
        AND user_id=actor AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>now_at)
    THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    INSERT INTO public.voucher_rate VALUES ('production','fwd',actor,'preview',now_at,1)
    ON CONFLICT (environment,brand_id,user_id,lane) DO UPDATE SET
        window_start=CASE WHEN voucher_rate.window_start<=now_at-interval '1 minute' THEN now_at ELSE voucher_rate.window_start END,
        hits=CASE WHEN voucher_rate.window_start<=now_at-interval '1 minute' THEN 1 ELSE voucher_rate.hits+1 END
    WHERE voucher_rate.window_start<=now_at-interval '1 minute' OR voucher_rate.hits<30;
    IF NOT FOUND THEN RETURN jsonb_build_object('error','voucher_rate_limited'); END IF;
    SELECT * INTO v FROM public.vouchers WHERE (environment,brand_id,id,owner_id)=('production','fwd',p_voucher,actor) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    IF v.state<>'active' OR v.expires_at<=now_at THEN RAISE EXCEPTION 'voucher_disposed' USING ERRCODE='P0001'; END IF;
    IF v.owner_locked OR v.admin_blocked OR EXISTS (SELECT 1 FROM public.voucher_offers o
      WHERE (o.environment,o.brand_id,o.voucher_id)=('production','fwd',v.id) AND o.status='open' AND o.deadline>now_at)
    THEN RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001'; END IF;
    IF p_claim IS NOT NULL THEN
        SELECT claimant_id INTO recipient FROM public.voucher_claims WHERE (environment,brand_id,voucher_id,id)=('production','fwd',v.id,p_claim) AND status='pending';
    ELSE
        SELECT id INTO recipient FROM public.users WHERE environment='production' AND brand_id='fwd'
          AND (username_key=lower(ltrim(p_recipient,'@')) OR id::text=lower(p_recipient));
    END IF;
    IF recipient IS NULL OR recipient=actor THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    terms:=public.production_voucher_terms(v,recipient,p_claim,p_source,now_at);
    SELECT balance-reserved>=(terms->>'fee')::numeric*1000000 INTO available
       FROM public.ledger_accounts WHERE (environment,brand_id,owner_id,currency,purpose)=('production','fwd',actor,v.currency,'wallet') AND service_id IS NULL;
    IF p_source='wallet' AND NOT coalesce(available,false) THEN RAISE EXCEPTION 'insufficient_funds' USING ERRCODE='P0001'; END IF;
    deadline:=least(now_at+interval '5 minutes',v.expires_at);
    INSERT INTO public.voucher_previews (environment,brand_id,voucher_id,payer_id,recipient_id,source,terms,expires_at)
      VALUES ('production','fwd',v.id,actor,recipient,p_source,terms,deadline) RETURNING id INTO qid;
    RETURN terms||jsonb_build_object('id',qid,'expiresAt',deadline,'walletAvailable',coalesce(available,false));
END;
$$;
REVOKE ALL ON FUNCTION public.preview_wallet_voucher_transfer(text,uuid,text,uuid,text) FROM PUBLIC;

CREATE FUNCTION public.execute_wallet_voucher_transfer(
    p_token text,p_key text,p_action text,p_related uuid,p_material jsonb,p_reference text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp
AS $$
DECLARE
    actor uuid; other_actor uuid; v public.vouchers%ROWTYPE; q public.voucher_previews%ROWTYPE;
    o public.voucher_offers%ROWTYPE; root uuid; now_at timestamptz;
    fingerprint bytea; previous_fingerprint bytea; outcome jsonb; terms jsonb;
    offer_id uuid; child uuid; claim_id uuid; fee bigint; net bigint; fee_acct uuid; debit_acct uuid;
    wallet_acct uuid; control_acct uuid; wallet_available bigint; new_journal uuid;
    item jsonb; child_version integer; child_digest bytea; child_envelope bytea; child_mask text;
    result_status text;
BEGIN
    IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._-]{1,100}$' OR p_action IS NULL OR
      p_action NOT IN ('send','offer','accept','decline','cancel_offer') OR p_related IS NULL
      OR p_reference IS NULL OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
    THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;
    SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
      AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF p_action IN ('send','offer') THEN
        SELECT * INTO q FROM public.voucher_previews WHERE (environment,brand_id,id,payer_id)=('production','fwd',p_related,actor);
    ELSE
        SELECT * INTO o FROM public.voucher_offers WHERE (environment,brand_id,id)=('production','fwd',p_related);
        IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
        SELECT * INTO q FROM public.voucher_previews WHERE (environment,brand_id,id)=('production','fwd',o.preview_id);
    END IF;
    IF NOT FOUND OR (p_action='cancel_offer' AND actor<>q.payer_id)
      OR (p_action IN ('accept','decline') AND actor<>q.recipient_id)
    THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    -- Lock both participants in canonical order before any voucher/account
    -- row. Sender identity serialization protects one-time promotion use.
    PERFORM id FROM public.users WHERE environment='production' AND brand_id='fwd'
        AND id IN (q.payer_id,q.recipient_id) ORDER BY id FOR UPDATE;
    now_at:=clock_timestamp();
    IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd'
        AND user_id=actor AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>now_at)
    THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    fingerprint:=sha256(convert_to(p_related::text,'UTF8'));
    SELECT r.fingerprint,r.result INTO previous_fingerprint,outcome FROM public.voucher_results r
      WHERE (r.environment,r.brand_id,r.actor_id,r.action,r.key)=('production','fwd',actor,p_action,p_key);
    IF FOUND THEN
        IF previous_fingerprint IS DISTINCT FROM fingerprint THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
        RETURN outcome;
    END IF;
    PERFORM user_id FROM public.wallets WHERE environment='production' AND brand_id='fwd'
      AND user_id IN (q.payer_id,q.recipient_id) ORDER BY user_id FOR SHARE;
    SELECT root_id INTO root FROM public.vouchers WHERE (environment,brand_id,id)=('production','fwd',q.voucher_id);
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    PERFORM id FROM public.vouchers WHERE (environment,brand_id,id)=('production','fwd',root) FOR UPDATE;
    SELECT * INTO v FROM public.vouchers WHERE (environment,brand_id,id,owner_id)=('production','fwd',q.voucher_id,q.payer_id) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    SELECT * INTO q FROM public.voucher_previews WHERE (environment,brand_id,id)=('production','fwd',q.id) FOR UPDATE;
    IF p_action IN ('accept','decline','cancel_offer') THEN
        SELECT * INTO o FROM public.voucher_offers WHERE (environment,brand_id,id)=('production','fwd',p_related) FOR UPDATE;
        IF o.status<>'open' OR o.deadline<=clock_timestamp() THEN RAISE EXCEPTION 'voucher_window_closed' USING ERRCODE='P0001'; END IF;
        offer_id:=o.id;
    ELSIF q.used THEN RAISE EXCEPTION 'voucher_disposed' USING ERRCODE='P0001';
    ELSIF q.expires_at<=clock_timestamp() THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001';
    END IF;
    other_actor:=CASE WHEN actor=q.payer_id THEN q.recipient_id ELSE q.payer_id END;
    IF p_action IN ('decline','cancel_offer') THEN
        result_status:=CASE WHEN p_action='decline' THEN 'declined' ELSE 'cancelled' END;
        UPDATE public.voucher_offers SET status=result_status WHERE (environment,brand_id,id)=('production','fwd',offer_id);
    ELSE
        IF v.state<>'active' OR v.expires_at<=clock_timestamp() THEN RAISE EXCEPTION 'voucher_disposed' USING ERRCODE='P0001'; END IF;
        IF v.owner_locked OR v.admin_blocked OR EXISTS (SELECT 1 FROM public.voucher_offers vo
            WHERE (vo.environment,vo.brand_id,vo.voucher_id)=('production','fwd',v.id)
              AND vo.status='open' AND vo.deadline>clock_timestamp() AND (offer_id IS NULL OR vo.id<>offer_id))
        THEN RAISE EXCEPTION 'voucher_restricted' USING ERRCODE='P0001'; END IF;
        claim_id:=nullif(q.terms->>'claimId','')::uuid;
        terms:=public.production_voucher_terms(v,q.recipient_id,claim_id,q.source,clock_timestamp());
        IF terms IS DISTINCT FROM q.terms THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
        fee:=((terms->>'fee')::numeric*1000000)::bigint;
        net:=((terms->>'net')::numeric*1000000)::bigint;
        -- Lock the fee source and the liability control in stable order.
        PERFORM id FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd'
          AND currency=v.currency AND service_id IS NULL
          AND ((purpose='wallet' AND owner_id=v.owner_id) OR (purpose IN ('voucher','fee') AND owner_id IS NULL))
          ORDER BY id FOR UPDATE;
        SELECT id,balance-reserved INTO wallet_acct,wallet_available FROM public.ledger_accounts WHERE
          (environment,brand_id,currency,purpose,owner_id)=('production','fwd',v.currency,'wallet',v.owner_id) AND service_id IS NULL;
        SELECT id INTO control_acct FROM public.ledger_accounts WHERE (environment,brand_id,currency,purpose)=('production','fwd',v.currency,'voucher')
          AND owner_id IS NULL AND service_id IS NULL AND balance>=v.amount;
        SELECT id INTO fee_acct FROM public.ledger_accounts WHERE (environment,brand_id,currency,purpose)=('production','fwd',v.currency,'fee')
          AND owner_id IS NULL AND service_id IS NULL;
        IF wallet_acct IS NULL OR control_acct IS NULL OR fee_acct IS NULL THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
        IF q.source='wallet' AND wallet_available<fee THEN RAISE EXCEPTION 'insufficient_funds' USING ERRCODE='P0001'; END IF;
        IF p_action IN ('send','offer') THEN
            UPDATE public.voucher_previews SET used=true WHERE (environment,brand_id,id)=('production','fwd',q.id);
        END IF;
        IF p_action='offer' THEN
            IF claim_id IS NOT NULL THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
            UPDATE public.voucher_offers SET status='expired' WHERE (environment,brand_id,voucher_id)=('production','fwd',v.id)
              AND status='open' AND deadline<=now_at;
            INSERT INTO public.voucher_offers (environment,brand_id,voucher_id,preview_id,recipient_id,deadline)
              VALUES ('production','fwd',v.id,q.id,q.recipient_id,least(now_at+interval '24 hours',v.expires_at)) RETURNING id INTO offer_id;
            result_status:='offered';
        ELSE
            item:=p_material->v.kind;
            child_version:=(item->>'version')::integer;
            child_digest:=decode(item->>'digest','base64');
            child_envelope:=decode(item->>'envelope','base64');
            child_mask:=item->>'masked';
            IF child_version IS NULL OR child_version<1 OR child_digest IS NULL OR octet_length(child_digest)<>32
             OR child_envelope IS NULL OR octet_length(child_envelope)<>(CASE WHEN v.kind='vip' THEN 117 ELSE 112 END)
             OR child_mask IS NULL OR child_mask !~ '^FWD-••••-[0-9A-HJKMNP-TV-Z]{4}$'
            THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;
            UPDATE public.vouchers SET state='transferred',version=version+1 WHERE (environment,brand_id,id)=('production','fwd',v.id);
            INSERT INTO public.vouchers (environment,brand_id,owner_id,beneficiary_id,issuer_id,root_id,parent_id,
              amount,currency,kind,expires_at,depth,transfer_count,key_version,digest,envelope,masked)
            VALUES ('production','fwd',q.recipient_id,q.recipient_id,v.issuer_id,root,v.id,net,v.currency,v.kind,v.expires_at,
              v.depth,v.transfer_count+1,child_version,child_digest,child_envelope,child_mask) RETURNING id INTO child;
            INSERT INTO public.voucher_notices (environment,brand_id,voucher_id,kind,due_at)
              SELECT 'production','fwd',child,n.kind,v.expires_at+n.lag FROM
                (VALUES ('expires_72h',interval '-72 hours'),('expires_24h',interval '-24 hours'),('expired',interval '0'),
                ('refund_48h',interval '120 hours'),('refund_6h',interval '162 hours')) n(kind,lag);
            IF (terms->>'first')::boolean THEN
                INSERT INTO public.voucher_first_use VALUES ('production','fwd',v.owner_id,v.id);
            END IF;
            UPDATE public.voucher_claims SET status=CASE WHEN id=claim_id THEN 'authorized' ELSE 'closed' END
              WHERE (environment,brand_id,voucher_id)=('production','fwd',v.id) AND status='pending';
            IF p_action='accept' THEN
                UPDATE public.voucher_offers SET status='accepted' WHERE (environment,brand_id,id)=('production','fwd',offer_id);
            END IF;
            IF fee>0 THEN
                debit_acct:=CASE WHEN q.source='wallet' THEN wallet_acct ELSE control_acct END;
                INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'journal') ON CONFLICT DO NOTHING;
                IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
                INSERT INTO public.journals (environment,brand_id,kind,reference) VALUES ('production','fwd','voucher',p_reference) RETURNING id INTO new_journal;
                INSERT INTO public.ledger_entries VALUES ('production','fwd',new_journal,1,debit_acct,v.currency,'debit',fee),
                  ('production','fwd',new_journal,2,fee_acct,v.currency,'credit',fee);
                UPDATE public.journals SET posted=true WHERE (environment,brand_id,id)=('production','fwd',new_journal);
            END IF;
            result_status:='transferred';
        END IF;
    END IF;
    IF new_journal IS NULL THEN
        INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'voucher_event') ON CONFLICT DO NOTHING;
        IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
    END IF;
    outcome:=jsonb_build_object('reference',p_reference,'voucherId',v.id,'relatedId',coalesce(child,offer_id),'status',result_status);
    IF child IS NOT NULL THEN outcome:=outcome||jsonb_build_object('fee',terms->>'fee','net',terms->>'net','savings',terms->>'savings','source',q.source); END IF;
    INSERT INTO public.voucher_events VALUES ('production','fwd',p_reference,v.id,actor,other_actor,p_action,new_journal,now_at,
      outcome||jsonb_build_object('terms',q.terms));
    INSERT INTO public.voucher_results VALUES ('production','fwd',actor,p_action,p_key,fingerprint,outcome);
    IF new_journal IS NOT NULL THEN
        INSERT INTO public.financial_outbox (environment,brand_id,journal_id,event_type,payload)
            VALUES ('production','fwd',new_journal,'voucher.transfer',outcome);
    END IF;
    SET CONSTRAINTS public.voucher_liability_on_voucher,public.voucher_liability_on_control,public.journal_commit_guard IMMEDIATE;
    SET CONSTRAINTS public.voucher_liability_on_voucher,public.voucher_liability_on_control,public.journal_commit_guard DEFERRED;
    RETURN outcome;
END;
$$;
REVOKE ALL ON FUNCTION public.execute_wallet_voucher_transfer(text,text,text,uuid,jsonb,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_voucher_executor;
ALTER FUNCTION public.production_voucher_terms(public.vouchers,uuid,uuid,text,timestamptz) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.preview_wallet_voucher_transfer(text,uuid,text,uuid,text) OWNER TO fwd_voucher_executor;
ALTER FUNCTION public.execute_wallet_voucher_transfer(text,text,text,uuid,jsonb,text) OWNER TO fwd_voucher_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_voucher_executor;
GRANT EXECUTE ON FUNCTION public.preview_wallet_voucher_transfer(text,uuid,text,uuid,text),
  public.execute_wallet_voucher_transfer(text,text,text,uuid,jsonb,text) TO fwd_runtime;
COMMIT;
