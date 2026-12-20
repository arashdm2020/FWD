#!/usr/bin/env bash
# Disposable private-stack acceptance. Never targets an existing Compose project.
set -Eeuo pipefail
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")/.."
project="fwd-private-test-$(tr -d '-' </proc/sys/kernel/random/uuid)"
tmp="$(mktemp -d)"
export FWD_PRIVATE_DB_PASSWORD="$(openssl rand -hex 32)"
export FWD_PRIVATE_READER_PASSWORD="$(openssl rand -hex 32)"
base=(docker compose -p "$project" -f compose.private.yaml)
cleanup() {
  "${base[@]}" -f "$tmp/no-ports.yaml" down --volumes --remove-orphans >/dev/null 2>&1 || true
  rm -rf -- "$tmp"
}
trap cleanup EXIT
"${base[@]}" config --format json > "$tmp/config.json"
python3 - "$tmp/config.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
s = c["services"]
assert set(s) == {"postgres", "migrate", "api", "web"}
assert c["networks"]["database"]["internal"] and c["networks"]["application"]["internal"]
assert all(not v.get("external") for v in c["volumes"].values())
assert all(not v.get("external") for v in c["networks"].values())
assert set(s["postgres"]["networks"]) == {"database"}
assert set(s["api"]["networks"]) == {"database", "application"}
assert set(s["web"]["networks"]) == {"application"}
assert all(not s[n].get("ports") for n in ("postgres", "migrate", "api"))
assert all(p.get("host_ip") == "127.0.0.1" for p in s["web"]["ports"])
assert s["api"]["environment"]["FWD_PRIVATE_READ_ONLY"] == "true"
assert s["api"]["environment"]["FWD_DISABLE_PAYOUT_DISPATCH"] == "true"
assert "fwd_private_reader:" in s["api"]["environment"]["DATABASE_URL"]
assert s["api"]["environment"]["DATABASE_URL"] != s["migrate"]["environment"]["DATABASE_URL"]
PY
# Avoid binding any host port during automated tests.
cat > "$tmp/no-ports.yaml" <<'YAML'
services:
  web:
    ports: !reset []
YAML
private=("${base[@]}" -f "$tmp/no-ports.yaml")
"${private[@]}" up -d --build
for i in $(seq 1 60); do
  if "${private[@]}" exec -T web wget -q -O /dev/null http://127.0.0.1:8080/readyz 2>/dev/null; then
    break
  fi
  sleep 2
done
"${private[@]}" exec -T web wget -q -O - http://127.0.0.1:8080/healthz
"${private[@]}" exec -T web wget -q -O - http://127.0.0.1:8080/readyz
response="$("${private[@]}" exec -T api sh -c 'wget -S -O /dev/null http://127.0.0.1:8081/v1/wallet 2>&1 || true')"
grep -q '403' <<<"$response"
priv="$("${private[@]}" exec -T postgres psql -X -A -t -v ON_ERROR_STOP=1 -U fwd -d fwd -c "SELECT NOT has_table_privilege('fwd_private_reader','public.ledger_accounts','INSERT,UPDATE,DELETE') AND NOT has_schema_privilege('fwd_private_reader','public','CREATE') AND has_table_privilege('fwd_private_reader','public.schema_migrations','SELECT')")"
test "$priv" = t
echo 'Private isolation and read-only checks passed.'
