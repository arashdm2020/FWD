CREATE TABLE sandbox_identity_reviews (
 environment text NOT NULL CHECK(environment='sandbox'), brand_id text NOT NULL,
 user_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
 country text NOT NULL CHECK(country IN ('IR','TR','OTHER')),
 document_type text NOT NULL CHECK(document_type IN ('identity_card','passport')),
 submitted_at timestamptz NOT NULL, reviewer_id uuid, decision text CHECK(decision IN ('approved','rejected')),
 decided_at timestamptz, reason text,
 PRIMARY KEY(environment,brand_id,id),
 FOREIGN KEY(environment,brand_id,user_id) REFERENCES wallets,
 FOREIGN KEY(environment,brand_id,reviewer_id) REFERENCES users,
 CHECK(reviewer_id IS DISTINCT FROM user_id),
 CHECK((decision IS NULL AND reviewer_id IS NULL AND decided_at IS NULL AND reason IS NULL) OR
 (decision IS NOT NULL AND reviewer_id IS NOT NULL AND decided_at IS NOT NULL AND length(reason)>0))
);
CREATE UNIQUE INDEX sandbox_identity_pending ON sandbox_identity_reviews(environment,brand_id,user_id) WHERE decision IS NULL;
