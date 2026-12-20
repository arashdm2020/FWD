-- Isolated acceptance fixtures only; all mutations are rolled back.
BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','95000000-0000-4000-8000-000000000001','irrtestuser','User'),
 ('production','fwd','95000000-0000-4000-8000-000000000002','irrtestreview','Reviewer'),
 ('production','fwd','95000000-0000-4000-8000-000000000003','irrtestexec','Executor'),
 ('production','fwd','95000000-0000-4000-8000-000000000004','irrtestobserve','Observer');
INSERT INTO public.wallets(environment,brand_id,user_id) VALUES ('production','fwd','95000000-0000-4000-8000-000000000001');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'95000000-0000-4000-8000-000000000001',now()+interval '1 hour'),
 ('production','fwd',sha256(convert_to(repeat('R',43),'UTF8')),'95000000-0000-4000-8000-000000000002',now()+interval '1 hour'),
 ('production','fwd',sha256(convert_to(repeat('E',43),'UTF8')),'95000000-0000-4000-8000-000000000003',now()+interval '1 hour'),
 ('production','fwd',sha256(convert_to(repeat('O',43),'UTF8')),'95000000-0000-4000-8000-000000000004',now()+interval '1 hour');
INSERT INTO public.treasury_treasury_roles VALUES
 ('production','fwd','95000000-0000-4000-8000-000000000002','reviewer'),
 ('production','fwd','95000000-0000-4000-8000-000000000003','executor'),
 ('production','fwd','95000000-0000-4000-8000-000000000004','evidence');
INSERT INTO public.ledger_accounts(environment,brand_id,owner_id,purpose,currency,balance)
 VALUES ('production','fwd','95000000-0000-4000-8000-000000000001','wallet','USD',300000000);
INSERT INTO public.treasury_payout_policy VALUES ('production','fwd',1,false,NULL,'isolated test',now());
INSERT INTO public.treasury_native_accounts(environment,brand_id,id,asset,network,precision_digits,custody_ref,purpose) VALUES
 ('production','fwd','95000000-0000-4000-8000-000000000005','IRR','bank',0,'test-bank','custody'),
 ('production','fwd','95000000-0000-4000-8000-000000000006','IRR','bank',0,'test-bank','fx_clearing');
INSERT INTO public.treasury_native_journals(environment,brand_id,id,source,external_reference)
 VALUES ('production','fwd','95000000-0000-4000-8000-000000000007','correction','isolated-irr-opening');
INSERT INTO public.treasury_native_entries VALUES
 ('production','fwd','95000000-0000-4000-8000-000000000007',1,'95000000-0000-4000-8000-000000000005','IRR','bank',0,'debit',100000000),
 ('production','fwd','95000000-0000-4000-8000-000000000007',2,'95000000-0000-4000-8000-000000000006','IRR','bank',0,'credit',100000000);
INSERT INTO public.production_irr_withdrawal_routes VALUES
 ('production','fwd',1,true,'95000000-0000-4000-8000-000000000005','95000000-0000-4000-8000-000000000006',
  600000,'isolated-rate',now()-interval '1 minute',now()+interval '1 hour',1000000000,'isolated-approval');
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
SET LOCAL ROLE fwd_runtime;
DO $$ DECLARE q jsonb; BEGIN
 BEGIN
  PERFORM public.preview_production_irr_withdrawal(repeat('P',43),'bad',60000000,'IR001234567890123456789012');
  RAISE EXCEPTION 'Invalid IBAN accepted';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 q:=public.preview_production_irr_withdrawal(repeat('P',43),'first',60000000,'IR641234567890123456789012');
 IF q->>'feeUnits'<>'1050000' OR q->>'rial'<>'35370000' THEN RAISE EXCEPTION 'Incorrect quote %',q; END IF;
 PERFORM set_config('test.irr1',q->>'id',true);
 IF public.preview_production_irr_withdrawal(repeat('P',43),'first',60000000,'IR641234567890123456789012')->>'id'<>q->>'id'
 THEN RAISE EXCEPTION 'Preview replay failed'; END IF;
 BEGIN
  PERFORM public.preview_production_irr_withdrawal(repeat('P',43),'first',61000000,'IR641234567890123456789012');
  RAISE EXCEPTION 'Conflicting replay accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'idempotency_conflict' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.progress_production_wallet_payout(repeat('P',43),(q->>'id')::uuid,true);
  RAISE EXCEPTION 'Cross-rail confirmation accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'not_found' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
INSERT INTO public.production_payout_stepups VALUES
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'95000000-0000-4000-8000-000000000001',current_setting('test.irr1')::uuid,now()+interval '2 minutes',NULL);
SET LOCAL ROLE fwd_runtime;
DO $$ BEGIN
 IF public.progress_production_irr_withdrawal(repeat('P',43),current_setting('test.irr1')::uuid,true)->>'status'<>'reserved'
 THEN RAISE EXCEPTION 'Reservation failed'; END IF;
 PERFORM public.progress_production_irr_withdrawal(repeat('P',43),current_setting('test.irr1')::uuid,true);
END $$;
RESET ROLE;
SET LOCAL ROLE fwd_treasury_review_runtime;
DO $$ DECLARE id uuid:=current_setting('test.irr1')::uuid; q jsonb; BEGIN
 BEGIN
  PERFORM public.begin_production_irr_withdrawal(repeat('E',43),id);
  RAISE EXCEPTION 'Unapproved dispatch accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'treasury_restricted' THEN RAISE; END IF; END;
 PERFORM public.review_production_irr_withdrawal(repeat('R',43),id,true,'beneficiary-proof');
 q:=public.begin_production_irr_withdrawal(repeat('E',43),id);
 IF q->>'newIntent'<>'true' OR public.begin_production_irr_withdrawal(repeat('E',43),id)->>'newIntent'<>'false'
 THEN RAISE EXCEPTION 'Dispatch intent mismatch'; END IF;
 BEGIN
  PERFORM public.decide_production_irr_withdrawal(repeat('E',43),id,true,'BANK001','proof-1','TR-00000001-001-01-00001');
  RAISE EXCEPTION 'Self verification accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'treasury_restricted' THEN RAISE; END IF; END;
 q:=public.decide_production_irr_withdrawal(repeat('O',43),id,true,'BANK001','proof-1','TR-00000001-001-01-00001');
 IF q->>'status'<>'confirmed' OR q<>public.decide_production_irr_withdrawal(repeat('O',43),id,true,'BANK001','proof-1','TR-00000001-001-01-00002')
 THEN RAISE EXCEPTION 'Settlement replay mismatch'; END IF;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM public.ledger_accounts WHERE owner_id='95000000-0000-4000-8000-000000000001' AND balance=240000000 AND reserved=0)
 OR NOT EXISTS (SELECT 1 FROM public.treasury_native_balances WHERE id='95000000-0000-4000-8000-000000000005' AND balance=64630000)
 THEN RAISE EXCEPTION 'IRR accounting mismatch'; END IF;
END $$;

-- A second dispatch with an unknown outcome must stay reserved. A reused
-- bank reference cannot settle it, and only independent final evidence releases it.
SET CONSTRAINTS ALL DEFERRED;
SET LOCAL ROLE fwd_runtime;
DO $$ DECLARE q jsonb; BEGIN
 q:=public.preview_production_irr_withdrawal(repeat('P',43),'second',60000000,'IR641234567890123456789012');
 PERFORM set_config('test.irr2',q->>'id',true);
 BEGIN
  PERFORM public.progress_production_irr_withdrawal(repeat('P',43),(q->>'id')::uuid,true);
  RAISE EXCEPTION 'Missing step-up accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'payout_stepup_required' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
INSERT INTO public.production_payout_stepups VALUES
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'95000000-0000-4000-8000-000000000001',current_setting('test.irr2')::uuid,now()+interval '2 minutes',NULL);
SET LOCAL ROLE fwd_runtime;
SELECT public.progress_production_irr_withdrawal(repeat('P',43),current_setting('test.irr2')::uuid,true);
RESET ROLE;
SET LOCAL ROLE fwd_treasury_review_runtime;
SELECT public.review_production_irr_withdrawal(repeat('R',43),current_setting('test.irr2')::uuid,true,'proof-2');
SELECT public.begin_production_irr_withdrawal(repeat('E',43),current_setting('test.irr2')::uuid);
RESET ROLE;
UPDATE public.treasury_payouts SET status='unknown' WHERE id=current_setting('test.irr2')::uuid;
SET LOCAL ROLE fwd_runtime;
DO $$ BEGIN
 BEGIN
  PERFORM public.progress_production_irr_withdrawal(repeat('P',43),current_setting('test.irr2')::uuid,false);
  RAISE EXCEPTION 'Unknown payment cancelled';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'idempotency_conflict' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
SET LOCAL ROLE fwd_treasury_review_runtime;
DO $$ BEGIN
 BEGIN
  PERFORM public.decide_production_irr_withdrawal(repeat('O',43),current_setting('test.irr2')::uuid,true,'BANK001','proof-3','TR-00000001-001-01-00002');
  RAISE EXCEPTION 'Duplicate bank reference accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 PERFORM public.decide_production_irr_withdrawal(repeat('O',43),current_setting('test.irr2')::uuid,false,NULL,'final-nonpayment','TR-00000001-001-01-00003');
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM public.ledger_accounts WHERE owner_id='95000000-0000-4000-8000-000000000001' AND balance=240000000 AND reserved=0)
 OR NOT EXISTS (SELECT 1 FROM public.treasury_native_balances WHERE id='95000000-0000-4000-8000-000000000005' AND balance=64630000)
 THEN RAISE EXCEPTION 'Failure recovery changed settled funds'; END IF;
END $$;

SET CONSTRAINTS ALL DEFERRED;
SET LOCAL ROLE fwd_runtime;
DO $$ DECLARE q jsonb; BEGIN
 q:=public.preview_production_irr_withdrawal(repeat('P',43),'cancel-me',60000000,'IR641234567890123456789012');
 BEGIN
  PERFORM public.progress_production_irr_withdrawal(repeat('R',43),(q->>'id')::uuid,false);
  RAISE EXCEPTION 'Foreign cancellation accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'not_found' THEN RAISE; END IF; END;
 IF public.progress_production_irr_withdrawal(repeat('P',43),(q->>'id')::uuid,false)->>'status'<>'cancelled'
 THEN RAISE EXCEPTION 'Cancellation failed'; END IF;
 IF public.progress_production_irr_withdrawal(repeat('P',43),(q->>'id')::uuid,false)->>'status'<>'cancelled'
 THEN RAISE EXCEPTION 'Cancellation replay failed'; END IF;
 IF jsonb_array_length(public.read_production_customer_irr_withdrawals(repeat('R',43))->'items')<>0
 THEN RAISE EXCEPTION 'Foreign history exposed'; END IF;
END $$;
RESET ROLE;

SET CONSTRAINTS ALL DEFERRED;
SET LOCAL ROLE fwd_runtime;
SELECT set_config('test.irr3',public.preview_production_irr_withdrawal(repeat('P',43),'reject-me',60000000,'IR641234567890123456789012')->>'id',true);
RESET ROLE;
INSERT INTO public.production_payout_stepups VALUES
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'95000000-0000-4000-8000-000000000001',current_setting('test.irr3')::uuid,now()+interval '2 minutes',NULL);
SET LOCAL ROLE fwd_runtime;
SELECT public.progress_production_irr_withdrawal(repeat('P',43),current_setting('test.irr3')::uuid,true);
RESET ROLE;
SET LOCAL ROLE fwd_treasury_review_runtime;
DO $$ DECLARE a jsonb; BEGIN
 a:=public.review_production_irr_withdrawal(repeat('R',43),current_setting('test.irr3')::uuid,false,'rejection-proof');
 IF a<>public.review_production_irr_withdrawal(repeat('R',43),current_setting('test.irr3')::uuid,false,'rejection-proof')
 THEN RAISE EXCEPTION 'Rejection replay mismatch'; END IF;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ BEGIN
 IF EXISTS (SELECT 1 FROM public.ledger_accounts WHERE owner_id='95000000-0000-4000-8000-000000000001' AND reserved<>0)
 THEN RAISE EXCEPTION 'Rejection left funds reserved'; END IF;
END $$;
ROLLBACK;
