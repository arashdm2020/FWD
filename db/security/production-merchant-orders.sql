-- Production merchant authentication and invoice intake. Credentials are
-- distinct from sandbox keys and reveal no secrets in operation receipts.
BEGIN;
ALTER TABLE public.merchant_services DROP CONSTRAINT merchant_services_settlement_route_check;
ALTER TABLE public.merchant_services ALTER COLUMN settlement_route SET DEFAULT 'disabled';
ALTER TABLE public.merchant_services ADD CHECK (
 (environment='sandbox' AND settlement_route='sandbox_hold') OR
 (environment='production' AND settlement_route IN ('disabled','manual_treasury')));
CREATE ROLE fwd_merchant_executor NOLOGIN NOINHERIT;
CREATE ROLE fwd_merchant_management_runtime NOLOGIN NOINHERIT;
GRANT USAGE ON SCHEMA public TO fwd_merchant_executor,fwd_merchant_management_runtime;
GRANT SELECT ON public.sessions,public.users,public.wallets,public.merchants,public.merchant_services,public.merchant_roles,
 public.merchant_credentials,public.merchant_policy,public.merchant_orders,public.merchant_operations,public.merchant_purchases,
 public.merchant_events,public.public_financial_references TO fwd_merchant_executor;
GRANT UPDATE (enabled) ON public.merchant_services TO fwd_merchant_executor;
GRANT UPDATE (revoked_at) ON public.merchant_credentials TO fwd_merchant_executor;
GRANT INSERT ON public.merchant_credentials,public.merchant_orders,public.merchant_operations,public.merchant_events,
 public.merchant_audit,public.public_financial_references TO fwd_merchant_executor;
CREATE TABLE public.production_merchant_rate (
 environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,service_id uuid NOT NULL,lane text NOT NULL,
 window_start timestamptz NOT NULL,hits integer NOT NULL CHECK(hits>0),
 PRIMARY KEY(environment,brand_id,service_id,lane),
 FOREIGN KEY(environment,brand_id,service_id) REFERENCES public.merchant_services
);
GRANT SELECT,INSERT ON public.production_merchant_rate TO fwd_merchant_executor;
GRANT UPDATE (window_start,hits) ON public.production_merchant_rate TO fwd_merchant_executor;

CREATE FUNCTION public.production_merchant_principal(p_token text,p_permission text)
RETURNS public.merchant_credentials LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE credential public.merchant_credentials%ROWTYPE;
BEGIN
    IF p_token IS NULL OR p_token !~ '^fwd_live_[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'merchant_auth_required' USING ERRCODE='28000'; END IF;
    SELECT c.* INTO credential FROM public.merchant_credentials c
      WHERE c.environment='production' AND c.brand_id='fwd'
        AND c.lookup=sha256(convert_to('fwd-production-merchant:'||p_token,'UTF8'))
        AND c.revoked_at IS NULL FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'merchant_auth_required' USING ERRCODE='28000'; END IF;
    PERFORM id FROM public.merchant_services WHERE (environment,brand_id,id)=('production','fwd',credential.service_id) AND enabled FOR SHARE;
    IF NOT FOUND OR NOT (p_permission=ANY(credential.permissions)) THEN RAISE EXCEPTION 'merchant_scope_denied' USING ERRCODE='P0001'; END IF;
    RETURN credential;
END;
$$;
REVOKE ALL ON FUNCTION public.production_merchant_principal(text,text) FROM PUBLIC;

CREATE FUNCTION public.change_production_merchant_credential(
 p_session text,p_service uuid,p_action text,p_old uuid,p_lookup bytea,p_label text,p_permissions text[]
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; credential_id uuid; now_at timestamptz:=clock_timestamp();
BEGIN
    IF p_session IS NULL OR p_session !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    IF p_service IS NULL OR p_action IS NULL OR p_action NOT IN ('create','rotate','revoke')
      OR (p_action IN ('rotate','revoke') AND p_old IS NULL)
      OR (p_action IN ('create','rotate') AND (p_lookup IS NULL OR octet_length(p_lookup)<>32 OR p_label IS NULL OR length(btrim(p_label)) NOT BETWEEN 1 AND 100
        OR p_permissions IS NULL OR cardinality(p_permissions) NOT BETWEEN 1 AND 7 OR EXISTS (SELECT 1 FROM unnest(p_permissions) p
          WHERE p IS NULL OR p NOT IN ('read','orders','redeem','issue','withdraw','refund','batch'))))
    THEN RAISE EXCEPTION 'invalid_merchant_credential' USING ERRCODE='22023'; END IF;
    SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
      AND digest=sha256(convert_to(p_session,'UTF8')) AND expires_at>now_at;
    IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
    -- Lock credential first, then service, consistent with authentication.
    IF p_action IN ('rotate','revoke') THEN
        PERFORM id FROM public.merchant_credentials WHERE (environment,brand_id,service_id,id)=('production','fwd',p_service,p_old)
          AND revoked_at IS NULL FOR UPDATE;
        IF NOT FOUND THEN RAISE EXCEPTION 'not_found' USING ERRCODE='P0001'; END IF;
    END IF;
    PERFORM id FROM public.merchant_services WHERE (environment,brand_id,id)=('production','fwd',p_service) AND enabled FOR UPDATE;
    IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM public.merchant_roles WHERE (environment,brand_id,service_id,user_id,role)=('production','fwd',p_service,actor,'manager'))
      OR NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND user_id=actor
        AND digest=sha256(convert_to(p_session,'UTF8')) AND expires_at>clock_timestamp())
    THEN RAISE EXCEPTION 'merchant_scope_denied' USING ERRCODE='P0001'; END IF;
    IF p_action IN ('create','rotate') THEN
        INSERT INTO public.merchant_credentials (environment,brand_id,service_id,lookup,label,permissions,created_by,rotated_from)
          VALUES ('production','fwd',p_service,p_lookup,p_label,p_permissions,actor,CASE WHEN p_action='rotate' THEN p_old END)
          RETURNING id INTO credential_id;
    ELSE credential_id:=p_old;
    END IF;
    IF p_action IN ('rotate','revoke') THEN
        UPDATE public.merchant_credentials SET revoked_at=clock_timestamp() WHERE (environment,brand_id,service_id,id)=('production','fwd',p_service,p_old);
    END IF;
    INSERT INTO public.merchant_audit (environment,brand_id,service_id,actor,action,subject)
      VALUES ('production','fwd',p_service,actor::text,'credential.'||p_action,credential_id::text);
    RETURN credential_id;
END;
$$;
REVOKE ALL ON FUNCTION public.change_production_merchant_credential(text,uuid,text,uuid,bytea,text,text[]) FROM PUBLIC,fwd_runtime;

CREATE FUNCTION public.create_production_merchant_order(
 p_token text,p_key text,p_operation text,p_order_key text,p_currency text,p_amount bigint,p_reference text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE credential public.merchant_credentials%ROWTYPE; o public.merchant_orders%ROWTYPE; prior public.merchant_operations%ROWTYPE;
    fingerprint bytea; now_at timestamptz; event_ref text; result jsonb;
BEGIN
    IF p_key IS NULL OR p_key !~ '^[A-Za-z0-9._-]{1,100}$' OR p_operation IS NULL OR p_operation !~ '^[A-Za-z0-9._-]{1,100}$'
      OR p_order_key IS NULL OR p_order_key !~ '^[A-Za-z0-9._-]{1,100}$' OR p_currency IS NULL OR p_currency NOT IN ('USD','EUR')
      OR p_amount IS NULL OR p_amount<=0 OR p_reference IS NULL OR p_reference !~ '^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$'
    THEN RAISE EXCEPTION 'invalid_merchant_order' USING ERRCODE='22023'; END IF;
    credential:=public.production_merchant_principal(p_token,'orders');
    -- Namespace advisory lock derived from service UUID. All order mutations
    -- for this service serialize, including retries using different keys.
    PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:'||credential.service_id::text,0));
    now_at:=clock_timestamp();
    fingerprint:=sha256(convert_to(jsonb_build_array(p_operation,p_order_key,p_currency,p_amount)::text,'UTF8'));
    SELECT * INTO prior FROM public.merchant_operations WHERE (environment,brand_id,service_id,route,key)=('production','fwd',credential.service_id,'orders',p_key);
    IF FOUND THEN
        IF prior.fingerprint IS DISTINCT FROM fingerprint THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
        RETURN prior.result;
    END IF;
    IF EXISTS (SELECT 1 FROM public.merchant_operations WHERE (environment,brand_id,service_id,operation)=('production','fwd',credential.service_id,p_operation))
    THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.merchant_policy WHERE environment='production' AND brand_id='fwd')
    THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
    INSERT INTO public.production_merchant_rate VALUES ('production','fwd',credential.service_id,'orders',now_at,1)
      ON CONFLICT (environment,brand_id,service_id,lane) DO UPDATE SET
        window_start=CASE WHEN production_merchant_rate.window_start<=now_at-interval '1 minute' THEN now_at ELSE production_merchant_rate.window_start END,
        hits=CASE WHEN production_merchant_rate.window_start<=now_at-interval '1 minute' THEN 1 ELSE production_merchant_rate.hits+1 END
      WHERE production_merchant_rate.window_start<=now_at-interval '1 minute' OR production_merchant_rate.hits<120;
    IF NOT FOUND THEN RETURN jsonb_build_object('error','merchant_rate_limited'); END IF;
    SELECT * INTO o FROM public.merchant_orders WHERE (environment,brand_id,service_id,order_key)=('production','fwd',credential.service_id,p_order_key);
    IF FOUND THEN
        IF o.amount<>p_amount OR o.currency<>p_currency THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
        SELECT reference INTO event_ref FROM public.merchant_events WHERE (environment,brand_id,service_id,aggregate_id,state_version)=('production','fwd',credential.service_id,'order/'||o.id::text,1);
        IF NOT FOUND THEN RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001'; END IF;
    ELSE
        INSERT INTO public.merchant_orders (environment,brand_id,service_id,order_key,currency,amount,created_at,expires_at)
          VALUES ('production','fwd',credential.service_id,p_order_key,p_currency,p_amount,now_at,now_at+interval '1 hour') RETURNING * INTO o;
        INSERT INTO public.public_financial_references VALUES ('production','fwd',p_reference,'voucher_event') ON CONFLICT DO NOTHING;
        IF NOT FOUND THEN RAISE EXCEPTION 'reference_collision' USING ERRCODE='23505'; END IF;
        INSERT INTO public.merchant_events (environment,brand_id,service_id,aggregate_id,state_version,event_type,reference,payload,occurred_at,causation_id)
          VALUES ('production','fwd',credential.service_id,'order/'||o.id::text,1,'order.created',p_reference,
          jsonb_build_object('orderId',o.id,'currency',o.currency,'gross',(o.amount::numeric/1000000)::numeric(25,6)::text),now_at,p_operation);
        event_ref:=p_reference;
    END IF;
    result:=jsonb_build_object('operationId',p_operation,'reference',event_ref,'orderId',o.id,'state','open','version',1,
       'currency',o.currency,'gross',(o.amount::numeric/1000000)::numeric(25,6)::text);
    INSERT INTO public.merchant_operations VALUES ('production','fwd',credential.service_id,p_operation,'orders',p_key,fingerprint,event_ref,result,now_at);
    INSERT INTO public.merchant_audit (environment,brand_id,service_id,actor,action,subject)
      VALUES ('production','fwd',credential.service_id,credential.id::text,'order.created',o.id::text);
    RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.create_production_merchant_order(text,text,text,text,text,bigint,text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_merchant_executor;
ALTER FUNCTION public.production_merchant_principal(text,text) OWNER TO fwd_merchant_executor;
ALTER FUNCTION public.change_production_merchant_credential(text,uuid,text,uuid,bytea,text,text[]) OWNER TO fwd_merchant_executor;
ALTER FUNCTION public.create_production_merchant_order(text,text,text,text,text,bigint,text) OWNER TO fwd_merchant_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_merchant_executor;
GRANT EXECUTE ON FUNCTION public.change_production_merchant_credential(text,uuid,text,uuid,bytea,text,text[]) TO fwd_merchant_management_runtime;
GRANT EXECUTE ON FUNCTION public.create_production_merchant_order(text,text,text,text,text,bigint,text) TO fwd_runtime;
COMMIT;
