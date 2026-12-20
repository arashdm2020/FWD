BEGIN;
GRANT SELECT ON public.vouchers,public.merchant_quotes TO fwd_merchant_executor;
CREATE FUNCTION public.read_production_merchant(p_token text,p_view text,p_value text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE credential public.merchant_credentials%ROWTYPE; result jsonb; qid uuid;
BEGIN
    IF p_view IS NULL OR p_view NOT IN ('authorization','transaction','operation') OR p_value IS NULL OR length(p_value) NOT BETWEEN 1 AND 100
    THEN RAISE EXCEPTION 'invalid_merchant_order' USING ERRCODE='22023'; END IF;
    credential:=public.production_merchant_principal(p_token,CASE WHEN p_view='authorization' THEN 'redeem' ELSE 'read' END);
    IF p_view='authorization' THEN
        SELECT id INTO qid FROM public.merchant_quotes WHERE (environment,brand_id,service_id,order_id)=('production','fwd',credential.service_id,p_value::uuid)
          AND confirmed_at IS NOT NULL AND used_at IS NULL AND expires_at>clock_timestamp() ORDER BY confirmed_at DESC,id LIMIT 1;
        IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
        RETURN jsonb_build_object('authorizationId',qid);
    END IF;
    SELECT r.result INTO result FROM public.merchant_operations r WHERE (r.environment,r.brand_id,r.service_id)=('production','fwd',credential.service_id)
      AND (p_view='transaction' AND r.reference=p_value OR p_view='operation' AND r.operation=p_value)
      ORDER BY r.created_at DESC,r.operation LIMIT 1;
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.read_production_merchant(text,text,text) FROM PUBLIC;

CREATE FUNCTION public.read_production_checkout(p_session text,p_order uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; o public.merchant_orders%ROWTYPE; service_name text; purchase public.merchant_purchases%ROWTYPE; q public.merchant_quotes%ROWTYPE; result jsonb;
BEGIN
    IF p_session IS NULL OR p_session !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
       AND digest=sha256(convert_to(p_session,'UTF8')) AND expires_at>clock_timestamp();
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    SELECT * INTO o FROM public.merchant_orders WHERE (environment,brand_id,id)=('production','fwd',p_order);
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    SELECT name INTO service_name FROM public.merchant_services WHERE (environment,brand_id,id)=('production','fwd',o.service_id) AND enabled;
    IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    result:=jsonb_build_object('orderId',o.id,'service',service_name,'serviceId',o.service_id,'currency',o.currency,
      'price',(o.amount::numeric/1000000)::numeric(25,6)::text,'expiresAt',o.expires_at,
      'state',CASE WHEN o.expires_at<=clock_timestamp() THEN 'expired' ELSE 'open' END);
    SELECT * INTO purchase FROM public.merchant_purchases WHERE (environment,brand_id,service_id,order_id)=('production','fwd',o.service_id,o.id);
    IF FOUND THEN
        result:=result||jsonb_build_object('state','settled');
        IF purchase.buyer_id=actor THEN
            SELECT * INTO q FROM public.merchant_quotes WHERE (environment,brand_id,service_id,id)=('production','fwd',o.service_id,purchase.authorization_id);
            result:=result||jsonb_build_object('reference',purchase.reference,'replacementId',purchase.replacement_id,
               'change',(q.change_amount::numeric/1000000)::numeric(25,6)::text,'changeRoute',q.change_route);
        END IF;
    END IF;
    RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.read_production_checkout(text,uuid) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_merchant_executor;
ALTER FUNCTION public.read_production_merchant(text,text,text) OWNER TO fwd_merchant_executor;
ALTER FUNCTION public.read_production_checkout(text,uuid) OWNER TO fwd_merchant_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_merchant_executor;
GRANT EXECUTE ON FUNCTION public.read_production_merchant(text,text,text),public.read_production_checkout(text,uuid) TO fwd_runtime;
-- Versioned code lookup on the authenticated buyer. No raw code crosses SQL.
GRANT SELECT,INSERT ON public.voucher_rate TO fwd_merchant_executor;
GRANT UPDATE (window_start,hits) ON public.voucher_rate TO fwd_merchant_executor;
CREATE FUNCTION public.resolve_production_checkout_code(p_session text,p_digests jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; now_at timestamptz:=clock_timestamp(); matched uuid; matches bigint;
BEGIN
    IF p_session IS NULL OR p_session !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF p_digests IS NULL OR jsonb_typeof(p_digests)<>'object' THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;
    IF (SELECT count(*) FROM jsonb_each_text(p_digests)) NOT BETWEEN 1 AND 32 OR EXISTS (
      SELECT 1 FROM jsonb_each_text(p_digests) d WHERE d.key !~ '^[1-9][0-9]{0,9}$'
       OR CASE WHEN d.key ~ '^[1-9][0-9]{0,9}$' THEN d.key::numeric>2147483647 ELSE true END
       OR d.value IS NULL OR d.value !~ '^[0-9a-f]{64}$')
    THEN RAISE EXCEPTION 'invalid_voucher' USING ERRCODE='22023'; END IF;
    SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
      AND digest=sha256(convert_to(p_session,'UTF8')) AND expires_at>now_at;
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    INSERT INTO public.voucher_rate VALUES ('production','fwd',actor,'checkout-code',now_at,1)
      ON CONFLICT (environment,brand_id,user_id,lane) DO UPDATE SET
       window_start=CASE WHEN voucher_rate.window_start<=now_at-interval '1 minute' THEN now_at ELSE voucher_rate.window_start END,
       hits=CASE WHEN voucher_rate.window_start<=now_at-interval '1 minute' THEN 1 ELSE voucher_rate.hits+1 END
      WHERE voucher_rate.window_start<=now_at-interval '1 minute' OR voucher_rate.hits<8;
    IF NOT FOUND THEN RETURN jsonb_build_object('error','merchant_rate_limited'); END IF;
    SELECT count(*),(array_agg(v.id))[1] INTO matches,matched FROM public.vouchers v JOIN jsonb_each_text(p_digests) d
      ON v.key_version=d.key::integer AND v.digest=decode(d.value,'hex')
      WHERE (v.environment,v.brand_id,v.owner_id)=('production','fwd',actor);
    IF matches<>1 THEN RETURN jsonb_build_object('error','voucher_unavailable'); END IF;
    RETURN jsonb_build_object('voucherId',matched);
END;
$$;
REVOKE ALL ON FUNCTION public.resolve_production_checkout_code(text,jsonb) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_merchant_executor;
ALTER FUNCTION public.resolve_production_checkout_code(text,jsonb) OWNER TO fwd_merchant_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_merchant_executor;
GRANT EXECUTE ON FUNCTION public.resolve_production_checkout_code(text,jsonb) TO fwd_runtime;
COMMIT;
