-- Derived from 018_sandbox_crypto_reorg_cycles.sql.
-- Production treasury schema candidate.
-- No synthetic data or balances.
-- Runtime activation prohibited.

-- Existing observations and decisions are the first cycle of each event.
DO $$
DECLARE item record;
BEGIN
 FOR item IN SELECT conrelid::regclass AS relation, conname
   FROM pg_constraint WHERE contype='f' AND confrelid IN
   ('treasury_chain_orphans'::regclass,'treasury_chain_reinclusions'::regclass)
 LOOP
   EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', item.relation, item.conname);
 END LOOP;
END $$;
ALTER TABLE treasury_chain_orphans DROP CONSTRAINT treasury_chain_orphans_pkey,
 ADD COLUMN cycle integer NOT NULL DEFAULT 1 CHECK(cycle > 0),
 ADD PRIMARY KEY(environment,brand_id,network,txid,event_index,cycle);
ALTER TABLE treasury_chain_reversals DROP CONSTRAINT treasury_chain_reversals_pkey,
 ADD COLUMN cycle integer NOT NULL DEFAULT 1,
 ADD PRIMARY KEY(environment,brand_id,network,txid,event_index,cycle),
 ADD FOREIGN KEY(environment,brand_id,network,txid,event_index,cycle) REFERENCES treasury_chain_orphans;
ALTER TABLE treasury_chain_reinclusions DROP CONSTRAINT treasury_chain_reinclusions_pkey,
 ADD COLUMN cycle integer NOT NULL DEFAULT 1,
 ADD PRIMARY KEY(environment,brand_id,network,txid,event_index,cycle),
 ADD FOREIGN KEY(environment,brand_id,network,txid,event_index,cycle) REFERENCES treasury_chain_orphans;
ALTER TABLE treasury_chain_reinstatements DROP CONSTRAINT treasury_chain_reinstatements_pkey,
 ADD COLUMN cycle integer NOT NULL DEFAULT 1,
 ADD PRIMARY KEY(environment,brand_id,network,txid,event_index,cycle),
 ADD FOREIGN KEY(environment,brand_id,network,txid,event_index,cycle) REFERENCES treasury_chain_reinclusions;
ALTER TABLE treasury_chain_recovery_funds DROP CONSTRAINT treasury_chain_recovery_funds_pkey,
 ADD COLUMN cycle integer NOT NULL DEFAULT 1,
 ADD PRIMARY KEY(environment,brand_id,network,txid,event_index,cycle),
 ADD FOREIGN KEY(environment,brand_id,network,txid,event_index,cycle) REFERENCES treasury_chain_orphans;
ALTER TABLE treasury_chain_orphans
 ADD COLUMN previous_cycle integer GENERATED ALWAYS AS (NULLIF(cycle-1,0)) STORED,
 ADD FOREIGN KEY(environment,brand_id,network,txid,event_index,previous_cycle) REFERENCES treasury_chain_reinstatements;
