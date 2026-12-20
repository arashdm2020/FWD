#!/usr/bin/env bash
# Configuration validation only. Never connects to an operational database.
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export FWD_PRODUCTION_SECRETS_DIR=/tmp/fwd-config-check
export FWD_API_IMAGE=fwd-config-check-api FWD_WEB_IMAGE=fwd-config-check-web
export FWD_INGRESS_NETWORK=test-ingress FWD_TLS_ENTRYPOINT=websecure FWD_TLS_RESOLVER=test-resolver
unset FWD_PRODUCTION_RELEASE_ENABLED FWD_TELEGRAM_DELIVERY_ENABLED FWD_WEBHOOK_WORKER_ENABLED
tmp="$(mktemp)"
trap 'rm -f -- "$tmp"' EXIT
docker compose --profile '*' -f compose.production.yaml -f compose.production-https.yaml config --format json > "$tmp"
python3 - "$tmp" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
s = c["services"]
assert s["api"]["entrypoint"] == ["fwd-production-api"]
assert s["api"]["environment"]["FWD_PRODUCTION_RELEASE_ENABLED"] == "false"
assert s["api"]["environment"]["FWD_PRODUCTION_MODE"] == "financial-release"
assert s["api"]["environment"]["FWD_FIXTURE_AUTH"] == "false"
assert all(not s[n].get("ports") for n in s if n != "web")
assert all(p.get("host_ip") == "127.0.0.1" for p in s["web"]["ports"])
assert c["networks"]["database"]["internal"]
assert c["networks"]["application"]["internal"]
assert c["networks"]["ingress"]["external"]
assert s["web"]["labels"]["traefik.enable"] == "true"
assert all(s[n]["labels"]["traefik.enable"] == "false" for n in s if n != "web")
assert s["telegram-worker"]["environment"]["FWD_TELEGRAM_DELIVERY_ENABLED"] == "false"
assert s["webhook-worker"]["environment"]["FWD_WEBHOOK_WORKER_ENABLED"] == "false"
assert all(m.get("read_only") for m in s["api"]["volumes"])
PY
python3 -c 'import ast; ast.parse(open("deploy/production/telegram-webhook.py").read())'
bash -n deploy/production/init-secrets.sh
sh -n deploy/production/provision.sh
echo "Production deployment configuration validated."
