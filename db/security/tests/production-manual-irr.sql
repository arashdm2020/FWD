\set ON_ERROR_STOP on
-- Disposable database only: opaque synthetic evidence; rolled back.
BEGIN;
-- Synthetic valuation fixture for this isolated transaction only.
INSERT INTO public.production_treasury_risk_snapshots VALUES
 ('production','fwd',1,clock_timestamp()-interval '1 second',clock_timestamp()+interval '1 hour',
  1000000000000,0,1000,1000000000000,'test-valuation','test-approval');

INSERT INTO public.users (environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','60000000-0000-4000-8000-000000000001','irrbuyer','IRR buyer'),
 ('production','fwd','60000000-0000-4000-8000-000000000002','irrobserver','IRR observer'),
 ('production','fwd','60000000-0000-4000-8000-000000000003','irrreviewer','IRR reviewer');
INSERT INTO public.wallets (environment,brand_id,user_id) VALUES ('production','fwd','60000000-0000-4000-8000-000000000001');
INSERT INTO public.ledger_accounts (environment,brand_id,owner_id,purpose,currency)
 VALUES ('production','fwd','60000000-0000-4000-8000-000000000001','wallet','USD');
INSERT INTO public.sessions (environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('G',43),'UTF8')),'60000000-0000-4000-8000-000000000001',clock_timestamp()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('H',43),'UTF8')),'60000000-0000-4000-8000-000000000002',clock_timestamp()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('J',43),'UTF8')),'60000000-0000-4000-8000-000000000003',clock_timestamp()+interval '10 minutes');
INSERT INTO public.treasury_treasury_roles VALUES
 ('production','fwd','60000000-0000-4000-8000-000000000002','evidence'),
 ('production','fwd','60000000-0000-4000-8000-000000000002','reviewer'),
 ('production','fwd','60000000-0000-4000-8000-000000000003','reviewer');
INSERT INTO public.treasury_native_accounts (environment,brand_id,id,asset,network,precision_digits,custody_ref,purpose) VALUES
 ('production','fwd','60000000-0000-4000-8000-000000000011','IRR','bank',0,'disposable-bank','custody'),
 ('production','fwd','60000000-0000-4000-8000-000000000012','IRR','bank',0,'disposable-clearing','fx_clearing');
INSERT INTO public.production_irr_route_policies VALUES
 ('production','fwd',1,true,'0000000000000000','60000000-0000-4000-8000-000000000011','60000000-0000-4000-8000-000000000012',
 800000,clock_timestamp()-interval '1 hour',clock_timestamp()+interval '1 hour',200000000,'test-only-policy');
INSERT INTO public.treasury_deposit_orders (environment,brand_id,id,buyer_id,request_key,rial,usd,rate,expires_at,destination_card,policy_version)
VALUES ('production','fwd','60000000-0000-4000-8000-000000000021','60000000-0000-4000-8000-000000000001','test-order',80000000,100000000,800000,
 clock_timestamp()+interval '10 minutes','0000000000000000',1);
INSERT INTO public.treasury_manual_card_receipts VALUES
 ('production','fwd','60000000-0000-4000-8000-000000000021','TEST-BANK-LINE','image/png',decode('00','hex'),clock_timestamp());
SET LOCAL ROLE fwd_runtime;
DO $$
BEGIN
 IF has_function_privilege(current_user,'public.decide_production_irr_deposit(text,uuid,boolean,text,text)','EXECUTE')
 OR has_any_column_privilege(current_user,'public.treasury_native_entries','INSERT')
 THEN RAISE EXCEPTION 'Consumer runtime can settle treasury'; END IF;
END;
$$;
RESET ROLE;
SET LOCAL ROLE fwd_treasury_review_runtime;
DO $$
DECLARE result jsonb; retry jsonb; observed_at timestamptz:=clock_timestamp();
BEGIN
 BEGIN
   PERFORM public.decide_production_irr_deposit(repeat('J',43),'60000000-0000-4000-8000-000000000021',true,'Test approval','TR-00000020-001-01-00001');
   RAISE EXCEPTION 'Unobserved receipt credited';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'invalid_evidence' THEN RAISE; END IF; END;
 BEGIN
   PERFORM public.match_production_irr_receipt(repeat('H',43),'60000000-0000-4000-8000-000000000021','TEST-BANK-LINE',
     79999999,'0000000000000000',observed_at,'Test match');
   RAISE EXCEPTION 'Mismatched bank amount accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'invalid_evidence' THEN RAISE; END IF; END;
 PERFORM public.match_production_irr_receipt(repeat('H',43),'60000000-0000-4000-8000-000000000021','TEST-BANK-LINE',
     80000000,'0000000000000000',observed_at,'Test match');
 BEGIN
   PERFORM public.decide_production_irr_deposit(repeat('H',43),'60000000-0000-4000-8000-000000000021',true,'Test approval','TR-00000020-001-01-00001');
   RAISE EXCEPTION 'Observer credited own evidence';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'invalid_evidence' THEN RAISE; END IF; END;
 result:=public.decide_production_irr_deposit(repeat('J',43),'60000000-0000-4000-8000-000000000021',true,'Test approval','TR-00000020-001-01-00001');
 retry:=public.decide_production_irr_deposit(repeat('J',43),'60000000-0000-4000-8000-000000000021',true,'Test approval','TR-00000020-001-01-00002');
 IF result IS DISTINCT FROM retry OR result->>'status'<>'credited' THEN RAISE EXCEPTION 'Settlement retry mismatch'; END IF;
END;
$$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$
BEGIN
 IF (SELECT balance FROM public.ledger_accounts WHERE purpose='wallet' AND currency='USD')<>100000000
 OR (SELECT balance FROM public.ledger_accounts WHERE purpose='fx_clearing' AND currency='USD')<>-100000000
 OR (SELECT balance FROM public.treasury_native_balances WHERE purpose='custody')<>80000000
 OR (SELECT balance FROM public.treasury_native_balances WHERE purpose='fx_clearing')<>-80000000
 OR (SELECT count(*) FROM public.treasury_native_journals)<>1
 OR (SELECT count(*) FROM public.treasury_deposit_reviews)<>1
 OR (SELECT sum(balance) FROM public.ledger_accounts WHERE currency='USD')<>0
 THEN RAISE EXCEPTION 'IRR/USD accounting conservation failed'; END IF;
END;
$$;
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE a jsonb; b jsonb;
BEGIN
 a:=public.create_production_irr_order(repeat('G',43),'new-irr-order',80000000);
 b:=public.create_production_irr_order(repeat('G',43),'new-irr-order',80000000);
 IF a IS DISTINCT FROM b THEN RAISE EXCEPTION 'IRR order retry mismatch'; END IF;
 BEGIN
  PERFORM public.create_production_irr_order(repeat('G',43),'new-irr-order',90000000);
  RAISE EXCEPTION 'Changed order accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'idempotency_conflict' THEN RAISE; END IF; END;
 PERFORM public.submit_production_irr_receipt(repeat('G',43),(a->>'id')::uuid,'TEST-RECEIPT','image/png',decode('89504e470d0a1a0a','hex'));
END;
$$;
RESET ROLE;
ROLLBACK;
