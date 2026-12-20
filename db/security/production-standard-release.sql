BEGIN;
CREATE FUNCTION public.standard_release_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF NEW.environment='production' THEN
  IF TG_TABLE_NAME='vip_grants' THEN
   RAISE EXCEPTION 'VIP disabled' USING ERRCODE='23514';
  END IF;
  IF TG_TABLE_NAME='vouchers' THEN
   IF NEW.kind='vip' AND (TG_OP='INSERT' OR NEW IS DISTINCT FROM OLD) THEN
    RAISE EXCEPTION 'VIP disabled' USING ERRCODE='23514';
   END IF;
  END IF;
 END IF;
 RETURN NEW;
END;
$$;
CREATE TRIGGER standard_release_grants BEFORE INSERT OR UPDATE ON public.vip_grants
 FOR EACH ROW EXECUTE FUNCTION public.standard_release_guard();
CREATE TRIGGER standard_release_vouchers BEFORE INSERT OR UPDATE ON public.vouchers
 FOR EACH ROW EXECUTE FUNCTION public.standard_release_guard();
CREATE OR REPLACE FUNCTION public.fwd_tier(env text,brand text,actor uuid,instant timestamptz)
RETURNS text LANGUAGE sql STABLE SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT CASE WHEN env='production' THEN 'standard'
 WHEN EXISTS (SELECT 1 FROM public.vip_grants WHERE (environment,brand_id,subject_id)=(env,brand,actor)
 AND instant>=starts_at AND instant<ends_at AND (revoked_at IS NULL OR instant<revoked_at))
 THEN 'vip' ELSE 'standard' END
$$;
COMMIT;
