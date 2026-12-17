CREATE TABLE merchant_destinations (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
    consumer text NOT NULL CHECK (consumer='sandbox_local'), key_version int NOT NULL CHECK (key_version>0),
    enabled boolean NOT NULL DEFAULT true,
    PRIMARY KEY (environment,brand_id,service_id,id),
    UNIQUE (environment,brand_id,service_id,consumer),
    FOREIGN KEY (environment,brand_id,service_id) REFERENCES merchant_services
);
CREATE TABLE merchant_events (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
    aggregate_id text NOT NULL, state_version int NOT NULL CHECK (state_version>0), event_type text NOT NULL,
    reference text NOT NULL, payload jsonb NOT NULL, occurred_at timestamptz NOT NULL, causation_id text NOT NULL,
    PRIMARY KEY (environment,brand_id,service_id,id),
    UNIQUE (environment,brand_id,service_id,aggregate_id,state_version),
    FOREIGN KEY (environment,brand_id,service_id) REFERENCES merchant_services,
    FOREIGN KEY (environment,brand_id,reference) REFERENCES public_financial_references
);
CREATE TRIGGER merchant_event_immutable BEFORE UPDATE OR DELETE ON merchant_events
FOR EACH ROW EXECUTE FUNCTION immutable_financial_record();

CREATE TABLE merchant_deliveries (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, destination_id uuid NOT NULL, event_id uuid NOT NULL,
    status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','leased','delivered','dead')),
    attempts int NOT NULL DEFAULT 0 CHECK (attempts>=0), retry_count int NOT NULL DEFAULT 0 CHECK (retry_count>=0),
    due_at timestamptz NOT NULL, lease uuid, lease_until timestamptz, safe_error text, acknowledged_at timestamptz,
    PRIMARY KEY (environment,brand_id,service_id,destination_id,event_id),
    FOREIGN KEY (environment,brand_id,service_id,destination_id) REFERENCES merchant_destinations,
    FOREIGN KEY (environment,brand_id,service_id,event_id) REFERENCES merchant_events
);
CREATE INDEX merchant_delivery_due ON merchant_deliveries(environment,brand_id,status,due_at,lease_until)
WHERE status IN ('pending','leased');

CREATE TABLE merchant_delivery_attempts (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, destination_id uuid NOT NULL, event_id uuid NOT NULL,
    attempt int NOT NULL, started_at timestamptz NOT NULL, finished_at timestamptz, outcome text,
    PRIMARY KEY (environment,brand_id,service_id,destination_id,event_id,attempt),
    FOREIGN KEY (environment,brand_id,service_id,destination_id,event_id) REFERENCES merchant_deliveries
);
CREATE TABLE merchant_consumer_events (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, consumer_id uuid NOT NULL, event_id uuid NOT NULL,
    received_at timestamptz NOT NULL,
    PRIMARY KEY (environment,brand_id,service_id,consumer_id,event_id),
    FOREIGN KEY (environment,brand_id,service_id,consumer_id) REFERENCES merchant_destinations,
    FOREIGN KEY (environment,brand_id,service_id,event_id) REFERENCES merchant_events
);
CREATE TABLE merchant_consumer_state (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, consumer_id uuid NOT NULL,
    aggregate_id text NOT NULL, version int NOT NULL, state jsonb NOT NULL,
    PRIMARY KEY (environment,brand_id,service_id,consumer_id,aggregate_id),
    FOREIGN KEY (environment,brand_id,service_id,consumer_id) REFERENCES merchant_destinations
);

CREATE TABLE merchant_batches (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, id text NOT NULL,
    key text NOT NULL, fingerprint bytea NOT NULL, reference text NOT NULL, created_at timestamptz NOT NULL,
    PRIMARY KEY (environment,brand_id,service_id,id),
    UNIQUE (environment,brand_id,service_id,key),
    FOREIGN KEY (environment,brand_id,service_id) REFERENCES merchant_services,
    FOREIGN KEY (environment,brand_id,reference) REFERENCES public_financial_references
);
CREATE TABLE merchant_batch_items (
    environment text NOT NULL, brand_id text NOT NULL, service_id uuid NOT NULL, batch_id text NOT NULL,
    ordinal int NOT NULL, route text NOT NULL, key text NOT NULL, operation text NOT NULL,
    reference text NOT NULL, payload jsonb NOT NULL, status text NOT NULL CHECK (status IN ('pending','completed','failed')),
    result jsonb, error_code text,
    PRIMARY KEY (environment,brand_id,service_id,batch_id,ordinal),
    UNIQUE (environment,brand_id,service_id,batch_id,operation),
    FOREIGN KEY (environment,brand_id,service_id,batch_id) REFERENCES merchant_batches,
    FOREIGN KEY (environment,brand_id,reference) REFERENCES public_financial_references
);

INSERT INTO users (environment,brand_id,id,username,display_name) VALUES
  ('sandbox','fwd','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f6','SandboxMerchant','Sandbox Merchant Manager'),
  ('sandbox','fwd','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f7','SandboxObserver','Sandbox Merchant Observer');
INSERT INTO identity_links VALUES
  ('sandbox','fwd','sandbox-merchant','demo','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f6'),
  ('sandbox','fwd','sandbox-observer','demo','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f7');

INSERT INTO merchants VALUES ('sandbox','fwd','181cb738-4408-4310-b3f9-01e748df61da','Sandbox Market');
INSERT INTO merchant_services (environment,brand_id,id,merchant_id,name,partial_refunds) VALUES
  ('sandbox','fwd','181cb738-4408-4310-b3f9-01e748df61db','181cb738-4408-4310-b3f9-01e748df61da','Sandbox Books',false),
  ('sandbox','fwd','181cb738-4408-4310-b3f9-01e748df61dc','181cb738-4408-4310-b3f9-01e748df61da','Sandbox Studio',true);
INSERT INTO merchant_roles VALUES
  ('sandbox','fwd','181cb738-4408-4310-b3f9-01e748df61db','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f6','manager'),
  ('sandbox','fwd','181cb738-4408-4310-b3f9-01e748df61dc','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f6','manager'),
  ('sandbox','fwd','181cb738-4408-4310-b3f9-01e748df61dc','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f7','observer'),
  ('sandbox','fwd','181cb738-4408-4310-b3f9-01e748df61db','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f7','reviewer');
INSERT INTO ledger_accounts (environment,brand_id,service_id,purpose,currency)
SELECT environment,brand_id,id,'merchant',currency FROM merchant_services
CROSS JOIN (VALUES ('USD'),('EUR')) c(currency) WHERE environment='sandbox' AND brand_id='fwd';
INSERT INTO merchant_policy VALUES ('sandbox','fwd',1,150,370,20,3);
INSERT INTO merchant_destinations (environment,brand_id,service_id,consumer,key_version)
SELECT environment,brand_id,id,'sandbox_local',1 FROM merchant_services WHERE environment='sandbox' AND brand_id='fwd';
