#!/usr/bin/env bash
# Restore a backup into an isolated, networkless disposable PostgreSQL container.
set -Eeuo pipefail
umask 077
: "${1:?encrypted custom-format dump required}"
: "${FWD_BACKUP_IDENTITY_FILE:?age identity file required}"
command -v age >/dev/null
name="fwd-restore-check-$(openssl rand -hex 12)"
cleanup() { docker rm -fv "$name" >/dev/null 2>&1 || true; }
trap cleanup EXIT
docker run -d --name "$name" --network none -e POSTGRES_HOST_AUTH_METHOD=trust postgres:17.6-alpine >/dev/null
for i in $(seq 1 60); do
  if docker exec "$name" pg_isready -U postgres >/dev/null 2>&1; then break; fi
  sleep 1
done
docker exec "$name" pg_isready -U postgres >/dev/null
docker exec "$name" createdb -U postgres restored
age -d -i "$FWD_BACKUP_IDENTITY_FILE" "$1" | docker exec -i "$name" pg_restore -U postgres --no-owner --no-acl --exit-on-error -d restored
docker exec -i "$name" psql -X -q -v ON_ERROR_STOP=1 -U postgres -d restored <<'SQL'
DO $$
BEGIN
 IF EXISTS (
   SELECT 1 FROM ledger_entries GROUP BY environment,brand_id,journal_id,currency
   HAVING sum(CASE WHEN side='debit' THEN amount::numeric ELSE -amount::numeric END)<>0
 ) THEN RAISE EXCEPTION 'Unbalanced restored journal'; END IF;
 IF EXISTS (SELECT 1 FROM ledger_accounts WHERE reserved<0 OR (purpose='wallet' AND balance<reserved))
 THEN RAISE EXCEPTION 'Invalid restored balance'; END IF;
END $$;
SQL
echo "Isolated data restore and ledger checks passed. Validate roles separately before cutover."
