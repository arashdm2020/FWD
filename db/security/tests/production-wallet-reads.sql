BEGIN;
INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES
 ('production','fwd','82000000-0000-4000-8000-000000000001','walletreader','Reader'),
 ('production','fwd','82000000-0000-4000-8000-000000000002','walletother','Other');
INSERT INTO public.wallets(environment,brand_id,user_id) VALUES
 ('production','fwd','82000000-0000-4000-8000-000000000001'),('production','fwd','82000000-0000-4000-8000-000000000002');
INSERT INTO public.ledger_accounts(environment,brand_id,owner_id,purpose,currency) VALUES
 ('production','fwd','82000000-0000-4000-8000-000000000001','wallet','USD');
INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at) VALUES
 ('production','fwd',sha256(convert_to(repeat('R',43),'UTF8')),'82000000-0000-4000-8000-000000000001',now()+interval '10 minutes');
SET LOCAL ROLE fwd_runtime;
DO $$
DECLARE result jsonb;
BEGIN
 BEGIN
  PERFORM public.read_production_wallet(repeat('S',43),'wallet','');
  RAISE EXCEPTION 'Invalid session accepted';
 EXCEPTION WHEN invalid_authorization_specification THEN NULL; END;
 result:=public.read_production_wallet(repeat('R',43),'wallet','');
 IF jsonb_array_length(result)<>1 OR result->0->>'available'<>'0.000000' THEN RAISE EXCEPTION 'Wallet projection failed'; END IF;
 result:=public.read_production_wallet(repeat('R',43),'resolve','walletother');
 IF result->>'username'<>'walletother' THEN RAISE EXCEPTION 'Recipient projection failed'; END IF;
 BEGIN
  PERFORM public.read_production_wallet(repeat('R',43),'resolve','walletreader');
  RAISE EXCEPTION 'Self resolution accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'not_found' THEN RAISE; END IF; END;
 IF public.read_production_wallet(repeat('R',43),'activity','')<>'[]'::jsonb THEN RAISE EXCEPTION 'Unexpected activity'; END IF;
END;
$$;
RESET ROLE;
ROLLBACK;
