-- Only the Telegram signature-verifying service may provision identities.
BEGIN;
CREATE ROLE fwd_identity_executor NOLOGIN NOINHERIT;
CREATE ROLE fwd_identity_runtime NOLOGIN NOINHERIT;
GRANT USAGE ON SCHEMA public TO fwd_identity_executor,fwd_identity_runtime;
GRANT SELECT,INSERT ON public.users,public.identity_links,public.locale_preferences,public.wallets,public.ledger_accounts,
 public.sessions,public.telegram_auth_replays TO fwd_identity_executor;
GRANT DELETE ON public.sessions,public.telegram_auth_replays TO fwd_identity_executor;
CREATE FUNCTION public.provision_verified_telegram_identity(p_subject bigint,p_username text,p_display text,p_locale text,
 p_replay bytea,p_auth timestamptz,p_session bytea) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE v_user uuid; now_at timestamptz:=clock_timestamp();
BEGIN
 IF p_subject IS NULL OR p_subject<=0 OR p_replay IS NULL OR octet_length(p_replay)<>32 OR p_session IS NULL OR octet_length(p_session)<>32
 OR p_auth IS NULL OR p_auth<now_at-interval '5 minutes' OR p_auth>now_at+interval '30 seconds'
 OR p_locale IS NULL OR p_locale NOT IN ('en','fa')
 THEN RAISE EXCEPTION 'invalid_telegram_identity' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('production:fwd:telegram:'||p_subject::text,0));
 SELECT user_id INTO v_user FROM public.identity_links WHERE (environment,brand_id,provider,subject)=
 ('production','fwd','telegram',p_subject::text);
 IF NOT FOUND THEN
  IF p_username IS NULL OR p_username='' THEN RAISE EXCEPTION 'registration_required' USING ERRCODE='P0001'; END IF;
  IF p_username !~ '^[A-Za-z][A-Za-z0-9_]{2,31}$' OR p_display IS NULL OR length(p_display) NOT BETWEEN 1 AND 256
  THEN RAISE EXCEPTION 'invalid_username' USING ERRCODE='22023'; END IF;
  INSERT INTO public.users(environment,brand_id,id,username,display_name) VALUES ('production','fwd',gen_random_uuid(),p_username,p_display)
   RETURNING id INTO v_user;
  INSERT INTO public.identity_links VALUES ('production','fwd','telegram',p_subject::text,v_user);
  INSERT INTO public.locale_preferences VALUES ('production','fwd',v_user,p_locale);
 END IF;
 INSERT INTO public.wallets(environment,brand_id,user_id) VALUES ('production','fwd',v_user) ON CONFLICT DO NOTHING;
 INSERT INTO public.ledger_accounts(environment,brand_id,owner_id,purpose,currency)
 SELECT 'production','fwd',v_user,'wallet',c FROM (VALUES ('USD'),('EUR')) currencies(c) ON CONFLICT DO NOTHING;
 IF (SELECT count(*) FROM public.ledger_accounts WHERE (environment,brand_id,owner_id,purpose)=('production','fwd',v_user,'wallet')
  AND service_id IS NULL AND currency IN ('USD','EUR'))<>2 THEN RAISE EXCEPTION 'invalid_wallet' USING ERRCODE='23514'; END IF;
 INSERT INTO public.telegram_auth_replays(environment,brand_id,replay_digest,telegram_user_id,auth_date,expires_at)
 VALUES ('production','fwd',p_replay,p_subject,p_auth,p_auth+interval '6 minutes') ON CONFLICT DO NOTHING;
 IF NOT FOUND THEN RAISE EXCEPTION 'telegram_replay' USING ERRCODE='P0001'; END IF;
 INSERT INTO public.sessions(environment,brand_id,digest,user_id,expires_at)
 VALUES ('production','fwd',p_session,v_user,clock_timestamp()+interval '20 minutes');
 RETURN v_user;
END;
$$;
CREATE FUNCTION public.production_identity_profile(p_digest bytea) RETURNS jsonb
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT jsonb_build_object('id',u.id,'username',u.username,'displayName',u.display_name,'locale',coalesce(l.locale,'en'))
 FROM public.sessions s JOIN public.users u ON (u.environment,u.brand_id,u.id)=(s.environment,s.brand_id,s.user_id)
 LEFT JOIN public.locale_preferences l ON (l.environment,l.brand_id,l.user_id)=(u.environment,u.brand_id,u.id)
 WHERE s.environment='production' AND s.brand_id='fwd' AND s.digest=p_digest AND s.expires_at>clock_timestamp()
$$;
CREATE FUNCTION public.end_production_identity_session(p_digest bytea) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
 DELETE FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND digest=p_digest
$$;
CREATE FUNCTION public.purge_production_identity() RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE n bigint; m bigint;
BEGIN
 DELETE FROM public.telegram_auth_replays WHERE environment='production' AND brand_id='fwd' AND expires_at<=clock_timestamp();
 GET DIAGNOSTICS n=ROW_COUNT;
 DELETE FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND expires_at<=clock_timestamp();
 GET DIAGNOSTICS m=ROW_COUNT;
 RETURN n+m;
END;
$$;
REVOKE ALL ON FUNCTION public.provision_verified_telegram_identity(bigint,text,text,text,bytea,timestamptz,bytea),
 public.production_identity_profile(bytea),public.end_production_identity_session(bytea),public.purge_production_identity() FROM PUBLIC,fwd_runtime;
GRANT CREATE ON SCHEMA public TO fwd_identity_executor;
ALTER FUNCTION public.provision_verified_telegram_identity(bigint,text,text,text,bytea,timestamptz,bytea) OWNER TO fwd_identity_executor;
ALTER FUNCTION public.production_identity_profile(bytea) OWNER TO fwd_identity_executor;
ALTER FUNCTION public.end_production_identity_session(bytea) OWNER TO fwd_identity_executor;
ALTER FUNCTION public.purge_production_identity() OWNER TO fwd_identity_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_identity_executor;
GRANT EXECUTE ON FUNCTION public.provision_verified_telegram_identity(bigint,text,text,text,bytea,timestamptz,bytea),
 public.production_identity_profile(bytea),public.end_production_identity_session(bytea),public.purge_production_identity() TO fwd_identity_runtime;
COMMIT;
