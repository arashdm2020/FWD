BEGIN;
DO $$
BEGIN
 IF public.fwd_tier('production','fwd','00000000-0000-4000-8000-000000000001',now())<>'standard'
 THEN RAISE EXCEPTION 'Production tier must be standard'; END IF;
END $$;
ROLLBACK;
