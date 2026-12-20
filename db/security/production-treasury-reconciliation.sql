-- Internal reconciliation only. External custody statements require a separate
-- provider reconciliation and are never inferred from internal balances.
BEGIN;
GRANT SELECT ON public.ledger_accounts,public.ledger_entries,public.journals,public.vouchers,
 public.financial_holds,public.treasury_payouts,public.treasury_reconciliation_runs TO fwd_treasury_executor;
GRANT INSERT ON public.treasury_reconciliation_runs TO fwd_treasury_executor;
CREATE FUNCTION public.run_production_treasury_reconciliation(p_token text,p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid; previous public.treasury_reconciliation_runs%ROWTYPE; report jsonb; at_time timestamptz;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF p_id IS NULL THEN RAISE EXCEPTION 'invalid_reconciliation' USING ERRCODE='22023'; END IF;
 SELECT user_id INTO actor FROM public.sessions WHERE environment='production' AND brand_id='fwd'
  AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fwd:reconciliation:'||p_id::text,0));
 IF NOT EXISTS (SELECT 1 FROM public.sessions WHERE environment='production' AND brand_id='fwd' AND user_id=actor
  AND digest=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp())
 THEN RAISE EXCEPTION 'unauthenticated' USING ERRCODE='28000'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.treasury_treasury_roles WHERE (environment,brand_id,user_id)=('production','fwd',actor)
  AND role IN ('reviewer','evidence')) THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
 SELECT * INTO previous FROM public.treasury_reconciliation_runs WHERE (environment,brand_id,id)=('production','fwd',p_id);
 IF FOUND THEN
  IF previous.requested_by IS DISTINCT FROM actor THEN RAISE EXCEPTION 'treasury_restricted' USING ERRCODE='P0001'; END IF;
  RETURN jsonb_build_object('id',p_id,'checkedAt',previous.checked_at,'findings',previous.findings,'externalVerification','unavailable');
 END IF;
 at_time:=clock_timestamp();
 -- All counts are evaluated in one statement against one MVCC snapshot.
 WITH currencies AS (
  SELECT currency FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd' GROUP BY currency
 ), checks AS (
  SELECT 'journal_unbalanced' AS kind,count(*) AS n FROM (
   SELECT e.journal_id,e.currency FROM public.ledger_entries e JOIN public.journals j
    ON (e.environment,e.brand_id,e.journal_id)=(j.environment,j.brand_id,j.id)
   WHERE e.environment='production' AND e.brand_id='fwd' AND j.posted
   GROUP BY e.journal_id,e.currency HAVING sum(CASE e.side WHEN 'debit' THEN e.amount::numeric ELSE -e.amount::numeric END)<>0
  ) t
  UNION ALL
  SELECT 'voucher_liability_mismatch',count(*) FROM currencies c
  WHERE coalesce((SELECT balance FROM public.ledger_accounts WHERE environment='production' AND brand_id='fwd' AND currency=c.currency
   AND purpose='voucher'),0) <> coalesce((SELECT sum(amount) FROM public.vouchers WHERE environment='production' AND brand_id='fwd'
   AND currency=c.currency AND state IN ('active','expired','unclaimed')),0)
  UNION ALL
  SELECT 'wallet_reservation_mismatch',count(*) FROM public.ledger_accounts a WHERE a.environment='production' AND a.brand_id='fwd'
   AND a.purpose='wallet' AND a.reserved<>coalesce((SELECT sum(h.amount) FROM public.financial_holds h
    WHERE (h.environment,h.brand_id,h.account_id)=(a.environment,a.brand_id,a.id) AND h.status='reserved'),0)
  UNION ALL
  SELECT 'unknown_payout_outcome',count(*) FROM public.treasury_payouts WHERE environment='production' AND brand_id='fwd' AND status='unknown'
  UNION ALL
  SELECT 'unresolved_dispatch',count(*) FROM public.treasury_payouts WHERE environment='production' AND brand_id='fwd' AND status IN ('submitting','submitted')
 )
 SELECT coalesce(jsonb_agg(jsonb_build_object('kind',kind,'count',n) ORDER BY kind) FILTER (WHERE n>0),'[]'::jsonb) INTO report FROM checks;
 INSERT INTO public.treasury_reconciliation_runs(environment,brand_id,id,requested_by,checked_at,findings)
 VALUES ('production','fwd',p_id,actor,at_time,report);
 RETURN jsonb_build_object('id',p_id,'checkedAt',at_time,'findings',report,'externalVerification','unavailable');
END;
$$;
REVOKE ALL ON FUNCTION public.run_production_treasury_reconciliation(text,uuid) FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO fwd_treasury_executor;
ALTER FUNCTION public.run_production_treasury_reconciliation(text,uuid) OWNER TO fwd_treasury_executor;
REVOKE CREATE ON SCHEMA public FROM fwd_treasury_executor;
GRANT EXECUTE ON FUNCTION public.run_production_treasury_reconciliation(text,uuid) TO fwd_runtime;
COMMIT;
