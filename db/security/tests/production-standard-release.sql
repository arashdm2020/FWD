\set ON_ERROR_STOP on
-- Standard-only release. All fixtures are rolled back.
BEGIN;
DO $$
BEGIN
 IF public.fwd_tier('production','fwd','00000000-0000-4000-8000-000000000001',now())<>'standard'
 THEN RAISE EXCEPTION 'Production tier must be standard'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.financial_policies
   WHERE environment='production' AND brand_id='fwd' AND standard_bps=100)
 THEN RAISE EXCEPTION 'Standard transfer fee must be 1 percent'; END IF;
 BEGIN
  INSERT INTO public.vip_grants(environment,brand_id,subject_id,source,source_key,starts_at,ends_at,reason)
  VALUES ('production','fwd','00000000-0000-4000-8000-000000000001','purchase','negative-test',now(),now()+interval '1 day','negative test');
  RAISE EXCEPTION 'Production VIP grant accepted';
 EXCEPTION WHEN check_violation THEN
  IF SQLERRM <> 'VIP disabled' THEN RAISE; END IF;
 END;
 BEGIN
  INSERT INTO public.vouchers(environment,brand_id,owner_id,beneficiary_id,issuer_id,root_id,amount,currency,kind,expires_at,depth,transfer_count,key_version,digest,envelope,masked)
  VALUES ('production','fwd','00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000002',5000000,'USD','vip',now()+interval '1 day',0,0,1,sha256(convert_to('test','UTF8')),decode('ab','hex'),'test');
  RAISE EXCEPTION 'Production VIP voucher accepted';
 EXCEPTION WHEN check_violation THEN
  IF SQLERRM <> 'VIP disabled' THEN RAISE; END IF;
 END;
END $$;
ROLLBACK;
