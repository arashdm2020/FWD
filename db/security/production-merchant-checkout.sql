-- Signed-in buyer preview and confirmation, credential-scoped settlement.
-- The merchant never receives the buyer's replacement voucher or code.
BEGIN;
GRANT SELECT ON public.vouchers,public.voucher_offers,public.voucher_claims,public.voucher_policies,
 public.merchant_quotes,public.merchant_issued_vouchers,public.merchant_refunds,public.merchant_settlements,public.ledger_accounts,public.journals,public.ledger_entries TO fwd_merchant_executor;
GRANT UPDATE (id) ON public.users,public.merchant_orders TO fwd_merchant_executor;
GRANT UPDATE (enabled) ON public.wallets TO fwd_merchant_executor;
GRANT UPDATE (state,version) ON public.vouchers TO fwd_merchant_executor;
GRANT UPDATE (confirmed_at,used_at) ON public.merchant_quotes TO fwd_merchant_executor;
GRANT UPDATE (status) ON public.voucher_claims TO fwd_merchant_executor;
GRANT UPDATE (reserved) ON public.ledger_accounts TO fwd_merchant_executor;
GRANT INSERT ON public.merchant_quotes,public.merchant_purchases,public.vouchers,public.voucher_notices,public.voucher_events,
 public.ledger_entries,public.financial_outbox TO fwd_merchant_executor;
GRANT INSERT (environment,brand_id,kind,reference) ON public.journals TO fwd_merchant_executor;
GRANT UPDATE (posted) ON public.journals TO fwd_merchant_executor;

CREATE FUNCTION public.production_checkout_terms(o public.merchant_orders,v public.vouchers,p_buyer uuid)
RETURNS jsonb LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE policy public.merchant_policy%ROWTYPE; related boolean; change_amount bigint; change_route text;
    now_at timestamptz:=clock_timestamp(); day_start timestamptz; total integer; small integer;
    weighted numeric; whole numeric; remainder numeric; fee bigint;
BEGIN
    IF v.owner_id<>p_buyer OR v.state<>'active' OR v.expires_at<=now_at OR v.owner_locked OR v.admin_blocked
      OR v.currency<>o.currency OR v.amount<o.amount
      OR EXISTS (SELECT 1 FROM public.voucher_offers WHERE (environment,brand_id,voucher_id)=('production','fwd',v.id)
        AND status='open' AND deadline>now_at)
      OR NOT EXISTS (SELECT 1 FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',p_buyer) AND enabled AND NOT admin_risk_blocked)
    THEN RAISE EXCEPTION 'voucher_unavailable' USING ERRCODE='P0001'; END IF;
    IF o.expires_at<=now_at THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
    IF EXISTS (SELECT 1 FROM public.merchant_purchases WHERE (environment,brand_id,service_id,order_id)=('production','fwd',o.service_id,o.id))
    THEN RAISE EXCEPTION 'order_settled' USING ERRCODE='P0001'; END IF;
    SELECT EXISTS (SELECT 1 FROM public.merchant_roles r JOIN public.merchant_services m
         ON (r.environment,r.brand_id,r.service_id)=(m.environment,m.brand_id,m.id)
         WHERE (r.environment,r.brand_id,r.user_id)=('production','fwd',p_buyer)
           AND m.merchant_id=(SELECT merchant_id FROM public.merchant_services WHERE (environment,brand_id,id)=('production','fwd',o.service_id)))
        OR EXISTS (SELECT 1 FROM public.merchant_issued_vouchers i JOIN public.merchant_services m
         ON (i.environment,i.brand_id,i.service_id)=(m.environment,m.brand_id,m.id)
         WHERE (i.environment,i.brand_id,i.voucher_id)=('production','fwd',v.root_id)
           AND m.merchant_id=(SELECT merchant_id FROM public.merchant_services WHERE (environment,brand_id,id)=('production','fwd',o.service_id)))
    INTO related;
    IF related THEN RAISE EXCEPTION 'merchant_scope_denied' USING ERRCODE='P0001'; END IF;
    SELECT * INTO policy FROM public.merchant_policy WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1;
    IF NOT FOUND OR policy.checkout_bps<>150 OR policy.exit_bps<>370 THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
    change_amount:=v.amount-o.amount;
    change_route:=CASE WHEN change_amount>=5000000 THEN 'voucher' WHEN change_amount>0 THEN 'wallet' ELSE 'none' END;
    day_start:=date_trunc('day',now_at AT TIME ZONE 'Europe/Istanbul') AT TIME ZONE 'Europe/Istanbul';
    SELECT count(*),count(*) FILTER (WHERE q.change_route='wallet' OR old_order.amount<5000000) INTO total,small
      FROM public.merchant_purchases p JOIN public.merchant_quotes q ON (p.environment,p.brand_id,p.service_id,p.authorization_id)=(q.environment,q.brand_id,q.service_id,q.id)
      JOIN public.merchant_orders old_order ON (p.environment,p.brand_id,p.service_id,p.order_id)=(old_order.environment,old_order.brand_id,old_order.service_id,old_order.id)
      WHERE (p.environment,p.brand_id,p.buyer_id)=('production','fwd',p_buyer) AND p.settled_at>=day_start;
    IF total>=policy.daily_orders OR ((change_route='wallet' OR o.amount<5000000) AND small>=policy.daily_small_change)
    THEN RAISE EXCEPTION 'voucher_limit' USING ERRCODE='P0001'; END IF;
    weighted:=o.amount::numeric*policy.checkout_bps;
    whole:=div(weighted,10000); remainder:=mod(weighted,10000);
    fee:=(whole+CASE WHEN remainder>5000 OR (remainder=5000 AND mod(whole,2)=1) THEN 1 ELSE 0 END)::bigint;
    IF fee>=o.amount THEN RAISE EXCEPTION 'invalid_merchant_order' USING ERRCODE='22023'; END IF;
    RETURN jsonb_build_object('policyVersion',policy.version,'fee',fee,'change',change_amount,'changeRoute',change_route);
END;
$$;
REVOKE ALL ON FUNCTION public.production_checkout_terms(public.merchant_orders,public.vouchers,uuid) FROM PUBLIC;

CREATE FUNCTION public.preview_production_merchant_checkout(p_session text,p_order uuid,p_voucher uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; o public.merchant_orders%ROWTYPE; v public.vouchers%ROWTYPE; service_name text;
    terms jsonb; qid uuid; expires timestamptz;
BEGIN
    IF p_session IS NULL OR p_session !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF p_order IS NULL OR p_voucher IS NULL THEN RAISE EXCEPTION 'invalid_merchant_order' USING ERRCODE='22023'; END IF;
    SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
      AND digest=sha256(convert_to(p_session,'UTF8')) AND expires_at>clock_timestamp();
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    SELECT * INTO o FROM public.merchant_orders WHERE (environment,brand_id,id)=('production','fwd',p_order);
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    SELECT name INTO service_name FROM public.merchant_services WHERE (environment,brand_id,id)=('production','fwd',o.service_id) AND enabled FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
    IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND user_id=actor
      AND digest=sha256(convert_to(p_session,'UTF8')) AND expires_at>clock_timestamp())
    THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    PERFORM user_id FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',actor) FOR SHARE;
    SELECT * INTO v FROM public.vouchers WHERE (environment,brand_id,id,owner_id)=('production','fwd',p_voucher,actor) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'voucher_unavailable' USING ERRCODE='P0001'; END IF;
    terms:=public.production_checkout_terms(o,v,actor);
    expires:=least(clock_timestamp()+interval '5 minutes',v.expires_at,o.expires_at);
    INSERT INTO public.merchant_quotes (environment,brand_id,service_id,order_id,buyer_id,voucher_id,voucher_version,policy_version,fee,change_amount,change_route,expires_at)
    VALUES ('production','fwd',o.service_id,o.id,actor,v.id,v.version,(terms->>'policyVersion')::integer,(terms->>'fee')::bigint,
      (terms->>'change')::bigint,terms->>'changeRoute',expires) RETURNING id INTO qid;
    RETURN jsonb_build_object('orderId',o.id,'service',service_name,'serviceId',o.service_id,'currency',o.currency,
      'price',(o.amount::numeric/1000000)::numeric(25,6)::text,'state','preview','quoteId',qid,'expiresAt',expires,
      'change',((terms->>'change')::numeric/1000000)::numeric(25,6)::text,'changeRoute',terms->>'changeRoute');
END;
$$;
REVOKE ALL ON FUNCTION public.preview_production_merchant_checkout(text,uuid,uuid) FROM PUBLIC;

CREATE FUNCTION public.confirm_production_merchant_checkout(p_session text,p_order uuid,p_quote uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; o public.merchant_orders%ROWTYPE; v public.vouchers%ROWTYPE; q public.merchant_quotes%ROWTYPE; service_name text; terms jsonb;
BEGIN
    IF p_session IS NULL OR p_session !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
      AND digest=sha256(convert_to(p_session,'UTF8')) AND expires_at>clock_timestamp();
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    SELECT * INTO o FROM public.merchant_orders WHERE (environment,brand_id,id)=('production','fwd',p_order);
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    SELECT name INTO service_name FROM public.merchant_services WHERE (environment,brand_id,id)=('production','fwd',o.service_id) AND enabled FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
    IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND user_id=actor
       AND digest=sha256(convert_to(p_session,'UTF8')) AND expires_at>clock_timestamp())
    THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    PERFORM user_id FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',actor) FOR SHARE;
    SELECT * INTO q FROM public.merchant_quotes WHERE (environment,brand_id,service_id,id,order_id,buyer_id)=('production','fwd',o.service_id,p_quote,o.id,actor);
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    SELECT * INTO v FROM public.vouchers WHERE (environment,brand_id,id,owner_id)=('production','fwd',q.voucher_id,actor) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'voucher_unavailable' USING ERRCODE='P0001'; END IF;
    SELECT * INTO q FROM public.merchant_quotes WHERE (environment,brand_id,service_id,id)=('production','fwd',o.service_id,p_quote) FOR UPDATE;
    terms:=public.production_checkout_terms(o,v,actor);
    IF q.used_at IS NOT NULL OR q.expires_at<=clock_timestamp() OR q.voucher_version<>v.version OR
      (q.policy_version,q.fee,q.change_amount,q.change_route) IS DISTINCT FROM ((terms->>'policyVersion')::integer,(terms->>'fee')::bigint,(terms->>'change')::bigint,terms->>'changeRoute')
    THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
    UPDATE public.merchant_quotes SET confirmed_at=coalesce(confirmed_at,clock_timestamp()) WHERE (environment,brand_id,service_id,id)=('production','fwd',o.service_id,q.id);
    RETURN jsonb_build_object('orderId',o.id,'service',service_name,'serviceId',o.service_id,'currency',o.currency,
       'price',(o.amount::numeric/1000000)::numeric(25,6)::text,'state','authorized','quoteId',q.id,'expiresAt',q.expires_at,
       'change',(q.change_amount::numeric/1000000)::numeric(25,6)::text,'changeRoute',q.change_route);
END;
$$;
REVOKE ALL ON FUNCTION public.confirm_production_merchant_checkout(text,uuid,uuid) FROM PUBLIC;

CREATE FUNCTION public.redeem_production_merchant_order(
 p_token text,p_key text,p_operation text,p_order uuid,p_quote uuid,p_material jsonb,p_reference text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE
 credential public.merchant_credentials%ROWTYPE; o public.merchant_orders%ROWTYPE; v public.vouchers%ROWTYPE;
 q public.merchant_quotes%ROWTYPE; prior public.merchant_operations%ROWTYPE; prices public.voucher_policies%ROWTYPE;
 fingerprint bytea; now_at timestamptz; terms jsonb; result jsonb; customer_result jsonb; root uuid;
 control_acct uuid; wallet_acct uuid; merchant_acct uuid; fee_acct uuid;
 new_journal uuid; child uuid; item jsonb; child_version integer; child_digest bytea; child_envelope bytea; child_mask text;
 line_no integer:=3; usd_basis bigint;
BEGIN
 IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._-]{1,100}$' OR p_operation IS NULL OR p_operation !~ '^[A-Za-z0-9._-]{1,100}$'
   OR p_order IS NULL OR p_quote IS NULL OR p_reference IS NULL OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
 THEN RAISE EXCEPTION 'invalid_merchant_order' USING ERRCODE='22023'; END IF;
 credential:=public.production_merchant_principal(p_token,'redeem');
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:'||credential.service_id::text,0));
 fingerprint:=sha256(convert_to(jsonb_build_array(p_operation,p_order,p_quote)::text,'UTF8'));
 SELECT * INTO prior FROM public.merchant_operations WHERE (environment,brand_id,service_id,route,key)=('production','fwd',credential.service_id,'redemptions',p_key);
 IF FOUND THEN
    IF prior.fingerprint IS DISTINCT FROM fingerprint THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
    RETURN prior.result;
 END IF;
 IF EXISTS (SELECT 1 FROM public.merchant_operations WHERE (environment,brand_id,service_id,operation)=('production','fwd',credential.service_id,p_operation))
 THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 SELECT * INTO o FROM public.merchant_orders WHERE (environment,brand_id,service_id,id)=('production','fwd',credential.service_id,p_order);
 IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 SELECT * INTO q FROM public.merchant_quotes WHERE (environment,brand_id,service_id,order_id,id)=('production','fwd',credential.service_id,o.id,p_quote);
 IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',q.buyer_id) FOR UPDATE;
 PERFORM user_id FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',q.buyer_id) FOR SHARE;
 SELECT root_id INTO root FROM public.vouchers WHERE (environment,brand_id,id)=('production','fwd',q.voucher_id);
 IF NOT FOUND THEN RAISE EXCEPTION 'voucher_unavailable' USING ERRCODE='P0001'; END IF;
 PERFORM id FROM public.vouchers WHERE (environment,brand_id,id)=('production','fwd',root) FOR UPDATE;
 SELECT * INTO v FROM public.vouchers WHERE (environment,brand_id,id,owner_id)=('production','fwd',q.voucher_id,q.buyer_id) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'voucher_unavailable' USING ERRCODE='P0001'; END IF;
 SELECT * INTO q FROM public.merchant_quotes WHERE (environment,brand_id,service_id,id)=('production','fwd',credential.service_id,p_quote) FOR UPDATE;
 terms:=public.production_checkout_terms(o,v,q.buyer_id);
 now_at:=clock_timestamp();
 IF q.confirmed_at IS NULL OR q.used_at IS NOT NULL OR q.expires_at<=now_at OR q.voucher_version<>v.version OR
  (q.policy_version,q.fee,q.change_amount,q.change_route) IS DISTINCT FROM ((terms->>'policyVersion')::integer,(terms->>'fee')::bigint,(terms->>'change')::bigint,terms->>'changeRoute')
 THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
 SELECT * INTO prices FROM public.voucher_policies WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1;
 IF NOT FOUND OR (o.currency='EUR' AND prices.quote_until<=now_at) THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
 usd_basis:=CASE WHEN o.currency='USD' THEN o.amount ELSE (div(o.amount::numeric*prices.eur_per_usd_den,prices.eur_per_usd_num)+CASE WHEN mod(o.amount::numeric*prices.eur_per_usd_den,prices.eur_per_usd_num)>0 THEN 1 ELSE 0 END)::bigint END;
 PERFORM id FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd' AND currency=o.currency
   AND ((service_id=credential.service_id AND purpose='merchant') OR
   (service_id IS NULL AND ((purpose='wallet' AND owner_id=q.buyer_id) OR (purpose IN ('voucher','fee') AND owner_id IS NULL))))
   ORDER BY id FOR UPDATE;
 SELECT id INTO control_acct FROM public.ledger_accounts WHERE (environment,brand_id,currency,purpose)=('production','fwd',o.currency,'voucher') AND owner_id IS NULL AND service_id IS NULL AND balance>=v.amount;
 SELECT id INTO fee_acct FROM public.ledger_accounts WHERE (environment,brand_id,currency,purpose)=('production','fwd',o.currency,'fee') AND owner_id IS NULL AND service_id IS NULL;
 SELECT id INTO merchant_acct FROM public.ledger_accounts WHERE (environment,brand_id,currency,purpose,service_id)=('production','fwd',o.currency,'merchant',credential.service_id) AND owner_id IS NULL;
 SELECT id INTO wallet_acct FROM public.ledger_accounts WHERE (environment,brand_id,currency,purpose,owner_id)=('production','fwd',o.currency,'wallet',q.buyer_id) AND service_id IS NULL;
 IF control_acct IS NULL OR fee_acct IS NULL OR merchant_acct IS NULL OR wallet_acct IS NULL THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
 -- Do not allow redemption after its bound quote or voucher expires during locks.
 IF q.expires_at<=clock_timestamp() OR v.expires_at<=clock_timestamp() OR o.expires_at<=clock_timestamp()
 THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
 UPDATE public.vouchers SET state='redeemed',version=version+1 WHERE (environment,brand_id,id)=('production','fwd',v.id);
 IF q.change_route='voucher' THEN
    item:=p_material->v.kind; child_version:=(item->>'version')::integer;
    child_digest:=decode(item->>'digest','base64'); child_envelope:=decode(item->>'envelope','base64'); child_mask:=item->>'masked';
    IF child_version IS NULL OR child_version<1 OR child_digest IS NULL OR octet_length(child_digest)<>32
      OR child_envelope IS NULL OR octet_length(child_envelope)<>(CASE WHEN v.kind='vip' THEN 117 ELSE 112 END)
      OR child_mask IS NULL OR child_mask !~ '^FWD-••••-[0-9A-HJKMNP-TV-Z]{4}$'
    THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;
    INSERT INTO public.vouchers (environment,brand_id,owner_id,beneficiary_id,issuer_id,root_id,parent_id,amount,currency,kind,
     expires_at,depth,transfer_count,key_version,digest,envelope,masked)
    VALUES ('production','fwd',q.buyer_id,v.beneficiary_id,v.issuer_id,root,v.id,q.change_amount,v.currency,v.kind,v.expires_at,
      v.depth,v.transfer_count,child_version,child_digest,child_envelope,child_mask) RETURNING id INTO child;
    INSERT INTO public.voucher_notices (environment,brand_id,voucher_id,kind,due_at)
      SELECT 'production','fwd',child,n.kind,v.expires_at+n.lag FROM
        (VALUES ('expires_72h',interval '-72 hours'),('expires_24h',interval '-24 hours'),('expired',interval '0'),
        ('refund_48h',interval '120 hours'),('refund_6h',interval '162 hours')) n(kind,lag);
 END IF;
 INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'journal') ON CONFLICT DO NOTHING;
 IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
 INSERT INTO public.journals (environment,brand_id,kind,reference) VALUES ('production','fwd','voucher',p_reference) RETURNING id INTO new_journal;
 INSERT INTO public.ledger_entries VALUES ('production','fwd',new_journal,1,control_acct,o.currency,'debit',v.amount),
   ('production','fwd',new_journal,2,merchant_acct,o.currency,'credit',o.amount-q.fee);
 IF q.fee>0 THEN
    INSERT INTO public.ledger_entries VALUES ('production','fwd',new_journal,line_no,fee_acct,o.currency,'credit',q.fee);
    line_no:=line_no+1;
 END IF;
 IF q.change_amount>0 THEN
    INSERT INTO public.ledger_entries VALUES ('production','fwd',new_journal,line_no,
      CASE WHEN q.change_route='voucher' THEN control_acct ELSE wallet_acct END,o.currency,'credit',q.change_amount);
 END IF;
 UPDATE public.journals SET posted=true WHERE (environment,brand_id,id)=('production','fwd',new_journal);
 INSERT INTO public.merchant_purchases VALUES ('production','fwd',credential.service_id,o.id,q.id,q.buyer_id,v.id,child,new_journal,p_reference,now_at,usd_basis);
 UPDATE public.merchant_quotes SET used_at=now_at WHERE (environment,brand_id,service_id,id)=('production','fwd',credential.service_id,q.id);
 UPDATE public.voucher_claims SET status='closed' WHERE (environment,brand_id,voucher_id)=('production','fwd',v.id) AND status='pending';
 customer_result:=jsonb_build_object('reference',p_reference,'voucherId',v.id,'status','redeemed','relatedId',child,
   'net',(q.change_amount::numeric/1000000)::numeric(25,6)::text,'changeRoute',q.change_route);
 INSERT INTO public.voucher_events VALUES ('production','fwd',p_reference,v.id,q.buyer_id,NULL,'checkout',new_journal,now_at,customer_result);
 result:=jsonb_build_object('operationId',p_operation,'orderId',o.id,'reference',p_reference,'state','settled','version',2,
   'currency',o.currency,'gross',(o.amount::numeric/1000000)::numeric(25,6)::text,
   'fee',(q.fee::numeric/1000000)::numeric(25,6)::text,'net',((o.amount-q.fee)::numeric/1000000)::numeric(25,6)::text,
   'policyVersion',q.policy_version);
 INSERT INTO public.merchant_operations VALUES ('production','fwd',credential.service_id,p_operation,'redemptions',p_key,fingerprint,p_reference,result,now_at);
 INSERT INTO public.merchant_events (environment,brand_id,service_id,aggregate_id,state_version,event_type,reference,payload,occurred_at,causation_id)
   VALUES ('production','fwd',credential.service_id,'order/'||o.id::text,2,'purchase.settled',p_reference,result,now_at,p_operation);
 INSERT INTO public.merchant_audit (environment,brand_id,service_id,actor,action,subject)
   VALUES ('production','fwd',credential.service_id,credential.id::text,'purchase.settled',o.id::text);
 INSERT INTO public.financial_outbox (environment,brand_id,journal_id,event_type,payload)
   VALUES ('production','fwd',new_journal,'purchase.settled',result);
 SET CONSTRAINTS public.voucher_liability_on_voucher,public.voucher_liability_on_control,public.journal_commit_guard,
  public.merchant_account_reserve IMMEDIATE;
 SET CONSTRAINTS public.voucher_liability_on_voucher,public.voucher_liability_on_control,public.journal_commit_guard,
  public.merchant_account_reserve DEFERRED;
 RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.redeem_production_merchant_order(text,text,text,uuid,uuid,jsonb,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_merchant_executor;
ALTER FUNCTION public.production_checkout_terms(public.merchant_orders,public.vouchers,uuid) OWNER TO fwd_merchant_executor;
ALTER FUNCTION public.preview_production_merchant_checkout(text,uuid,uuid) OWNER TO fwd_merchant_executor;
ALTER FUNCTION public.confirm_production_merchant_checkout(text,uuid,uuid) OWNER TO fwd_merchant_executor;
ALTER FUNCTION public.redeem_production_merchant_order(text,text,text,uuid,uuid,jsonb,text) OWNER TO fwd_merchant_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_merchant_executor;
GRANT EXECUTE ON FUNCTION public.preview_production_merchant_checkout(text,uuid,uuid),public.confirm_production_merchant_checkout(text,uuid,uuid),
 public.redeem_production_merchant_order(text,text,text,uuid,uuid,jsonb,text) TO fwd_runtime;
COMMIT;
