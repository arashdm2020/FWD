BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','94000000-0000-4000-8000-000000000001','walletreviewuser','User'),
 ('production','fwd','94000000-0000-4000-8000-000000000002','walletreviewexec','Executor'),
 ('production','fwd','94000000-0000-4000-8000-000000000003','walletreviewobs','Observer');
INSERT INTO public.wallets(environment,brand_id,user_id) VALUES ('production','fwd','94000000-0000-4000-8000-000000000001');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'94000000-0000-4000-8000-000000000001',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('E',43),'UTF8')),'94000000-0000-4000-8000-000000000002',now()+interval '10 minutes'),
 ('production','fwd',sha256(convert_to(repeat('O',43),'UTF8')),'94000000-0000-4000-8000-000000000003',now()+interval '10 minutes');
INSERT INTO public.treasury_treasury_roles VALUES
 ('production','fwd','94000000-0000-4000-8000-000000000002','executor'),
 ('production','fwd','94000000-0000-4000-8000-000000000002','evidence'),
 ('production','fwd','94000000-0000-4000-8000-000000000003','evidence');
INSERT INTO public.ledger_accounts(environment,brand_id,owner_id,purpose,currency,balance)
 VALUES ('production','fwd','94000000-0000-4000-8000-000000000001','wallet','USD',300000000);
INSERT INTO public.treasury_payout_policy VALUES ('production','fwd',1,false,NULL,'Isolated test',now());
INSERT INTO public.production_payout_routes VALUES
 ('production','fwd',1,true,'410000000000000000000000000000000000000001','410000000000000000000000000000000000000002',
 1,1,100000,1000,'test-rate',now()-interval '1 minute',now()+interval '1 hour',1000000000,'test-approval');
INSERT INTO public.treasury_payout_inventory VALUES
 ('production','fwd','410000000000000000000000000000000000000001','TRON',6,1000000000,0,0),
 ('production','fwd','TRX','TRON',6,100000,0,0);
INSERT INTO public.treasury_native_accounts(environment,brand_id,id,asset,network,precision_digits,custody_ref,purpose) VALUES
 ('production','fwd','94000000-0000-4000-8000-000000000004','410000000000000000000000000000000000000001','TRON',6,'test','custody'),
 ('production','fwd','94000000-0000-4000-8000-000000000005','410000000000000000000000000000000000000001','TRON',6,'test','fx_clearing'),
 ('production','fwd','94000000-0000-4000-8000-000000000006','TRX','TRON',6,'test','custody'),
 ('production','fwd','94000000-0000-4000-8000-000000000007','TRX','TRON',6,'test','expense'),
 ('production','fwd','94000000-0000-4000-8000-000000000008','TRX','TRON',6,'test','fx_clearing');
INSERT INTO public.treasury_native_journals(environment,brand_id,id,source,external_reference)
 VALUES ('production','fwd','94000000-0000-4000-8000-000000000009','correction','isolated-opening');
INSERT INTO public.treasury_native_entries VALUES
 ('production','fwd','94000000-0000-4000-8000-000000000009',1,'94000000-0000-4000-8000-000000000004','410000000000000000000000000000000000000001','TRON',6,'debit',1000000000),
 ('production','fwd','94000000-0000-4000-8000-000000000009',2,'94000000-0000-4000-8000-000000000005','410000000000000000000000000000000000000001','TRON',6,'credit',1000000000),
 ('production','fwd','94000000-0000-4000-8000-000000000009',3,'94000000-0000-4000-8000-000000000006','TRX','TRON',6,'debit',100000),
 ('production','fwd','94000000-0000-4000-8000-000000000009',4,'94000000-0000-4000-8000-000000000008','TRX','TRON',6,'credit',100000);
INSERT INTO public.production_payout_account_routes VALUES
 ('production','fwd',1,'94000000-0000-4000-8000-000000000004','94000000-0000-4000-8000-000000000005',
 '94000000-0000-4000-8000-000000000006','94000000-0000-4000-8000-000000000007','test-approval');
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
SET LOCAL ROLE fwd_runtime;
SELECT set_config('test.payout',public.preview_production_wallet_payout(repeat('P',43),'request',120000000,'410000000000000000000000000000000000000003')->>'id',true);
RESET ROLE;
INSERT INTO public.production_payout_stepups VALUES
 ('production','fwd',sha256(convert_to(repeat('P',43),'UTF8')),'94000000-0000-4000-8000-000000000001',current_setting('test.payout')::uuid,now()+interval '2 minutes',NULL);
SET LOCAL ROLE fwd_runtime;
DO $$ DECLARE id uuid:=current_setting('test.payout')::uuid; a jsonb; BEGIN
 PERFORM public.progress_production_wallet_payout(repeat('P',43),id,true);
END $$;
DO $$ BEGIN
 BEGIN
  PERFORM public.begin_production_wallet_payout(repeat('E',43),current_setting('test.payout')::uuid);
  RAISE EXCEPTION 'Runtime review access';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SET LOCAL ROLE fwd_treasury_review_runtime;
DO $$ DECLARE id uuid:=current_setting('test.payout')::uuid; a jsonb; BEGIN
 PERFORM public.read_production_wallet_payout_queue(repeat('E',43));
 a:=public.begin_production_wallet_payout(repeat('E',43),id);
 IF a->>'newIntent'<>'true' OR public.begin_production_wallet_payout(repeat('E',43),id)->>'newIntent'<>'false' THEN RAISE EXCEPTION 'Intent mismatch'; END IF;
 BEGIN
  PERFORM public.decide_production_wallet_payout(repeat('E',43),id,true,repeat('a',64),900,'proof','TR-00000001-001-01-00001');
  RAISE EXCEPTION 'Self approval';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'treasury_restricted' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.decide_production_wallet_payout(repeat('O',43),id,true,repeat('a',64),1001,'proof','TR-00000001-001-01-00001');
  RAISE EXCEPTION 'Excess gas accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'treasury_restricted' THEN RAISE; END IF; END;
 a:=public.decide_production_wallet_payout(repeat('O',43),id,true,repeat('a',64),900,'proof','TR-00000001-001-01-00001');
 IF a->>'status'<>'confirmed' OR a<>public.decide_production_wallet_payout(repeat('O',43),id,true,repeat('a',64),900,'proof','TR-00000001-001-01-00002')
 THEN RAISE EXCEPTION 'Decision mismatch'; END IF;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM public.ledger_accounts WHERE owner_id='94000000-0000-4000-8000-000000000001' AND balance=180010000 AND reserved=0)
 OR NOT EXISTS (SELECT 1 FROM public.treasury_native_balances WHERE id='94000000-0000-4000-8000-000000000006' AND balance=99100)
 OR EXISTS (SELECT 1 FROM public.treasury_payout_inventory WHERE held<>0)
 THEN RAISE EXCEPTION 'Payout accounting mismatch'; END IF;
END $$;
ROLLBACK;
