BEGIN;
REVOKE ALL ON public.production_installations FROM PUBLIC,fwd_runtime;
GRANT SELECT ON public.production_installations TO fwd_runtime;
COMMIT;
