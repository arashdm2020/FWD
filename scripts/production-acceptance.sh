#!/usr/bin/env bash
# Run on a Docker-capable development host. Never accepts a database URL.
set -Eeuo pipefail
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")/.."
root="$PWD"
command -v docker >/dev/null
command -v git >/dev/null
test -f go.mod
test -f db/migrations/production_foundation.go
git diff --check

# Unique containers and an isolated network. No host ports, no production
# volumes, no inherited DB URLs or credentials.
suffix="$(tr -d '-' </proc/sys/kernel/random/uuid)"
name="fwd-acceptance-$suffix"
network="$name"
pg="$name-pg"
api="$name-api"
web="$name-web"
api_image="$name-api"
web_image="$name-web"
temp="$(mktemp -d)"
cleanup() {
    docker rm -fv "$web" "$api" "$pg" >/dev/null 2>&1 || true
    docker network rm "$network" >/dev/null 2>&1 || true
    docker image rm "$api_image" "$web_image" >/dev/null 2>&1 || true
    rm -rf -- "$temp"
}
trap cleanup EXIT
docker network create "$network" >/dev/null
docker run -d --name "$pg" --network "$network" --network-alias db \
    -e POSTGRES_USER=fwd_test -e POSTGRES_PASSWORD=disposable-only \
    -e POSTGRES_DB=fwd_test postgres:17.6-alpine >/dev/null
for i in $(seq 1 60); do
    if docker exec "$pg" pg_isready -h 127.0.0.1 -U fwd_test -d fwd_test >/dev/null 2>&1; then
        break
    fi
    sleep 1
done
docker exec "$pg" pg_isready -h 127.0.0.1 -U fwd_test -d fwd_test

echo '=== Go integration tests (disposable PostgreSQL) ==='
for database in fwd_server_test fwd_migrations_test fwd_foundation_test fwd_identity_test; do
    docker exec "$pg" createdb -U fwd_test "$database"
done
docker run --rm --network "$network" -e GOFLAGS=-buildvcs=false \
    --mount "type=bind,src=$root,dst=/src,readonly" -w /src \
    -e FWD_TEST_DATABASE_URL=postgres://fwd_test:disposable-only@db:5432/fwd_test?sslmode=disable \
    -e FWD_FOUNDATION_TEST_DATABASE_URL=postgres://fwd_test:disposable-only@db:5432/fwd_foundation_test?sslmode=disable \
    golang:1.25.5-bookworm bash -euc '
        unformatted="$(gofmt -l backend db)"
        test -z "$unformatted"
        packages="$(go list ./...)"
        for package in $packages; do
            case "$package" in
                */internal/server) database=fwd_server_test ;;
                */internal/identity) database=fwd_identity_test ;;
                */db/migrations) database=fwd_migrations_test ;;
                *) database=fwd_test ;;
            esac
            FWD_TEST_DATABASE_URL="postgres://fwd_test:disposable-only@db:5432/$database?sslmode=disable" go test -count=1 "$package"
        done
        go vet ./...
    '

echo '=== Web tests and build ==='
docker run --rm --network "$network" -e GOFLAGS=-buildvcs=false \
    --mount "type=bind,src=$root/web,dst=/source,readonly" \
    node:24.24.0-bookworm-slim sh -euc 'cp -a /source /tmp/web; cd /tmp/web; npm ci --no-audit --no-fund; npm run typecheck; npm run build; node --test tests/production-*.test.mjs'

echo '=== Production schema and restricted transfer contract ==='
echo '=== Atomic production candidate installation and checksum verification ==='
docker exec "$pg" createdb -U fwd_test fwd_production_install_test
docker run --rm --network "$network" -e GOFLAGS=-buildvcs=false \
    --mount "type=bind,src=$root,dst=/src,readonly" -w /src \
    -e FWD_PRODUCTION_INSTALL_TEST_DATABASE_URL=postgres://fwd_test:disposable-only@db:5432/fwd_production_install_test?sslmode=disable \
    golang:1.25.5-bookworm go test -count=1 -v -run '^TestProductionCandidateInstall$' ./db/migrations
docker run --rm --network "$network" -e GOFLAGS=-buildvcs=false \
    --mount "type=bind,src=$root,dst=/src,readonly" -w /src \
    -e FWD_PRODUCTION_INSTALL_TEST_DATABASE_URL=postgres://fwd_test:disposable-only@db:5432/fwd_production_install_test?sslmode=disable \
    golang:1.25.5-bookworm go test -count=1 -v -run '^TestDedicatedLoginBoundary$' ./backend/internal/dbrole
docker exec "$pg" createdb -U fwd_test -T fwd_production_install_test fwd_production_runtime_test
docker run --rm --network "$network" -e GOFLAGS=-buildvcs=false \
    --mount "type=bind,src=$root,dst=/src,readonly" -w /src \
    -e FWD_RUNTIME_TEST_DATABASE_URL=postgres://fwd_test:disposable-only@db:5432/fwd_production_runtime_test?sslmode=disable \
    golang:1.25.5-bookworm go test -count=1 -run '^TestIsolatedProductionServices$' ./backend/internal/productionruntime
docker exec "$pg" createdb -U fwd_test -T fwd_production_install_test fwd_production_identity_test
docker run --rm --network "$network" -e GOFLAGS=-buildvcs=false \
    --mount "type=bind,src=$root,dst=/src,readonly" -w /src \
    -e FWD_RESTRICTED_IDENTITY_TEST_DATABASE_URL=postgres://fwd_test:disposable-only@db:5432/fwd_production_identity_test?sslmode=disable \
    golang:1.25.5-bookworm go test -count=1 -run '^TestRestrictedTelegramIdentity$' ./backend/internal/identity
docker exec "$pg" createdb -U fwd_test -T fwd_production_install_test production_acceptance
sql() { docker exec -i "$pg" psql -X -q -v ON_ERROR_STOP=1 -U fwd_test -d production_acceptance "$@"; }
sql < db/security/tests/production-standard-release.sql
sql < db/security/tests/transfer-executor.sql
sql < db/security/tests/production-voucher-issue.sql
sql < db/security/tests/production-manual-irr.sql
sql < db/security/tests/production-merchant.sql
sql < db/security/tests/production-treasury-policy.sql
sql < db/security/tests/production-wallet-reads.sql
sql < db/security/tests/production-admin.sql
sql < db/security/tests/production-treasury-reconciliation.sql
sql < db/security/tests/production-treasury-overview.sql
sql < db/security/tests/production-support.sql
# Legacy VIP administration acceptance is deferred to the VIP release.
sql < db/security/tests/production-merchant-onboarding.sql
sql < db/security/tests/production-merchant-policy.sql
sql < db/security/tests/production-crypto-orders.sql
sql < db/security/tests/production-crypto-review.sql
sql < db/security/tests/production-kyc.sql
sql < db/security/tests/production-wallet-payouts.sql
sql < db/security/tests/production-wallet-payout-review.sql
sql < db/security/tests/production-irr-withdrawals.sql
sql < db/security/tests/production-telegram-delivery.sql
sql < db/security/tests/production-identity-runtime.sql
sql < db/security/tests/production-treasury-intake-risk.sql
sql < db/security/tests/production-financial-policy-admin.sql
sql < db/security/tests/production-merchant-settlements.sql
sql < db/security/tests/production-merchant-settlement-review.sql

echo '=== Restricted production voucher HTTP and concurrency acceptance ==='
docker exec "$pg" createdb -U fwd_test -T production_acceptance fwd_voucher_http_test
docker run --rm --network "$network" -e GOFLAGS=-buildvcs=false \
    --mount "type=bind,src=$root,dst=/src,readonly" -w /src \
    -e FWD_PRODUCTION_VOUCHER_TEST_DATABASE_URL=postgres://fwd_test:disposable-only@db:5432/fwd_voucher_http_test?sslmode=disable \
    golang:1.25.5-bookworm go test -count=1 -v -run '^TestProductionVoucherHTTP$' ./backend/internal/server

docker run --rm --network "$network" -e GOFLAGS=-buildvcs=false \
    --mount "type=bind,src=$root,dst=/src,readonly" -w /src \
    -e FWD_PRODUCTION_VOUCHER_TEST_DATABASE_URL=postgres://fwd_test:disposable-only@db:5432/fwd_voucher_http_test?sslmode=disable \
    golang:1.25.5-bookworm go test -count=1 -v -run '^TestProductionPasskeyCeremonies$' ./backend/internal/passkey

echo '=== Disposable backup and restore ==='
docker exec "$pg" pg_dump -U fwd_test -Fc production_acceptance > "$temp/backup.dump"
docker exec "$pg" createdb -U fwd_test production_restored
docker exec -i "$pg" pg_restore -U fwd_test --exit-on-error -d production_restored < "$temp/backup.dump"
for database in production_acceptance production_restored; do
    docker exec "$pg" psql -X -A -t -v ON_ERROR_STOP=1 -U fwd_test -d "$database" -c \
        "SELECT currency, purpose, count(*), sum(balance), sum(reserved) FROM ledger_accounts GROUP BY currency,purpose ORDER BY currency,purpose" > "$temp/$database.ledger"
done
diff -u "$temp/production_acceptance.ledger" "$temp/production_restored.ledger"

echo '=== Build release images without starting production ==='
docker build -f backend/Dockerfile -t "$api_image" .
docker build -t "$web_image" web
echo '=== Production release guard ==='
digest="$(docker run --rm --network none --entrypoint fwd-production-api "$api_image" --manifest-digest)"
[[ "$digest" =~ ^[0-9a-f]{64}$ ]]
if docker run --rm --network none --entrypoint fwd-production-api "$api_image" >/dev/null 2>&1; then
    echo "Production listener accepted missing authorization" >&2
    exit 1
fi
if docker run --rm --network none -e FWD_PRODUCTION_RELEASE_ENABLED=true --entrypoint fwd-production-api "$api_image" >/dev/null 2>&1; then
    echo "Production listener accepted missing configuration" >&2
    exit 1
fi
echo '=== Isolated image startup and reverse proxy readiness ==='
docker exec "$pg" createdb -U fwd_test fwd_smoke
api_env=(
    -e FWD_ENV=sandbox -e FWD_FIXTURE_AUTH=true -e FWD_ORIGIN=http://localhost:8080
    -e FWD_ADDR=0.0.0.0:8081 -e FWD_DISABLE_PAYOUT_DISPATCH=true
    -e FWD_VOUCHER_KEY_FILE=/var/lib/fwd/keys/sandbox.key
    -e DATABASE_URL=postgres://fwd_test:disposable-only@db:5432/fwd_smoke?sslmode=disable
)
docker run --rm --network "$network" "${api_env[@]}" "$api_image" migrate
docker run -d --name "$api" --network "$network" --network-alias api "${api_env[@]}" "$api_image" >/dev/null
docker run -d --name "$web" --network "$network" "$web_image" >/dev/null
for i in $(seq 1 30); do
    if docker exec "$web" wget -q -O /dev/null http://127.0.0.1:8080/readyz; then
        break
    fi
    sleep 1
done
docker exec "$web" wget -q -O - http://127.0.0.1:8080/healthz
docker exec "$web" wget -q -O - http://127.0.0.1:8080/readyz
docker exec "$web" wget -q -O - http://127.0.0.1:8080/production/ | grep -q 'Financial services'
docker exec "$web" wget -q -O - http://127.0.0.1:8080/production/wallet.js >/dev/null
echo 'Existing foundation acceptance passed. Production activation requires the remaining execution contracts and end-to-end tests.'

# Validate the private deployment without publishing host ports.
bash scripts/private-acceptance.sh

# Validate the operational configuration without production credentials.
bash scripts/production-deploy-config-check.sh

# Provision the same dedicated logins used by the production Compose file.
# All credentials below are disposable and the PostgreSQL container is isolated.
docker exec "$pg" createdb -U fwd_test -T fwd_production_install_test fwd_production
docker exec -i \
  -e FWD_ROLE_CONSUMER_PASSWORD=ci-disposable \
  -e FWD_ROLE_IDENTITY_PASSWORD=ci-disposable \
  -e FWD_ROLE_PASSKEY_PASSWORD=ci-disposable \
  -e FWD_ROLE_MERCHANT_PASSWORD=ci-disposable \
  -e FWD_ROLE_TREASURY_PASSWORD=ci-disposable \
  -e FWD_ROLE_VOUCHER_PASSWORD=ci-disposable \
  -e FWD_ROLE_VOUCHER_WORKER_PASSWORD=ci-disposable \
  -e FWD_ROLE_PAYOUT_WORKER_PASSWORD=ci-disposable \
  -e FWD_ROLE_TELEGRAM_WORKER_PASSWORD=ci-disposable \
  -e FWD_ROLE_WEBHOOK_WORKER_PASSWORD=ci-disposable \
  "$pg" psql -X -q -v ON_ERROR_STOP=1 -U fwd_test -d fwd_production -f - < deploy/production/roles.sql
docker exec -i -e PGPASSWORD=ci-disposable "$pg" psql -X -q -v ON_ERROR_STOP=1 \
  -h 127.0.0.1 -U fwd_login_consumer -d fwd_production <<'SQL'
SET ROLE fwd_runtime;
DO $$
BEGIN
 IF has_table_privilege(current_user,'public.ledger_accounts','INSERT,UPDATE,DELETE')
 OR has_table_privilege(current_user,'public.ledger_entries','INSERT,UPDATE,DELETE')
 OR has_schema_privilege(current_user,'public','CREATE')
 THEN RAISE EXCEPTION 'Runtime privilege boundary violated'; END IF;
END $$;
SQL
echo 'Production login provisioning verified.'
