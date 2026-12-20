-- Credential management is isolated from the consumer and merchant API login.
BEGIN;
CREATE TABLE public.production_merchant_credential_requests (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL, service_id uuid NOT NULL,
 request_id uuid NOT NULL, actor uuid NOT NULL, action text NOT NULL, old_id uuid, label text,
 permissions text[], credential_id uuid NOT NULL, created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(environment,brand_id,service_id,request_id),
 FOREIGN KEY(environment,brand_id,service_id,credential_id) REFERENCES public.merchant_credentials
);
CREATE TRIGGER merchant_credential_request_immutable BEFORE UPDATE OR DELETE ON public.production_merchant_credential_requests
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
GRANT SELECT,INSERT ON public.production_merchant_credential_requests TO fwd_merchant_executor;
CREATE FUNCTION public.production_merchant_manager(p_session text,p_service uuid) RETURNS uuid
LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid;
BEGIN
 IF p_session IS NULL OR p_session !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_session,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.merchant_services s JOIN public.merchant_roles r
 ON (r.environment,r.brand_id,r.service_id)=(s.environment,s.brand_id,s.id)
 WHERE (s.environment,s.brand_id,s.id,r.user_id,r.role)=('production','fwd',p_service,actor,'manager') AND s.enabled
 AND EXISTS (SELECT 1 FROM public.wallets w WHERE (w.environment,w.brand_id,w.user_id)=('production','fwd',actor) AND w.enabled AND w.verified AND NOT w.admin_risk_blocked))
 THEN RAISE EXCEPTION 'merchant_scope_denied' USING ERRCODE='P0001'; END IF;
 RETURN actor;
END;
$$;
CREATE FUNCTION public.manage_production_merchant_credential(p_session text,p_service uuid,p_request uuid,p_action text,
 p_old uuid,p_lookup bytea,p_label text,p_permissions text[]) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; prior public.production_merchant_credential_requests%ROWTYPE; cred uuid;
BEGIN
 actor:=public.production_merchant_manager(p_session,p_service);
 IF p_request IS NULL OR p_action IS NULL OR p_action NOT IN ('create','rotate','revoke')
 OR (p_action='create' AND p_old IS NOT NULL)
 OR (p_action='revoke' AND (p_label IS NOT NULL OR p_permissions IS NOT NULL OR p_lookup IS NOT NULL))
 THEN RAISE EXCEPTION 'invalid_merchant_credential' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:merchant:credential:'||p_service::text||':'||p_request::text,0));
 SELECT * INTO prior FROM public.production_merchant_credential_requests
 WHERE (environment,brand_id,service_id,request_id)=('production','fwd',p_service,p_request);
 IF FOUND THEN
  IF (prior.actor,prior.action,prior.old_id,prior.label,prior.permissions)
   IS DISTINCT FROM (actor,p_action,p_old,p_label,p_permissions)
  THEN RAISE EXCEPTION 'idempotency_conflict' USING ERRCODE='P0001'; END IF;
  RETURN jsonb_build_object('id',prior.credential_id,'replayed',true);
 END IF;
 cred:=public.change_production_merchant_credential(p_session,p_service,p_action,p_old,p_lookup,p_label,p_permissions);
 INSERT INTO public.production_merchant_credential_requests(environment,brand_id,service_id,request_id,actor,action,old_id,label,permissions,credential_id)
 VALUES ('production','fwd',p_service,p_request,actor,p_action,p_old,p_label,p_permissions,cred);
 RETURN jsonb_build_object('id',cred,'replayed',false);
END;
$$;
CREATE FUNCTION public.read_production_merchant_credentials(p_session text,p_service uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 PERFORM public.production_merchant_manager(p_session,p_service);
 RETURN (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC,x.id),'[]'::jsonb) FROM
 (SELECT id,label,permissions,created_at,revoked_at,rotated_from FROM public.merchant_credentials
 WHERE (environment,brand_id,service_id)=('production','fwd',p_service) ORDER BY created_at DESC,id LIMIT 100) x);
END;
$$;
CREATE FUNCTION public.list_production_merchant_services(p_session text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid;
BEGIN
 IF p_session IS NULL OR p_session !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
 AND digest=sha256(convert_to(p_session,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('id',s.id,'name',s.name) ORDER BY s.name,s.id),'[]'::jsonb)
 FROM public.merchant_services s JOIN public.merchant_roles r ON
 (r.environment,r.brand_id,r.service_id)=(s.environment,s.brand_id,s.id)
 WHERE (s.environment,s.brand_id,r.user_id,r.role)=('production','fwd',actor,'manager') AND s.enabled
 AND EXISTS (SELECT 1 FROM public.wallets w WHERE (w.environment,w.brand_id,w.user_id)=('production','fwd',actor) AND w.enabled AND w.verified AND NOT w.admin_risk_blocked));
END;
$$;
REVOKE ALL ON FUNCTION public.production_merchant_manager(text,uuid),
 public.manage_production_merchant_credential(text,uuid,uuid,text,uuid,bytea,text,text[]),
 public.read_production_merchant_credentials(text,uuid),public.list_production_merchant_services(text) FROM PUBLIC,fwd_runtime;
GRANT CREATE ON SCHEMA public TO fwd_merchant_executor;
ALTER FUNCTION public.list_production_merchant_services(text) OWNER TO fwd_merchant_executor;
ALTER FUNCTION public.production_merchant_manager(text,uuid) OWNER TO fwd_merchant_executor;
ALTER FUNCTION public.manage_production_merchant_credential(text,uuid,uuid,text,uuid,bytea,text,text[]) OWNER TO fwd_merchant_executor;
ALTER FUNCTION public.read_production_merchant_credentials(text,uuid) OWNER TO fwd_merchant_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_merchant_executor;
REVOKE EXECUTE ON FUNCTION public.change_production_merchant_credential(text,uuid,text,uuid,bytea,text,text[]) FROM fwd_merchant_management_runtime;
GRANT EXECUTE ON FUNCTION public.manage_production_merchant_credential(text,uuid,uuid,text,uuid,bytea,text,text[]),
 public.read_production_merchant_credentials(text,uuid),public.list_production_merchant_services(text) TO fwd_merchant_management_runtime;
COMMIT;
