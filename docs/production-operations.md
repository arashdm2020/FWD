# Standard production operations

This deployment uses a fresh dedicated database. It does not upgrade or replace an existing ledger. Use the existing incremental migration and reconciliation process if a production database already exists. The API and workers require the signed, expiring release authorization. No production service is enabled by initialization.

## Manual IRR wallet withdrawals

IRR withdrawals require a separately approved `production_irr_withdrawal_routes` version with an IRR/bank custody account and FX clearing account, the approved IRR per USD rate, validity window, limit and approval reference. No route or opening balance is seeded. Reconcile real bank liquidity into the native ledger before enabling a route. The existing payout stop policy also applies. Provision versions using the controlled offline operator process.

The customer reviews the 1.75% withdrawal fee and IRR amount, completes passkey step-up, and reserves USD. A treasury reviewer verifies beneficiary ownership and approves or rejects. A distinct executor records a dispatch intent before making the bank transfer outside FWD. A third, independent evidence operator records the bank reference and verifies payment or definitive non-payment. Never repeat an external transfer after an existing intent. Uncertain outcomes remain reserved until reconciled. A customer may cancel only before dispatch. Reference and evidence records are immutable.

The installer permits only the explicitly pinned append-only withdrawal contract on the immediately preceding verified manifest. Back up and reconcile first, stop services and workers, install using the migration principal, verify the new manifest and rerun acceptance. The old release signature does not authorize the new build or manifest. Obtain a fresh owner signature before restarting. The signed gate verifies evidence digests, not the truth of the underlying operational evidence.

## Prerequisites and external inputs

- A tested commit and successful acceptance workflow, Docker Compose v2, OpenSSL, age, a dedicated host directory and sufficient disk space.
- DNS for fwd.foxwd.tech, the existing Traefik network name, TLS entrypoint and certificate resolver, and authorization to attach the web router. Confirm no existing router owns the hostname. The HTTPS overlay never changes Traefik itself.
- A valid @vchapp bot token and a private Telegram webhook secret, delivered through a secure channel. The webhook secret must be 32–256 URL-safe characters. Do not send tokens in chat.
- Named, independently authorized finance, risk/KYC, treasury and merchant operators, their enrollment evidence and approved admin role assignments. Use the existing dual-control workflows. Bootstrap the first operators through the approved offline process, with retained audit evidence.
- Approved IRR bank account and manual deposit/withdrawal verification procedures, FX quotes and validity, custody addresses and ownership proof for TRON/USDT, network and token contract verification, limits, confirmation/reorg rules, liquidity/risk snapshots and settlement reconciliation procedures. Keep routes disabled until each is independently approved. No simulated credit or payout.
- KYC evidence store and canonical fingerprint authority, retention and recovery policy. Keep identity fingerprint keys off the API host.
- The system owner is the release authority. Retain one reviewed readiness checklist and sign the authorization for the exact API executable and manifest. Never put the signing private key on this host.
- An age backup recipient and separately secured recovery identity. Back up voucher key versions separately. For merchant webhooks, provide verified HTTPS destinations and per-destination signing keys in the documented format.

## Prepare a fresh installation

Run from the reviewed checkout on the VPS as root. These commands create a separate project. Inspect existing ports, router ownership and service names before proceeding. They do not authorize a financial release.

```bash
set -Eeuo pipefail
umask 077
export FWD_PRODUCTION_SECRETS_DIR=/root/.config/fwd-production/secrets
bash deploy/production/init-secrets.sh "$FWD_PRODUCTION_SECRETS_DIR"
# Supply externally approved files to the following locations, using
# install -o 65532 -g 65532 -m 600 SOURCE DEST for each file.
# runtime/bot-token, runtime/telegram-secret
# runtime/release.json, runtime/release.sig, runtime/release.pub
# The release files are supplied by the independent authority after review.
SHA="$(git rev-parse HEAD)"
docker build -f backend/Dockerfile -t "fwd-production-api:$SHA" .
docker build -t "fwd-production-web:$SHA" web
mkdir -p -m 700 /root/.config/fwd-production
cat > /root/.config/fwd-production/compose.env <<EOF
FWD_PRODUCTION_SECRETS_DIR=$FWD_PRODUCTION_SECRETS_DIR
FWD_API_IMAGE=fwd-production-api:$SHA
FWD_WEB_IMAGE=fwd-production-web:$SHA
FWD_PRODUCTION_RELEASE_ENABLED=false
EOF
chmod 600 /root/.config/fwd-production/compose.env
dc() {
  docker compose --env-file /root/.config/fwd-production/compose.env \
    -p fwd-production -f compose.production.yaml "$@"
}
dc config --quiet
dc up -d postgres
dc run --rm --no-deps migrate --install
dc run --rm --no-deps migrate --check
dc run --rm --no-deps provision
# After bot credentials are installed:
dc run --rm --no-deps preflight
```

These commands are for a fresh database. The separately documented pinned withdrawal upgrade requires the migration principal and an existing verified manifest. Provision is a one-time transaction and refuses existing login roles. Do not rerun it after success. Store infrastructure credentials and all voucher key versions in encrypted recovery storage. Do not publish Compose config output or mount the owner credential into the API.

## Authorize and route

Obtain the exact binary and manifest digests without starting the API:

```bash
docker run --rm --network none --entrypoint sha256sum "fwd-production-api:$SHA" /usr/local/bin/fwd-production-api
docker run --rm --network none --entrypoint fwd-production-api "fwd-production-api:$SHA" --manifest-digest
```

The system owner signs the exact JSON bytes. Fields are buildSha256, manifestSha256, origin, notBefore, expiresAt and evidence containing one readiness SHA-256 digest. The digest identifies the actual owner-reviewed checklist retained off-host. Signature and public key files are base64. Protect the public key independently from the application and verify its fingerprint at initial installation. Install authorization files only after actual acceptance and operational review. A green CI run alone is insufficient. Release authorization never authorizes individual financial transactions or enables unverified routes.

After authorized review of the installation, policies, real liquidity, evidence, and backups, set FWD_PRODUCTION_RELEASE_ENABLED=true in the private Compose environment. Set FWD_TELEGRAM_DELIVERY_ENABLED=true only when delivery is approved. Add the actual FWD_INGRESS_NETWORK, FWD_TLS_ENTRYPOINT and FWD_TLS_RESOLVER values to that environment. Validate the existing Traefik provider and certificate configuration first. Then:

```bash
dc up -d api web
dc ps
curl -fsS http://127.0.0.1:18082/readyz
docker compose --env-file /root/.config/fwd-production/compose.env \
  -p fwd-production -f compose.production.yaml -f compose.production-https.yaml \
  up -d web
curl -fsS https://fwd.foxwd.tech/readyz
dc --profile workers up -d voucher-worker payout-worker telegram-worker
```

The HTTPS overlay exposes only the web service through the existing Traefik network. Start the optional merchant webhook worker only after installing its destinations and keys under secrets/webhooks, setting FWD_WEBHOOK_WORKER_ENABLED=true, and verifying endpoint ownership. Its destination file must refer to key files under /run/fwd/webhooks.

```bash
python3 deploy/production/telegram-webhook.py \
  --token-file /root/.config/fwd-production/secrets/runtime/bot-token \
  --secret-file /root/.config/fwd-production/secrets/runtime/telegram-secret
# Only after HTTPS is live and the bot change is approved, repeat with --apply.
dc logs --tail=100 api web voucher-worker payout-worker telegram-worker
```

## Backup and recovery

Set FWD_PRODUCTION_COMPOSE_ENV to the absolute Compose environment path, FWD_BACKUP_RECIPIENT to the age public recipient, and FWD_BACKUP_DIR to a protected backup directory. Run `bash deploy/production/backup.sh`. Transfer encrypted backups and checksums to independent storage. On an authorized recovery host set FWD_BACKUP_IDENTITY_FILE and run `bash deploy/production/restore-check.sh PATH_TO_DUMP_AGE`. This restores to a disposable networkless container, verifies ledger balance and removes the container. It does not validate restored ACLs. Separately restore roles and test restricted logins in an isolated recovery environment.

On incident remove ingress, stop API and all workers, preserve database and external settlement evidence, and reconcile pending or unknown outcomes. Use the previous tested image only if its manifest and schema remain compatible. Never restore an old dump over a live ledger. Restore separately and reconcile subsequent transactions before an authorized cutover. Release authorization expiry stops the API and bounds worker contexts; revoke access and stop containers on emergency revocation.

## Owner release authorization

The system owner approves the release. One checklist records the reviewed
readiness evidence; keep it and supporting records in protected storage.
This approval does not grant operator roles, authorize transactions, or fund
and enable routes. The existing dual-control and emergency-stop rules apply.
The verifier checks the signed checklist digest, not the truth of its contents.

On the owner's Windows computer install OpenSSL 3 and use the existing SSH key
with a verified VPS host key. Keep the signing key and a protected backup
outside the VPS. Initialize once in a new private directory.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\deploy\production\authorize-owner.ps1 -Initialize
```

Review `$env:USERPROFILE\.fwd-release\readiness.md` against actual acceptance
results, funding and settlement arrangements. Record findings and references
and check each item only after verification. Then sign and upload, or renew
after a fresh review.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\deploy\production\authorize-owner.ps1 -Authorize -Hours 24
```

The utility obtains the checked-out build and manifest digests over SSH.
It uploads only the signed document, signature and public key. Verify the
public-key fingerprint through the owner's trusted channel at first install.
It refuses to replace a different installed key. Rotate keys through a
separately reviewed procedure. Upload does not enable the release gate.

For the existing `fwd-production-r1` installation, stage a reviewed full commit
using `deploy/production/update-release.sh FULL_COMMIT_SHA`. The script requires
the release to be disabled and no application or worker running. It builds the
API, checks the existing manifest and preflight, and updates only the API image
setting. It never provisions roles, changes secrets or starts financial
services. The previous environment file is backed up under the protected
configuration directory. Sign the newly staged build before activation.
