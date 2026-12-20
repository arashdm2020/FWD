BEGIN;
SET LOCAL ROLE fwd_identity_runtime;
DO $$ DECLARE id uuid; digest bytea:=sha256(convert_to('test-session','UTF8')); BEGIN
 BEGIN
  INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES ('production','fwd',gen_random_uuid(),'invaliduser','Test');
  RAISE EXCEPTION 'Direct user creation allowed';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.provision_verified_telegram_identity(987654321,NULL,'Test','en',sha256(convert_to('replay1','UTF8')),now(),digest);
  RAISE EXCEPTION 'Registration without username';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'registration_required' THEN RAISE; END IF; END;
 id:=public.provision_verified_telegram_identity(987654321,'identitytest','Test','en',sha256(convert_to('replay1','UTF8')),now(),digest);
 IF public.production_identity_profile(digest)->>'id'<>id::text THEN RAISE EXCEPTION 'Profile mismatch'; END IF;
 BEGIN
  PERFORM public.provision_verified_telegram_identity(987654321,'identitytest','Test','en',sha256(convert_to('replay1','UTF8')),now(),sha256(convert_to('test-session2','UTF8')));
  RAISE EXCEPTION 'Replay accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'telegram_replay' THEN RAISE; END IF; END;
 PERFORM public.end_production_identity_session(digest);
 IF public.production_identity_profile(digest) IS NOT NULL THEN RAISE EXCEPTION 'Logout failed'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF (SELECT count(*) FROM public.ledger_accounts WHERE owner_id IN (SELECT id FROM public.users WHERE username='identitytest')
 AND purpose='wallet' AND balance=0 AND reserved=0)<>2 THEN RAISE EXCEPTION 'Wallet initialization failed'; END IF;
END $$;
ROLLBACK;
