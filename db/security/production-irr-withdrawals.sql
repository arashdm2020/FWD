-- Manual bank withdrawals. No external transfer is performed by FWD.
BEGIN;
CREATE TABLE public.production_irr_withdrawal_routes (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL CHECK(brand_id='fwd'),
 version integer NOT NULL CHECK(version>0), enabled boolean NOT NULL,
 custody_account uuid NOT NULL, clearing_account uuid NOT NULL CHECK(clearing_account<>custody_account),
 rial_per_usd bigint NOT NULL CHECK(rial_per_usd>0),
 rate_source text NOT NULL CHECK(rate_source ~ '^[A-Za-z0-9._:-]{1,100}$'),
 starts_at timestamptz NOT NULL, expires_at timestamptz NOT NULL CHECK(expires_at>starts_at),
 max_usd bigint NOT NULL CHECK(max_usd>0),
 approval_ref text NOT NULL CHECK(approval_ref ~ '^[A-Za-z0-9._:-]{1,100}$'),
 PRIMARY KEY(environment,brand_id,version),
 FOREIGN KEY(environment,brand_id,custody_account) REFERENCES public.treasury_native_accounts,
 FOREIGN KEY(environment,brand_id,clearing_account) REFERENCES public.treasury_native_accounts
);
CREATE TABLE public.production_irr_withdrawal_reviews (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, payout_id uuid NOT NULL,
 reviewer uuid NOT NULL, evidence_ref text NOT NULL CHECK(evidence_ref ~ '^[A-Za-z0-9._:-]{1,100}$'),
 reviewed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,payout_id),
 FOREIGN KEY(environment,brand_id,payout_id) REFERENCES public.treasury_payouts,
 FOREIGN KEY(environment,brand_id,reviewer) REFERENCES public.users
);
CREATE TABLE public.production_irr_withdrawal_results (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, payout_id uuid NOT NULL,
 observer uuid NOT NULL, confirmed boolean NOT NULL,
 bank_reference text CHECK(bank_reference ~ '^[A-Z0-9._:-]{1,100}$'),
 evidence_ref text NOT NULL CHECK(evidence_ref ~ '^[A-Za-z0-9._:-]{1,100}$'),
 journal_id uuid, recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,payout_id), UNIQUE(environment,brand_id,bank_reference),
 UNIQUE(environment,brand_id,evidence_ref),
 FOREIGN KEY(environment,brand_id,payout_id) REFERENCES public.treasury_payouts,
 FOREIGN KEY(environment,brand_id,observer) REFERENCES public.users,
 FOREIGN KEY(environment,brand_id,journal_id) REFERENCES public.journals,
 CHECK(confirmed=(journal_id IS NOT NULL)), CHECK(NOT confirmed OR bank_reference IS NOT NULL)
);
CREATE TRIGGER irr_withdrawal_route_immutable BEFORE UPDATE OR DELETE ON public.production_irr_withdrawal_routes
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TRIGGER irr_withdrawal_review_immutable BEFORE UPDATE OR DELETE ON public.production_irr_withdrawal_reviews
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TRIGGER irr_withdrawal_result_immutable BEFORE UPDATE OR DELETE ON public.production_irr_withdrawal_results
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
REVOKE ALL ON public.production_irr_withdrawal_routes,public.production_irr_withdrawal_reviews,
 public.production_irr_withdrawal_results FROM PUBLIC,fwd_runtime;
GRANT SELECT ON public.production_irr_withdrawal_routes,public.production_irr_withdrawal_reviews,
 public.production_irr_withdrawal_results,public.treasury_native_accounts,public.treasury_native_balances,
 public.treasury_bank_statement TO fwd_treasury_executor;
GRANT INSERT ON public.production_irr_withdrawal_reviews,public.production_irr_withdrawal_results TO fwd_treasury_executor;

-- Iranian IBAN uses the ISO 13616 mod-97 checksum. Accept canonical uppercase only.
CREATE FUNCTION public.valid_production_irr_iban(p text) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT CASE WHEN p ~ '^IR[0-9]{24}$'
 THEN mod((substring(p from 5)||'1827'||substring(p from 3 for 2))::numeric,97)=1 ELSE false END
$$;

CREATE FUNCTION public.preview_production_irr_withdrawal(p_token text,p_key text,p_gross bigint,p_iban text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; o public.treasury_payouts%ROWTYPE; p public.production_irr_withdrawal_routes%ROWTYPE;
 fee numeric; rial numeric; fv integer; at_time timestamptz; v_custody_ref text;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._-]{1,100}$' OR p_gross IS NULL OR p_gross<=0
 OR NOT coalesce(public.valid_production_irr_iban(p_iban),false)
 THEN RAISE EXCEPTION 'invalid_payout' USING ERRCODE='22023'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
 at_time:=clock_timestamp();
 IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND user_id=actor
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>at_time)
 THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT * INTO o FROM public.treasury_payouts WHERE (environment,brand_id,buyer_id,request_key)=('production','fwd',actor,p_key);
 IF FOUND THEN
  IF (o.gross,o.destination,o.payout_network,o.payout_asset) IS DISTINCT FROM (p_gross,p_iban,'bank'::text,'IRR'::text)
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 ELSE
  IF NOT EXISTS (SELECT 1 FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',actor)
   AND enabled AND NOT admin_risk_blocked)
  THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
  SELECT * INTO p FROM public.production_irr_withdrawal_routes WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1;
  IF NOT FOUND OR NOT p.enabled OR at_time<p.starts_at OR at_time+interval '5 minutes'>p.expires_at OR p_gross>p.max_usd
   OR coalesce((SELECT stopped FROM public.treasury_payout_policy WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1),true)
  THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  SELECT custody_ref INTO v_custody_ref FROM public.treasury_native_accounts
   WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)=('production','fwd',p.custody_account,'IRR','bank',0,'custody');
  IF v_custody_ref IS NULL OR NOT EXISTS (SELECT 1 FROM public.treasury_native_accounts
   WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)=('production','fwd',p.clearing_account,'IRR','bank',0,'fx_clearing'))
  THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  SELECT version INTO fv FROM public.active_financial_policies WHERE environment='production' AND brand_id='fwd';
  IF NOT FOUND THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  fee:=public.round_production_ratio(p_gross::numeric*175,10000);
  rial:=public.round_production_ratio((p_gross::numeric-fee)*p.rial_per_usd,1000000);
  IF fee>=p_gross OR rial<=0 OR rial>999999999999 THEN RAISE EXCEPTION 'invalid_payout' USING ERRCODE='22023'; END IF;
  INSERT INTO public.treasury_payouts(environment,brand_id,buyer_id,request_key,destination,gross,fee,status,expires_at,
   policy_version,route_version,source_wallet,quote_at,quote_expires_at,payout_asset,payout_network,
   quote_rate,quote_rate_source,network_fee_estimate,network_fee_usd,payout_native,financial_policy_version)
  VALUES ('production','fwd',actor,p_key,p_iban,p_gross,fee::bigint,'preview',at_time+interval '5 minutes',
   fv,p.version,v_custody_ref,at_time,at_time+interval '5 minutes','IRR','bank',
   p.rial_per_usd::text,p.rate_source,0,0,rial,fv) RETURNING * INTO o;
 END IF;
 RETURN jsonb_build_object('id',o.id,'status',o.status,'grossUnits',o.gross::text,'feeUnits',o.fee::text,
 'rate',o.quote_rate,'rateSource',o.quote_rate_source,'rial',o.payout_native::text,
 'destination',o.destination,'expiresAt',o.expires_at);
END;
$$;

-- Caller holds the payout row lock. All reservation changes and quota changes
-- are in the same transaction. The bank lock serializes liquidity with settlements.
CREATE FUNCTION public.release_production_irr_withdrawal(p_id uuid,p_actor uuid,p_expire boolean)
RETURNS jsonb LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE o public.treasury_payouts%ROWTYPE; h public.financial_holds%ROWTYPE; buyer uuid;
BEGIN
 SELECT buyer_id INTO buyer FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',p_id) AND payout_network='bank' AND payout_asset='IRR';
 IF NOT FOUND OR (NOT p_expire AND buyer IS DISTINCT FROM p_actor) THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',buyer) FOR UPDATE;
 SELECT * INTO o FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',p_id) FOR UPDATE;
 IF p_expire AND o.expires_at>clock_timestamp() THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
 IF o.status IN ('cancelled','expired') THEN RETURN jsonb_build_object('id',p_id,'status',o.status); END IF;
 IF o.status NOT IN ('preview','reserved') OR o.dispatch_intent IS NOT NULL OR o.executor IS NOT NULL
 THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 IF o.status='reserved' THEN
  SELECT * INTO h FROM public.financial_holds WHERE (environment,brand_id,id)=('production','fwd',o.hold_id) FOR UPDATE;
  IF NOT FOUND OR h.status<>'reserved' THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
  UPDATE public.ledger_accounts SET reserved=reserved-h.amount WHERE (environment,brand_id,id)=('production','fwd',h.account_id) AND reserved>=h.amount;
  IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
  UPDATE public.usage_buckets SET reserved=reserved-h.quota_usd_amount
   WHERE (environment,brand_id,user_id,kind,month)=('production','fwd',buyer,'withdrawal',h.quota_month) AND reserved>=h.quota_usd_amount;
  IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
  UPDATE public.financial_holds SET status='released' WHERE (environment,brand_id,id)=('production','fwd',h.id);
 END IF;
 UPDATE public.treasury_payouts SET status=CASE WHEN expires_at<=clock_timestamp() THEN 'expired' ELSE 'cancelled' END
 WHERE (environment,brand_id,id)=('production','fwd',p_id) RETURNING * INTO o;
 INSERT INTO public.treasury_payout_audit(environment,brand_id,payout_id,actor_id,action,at)
 VALUES ('production','fwd',p_id,CASE WHEN p_expire THEN NULL ELSE p_actor END,
 CASE WHEN p_expire THEN 'expire' WHEN o.status='expired' THEN 'cancel_expired' ELSE 'cancel' END,clock_timestamp());
 RETURN jsonb_build_object('id',p_id,'status',o.status);
END;
$$;

CREATE FUNCTION public.progress_production_irr_withdrawal(p_token text,p_id uuid,p_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; o public.treasury_payouts%ROWTYPE; p public.production_irr_withdrawal_routes%ROWTYPE;
 w public.wallets%ROWTYPE; a public.ledger_accounts%ROWTYPE; fp public.financial_policies%ROWTYPE;
 month_at date; capacity bigint; hold uuid; balance_irr numeric; outstanding numeric;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF p_id IS NULL OR p_confirm IS NULL THEN RAISE EXCEPTION 'invalid_payout' USING ERRCODE='22023'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:production:payout-policy',0));
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:bank-liquidity',0));
 PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
 SELECT * INTO w FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',actor) FOR SHARE;
 SELECT * INTO o FROM public.treasury_payouts WHERE (environment,brand_id,id,buyer_id)=('production','fwd',p_id,actor)
 AND payout_network='bank' AND payout_asset='IRR' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND user_id=actor
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp())
 THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF NOT p_confirm THEN RETURN public.release_production_irr_withdrawal(p_id,actor,false); END IF;
 IF o.status='reserved' THEN RETURN jsonb_build_object('id',p_id,'status',o.status); END IF;
 IF o.status<>'preview' OR o.expires_at<=clock_timestamp() OR NOT w.enabled OR w.admin_risk_blocked
 THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
 SELECT * INTO p FROM public.production_irr_withdrawal_routes WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1;
 IF NOT FOUND OR NOT p.enabled OR p.version<>o.route_version OR clock_timestamp()>=p.expires_at
 OR coalesce((SELECT stopped FROM public.treasury_payout_policy WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1),true)
 OR NOT EXISTS (SELECT 1 FROM public.active_financial_policies WHERE (environment,brand_id,version)=('production','fwd',o.financial_policy_version))
 THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
 UPDATE public.production_payout_stepups SET consumed_at=clock_timestamp()
 WHERE environment='production' AND brand_id='fwd' AND user_id=actor AND payout_id=p_id
 AND session_digest=sha256(convert_to(p_token,'UTF8')) AND consumed_at IS NULL AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'payout_stepup_required' USING ERRCODE='P0001'; END IF;
 SELECT * INTO fp FROM public.financial_policies WHERE (environment,brand_id,version)=('production','fwd',o.financial_policy_version);
 IF NOT FOUND THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
 SELECT balance INTO balance_irr FROM public.treasury_native_balances WHERE (environment,brand_id,id)=('production','fwd',p.custody_account)
 AND asset='IRR' AND network='bank' AND precision_digits=0 AND purpose='custody';
 IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM public.treasury_native_accounts WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)=
 ('production','fwd',p.clearing_account,'IRR','bank',0,'fx_clearing')) THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
 SELECT coalesce(sum(t.payout_native),0) INTO outstanding FROM public.treasury_payouts t JOIN public.production_irr_withdrawal_routes r
 ON (r.environment,r.brand_id,r.version)=(t.environment,t.brand_id,t.route_version)
 WHERE t.environment='production' AND t.brand_id='fwd' AND t.payout_network='bank' AND t.payout_asset='IRR'
 AND r.custody_account=p.custody_account AND t.status IN ('reserved','submitting','submitted','unknown');
 IF balance_irr<outstanding+o.payout_native THEN RAISE EXCEPTION 'insufficient_liquidity' USING ERRCODE='P0001'; END IF;
 SELECT * INTO a FROM public.ledger_accounts WHERE (environment,brand_id,owner_id,purpose,currency)=
 ('production','fwd',actor,'wallet','USD') AND service_id IS NULL FOR UPDATE;
 IF NOT FOUND OR a.balance-a.reserved<o.gross THEN RAISE EXCEPTION 'insufficient_funds' USING ERRCODE='P0001'; END IF;
 month_at:=date_trunc('month',clock_timestamp() AT TIME ZONE 'Europe/Istanbul')::date;
 capacity:=CASE WHEN w.verified THEN fp.withdrawal_verified ELSE fp.withdrawal_unverified END;
 INSERT INTO public.usage_buckets(environment,brand_id,user_id,kind,month) VALUES ('production','fwd',actor,'withdrawal',month_at) ON CONFLICT DO NOTHING;
 UPDATE public.usage_buckets SET reserved=reserved+o.gross WHERE (environment,brand_id,user_id,kind,month)=
 ('production','fwd',actor,'withdrawal',month_at) AND reserved::numeric+consumed+o.gross<=capacity;
 IF NOT FOUND THEN RAISE EXCEPTION 'treasury_limit' USING ERRCODE='P0001'; END IF;
 UPDATE public.ledger_accounts SET reserved=reserved+o.gross WHERE (environment,brand_id,id)=('production','fwd',a.id);
 INSERT INTO public.financial_holds(environment,brand_id,user_id,account_id,currency,amount,quota_kind,quota_month,quota_usd_amount,policy_version)
 VALUES ('production','fwd',actor,a.id,'USD',o.gross,'withdrawal',month_at,o.gross,o.financial_policy_version) RETURNING id INTO hold;
 UPDATE public.treasury_payouts SET status='reserved',hold_id=hold,quota_month=month_at WHERE (environment,brand_id,id)=('production','fwd',p_id);
 INSERT INTO public.treasury_payout_audit(environment,brand_id,payout_id,actor_id,action,at) VALUES ('production','fwd',p_id,actor,'reserve',clock_timestamp());
 RETURN jsonb_build_object('id',p_id,'status','reserved');
END;
$$;

CREATE FUNCTION public.review_production_irr_withdrawal(p_token text,p_id uuid,p_approve boolean,p_evidence text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; o public.treasury_payouts%ROWTYPE; h public.financial_holds%ROWTYPE;
 prior public.production_irr_withdrawal_reviews%ROWTYPE;
BEGIN
 actor:=public.production_settlement_actor(p_token,'reviewer');
 IF p_id IS NULL OR p_approve IS NULL OR p_evidence IS NULL OR p_evidence !~ '^[A-Za-z0-9._:-]{1,100}$'
 THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:bank-liquidity',0));
 SELECT * INTO o FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',p_id)
 AND payout_network='bank' AND payout_asset='IRR' FOR UPDATE;
 IF NOT FOUND OR actor=o.buyer_id THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 PERFORM public.production_settlement_actor(p_token,'reviewer');
 IF o.status='cancelled' AND NOT p_approve AND EXISTS (
  SELECT 1 FROM public.production_irr_withdrawal_results WHERE (environment,brand_id,payout_id,observer,evidence_ref)=
   ('production','fwd',p_id,actor,p_evidence) AND NOT confirmed AND bank_reference IS NULL)
 THEN RETURN jsonb_build_object('id',p_id,'status','cancelled','approved',false); END IF;
 SELECT * INTO prior FROM public.production_irr_withdrawal_reviews WHERE (environment,brand_id,payout_id)=('production','fwd',p_id);
 IF FOUND THEN
  IF NOT p_approve OR (prior.reviewer,prior.evidence_ref) IS DISTINCT FROM (actor,p_evidence)
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN jsonb_build_object('id',p_id,'status',o.status,'approved',true);
 END IF;
 IF o.status<>'reserved' OR o.dispatch_intent IS NOT NULL
 THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
 IF p_approve THEN
  INSERT INTO public.production_irr_withdrawal_reviews(environment,brand_id,payout_id,reviewer,evidence_ref)
  VALUES ('production','fwd',p_id,actor,p_evidence);
 ELSE
  -- A rejection is final only before any dispatch intent.
  SELECT * INTO h FROM public.financial_holds WHERE (environment,brand_id,id)=('production','fwd',o.hold_id) FOR UPDATE;
  IF NOT FOUND OR h.status<>'reserved' THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
  UPDATE public.ledger_accounts SET reserved=reserved-h.amount WHERE (environment,brand_id,id)=('production','fwd',h.account_id) AND reserved>=h.amount;
  IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
  UPDATE public.usage_buckets SET reserved=reserved-h.quota_usd_amount WHERE (environment,brand_id,user_id,kind,month)=
   ('production','fwd',h.user_id,h.quota_kind,h.quota_month) AND reserved>=h.quota_usd_amount;
  IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
  UPDATE public.financial_holds SET status='released' WHERE (environment,brand_id,id)=('production','fwd',h.id);
  UPDATE public.treasury_payouts SET status='cancelled' WHERE (environment,brand_id,id)=('production','fwd',p_id);
  INSERT INTO public.production_irr_withdrawal_results(environment,brand_id,payout_id,observer,confirmed,evidence_ref)
   VALUES ('production','fwd',p_id,actor,false,p_evidence);
 END IF;
 INSERT INTO public.treasury_payout_audit(environment,brand_id,payout_id,actor_id,action,at)
 VALUES ('production','fwd',p_id,actor,CASE WHEN p_approve THEN 'irr_approved' ELSE 'irr_rejected' END,clock_timestamp());
 RETURN jsonb_build_object('id',p_id,'status',CASE WHEN p_approve THEN 'reserved' ELSE 'cancelled' END,'approved',p_approve);
END;
$$;

CREATE FUNCTION public.begin_production_irr_withdrawal(p_token text,p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; o public.treasury_payouts%ROWTYPE; p public.production_irr_withdrawal_routes%ROWTYPE;
 reviewer uuid; bal numeric; needed numeric;
BEGIN
 actor:=public.production_settlement_actor(p_token,'executor');
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:production:payout-policy',0));
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:bank-liquidity',0));
 SELECT * INTO o FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',p_id)
 AND payout_network='bank' AND payout_asset='IRR' FOR UPDATE;
 IF NOT FOUND OR actor=o.buyer_id THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 SELECT r.reviewer INTO reviewer FROM public.production_irr_withdrawal_reviews r
 WHERE (r.environment,r.brand_id,r.payout_id)=('production','fwd',p_id);
 IF reviewer IS NULL OR reviewer=actor OR NOT EXISTS (SELECT 1 FROM public.treasury_treasury_roles
 WHERE (environment,brand_id,user_id,role)=('production','fwd',reviewer,'reviewer')) THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 IF o.status IN ('submitting','submitted','unknown') AND o.executor=actor THEN
  RETURN jsonb_build_object('id',p_id,'status',o.status,'newIntent',false,'retryExternal',false);
 END IF;
 IF o.status<>'reserved' OR o.dispatch_intent IS NOT NULL OR o.executor IS NOT NULL
 THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 SELECT * INTO p FROM public.production_irr_withdrawal_routes WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1;
 IF NOT FOUND OR NOT p.enabled OR p.version<>o.route_version OR clock_timestamp()>=p.expires_at
 OR coalesce((SELECT stopped FROM public.treasury_payout_policy WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1),true)
 OR NOT EXISTS (SELECT 1 FROM public.active_financial_policies WHERE (environment,brand_id,version)=('production','fwd',o.financial_policy_version))
 OR NOT EXISTS (SELECT 1 FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',o.buyer_id) AND enabled AND NOT admin_risk_blocked)
 THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
 SELECT balance INTO bal FROM public.treasury_native_balances WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)=
 ('production','fwd',p.custody_account,'IRR','bank',0,'custody');
 IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM public.treasury_native_accounts WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)=
 ('production','fwd',p.clearing_account,'IRR','bank',0,'fx_clearing')) THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
 SELECT coalesce(sum(t.payout_native),0) INTO needed FROM public.treasury_payouts t JOIN public.production_irr_withdrawal_routes r
 ON (r.environment,r.brand_id,r.version)=(t.environment,t.brand_id,t.route_version)
 WHERE t.environment='production' AND t.brand_id='fwd' AND t.payout_network='bank' AND t.payout_asset='IRR'
 AND r.custody_account=p.custody_account AND t.status IN ('reserved','submitting','submitted','unknown');
 IF bal IS NULL OR bal<needed THEN RAISE EXCEPTION 'insufficient_liquidity' USING ERRCODE='P0001'; END IF;
 PERFORM public.production_settlement_actor(p_token,'executor');
 UPDATE public.treasury_payouts SET status='submitting',executor=actor,dispatch_intent=id
 WHERE (environment,brand_id,id)=('production','fwd',p_id);
 INSERT INTO public.treasury_payout_audit(environment,brand_id,payout_id,actor_id,action,at)
 VALUES ('production','fwd',p_id,actor,'dispatch_intent',clock_timestamp());
 RETURN jsonb_build_object('id',p_id,'status','submitting','newIntent',true,'retryExternal',false,
 'destination',o.destination,'rial',o.payout_native::text);
END;
$$;

CREATE FUNCTION public.decide_production_irr_withdrawal(p_token text,p_id uuid,p_confirm boolean,p_bank_ref text,p_evidence text,p_reference text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; o public.treasury_payouts%ROWTYPE; h public.financial_holds%ROWTYPE;
 r public.production_irr_withdrawal_routes%ROWTYPE; prior public.production_irr_withdrawal_results%ROWTYPE;
 reviewer uuid; fee_acct uuid; clearing uuid; j uuid; n uuid;
BEGIN
 actor:=public.production_settlement_actor(p_token,'evidence');
 IF p_id IS NULL OR p_confirm IS NULL OR p_evidence IS NULL OR p_evidence !~ '^[A-Za-z0-9._:-]{1,100}$'
 OR (p_bank_ref IS NOT NULL AND p_bank_ref !~ '^[A-Z0-9._:-]{1,100}$') OR (p_confirm AND p_bank_ref IS NULL) OR (NOT p_confirm AND p_bank_ref IS NOT NULL)
 OR p_reference IS NULL OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
 THEN RAISE EXCEPTION 'invalid_evidence' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:production:payout-policy',0));
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:bank-liquidity',0));
 SELECT * INTO o FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',p_id)
 AND payout_network='bank' AND payout_asset='IRR' FOR UPDATE;
 SELECT v.reviewer INTO reviewer FROM public.production_irr_withdrawal_reviews v
 WHERE (v.environment,v.brand_id,v.payout_id)=('production','fwd',p_id);
 IF o.id IS NULL OR o.executor IS NULL OR reviewer IS NULL OR actor IN (o.executor,reviewer,o.buyer_id)
 THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 PERFORM public.production_settlement_actor(p_token,'evidence');
 SELECT * INTO prior FROM public.production_irr_withdrawal_results WHERE (environment,brand_id,payout_id)=('production','fwd',p_id);
 IF FOUND THEN
  IF (prior.observer,prior.confirmed,prior.bank_reference,prior.evidence_ref) IS DISTINCT FROM (actor,p_confirm,p_bank_ref,p_evidence)
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN jsonb_build_object('id',p_id,'status',o.status,'journal',prior.journal_id);
 END IF;
 IF o.status NOT IN ('submitting','submitted','unknown') OR o.dispatch_intent IS NULL
 THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 SELECT * INTO r FROM public.production_irr_withdrawal_routes WHERE (environment,brand_id,version)=('production','fwd',o.route_version);
 IF NOT FOUND THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
 SELECT * INTO h FROM public.financial_holds WHERE (environment,brand_id,id)=('production','fwd',o.hold_id) FOR UPDATE;
 IF NOT FOUND OR h.status<>'reserved' THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
 PERFORM id FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd' AND currency='USD'
 AND (id=h.account_id OR (purpose IN ('fee','fx_clearing') AND owner_id IS NULL AND service_id IS NULL)) ORDER BY id FOR UPDATE;
 UPDATE public.ledger_accounts SET reserved=reserved-h.amount WHERE (environment,brand_id,id)=('production','fwd',h.account_id) AND reserved>=h.amount;
 IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
 UPDATE public.usage_buckets SET reserved=reserved-h.quota_usd_amount,consumed=consumed+CASE WHEN p_confirm THEN h.quota_usd_amount ELSE 0 END
 WHERE (environment,brand_id,user_id,kind,month)=('production','fwd',h.user_id,h.quota_kind,h.quota_month) AND reserved>=h.quota_usd_amount;
 IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
 IF p_confirm THEN
  IF EXISTS (SELECT 1 FROM public.treasury_bank_statement WHERE (environment,brand_id,bank_reference)=('production','fwd',p_bank_ref))
  THEN RAISE EXCEPTION 'duplicate_bank_reference' USING ERRCODE='23505'; END IF;
  SELECT id INTO fee_acct FROM public.ledger_accounts WHERE (environment,brand_id,purpose,currency)=('production','fwd','fee','USD') AND owner_id IS NULL AND service_id IS NULL;
  SELECT id INTO clearing FROM public.ledger_accounts WHERE (environment,brand_id,purpose,currency)=('production','fwd','fx_clearing','USD') AND owner_id IS NULL AND service_id IS NULL;
  IF fee_acct IS NULL OR clearing IS NULL THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'journal') ON CONFLICT DO NOTHING;
  IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
  INSERT INTO public.journals(environment,brand_id,kind,reference) VALUES ('production','fwd','treasury_withdrawal',p_reference) RETURNING id INTO j;
  INSERT INTO public.ledger_entries VALUES ('production','fwd',j,1,h.account_id,'USD','debit',o.gross),
   ('production','fwd',j,2,clearing,'USD','credit',o.gross-o.fee);
  IF o.fee>0 THEN INSERT INTO public.ledger_entries VALUES ('production','fwd',j,3,fee_acct,'USD','credit',o.fee); END IF;
  UPDATE public.journals SET posted=true WHERE (environment,brand_id,id)=('production','fwd',j);
  -- The same bank reference namespace is used for deposits and withdrawals.
  INSERT INTO public.treasury_native_journals(environment,brand_id,source,external_reference,liability_journal)
  VALUES ('production','fwd','irr_bank',p_bank_ref,j) RETURNING id INTO n;
  INSERT INTO public.treasury_native_entries VALUES
   ('production','fwd',n,1,r.clearing_account,'IRR','bank',0,'debit',o.payout_native),
   ('production','fwd',n,2,r.custody_account,'IRR','bank',0,'credit',o.payout_native);
 END IF;
 UPDATE public.financial_holds SET status=CASE WHEN p_confirm THEN 'captured' ELSE 'released' END,captured_journal=j
 WHERE (environment,brand_id,id)=('production','fwd',h.id);
 UPDATE public.treasury_payouts SET status=CASE WHEN p_confirm THEN 'confirmed' ELSE 'failed_final' END,
 reference=CASE WHEN p_confirm THEN p_reference ELSE NULL END WHERE (environment,brand_id,id)=('production','fwd',p_id);
 INSERT INTO public.production_irr_withdrawal_results(environment,brand_id,payout_id,observer,confirmed,bank_reference,evidence_ref,journal_id)
 VALUES ('production','fwd',p_id,actor,p_confirm,p_bank_ref,p_evidence,j);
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

CREATE FUNCTION public.read_production_customer_irr_withdrawals(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; items jsonb;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT coalesce(jsonb_agg(q.item ORDER BY q.at DESC),'[]'::jsonb) INTO items FROM (
  SELECT o.quote_at at,jsonb_build_object('id',o.id,'status',o.status,'grossUnits',o.gross::text,
   'rial',o.payout_native::text,'canCancel',o.status IN ('preview','reserved') AND o.dispatch_intent IS NULL) item
  FROM public.treasury_payouts o WHERE (o.environment,o.brand_id,o.buyer_id)=('production','fwd',actor)
   AND o.payout_network='bank' AND o.payout_asset='IRR' ORDER BY o.quote_at DESC LIMIT 100
 ) q;
 RETURN jsonb_build_object('items',items);
END;
$$;

CREATE FUNCTION public.read_production_irr_withdrawal_queue(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; reviewer boolean; executor boolean; observer boolean; items jsonb;
BEGIN
 BEGIN
  actor:=public.production_settlement_actor(p_token,'reviewer');
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM<>'treasury_restricted' THEN RAISE; END IF;
  BEGIN
   actor:=public.production_settlement_actor(p_token,'executor');
  EXCEPTION WHEN raise_exception THEN
   IF SQLERRM<>'treasury_restricted' THEN RAISE; END IF;
   actor:=public.production_settlement_actor(p_token,'evidence');
  END;
 END;
 SELECT EXISTS(SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',actor,'reviewer')),
 EXISTS(SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',actor,'executor')),
 EXISTS(SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id,role)=('production','fwd',actor,'evidence'))
 INTO reviewer,executor,observer;
 SELECT coalesce(jsonb_agg(q.item ORDER BY q.at),'[]'::jsonb) INTO items FROM (
  SELECT o.quote_at at,jsonb_build_object('id',o.id,'status',o.status,'destination',o.destination,'rial',o.payout_native::text,
   'grossUnits',o.gross::text,'feeUnits',o.fee::text,'approved',r.reviewer IS NOT NULL,
   'canReview',reviewer AND r.reviewer IS NULL AND o.status='reserved' AND o.buyer_id<>actor,
   'canBegin',executor AND r.reviewer IS NOT NULL AND r.reviewer<>actor AND o.buyer_id<>actor AND o.status='reserved',
   'canDecide',observer AND o.executor IS NOT NULL AND o.executor<>actor AND r.reviewer<>actor AND o.buyer_id<>actor
     AND o.status IN ('submitting','submitted','unknown')) item
  FROM public.treasury_payouts o LEFT JOIN public.production_irr_withdrawal_reviews r
  ON (r.environment,r.brand_id,r.payout_id)=(o.environment,o.brand_id,o.id)
  WHERE o.environment='production' AND o.brand_id='fwd' AND o.payout_network='bank' AND o.payout_asset='IRR'
   AND o.status IN ('reserved','submitting','submitted','unknown') ORDER BY o.quote_at LIMIT 100
 ) q;
 RETURN jsonb_build_object('items',items);
END;
$$;
REVOKE ALL ON FUNCTION public.valid_production_irr_iban(text),public.preview_production_irr_withdrawal(text,text,bigint,text),
 public.progress_production_irr_withdrawal(text,uuid,boolean),public.release_production_irr_withdrawal(uuid,uuid,boolean),
 public.review_production_irr_withdrawal(text,uuid,boolean,text),public.begin_production_irr_withdrawal(text,uuid),
 public.decide_production_irr_withdrawal(text,uuid,boolean,text,text,text),public.read_production_irr_withdrawal_queue(text),public.read_production_customer_irr_withdrawals(text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_treasury_executor;
ALTER FUNCTION public.valid_production_irr_iban(text) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.preview_production_irr_withdrawal(text,text,bigint,text) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.progress_production_irr_withdrawal(text,uuid,boolean) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.release_production_irr_withdrawal(uuid,uuid,boolean) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.review_production_irr_withdrawal(text,uuid,boolean,text) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.begin_production_irr_withdrawal(text,uuid) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.decide_production_irr_withdrawal(text,uuid,boolean,text,text,text) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.read_production_customer_irr_withdrawals(text) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.read_production_irr_withdrawal_queue(text) OWNER TO fwd_treasury_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_treasury_executor;
GRANT EXECUTE ON FUNCTION public.preview_production_irr_withdrawal(text,text,bigint,text),
 public.progress_production_irr_withdrawal(text,uuid,boolean),public.read_production_customer_irr_withdrawals(text) TO fwd_runtime;
GRANT EXECUTE ON FUNCTION public.review_production_irr_withdrawal(text,uuid,boolean,text),
 public.begin_production_irr_withdrawal(text,uuid),public.decide_production_irr_withdrawal(text,uuid,boolean,text,text,text),
 public.read_production_irr_withdrawal_queue(text) TO fwd_treasury_review_runtime;
-- Route the existing expiry worker to the correct release implementation.

CREATE OR REPLACE FUNCTION public.release_production_wallet_payout(p_id uuid,p_actor uuid,p_expire boolean)
RETURNS jsonb LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE o public.treasury_payouts%ROWTYPE; h public.financial_holds%ROWTYPE; buyer uuid; action text;
BEGIN
 SELECT buyer_id INTO buyer FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',p_id) AND payout_network='TRON') OR (NOT p_expire AND buyer IS DISTINCT FROM p_actor)
 THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',buyer) FOR UPDATE;
 SELECT * INTO o FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',p_id) FOR UPDATE;
 IF p_expire AND o.expires_at>clock_timestamp() THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
 IF o.status IN ('cancelled','expired') THEN RETURN jsonb_build_object('id',o.id,'status',o.status); END IF;
 IF o.status NOT IN ('preview','reserved') OR o.dispatch_intent IS NOT NULL OR o.executor IS NOT NULL
 THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 IF o.status='reserved' THEN
  SELECT * INTO h FROM public.financial_holds WHERE (environment,brand_id,id)=('production','fwd',o.hold_id) FOR UPDATE;
  IF NOT FOUND OR h.status<>'reserved' THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
  UPDATE public.ledger_accounts SET reserved=reserved-h.amount WHERE (environment,brand_id,id)=('production','fwd',h.account_id) AND reserved>=h.amount;
  IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
  UPDATE public.usage_buckets SET reserved=reserved-h.quota_usd_amount
   WHERE (environment,brand_id,user_id,kind,month)=('production','fwd',buyer,'withdrawal',h.quota_month) AND reserved>=h.quota_usd_amount;
  IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
  PERFORM asset FROM public.treasury_payout_inventory WHERE environment='production' AND brand_id='fwd' AND network='TRON'
   AND asset IN (o.payout_contract,'TRX') ORDER BY asset FOR UPDATE;
  UPDATE public.treasury_payout_inventory SET available=available+o.payout_native,held=held-o.payout_native
   WHERE (environment,brand_id,asset,network)=('production','fwd',o.payout_contract,'TRON') AND held>=o.payout_native;
  IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
  UPDATE public.treasury_payout_inventory SET available=available+o.network_fee_estimate,held=held-o.network_fee_estimate
   WHERE (environment,brand_id,asset,network)=('production','fwd','TRX','TRON') AND held>=o.network_fee_estimate;
  IF NOT FOUND THEN RAISE EXCEPTION 'invalid_hold' USING ERRCODE='23514'; END IF;
  UPDATE public.financial_holds SET status='released' WHERE (environment,brand_id,id)=('production','fwd',h.id);
 END IF;
 UPDATE public.treasury_payouts SET status=CASE WHEN expires_at<=clock_timestamp() THEN 'expired' ELSE 'cancelled' END
 WHERE (environment,brand_id,id)=('production','fwd',p_id) RETURNING * INTO o;
 action:=CASE WHEN p_expire THEN 'expire' WHEN o.status='expired' THEN 'cancel_expired' ELSE 'cancel' END;
 INSERT INTO public.treasury_payout_audit(environment,brand_id,payout_id,actor_id,action,at)
 VALUES ('production','fwd',p_id,CASE WHEN p_expire THEN NULL ELSE p_actor END,action,clock_timestamp());
 RETURN jsonb_build_object('id',o.id,'status',o.status);
END;
$$;

CREATE OR REPLACE FUNCTION public.expire_production_wallet_payouts(p_limit integer) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE item record; n integer:=0;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'invalid_payout' USING ERRCODE='22023'; END IF;
 FOR item IN SELECT id,buyer_id FROM public.treasury_payouts WHERE environment='production' AND brand_id='fwd'
  AND (status='preview' OR (status='reserved' AND payout_network IS DISTINCT FROM 'bank')) AND expires_at<=clock_timestamp() AND dispatch_intent IS NULL AND executor IS NULL
  ORDER BY buyer_id,id LIMIT p_limit
 LOOP
  PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',item.buyer_id) FOR UPDATE SKIP LOCKED;
  IF NOT FOUND THEN CONTINUE; END IF;
  -- Recheck after acquiring the buyer lock.
  IF EXISTS (SELECT 1 FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',item.id)
    AND (status='preview' OR (status='reserved' AND payout_network IS DISTINCT FROM 'bank')) AND dispatch_intent IS NULL AND executor IS NULL AND expires_at<=clock_timestamp()) THEN
   IF EXISTS (SELECT 1 FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',item.id) AND payout_network='bank' AND payout_asset='IRR') THEN
    PERFORM public.release_production_irr_withdrawal(item.id,NULL,true);
   ELSE PERFORM public.release_production_wallet_payout(item.id,NULL,true); END IF; n:=n+1;
  END IF;
 END LOOP;
 RETURN n;
END;
$$;

CREATE OR REPLACE FUNCTION public.progress_production_wallet_payout(p_token text,p_id uuid,p_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; o public.treasury_payouts%ROWTYPE; p public.production_payout_routes%ROWTYPE;
 w public.wallets%ROWTYPE; a public.ledger_accounts%ROWTYPE; h public.financial_holds%ROWTYPE;
 fp public.financial_policies%ROWTYPE; month_at date; capacity bigint; hold uuid; action text;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF p_id IS NULL OR p_confirm IS NULL THEN RAISE EXCEPTION 'invalid_payout' USING ERRCODE='22023'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
 SELECT * INTO w FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',actor) FOR SHARE;
 SELECT * INTO o FROM public.treasury_payouts WHERE (environment,brand_id,id,buyer_id)=('production','fwd',p_id,actor) FOR UPDATE;
 IF NOT FOUND OR o.payout_network IS DISTINCT FROM 'TRON' THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND user_id=actor
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp())
 THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF p_confirm AND o.status='reserved' OR NOT p_confirm AND o.status IN ('cancelled','expired') THEN
  RETURN jsonb_build_object('id',o.id,'status',o.status);
 END IF;
 IF p_confirm THEN
  PERFORM pg_advisory_xact_lock(hashtextextended('fwd:production:payout-policy',0));
  IF o.status<>'preview' OR o.expires_at<=clock_timestamp() OR NOT w.enabled OR w.admin_risk_blocked
  THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
  SELECT * INTO p FROM public.production_payout_routes WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1;
  IF NOT FOUND OR NOT p.enabled OR p.version<>o.route_version OR clock_timestamp()>=p.expires_at
  OR coalesce((SELECT stopped FROM public.treasury_payout_policy WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1),true)
  OR NOT EXISTS (SELECT 1 FROM public.active_financial_policies WHERE (environment,brand_id,version)=('production','fwd',o.financial_policy_version))
  THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  SELECT * INTO fp FROM public.financial_policies WHERE (environment,brand_id,version)=('production','fwd',o.financial_policy_version);
  IF NOT FOUND THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  UPDATE public.production_payout_stepups SET consumed_at=clock_timestamp()
   WHERE environment='production' AND brand_id='fwd' AND user_id=actor AND payout_id=p_id
   AND session_digest=sha256(convert_to(p_token,'UTF8')) AND consumed_at IS NULL AND expires_at>clock_timestamp();
  IF NOT FOUND THEN RAISE EXCEPTION 'payout_stepup_required' USING ERRCODE='P0001'; END IF;
  month_at:=date_trunc('month',clock_timestamp() AT TIME ZONE 'Europe/Istanbul')::date;
  capacity:=CASE WHEN w.verified THEN fp.withdrawal_verified ELSE fp.withdrawal_unverified END;
  SELECT * INTO a FROM public.ledger_accounts WHERE (environment,brand_id,owner_id,purpose,currency)=('production','fwd',actor,'wallet','USD')
   AND service_id IS NULL FOR UPDATE;
  IF NOT FOUND OR a.balance-a.reserved<o.gross THEN RAISE EXCEPTION 'insufficient_funds' USING ERRCODE='P0001'; END IF;
  INSERT INTO public.usage_buckets(environment,brand_id,user_id,kind,month) VALUES ('production','fwd',actor,'withdrawal',month_at) ON CONFLICT DO NOTHING;
  UPDATE public.usage_buckets SET reserved=reserved+o.gross WHERE (environment,brand_id,user_id,kind,month)=('production','fwd',actor,'withdrawal',month_at)
   AND reserved::numeric+consumed+o.gross<=capacity;
  IF NOT FOUND THEN RAISE EXCEPTION 'treasury_limit' USING ERRCODE='P0001'; END IF;
  PERFORM asset FROM public.treasury_payout_inventory WHERE environment='production' AND brand_id='fwd' AND network='TRON'
   AND asset IN (o.payout_contract,'TRX') ORDER BY asset FOR UPDATE;
  UPDATE public.treasury_payout_inventory SET available=available-o.payout_native,held=held+o.payout_native
   WHERE (environment,brand_id,asset,network,precision)=('production','fwd',o.payout_contract,'TRON',6) AND available>=o.payout_native;
  IF NOT FOUND THEN RAISE EXCEPTION 'insufficient_liquidity' USING ERRCODE='P0001'; END IF;
  UPDATE public.treasury_payout_inventory SET available=available-o.network_fee_estimate,held=held+o.network_fee_estimate
   WHERE (environment,brand_id,asset,network)=('production','fwd','TRX','TRON') AND available>=o.network_fee_estimate;
  IF NOT FOUND THEN RAISE EXCEPTION 'insufficient_liquidity' USING ERRCODE='P0001'; END IF;
  UPDATE public.ledger_accounts SET reserved=reserved+o.gross WHERE (environment,brand_id,id)=('production','fwd',a.id);
  INSERT INTO public.financial_holds(environment,brand_id,user_id,account_id,currency,amount,quota_kind,quota_month,quota_usd_amount,policy_version)
  VALUES ('production','fwd',actor,a.id,'USD',o.gross,'withdrawal',month_at,o.gross,o.financial_policy_version) RETURNING id INTO hold;
  UPDATE public.treasury_payouts SET status='reserved',hold_id=hold,quota_month=month_at WHERE (environment,brand_id,id)=('production','fwd',p_id);
  action:='reserve';
 ELSE
  RETURN public.release_production_wallet_payout(p_id,actor,false);
 END IF;
 INSERT INTO public.treasury_payout_audit(environment,brand_id,payout_id,actor_id,action,at)
 VALUES ('production','fwd',p_id,actor,action,clock_timestamp());
 SELECT * INTO o FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',p_id);
 RETURN jsonb_build_object('id',o.id,'status',o.status);
END;
$$;

CREATE OR REPLACE FUNCTION public.begin_production_wallet_payout(p_token text,p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; o public.treasury_payouts%ROWTYPE; p public.production_payout_routes%ROWTYPE;
 r public.production_payout_account_routes%ROWTYPE; fresh boolean:=false; bal numeric; needed numeric;
BEGIN
 actor:=public.production_settlement_actor(p_token,'executor');
 IF p_id IS NULL THEN RAISE EXCEPTION 'invalid_payout' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:production:payout-policy',0));
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:bank-liquidity',0));
 SELECT * INTO o FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',p_id) FOR UPDATE;
 IF NOT FOUND OR o.payout_network IS DISTINCT FROM 'TRON' THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 IF o.status IN ('submitting','submitted','unknown') AND o.executor=actor THEN
  RETURN jsonb_build_object('id',p_id,'status',o.status,'newIntent',false,'retryExternal',false);
 END IF;
 IF o.status<>'reserved' OR o.dispatch_intent IS NOT NULL OR o.executor IS NOT NULL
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

CREATE OR REPLACE FUNCTION public.decide_production_wallet_payout(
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
 IF NOT FOUND OR o.payout_network IS DISTINCT FROM 'TRON' OR o.executor IS NULL OR o.executor=actor THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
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

CREATE OR REPLACE FUNCTION public.read_production_wallet_payout_queue(p_token text) RETURNS jsonb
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
   AND o.status IN ('reserved','submitting','submitted','unknown') AND o.payout_network='TRON' AND o.payout_native IS NOT NULL
  ORDER BY o.quote_at LIMIT 100
 ) q;
 RETURN jsonb_build_object('items',items);
END;
$$;
COMMIT;
