-- Intake is bounded by independently approved valuation snapshots.
-- Snapshot approvals are provisioned offline. Runtime roles cannot write them.
BEGIN;
CREATE TABLE public.production_treasury_risk_snapshots (
 environment text NOT NULL CHECK(environment='production'), brand_id text NOT NULL CHECK(brand_id='fwd'),
 version integer NOT NULL CHECK(version>0), as_of timestamptz NOT NULL,
 valid_until timestamptz NOT NULL CHECK(valid_until>as_of),
 eligible_usd numeric(30,0) NOT NULL CHECK(eligible_usd>=0),
 obligations_usd numeric(30,0) NOT NULL CHECK(obligations_usd>=0),
 stress_bps integer NOT NULL CHECK(stress_bps BETWEEN 0 AND 100000),
 intake_budget_usd numeric(30,0) NOT NULL CHECK(intake_budget_usd>=0),
 valuation_ref text NOT NULL CHECK(length(btrim(valuation_ref)) BETWEEN 1 AND 100),
 approval_ref text NOT NULL CHECK(length(btrim(approval_ref)) BETWEEN 1 AND 100),
 PRIMARY KEY(environment,brand_id,version)
);
CREATE TABLE public.production_treasury_intake_reservations (
 environment text NOT NULL,brand_id text NOT NULL,route text NOT NULL CHECK(route IN ('irr','crypto')),
 order_id uuid NOT NULL, usd numeric(30,0) NOT NULL CHECK(usd>0),
 reserved_at timestamptz NOT NULL, snapshot_version integer NOT NULL,
 PRIMARY KEY(environment,brand_id,route,order_id),
 FOREIGN KEY(environment,brand_id,snapshot_version) REFERENCES public.production_treasury_risk_snapshots
);
CREATE INDEX production_intake_time ON public.production_treasury_intake_reservations(environment,brand_id,reserved_at);
CREATE TRIGGER risk_snapshot_immutable BEFORE UPDATE OR DELETE ON public.production_treasury_risk_snapshots
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TRIGGER intake_reservation_immutable BEFORE UPDATE OR DELETE ON public.production_treasury_intake_reservations
 FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();

-- Snapshot publication and intake share a lock. A snapshot must include all
-- obligations and outstanding commitments as of its stated valuation time.
CREATE FUNCTION public.guard_production_risk_snapshot() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE previous public.production_treasury_risk_snapshots%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(743996539);
 IF NEW.as_of>clock_timestamp() OR NEW.valid_until<=clock_timestamp() THEN
  RAISE EXCEPTION 'invalid_risk_snapshot' USING ERRCODE='22023';
 END IF;
 SELECT * INTO previous FROM public.production_treasury_risk_snapshots
  WHERE (environment,brand_id)=(NEW.environment,NEW.brand_id) ORDER BY version DESC LIMIT 1;
 IF NEW.version<>coalesce(previous.version,0)+1 OR (previous.version IS NOT NULL AND NEW.as_of<=previous.as_of) THEN
  RAISE EXCEPTION 'invalid_risk_snapshot' USING ERRCODE='22023';
 END IF;
 RETURN NEW;
END;
$$;
CREATE TRIGGER production_risk_snapshot_guard BEFORE INSERT ON public.production_treasury_risk_snapshots
 FOR EACH ROW EXECUTE FUNCTION public.guard_production_risk_snapshot();

GRANT SELECT ON public.production_treasury_risk_snapshots TO fwd_treasury_executor;
GRANT SELECT,INSERT ON public.production_treasury_intake_reservations TO fwd_treasury_executor;
CREATE FUNCTION public.reserve_production_intake() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE p public.production_treasury_risk_snapshots%ROWTYPE; used numeric; ceiling numeric; route_name text;
BEGIN
 PERFORM pg_advisory_xact_lock(743996539);
 SELECT * INTO p FROM public.production_treasury_risk_snapshots
  WHERE (environment,brand_id)=(NEW.environment,NEW.brand_id) ORDER BY version DESC LIMIT 1;
 IF NOT FOUND OR p.valid_until<=clock_timestamp() THEN
  RAISE EXCEPTION 'policy_unavailable' USING ERRCODE='P0001';
 END IF;
 -- Round down eligible coverage after stress. Count every later order,
 -- including expired ones, until a new independently valued snapshot.
 ceiling:=least(p.intake_budget_usd, div(p.eligible_usd*10000,10000+p.stress_bps)-p.obligations_usd);
 SELECT coalesce(sum(usd),0) INTO used FROM public.production_treasury_intake_reservations
  WHERE (environment,brand_id)=(NEW.environment,NEW.brand_id) AND reserved_at>=p.as_of;
 IF ceiling<0 OR used+NEW.usd>ceiling THEN
  RAISE EXCEPTION 'treasury_limit' USING ERRCODE='P0001';
 END IF;
 route_name:=CASE WHEN TG_TABLE_NAME='treasury_deposit_orders' THEN 'irr' ELSE 'crypto' END;
 INSERT INTO public.production_treasury_intake_reservations
  VALUES(NEW.environment,NEW.brand_id,route_name,NEW.id,NEW.usd,clock_timestamp(),p.version);
 RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.reserve_production_intake() FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_treasury_executor;
ALTER FUNCTION public.reserve_production_intake() OWNER TO fwd_treasury_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_treasury_executor;
CREATE TRIGGER reserve_irr_intake BEFORE INSERT ON public.treasury_deposit_orders
 FOR EACH ROW EXECUTE FUNCTION public.reserve_production_intake();
CREATE TRIGGER reserve_crypto_intake BEFORE INSERT ON public.treasury_crypto_orders
 FOR EACH ROW EXECUTE FUNCTION public.reserve_production_intake();

CREATE FUNCTION public.read_production_intake_risk(p_token text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; p public.production_treasury_risk_snapshots%ROWTYPE; used numeric;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
  AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.treasury_treasury_roles WHERE
  (environment,brand_id,user_id)=('production','fwd',actor) AND role IN ('reviewer','evidence','executor'))
 THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 SELECT * INTO p FROM public.production_treasury_risk_snapshots WHERE environment='production' AND brand_id='fwd'
  ORDER BY version DESC LIMIT 1;
 IF NOT FOUND THEN RETURN jsonb_build_object('enabled',false); END IF;
 SELECT coalesce(sum(usd),0) INTO used FROM public.production_treasury_intake_reservations
  WHERE environment='production' AND brand_id='fwd' AND reserved_at>=p.as_of;
 RETURN jsonb_build_object('enabled',p.valid_until>clock_timestamp(),'version',p.version,'asOf',p.as_of,
  'validUntil',p.valid_until,'eligibleUsdUnits',p.eligible_usd::text,'obligationUsdUnits',p.obligations_usd::text,
  'stressBps',p.stress_bps,'reservedIntakeUsdUnits',used::text,
  'remainingUsdUnits',greatest(0,least(p.intake_budget_usd,div(p.eligible_usd*10000,10000+p.stress_bps)-p.obligations_usd)-used)::text);
END;
$$;
REVOKE ALL ON FUNCTION public.read_production_intake_risk(text) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_treasury_executor;
ALTER FUNCTION public.read_production_intake_risk(text) OWNER TO fwd_treasury_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_treasury_executor;
GRANT EXECUTE ON FUNCTION public.read_production_intake_risk(text) TO fwd_runtime;
COMMIT;
