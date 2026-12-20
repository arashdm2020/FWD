-- Wallet withdrawal quotes and reservations. Dispatch requires a separately verified provider.
BEGIN;
CREATE ROLE fwd_payout_expiry_runtime NOLOGIN NOINHERIT;
GRANT USAGE ON SCHEMA public TO fwd_payout_expiry_runtime;
CREATE TABLE public.production_payout_routes (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,version integer NOT NULL CHECK(version>0),
 enabled boolean NOT NULL,contract text NOT NULL CHECK(contract ~ '^41[0-9a-f]{40}$'),
 source_wallet text NOT NULL CHECK(source_wallet ~ '^41[0-9a-f]{40}$'),
 usd_numerator bigint NOT NULL CHECK(usd_numerator>0),native_denominator bigint NOT NULL CHECK(native_denominator>0),
 network_fee_usd bigint NOT NULL CHECK(network_fee_usd>=0),network_fee_native numeric(78,0) NOT NULL CHECK(network_fee_native>0),
 rate_source text NOT NULL CHECK(rate_source ~ '^[A-Za-z0-9._-]{1,100}$'),
 starts_at timestamptz NOT NULL,expires_at timestamptz NOT NULL CHECK(expires_at>starts_at),
 max_usd bigint NOT NULL CHECK(max_usd>0),approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 1 AND 100),
 PRIMARY KEY(environment,brand_id,version),FOREIGN KEY(environment,brand_id) REFERENCES public.brands
);
CREATE TRIGGER payout_route_immutable BEFORE UPDATE OR DELETE ON public.production_payout_routes
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
ALTER TABLE public.treasury_payouts ADD COLUMN network_fee_usd bigint CHECK(network_fee_usd>=0),
 ADD COLUMN payout_native numeric(78,0) CHECK(payout_native>0),
 ADD COLUMN financial_policy_version integer,ADD COLUMN quota_month date;
GRANT SELECT ON public.production_payout_routes,public.treasury_payouts,public.treasury_payout_inventory,
 public.treasury_payout_policy,public.financial_policies,public.active_financial_policies,public.usage_buckets,
 public.financial_holds,public.ledger_accounts,public.wallets,public.users,public.sessions TO fwd_treasury_executor;
GRANT INSERT ON public.treasury_payouts,public.treasury_payout_audit,public.financial_holds,public.usage_buckets TO fwd_treasury_executor;
GRANT UPDATE (status,hold_id,quota_month) ON public.treasury_payouts TO fwd_treasury_executor;
GRANT UPDATE (status) ON public.financial_holds TO fwd_treasury_executor;
GRANT UPDATE (reserved) ON public.usage_buckets,public.ledger_accounts TO fwd_treasury_executor;
GRANT UPDATE (available,held) ON public.treasury_payout_inventory TO fwd_treasury_executor;

GRANT SELECT,UPDATE(consumed_at) ON public.production_payout_stepups TO fwd_treasury_executor;
CREATE FUNCTION public.round_production_ratio(n numeric,d numeric) RETURNS numeric
LANGUAGE sql IMMUTABLE STRICT SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT div(n,d)+CASE WHEN 2*mod(n,d)>d OR (2*mod(n,d)=d AND mod(div(n,d),2)=1) THEN 1 ELSE 0 END
$$;
CREATE FUNCTION public.preview_production_wallet_payout(p_token text,p_key text,p_gross bigint,p_destination text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; p public.production_payout_routes%ROWTYPE; o public.treasury_payouts%ROWTYPE;
 fee numeric; net numeric; native numeric; at_time timestamptz; fv integer;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._-]{1,100}$' OR p_gross IS NULL OR p_gross<=0
 OR p_destination IS NULL OR p_destination !~ '^41[0-9a-f]{40}$'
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
  IF (o.gross,o.destination) IS DISTINCT FROM (p_gross,p_destination) THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 ELSE
  IF NOT EXISTS (SELECT 1 FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',actor)
   AND enabled AND NOT admin_risk_blocked) THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
  SELECT * INTO p FROM public.production_payout_routes WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1;
  IF NOT FOUND OR NOT p.enabled OR at_time<p.starts_at OR at_time+interval '5 minutes'>p.expires_at OR p_gross>p.max_usd
  OR coalesce((SELECT stopped FROM public.treasury_payout_policy WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1),true)
  THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  SELECT version INTO fv FROM public.active_financial_policies WHERE environment='production' AND brand_id='fwd';
  IF NOT FOUND THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  fee:=public.round_production_ratio(p_gross::numeric*175,10000);
  net:=p_gross-fee-p.network_fee_usd;
  IF net<=0 OR mod(net*p.native_denominator,p.usd_numerator)<>0
  THEN RAISE EXCEPTION 'invalid_payout' USING ERRCODE='22023'; END IF;
  native:=div(net*p.native_denominator,p.usd_numerator);
  IF native<=0 OR native>=1e30 THEN RAISE EXCEPTION 'invalid_payout' USING ERRCODE='22023'; END IF;
  INSERT INTO public.treasury_payouts(environment,brand_id,buyer_id,request_key,destination,gross,fee,status,expires_at,
   policy_version,route_version,source_wallet,quote_at,quote_expires_at,payout_asset,payout_network,fee_asset,
   quote_rate,quote_rate_source,network_fee_estimate,network_fee_usd,payout_native,payout_contract,financial_policy_version)
  VALUES ('production','fwd',actor,p_key,p_destination,p_gross,fee::bigint,'preview',at_time+interval '5 minutes',
   fv,p.version,p.source_wallet,at_time,at_time+interval '5 minutes',p.contract,'TRON','TRX',
   p.usd_numerator::text||'/'||p.native_denominator::text,p.rate_source,p.network_fee_native,p.network_fee_usd,native,p.contract,fv)
  RETURNING * INTO o;
 END IF;
 RETURN jsonb_build_object('id',o.id,'status',o.status,'grossUnits',o.gross::text,'feeUnits',o.fee::text,
  'networkFeeUnits',o.network_fee_usd::text,'networkFeeNative',o.network_fee_estimate::text,
  'payoutNative',o.payout_native::text,'contract',o.payout_contract,'destination',o.destination,'expiresAt',o.expires_at);
END;
$$;
CREATE FUNCTION public.release_production_wallet_payout(p_id uuid,p_actor uuid,p_expire boolean)
RETURNS jsonb LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE o public.treasury_payouts%ROWTYPE; h public.financial_holds%ROWTYPE; buyer uuid; action text;
BEGIN
 SELECT buyer_id INTO buyer FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF NOT FOUND OR (NOT p_expire AND buyer IS DISTINCT FROM p_actor)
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
CREATE FUNCTION public.expire_production_wallet_payouts(p_limit integer) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE item record; n integer:=0;
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'invalid_payout' USING ERRCODE='22023'; END IF;
 FOR item IN SELECT id,buyer_id FROM public.treasury_payouts WHERE environment='production' AND brand_id='fwd'
  AND status IN ('preview','reserved') AND expires_at<=clock_timestamp() AND dispatch_intent IS NULL AND executor IS NULL
  ORDER BY buyer_id,id LIMIT p_limit
 LOOP
  PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',item.buyer_id) FOR UPDATE SKIP LOCKED;
  IF NOT FOUND THEN CONTINUE; END IF;
  -- Recheck after acquiring the buyer lock.
  IF EXISTS (SELECT 1 FROM public.treasury_payouts WHERE (environment,brand_id,id)=('production','fwd',item.id)
    AND status IN ('preview','reserved') AND dispatch_intent IS NULL AND executor IS NULL AND expires_at<=clock_timestamp()) THEN
   PERFORM public.release_production_wallet_payout(item.id,NULL,true); n:=n+1;
  END IF;
 END LOOP;
 RETURN n;
END;
$$;
CREATE FUNCTION public.progress_production_wallet_payout(p_token text,p_id uuid,p_confirm boolean)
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
 IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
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
REVOKE ALL ON FUNCTION public.round_production_ratio(numeric,numeric),public.preview_production_wallet_payout(text,text,bigint,text),
 public.progress_production_wallet_payout(text,uuid,boolean),public.release_production_wallet_payout(uuid,uuid,boolean),
 public.expire_production_wallet_payouts(integer) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_treasury_executor;
ALTER FUNCTION public.release_production_wallet_payout(uuid,uuid,boolean) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.expire_production_wallet_payouts(integer) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.round_production_ratio(numeric,numeric) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.preview_production_wallet_payout(text,text,bigint,text) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.progress_production_wallet_payout(text,uuid,boolean) OWNER TO fwd_treasury_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_treasury_executor;
GRANT EXECUTE ON FUNCTION public.preview_production_wallet_payout(text,text,bigint,text),
 public.progress_production_wallet_payout(text,uuid,boolean) TO fwd_runtime;
GRANT EXECUTE ON FUNCTION public.expire_production_wallet_payouts(integer) TO fwd_payout_expiry_runtime;
COMMIT;
