-- Real-asset journal and USD/EUR FX clearing. No opening balances, provider
-- credentials, synthetic receipts or live route are provisioned here.
BEGIN;
CREATE ROLE fwd_treasury_executor NOLOGIN NOINHERIT;
CREATE ROLE fwd_treasury_review_runtime NOLOGIN NOINHERIT;
GRANT USAGE ON SCHEMA public TO fwd_treasury_executor,fwd_treasury_review_runtime;

-- Preserve every existing restriction, adding a distinct production-only
-- accounting clearing lane instead of reusing synthetic sandbox funding.
ALTER TABLE public.ledger_accounts DROP CONSTRAINT ledger_accounts_purpose_check;
ALTER TABLE public.ledger_accounts ADD CHECK (purpose IN ('wallet','funding','fee','voucher','merchant','fx_clearing'));
ALTER TABLE public.ledger_accounts ADD CHECK (purpose<>'fx_clearing' OR (environment='production' AND owner_id IS NULL AND service_id IS NULL AND reserved=0));
ALTER TABLE public.journals DROP CONSTRAINT journals_kind_check;
ALTER TABLE public.journals ADD CHECK (kind IN ('opening','transfer','capture','correction','voucher','treasury_deposit','treasury_withdrawal'));
INSERT INTO public.ledger_accounts (environment,brand_id,currency,purpose)
VALUES ('production','fwd','USD','fx_clearing'),('production','fwd','EUR','fx_clearing') ON CONFLICT DO NOTHING;

CREATE TABLE public.treasury_native_accounts (
    environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,id uuid NOT NULL DEFAULT gen_random_uuid(),
    asset text NOT NULL CHECK(length(asset) BETWEEN 1 AND 100),network text NOT NULL CHECK(length(network) BETWEEN 1 AND 100),
    precision_digits integer NOT NULL CHECK(precision_digits BETWEEN 0 AND 30),
    custody_ref text NOT NULL CHECK(length(custody_ref) BETWEEN 1 AND 100),
    purpose text NOT NULL CHECK(purpose IN ('custody','fx_clearing','expense','receivable')),
    PRIMARY KEY(environment,brand_id,id),UNIQUE(environment,brand_id,id,asset,network,precision_digits),
    UNIQUE(environment,brand_id,asset,network,precision_digits,custody_ref,purpose),
    FOREIGN KEY(environment,brand_id) REFERENCES public.brands
);
CREATE TABLE public.treasury_native_journals (
    environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,id uuid NOT NULL DEFAULT gen_random_uuid(),
    source text NOT NULL CHECK(source IN ('irr_bank','crypto','processor','fee','correction')),
    external_reference text NOT NULL CHECK(length(external_reference) BETWEEN 1 AND 200),
    liability_journal uuid,creation_tx xid8 NOT NULL DEFAULT pg_current_xact_id(),occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY(environment,brand_id,id),
    UNIQUE(environment,brand_id,source,external_reference),
    UNIQUE(environment,brand_id,liability_journal),
    FOREIGN KEY(environment,brand_id) REFERENCES public.brands,
    FOREIGN KEY(environment,brand_id,liability_journal) REFERENCES public.journals
);
CREATE TABLE public.treasury_native_entries (
    environment text NOT NULL CHECK(environment='production'),brand_id text NOT NULL,journal_id uuid NOT NULL,line integer NOT NULL CHECK(line>0),
    account_id uuid NOT NULL,asset text NOT NULL,network text NOT NULL,precision_digits integer NOT NULL,
    side text NOT NULL CHECK(side IN ('debit','credit')),amount numeric(78,0) NOT NULL CHECK(amount>0),
    PRIMARY KEY(environment,brand_id,journal_id,line),
    FOREIGN KEY(environment,brand_id,journal_id) REFERENCES public.treasury_native_journals,
    FOREIGN KEY(environment,brand_id,account_id,asset,network,precision_digits) REFERENCES public.treasury_native_accounts(environment,brand_id,id,asset,network,precision_digits)
);
CREATE TRIGGER treasury_native_account_immutable BEFORE UPDATE OR DELETE ON public.treasury_native_accounts FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TRIGGER treasury_native_journal_immutable BEFORE UPDATE OR DELETE ON public.treasury_native_journals FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE TRIGGER treasury_native_entry_immutable BEFORE UPDATE OR DELETE ON public.treasury_native_entries FOR EACH ROW EXECUTE FUNCTION public.immutable_financial_record();
CREATE FUNCTION public.guard_native_entry_insert() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.treasury_native_journals
      WHERE (environment,brand_id,id)=(NEW.environment,NEW.brand_id,NEW.journal_id) AND creation_tx=pg_current_xact_id())
    THEN RAISE EXCEPTION 'native journal sealed' USING ERRCODE='23514'; END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER treasury_native_entry_insert_guard BEFORE INSERT ON public.treasury_native_entries
FOR EACH ROW EXECUTE FUNCTION public.guard_native_entry_insert();
-- A posting is append-only and balanced by exact asset/network/precision.
CREATE FUNCTION public.require_balanced_native_journal() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE jid uuid;
BEGIN
    jid:=CASE WHEN TG_TABLE_NAME='treasury_native_journals' THEN (to_jsonb(NEW)->>'id')::uuid ELSE (to_jsonb(NEW)->>'journal_id')::uuid END;
    IF NOT EXISTS (SELECT 1 FROM public.treasury_native_entries WHERE (environment,brand_id,journal_id)=(NEW.environment,NEW.brand_id,jid))
       OR EXISTS (SELECT 1 FROM public.treasury_native_entries WHERE (environment,brand_id,journal_id)=(NEW.environment,NEW.brand_id,jid)
           GROUP BY asset,network,precision_digits HAVING sum(CASE side WHEN 'debit' THEN amount ELSE -amount END)<>0)
    THEN RAISE EXCEPTION 'native journal must balance by asset and network' USING ERRCODE='23514'; END IF;
    RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER treasury_native_journal_balanced AFTER INSERT ON public.treasury_native_journals
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.require_balanced_native_journal();
CREATE CONSTRAINT TRIGGER treasury_native_entry_balanced AFTER INSERT ON public.treasury_native_entries
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.require_balanced_native_journal();
CREATE VIEW public.treasury_native_balances AS
SELECT a.environment,a.brand_id,a.id,a.asset,a.network,a.precision_digits,a.custody_ref,a.purpose,
  coalesce(sum(CASE e.side WHEN 'debit' THEN e.amount ELSE -e.amount END),0) AS balance
FROM public.treasury_native_accounts a LEFT JOIN public.treasury_native_entries e
 ON (a.environment,a.brand_id,a.id)=(e.environment,e.brand_id,e.account_id)
GROUP BY a.environment,a.brand_id,a.id,a.asset,a.network,a.precision_digits,a.custody_ref,a.purpose;
REVOKE ALL ON public.treasury_native_accounts,public.treasury_native_journals,public.treasury_native_entries,public.treasury_native_balances FROM PUBLIC,fwd_runtime;
GRANT SELECT ON public.treasury_native_accounts,public.treasury_native_journals,public.treasury_native_entries,public.treasury_native_balances TO fwd_treasury_executor;
GRANT INSERT (environment,brand_id,source,external_reference,liability_journal) ON public.treasury_native_journals TO fwd_treasury_executor;
GRANT INSERT ON public.treasury_native_entries TO fwd_treasury_executor;
COMMIT;
