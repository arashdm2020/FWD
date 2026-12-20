-- Production TRON USDT quotes. No addresses, rates or balances are seeded.
BEGIN;
CREATE TABLE public.production_crypto_route_policies (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, version integer NOT NULL CHECK(version>0),
 enabled boolean NOT NULL, contract text NOT NULL CHECK(contract ~ '^41[0-9a-f]{40}$'),
 custody_account uuid NOT NULL, clearing_account uuid NOT NULL CHECK(clearing_account<>custody_account),
 usd_numerator bigint NOT NULL CHECK(usd_numerator>0), native_denominator bigint NOT NULL CHECK(native_denominator>0),
 quote_source text NOT NULL CHECK(quote_source ~ '^[A-Za-z0-9._-]{1,100}$'),
 starts_at timestamptz NOT NULL, expires_at timestamptz NOT NULL CHECK(expires_at>starts_at),
 max_usd bigint NOT NULL CHECK(max_usd>0), approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 1 AND 100),
 PRIMARY KEY(environment,brand_id,version),
 FOREIGN KEY(environment,brand_id,custody_account) REFERENCES public.treasury_native_accounts,
 FOREIGN KEY(environment,brand_id,clearing_account) REFERENCES public.treasury_native_accounts
);
CREATE TABLE public.production_crypto_addresses (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,
 address text NOT NULL CHECK(address ~ '^41[0-9a-f]{40}$'), custody_account uuid NOT NULL,
 PRIMARY KEY(environment,brand_id,address),
 FOREIGN KEY(environment,brand_id,custody_account) REFERENCES public.treasury_native_accounts
);
CREATE TRIGGER crypto_policy_immutable BEFORE UPDATE OR DELETE ON public.production_crypto_route_policies
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TRIGGER crypto_address_immutable BEFORE UPDATE OR DELETE ON public.production_crypto_addresses
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
-- An address is assigned to at most one order, including expired orders.
CREATE UNIQUE INDEX production_crypto_unique_destination ON public.treasury_crypto_orders(environment,brand_id,destination);
GRANT SELECT ON public.production_crypto_route_policies,public.production_crypto_addresses,public.treasury_native_accounts,
 public.treasury_crypto_orders,public.treasury_crypto_claims,public.treasury_crypto_reviews,public.sessions,public.users,public.wallets
 TO fwd_treasury_executor;
GRANT INSERT ON public.treasury_crypto_orders,public.treasury_crypto_claims TO fwd_treasury_executor;
CREATE FUNCTION public.create_production_crypto_order(p_token text,p_key text,p_native numeric)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; p public.production_crypto_route_policies%ROWTYPE; o public.treasury_crypto_orders%ROWTYPE;
 at_time timestamptz; destination text; whole numeric; remainder numeric; usd numeric;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._-]{1,100}$' OR p_native IS NULL OR p_native<=0
 OR p_native<>trunc(p_native) OR p_native>=1e30 THEN RAISE EXCEPTION 'invalid_order' USING ERRCODE='22023'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
 at_time:=clock_timestamp();
 IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND user_id=actor
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>at_time)
 THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT * INTO o FROM public.treasury_crypto_orders WHERE (environment,brand_id,buyer_id,request_key)=('production','fwd',actor,p_key);
 IF FOUND THEN
  IF o.native_amount<>p_native THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 ELSE
  IF NOT EXISTS (SELECT 1 FROM public.wallets WHERE (environment,brand_id,user_id)=('production','fwd',actor)
   AND enabled AND NOT admin_risk_blocked) THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
  SELECT * INTO p FROM public.production_crypto_route_policies WHERE environment='production' AND brand_id='fwd' ORDER BY version DESC LIMIT 1;
  IF NOT FOUND OR NOT p.enabled OR at_time<p.starts_at OR at_time+interval '15 minutes'>p.expires_at
  OR NOT EXISTS (SELECT 1 FROM public.treasury_native_accounts WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)
    =('production','fwd',p.custody_account,p.contract,'TRON',6,'custody'))
  OR NOT EXISTS (SELECT 1 FROM public.treasury_native_accounts WHERE (environment,brand_id,id,asset,network,precision_digits,purpose)
    =('production','fwd',p.clearing_account,p.contract,'TRON',6,'fx_clearing'))
  THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  whole:=div(p_native*p.usd_numerator::numeric,p.native_denominator);remainder:=mod(p_native*p.usd_numerator::numeric,p.native_denominator);
  usd:=whole+CASE WHEN 2*remainder>p.native_denominator OR (2*remainder=p.native_denominator AND mod(whole,2)=1) THEN 1 ELSE 0 END;
  IF usd<=0 OR usd>p.max_usd THEN RAISE EXCEPTION 'treasury_limit' USING ERRCODE='P0001'; END IF;
  -- Serialize assignment across buyers. Addresses come from operator-provisioned custody inventory.
  PERFORM pg_advisory_xact_lock(743996531);
  SELECT a.address INTO destination FROM public.production_crypto_addresses a
  WHERE (a.environment,a.brand_id,a.custody_account)=('production','fwd',p.custody_account)
   AND NOT EXISTS (SELECT 1 FROM public.treasury_crypto_orders existing_order WHERE
    (existing_order.environment,existing_order.brand_id,existing_order.destination)=(a.environment,a.brand_id,a.address))
  ORDER BY a.address LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
  INSERT INTO public.treasury_crypto_orders(environment,brand_id,buyer_id,request_key,native_amount,usd,network,
   asset_contract,destination,native_precision,quote_source,quote_version,quoted_at,expires_at)
  VALUES ('production','fwd',actor,p_key,p_native,usd::bigint,'TRON',p.contract,destination,6,p.quote_source,p.version,
    at_time,at_time+interval '15 minutes') RETURNING * INTO o;
 END IF;
 RETURN jsonb_build_object('id',o.id,'nativeAmount',o.native_amount::text,'usdUnits',o.usd::text,'network',o.network,
  'contract',o.asset_contract,'destination',o.destination,'expiresAt',o.expires_at,'quoteVersion',o.quote_version);
END;
$$;
CREATE FUNCTION public.claim_production_crypto_order(p_token text,p_order uuid,p_txid text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; o public.treasury_crypto_orders%ROWTYPE; c public.treasury_crypto_claims%ROWTYPE;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF p_order IS NULL OR p_txid IS NULL OR p_txid !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'invalid_order' USING ERRCODE='22023'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 PERFORM id FROM public.users WHERE (environment,brand_id,id)=('production','fwd',actor) FOR UPDATE;
 SELECT * INTO o FROM public.treasury_crypto_orders WHERE (environment,brand_id,id,buyer_id)=('production','fwd',p_order,actor);
 IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
 SELECT * INTO c FROM public.treasury_crypto_claims WHERE (environment,brand_id,order_id)=('production','fwd',p_order)
 ORDER BY attempt DESC LIMIT 1;
 IF FOUND AND c.txid=p_txid THEN
  RETURN jsonb_build_object('id',p_order,'state','awaiting_network_verification','attempt',c.attempt);
 END IF;
 IF c.attempt IS NOT NULL AND (c.attempt>=5 OR NOT EXISTS (
   SELECT 1 FROM public.treasury_crypto_reviews WHERE (environment,brand_id,order_id,attempt)=('production','fwd',p_order,c.attempt)
   AND reason IS NOT NULL AND journal_id IS NULL))
 THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 IF EXISTS (SELECT 1 FROM public.treasury_crypto_claims WHERE (environment,brand_id,order_id,txid)=('production','fwd',p_order,p_txid))
 THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
 IF clock_timestamp()>o.expires_at+interval '24 hours' OR NOT EXISTS
   (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND user_id=actor
    AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp())
  THEN RAISE EXCEPTION 'stale_preview' USING ERRCODE='P0001'; END IF;
 INSERT INTO public.treasury_crypto_claims(environment,brand_id,order_id,txid,claimed_at,attempt)
 VALUES ('production','fwd',p_order,p_txid,clock_timestamp(),coalesce(c.attempt,0)+1);
 RETURN jsonb_build_object('id',p_order,'state','awaiting_network_verification','attempt',coalesce(c.attempt,0)+1);
END;
$$;
REVOKE ALL ON FUNCTION public.create_production_crypto_order(text,text,numeric),
 public.claim_production_crypto_order(text,uuid,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_treasury_executor;
ALTER FUNCTION public.create_production_crypto_order(text,text,numeric) OWNER TO fwd_treasury_executor;
ALTER FUNCTION public.claim_production_crypto_order(text,uuid,text) OWNER TO fwd_treasury_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_treasury_executor;
GRANT EXECUTE ON FUNCTION public.create_production_crypto_order(text,text,numeric),
 public.claim_production_crypto_order(text,uuid,text) TO fwd_runtime;
COMMIT;
